import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import PDFKit
import Accelerate
import Vision
#if os(macOS)
import AppKit
#else
import UIKit
#endif

public struct DetectedSystem: Sendable {
    public var systemIdx: Int
    public var topLineY: Double
    public var centerY: Double
    public var staffSpace: Double
    public var xLeft: Int
    public var xRight: Int
    public var combScore: Double
    public var gutterDySamples: [Double]

    public init(
        systemIdx: Int,
        topLineY: Double,
        centerY: Double,
        staffSpace: Double,
        xLeft: Int,
        xRight: Int,
        combScore: Double,
        gutterDySamples: [Double] = []
    ) {
        self.systemIdx = systemIdx
        self.topLineY = topLineY
        self.centerY = centerY
        self.staffSpace = staffSpace
        self.xLeft = xLeft
        self.xRight = xRight
        self.combScore = combScore
        self.gutterDySamples = gutterDySamples
    }
}

public struct SlicedBar: Sendable {
    public var systemIdx: Int
    public var barIdx: Int
    public var xStartStrip: Int
    public var xEndStrip: Int
    public var cropGray: GrayImage
    public var staffCenterY: Double
    public var padLeft: Int

    public init(
        systemIdx: Int,
        barIdx: Int,
        xStartStrip: Int,
        xEndStrip: Int,
        cropGray: GrayImage,
        staffCenterY: Double,
        padLeft: Int
    ) {
        self.systemIdx = systemIdx
        self.barIdx = barIdx
        self.xStartStrip = xStartStrip
        self.xEndStrip = xEndStrip
        self.cropGray = cropGray
        self.staffCenterY = staffCenterY
        self.padLeft = padLeft
    }
}

public struct ConnectedComponentStat: Sendable {
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int
    public var area: Int
}

/// 8-bit single-channel grayscale buffer matching OpenCV `uint8` 2D arrays (`height x width`).
/// Uses exact BT.601 luminance (`0.299R + 0.587G + 0.114B`) without gamma distortion.
public struct GrayImage: Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]
    public var hasGutterShading: Bool

    public init(width: Int, height: Int, fill: UInt8 = 255, hasGutterShading: Bool = false) {
        self.width = width
        self.height = height
        self.pixels = [UInt8](repeating: fill, count: width * height)
        self.hasGutterShading = hasGutterShading
    }

    public init(width: Int, height: Int, pixels: [UInt8], hasGutterShading: Bool = false) {
        precondition(pixels.count == width * height)
        self.width = width
        self.height = height
        self.pixels = pixels
        self.hasGutterShading = hasGutterShading
    }

    public static func fromCGImage(_ cgImage: CGImage) -> GrayImage {
        let w = cgImage.width
        let h = cgImage.height
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        let colorSpace = cgImage.colorSpace?.model == .rgb ? cgImage.colorSpace! : CGColorSpaceCreateDeviceRGB()
        rgba.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            if let ctx = CGContext(
                data: base,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) {
                ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        var gray = [UInt8](repeating: 255, count: w * h)
        for i in 0..<(w * h) {
            let r = Int(rgba[i * 4 + 0])
            let g = Int(rgba[i * 4 + 1])
            let b = Int(rgba[i * 4 + 2])
            // Exact OpenCV BGR2GRAY fixed-point formula: (4899*R + 9617*G + 1868*B + 8192) >> 14
            let yVal = (4899 * r + 9617 * g + 1868 * b + 8192) >> 14
            gray[i] = UInt8(clamping: yVal)
        }
        return GrayImage(width: w, height: h, pixels: gray)
    }

    public static func load(from url: URL, pageNum: Int = 1, targetPDFHeight: Int = 2400) throws -> (image: GrayImage, totalPages: Int) {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            guard let doc = PDFDocument(url: url) else {
                throw NSError(domain: "PageSlicer", code: 10, userInfo: [NSLocalizedDescriptionKey: "Cannot open PDF: \(url.path)"])
            }
            let total = doc.pageCount
            guard pageNum >= 1 && pageNum <= total, let page = doc.page(at: pageNum - 1) else {
                throw NSError(domain: "PageSlicer", code: 11, userInfo: [NSLocalizedDescriptionKey: "Page \(pageNum) out of range 1..\(total)"])
            }
            let box = page.bounds(for: .mediaBox)
            let scale = CGFloat(targetPDFHeight) / max(1.0, box.height)
            let targetW = Int(max(1.0, round(box.width * scale)))
            let targetH = targetPDFHeight
            var rgba = [UInt8](repeating: 255, count: targetW * targetH * 4)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            rgba.withUnsafeMutableBytes { rawBuf in
                guard let base = rawBuf.baseAddress,
                      let ctx = CGContext(
                          data: base,
                          width: targetW,
                          height: targetH,
                          bitsPerComponent: 8,
                          bytesPerRow: targetW * 4,
                          space: colorSpace,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                      ) else { return }
                ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
                ctx.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))
                ctx.saveGState()
                ctx.scaleBy(x: scale, y: scale)
                ctx.translateBy(x: -box.origin.x, y: -box.origin.y)
                page.draw(with: .mediaBox, to: ctx)
                ctx.restoreGState()
            }
            var gray = [UInt8](repeating: 255, count: targetW * targetH)
            for i in 0..<(targetW * targetH) {
                let r = Int(rgba[i * 4 + 0])
                let g = Int(rgba[i * 4 + 1])
                let b = Int(rgba[i * 4 + 2])
                gray[i] = UInt8(clamping: (4899 * r + 9617 * g + 1868 * b + 8192) >> 14)
            }
            return (GrayImage(width: targetW, height: targetH, pixels: gray), total)
        } else {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                throw NSError(domain: "PageSlicer", code: 12, userInfo: [NSLocalizedDescriptionKey: "Cannot decode image: \(url.path)"])
            }
            var gray = fromCGImage(cgImg)
            if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
               let rawOri = props[kCGImagePropertyOrientation] as? UInt32,
               rawOri != 1 {
                gray = gray.applyingExifOrientation(rawOri)
            }
            return (gray, 1)
        }
    }

    /// Rotate 90 degrees clockwise (width <-> height).
    public func rotated90CW() -> GrayImage {
        let nw = height
        let nh = width
        var out = [UInt8](repeating: 255, count: nw * nh)
        for y in 0..<height {
            let srcRow = y * width
            let dx = (height - 1) - y
            for x in 0..<width {
                out[x * nw + dx] = pixels[srcRow + x]
            }
        }
        return GrayImage(width: nw, height: nh, pixels: out)
    }

    /// Rotate 90 degrees counter-clockwise (width <-> height).
    public func rotated90CCW() -> GrayImage {
        let nw = height
        let nh = width
        var out = [UInt8](repeating: 255, count: nw * nh)
        for y in 0..<height {
            let srcRow = y * width
            for x in 0..<width {
                let dy = (width - 1) - x
                out[dy * nw + y] = pixels[srcRow + x]
            }
        }
        return GrayImage(width: nw, height: nh, pixels: out)
    }

    /// Rotate 180 degrees.
    public func rotated180() -> GrayImage {
        let count = pixels.count
        var out = [UInt8](repeating: 255, count: count)
        for i in 0..<count {
            out[count - 1 - i] = pixels[i]
        }
        return GrayImage(width: width, height: height, pixels: out)
    }

    /// Mirror horizontally (left <-> right).
    public func flippedHorizontal() -> GrayImage {
        var out = [UInt8](repeating: 255, count: width * height)
        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                out[row + (width - 1 - x)] = pixels[row + x]
            }
        }
        return GrayImage(width: width, height: height, pixels: out)
    }

    /// Applies standard EXIF orientation tag (1..8) so camera JPEGs/HEICs always decode upright.
    public func applyingExifOrientation(_ orientation: UInt32) -> GrayImage {
        switch orientation {
        case 2: return flippedHorizontal()
        case 3: return rotated180()
        case 4: return rotated180().flippedHorizontal()
        case 5: return rotated90CW().flippedHorizontal()
        case 6: return rotated90CW()
        case 7: return rotated90CCW().flippedHorizontal()
        case 8: return rotated90CCW()
        default: return self
        }
    }

    public func toCGImage() -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceGray()
        var copy = pixels
        return copy.withUnsafeMutableBytes { rawBuf -> CGImage? in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return nil }
            return ctx.makeImage()
        }
    }

    public func writePNG(to url: URL) throws {
        guard let cgImg = toCGImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "PageSlicer", code: 13, userInfo: [NSLocalizedDescriptionKey: "Failed to write PNG: \(url.path)"])
        }
        CGImageDestinationAddImage(dest, cgImg, nil)
        CGImageDestinationFinalize(dest)
    }

    public func writeStripBarlinesPNG(barlineXs: [Int], staffCenterY: Double, to url: URL) throws {
        guard let baseImg = toCGImage() else {
            try writePNG(to: url)
            return
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            try writePNG(to: url)
            return
        }
        ctx.draw(baseImg, in: CGRect(x: 0, y: 0, width: width, height: height))
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1.0, y: -1.0)
        ctx.setStrokeColor(red: 0.90, green: 0.08, blue: 0.08, alpha: 1.0)
        ctx.setLineWidth(3.0)
        let yTop = CGFloat(max(8.0, staffCenterY - 125.0))
        let yBot = CGFloat(min(Double(height - 8), staffCenterY + 95.0))
        for bx in barlineXs {
            let x = CGFloat(bx)
            ctx.move(to: CGPoint(x: x, y: yTop))
            ctx.addLine(to: CGPoint(x: x, y: yBot))
            ctx.strokePath()
        }
        ctx.restoreGState()
        guard let outImg = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "PageSlicer", code: 14, userInfo: [NSLocalizedDescriptionKey: "Failed to write strip PNG: \(url.path)"])
        }
        CGImageDestinationAddImage(dest, outImg, nil)
        CGImageDestinationFinalize(dest)
    }

    public func writeAnnotatedPredPNG(annotations: [BarAnnotation], to url: URL) throws {
        guard let baseImg = toCGImage() else {
            try writePNG(to: url)
            return
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            try writePNG(to: url)
            return
        }
        ctx.draw(baseImg, in: CGRect(x: 0, y: 0, width: width, height: height))

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 11.0, nil)
        for ann in annotations {
            let lbl = ann.label
            let (r, g, b): (CGFloat, CGFloat, CGFloat)
            if lbl.hasPrefix("notehead_") {
                (r, g, b) = (0.86, 0.12, 0.12)
            } else if lbl == "stem" {
                (r, g, b) = (0.10, 0.36, 0.85)
            } else if lbl == "beam" || lbl.hasPrefix("flag_") {
                (r, g, b) = (0.12, 0.62, 0.16)
            } else if lbl.hasPrefix("tuplet_") || lbl == "tempo_mark" || lbl.hasPrefix("time_sig_") || lbl == "drum_clef" {
                (r, g, b) = (0.55, 0.12, 0.68)
            } else if lbl == "accent" || lbl == "augmentation_dot" || lbl == "open_hh" || lbl.hasPrefix("ghost_paren") {
                (r, g, b) = (0.78, 0.36, 0.05)
            } else if lbl.hasPrefix("tremolo_") || lbl == "buzz_z" || lbl == "tie" || lbl.hasPrefix("rest_") {
                (r, g, b) = (0.04, 0.56, 0.68)
            } else {
                (r, g, b) = (0.72, 0.64, 0.05)
            }

            let x1 = CGFloat(ann.coordinates.x - ann.coordinates.width / 2.0)
            let y1Top = CGFloat(ann.coordinates.y - ann.coordinates.height / 2.0)
            let wBox = CGFloat(ann.coordinates.width)
            let hBox = CGFloat(ann.coordinates.height)
            let cgY = CGFloat(height) - y1Top - hBox

            ctx.setStrokeColor(red: r, green: g, blue: b, alpha: 0.92)
            ctx.setLineWidth(2.2)
            ctx.stroke(CGRect(x: x1, y: cgY, width: wBox, height: hBox))

            let shortLbl = lbl
                .replacingOccurrences(of: "notehead_", with: "")
                .replacingOccurrences(of: "tuplet_", with: "tup")
                .replacingOccurrences(of: "tremolo_", with: "trem")
                .replacingOccurrences(of: "augmentation_dot", with: "dot")
            let textStr = String(format: "%@ %.2f", shortLbl, ann.confidence)
            let color = CGColor(colorSpace: colorSpace, components: [r, g, b, 0.95])!
            let attrs: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: color
            ]
            if let attrStr = CFAttributedStringCreate(nil, textStr as CFString, attrs as CFDictionary) {
                let line = CTLineCreateWithAttributedString(attrStr)
                ctx.textMatrix = .identity
                let textY = min(CGFloat(height - 12), cgY + hBox + 3.0)
                ctx.textPosition = CGPoint(x: max(2.0, x1), y: textY)
                CTLineDraw(line, ctx)
            }
        }

        guard let outImg = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "PageSlicer", code: 15, userInfo: [NSLocalizedDescriptionKey: "Failed to write pred PNG: \(url.path)"])
        }
        CGImageDestinationAddImage(dest, outImg, nil)
        CGImageDestinationFinalize(dest)
    }

    public func crop(x0: Int, y0: Int, x1: Int, y1: Int, padTop: Int = 0, padBot: Int = 0, padLeft: Int = 0, padRight: Int = 0) -> GrayImage {
        let cx0 = max(0, min(width, x0))
        let cy0 = max(0, min(height, y0))
        let cx1 = max(cx0, min(width, x1))
        let cy1 = max(cy0, min(height, y1))
        let subW = cx1 - cx0
        let subH = cy1 - cy0
        let outW = padLeft + subW + padRight
        let outH = padTop + subH + padBot
        var out = [UInt8](repeating: 255, count: outW * outH)
        for y in 0..<subH {
            let srcRow = (cy0 + y) * width + cx0
            let dstRow = (padTop + y) * outW + padLeft
            for x in 0..<subW {
                out[dstRow + x] = pixels[srcRow + x]
            }
        }
        return GrayImage(width: outW, height: outH, pixels: out)
    }

    /// Resizes using exact 2D box area-integration (`cv2.INTER_AREA`) when downscaling
    /// and `vImageScale_Planar8` (`kvImageHighQualityResampling`) when upscaling.
    public func resize(targetW: Int, targetH: Int) -> GrayImage {
        guard targetW > 0 && targetH > 0 else { return GrayImage(width: 1, height: 1) }
        if targetW == width && targetH == height { return self }

        if targetW <= width && targetH <= height {
            let scaleX = Double(width) / Double(targetW)
            let scaleY = Double(height) / Double(targetH)
            var dstPixels = [UInt8](repeating: 255, count: targetW * targetH)
            for dy in 0..<targetH {
                let sy0 = Double(dy) * scaleY
                let sy1 = Double(dy + 1) * scaleY
                let iy0 = Int(floor(sy0))
                let iy1 = min(height, Int(ceil(sy1)))
                let rowOff = dy * targetW
                for dx in 0..<targetW {
                    let sx0 = Double(dx) * scaleX
                    let sx1 = Double(dx + 1) * scaleX
                    let ix0 = Int(floor(sx0))
                    let ix1 = min(width, Int(ceil(sx1)))
                    var sum = 0.0
                    var weightSum = 0.0
                    for sy in iy0..<iy1 {
                        let wy = min(Double(sy + 1), sy1) - max(Double(sy), sy0)
                        if wy <= 0 { continue }
                        let srcRow = sy * width
                        for sx in ix0..<ix1 {
                            let wx = min(Double(sx + 1), sx1) - max(Double(sx), sx0)
                            if wx <= 0 { continue }
                            let w = wx * wy
                            sum += Double(pixels[srcRow + sx]) * w
                            weightSum += w
                        }
                    }
                    dstPixels[rowOff + dx] = UInt8(clamping: Int(round(sum / max(1e-9, weightSum))))
                }
            }
            return GrayImage(width: targetW, height: targetH, pixels: dstPixels)
        }

        var srcPixels = pixels
        var dstPixels = [UInt8](repeating: 255, count: targetW * targetH)
        srcPixels.withUnsafeMutableBytes { srcRaw in
            dstPixels.withUnsafeMutableBytes { dstRaw in
                var srcBuf = vImage_Buffer(
                    data: srcRaw.baseAddress!,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: width
                )
                var dstBuf = vImage_Buffer(
                    data: dstRaw.baseAddress!,
                    height: vImagePixelCount(targetH),
                    width: vImagePixelCount(targetW),
                    rowBytes: targetW
                )
                vImageScale_Planar8(&srcBuf, &dstBuf, nil, vImage_Flags(kvImageHighQualityResampling))
            }
        }
        return GrayImage(width: targetW, height: targetH, pixels: dstPixels)
    }

    public func meanInRect(x0: Int, y0: Int, x1: Int, y1: Int) -> Double {
        let cx0 = max(0, min(width, x0))
        let cy0 = max(0, min(height, y0))
        let cx1 = max(cx0, min(width, x1))
        let cy1 = max(cy0, min(height, y1))
        let count = (cx1 - cx0) * (cy1 - cy0)
        guard count > 0 else { return 255.0 }
        var sum = 0
        for y in cy0..<cy1 {
            let row = y * width
            for x in cx0..<cx1 {
                sum += Int(pixels[row + x])
            }
        }
        return Double(sum) / Double(count)
    }

    public func darkFractionInRect(x0: Int, y0: Int, x1: Int, y1: Int, threshold: UInt8) -> Double {
        let cx0 = max(0, min(width, x0))
        let cy0 = max(0, min(height, y0))
        let cx1 = max(cx0, min(width, x1))
        let cy1 = max(cy0, min(height, y1))
        let count = (cx1 - cx0) * (cy1 - cy0)
        guard count > 0 else { return 0.0 }
        var dark = 0
        for y in cy0..<cy1 {
            let row = y * width
            for x in cx0..<cx1 {
                if pixels[row + x] < threshold {
                    dark += 1
                }
            }
        }
        return Double(dark) / Double(count)
    }

    public func columnMinPercentile90(x0: Int, y0: Int, x1: Int, y1: Int) -> Double {
        let cx0 = max(0, min(width, x0))
        let cy0 = max(0, min(height, y0))
        let cx1 = max(cx0, min(width, x1))
        let cy1 = max(cy0, min(height, y1))
        guard cx1 > cx0 && cy1 > cy0 else { return 255.0 }
        var colMins: [Double] = []
        colMins.reserveCapacity(cx1 - cx0)
        for x in cx0..<cx1 {
            var m: UInt8 = 255
            for y in cy0..<cy1 {
                let v = pixels[y * width + x]
                if v < m { m = v }
            }
            colMins.append(Double(m))
        }
        colMins.sort()
        let idx = (colMins.count - 1) * 90
        let lo = idx / 100
        let rem = Double(idx % 100) / 100.0
        if lo + 1 < colMins.count {
            return colMins[lo] * (1.0 - rem) + colMins[lo + 1] * rem
        }
        return colMins[lo]
    }

    /// 8-connected components labeler replacing `cv2.connectedComponentsWithStats` inside a horizontal band `[y0..y1]`.
    public func connectedComponentsInBand(y0: Int, y1: Int, darkThreshold: UInt8) -> [ConnectedComponentStat] {
        let cy0 = max(0, min(height, y0))
        let cy1 = max(cy0, min(height, y1))
        let bandH = cy1 - cy0
        guard bandH > 0 && width > 0 else { return [] }

        var visited = [Bool](repeating: false, count: width * bandH)
        var results: [ConnectedComponentStat] = []
        var queue: [(Int, Int)] = []
        queue.reserveCapacity(256)

        for ry in 0..<bandH {
            let absY = cy0 + ry
            for rx in 0..<width {
                let idx = ry * width + rx
                if visited[idx] { continue }
                visited[idx] = true
                if pixels[absY * width + rx] >= darkThreshold { continue }

                queue.removeAll(keepingCapacity: true)
                queue.append((rx, ry))
                var head = 0
                var minX = rx, maxX = rx
                var minY = ry, maxY = ry
                var area = 0

                while head < queue.count {
                    let (cx, cy) = queue[head]
                    head += 1
                    area += 1
                    if cx < minX { minX = cx }
                    if cx > maxX { maxX = cx }
                    if cy < minY { minY = cy }
                    if cy > maxY { maxY = cy }

                    for dy in -1...1 {
                        let ny = cy + dy
                        if ny < 0 || ny >= bandH { continue }
                        let absNY = cy0 + ny
                        for dx in -1...1 {
                            if dx == 0 && dy == 0 { continue }
                            let nx = cx + dx
                            if nx < 0 || nx >= width { continue }
                            let nIdx = ny * width + nx
                            if !visited[nIdx] {
                                visited[nIdx] = true
                                if pixels[absNY * width + nx] < darkThreshold {
                                    queue.append((nx, ny))
                                }
                            }
                        }
                    }
                }
                results.append(
                    ConnectedComponentStat(
                        x: minX,
                        y: minY,
                        w: maxX - minX + 1,
                        h: maxY - minY + 1,
                        area: area
                    )
                )
            }
        }
        return results
    }

    /// Pass-2 Unsharp Mask (`GaussianBlur(sigma=2.2)` + `2.8*gray - 1.8*blur` + power-law gamma `1.65`)
    /// matching `page_slicer.py` L1031-1035.
    public func unsharpMaskAndGamma(sigma: Double = 2.2, amount: Double = 1.8, lo: Double = 110.0, hi: Double = 230.0, gamma: Double = 1.65) -> GrayImage {
        let radius = max(1, Int(ceil(sigma * 3.0)))
        var kernel = [Float](repeating: 0, count: 2 * radius + 1)
        var kSum: Float = 0
        for i in -radius...radius {
            let w = Float(exp(-Double(i * i) / (2.0 * sigma * sigma)))
            kernel[i + radius] = w
            kSum += w
        }
        for i in 0..<kernel.count { kernel[i] /= kSum }

        var horiz = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                var acc: Float = 0
                for k in -radius...radius {
                    let sx = max(0, min(width - 1, x + k))
                    acc += Float(pixels[row + sx]) * kernel[k + radius]
                }
                horiz[row + x] = acc
            }
        }

        var out = [UInt8](repeating: 255, count: width * height)
        let gainOrig = Float(1.0 + amount)
        let gainBlur = Float(amount)
        let invSpan = Float(1.0 / max(1.0, hi - lo))
        let loF = Float(lo)
        let gammaF = Float(gamma)

        for y in 0..<height {
            for x in 0..<width {
                var blur: Float = 0
                for k in -radius...radius {
                    let sy = max(0, min(height - 1, y + k))
                    blur += horiz[sy * width + x] * kernel[k + radius]
                }
                let orig = Float(pixels[y * width + x])
                let unsharp = max(0.0, min(255.0, gainOrig * orig - gainBlur * blur))
                let norm = max(0.0, min(1.0, (unsharp - loF) * invSpan))
                let boosted = powf(norm, gammaF) * 255.0
                out[y * width + x] = UInt8(clamping: Int(round(boosted)))
            }
        }
        return GrayImage(width: width, height: height, pixels: out)
    }
}

