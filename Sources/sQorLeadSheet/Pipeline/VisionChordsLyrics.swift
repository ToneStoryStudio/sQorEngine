import CoreGraphics
import CoreText
import Foundation
import Vision
import sQorCore

/// Recognized chord, roadmap, or lyric text observation positioned in normalized `[0, 1]`
/// band coordinates (origin top-left for `normalizedCenterY` so stacked verse lines sort top-to-bottom).
public struct StripTextObservation: Sendable, Hashable {
    public var text: String
    /// Horizontal center in normalized `[0, 1]` coordinates across the strip width.
    public var normalizedCenterX: Double
    /// Vertical center in normalized `[0, 1]` coordinates from TOP (0) to BOTTOM (1).
    public var normalizedCenterY: Double
    /// Estimated pixel center X in canonical `staffSpace = 20px` strip coordinates (when mapped from `InterStaffTextBands`).
    public var stripCenterX: Double?
    /// Estimated pixel left X in canonical `staffSpace = 20px` strip coordinates.
    public var stripMinX: Double?
    /// Estimated pixel right X in canonical `staffSpace = 20px` strip coordinates.
    public var stripMaxX: Double?
    /// Estimated pixel center Y in canonical `staffSpace = 20px` band coordinates (from top = 0).
    public var canonicalCenterY: Double?
    public var confidence: Float

    public init(
        text: String,
        normalizedCenterX: Double,
        normalizedCenterY: Double = 0.5,
        stripCenterX: Double? = nil,
        stripMinX: Double? = nil,
        stripMaxX: Double? = nil,
        canonicalCenterY: Double? = nil,
        confidence: Float
    ) {
        self.text = text
        self.normalizedCenterX = normalizedCenterX
        self.normalizedCenterY = normalizedCenterY
        self.stripCenterX = stripCenterX
        self.stripMinX = stripMinX
        self.stripMaxX = stripMaxX
        self.canonicalCenterY = canonicalCenterY
        self.confidence = confidence
    }
}

/// Recognized page-1 title, subtitle, and composer metadata extracted from the header above System 0.
public struct PageHeaderMetadata: Sendable, Hashable {
    public var title: String?
    public var subtitle: String?
    public var composer: String?

    public init(title: String? = nil, subtitle: String? = nil, composer: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.composer = composer
    }
}

/// Offline Apple Vision OCR extractor for chord symbols/roadmaps (above staff) and multi-verse lyrics (below staff).
public struct VisionChordsLyrics: Sendable {
    public var recognitionLevel: VNRequestTextRecognitionLevel
    public var recognitionLanguages: [String]
    public var customChordVocabulary: [String]

    public init(
        recognitionLevel: VNRequestTextRecognitionLevel = .accurate,
        recognitionLanguages: [String] = ["en-US", "de-DE", "fr-FR"],
        customChordVocabulary: [String] = [
            "maj7", "m7", "m7b5", "dim7", "aug7", "sus4", "sus2", "7b9", "7#9", "7#11", "7alt", "6/9", "N.C.",
            "Am", "Em", "Dm", "Bm", "Gm", "Fm", "Cm", "G/B", "D/F#", "C/E", "C/G", "F/A", "D.S.", "D.C.", "Coda", "Fine",
        ]
    ) {
        self.recognitionLevel = recognitionLevel
        self.recognitionLanguages = recognitionLanguages
        self.customChordVocabulary = customChordVocabulary
    }

    /// Runs `VNRecognizeTextRequest` on the unclipped above-staff band of a system.
    /// Runs a full-strip pass first (no split words) and merges overlapping horizontal tiles to recover
    /// solitary 1-character chords (C, D, G, A, E, F, B) that Vision sometimes skips on ultra-wide strips.
    public func recognizeAboveStaff(in bands: InterStaffTextBands) throws -> [StripTextObservation] {
        return try recognizeTiledBand(
            bandGray: bands.aboveStaffGray,
            pageToStripScale: bands.pageToStripScale,
            useChordVocabulary: true,
            enableTilingFallback: true
        )
    }

    /// Runs `VNRecognizeTextRequest` on the unclipped below-staff band of a system (handles 1–4+ stacked lyric verses).
    /// Extracts pixel-exact per-word/syllable bounding boxes via `VNRecognizedText.boundingBox(for:)` and merges
    /// whitespace-gutter chunked passes to recover lyrics dropped by Vision on ultra-wide (10:1+) strips.
    public func recognizeBelowStaff(in bands: InterStaffTextBands) throws -> [StripTextObservation] {
        return try recognizeBelowStaffBand(
            bandGray: bands.belowStaffGray,
            pageToStripScale: bands.pageToStripScale
        )
    }

