import CoreGraphics
import CoreML
import Foundation

/// Generic Apple Silicon CoreML YOLO11 strip detector in `sQorCore`.
/// Enforces strict 1:1 native strip geometry (`1 x 3 x 320 x 1280` RGB, `(114, 114, 114)`
/// center-padding when `W <= 1280`, overlapping `step = 1024` / `overlap = 256` sliding windows
/// when `W > 1280`, raw `nms = False` MultiArray decode, and class-aware NMS).
public final class YOLOStripDetector: @unchecked Sendable {
    public static let stripHeight: Int = 320
    public static let stripWidth: Int = 1280
    public static let slidingWindowOverlap: Int = 256

    public let modelURL: URL
    public let classNames: [String]

    private final class DetectorCache: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: YOLOStripDetector] = [:]

        func detector(forKey key: String) -> YOLOStripDetector? {
            lock.lock()
            defer { lock.unlock() }
            return storage[key]
        }

        func insertIfAbsent(_ detector: YOLOStripDetector, forKey key: String) -> YOLOStripDetector {
            lock.lock()
            defer { lock.unlock() }
            if let existing = storage[key] {
                return existing
            }
            storage[key] = detector
            return detector
        }
    }

    private let model: MLModel
    private let inputName: String
    private let outputName: String
    private let predictionLock = NSLock()

    private static let cache = DetectorCache()

    /// Preferred CoreML compute units: Metal GPU + CPU on macOS (avoids cold ANE compiler stalls),
    /// `.all` (ANE + GPU + CPU) on iPhone/iPad.
    public static func defaultComputeUnits() -> MLComputeUnits {
        #if os(macOS)
        return .cpuAndGPU
        #else
        if ProcessInfo.processInfo.isiOSAppOnMac {
            return .cpuAndGPU
        } else {
            return .all
        }
        #endif
    }

    /// Returns a process-wide cached `YOLOStripDetector` keyed by `modelURL` + class count.
    public static func shared(modelURL: URL, classNames: [String]) throws -> YOLOStripDetector {
        let key = "\(modelURL.standardizedFileURL.path)#\(classNames.count)"
        if let existing = cache.detector(forKey: key) {
            return existing
        }

        let created = try YOLOStripDetector(modelURL: modelURL, classNames: classNames)
        return cache.insertIfAbsent(created, forKey: key)
    }

    /// Warms up a compiled `.mlmodelc` off the main thread at app launch.
    public static func prewarmAsync(modelURL: URL?, classNames: [String]) {
        guard let url = modelURL else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let detector = try? Self.shared(modelURL: url, classNames: classNames) else { return }
            let dummy = GrayImage(
                width: 64,
                height: Self.stripHeight,
                pixels: [UInt8](repeating: 255, count: 64 * Self.stripHeight)
            )
            _ = try? detector.predictRawBoxes(cropGray: dummy, minConf: 0.99, maxDet: 1)
        }
    }

    public init(modelURL: URL, classNames: [String], computeUnits: MLComputeUnits? = nil) throws {
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits ?? Self.defaultComputeUnits()
        self.modelURL = modelURL
        self.classNames = classNames
        self.model = try MLModel(contentsOf: modelURL, configuration: config)
        self.inputName = self.model.modelDescription.inputDescriptionsByName.keys.first ?? "image"
        self.outputName = self.model.modelDescription.outputDescriptionsByName.keys.first ?? "var_1226"
    }

    /// Runs YOLO11 inference on a `320 x W` grayscale bar crop at strict 1:1 scale,
    /// using `(114, 114, 114)` center-padding when `W <= 1280` and overlapping `320 x 1280`
    /// sliding windows when `W > 1280`, followed by class-aware NMS.
    public func predictRawBoxes(
        cropGray: GrayImage,
        minConf: Double = 0.05,
        iouThreshold: Double = 0.60,
        maxDet: Int = 500
    ) throws -> [RawBox] {
        let ih = cropGray.height
        let iw = cropGray.width
        let xOffsets: [Int]
        if iw <= Self.stripWidth {
            xOffsets = [0]
        } else {
            var offs: [Int] = []
            var x = 0
            while x + Self.stripWidth < iw {
                offs.append(x)
                x += Self.stripWidth - Self.slidingWindowOverlap
            }
            offs.append(iw - Self.stripWidth)
            xOffsets = offs
        }

        var allCandidates: [RawBox] = []
        for xOff in xOffsets {
            let winW = min(Self.stripWidth, iw - xOff)
            let dw = Double(Self.stripWidth - winW) / 2.0
            let dh = Double(Self.stripHeight - ih) / 2.0
            let padTop = Int(round(dh - 0.1))
            let padLeft = Int(round(dw - 0.1))

            let pixelBuffer = try Self.makeCenterPaddedPixelBuffer(
                cropGray: cropGray,
                xOffset: xOff,
                winWidth: winW,
                padLeft: padLeft,
                padTop: padTop
            )
            let featureVal = MLFeatureValue(pixelBuffer: pixelBuffer)
            let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: featureVal])

            predictionLock.lock()
            let outProvider: MLFeatureProvider
            do {
                outProvider = try model.prediction(from: provider)
                predictionLock.unlock()
            } catch {
                predictionLock.unlock()
                throw error
            }

            guard let multiArray = outProvider.featureValue(for: outputName)?.multiArrayValue else {
                continue
            }

            let decoded = Self.decodeMultiArray(
                multiArray,
                classNames: classNames,
                padLeft: padLeft,
                padTop: padTop,
                origW: iw,
                origH: ih,
                xOffset: xOff,
                minConf: minConf
            )
            allCandidates.append(contentsOf: decoded)
        }

        return Self.classAwareNMS(boxes: allCandidates, iouThreshold: iouThreshold, maxDet: maxDet)
    }

    public static func makeCenterPaddedPixelBuffer(
        cropGray: GrayImage,
        xOffset: Int,
        winWidth: Int,
        padLeft: Int,
        padTop: Int
    ) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            Self.stripWidth,
            Self.stripHeight,
            kCVPixelFormatType_32BGRA,
            nil,
            &pb
        )
        guard status == kCVReturnSuccess, let pixelBuffer = pb else {
            throw NSError(
                domain: "YOLOStripDetector",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to allocate CVPixelBuffer"]
            )
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddr = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw NSError(
                domain: "YOLOStripDetector",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Null CVPixelBuffer base address"]
            )
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let dstPtr = baseAddr.assumingMemoryBound(to: UInt8.self)

        // Fill 1280 x 320 canvas with (114, 114, 114, 255)
        for y in 0..<Self.stripHeight {
            let rowPtr = dstPtr + y * bytesPerRow
            for x in 0..<Self.stripWidth {
                let p = rowPtr + x * 4
                p[0] = 114 // B
                p[1] = 114 // G
                p[2] = 114 // R
                p[3] = 255 // A
            }
        }

        let copyH = min(cropGray.height, Self.stripHeight - max(0, padTop))
        let copyW = min(winWidth, Self.stripWidth - max(0, padLeft))
        cropGray.pixels.withUnsafeBufferPointer { srcBuf in
            guard let srcBase = srcBuf.baseAddress else { return }
            for y in 0..<copyH {
                let dstY = padTop + y
                guard dstY >= 0 && dstY < Self.stripHeight else { continue }
                let dstRow = dstPtr + dstY * bytesPerRow
                let srcRow = srcBase + y * cropGray.width + xOffset
                for x in 0..<copyW {
                    let dstX = padLeft + x
                    guard dstX >= 0 && dstX < Self.stripWidth else { continue }
                    let g = srcRow[x]
                    let p = dstRow + dstX * 4
                    p[0] = g
                    p[1] = g
                    p[2] = g
                    p[3] = 255
                }
            }
        }

        return pixelBuffer
    }

    public static func decodeMultiArray(
        _ multiArray: MLMultiArray,
        classNames: [String],
        padLeft: Int,
        padTop: Int,
        origW: Int,
        origH: Int,
        xOffset: Int,
        minConf: Double
    ) -> [RawBox] {
        let shape = multiArray.shape.map { $0.intValue }
        let strides = multiArray.strides.map { $0.intValue }
        let cDim = shape.count == 3 ? shape[1] : shape[0]
        let nDim = shape.count == 3 ? shape[2] : shape[1]
        let cStride = shape.count == 3 ? strides[1] : strides[0]
        let nStride = shape.count == 3 ? strides[2] : strides[1]
        let numClasses = min(classNames.count, cDim - 4)

        var results: [RawBox] = []
        let minConfF = Float(minConf)

        if multiArray.dataType == .float16 {
            let ptr = multiArray.dataPointer.bindMemory(to: Float16.self, capacity: multiArray.count)
            for a in 0..<nDim {
                var bestScore: Float = 0
                var bestCls: Int = -1
                for c in 0..<numClasses {
                    let v = Float(ptr[(4 + c) * cStride + a * nStride])
                    if v > bestScore {
                        bestScore = v
                        bestCls = c
                    }
                }
                if bestScore >= minConfF && bestCls >= 0 {
                    let xc = Double(ptr[0 * cStride + a * nStride]) - Double(padLeft) + Double(xOffset)
                    let yc = Double(ptr[1 * cStride + a * nStride]) - Double(padTop)
                    let bw = Double(ptr[2 * cStride + a * nStride])
                    let bh = Double(ptr[3 * cStride + a * nStride])
                    let x1 = max(0.0, min(Double(origW), xc - bw * 0.5))
                    let y1 = max(0.0, min(Double(origH), yc - bh * 0.5))
                    let x2 = max(0.0, min(Double(origW), xc + bw * 0.5))
                    let y2 = max(0.0, min(Double(origH), yc + bh * 0.5))
                    results.append(RawBox(x1: x1, y1: y1, x2: x2, y2: y2, conf: Double(bestScore), label: classNames[bestCls]))
                }
            }
        } else {
            let ptr = multiArray.dataPointer.bindMemory(to: Float.self, capacity: multiArray.count)
            for a in 0..<nDim {
                var bestScore: Float = 0
                var bestCls: Int = -1
                for c in 0..<numClasses {
                    let v = ptr[(4 + c) * cStride + a * nStride]
                    if v > bestScore {
                        bestScore = v
                        bestCls = c
                    }
                }
                if bestScore >= minConfF && bestCls >= 0 {
                    let xc = Double(ptr[0 * cStride + a * nStride]) - Double(padLeft) + Double(xOffset)
                    let yc = Double(ptr[1 * cStride + a * nStride]) - Double(padTop)
                    let bw = Double(ptr[2 * cStride + a * nStride])
                    let bh = Double(ptr[3 * cStride + a * nStride])
                    let x1 = max(0.0, min(Double(origW), xc - bw * 0.5))
                    let y1 = max(0.0, min(Double(origH), yc - bh * 0.5))
                    let x2 = max(0.0, min(Double(origW), xc + bw * 0.5))
                    let y2 = max(0.0, min(Double(origH), yc + bh * 0.5))
                    results.append(RawBox(x1: x1, y1: y1, x2: x2, y2: y2, conf: Double(bestScore), label: classNames[bestCls]))
                }
            }
        }
        return results
    }

    public static func iou(_ a: RawBox, _ b: RawBox) -> Double {
        let xx1 = max(a.x1, b.x1)
        let yy1 = max(a.y1, b.y1)
        let xx2 = min(a.x2, b.x2)
        let yy2 = min(a.y2, b.y2)
        let w = max(0.0, xx2 - xx1)
        let h = max(0.0, yy2 - yy1)
        let inter = w * h
        if inter <= 0.0 { return 0.0 }
        let areaA = max(0.0, a.x2 - a.x1) * max(0.0, a.y2 - a.y1)
        let areaB = max(0.0, b.x2 - b.x1) * max(0.0, b.y2 - b.y1)
        return inter / max(1e-6, areaA + areaB - inter)
    }

    public static func classAwareNMS(boxes: [RawBox], iouThreshold: Double, maxDet: Int) -> [RawBox] {
        let sorted = boxes.sorted { $0.conf > $1.conf }
        var kept: [RawBox] = []
        kept.reserveCapacity(min(sorted.count, maxDet))
        for b in sorted {
            let overlaps = kept.contains { existing in
                existing.label == b.label && iou(existing, b) > iouThreshold
            }
            if !overlaps {
                kept.append(b)
                if kept.count >= maxDet {
                    break
                }
            }
        }
        return kept
    }
}