/// Native Swift Page Normalizer, Staff Detector & Barline Slicer (`PageSlicer.swift`).
/// Direct translation of `pipeline/page_slicer.py` (L169-764).
public enum PageSlicer {
    public static let staffSpacePx: Double = 20.0
    public static let cropHeightPx: Int = 320
    public static let staffCenterY: Int = 172
    public static let strideMultiple: Int = 32

    // MARK: - 1. Illumination Flatten (`page_slicer.py` L169-184) + Shading-Gated Gutter Follower

    /// Sub-millisecond normalized-thumbnail shading gate that detects bound-book spine gutter
    /// illumination falloff or broad optical cast shadows on white/cream music paper while
    /// leaving born-digital PDFs, clean flatbed scans, and dark cover art on the exact fast path.
    public static func hasOpticalShadingOrGutterShadow(_ rawGray: GrayImage) -> Bool {
        let w = rawGray.width
        let h = rawGray.height
        guard w >= 120 && h >= 120 else { return false }

        let tw = 420
        let th = max(240, min(720, Int(round(420.0 * Double(h) / Double(w)))))
        let thumb = rawGray.resize(targetW: tw, targetH: th)

        var src = thumb.pixels
        var dilated = [UInt8](repeating: 255, count: tw * th)
        var bg = [UInt8](repeating: 255, count: tw * th)
        let kSize = vImagePixelCount(15)

        src.withUnsafeMutableBytes { sRaw in
            dilated.withUnsafeMutableBytes { dRaw in
                bg.withUnsafeMutableBytes { bRaw in
                    var sBuf = vImage_Buffer(data: sRaw.baseAddress!, height: vImagePixelCount(th), width: vImagePixelCount(tw), rowBytes: tw)
                    var dBuf = vImage_Buffer(data: dRaw.baseAddress!, height: vImagePixelCount(th), width: vImagePixelCount(tw), rowBytes: tw)
                    var bBuf = vImage_Buffer(data: bRaw.baseAddress!, height: vImagePixelCount(th), width: vImagePixelCount(tw), rowBytes: tw)
                    vImageMax_Planar8(&sBuf, &dBuf, nil, 0, 0, kSize, kSize, vImage_Flags(kvImageEdgeExtend))
                    vImageMin_Planar8(&dBuf, &bBuf, nil, 0, 0, kSize, kSize, vImage_Flags(kvImageEdgeExtend))
                }
            }
        }

        let y0 = Int(Double(th) * 0.08)
        let y1 = max(y0 + 16, Int(Double(th) * 0.92))
        let xPad = max(5, Int(round(Double(tw) * 0.014)))
        guard tw - xPad > xPad + 16 else { return false }

        let cy0 = Int(Double(th) * 0.10)
        let cy1 = max(cy0 + 8, Int(Double(th) * 0.90))
        let cx0 = Int(Double(tw) * 0.22)
        let cx1 = max(cx0 + 8, Int(Double(tw) * 0.78))
        var coreHist = [Int](repeating: 0, count: 256)
        var coreCount = 0
        for y in cy0..<cy1 {
            let row = y * tw
            for x in cx0..<cx1 {
                coreHist[Int(bg[row + x])] += 1
                coreCount += 1
            }
        }
        guard coreCount > 0 else { return false }

        @inline(__always)
        func percentileFromHist(_ hist: [Int], total: Int, p: Double) -> Double {
            let target = max(0, min(total - 1, Int(Double(total) * p)))
            var acc = 0
            for v in 0..<256 {
                acc += hist[v]
                if acc > target { return Double(v) }
            }
            return 255.0
        }

        let coreMed = percentileFromHist(coreHist, total: coreCount, p: 0.50)
        let coreP80 = percentileFromHist(coreHist, total: coreCount, p: 0.80)
        if coreP80 < 215.0 || coreMed < 200.0 {
            return false
        }

        let spanH = y1 - y0
        var colMed = [Double](repeating: 255.0, count: tw)
        var pureWhiteCount = 0
        let roiTotal = spanH * (tw - 2 * xPad)
        var colHist = [Int](repeating: 0, count: 256)

        for x in xPad..<(tw - xPad) {
            for i in 0..<256 { colHist[i] = 0 }
            for y in y0..<y1 {
                let v = Int(bg[y * tw + x])
                colHist[v] += 1
                if v >= 252 { pureWhiteCount += 1 }
            }
            colMed[x] = percentileFromHist(colHist, total: spanH, p: 0.50)
        }

        var minInnerCol = 255.0
        for x in xPad..<(tw - xPad) {
            if colMed[x] < minInnerCol { minInnerCol = colMed[x] }
        }
        if Double(pureWhiteCount) / Double(max(1, roiTotal)) >= 0.975 && minInnerCol >= 242.0 {
            return false
        }

        let shadeHi = coreP80 - 22.0
        let shadeHiInt = Int(shadeHi)
        let leftEnd = max(xPad + 1, Int(Double(tw) * 0.26))
        let rightStart = min(tw - xPad - 1, Int(Double(tw) * 0.74))

        var minMarginMed = 255.0
        var minShadedMed = 255.0
        var maxShadedMed = 0.0
        var shadedColCount = 0
        var smoothColSum = 0.0

        func inspectMarginColumn(_ x: Int) {
            let m = colMed[x]
            if m < minMarginMed { minMarginMed = m }
            if m >= 60.0 && m <= shadeHi {
                shadedColCount += 1
                if m < minShadedMed { minShadedMed = m }
                if m > maxShadedMed { maxShadedMed = m }
                var smoothRows = 0
                for y in y0..<y1 {
                    let idx = y * tw + x
                    let bv = Int(bg[idx])
                    let tv = Int(src[idx])
                    if bv >= 60 && bv <= shadeHiInt && abs(tv - bv) <= 14 {
                        smoothRows += 1
                    }
                }
                smoothColSum += Double(smoothRows) / Double(spanH)
            }
        }

        for x in xPad..<leftEnd { inspectMarginColumn(x) }
        for x in rightStart..<(tw - xPad) { inspectMarginColumn(x) }

        let meanSmoothCol = shadedColCount > 0 ? (smoothColSum / Double(shadedColCount)) : 0.0
        let shadedGradientSpan = shadedColCount > 0 ? (maxShadedMed - minShadedMed) : 0.0
        if (coreP80 - minMarginMed) >= 32.0
            && shadedColCount >= 4
            && shadedGradientSpan >= 10.0
            && meanSmoothCol >= 0.35
        {
            return true
        }

        return false
    }