    /// Recognizes a single printed positive integer (e.g. a multi-measure rest count `4`, `8`, `9`)
    /// from a small cropped grayscale patch, adding white margin padding for reliable single-digit Vision OCR.
    public func recognizeInteger(in patch: GrayImage, minValue: Int = 2, maxValue: Int = 64) throws -> Int? {
        guard patch.width >= 6, patch.height >= 6 else { return nil }
        let pad = 24
        let padded = patch.crop(
            x0: 0,
            y0: 0,
            x1: patch.width,
            y1: patch.height,
            padTop: pad,
            padBot: pad,
            padLeft: pad,
            padRight: pad
        )
        guard let cg = padded.toCGImage() else { return nil }
        let obs = try recognizeText(in: cg, useChordVocabulary: false, stripWidth: nil)
        for o in obs {
            let trimmed = o.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber), let n = Int(trimmed), n >= minValue, n <= maxValue {
                return n
            }
        }
        return nil
    }

    /// Recognizes a volta ending label (`"1."`, `"2."`, `"1.-3."`, or bare `"1"`/`"2"`)
    /// from a small cropped grayscale patch inside the left corner of a detected `volta_bracket`.
    public func recognizeVoltaLabel(in patch: GrayImage) throws -> [Int]? {
        guard patch.width >= 6, patch.height >= 6 else { return nil }
        let pad = 20
        let padded = patch.crop(
            x0: 0,
            y0: 0,
            x1: patch.width,
            y1: patch.height,
            padTop: pad,
            padBot: pad,
            padLeft: pad,
            padRight: pad
        )
        guard let cg = padded.toCGImage() else { return nil }
        let obs = try recognizeText(in: cg, useChordVocabulary: false, stripWidth: nil)
        for o in obs {
            for token in RoadmapTextParser.parse(o.text, allowBareVoltaDigit: true) {
                if case .voltaNumbers(let nums) = token {
                    return nums
                }
            }
            if let glued = RoadmapTextParser.extractLeadingVoltaPrefix(from: o.text) {
                return glued.voltaNumbers
            }
        }
        return nil
    }

    /// Recognizes a boxed rehearsal mark (`"A"`, `"B"`, `"C"`, `"A1"`, `"17"`, …)
    /// from a border-free interior grayscale crop inside a geometrically detected rehearsal box.
    ///
    /// Apple Vision's `.accurate` text-line detector routinely skips single isolated characters
    /// inside small square crops; compositing a crisp CoreText `"Section "` anchor word immediately
    /// to the left at matching cap-height locks Vision onto the line and reads stylized jazz glyphs
    /// (`[A]`, `[B]`, `[C]`, `[D]`, …) cleanly across macOS and iOS.
    public func recognizeRehearsalMark(in patch: GrayImage) throws -> String? {
        guard patch.width >= 5, patch.height >= 6 else { return nil }

        // Trim blank margins around the glyph ink so it aligns cleanly with the "Section" baseline
        var minX = patch.width
        var maxX = -1
        var minY = patch.height
        var maxY = -1
        for y in 0..<patch.height {
            let row = y * patch.width
            for x in 0..<patch.width where patch.pixels[row + x] < 180 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }

        let trimmed = patch.crop(
            x0: max(0, minX - 1),
            y0: max(0, minY - 1),
            x1: min(patch.width, maxX + 2),
            y1: min(patch.height, maxY + 2)
        )
        guard let glyphCG = trimmed.toCGImage() else { return nil }

        let canvasW = 420
        let canvasH = 120
        guard let ctx = CGContext(
            data: nil,
            width: canvasW,
            height: canvasH,
            bitsPerComponent: 8,
            bytesPerRow: canvasW,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }

        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))
        ctx.setFillColor(gray: 0.0, alpha: 1.0)

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 48.0, nil)
        let attrs = [
            kCTFontAttributeName: font,
            kCTForegroundColorFromContextAttributeName: true,
        ] as CFDictionary
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, "Section" as CFString, attrs)!
        let ctLine = CTLineCreateWithAttributedString(attrStr)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: 24.0, y: 38.0)
        CTLineDraw(ctLine, ctx)

        let targetH: CGFloat = 42.0
        let aspect = CGFloat(trimmed.width) / max(1.0, CGFloat(trimmed.height))
        let targetW = min(140.0, max(14.0, targetH * aspect))
        ctx.interpolationQuality = .high
        ctx.draw(glyphCG, in: CGRect(x: 214.0, y: 36.0, width: targetW, height: targetH))

        guard let compositeCG = ctx.makeImage() else { return nil }

        func perform(level: VNRequestTextRecognitionLevel, cpuOnly: Bool) throws -> [VNRecognizedTextObservation] {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = level
            req.recognitionLanguages = ["en-US"]
            req.usesLanguageCorrection = false
            req.usesCPUOnly = cpuOnly
            let handler = VNImageRequestHandler(cgImage: compositeCG, options: [:])
            try handler.perform([req])
            return req.results ?? []
        }

        let results: [VNRecognizedTextObservation]
        do {
            results = try perform(level: recognitionLevel, cpuOnly: false)
        } catch {
            results = (try? perform(level: recognitionLevel, cpuOnly: true)) ?? []
        }

        for obs in results {
            for cand in obs.topCandidates(3) {
                let full = cand.string.trimmingCharacters(in: .whitespacesAndNewlines)
                let upperFull = full.uppercased()
                let tail: String
                if upperFull.hasPrefix("SECTION") {
                    tail = String(full.dropFirst(7))
                } else {
                    continue
                }
                let raw = tail
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "[]()|:."))
                    .replacingOccurrences(of: "А", with: "A")
                    .replacingOccurrences(of: "В", with: "B")
                    .replacingOccurrences(of: "С", with: "C")
                    .replacingOccurrences(of: "Е", with: "E")
                    .replacingOccurrences(of: "Н", with: "H")
                    .replacingOccurrences(of: "К", with: "K")
                    .replacingOccurrences(of: "М", with: "M")
                    .replacingOccurrences(of: "О", with: "O")
                    .replacingOccurrences(of: "Р", with: "P")
                    .replacingOccurrences(of: "Т", with: "T")
                    .uppercased()
                guard !raw.isEmpty && raw.count <= 4 else { continue }
                let isLetterMark: Bool = {
                    guard let first = raw.first, first >= "A" && first <= "Z" else { return false }
                    if raw.count == 1 { return true }
                    let rest = raw.dropFirst()
                    if rest == "'" { return true }
                    return rest.allSatisfy(\.isNumber) && rest.count <= 2
                }()
                let isNumberMark = raw.allSatisfy(\.isNumber) && raw.count <= 3
                if isLetterMark || isNumberMark {
                    return raw
                }
            }
        }
        return nil
    }

    /// Extracts printed `title`, `subtitle`, and `composer` from the Page-1 header region above System 0.
    public func recognizePageHeader(in headerGray: GrayImage) throws -> PageHeaderMetadata {
        guard headerGray.width >= 40, headerGray.height >= 40, let cg = headerGray.toCGImage() else {
            return PageHeaderMetadata()
        }

        func perform(level: VNRequestTextRecognitionLevel, cpuOnly: Bool) throws -> [VNRecognizedTextObservation] {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = level
            req.recognitionLanguages = recognitionLanguages
            req.usesLanguageCorrection = true
            req.usesCPUOnly = cpuOnly
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            try handler.perform([req])
            return req.results ?? []
        }

        let rawObs: [VNRecognizedTextObservation]
        do {
            rawObs = try perform(level: recognitionLevel, cpuOnly: false)
        } catch {
            rawObs = (try? perform(level: recognitionLevel, cpuOnly: true)) ?? []
        }

        struct HeaderLine {
            let text: String
            let minX: Double
            let midX: Double
            let topY: Double   // 0 = top, 1 = bottom
            let height: Double
        }

        let lines: [HeaderLine] = rawObs.compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let txt = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard txt.count >= 2 else { return nil }
            // Filter out tempo markings (`= 120`, `q = 140`), pure numbers, or chord-only noise
            if txt.contains("=") && txt.contains(where: \.isNumber) { return nil }
            if txt.allSatisfy(\.isNumber) { return nil }
            let bb = obs.boundingBox
            let topY = 1.0 - Double(bb.maxY)
            return HeaderLine(
                text: txt,
                minX: Double(bb.minX),
                midX: Double(bb.midX),
                topY: topY,
                height: Double(bb.height)
            )
        }

        guard !lines.isEmpty else { return PageHeaderMetadata() }

        // Title: tallest centered text line (within middle 50% horizontally)
        let centered = lines.filter { abs($0.midX - 0.5) <= 0.25 }
        let titleLine = (centered.isEmpty ? lines : centered).max { a, b in
            if abs(a.height - b.height) > 0.015 {
                return a.height < b.height
            }
            return a.topY > b.topY
        }

        var subtitle: String? = nil
        if let tl = titleLine {
            let subCands = centered.filter {
                $0.text != tl.text && $0.topY > tl.topY + 0.01 && $0.height <= tl.height * 0.92
            }
            subtitle = subCands.min(by: { $0.topY < $1.topY })?.text
        }

        // Composer / arranger: right-aligned line distinct from title & subtitle
        let composerCands = lines.filter {
            $0.text != titleLine?.text && $0.text != subtitle
                && $0.midX >= 0.68 && $0.minX >= 0.52
        }
        let composer = composerCands.min(by: { $0.topY < $1.topY })?.text

        return PageHeaderMetadata(title: titleLine?.text, subtitle: subtitle, composer: composer)
    }

    private func recognizeTiledBand(
        bandGray: GrayImage,
        pageToStripScale: Double,
        useChordVocabulary: Bool,
        enableTilingFallback: Bool
    ) throws -> [StripTextObservation] {
        let fullW = bandGray.width
        let fullH = bandGray.height
        guard fullW > 0, fullH > 0 else { return [] }
        let totalStripW = Double(fullW) * pageToStripScale
        let totalCanonicalH = Double(fullH) * pageToStripScale

        var merged: [StripTextObservation] = []
        if let fullCG = bandGray.toCGImage() {
            merged = try recognizeText(
                in: fullCG,
                useChordVocabulary: useChordVocabulary,
                stripWidth: totalStripW,
                canonicalHeight: totalCanonicalH
            )
        }

        if enableTilingFallback && fullW > 420 {
            let tileW = 380
            let overlap = 100
            let padY = 16
            var x0 = 0
            while x0 < fullW {
                let x1 = min(fullW, x0 + tileW)
                let sub = bandGray.crop(x0: x0, y0: 0, x1: x1, y1: fullH, padTop: padY, padBot: padY)
                if let cg = sub.toCGImage() {
                    let tileStripW = Double(x1 - x0) * pageToStripScale
                    let offsetStripX = Double(x0) * pageToStripScale
                    let paddedCanonicalH = Double(fullH + 2 * padY) * pageToStripScale
                    let padYCanonical = Double(padY) * pageToStripScale
                    let rawObs = try recognizeText(
                        in: cg,
                        useChordVocabulary: useChordVocabulary,
                        stripWidth: tileStripW,
                        canonicalHeight: paddedCanonicalH
                    )
                    for var o in rawObs {
                        // Ignore detections touching an interior tile cut edge (prevents half-clipped words/chords)
                        let touchesLeftCut = (x0 > 0) && (o.normalizedCenterX < 0.04)
                        let touchesRightCut = (x1 < fullW) && (o.normalizedCenterX > 0.96)
                        if touchesLeftCut || touchesRightCut { continue }

                        let sx = (o.stripCenterX ?? (o.normalizedCenterX * tileStripW)) + offsetStripX
                        let sMin = (o.stripMinX ?? sx) + offsetStripX
                        let sMax = (o.stripMaxX ?? sx) + offsetStripX
                        o.stripCenterX = sx
                        o.stripMinX = sMin
                        o.stripMaxX = sMax
                        o.normalizedCenterX = sx / max(1.0, totalStripW)
                        if let cy = o.canonicalCenterY {
                            let adjY = max(0.0, min(totalCanonicalH, cy - padYCanonical))
                            o.canonicalCenterY = adjY
                            o.normalizedCenterY = adjY / max(1.0, totalCanonicalH)
                        }

                        let alreadyCovered = merged.contains { existing in
                            guard let exMin = existing.stripMinX, let exMax = existing.stripMaxX else { return false }
                            let overlapX = min(exMax, sMax) - max(exMin, sMin)
                            let minSpan = max(1.0, min(exMax - exMin, sMax - sMin))
                            let yClose = abs((existing.canonicalCenterY ?? 0) - (o.canonicalCenterY ?? 0)) <= 22.0
                            let xClose = abs((existing.stripCenterX ?? 0) - sx) <= 28.0
                            return yClose && (overlapX / minSpan >= 0.35 || xClose)
                        }
                        if !alreadyCovered {
                            merged.append(o)
                        }
                    }
                }
                if x1 >= fullW { break }
                x0 = max(x0 + 1, x1 - overlap)
            }
        }

        return merged.sorted {
            let yA = $0.canonicalCenterY ?? ($0.normalizedCenterY * totalCanonicalH)
            let yB = $1.canonicalCenterY ?? ($1.normalizedCenterY * totalCanonicalH)
            if abs(yA - yB) > 22.0 {
                return yA < yB
            }
            return ($0.stripCenterX ?? $0.normalizedCenterX) < ($1.stripCenterX ?? $1.normalizedCenterX)
        }
    }

    /// Below-staff lyric OCR:
    /// 1. Full-strip pass with exact per-word/syllable `VNRecognizedText.boundingBox(for:)` coordinates.
    /// 2. Whitespace-gutter chunked fallback (splitting strictly at blank vertical columns so no word is ever cut)
    ///    to recover distant lyric islands and short syllables that Apple Vision drops on ultra-wide strips.
    private func recognizeBelowStaffBand(
        bandGray: GrayImage,
        pageToStripScale: Double
    ) throws -> [StripTextObservation] {
        let fullW = bandGray.width
        let fullH = bandGray.height
        guard fullW > 0, fullH > 0 else { return [] }
        let totalStripW = Double(fullW) * pageToStripScale
        let totalCanonicalH = Double(fullH) * pageToStripScale

        var merged: [StripTextObservation] = []
        if let fullCG = bandGray.toCGImage() {
            merged = try recognizeText(
                in: fullCG,
                useChordVocabulary: false,
                stripWidth: totalStripW,
                canonicalHeight: totalCanonicalH,
                splitWordsByBoundingBox: true
            ).filter { obs in
                // Reject tiny stem-tip / tie-slur artifacts touching the top edge (canonicalCenterY < 26px)
                let cy = obs.canonicalCenterY ?? (obs.normalizedCenterY * totalCanonicalH)
                if cy < 26.0 && obs.text.count <= 3 { return false }
                return true
            }
        }

        // Find vertical whitespace gutters below the stem-tip / low-slur guard zone (~1.1 staff spaces)
        if fullW > 520 {
            let yScan0 = min(fullH - 1, max(0, Int((22.0 / max(0.25, pageToStripScale)).rounded())))
            var colInk = [Bool](repeating: false, count: fullW)
            for x in 0..<fullW {
                for y in yScan0..<fullH {
                    if bandGray.pixels[y * fullW + x] < 180 {
                        colInk[x] = true
                        break
                    }
                }
            }

            let bigGapPx = max(48, Int((70.0 / max(0.25, pageToStripScale)).rounded()))
            let splitGapPx = max(18, Int((28.0 / max(0.25, pageToStripScale)).rounded()))
            let targetChunkW = max(360, Int((560.0 / max(0.25, pageToStripScale)).rounded()))
            let minChunkW = max(55, Int((75.0 / max(0.25, pageToStripScale)).rounded()))

            var chunks: [(Int, Int)] = []
            var x = 0
            while x < fullW {
                while x < fullW && !colInk[x] { x += 1 }
                if x >= fullW { break }
                let start = max(0, x - 16)
                var end = x
                var blankRun = 0
                while end < fullW {
                    if colInk[end] {
                        blankRun = 0
                    } else {
                        blankRun += 1
                        let curSpan = end - blankRun - start
                        if curSpan >= minChunkW && (blankRun >= bigGapPx || (blankRun >= splitGapPx && curSpan >= targetChunkW)) {
                            break
                        }
                    }
                    end += 1
                }
                let chunkEnd = min(fullW, max(start + 1, end - blankRun + 16))
                // Merge tiny trailing sliver into previous chunk if close enough
                if let last = chunks.last, (chunkEnd - start) < minChunkW && (start - last.1) < bigGapPx * 2 {
                    chunks[chunks.count - 1] = (last.0, chunkEnd)
                } else {
                    chunks.append((start, chunkEnd))
                }
                x = end
            }

            if chunks.count >= 2 {
                let pad = 16
                let minTextSpanY = max(6, Int((9.0 / max(0.25, pageToStripScale)).rounded()))
                for (cx0, cx1) in chunks {
                    let cw = cx1 - cx0
                    guard cw >= 12 else { continue }

                    // Verify this chunk actually contains text-sized ink below `yScan0` (skips pure tie-slur / stem tips)
                    var chunkDark = 0
                    var inkMinY = fullH
                    var inkMaxY = -1
                    for yy in yScan0..<fullH {
                        let r = yy * fullW
                        for xx in cx0..<cx1 where bandGray.pixels[r + xx] < 180 {
                            chunkDark += 1
                            if yy < inkMinY { inkMinY = yy }
                            if yy > inkMaxY { inkMaxY = yy }
                        }
                    }
                    guard chunkDark >= 18 && (inkMaxY - inkMinY + 1) >= minTextSpanY else { continue }

                    // Crop from `yScan0` downward so stem/flag/slur tips at the top edge never enter chunk OCR
                    let sub = bandGray.crop(
                        x0: cx0,
                        y0: yScan0,
                        x1: cx1,
                        y1: fullH,
                        padTop: pad,
                        padBot: pad,
                        padLeft: pad,
                        padRight: pad
                    )
                    guard let cg = sub.toCGImage() else { continue }
                    let subH = fullH - yScan0
                    let paddedStripW = Double(cw + 2 * pad) * pageToStripScale
                    let paddedCanonicalH = Double(subH + 2 * pad) * pageToStripScale
                    let padStrip = Double(pad) * pageToStripScale
                    let offsetStripX = Double(cx0) * pageToStripScale
                    let offsetCanY = Double(yScan0) * pageToStripScale

                    let rawObs = try recognizeText(
                        in: cg,
                        useChordVocabulary: false,
                        stripWidth: paddedStripW,
                        canonicalHeight: paddedCanonicalH,
                        splitWordsByBoundingBox: true
                    )
                    for var o in rawObs {
                        let localCX = (o.stripCenterX ?? (o.normalizedCenterX * paddedStripW)) - padStrip
                        let localMinX = (o.stripMinX ?? localCX) - padStrip
                        let localMaxX = (o.stripMaxX ?? localCX) - padStrip
                        let gx = localCX + offsetStripX
                        let gMin = localMinX + offsetStripX
                        let gMax = localMaxX + offsetStripX
                        o.stripCenterX = gx
                        o.stripMinX = gMin
                        o.stripMaxX = gMax
                        o.normalizedCenterX = gx / max(1.0, totalStripW)
                        if let cy = o.canonicalCenterY {
                            let adjY = max(0.0, min(totalCanonicalH, (cy - padStrip) + offsetCanY))
                            o.canonicalCenterY = adjY
                            o.normalizedCenterY = adjY / max(1.0, totalCanonicalH)
                        }

                        // Reject top-margin stem/slur hallucinations and low-confidence non-Latin noise on chunk fallback
                        let finalCY = o.canonicalCenterY ?? (o.normalizedCenterY * totalCanonicalH)
                        if finalCY < 28.0 { continue }
                        if o.confidence < 0.35 { continue }
                        let hasCyrillic = o.text.unicodeScalars.contains { $0.value >= 0x0400 && $0.value <= 0x04FF }
                        if hasCyrillic { continue }

                        let alreadyCovered = merged.contains { existing in
                            let exMin = existing.stripMinX ?? (existing.stripCenterX ?? 0)
                            let exMax = existing.stripMaxX ?? (existing.stripCenterX ?? 0)
                            let overlapX = min(exMax, gMax) - max(exMin, gMin)
                            let minSpan = max(1.0, min(exMax - exMin, gMax - gMin))
                            let yClose = abs((existing.canonicalCenterY ?? 0) - finalCY) <= 22.0
                            let xClose = abs((existing.stripCenterX ?? 0) - gx) <= 22.0
                            return yClose && (overlapX / minSpan >= 0.30 || xClose)
                        }
                        if !alreadyCovered {
                            merged.append(o)
                        }
                    }
                }
            }
        }

        return merged.sorted {
            let yA = $0.canonicalCenterY ?? ($0.normalizedCenterY * totalCanonicalH)
            let yB = $1.canonicalCenterY ?? ($1.normalizedCenterY * totalCanonicalH)
            if abs(yA - yB) > 22.0 {
                return yA < yB
            }
            return ($0.stripCenterX ?? $0.normalizedCenterX) < ($1.stripCenterX ?? $1.normalizedCenterX)
        }
    }

    /// Fallback OCR directly on a `320px` `SlicedBar` crop when inter-staff bands are unavailable (e.g., camera mode).
    public func recognizeChords(in bar: SlicedBar) throws -> [StripTextObservation] {
        let topLimit = max(1, Int(floor(bar.staffCenterY - 46.0)))
        let strip = bar.cropGray.crop(x0: 0, y0: 0, x1: bar.cropGray.width, y1: topLimit)
        guard let cg = strip.toCGImage() else { return [] }
        return try recognizeText(in: cg, useChordVocabulary: true, stripWidth: Double(bar.cropGray.width))
    }

    /// Fallback lyric OCR directly on a `320px` `SlicedBar` crop when inter-staff bands are unavailable.
    public func recognizeLyrics(in bar: SlicedBar) throws -> [StripTextObservation] {
        let botStart = min(bar.cropGray.height - 1, Int(ceil(bar.staffCenterY + 46.0)))
        let strip = bar.cropGray.crop(x0: 0, y0: botStart, x1: bar.cropGray.width, y1: bar.cropGray.height)
        guard let cg = strip.toCGImage() else { return [] }
        return try recognizeText(in: cg, useChordVocabulary: false, stripWidth: Double(bar.cropGray.width))
    }

    private func recognizeText(
        in image: CGImage,
        useChordVocabulary: Bool,
        stripWidth: Double?,
        canonicalHeight: Double? = nil,
        splitWordsByBoundingBox: Bool = false
    ) throws -> [StripTextObservation] {
        func makeRequest(level: VNRequestTextRecognitionLevel, cpuOnly: Bool) -> VNRecognizeTextRequest {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = level
            // Chord symbols are always Latin A-G; restricting chord OCR to `en-US` prevents Vision
            // from emitting Cyrillic lookalikes (e.g. `Атів` for `Ami6`, `Bт7` for `Bm7`) on stylized jazz fonts.
            request.recognitionLanguages = useChordVocabulary ? ["en-US"] : recognitionLanguages
            request.usesLanguageCorrection = !useChordVocabulary
            request.usesCPUOnly = cpuOnly
            if useChordVocabulary {
                request.customWords = customChordVocabulary
            }
            return request
        }

        let observations: [VNRecognizedTextObservation]
        do {
            let request = makeRequest(level: recognitionLevel, cpuOnly: false)
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try handler.perform([request])
            observations = request.results ?? []
        } catch {
            // Headless / sandboxed macOS CLI fallback when IOSurface 420f pixel-buffer allocation is restricted
            let cpuRequest = makeRequest(level: recognitionLevel, cpuOnly: true)
            let cpuHandler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try cpuHandler.perform([cpuRequest])
                observations = cpuRequest.results ?? []
            } catch {
                let fastCPU = makeRequest(level: .fast, cpuOnly: true)
                let fastHandler = VNImageRequestHandler(cgImage: image, options: [:])
                try fastHandler.perform([fastCPU])
                observations = fastCPU.results ?? []
            }
        }

        var output: [StripTextObservation] = []
        output.reserveCapacity(observations.count)

        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let fullText = top.string
            let trimmed = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lineBox = obs.boundingBox

            if !splitWordsByBoundingBox {
                let normX = Double(lineBox.midX)
                let normY = 1.0 - Double(lineBox.midY)
                output.append(
                    StripTextObservation(
                        text: trimmed,
                        normalizedCenterX: normX,
                        normalizedCenterY: normY,
                        stripCenterX: stripWidth.map { normX * $0 },
                        stripMinX: stripWidth.map { Double(lineBox.minX) * $0 },
                        stripMaxX: stripWidth.map { Double(lineBox.maxX) * $0 },
                        canonicalCenterY: canonicalHeight.map { normY * $0 },
                        confidence: top.confidence
                    )
                )
                continue
            }

            // Extract pixel-exact per-word/syllable bounding boxes via VNRecognizedText.boundingBox(for:)
            var rawToks: [(text: String, range: Range<String.Index>)] = []
            var idx = fullText.startIndex
            while idx < fullText.endIndex {
                while idx < fullText.endIndex && fullText[idx].isWhitespace {
                    idx = fullText.index(after: idx)
                }
                let start = idx
                while idx < fullText.endIndex && !fullText[idx].isWhitespace {
                    idx = fullText.index(after: idx)
                }
                if start < idx {
                    rawToks.append((String(fullText[start..<idx]), start..<idx))
                }
            }
            guard !rawToks.isEmpty else { continue }

            // Attach standalone hyphen separators ("-", "–") onto neighboring syllables & keep verse prefixes ("1.") with next word
            struct WordPiece {
                var text: String
                var range: Range<String.Index>
            }
            var pieces: [WordPiece] = []
            var pendingLeadDash = false
            var tIdx = 0
            while tIdx < rawToks.count {
                let tok = rawToks[tIdx]
                if tok.text == "-" || tok.text == "–" || tok.text == "—" {
                    if !pieces.isEmpty && !pieces[pieces.count - 1].text.hasSuffix("-") {
                        pieces[pieces.count - 1].text += "-"
                    }
                    pendingLeadDash = true
                    tIdx += 1
                    continue
                }

                // Merge standalone verse prefix ("1.", "2.", "1)", "v1") with immediately following word
                let lower = tok.text.lowercased()
                let isVersePrefix = (tok.text.count <= 3 && (tok.text.hasSuffix(".") || tok.text.hasSuffix(")")) && tok.text.dropLast().allSatisfy(\.isNumber))
                    || (lower.count >= 2 && lower.count <= 3 && lower.hasPrefix("v") && lower.dropFirst().allSatisfy(\.isNumber))
                if isVersePrefix && tIdx + 1 < rawToks.count {
                    let next = rawToks[tIdx + 1]
                    if next.text != "-" && next.text != "–" {
                        let combinedText = (pendingLeadDash ? "-" : "") + tok.text + " " + next.text
                        pieces.append(WordPiece(text: combinedText, range: tok.range.lowerBound..<next.range.upperBound))
                        pendingLeadDash = false
                        tIdx += 2
                        continue
                    }
                }

                // Split internal hyphenated syllables (e.g. "Hon-ey", "Craz-y") using exact substring boundingBox(for:)
                if tok.text.contains("-") && tok.text.count >= 3 {
                    let leadDash = pendingLeadDash || tok.text.hasPrefix("-")
                    let trailDash = tok.text.hasSuffix("-")
                    var subStart = tok.range.lowerBound
                    var subRanges: [Range<String.Index>] = []
                    var cur = tok.range.lowerBound
                    while cur < tok.range.upperBound {
                        if fullText[cur] == "-" {
                            if subStart < cur {
                                subRanges.append(subStart..<cur)
                            }
                            subStart = fullText.index(after: cur)
                        }
                        cur = fullText.index(after: cur)
                    }
                    if subStart < tok.range.upperBound {
                        subRanges.append(subStart..<tok.range.upperBound)
                    }
                    if subRanges.count >= 2 {
                        for (sIdx, sRange) in subRanges.enumerated() {
                            var sText = String(fullText[sRange])
                            if sIdx == 0 {
                                if leadDash && !sText.hasPrefix("-") { sText = "-" + sText }
                                sText += "-"
                            } else if sIdx == subRanges.count - 1 {
                                sText = "-" + sText
                                if trailDash && !sText.hasSuffix("-") { sText += "-" }
                            } else {
                                sText = "-" + sText + "-"
                            }
                            pieces.append(WordPiece(text: sText, range: sRange))
                        }
                        pendingLeadDash = false
                        tIdx += 1
                        continue
                    }
                }

                let pieceText = (pendingLeadDash && !tok.text.hasPrefix("-")) ? ("-" + tok.text) : tok.text
                pieces.append(WordPiece(text: pieceText, range: tok.range))
                pendingLeadDash = false
                tIdx += 1
            }

            let lineNormY = 1.0 - Double(lineBox.midY)
            for piece in pieces {
                let bb = (try? top.boundingBox(for: piece.range)?.boundingBox) ?? lineBox
                let normX = Double(bb.midX)
                output.append(
                    StripTextObservation(
                        text: piece.text,
                        normalizedCenterX: normX,
                        normalizedCenterY: lineNormY,
                        stripCenterX: stripWidth.map { normX * $0 },
                        stripMinX: stripWidth.map { Double(bb.minX) * $0 },
                        stripMaxX: stripWidth.map { Double(bb.maxX) * $0 },
                        canonicalCenterY: canonicalHeight.map { lineNormY * $0 },
                        confidence: top.confidence
                    )
                )
            }
        }

        return output
            .filter { !$0.text.isEmpty }
            .sorted {
                if abs($0.normalizedCenterY - $1.normalizedCenterY) > 0.12 {
                    return $0.normalizedCenterY < $1.normalizedCenterY
                }
                return $0.normalizedCenterX < $1.normalizedCenterX
            }
    }
}