    private static func flattenGutterShadedPage(_ gray: GrayImage) -> GrayImage {
        let w = gray.width
        let h = gray.height
        let w4 = max(32, w / 4)
        let h4 = max(32, h / 4)
        var s4 = gray.resize(targetW: w4, targetH: h4).pixels
        var lmax4 = [UInt8](repeating: 255, count: w4 * h4)
        s4.withUnsafeMutableBytes { sRaw in
            lmax4.withUnsafeMutableBytes { dRaw in
                var sBuf = vImage_Buffer(data: sRaw.baseAddress!, height: vImagePixelCount(h4), width: vImagePixelCount(w4), rowBytes: w4)
                var dBuf = vImage_Buffer(data: dRaw.baseAddress!, height: vImagePixelCount(h4), width: vImagePixelCount(w4), rowBytes: w4)
                vImageMax_Planar8(&sBuf, &dBuf, nil, 0, 0, 9, 9, vImage_Flags(kvImageEdgeExtend))
            }
        }

        // Mask dark scanner bezel / binding crevice connected to outer frame (< 80)
        var out4 = [Bool](repeating: false, count: w4 * h4)
        var queue: [Int] = []
        func trySeed(_ x: Int, _ y: Int) {
            let idx = y * w4 + x
            if !out4[idx] && lmax4[idx] < 80 {
                out4[idx] = true
                queue.append(idx)
            }
        }
        for x in 0..<w4 { trySeed(x, 0); trySeed(x, h4 - 1) }
        for y in 0..<h4 { trySeed(0, y); trySeed(w4 - 1, y) }
        var qHead = 0
        while qHead < queue.count {
            let c = queue[qHead]
            qHead += 1
            let cx = c % w4, cy = c / w4
            if cx > 0 { trySeed(cx - 1, cy) }
            if cx + 1 < w4 { trySeed(cx + 1, cy) }
            if cy > 0 { trySeed(cx, cy - 1) }
            if cy + 1 < h4 { trySeed(cx, cy + 1) }
        }

        var dil4 = out4
        if !queue.isEmpty {
            for y in 0..<h4 {
                for x in 0..<w4 where out4[y * w4 + x] {
                    for dy in -2...2 {
                        let ny = min(h4 - 1, max(0, y + dy))
                        for dx in -2...2 {
                            let nx = min(w4 - 1, max(0, x + dx))
                            dil4[ny * w4 + nx] = true
                        }
                    }
                }
            }
        }

        var outsideFull = [Bool](repeating: false, count: w * h)
        var filled = gray.pixels
        if !queue.isEmpty {
            let sx4 = Double(w4) / Double(w)
            let sy4 = Double(h4) / Double(h)
            for y in 0..<h {
                let my = min(h4 - 1, Int(Double(y) * sy4))
                let row = y * w
                var firstValid: UInt8 = 220
                var found = false
                for x in 0..<w {
                    let mx = min(w4 - 1, Int(Double(x) * sx4))
                    let isOut = dil4[my * w4 + mx]
                    outsideFull[row + x] = isOut
                    if !isOut && !found {
                        firstValid = filled[row + x]
                        found = true
                    }
                }
                if found {
                    var last = firstValid
                    for x in 0..<w {
                        if outsideFull[row + x] { filled[row + x] = last } else { last = filled[row + x] }
                    }
                    for x in stride(from: w - 1, through: 0, by: -1) {
                        if outsideFull[row + x] { filled[row + x] = last } else { last = filled[row + x] }
                    }
                }
            }
        }

        let w2 = max(32, w / 2)
        let h2 = max(32, h / 2)
        var s2 = GrayImage(width: w, height: h, pixels: filled).resize(targetW: w2, targetH: h2).pixels
        var d2 = [UInt8](repeating: 255, count: w2 * h2)
        var c2 = [UInt8](repeating: 255, count: w2 * h2)
        var b2 = [UInt8](repeating: 255, count: w2 * h2)
        let kMorph = vImagePixelCount(max(25, Int(round(Double(h2) * 0.026)) | 1))
        let kBox = UInt32(max(13, Int(round(Double(h2) * 0.014)) | 1))

        s2.withUnsafeMutableBytes { sRaw in
            d2.withUnsafeMutableBytes { dRaw in
                c2.withUnsafeMutableBytes { cRaw in
                    b2.withUnsafeMutableBytes { bRaw in
                        var sBuf = vImage_Buffer(data: sRaw.baseAddress!, height: vImagePixelCount(h2), width: vImagePixelCount(w2), rowBytes: w2)
                        var dBuf = vImage_Buffer(data: dRaw.baseAddress!, height: vImagePixelCount(h2), width: vImagePixelCount(w2), rowBytes: w2)
                        var cBuf = vImage_Buffer(data: cRaw.baseAddress!, height: vImagePixelCount(h2), width: vImagePixelCount(w2), rowBytes: w2)
                        var bBuf = vImage_Buffer(data: bRaw.baseAddress!, height: vImagePixelCount(h2), width: vImagePixelCount(w2), rowBytes: w2)
                        vImageMax_Planar8(&sBuf, &dBuf, nil, 0, 0, kMorph, kMorph, vImage_Flags(kvImageEdgeExtend))
                        vImageMin_Planar8(&dBuf, &cBuf, nil, 0, 0, kMorph, kMorph, vImage_Flags(kvImageEdgeExtend))
                        vImageBoxConvolve_Planar8(&cBuf, &bBuf, nil, 0, 0, kBox, kBox, 0, vImage_Flags(kvImageEdgeExtend))
                    }
                }
            }
        }

        let envFull = GrayImage(width: w2, height: h2, pixels: b2).resize(targetW: w, targetH: h).pixels
        let edgeCutX = max(8, Int(round(Double(w) * 0.025)))

        var normBuf = [Float](repeating: 255.0, count: w * h)
        for y in 0..<h {
            let row = y * w
            for x in 0..<w {
                let idx = row + x
                if outsideFull[idx] || ((x < edgeCutX || x >= w - edgeCutX) && envFull[idx] < 135) {
                    normBuf[idx] = 255.0
                    continue
                }
                let g = Float(gray.pixels[idx])
                let bg = max(48.0, Float(envFull[idx]))
                normBuf[idx] = max(0.0, min(255.0, (g / bg) * 255.0))
            }
        }

        var out = [UInt8](repeating: 255, count: w * h)
        for y in 0..<h {
            let row = y * w
            let rowUp = max(0, y - 1) * w
            let rowDn = min(h - 1, y + 1) * w
            for x in 0..<w {
                let idx = row + x
                var n1 = normBuf[idx]
                if n1 < 236.0 {
                    let nbr = 0.5 * (normBuf[rowUp + x] + normBuf[rowDn + x])
                    n1 = max(0.0, min(255.0, n1 - 0.35 * (nbr - n1)))
                }
                let norm1U8 = Float(UInt8(n1))
                let norm2 = max(0.0, min(255.0, (norm1U8 - 20.0) * (255.0 / 220.0)))
                out[idx] = UInt8(norm2)
            }
        }
        return GrayImage(width: w, height: h, pixels: out, hasGutterShading: true)
    }

    public static func normalizeIllumination(_ gray: GrayImage) -> GrayImage {
        let w = gray.width
        let h = gray.height
        guard w > 0 && h > 0 else { return gray }
        if hasOpticalShadingOrGutterShadow(gray) {
            return flattenGutterShadedPage(gray)
        }

        // Fast 61x61 morphological closing via 4x downsampled 15x15 elliptical closing + bilinear upsample
        // (or exact 61x61 separable max-then-min using vImageMax_Planar8 / vImageMin_Planar8!)
        var dilated = [UInt8](repeating: 255, count: w * h)
        var closed = [UInt8](repeating: 255, count: w * h)
        var srcCopy = gray.pixels
        let kSize = vImagePixelCount(61)

        srcCopy.withUnsafeMutableBytes { srcRaw in
            dilated.withUnsafeMutableBytes { dilRaw in
                closed.withUnsafeMutableBytes { clsRaw in
                    var srcBuf = vImage_Buffer(data: srcRaw.baseAddress!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                    var dilBuf = vImage_Buffer(data: dilRaw.baseAddress!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                    var clsBuf = vImage_Buffer(data: clsRaw.baseAddress!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                    vImageMax_Planar8(&srcBuf, &dilBuf, nil, 0, 0, kSize, kSize, vImage_Flags(kvImageEdgeExtend))
                    vImageMin_Planar8(&dilBuf, &clsBuf, nil, 0, 0, kSize, kSize, vImage_Flags(kvImageEdgeExtend))
                }
            }
        }

        var out = [UInt8](repeating: 255, count: w * h)
        for i in 0..<(w * h) {
            let g = Float(gray.pixels[i])
            let bg = Float(max(180, Int(closed[i])))
            let norm1 = max(0.0, min(255.0, (g / bg) * 255.0))
            let norm1U8 = Float(UInt8(norm1))
            let norm2 = max(0.0, min(255.0, (norm1U8 - 20.0) * (255.0 / 220.0)))
            out[i] = UInt8(norm2)
        }
        return GrayImage(width: w, height: h, pixels: out)
    }

    // MARK: - 2. Deskew Page (`page_slicer.py` L186-226)

    public static func deskewPage(_ gray: GrayImage, maxAngleDeg: Double = 1.5, stepDeg: Double = 0.05) -> (image: GrayImage, angleDeg: Double) {
        let w = gray.width
        let h = gray.height
        let x0 = Int(Double(w) * (gray.hasGutterShading ? 0.16 : 0.10))
        let x1 = Int(Double(w) * (gray.hasGutterShading ? 0.84 : 0.90))
        let y0 = Int(Double(h) * (gray.hasGutterShading ? 0.12 : 0.08))
        let y1 = Int(Double(h) * (gray.hasGutterShading ? 0.88 : 0.92))
        let subW = max(4, x1 - x0)
        let subH = max(4, y1 - y0)
        let sw = subW / 4
        let sh = subH / 4
        guard sw > 4 && sh > 4 else { return (gray, 0.0) }

        // 4x4 area-averaged binary ink (`gray < 165`); preserve 1px thin staff density when gutter-shaded
        var inkSmall = [Float](repeating: 0, count: sw * sh)
        for sy in 0..<sh {
            for sx in 0..<sw {
                var sum = 0
                for dy in 0..<4 {
                    let row = (y0 + sy * 4 + dy) * w + (x0 + sx * 4)
                    for dx in 0..<4 {
                        if gray.pixels[row + dx] < 165 {
                            sum += 1
                        }
                    }
                }
                if gray.hasGutterShading {
                    inkSmall[sy * sw + sx] = Float(sum) / 16.0
                } else {
                    // `cv2.resize` on `uint8` rounds `(sum / 16.0)` to `0` or `1` (`>= 8 / 16`)
                    inkSmall[sy * sw + sx] = sum >= 8 ? 1.0 : 0.0
                }
            }
        }

        let cx = Double(sw) * 0.5
        let cy = Double(sh) * 0.5
        var bestAngle = 0.0
        var bestScore = -1.0
        let searchMaxDeg = gray.hasGutterShading ? max(maxAngleDeg, 2.5) : maxAngleDeg

        var angle = -searchMaxDeg
        while angle <= searchMaxDeg + 1e-6 {
            let rad = angle * .pi / 180.0
            let cosA = cos(rad)
            let sinA = sin(rad)
            var score = 0.0

            for y in 0..<sh {
                let dy = Double(y) - cy
                var rowSum = 0.0
                for x in 0..<sw {
                    let dx = Double(x) - cx
                    // Inverse mapping for `getRotationMatrix2D(center, angle, 1.0)`
                    let srcX = cx + dx * cosA - dy * sinA
                    let srcY = cy + dx * sinA + dy * cosA
                    let ix = Int(floor(srcX))
                    let iy = Int(floor(srcY))
                    if ix >= 0 && ix + 1 < sw && iy >= 0 && iy + 1 < sh {
                        let fx = Float(srcX - Double(ix))
                        let fy = Float(srcY - Double(iy))
                        let v00 = inkSmall[iy * sw + ix]
                        let v10 = inkSmall[iy * sw + ix + 1]
                        let v01 = inkSmall[(iy + 1) * sw + ix]
                        let v11 = inkSmall[(iy + 1) * sw + ix + 1]
                        let val = (1 - fy) * ((1 - fx) * v00 + fx * v10) + fy * ((1 - fx) * v01 + fx * v11)
                        rowSum += Double(val)
                    }
                }
                let mean = rowSum / Double(sw)
                score += mean * mean * mean
            }

            if score > bestScore {
                bestScore = score
                bestAngle = angle
            }
            angle += stepDeg
        }

        if abs(bestAngle) < 0.03 {
            return (gray, 0.0)
        }

        // Rotate full-resolution grayscale image by `bestAngle` using bicubic (Catmull-Rom) interpolation matching `cv2.INTER_CUBIC`
        let rad = bestAngle * .pi / 180.0
        let cosA = cos(rad)
        let sinA = sin(rad)
        let fcx = Double(w) * 0.5
        let fcy = Double(h) * 0.5
        var rotated = [UInt8](repeating: 255, count: w * h)

        @inline(__always)
        func cubicWeight(_ x: Double) -> Double {
            let ax = abs(x)
            let a = -0.75 // OpenCV INTER_CUBIC parameter a = -0.75
            if ax <= 1.0 {
                return ((a + 2.0) * ax - (a + 3.0)) * ax * ax + 1.0
            } else if ax < 2.0 {
                return (((ax - 5.0) * ax + 8.0) * ax - 4.0) * a
            }
            return 0.0
        }

        for y in 0..<h {
            let dy = Double(y) - fcy
            let rowOff = y * w
            for x in 0..<w {
                let dx = Double(x) - fcx
                let srcX = fcx + dx * cosA - dy * sinA
                let srcY = fcy + dx * sinA + dy * cosA
                let ix = Int(floor(srcX))
                let iy = Int(floor(srcY))
                if ix >= 1 && ix + 2 < w && iy >= 1 && iy + 2 < h {
                    let fx = srcX - Double(ix)
                    let fy = srcY - Double(iy)
                    let wx0 = cubicWeight(fx + 1.0)
                    let wx1 = cubicWeight(fx)
                    let wx2 = cubicWeight(1.0 - fx)
                    let wx3 = cubicWeight(2.0 - fx)
                    let wy0 = cubicWeight(fy + 1.0)
                    let wy1 = cubicWeight(fy)
                    let wy2 = cubicWeight(1.0 - fy)
                    let wy3 = cubicWeight(2.0 - fy)

                    @inline(__always)
                    func sampleRow(_ r: Int) -> Double {
                        let base = r * w + ix
                        return Double(gray.pixels[base - 1]) * wx0
                            + Double(gray.pixels[base]) * wx1
                            + Double(gray.pixels[base + 1]) * wx2
                            + Double(gray.pixels[base + 2]) * wx3
                    }

                    let val = sampleRow(iy - 1) * wy0
                        + sampleRow(iy) * wy1
                        + sampleRow(iy + 1) * wy2
                        + sampleRow(iy + 2) * wy3
                    rotated[rowOff + x] = UInt8(clamping: Int(round(val)))
                } else if ix >= 0 && ix + 1 < w && iy >= 0 && iy + 1 < h {
                    let fx = srcX - Double(ix)
                    let fy = srcY - Double(iy)
                    let v00 = Double(gray.pixels[iy * w + ix])
                    let v10 = Double(gray.pixels[iy * w + ix + 1])
                    let v01 = Double(gray.pixels[(iy + 1) * w + ix])
                    let v11 = Double(gray.pixels[(iy + 1) * w + ix + 1])
                    let val = (1.0 - fy) * ((1.0 - fx) * v00 + fx * v10) + fy * ((1.0 - fx) * v01 + fx * v11)
                    rotated[rowOff + x] = UInt8(clamping: Int(round(val)))
                }
            }
        }
        return (GrayImage(width: w, height: h, pixels: rotated, hasGutterShading: gray.hasGutterShading), bestAngle)
    }

    // MARK: - 3. 5-Line Comb Filter System & Scale Detection (`page_slicer.py` L229-488)

    public static func detectSystems(_ gray: GrayImage) -> (systems: [DetectedSystem], staffSpace: Double) {
        let w = gray.width
        let h = gray.height
        guard w > 100 && h > 100 else { return ([], 20.0) }

        let xFull0 = Int(Double(w) * 0.12), xFull1 = Int(Double(w) * 0.92)
        let xLeft0 = Int(Double(w) * 0.10), xLeft1 = Int(Double(w) * 0.48)
        let xCent0 = Int(Double(w) * 0.26), xCent1 = Int(Double(w) * 0.74)
        let xRght0 = Int(Double(w) * 0.52), xRght1 = Int(Double(w) * 0.90)

        var rowCont = [Double](repeating: 0, count: h)
        for y in 0..<h {
            let row = y * w
            func bandMean(_ a: Int, _ b: Int) -> Double {
                guard b > a else { return 0 }
                var s = 0
                for x in a..<b {
                    if gray.pixels[row + x] < 170 { s += 1 }
                }
                return Double(s) / Double(b - a)
            }
            let m1 = bandMean(xFull0, xFull1)
            let m2 = bandMean(xLeft0, xLeft1)
            let m3 = bandMean(xCent0, xCent1)
            let m4 = bandMean(xRght0, xRght1)
            rowCont[y] = max(max(m1, m2), max(m3, m4))
        }

        // Smooth with [0.25, 0.5, 0.25] while preserving 1px crisp staff lines via max(rowCont[y], smooth)
        var rowSmooth = [Double](repeating: 0, count: h)
        for y in 0..<h {
            let prev = y > 0 ? rowCont[y - 1] : 0.0
            let next = y + 1 < h ? rowCont[y + 1] : 0.0
            rowSmooth[y] = max(rowCont[y], 0.25 * prev + 0.50 * rowCont[y] + 0.25 * next)
        }

        func computeCombValidity(spVal: Double, minToothThresh: Double, spaceWeight: Double) -> [Double] {
            let maxY0 = h - Int(ceil(4.0 * spVal)) - 2
            if maxY0 <= 0 { return [] }
            let offsets = (0..<5).map { Int(round(Double($0) * spVal)) }
            let spaceOffsets = (0..<4).map { Int(round((Double($0) + 0.5) * spVal)) }
            let outerOffsets = [-2, -1, 5, 6].map { Int(round(Double($0) * spVal)) }

            var valid = [Double](repeating: 0, count: maxY0)
            for y in 0..<maxY0 {
                var comb = 0.0
                var minTooth = 1.0
                var tooth0 = 0.0
                var tooth4 = 0.0
                for (tIdx, off) in offsets.enumerated() {
                    let t0 = y + off > 0 ? rowSmooth[y + off - 1] : 0.0
                    let t1 = rowSmooth[y + off]
                    let t2 = (y + off + 1 < h) ? rowSmooth[y + off + 1] : 0.0
                    let t = max(t1, max(t0, t2))
                    if tIdx == 0 { tooth0 = t }
                    if tIdx == 4 { tooth4 = t }
                    comb += t
                    if t < minTooth { minTooth = t }
                }
                if minTooth < minToothThresh { continue }

                var spaceSum = 0.0
                for soff in spaceOffsets {
                    spaceSum += rowSmooth[y + soff]
                }
                let spaceMean = spaceSum / 4.0
                if spaceMean > (comb / 5.0) * 0.52 { continue }

                var outerCount = 0
                let outThresh = max(0.48, minTooth * 0.72)
                for ooff in outerOffsets {
                    let oy = y + ooff
                    let oval = (oy >= 0 && oy < h) ? rowSmooth[oy] : 0.0
                    if oval >= outThresh { outerCount += 1 }
                }
                if outerCount >= 2 { continue }

                var adjPenalty = 0.0
                for (kIdx, koff) in [outerOffsets[1], outerOffsets[2]].enumerated() {
                    var aval = 0.0
                    for dyAdj in -2...2 {
                        let ay = y + koff + dyAdj
                        if ay >= 0 && ay < h {
                            aval = max(aval, rowSmooth[ay])
                        }
                    }
                    let oppTooth = (kIdx == 0) ? tooth4 : tooth0
                    if aval >= max(0.48, oppTooth * 0.82) {
                        adjPenalty += aval * 0.90
                    }
                }

                valid[y] = max(0.0, comb - spaceMean * spaceWeight - adjPenalty)
            }
            return valid
        }

        let spMin = max(10.0, Double(h) / 400.0)
        let spMax = max(36.0, Double(h) / 95.0)
        let numSteps = Int(round((spMax - spMin) * 5.0))
        var bestGlobalSp = 20.0
        var bestGlobalScore = -1.0

        for stepIdx in 0...numSteps {
            let sp = spMin + (spMax - spMin) * (Double(stepIdx) / Double(max(1, numSteps)))
            var temp = computeCombValidity(spVal: sp, minToothThresh: 0.45, spaceWeight: 2.0)
            if temp.isEmpty { continue }
            var peakSum = 0.0
            let suppRadius = max(10, Int(round(6.0 * sp)))
            for _ in 0..<8 {
                var bestIdx = 0
                var bestVal = -1.0
                for i in 0..<temp.count {
                    if temp[i] > bestVal {
                        bestVal = temp[i]
                        bestIdx = i
                    }
                }
                if bestVal <= 0.0 { break }
                peakSum += bestVal
                let lo = max(0, bestIdx - suppRadius)
                let hi = min(temp.count, bestIdx + suppRadius + 1)
                for i in lo..<hi { temp[i] = 0.0 }
            }
            if peakSum > bestGlobalScore {
                bestGlobalScore = peakSum
                bestGlobalSp = sp
            }
        }

        if bestGlobalScore <= 0.0 {
            return ([], bestGlobalSp)
        }

        // Extract individual staff rows using `bestGlobalSp`
        var tempValid = computeCombValidity(spVal: bestGlobalSp, minToothThresh: 0.40, spaceWeight: 1.8)
        var rawPeaks: [(Int, Double)] = []
        let suppRadius = Int(round(5.5 * bestGlobalSp))
        while !tempValid.isEmpty {
            var bestIdx = 0
            var bestVal = -1.0
            for i in 0..<tempValid.count {
                if tempValid[i] > bestVal {
                    bestVal = tempValid[i]
                    bestIdx = i
                }
            }
            if bestVal < 1.65 { break }
            rawPeaks.append((bestIdx, bestVal))
            let lo = max(0, bestIdx - suppRadius)
            let hi = min(tempValid.count, bestIdx + suppRadius + 1)
            for i in lo..<hi { tempValid[i] = 0.0 }
        }
        rawPeaks.sort { $0.0 < $1.0 }

        let lineDarkThresh: UInt8 = bestGlobalSp < 15.0 ? 195 : 170
        var rowIslands: [(Int, DetectedSystem)] = []
        for (rowIdx, peak) in rawPeaks.enumerated() {
            let y0Approx = peak.0
            let approxLineYs = (0..<5).map { Int(round(Double(y0Approx) + Double($0) * bestGlobalSp)) }
            let rawDyCurve: [Double]? = gray.hasGutterShading
                ? trackGutterDyCurve(gray, y0Anchor: Double(y0Approx), sp: bestGlobalSp)
                : nil

            var coarseBand = [[Double]](repeating: [Double](repeating: 0, count: w), count: 5)
            for (k, ly) in approxLineYs.enumerated() {
                if let dyC = rawDyCurve {
                    for x in 0..<w {
                        let lyShifted = ly + Int(round(dyC[x]))
                        let r0 = max(0, lyShifted - 4)
                        let r1 = min(h, lyShifted + 5)
                        if r1 <= r0 { continue }
                        var hasInk = false
                        for y in r0..<r1 {
                            if gray.pixels[y * w + x] < lineDarkThresh {
                                hasInk = true
                                break
                            }
                        }
                        coarseBand[k][x] = hasInk ? 1.0 : 0.0
                    }
                } else {
                    let r0 = max(0, ly - 4)
                    let r1 = min(h, ly + 5)
                    if r1 <= r0 { continue }
                    for x in 0..<w {
                        var hasInk = false
                        for y in r0..<r1 {
                            if gray.pixels[y * w + x] < lineDarkThresh {
                                hasInk = true
                                break
                            }
                        }
                        coarseBand[k][x] = hasInk ? 1.0 : 0.0
                    }
                }
            }

            // Convolve horizontally with ones(11)/11.0
            var activeXs: [Int] = []
            for x in 0..<w {
                var activeLines = 0
                for k in 0..<5 {
                    var sum = 0.0
                    for dx in -5...5 {
                        let sx = x + dx
                        if sx >= 0 && sx < w { sum += coarseBand[k][sx] }
                    }
                    if sum / 11.0 >= 0.45 {
                        activeLines += 1
                    }
                }
                if activeLines >= 4 {
                    activeXs.append(x)
                }
            }
            if activeXs.count < 80 { continue }

            let maxGapPx = max(24, Int(round(2.0 * bestGlobalSp)))
            let minIslandW = max(90, Int(round(8.5 * bestGlobalSp)))
            var coarseIslands: [(Int, Int)] = []
            var segStart = activeXs[0]
            var segPrev = activeXs[0]
            for xi in activeXs.dropFirst() {
                if xi - segPrev > maxGapPx {
                    if segPrev - segStart >= minIslandW {
                        coarseIslands.append((segStart, segPrev))
                    }
                    segStart = xi
                }
                segPrev = xi
            }
            if segPrev - segStart >= minIslandW {
                coarseIslands.append((segStart, segPrev))
            }

            for (xLeftC, xRightC) in coarseIslands {
                let islandW = xRightC - xLeftC
                if islandW <= 0 { continue }

                let relDy: [Double]?
                if let dyC = rawDyCurve {
                    let midX = min(w - 1, max(0, (xLeftC + xRightC) / 2))
                    let refDy = dyC[midX]
                    relDy = dyC.map { $0 - refDy }
                } else {
                    relDy = nil
                }

                var islandRowCont = [Double](repeating: 0, count: h)
                if let rDy = relDy {
                    let dyInt = rDy.map { Int(round($0)) }
                    for y in 0..<h {
                        var s = 0
                        for x in xLeftC..<xRightC {
                            let sy = y + dyInt[x]
                            if sy >= 0 && sy < h && gray.pixels[sy * w + x] < 170 { s += 1 }
                        }
                        islandRowCont[y] = Double(s) / Double(islandW)
                    }
                } else {
                    for y in 0..<h {
                        let row = y * w
                        var s = 0
                        for x in xLeftC..<xRightC {
                            if gray.pixels[row + x] < 170 { s += 1 }
                        }
                        islandRowCont[y] = Double(s) / Double(islandW)
                    }
                }

                var islandRowSmooth = [Double](repeating: 0, count: h)
                for y in 0..<h {
                    let prev = y > 0 ? islandRowCont[y - 1] : 0.0
                    let next = y + 1 < h ? islandRowCont[y + 1] : 0.0
                    islandRowSmooth[y] = max(islandRowCont[y], 0.2 * prev + 0.6 * islandRowCont[y] + 0.2 * next)
                }

                var bestLocalScore = -1.0
                var bestY0 = Double(y0Approx)
                var bestSp = bestGlobalSp

                for spStep in 0..<97 {
                    let spCand = (bestGlobalSp - 1.2) + 2.4 * (Double(spStep) / 96.0)
                    for y0Step in 0..<97 {
                        let y0Cand = (Double(y0Approx) - 6.0) + 12.0 * (Double(y0Step) / 96.0)
                        if y0Cand < 1.0 || (y0Cand + 4.0 * spCand) >= Double(h) - 1.0 { continue }
                        var sc = 0.0
                        var tooth0 = 0.0
                        var tooth4 = 0.0
                        for k in 0..<5 {
                            let yk = y0Cand + Double(k) * spCand
                            let iy = Int(floor(yk))
                            let fy = yk - Double(iy)
                            let v0 = islandRowSmooth[max(0, min(h - 1, iy))]
                            let v1 = islandRowSmooth[max(0, min(h - 1, iy + 1))]
                            let tv = (1.0 - fy) * v0 + fy * v1
                            if k == 0 { tooth0 = tv }
                            if k == 4 { tooth4 = tv }
                            sc += tv
                        }
                        for kAdj in [-1.0, 5.0] {
                            var aval = 0.0
                            for dyAdj in -2...2 {
                                let yk = max(0.0, min(Double(h - 1), y0Cand + kAdj * spCand + Double(dyAdj)))
                                let iy = Int(floor(yk))
                                let fy = yk - Double(iy)
                                let v0 = islandRowSmooth[max(0, min(h - 1, iy))]
                                let v1 = islandRowSmooth[max(0, min(h - 1, iy + 1))]
                                aval = max(aval, (1.0 - fy) * v0 + fy * v1)
                            }
                            let oppTooth = (kAdj < 0.0) ? tooth4 : tooth0
                            if aval >= max(0.48, oppTooth * 0.82) {
                                sc -= aval * 0.90
                            }
                        }
                        if sc > bestLocalScore {
                            bestLocalScore = sc
                            bestY0 = y0Cand
                            bestSp = spCand
                        }
                    }
                }

                var refinedLys: [Double] = []
                for k in 0..<5 {
                    let yk = bestY0 + Double(k) * bestSp
                    let r0 = max(0, Int(round(yk)) - 2)
                    let r1 = min(h - 1, Int(round(yk)) + 2)
                    var wSum = 0.0
                    var wySum = 0.0
                    for r in r0...r1 {
                        let wt = islandRowCont[r]
                        wSum += wt
                        wySum += Double(r) * wt
                    }
                    if wSum > 1e-3 {
                        refinedLys.append(wySum / wSum)
                    } else {
                        refinedLys.append(yk)
                    }
                }
                if refinedLys.count == 5 {
                    let fittedSp = (refinedLys[4] - refinedLys[0]) / 4.0
                    if abs(fittedSp - bestSp) <= 0.8 {
                        bestSp = fittedSp
                        let meanLy = refinedLys.reduce(0.0, +) / 5.0
                        bestY0 = meanLy - 2.0 * bestSp
                    }
                }

                let lineYs = (0..<5).map { Int(round(bestY0 + Double($0) * bestSp)) }
                let relDyInt: [Int]? = relDy?.map { Int(round($0)) }
                var staffBand = [[Double]](repeating: [Double](repeating: 0, count: islandW), count: 5)
                for (k, ly) in lineYs.enumerated() {
                    if let dInt = relDyInt {
                        for ix in 0..<islandW {
                            let absX = xLeftC + ix
                            let lyS = ly + dInt[absX]
                            let r0 = max(0, lyS - 2)
                            let r1 = min(h, lyS + 3)
                            var hasInk = false
                            if r1 > r0 {
                                for y in r0..<r1 {
                                    if gray.pixels[y * w + absX] < lineDarkThresh {
                                        hasInk = true
                                        break
                                    }
                                }
                            }
                            staffBand[k][ix] = hasInk ? 1.0 : 0.0
                        }
                    } else {
                        let r0 = max(0, ly - 2)
                        let r1 = min(h, ly + 3)
                        for ix in 0..<islandW {
                            let absX = xLeftC + ix
                            var hasInk = false
                            for y in r0..<r1 {
                                if gray.pixels[y * w + absX] < lineDarkThresh {
                                    hasInk = true
                                    break
                                }
                            }
                            staffBand[k][ix] = hasInk ? 1.0 : 0.0
                        }
                    }
                }

                var localXs: [Int] = []
                for ix in 0..<islandW {
                    var activeLines = 0
                    for k in 0..<5 {
                        var sum = 0.0
                        for dx in -5...5 {
                            let sx = ix + dx
                            if sx >= 0 && sx < islandW { sum += staffBand[k][sx] }
                        }
                        if sum / 11.0 >= 0.42 {
                            activeLines += 1
                        }
                    }
                    if activeLines >= 4 {
                        localXs.append(ix)
                    }
                }
                if localXs.count < minIslandW { continue }
                let xLeft = xLeftC + localXs.first!
                let xRight = xLeftC + localXs.last!
                if xRight - xLeft < minIslandW { continue }

                // Verify white paper in the 4 inter-line spaces (75th percentile >= 200)
                let spaceYs = (0..<4).map { Int(round(bestY0 + (Double($0) + 0.5) * bestSp)) }.filter { $0 >= 0 && $0 < h }
                if spaceYs.isEmpty { continue }
                var spaceVals: [UInt8] = []
                spaceVals.reserveCapacity(spaceYs.count * (xRight - xLeft))
                if let dInt = relDyInt {
                    for sy in spaceYs {
                        for x in xLeft..<xRight {
                            let yS = min(h - 1, max(0, sy + dInt[x]))
                            spaceVals.append(gray.pixels[yS * w + x])
                        }
                    }
                } else {
                    for sy in spaceYs {
                        let row = sy * w
                        for x in xLeft..<xRight {
                            spaceVals.append(gray.pixels[row + x])
                        }
                    }
                }
                spaceVals.sort()
                let p75 = Double(spaceVals[(spaceVals.count * 3) / 4])
                if p75 < 200.0 { continue }

                // Verify local 5-line isolation inside [xLeft..xRight]
                var lineContSum = 0.0
                for ly in lineYs {
                    var hits = 0
                    if let dInt = relDyInt {
                        for x in xLeft..<xRight {
                            let lyS = ly + dInt[x]
                            let r0 = max(0, lyS - 2)
                            let r1 = min(h, lyS + 3)
                            var hasInk = false
                            if r1 > r0 {
                                for y in r0..<r1 {
                                    if gray.pixels[y * w + x] < lineDarkThresh { hasInk = true; break }
                                }
                            }
                            if hasInk { hits += 1 }
                        }
                    } else {
                        let r0 = max(0, ly - 2)
                        let r1 = min(h, ly + 3)
                        for x in xLeft..<xRight {
                            var hasInk = false
                            for y in r0..<r1 {
                                if gray.pixels[y * w + x] < lineDarkThresh { hasInk = true; break }
                            }
                            if hasInk { hits += 1 }
                        }
                    }
                    lineContSum += Double(hits) / Double(xRight - xLeft)
                }
                let islandLineCont = lineContSum / 5.0
                if islandLineCont < 0.60 { continue }

                var outerHits = 0
                for kOut in [-2, -1, 5, 6] {
                    let lyOut = Int(round(bestY0 + Double(kOut) * bestSp))
                    if lyOut >= 0 && lyOut < h {
                        var hits = 0
                        if let dInt = relDyInt {
                            for x in xLeft..<xRight {
                                let lyS = lyOut + dInt[x]
                                let r0 = max(0, lyS - 1)
                                let r1 = min(h, lyS + 2)
                                var hasInk = false
                                if r1 > r0 {
                                    for y in r0..<r1 {
                                        if gray.pixels[y * w + x] < 170 { hasInk = true; break }
                                    }
                                }
                                if hasInk { hits += 1 }
                            }
                        } else {
                            let r0 = max(0, lyOut - 1)
                            let r1 = min(h, lyOut + 2)
                            for x in xLeft..<xRight {
                                var hasInk = false
                                for y in r0..<r1 {
                                    if gray.pixels[y * w + x] < 170 { hasInk = true; break }
                                }
                                if hasInk { hits += 1 }
                            }
                        }
                        let outCont = Double(hits) / Double(xRight - xLeft)
                        if outCont >= max(0.45, islandLineCont * 0.70) {
                            outerHits += 1
                        }
                    }
                }
                if outerHits >= 2 { continue }

                rowIslands.append(
                    (
                        rowIdx,
                        DetectedSystem(
                            systemIdx: 0,
                            topLineY: bestY0,
                            centerY: bestY0 + 2.0 * bestSp,
                            staffSpace: bestSp,
                            xLeft: xLeft,
                            xRight: xRight,
                            combScore: islandLineCont,
                            gutterDySamples: relDy ?? []
                        )
                    )
                )
            }
        }

        if rowIslands.isEmpty {
            return ([], bestGlobalSp)
        }

        var rowsById: [Int: [DetectedSystem]] = [:]
        for (rId, sysItem) in rowIslands {
            rowsById[rId, default: []].append(sysItem)
        }
        let twoColRows = rowsById.values.filter {
            $0.count == 2 && $0[0].xRight <= Int(Double(w) * 0.55) && $0[1].xLeft >= Int(Double(w) * 0.45)
        }.count

        let ordered: [DetectedSystem]
        if twoColRows >= 2 {
            let leftCol = rowIslands.map { $0.1 }.filter { Double($0.xLeft + $0.xRight) * 0.5 < Double(w) * 0.5 }.sorted { $0.topLineY < $1.topLineY }
            let rightCol = rowIslands.map { $0.1 }.filter { Double($0.xLeft + $0.xRight) * 0.5 >= Double(w) * 0.5 }.sorted { $0.topLineY < $1.topLineY }
            ordered = leftCol + rightCol
        } else {
            var rawOrdered = rowIslands.map { $0.1 }
            if rawOrdered.count >= 2 {
                let maxFullRight = rawOrdered.map { $0.xRight }.max() ?? 0
                let minShortGap = Int(round(1.5 * bestGlobalSp))
                let maxShortGap = Int(round(10.0 * bestGlobalSp))
                for i in 0..<rawOrdered.count {
                    let s = rawOrdered[i]
                    if s.xRight < maxFullRight - minShortGap && s.xRight >= maxFullRight - maxShortGap {
                        let y0Bar = max(0, Int(round(s.topLineY + 0.8 * s.staffSpace)))
                        let y1Bar = min(h, Int(round(s.topLineY + 4.0 * s.staffSpace)))
                        let x0Bar = max(s.xRight, maxFullRight - 24)
                        let x1Bar = min(w - 1, maxFullRight + 12)
                        if y1Bar > y0Bar + 6 && x1Bar >= x0Bar {
                            var bestBarX: Int? = nil
                            for x in x0Bar...x1Bar {
                                let dyOff = (s.gutterDySamples.count == w) ? Int(round(s.gutterDySamples[x])) : 0
                                let y0S = max(0, y0Bar + dyOff)
                                let y1S = min(h, y1Bar + dyOff)
                                guard y1S > y0S + 4 else { continue }
                                var darkRows = 0
                                for y in y0S..<y1S {
                                    if gray.pixels[y * w + x] < 140 {
                                        darkRows += 1
                                    }
                                }
                                if Double(darkRows) / Double(y1S - y0S) >= 0.70 {
                                    bestBarX = x
                                }
                            }
                            if let bx = bestBarX {
                                rawOrdered[i].xRight = bx
                            }
                        }
                    }
                }
            }
            ordered = rawOrdered
        }

        let numbered = ordered.enumerated().map { idx, s -> DetectedSystem in
            var copy = s
            copy.systemIdx = idx
            return copy
        }
        return (numbered, bestGlobalSp)
    }

    /// Tracks smooth per-column vertical gutter curvature `dy(x)` outward from the page center
    /// with sub-staff-space step clamping (`< 0.18 * sp`) so comb-tooth octave aliasing is impossible.
    private static func trackGutterDyCurve(_ gray: GrayImage, y0Anchor: Double, sp: Double) -> [Double] {
        let w = gray.width
        let h = gray.height
        let step = max(32, w / 28)
        let halfW = max(28, w / 30)
        let margin = max(24, w / 40)
        guard w > 2 * margin + step else { return [Double](repeating: 0.0, count: w) }

        var xs: [Int] = []
        var cx = margin
        while cx <= w - margin {
            xs.append(cx)
            cx += step
        }
        guard !xs.isEmpty else { return [Double](repeating: 0.0, count: w) }

        var midIdx = 0
        var bestMidDist = Int.max
        for (i, xVal) in xs.enumerated() {
            let d = abs(xVal - w / 2)
            if d < bestMidDist {
                bestMidDist = d
                midIdx = i
            }
        }

        let darkThr: UInt8 = sp < 15.0 ? 185 : 175
        let maxAbsDy = 1.6 * sp
        let stepSearch = max(1.8, 0.16 * sp)

        func bestLocalDy(at xc: Int, around centerDy: Double, radius: Double) -> (dy: Double, score: Double) {
            let x0 = max(0, xc - halfW)
            let x1 = min(w, xc + halfW)
            let sw = x1 - x0
            guard sw >= 16 else { return (centerDy, 0.0) }

            let yBand0 = max(0, Int(floor(y0Anchor + centerDy - radius - sp)))
            let yBand1 = min(h - 1, Int(ceil(y0Anchor + centerDy + radius + 5.0 * sp)))
            guard yBand1 > yBand0 + 8 else { return (centerDy, 0.0) }

            var rc = [Double](repeating: 0.0, count: h)
            for y in yBand0...yBand1 {
                let row = y * w
                var hits = 0
                for x in x0..<x1 where gray.pixels[row + x] < darkThr { hits += 1 }
                rc[y] = Double(hits) / Double(sw)
            }
            var rcSmooth = rc
            if yBand1 > yBand0 + 2 {
                for y in max(1, yBand0)...min(h - 2, yBand1) {
                    rcSmooth[y] = max(rc[y], 0.2 * rc[y - 1] + 0.6 * rc[y] + 0.2 * rc[y + 1])
                }
            }

            var bestDy = centerDy
            var bestSc = -1e9
            let nSteps = 32
            for s in 0...nSteps {
                let dOff = -radius + (2.0 * radius * Double(s)) / Double(nSteps)
                let candDy = max(-maxAbsDy, min(maxAbsDy, centerDy + dOff))
                let yk0 = y0Anchor + candDy
                if yk0 < 2.0 || yk0 + 4.0 * sp >= Double(h - 2) { continue }

                var lineSc = 0.0
                for k in 0..<5 {
                    let yy = yk0 + Double(k) * sp
                    let iy = Int(floor(yy))
                    let fy = yy - Double(iy)
                    lineSc += (1.0 - fy) * rcSmooth[iy] + fy * rcSmooth[iy + 1]
                }
                var spaceSc = 0.0
                for k in 0..<4 {
                    let yy = yk0 + (Double(k) + 0.5) * sp
                    let iy = Int(floor(yy))
                    let fy = yy - Double(iy)
                    spaceSc += (1.0 - fy) * rc[iy] + fy * rc[iy + 1]
                }
                let sc = lineSc - 0.55 * spaceSc - 0.04 * abs(dOff)
                if sc > bestSc {
                    bestSc = sc
                    bestDy = candDy
                }
            }
            return (bestDy, bestSc)
        }

        var dys = [Double](repeating: 0.0, count: xs.count)
        let (d0, _) = bestLocalDy(at: xs[midIdx], around: 0.0, radius: max(3.5, 0.30 * sp))
        dys[midIdx] = d0

        var prevD = d0
        var prevSlope = 0.0
        if midIdx + 1 < xs.count {
            for i in (midIdx + 1)..<xs.count {
                let pred = max(-maxAbsDy, min(maxAbsDy, prevD + 0.5 * prevSlope))
                let (d, c) = bestLocalDy(at: xs[i], around: pred, radius: stepSearch)
                if c >= 1.35 {
                    prevSlope = max(-2.0, min(2.0, d - prevD))
                    prevD = d
                } else {
                    prevSlope *= 0.5
                    prevD = max(-maxAbsDy, min(maxAbsDy, prevD + prevSlope))
                }
                dys[i] = prevD
            }
        }

        prevD = d0
        prevSlope = 0.0
        if midIdx > 0 {
            for i in stride(from: midIdx - 1, through: 0, by: -1) {
                let pred = max(-maxAbsDy, min(maxAbsDy, prevD + 0.5 * prevSlope))
                let (d, c) = bestLocalDy(at: xs[i], around: pred, radius: stepSearch)
                if c >= 1.35 {
                    prevSlope = max(-2.0, min(2.0, d - prevD))
                    prevD = d
                } else {
                    prevSlope *= 0.5
                    prevD = max(-maxAbsDy, min(maxAbsDy, prevD + prevSlope))
                }
                dys[i] = prevD
            }
        }

        if dys.count >= 3 {
            var sm = dys
            for i in 1..<(dys.count - 1) {
                sm[i] = 0.25 * dys[i - 1] + 0.50 * dys[i] + 0.25 * dys[i + 1]
            }
            dys = sm
        }

        var fullDy = [Double](repeating: 0.0, count: w)
        var seg = 0
        for x in 0..<w {
            if x <= xs[0] {
                fullDy[x] = dys[0]
            } else if x >= xs[xs.count - 1] {
                fullDy[x] = dys[xs.count - 1]
            } else {
                while seg + 1 < xs.count - 1 && xs[seg + 1] < x { seg += 1 }
                let xA = xs[seg], xB = xs[seg + 1]
                let t = Double(x - xA) / Double(max(1, xB - xA))
                fullDy[x] = (1.0 - t) * dys[seg] + t * dys[seg + 1]
            }
        }
        return fullDy
    }

    private static func extractCurveFollowedCrop(
        _ gray: GrayImage,
        srcX0: Int,
        srcX1: Int,
        srcTop: Int,
        srcBot: Int,
        dyByX: [Double]
    ) -> GrayImage {
        let w = gray.width
        let h = gray.height
        let outW = max(1, srcX1 - srcX0)
        let outH = max(1, srcBot - srcTop)
        var out = [UInt8](repeating: 255, count: outW * outH)

        @inline(__always)
        func cubicWeight(_ x: Double) -> Double {
            let ax = abs(x)
            let a = -0.75
            if ax <= 1.0 {
                return ((a + 2.0) * ax - (a + 3.0)) * ax * ax + 1.0
            } else if ax < 2.0 {
                return (((ax - 5.0) * ax + 8.0) * ax - 4.0) * a
            }
            return 0.0
        }

        for cx in 0..<outW {
            let absX = min(w - 1, max(0, srcX0 + cx))
            let dy = dyByX[absX]
            for ry in 0..<outH {
                let srcY = Double(srcTop + ry) + dy
                let iy = Int(floor(srcY))
                if iy >= 1 && iy + 2 < h {
                    let fy = srcY - Double(iy)
                    let val = Double(gray.pixels[(iy - 1) * w + absX]) * cubicWeight(fy + 1.0)
                        + Double(gray.pixels[iy * w + absX]) * cubicWeight(fy)
                        + Double(gray.pixels[(iy + 1) * w + absX]) * cubicWeight(1.0 - fy)
                        + Double(gray.pixels[(iy + 2) * w + absX]) * cubicWeight(2.0 - fy)
                    out[ry * outW + cx] = UInt8(clamping: Int(round(val)))
                } else if iy >= 0 && iy + 1 < h {
                    let fy = srcY - Double(iy)
                    let v0 = Double(gray.pixels[iy * w + absX])
                    let v1 = Double(gray.pixels[(iy + 1) * w + absX])
                    out[ry * outW + cx] = UInt8(clamping: Int(round((1.0 - fy) * v0 + fy * v1)))
                }
            }
        }
        return GrayImage(width: outW, height: outH, pixels: out)
    }

    // MARK: - 4. Uniform 1:1 Scale Normalization (`page_slicer.py` L490-550)

    public static func extractNormalizedSystemStrip(_ gray: GrayImage, system: DetectedSystem) -> (stripGray: GrayImage, verifiedCenterY: Double, xLeftOnStrip: Int) {
        let w = gray.width
        let h = gray.height
        let scale = staffSpacePx / system.staffSpace

        let srcTop = Int(round(system.centerY - (Double(staffCenterY) / scale)))
        let srcBot = Int(round(system.centerY + (Double(cropHeightPx - staffCenterY) / scale)))
        let marginXSrc = Int(round(28.0 / scale))
        let srcX0 = max(0, system.xLeft - marginXSrc)
        let srcX1 = min(w, system.xRight + marginXSrc)

        let padTop = max(0, -srcTop)
        let padBot = max(0, srcBot - h)
        let y0Clamped = max(0, srcTop)
        let y1Clamped = min(h, srcBot)

        let cropped: GrayImage
        if system.gutterDySamples.count == w {
            cropped = extractCurveFollowedCrop(gray, srcX0: srcX0, srcX1: srcX1, srcTop: srcTop, srcBot: srcBot, dyByX: system.gutterDySamples)
        } else {
            cropped = gray.crop(x0: srcX0, y0: y0Clamped, x1: srcX1, y1: y1Clamped, padTop: padTop, padBot: padBot)
        }
        let targetW = max(64, Int(round(Double(cropped.width) * scale)))
        var stripGray = cropped.resize(targetW: targetW, targetH: cropHeightPx)

        // Whiten any full-width dark artwork banner at extreme top (Y < 24) or bottom (Y >= 306)
        for yRow in 0..<24 {
            var dark = 0
            for x in 0..<targetW where stripGray.pixels[yRow * targetW + x] < 180 { dark += 1 }
            if Double(dark) / Double(targetW) > 0.80 {
                for x in 0..<targetW { stripGray.pixels[yRow * targetW + x] = 255 }
            }
        }
        for yRow in 306..<cropHeightPx {
            var dark = 0
            for x in 0..<targetW where stripGray.pixels[yRow * targetW + x] < 180 { dark += 1 }
            if Double(dark) / Double(targetW) > 0.80 {
                for x in 0..<targetW { stripGray.pixels[yRow * targetW + x] = 255 }
            }
        }

        // Verify exact staff center on normalized 320px strip via 5-line comb filter around staffCenterY - 40
        var rowCont = [Double](repeating: 0, count: cropHeightPx)
        for y in 0..<cropHeightPx {
            var dark = 0
            let row = y * targetW
            for x in 0..<targetW where stripGray.pixels[row + x] < 175 { dark += 1 }
            rowCont[y] = Double(dark) / Double(targetW)
        }

        let expectedY0 = staffCenterY - 40
        var bestY0 = expectedY0
        var bestSc = -1.0
        for y0 in (expectedY0 - 6)...(expectedY0 + 6) {
            var lineSc = 0.0
            for k in 0..<5 { lineSc += rowCont[y0 + 20 * k] }
            var spaceSc = 0.0
            for k in 0..<4 { spaceSc += rowCont[y0 + 10 + 20 * k] }
            let sc = lineSc - 0.5 * spaceSc - 0.02 * Double(abs(y0 - expectedY0))
            if sc > bestSc {
                bestSc = sc
                bestY0 = y0
            }
        }

        let verifiedCenterY = Double(bestY0 + 40)
        let xLeftOnStrip = Int(round(Double(system.xLeft - srcX0) * scale))
        return (stripGray, verifiedCenterY, xLeftOnStrip)
    }

    // MARK: - 5. Geometric Barline Detection (`page_slicer.py` L552-697)

    public static func detectBarlinesInStrip(
        _ strip: GrayImage,
        staffCenterY: Double,
        minBarWidthPx: Int = 240
    ) -> [Int] {
        let w = strip.width
        let h = strip.height
        let staffTop = Int(round(staffCenterY - 40.0))
        let staffBot = Int(round(staffCenterY + 40.0))

        // 3px horizontal dilation on `gray < 205`
        var ink3px = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = y * w
            for x in 0..<w {
                let x0 = max(0, x - 1)
                let x1 = min(w - 1, x + 1)
                var hasInk = false
                for xx in x0...x1 {
                    if strip.pixels[row + xx] < 205 { hasInk = true; break }
                }
                ink3px[row + x] = hasInk ? 1.0 : 0.0
            }
        }

        func bandColMeans(y0: Int, y1: Int) -> [Double] {
            let cy0 = max(0, min(h, y0))
            let cy1 = max(cy0 + 1, min(h, y1))
            let span = Double(cy1 - cy0)
            var means = [Double](repeating: 0, count: w)
            for x in 0..<w {
                var s: Float = 0
                for y in cy0..<cy1 { s += ink3px[y * w + x] }
                means[x] = Double(s) / span
            }
            return means
        }

        let staffFill = bandColMeans(y0: staffTop + 2, y1: staffBot - 1)
        let rawAbove = bandColMeans(y0: staffTop - 26, y1: staffTop - 7)
        let nearAbove = bandColMeans(y0: staffTop - 11, y1: staffTop - 6)
        let aboveBand = (0..<w).map { nearAbove[$0] >= 0.20 ? rawAbove[$0] : 0.0 }

        let rawBelow = bandColMeans(y0: staffBot + 8, y1: staffBot + 27)
        let nearBelow = bandColMeans(y0: staffBot + 7, y1: staffBot + 12)
        let belowBand = (0..<w).map { nearBelow[$0] >= 0.20 ? rawBelow[$0] : 0.0 }

        var spaceRows: [Int] = []
        for k in 0..<4 {
            let yc = staffTop + 10 + 20 * k
            for dy in -3...3 { spaceRows.append(yc + dy) }
        }
        let sp1Yc = staffTop + 70
        let sp4Yc = staffTop + 10

        var spaceInk = [Double](repeating: 0, count: w)
        var sp1Ink = [Double](repeating: 0, count: w)
        var sp4Ink = [Double](repeating: 0, count: w)
        for x in 0..<w {
            var sAll = 0
            for r in spaceRows where r >= 0 && r < h {
                if strip.pixels[r * w + x] < 185 { sAll += 1 }
            }
            spaceInk[x] = staffFill[x] >= 0.88 ? 0.0 : (Double(sAll) / Double(spaceRows.count))

            var s1 = 0
            for r in (sp1Yc - 3)...(sp1Yc + 3) where r >= 0 && r < h {
                if strip.pixels[r * w + x] < 185 { s1 += 1 }
            }
            sp1Ink[x] = Double(s1) / 7.0

            var s4 = 0
            for r in (sp4Yc - 3)...(sp4Yc + 3) where r >= 0 && r < h {
                if strip.pixels[r * w + x] < 185 { s4 += 1 }
            }
            sp4Ink[x] = Double(s4) / 7.0
        }

        func sliceMean(_ arr: [Double], _ a: Int, _ b: Int) -> Double {
            let ca = max(0, min(arr.count, a))
            let cb = max(ca + 1, min(arr.count, b))
            var s = 0.0
            for i in ca..<cb { s += arr[i] }
            return s / Double(cb - ca)
        }

        var barScore = [Double](repeating: 0, count: w)
        if w > 16 {
            for x in 8..<(w - 8) {
                if staffFill[x] < 0.92 { continue }
                if aboveBand[x] > 0.35 || belowBand[x] > 0.35 { continue }
                let leftSp1 = sliceMean(sp1Ink, x - 15, x - 3)
                let rightSp4 = sliceMean(sp4Ink, x + 4, x + 16)
                let rightSp1 = sliceMean(sp1Ink, x + 4, x + 16)
                let leftSpace = sliceMean(spaceInk, x - 15, x - 3)
                let rightSpace = sliceMean(spaceInk, x + 4, x + 16)
                // Downward-stemmed Space 4 noteheads fill sp4 without a stacked denominator digit in sp1;
                // a barline immediately before a tight mid-system time signature (`| 6/4`, `| 7/4`) has
                // clean left staff space plus stacked upper (`sp4`) and lower (`sp1`) digit ink to the right.
                let isMidSystemTimeSigRight = (rightSp4 >= 0.60 && rightSp1 >= 0.30 && leftSpace < 0.15)
                if leftSp1 >= 0.60 || (rightSp4 >= 0.60 && !isMidSystemTimeSigRight) {
                    continue
                }
                let localAbove = sliceMean(aboveBand, x - 4, x + 5)
                let localBelow = sliceMean(belowBand, x - 4, x + 5)
                if localAbove > 0.25 || localBelow > 0.25 { continue }

                let adjPenalty = min(leftSpace, rightSpace) * 1.5 + max(leftSpace, rightSpace) * 0.5
                let score = staffFill[x] - localAbove - localBelow - adjPenalty
                if score > 0.45 {
                    barScore[x] = score
                }
            }
        }

        let rawXs = (0..<w).filter { barScore[$0] > 0.0 }
        var clusters: [(Int, Double)] = []
        if !rawXs.isEmpty {
            var curGroup = [rawXs[0]]
            for x in rawXs.dropFirst() {
                if x - curGroup.last! <= 18 {
                    curGroup.append(x)
                } else {
                    let bestX = curGroup.max(by: { barScore[$0] < barScore[$1] })!
                    let meanX = Int(round(Double(curGroup.reduce(0, +)) / Double(curGroup.count)))
                    clusters.append((meanX, barScore[bestX]))
                    curGroup = [x]
                }
            }
            let bestX = curGroup.max(by: { barScore[$0] < barScore[$1] })!
            let meanX = Int(round(Double(curGroup.reduce(0, +)) / Double(curGroup.count)))
            clusters.append((meanX, barScore[bestX]))
        }

        let lineYs = (0..<5).map { staffTop + 20 * $0 }
        var lineBands = [[Double]](repeating: [Double](repeating: 0, count: w), count: 5)
        for (k, ly) in lineYs.enumerated() {
            let r0 = max(0, ly - 2)
            let r1 = min(h, ly + 3)
            for x in 0..<w {
                let x0 = max(0, x - 1)
                let x1 = min(w - 1, x + 1)
                var mx = 0.0
                for y in r0..<r1 {
                    for xx in x0...x1 {
                        if strip.pixels[y * w + xx] < 218 {
                            mx = 1.0
                            break
                        }
                    }
                    if mx > 0.0 { break }
                }
                lineBands[k][x] = mx
            }
        }

        var staffCols: [Int] = []
        for x in 0..<w {
            var active = 0
            for k in 0..<5 {
                var s = 0.0
                for dx in -12..<12 {
                    let sx = x + dx
                    if sx >= 0 && sx < w { s += lineBands[k][sx] }
                }
                if s / 24.0 >= 0.78 { active += 1 }
            }
            if active >= 4 { staffCols.append(x) }
        }
        if staffCols.count < 100 {
            staffCols = (0..<w).filter { x in
                let m = (0..<5).reduce(0.0) { $0 + lineBands[$1][x] } / 5.0
                return m >= 0.80
            }
        }
        if staffCols.count >= 100 {
            func hasFullStaffBlankMoat(from xA: Int, to xB: Int) -> Bool {
                guard xB - xA >= 5 else { return false }
                var blankRun = 0
                for xx in (xA + 1)..<xB {
                    let anyLine = (0..<5).contains { lineBands[$0][xx] > 0.0 }
                    if !anyLine {
                        blankRun += 1
                        if blankRun >= 5 { return true }
                    } else {
                        blankRun = 0
                    }
                }
                return false
            }

            var segments: [[Int]] = []
            var curSeg: [Int] = [staffCols[0]]
            for x in staffCols.dropFirst() {
                let prev = curSeg.last!
                if (x - prev > 40) || hasFullStaffBlankMoat(from: prev, to: x) {
                    segments.append(curSeg)
                    curSeg = [x]
                } else {
                    curSeg.append(x)
                }
            }
            segments.append(curSeg)

            let validSegments = segments.filter { seg in
                guard let f = seg.first, let l = seg.last else { return false }
                return (l - f) >= 120
            }
            if !validSegments.isEmpty {
                staffCols = validSegments.flatMap { $0 }
            }
        }
        if staffCols.count < 100 {
            return clusters.map { $0.0 }
        }

        func hasStaffLinesInSpan(x0: Int, x1: Int) -> Bool {
            let lo = max(0, x0)
            let hi = min(w, x1)
            let span = hi - lo
            guard span >= 8 else { return false }
            var activeLines = 0
            for k in 0..<5 {
                var sum = 0.0
                for xx in lo..<hi {
                    sum += lineBands[k][xx]
                }
                if sum / Double(span) >= 0.65 {
                    activeLines += 1
                }
            }
            return activeLines >= 4
        }

        var leftEdge = max(0, staffCols.first! - 8)
        var rightEdge = min(w - 1, staffCols.last! + 8)
        if let firstStrong = clusters.first(where: {
            $0.1 >= 0.75
                && $0.0 >= 16
                && $0.0 >= staffCols.first! - 26
                && hasStaffLinesInSpan(x0: $0.0 + 2, x1: $0.0 + 18)
        }) {
            leftEdge = min(leftEdge, firstStrong.0)
        }
        if let lastStrong = clusters.last(where: {
            $0.1 >= 0.75
                && $0.0 <= w - 16
                && $0.0 <= staffCols.last! + 26
                && hasStaffLinesInSpan(x0: $0.0 - 18, x1: $0.0 - 2)
        }) {
            rightEdge = max(rightEdge, lastStrong.0)
        }
        if rightEdge < w - 120 && w > 200 {
            let searchStart = max(rightEdge + 40, w - 85)
            let searchEnd = w - 12
            if searchEnd > searchStart {
                var endBarXs: [Int] = []
                for x in searchStart...searchEnd {
                    if staffFill[x] >= 0.72 && aboveBand[x] <= 0.25 && belowBand[x] <= 0.25 {
                        endBarXs.append(x)
                    }
                }
                if let lastEndX = endBarXs.last {
                    rightEdge = max(rightEdge, lastEndX)
                }
            }
        }
        clusters = clusters.filter { ($0.0 >= leftEdge - 6) && ($0.0 <= rightEdge + 10) }

        if clusters.isEmpty || abs(clusters[0].0 - leftEdge) > 45 {
            clusters.insert((leftEdge, 1.0), at: 0)
        } else {
            clusters[0] = (leftEdge, max(clusters[0].1, 1.0))
        }

        if abs(clusters.last!.0 - rightEdge) > 45 {
            clusters.append((rightEdge, 1.0))
        } else {
            clusters[clusters.count - 1] = (rightEdge, max(clusters.last!.1, 1.0))
        }

        let minBarW = max(80, minBarWidthPx)
        var selected = [clusters[0]]
        if clusters.count > 2 {
            for (x, s) in clusters[1..<(clusters.count - 1)] {
                if x - selected.last!.0 >= minBarW && rightEdge - x >= minBarW {
                    selected.append((x, s))
                } else if x - selected.last!.0 < minBarW && selected.count > 1 && s > selected.last!.1 {
                    if x - selected[selected.count - 2].0 >= minBarW && rightEdge - x >= minBarW {
                        selected[selected.count - 1] = (x, s)
                    }
                }
            }
        }
        selected.append(clusters.last!)
        return selected.map { $0.0 }
    }

    // MARK: - 6. Slice System Into Multiple-of-32 Padded Bars (`page_slicer.py` L699-763)

    public static func sliceSystemIntoBars(
        strip: GrayImage,
        systemIdx: Int,
        barlineXs: [Int],
        staffCenterY: Double,
        marginPx: Int = 24
    ) -> [SlicedBar] {
        let w = strip.width
        let h = strip.height
        guard barlineXs.count >= 2 else { return [] }

        let staffYs = (0..<5).map { Int(round(staffCenterY - 40.0 + 20.0 * Double($0))) }
        var bars: [SlicedBar] = []

        for i in 0..<(barlineXs.count - 1) {
            let b1 = barlineXs[i]
            let b2 = barlineXs[i + 1]
            let x0 = max(0, b1 - marginPx)
            let x1 = min(w, b2 + marginPx)
            var rawCrop = strip.crop(x0: x0, y0: 0, x1: x1, y1: h)

            let b1Local = b1 - x0
            let b2Local = b2 - x0

            func cleanMargin(colStart: Int, colEnd: Int) {
                guard colEnd > colStart else { return }
                for y in 0..<h {
                    let row = y * rawCrop.width
                    for x in colStart..<colEnd {
                        rawCrop.pixels[row + x] = 255
                    }
                }
                for sy in staffYs {
                    let r0 = max(0, sy - 1)
                    let r1 = min(h, sy + 1)
                    for y in r0..<r1 {
                        let row = y * rawCrop.width
                        for x in colStart..<colEnd {
                            rawCrop.pixels[row + x] = 30
                        }
                    }
                }
            }

            cleanMargin(colStart: 0, colEnd: max(0, b1Local - 6))
            cleanMargin(colStart: min(rawCrop.width, b2Local + 7), colEnd: rawCrop.width)

            let rawW = rawCrop.width
            let paddedW = Int(ceil(Double(rawW) / Double(strideMultiple))) * strideMultiple
            let padTotal = paddedW - rawW
            let padLeft = padTotal / 2
            let padRight = padTotal - padLeft

            let finalCrop: GrayImage
            if padTotal > 0 {
                var padded = rawCrop.crop(x0: 0, y0: 0, x1: rawW, y1: h, padLeft: padLeft, padRight: padRight)
                for sy in staffYs {
                    let r0 = max(0, sy - 1)
                    let r1 = min(h, sy + 1)
                    for y in r0..<r1 {
                        let row = y * paddedW
                        for x in 0..<padLeft { padded.pixels[row + x] = 30 }
                        for x in (paddedW - padRight)..<paddedW { padded.pixels[row + x] = 30 }
                    }
                }
                finalCrop = padded
            } else {
                finalCrop = rawCrop
            }

            bars.append(
                SlicedBar(
                    systemIdx: systemIdx,
                    barIdx: i + 1,
                    xStartStrip: b1,
                    xEndStrip: b2,
                    cropGray: finalCrop,
                    staffCenterY: staffCenterY,
                    padLeft: padLeft
                )
            )
        }
        return bars
    }

    /// Reads any printed metronome marking (e.g. `♩ = 180`, `= 60`, `120 BPM`) in the header strip above System 1.
    /// Returns `nil` when no printed tempo is present on the page so the caller can fall back to the default tempo (`120 BPM`).
    public static func detectTempoBPM(in pageGray: GrayImage, firstSystem: DetectedSystem) -> Double? {
        let sysSpanW = max(200, firstSystem.xRight - firstSystem.xLeft)
        let x0 = max(0, firstSystem.xLeft - Int(firstSystem.staffSpace * 3.0))
        let x1 = min(pageGray.width, firstSystem.xLeft + Int(Double(sysSpanW) * 0.65))
        let y0 = max(0, Int(firstSystem.topLineY - firstSystem.staffSpace * 10.5))
        let y1 = min(pageGray.height, Int(firstSystem.topLineY + firstSystem.staffSpace * 1.2))
        guard x1 > x0 + 20, y1 > y0 + 12 else { return nil }

        let headerCrop = pageGray.crop(x0: x0, y0: y0, x1: x1, y1: y1)
        guard let cgImage = headerCrop.toCGImage() else { return nil }

        var recognizedStrings: [String] = []
        let request = VNRecognizeTextRequest { req, _ in
            guard let observations = req.results as? [VNRecognizedTextObservation] else { return }
            for obs in observations {
                for cand in obs.topCandidates(3) {
                    recognizedStrings.append(cand.string)
                }
            }
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])

        if recognizedStrings.isEmpty {
            let cpuFallback = VNRecognizeTextRequest { req, _ in
                guard let observations = req.results as? [VNRecognizedTextObservation] else { return }
                for obs in observations {
                    for cand in obs.topCandidates(3) {
                        recognizedStrings.append(cand.string)
                    }
                }
            }
            cpuFallback.recognitionLevel = .fast
            cpuFallback.usesLanguageCorrection = false
            cpuFallback.usesCPUOnly = true
            let cpuHandler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try? cpuHandler.perform([cpuFallback])
        }

        let patterns = [
            #"=\s*(\d{2,3})\b"#,
            #"\b(\d{2,3})\s*(?:bpm|BPM)\b"#
        ]
        for raw in recognizedStrings {
            var normalized = raw
                .replacingOccurrences(of: "＝", with: "=")
                .replacingOccurrences(of: "—", with: "=")
            if let oZeroRegex = try? NSRegularExpression(pattern: #"(\d)[oO]\b"#) {
                normalized = oZeroRegex.stringByReplacingMatches(
                    in: normalized,
                    range: NSRange(normalized.startIndex..., in: normalized),
                    withTemplate: "$10"
                )
            }
            for pat in patterns {
                if let regex = try? NSRegularExpression(pattern: pat),
                   let match = regex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
                   match.numberOfRanges >= 2,
                   let range = Range(match.range(at: 1), in: normalized),
                   let val = Double(normalized[range]),
                   (35.0...260.0).contains(val) {
                    return val
                }
            }
        }
        return nil
    }

    /// Detects whether the header strip above System 1 explicitly indicates a Swing / Shuffle feel
    /// (e.g. "Swing", "Swung", "Shuffle", "Bop"). Defaults strictly to `false` (Straight) if nothing is indicated.
    public static func detectSwingIndication(in pageGray: GrayImage, firstSystem: DetectedSystem) -> Bool {
        let x0 = max(0, firstSystem.xLeft - Int(firstSystem.staffSpace * 3.0))
        let x1 = min(pageGray.width, firstSystem.xRight + Int(firstSystem.staffSpace * 2.0))
        let y0 = max(0, Int(firstSystem.topLineY - firstSystem.staffSpace * 9.5))
        let y1 = min(pageGray.height, Int(firstSystem.topLineY + firstSystem.staffSpace * 1.2))
        guard x1 > x0 + 20, y1 > y0 + 12 else { return false }

        let headerCrop = pageGray.crop(x0: x0, y0: y0, x1: x1, y1: y1)
        guard let cgImage = headerCrop.toCGImage() else { return false }

        var recognizedStrings: [String] = []
        let request = VNRecognizeTextRequest { req, _ in
            guard let observations = req.results as? [VNRecognizedTextObservation] else { return }
            for obs in observations {
                for cand in obs.topCandidates(2) {
                    recognizedStrings.append(cand.string.lowercased())
                }
            }
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])

        if recognizedStrings.isEmpty {
            let cpuFallback = VNRecognizeTextRequest { req, _ in
                guard let observations = req.results as? [VNRecognizedTextObservation] else { return }
                for obs in observations {
                    for cand in obs.topCandidates(3) {
                        recognizedStrings.append(cand.string)
                    }
                }
            }
            cpuFallback.recognitionLevel = .fast
            cpuFallback.usesLanguageCorrection = false
            cpuFallback.usesCPUOnly = true
            let cpuHandler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try? cpuHandler.perform([cpuFallback])
        }

        let swingRegex = try? NSRegularExpression(pattern: #"\b(swing|swung|shuffle|bop|medium\s+jazz|up\s+tempo\s+jazz)\b"#)
        for raw in recognizedStrings {
            let s = raw.lowercased()
            if s.contains("straight") || s.contains("non-swing") || s.contains("even 8") {
                return false
            }
            if let regex = swingRegex,
               regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil {
                return true
            }
        }
        return false
    }
}
