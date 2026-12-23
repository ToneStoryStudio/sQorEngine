import Foundation
import sQorCore

/// Normalized horizontal position of a single note/rest event on its source PDF page (`0 = left`, `1 = right`).
public struct EventLayoutX: Sendable, Hashable {
    public var tickOffset: Int
    public var durationTicks: Int
    public var normX: Double

    public init(tickOffset: Int, durationTicks: Int, normX: Double) {
        self.tickOffset = tickOffset
        self.durationTicks = durationTicks
        self.normX = normX
    }
}

/// Normalized top-left `[0, 1]` bounding box of one decoded measure on its source PDF page,
/// enabling live playback cursor/playhead overlays without polluting the pure musical `LeadSheet` IR.
public struct MeasureLayoutRect: Sendable, Hashable {
    public var measureNumber: Int
    /// 1-based page number in the source PDF.
    public var pageNumber: Int
    /// Normalized left X (`0...1`, origin top-left).
    public var normX: Double
    /// Normalized top Y (`0...1`, origin top-left).
    public var normY: Double
    /// Normalized width (`0...1`).
    public var normWidth: Double
    /// Normalized height (`0...1`).
    public var normHeight: Double
    /// Per-event horizontal positions inside this measure for note-accurate playhead interpolation.
    public var eventNormXs: [EventLayoutX]

    public init(
        measureNumber: Int,
        pageNumber: Int,
        normX: Double,
        normY: Double,
        normWidth: Double,
        normHeight: Double,
        eventNormXs: [EventLayoutX] = []
    ) {
        self.measureNumber = measureNumber
        self.pageNumber = pageNumber
        self.normX = normX
        self.normY = normY
        self.normWidth = normWidth
        self.normHeight = normHeight
        self.eventNormXs = eventNormXs
    }
}

/// High-level cross-platform (macOS + iOS) facade orchestrating:
/// `LeadSheetSlicer` (`sQorCore.PageSlicer` + optional `PagePreprocessor`)
/// → `LeadSheetDetector` (`sQorCore.YOLOStripDetector`)
/// → `LeadSheetBarDecoder` (`PitchStateResolver` + glyph-driven rhythm/meter)
/// + `VisionChordsLyrics` (chords, rehearsal marks, multi-verse lyrics)
/// → `LeadSheet` IR.
public struct LeadSheetRecognizer: Sendable {
    public var slicer: LeadSheetSlicer
    public var detector: LeadSheetDetector?
    public var ocr: VisionChordsLyrics

    public init(
        slicer: LeadSheetSlicer = LeadSheetSlicer(),
        detector: LeadSheetDetector? = nil,
        ocr: VisionChordsLyrics = VisionChordsLyrics()
    ) {
        self.slicer = slicer
        self.detector = detector
        self.ocr = ocr
    }

    /// Recognizes a lead sheet PDF or image into the clean `LeadSheet` IR.
    /// Optionally writes per-bar detection debug PNGs into `debugBoxesDir` when provided.
    public func recognize(
        pdfURL: URL,
        pageNumbers: [Int]? = nil,
        pagePreprocessor: (any PagePreprocessor)? = nil,
        debugBoxesDir: URL? = nil
    ) throws -> LeadSheet {
        return try recognizeWithLayout(
            pdfURL: pdfURL,
            pageNumbers: pageNumbers,
            pagePreprocessor: pagePreprocessor,
            debugBoxesDir: debugBoxesDir
        ).leadSheet
    }

    /// Recognizes a lead sheet PDF or image into the clean `LeadSheet` IR AND returns
    /// per-measure normalized `[0, 1]` PDF bounding boxes + notehead X anchors for live playhead overlays.
    public func recognizeWithLayout(
        pdfURL: URL,
        pageNumbers: [Int]? = nil,
        pagePreprocessor: (any PagePreprocessor)? = nil,
        debugBoxesDir: URL? = nil
    ) throws -> (leadSheet: LeadSheet, barLayouts: [MeasureLayoutRect]) {
        let docSlice = try slicer.slice(url: pdfURL, pageNumbers: pageNumbers, pagePreprocessor: pagePreprocessor)

        if let debugDir = debugBoxesDir {
            try FileManager.default.createDirectory(at: debugDir, withIntermediateDirectories: true)
        }

        var measures: [Measure] = []
        var barLayouts: [MeasureLayoutRect] = []
        var barHasVoltaBracket: [Bool] = []
        var barStartsNewVoltaBracket: [Bool] = []
        var barExplicitVoltaNums: [[Int]?] = []
        var barYOLOCodaFromGlyph: [Bool] = []
        var barYOLOSegnoFromGlyph: [Bool] = []
        var decoderState = LeadSheetDecoderState()
        var measureNumber = 1

        for (pageIdx, page) in docSlice.pages.enumerated() {
            var isFirstNonEmptySystemOnPage = true
            for sysSlice in page.systems {
                let rawAboveObs: [StripTextObservation]
                let belowObs: [StripTextObservation]
                if let bands = sysSlice.textBands {
                    rawAboveObs = (try? ocr.recognizeAboveStaff(in: bands)) ?? []
                    belowObs = (try? ocr.recognizeBelowStaff(in: bands)) ?? []
                } else {
                    rawAboveObs = []
                    belowObs = []
                }
                let aboveObs = expandMultiChordObservations(rawAboveObs)

                // Assign vertical verse numbers (1, 2, 3...) to stacked below-staff lyric lines
                let belowVerseAssignments = assignVerseRows(belowObs)

                // Pass 1: Run YOLO symbol detection + prune false classical barlines
                // (e.g., header-only `[Clef + KeySig + TimeSig |:]` splits, `6/8` or `₵` cut-time splits, and pitched note-stem splits)
                let (effectiveBars, barDetectionsList) = detectAndPruneFalseBarlines(in: sysSlice)

                // Pass 2: Decode all bars in this system so system-level roadmap OCR can align to bar boundaries
                var sysDecoded: [DecodedBarResult] = []
                sysDecoded.reserveCapacity(effectiveBars.count)
                var tempMeasureNum = measureNumber
                for (barLocalIdx, bar) in effectiveBars.enumerated() {
                    let detections = barDetectionsList[barLocalIdx]

                    if let debugDir = debugBoxesDir, !detections.isEmpty {
                        let anns = detections.map { d in
                            BarAnnotation(
                                label: d.kind.rawValue,
                                confidence: Double(d.confidence),
                                coordinates: AnnotationCoord(x: d.centerX, y: d.centerY, width: d.width, height: d.height)
                            )
                        }
                        let fname = String(format: "p%02d_s%02d_b%03d_pred.png", page.pageNumber, sysSlice.system.systemIdx, tempMeasureNum)
                        try? bar.cropGray.writeAnnotatedPredPNG(annotations: anns, to: debugDir.appendingPathComponent(fname))
                    }

                    let decoded = LeadSheetBarDecoder.decodeBar(
                        measureNumber: tempMeasureNum,
                        bar: bar,
                        detections: detections,
                        state: &decoderState,
                        tempoBPMForFirstBar: docSlice.detectedBPM
                    )
                    sysDecoded.append(decoded)
                    tempMeasureNum += 1
                }

                // Pass 2b: Extract roadmap directives (D.S./D.C., To Coda, Coda, Fine, Play Nx, voltas)
                // across the entire system above-staff band BEFORE chord filtering.
                let sysFormInfo = extractSystemRoadmapAndVoltas(
                    bars: effectiveBars,
                    sysDecoded: &sysDecoded,
                    aboveObs: aboveObs,
                    rawAboveObs: rawAboveObs,
                    textBands: sysSlice.textBands
                )

                // Pass 2c: Attach multi-verse lyrics once across the entire system onto unique sounded noteheads
                // (prevents any syllable near a barline from duplicating across two adjacent bars).
                if sysSlice.textBands != nil && !belowVerseAssignments.isEmpty {
                    attachLyricsToSystem(
                        belowVerseAssignments: belowVerseAssignments,
                        sysDecoded: &sysDecoded
                    )
                }

                for (barLocalIdx, bar) in effectiveBars.enumerated() {
                    let detections = barDetectionsList[barLocalIdx]
                    var decoded = sysDecoded[barLocalIdx]
                    decoded.measure.number = measureNumber

                    // Record exact source system / page breaks so exported engravings mirror original bar phrasing
                    if barLocalIdx == 0 && !measures.isEmpty {
                        if pageIdx > 0 && isFirstNonEmptySystemOnPage {
                            decoded.measure.layoutBreak = .page
                        } else {
                            decoded.measure.layoutBreak = .system
                        }
                    }
                    if barLocalIdx == 0 {
                        isFirstNonEmptySystemOnPage = false
                    }

                    // Retroactively stitch incoming cross-bar ties & clear false finalBar before `|:`
                    if !measures.isEmpty {
                        if decoded.measure.barlineLeft == .repeatStart && measures[measures.count - 1].barlineRight == .finalBar {
                            measures[measures.count - 1].barlineRight = nil
                        }
                        if let firstNote = decoded.measure.events.first, !firstNote.isRest, firstNote.tieStop,
                           let prevLastIdx = measures[measures.count - 1].events.lastIndex(where: { !$0.isRest }),
                           !measures[measures.count - 1].events[prevLastIdx].tieStart,
                           measures[measures.count - 1].events[prevLastIdx].pitch == firstNote.pitch
                        {
                            measures[measures.count - 1].events[prevLastIdx].tieStart = true
                        }
                    }

                    let barX0 = Double(bar.xStartStrip)
                    let barX1 = Double(bar.xEndStrip)
                    let barWidth = max(1.0, barX1 - barX0)

                    // Attach chords & rehearsal marks from unclipped above-staff band (skipping consumed roadmap tokens)
                    let barAbove: [StripTextObservation]
                    if sysSlice.textBands != nil {
                        barAbove = aboveObs.enumerated().compactMap { idx, obs in
                            guard !sysFormInfo.consumedAboveObsIndices.contains(idx),
                                  let sx = obs.stripCenterX,
                                  sx >= barX0 - 16.0 && sx < barX1 - 4.0
                            else { return nil }
                            return obs
                        }
                    } else {
                        barAbove = (try? ocr.recognizeChords(in: bar)) ?? []
                    }

                    var barChords: [ChordEvent] = []
                    for obs in barAbove {
                        let cleaned = obs.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if decoded.measure.rehearsalMark == nil, isRehearsalMark(cleaned) {
                            decoded.measure.rehearsalMark = cleaned
                            continue
                        }
                        if let bands = sysSlice.textBands, isBoxedRehearsalLetter(obs: obs, in: bands) {
                            if decoded.measure.rehearsalMark == nil {
                                decoded.measure.rehearsalMark = cleaned
                            }
                            continue
                        }
                        // Support glued volta + chord strings (e.g. "1. Am7", "1D", "2D") without losing the chord
                        let chordCandidate: String
                        if let glued = RoadmapTextParser.extractLeadingVoltaPrefix(from: cleaned),
                           parseCleanChordSymbol(glued.remainder) != nil
                        {
                            chordCandidate = glued.remainder
                        } else {
                            chordCandidate = cleaned
                        }
                        if let chord = parseCleanChordSymbol(chordCandidate) {
                            let tick = snapObservationToTick(
                                obs: obs,
                                barX0: barX0,
                                barWidth: barWidth,
                                decoded: decoded,
                                measureTicks: decoderState.activeTimeSignature.measureDurationTicks
                            )
                            if !barChords.contains(where: { abs($0.tickOffset - tick) < 120 && $0.chord.symbol == chord.symbol }) {
                                barChords.append(ChordEvent(tickOffset: tick, chord: chord))
                            }
                        }
                    }
                    decoded.measure.chords = barChords.sorted { $0.tickOffset < $1.tickOffset }

                    // Compute normalized [0, 1] top-left PDF page rect for this bar & its decoded events
                    let pageW = Double(max(1, page.pageWidth))
                    let pageH = Double(max(1, page.pageHeight))
                    let stripToPage = sysSlice.system.staffSpace / Double(PageSlicer.staffSpacePx)
                    let mapStripXToNormX: (Double) -> Double = { sx in
                        let px = Double(sysSlice.system.xLeft) + (sx - Double(sysSlice.xLeftOnStrip)) * stripToPage
                        return max(0.0, min(1.0, px / pageW))
                    }
                    let barNormX0 = mapStripXToNormX(barX0)
                    let barNormX1 = mapStripXToNormX(barX1)
                    let barNormW = max(0.002, barNormX1 - barNormX0)
                    let pageY0 = max(0.0, sysSlice.system.topLineY - 2.0 * sysSlice.system.staffSpace)
                    let pageY1 = min(pageH, sysSlice.system.topLineY + 6.0 * sysSlice.system.staffSpace)
                    let barNormY = pageY0 / pageH
                    let barNormH = max(0.005, (pageY1 - pageY0) / pageH)

                    let eventLayoutXs: [EventLayoutX] = zip(decoded.measure.events, decoded.eventStripXs).map { ev, sx in
                        EventLayoutX(
                            tickOffset: ev.tickOffset,
                            durationTicks: ev.durationTicks,
                            normX: mapStripXToNormX(sx)
                        )
                    }

                    let hasVB = (decoded.voltaBracketStripSpan != nil) || sysFormInfo.voltaBracketBars.contains(barLocalIdx)
                    let startsNewVB = sysFormInfo.voltaBracketStartBars.contains(barLocalIdx)
                    let explicitVolta = sysFormInfo.voltaNumbersByBar[barLocalIdx]
                    let hasYOLOCoda = (decoded.yoloCodaStripX != nil) || sysFormInfo.visualCodaBars.contains(barLocalIdx)
                    let hasYOLOSegno = (decoded.yoloSegnoStripX != nil) || sysFormInfo.visualSegnoBars.contains(barLocalIdx)

                    // Expand multi-measure H-bar rests (e.g. `4`, `8`, `9` printed above a thick horizontal rest bar)
                    if let multiRestCount = detectMultiMeasureRestCount(
                        bar: bar,
                        barLocalIdx: barLocalIdx,
                        detections: detections,
                        decoded: decoded,
                        barAbove: barAbove
                    ), multiRestCount >= 2 {
                        let finalRightBarline = decoded.measure.barlineRight
                        decoded.measure.barlineRight = nil
                        if decoded.measure.events.isEmpty {
                            decoded.measure.events = [
                                NoteEvent(tickOffset: 0, durationTicks: decoderState.activeTimeSignature.measureDurationTicks, pitch: nil)
                            ]
                        }
                        measures.append(decoded.measure)
                        barHasVoltaBracket.append(hasVB)
                        barStartsNewVoltaBracket.append(startsNewVB)
                        barExplicitVoltaNums.append(explicitVolta)
                        barYOLOCodaFromGlyph.append(hasYOLOCoda)
                        barYOLOSegnoFromGlyph.append(hasYOLOSegno)
                        let sliceW = barNormW / Double(multiRestCount)
                        barLayouts.append(
                            MeasureLayoutRect(
                                measureNumber: measureNumber,
                                pageNumber: page.pageNumber,
                                normX: barNormX0,
                                normY: barNormY,
                                normWidth: sliceW,
                                normHeight: barNormH
                            )
                        )
                        measureNumber += 1

                        let wholeRestTicks = decoderState.activeTimeSignature.measureDurationTicks
                        for k in 1..<multiRestCount {
                            let restMeasure = Measure(
                                number: measureNumber,
                                barlineRight: (k == multiRestCount - 1) ? finalRightBarline : nil,
                                events: [NoteEvent(tickOffset: 0, durationTicks: wholeRestTicks, pitch: nil)]
                            )
                            measures.append(restMeasure)
                            barHasVoltaBracket.append(hasVB)
                            barStartsNewVoltaBracket.append(false)
                            barExplicitVoltaNums.append(nil)
                            barYOLOCodaFromGlyph.append(false)
                            barYOLOSegnoFromGlyph.append(false)
                            barLayouts.append(
                                MeasureLayoutRect(
                                    measureNumber: measureNumber,
                                    pageNumber: page.pageNumber,
                                    normX: barNormX0 + Double(k) * sliceW,
                                    normY: barNormY,
                                    normWidth: sliceW,
                                    normHeight: barNormH
                                )
                            )
                            measureNumber += 1
                        }
                    } else {
                        measures.append(decoded.measure)
                        barHasVoltaBracket.append(hasVB)
                        barStartsNewVoltaBracket.append(startsNewVB)
                        barExplicitVoltaNums.append(explicitVolta)
                        barYOLOCodaFromGlyph.append(hasYOLOCoda)
                        barYOLOSegnoFromGlyph.append(hasYOLOSegno)
                        barLayouts.append(
                            MeasureLayoutRect(
                                measureNumber: measureNumber,
                                pageNumber: page.pageNumber,
                                normX: barNormX0,
                                normY: barNormY,
                                normWidth: barNormW,
                                normHeight: barNormH,
                                eventNormXs: eventLayoutXs
                            )
                        )
                        measureNumber += 1
                    }
                }
            }
        }

        // Pass 3: Score-level form reconciliation (multi-bar voltas, VoltaEnding start/stop, Segno/Coda dedupe)
        reconcileScoreForm(
            measures: &measures,
            barHasVoltaBracket: barHasVoltaBracket,
            barStartsNewVoltaBracket: barStartsNewVoltaBracket,
            barExplicitVoltaNums: barExplicitVoltaNums,
            barYOLOCodaFromGlyph: barYOLOCodaFromGlyph,
            barYOLOSegnoFromGlyph: barYOLOSegnoFromGlyph
        )

        let headerMeta: PageHeaderMetadata
        if let p1Header = docSlice.pages.first?.pageHeaderGray {
            headerMeta = (try? ocr.recognizePageHeader(in: p1Header)) ?? PageHeaderMetadata()
        } else {
            headerMeta = PageHeaderMetadata()
        }

        // Estimate DPI-independent source page & staff scale so exported MusicXML fits the same bars/system
        let sourceLayout: SourcePageLayout? = {
            guard let firstPage = docSlice.pages.first, firstPage.pageWidth > 0, firstPage.pageHeight > 0 else {
                return nil
            }
            let pageW = Double(firstPage.pageWidth)
            let pageH = Double(firstPage.pageHeight)
            let allSystems = docSlice.pages.flatMap(\.systems)
            let staffSpaces = allSystems.map { $0.system.staffSpace }.filter { $0 > 2.0 }.sorted()
            guard !staffSpaces.isEmpty else { return nil }
            let medianSP = staffSpaces[staffSpaces.count / 2]

            let sideMargins = allSystems.compactMap { s -> Double? in
                let lm = Double(s.system.xLeft)
                let rm = pageW - Double(s.system.xRight)
                guard lm >= 0 && rm >= 0 else { return nil }
                return min(lm, rm)
            }.sorted()
            let medianMarginPx = sideMargins.isEmpty ? (pageW * 0.05) : sideMargins[sideMargins.count / 2]

            let widthMM = 210.0
            let heightMM = max(140.0, min(360.0, widthMM * (pageH / pageW)))
            let staffHeightMM = max(4.2, min(8.2, widthMM * (4.0 * medianSP / pageW)))
            let marginMM = max(8.0, min(20.0, widthMM * (medianMarginPx / pageW)))
            return SourcePageLayout(
                staffHeightMM: (staffHeightMM * 100.0).rounded() / 100.0,
                pageWidthMM: widthMM,
                pageHeightMM: (heightMM * 10.0).rounded() / 10.0,
                horizontalMarginMM: (marginMM * 10.0).rounded() / 10.0
            )
        }()

        let fallbackTitle = pdfURL.deletingPathExtension().lastPathComponent
        let resolvedTitle = (headerMeta.title?.isEmpty == false) ? headerMeta.title! : fallbackTitle
        let meta = LeadSheetMetadata(
            title: resolvedTitle,
            subtitle: headerMeta.subtitle,
            composer: headerMeta.composer,
            tempoBPM: docSlice.detectedBPM ?? 120.0,
            sourceFile: pdfURL.lastPathComponent,
            sourcePageCount: docSlice.totalPagesInDocument,
            sourceLayout: sourceLayout
        )
        return (LeadSheet(metadata: meta, measures: measures), barLayouts)
    }

    // MARK: - YOLO-Guided False-Barline Veto, Interior Split & Header-Only Merge

    /// Exact horizontal X coordinate of `bar.xStartStrip` inside `bar.cropGray`.
    private func barLeftEdgeX(_ bar: SlicedBar, marginPx: Int = 24) -> Double {
        let b1Local = bar.xStartStrip - max(0, bar.xStartStrip - marginPx)
        return Double(bar.padLeft + b1Local)
    }

    /// Exact horizontal X coordinate of `bar.xEndStrip` inside `bar.cropGray`.
    private func barRightEdgeX(_ bar: SlicedBar, marginPx: Int = 24) -> Double {
        return barLeftEdgeX(bar, marginPx: marginPx) + Double(bar.xEndStrip - bar.xStartStrip)
    }

    /// Runs `LeadSheetDetector` on a system's bars and refines `PageSlicer`'s classical barlines using YOLO:
    /// 0. Interior split: if a bar contains a clear high-confidence interior YOLO barline (e.g. a narrow `<140px`
    ///    pickup bar skipped by `minBarWidthPx`), insert it and re-slice.
    /// 1. Header-only merge: merges `bar[0]` when it contains only compact header glyphs (`[Clef + Key + TimeSig |:]`)
    ///    without a wide empty measure gap.
    /// 2. False-barline veto: prunes interior splits when neither side detects a barline, a beam crosses the cut,
    ///    or a stem/notehead collides directly with the cut.
    private func detectAndPruneFalseBarlines(in sysSlice: LeadSheetSystemSlice) -> ([SlicedBar], [[SymbolDetection]]) {
        guard let det = detector, sysSlice.bars.count >= 1, sysSlice.barlineXs.count == sysSlice.bars.count + 1 else {
            let dets = sysSlice.bars.map { bar in
                (try? detector?.detect(in: bar, minConfidence: 0.15)) ?? []
            }
            return (sysSlice.bars, dets)
        }

        let marginPx = slicer.barMarginPx
        var currentBarlines = sysSlice.barlineXs
        var currentBars = sysSlice.bars
        var detCache: [String: [SymbolDetection]] = [:]

        func detectCached(_ bar: SlicedBar) -> [SymbolDetection] {
            let key = "\(bar.xStartStrip)_\(bar.xEndStrip)"
            if let hit = detCache[key] { return hit }
            let d = (try? det.detect(in: bar, minConfidence: 0.15)) ?? []
            detCache[key] = d
            return d
        }

        // Pass 0 (up to 2 iterations): Recover missed interior barlines
        // (e.g. narrow <140px pickup bars, dotted barlines, or tie-crossed barlines skipped by PageSlicer)
        for _ in 0..<2 {
            let initialDets = currentBars.map { detectCached($0) }
            var addedXs: [Int] = []
            for (bar, dets) in zip(currentBars, initialDets) {
                let leftX = barLeftEdgeX(bar, marginPx: marginPx)
                let rightX = barRightEdgeX(bar, marginPx: marginPx)
                let interiorCands = dets.filter { d in
                    guard d.confidence >= 0.32 else { return false }
                    switch d.kind {
                    case .barline, .barlineDouble, .barlineFinal, .barlineRepeatLeft, .barlineRepeatRight:
                        break
                    default:
                        return false
                    }
                    // Require staff-spanning vertical geometry (normal 5-line staff height is 80px)
                    guard d.height >= 64.0, abs(d.centerY - bar.staffCenterY) <= 14.0 else { return false }
                    guard d.centerX >= leftX + 52.0 && d.centerX <= rightX - 52.0 else { return false }
                    // Never split on a beam, notehead/stem collision, or nearby stem
                    if hasBeamCrossing(in: dets, atEdgeX: d.centerX) { return false }
                    if hasNoteOrStemCollision(in: dets, atEdgeX: d.centerX) { return false }
                    if dets.contains(where: { $0.kind == .stem && $0.confidence >= 0.40 && abs($0.centerX - d.centerX) <= 12.0 }) {
                        return false
                    }
                    // Require musical content on both sides, OR music on left + wide empty spacer on right
                    // (excluding trailing courtesy key-signature / time-signature blocks like `|| bbbb` at system end)
                    let hasMusicLeft = hasMusicGlyph(in: dets, minX: leftX - 4.0, maxX: d.centerX - 8.0)
                    let hasMusicRight = hasMusicGlyph(in: dets, minX: d.centerX + 8.0, maxX: rightX + 4.0)
                    if hasMusicLeft && hasMusicRight {
                        return true
                    }
                    if hasMusicLeft && !hasMusicRight && (rightX - d.centerX) >= 90.0 {
                        let rightHeaderGlyphs = dets.contains { r in
                            guard r.confidence >= 0.25, r.centerX > d.centerX + 4.0, r.centerX <= rightX + 4.0 else {
                                return false
                            }
                            switch r.kind {
                            case .clefTreble, .clefBass, .clefAlto,
                                 .accidentalSharp, .accidentalFlat, .accidentalNatural,
                                 .timeSigCommon, .timeSigCut,
                                 .timeSig0, .timeSig1, .timeSig2, .timeSig3, .timeSig4,
                                 .timeSig5, .timeSig6, .timeSig7, .timeSig8, .timeSig9:
                                return true
                            default:
                                return false
                            }
                        }
                        return !rightHeaderGlyphs
                    }
                    return false
                }
                for cand in interiorCands {
                    let stripX = Int((Double(bar.xStartStrip) + (cand.centerX - leftX)).rounded())
                    if stripX > bar.xStartStrip + 45 && stripX < bar.xEndStrip - 45 {
                        if !currentBarlines.contains(where: { abs($0 - stripX) < 45 })
                            && !addedXs.contains(where: { abs($0 - stripX) < 45 })
                        {
                            addedXs.append(stripX)
                        }
                    }
                }
            }
            if addedXs.isEmpty {
                break
            }
            currentBarlines = (currentBarlines + addedXs).sorted()
            currentBars = PageSlicer.sliceSystemIntoBars(
                strip: sysSlice.stripGray,
                systemIdx: sysSlice.system.systemIdx,
                barlineXs: currentBarlines,
                staffCenterY: sysSlice.verifiedCenterY,
                marginPx: marginPx
            )
        }

        // Pass 1..3: Prune false classical barline splits
        for _ in 0..<3 {
            let detsList = currentBars.map { detectCached($0) }
            guard currentBars.count >= 2 else { return (currentBars, detsList) }

            var keepBarline = [Bool](repeating: true, count: currentBarlines.count)
            var prunedAny = false

            for i in 1..<(currentBarlines.count - 1) {
                let leftBar = currentBars[i - 1]
                let rightBar = currentBars[i]
                let leftDets = detsList[i - 1]
                let rightDets = detsList[i]

                let leftRightEdgeX = barRightEdgeX(leftBar, marginPx: marginPx)
                let rightLeftEdgeX = barLeftEdgeX(rightBar, marginPx: marginPx)

                // Rule 1: Compact header-only phantom bar at start of system (`[Clef + KeySig + TimeSig |:]`)
                if i == 1 && isCompactHeaderOnlyBar(leftDets, rightEdgeX: leftRightEdgeX) {
                    keepBarline[i] = false
                    prunedAny = true
                    continue
                }

                // High-confidence special barlines (repeat/double/final) are structural boundaries
                let hasStrongSpecialBarline = hasStrongSpecialYOLOBarline(in: leftDets, nearX: leftRightEdgeX, tolerance: 24.0)
                    || hasStrongSpecialYOLOBarline(in: rightDets, nearX: rightLeftEdgeX, tolerance: 24.0)

                // Rule 2A: Neither side sees ANY YOLO barline near the boundary -> false stem / `6/8` / `₵` split
                let hasLeftEdgeBarline = hasYOLOBarline(in: leftDets, nearX: leftRightEdgeX, tolerance: 22.0)
                let hasRightEdgeBarline = hasYOLOBarline(in: rightDets, nearX: rightLeftEdgeX, tolerance: 22.0)
                if !hasLeftEdgeBarline && !hasRightEdgeBarline {
                    keepBarline[i] = false
                    prunedAny = true
                    continue
                }

                if !hasStrongSpecialBarline {
                    // Rule 2B: A beam crosses the boundary on either side -> guaranteed mid-bar stem split
                    if hasBeamCrossing(in: leftDets, atEdgeX: leftRightEdgeX)
                        || hasBeamCrossing(in: rightDets, atEdgeX: rightLeftEdgeX)
                    {
                        keepBarline[i] = false
                        prunedAny = true
                        continue
                    }

                    // Rule 2C: A notehead or stem+notehead collides directly with the boundary on either side
                    if hasNoteOrStemCollision(in: leftDets, atEdgeX: leftRightEdgeX)
                        || hasNoteOrStemCollision(in: rightDets, atEdgeX: rightLeftEdgeX)
                    {
                        keepBarline[i] = false
                        prunedAny = true
                        continue
                    }

                    // Rule 2D: Strong stem directly on the boundary on a side that has no strong barline there
                    let leftStemNoBar = hasStrongStemAtEdge(in: leftDets, atEdgeX: leftRightEdgeX)
                        && !hasYOLOBarline(in: leftDets, nearX: leftRightEdgeX, tolerance: 16.0, minConf: 0.65)
                    let rightStemNoBar = hasStrongStemAtEdge(in: rightDets, atEdgeX: rightLeftEdgeX)
                        && !hasYOLOBarline(in: rightDets, nearX: rightLeftEdgeX, tolerance: 16.0, minConf: 0.65)
                    if leftStemNoBar || rightStemNoBar {
                        keepBarline[i] = false
                        prunedAny = true
                        continue
                    }
                }
            }

            if !prunedAny {
                return (currentBars, detsList)
            }

            let nextBarlines = currentBarlines.enumerated().compactMap { keepBarline[$0.offset] ? $0.element : nil }
            guard nextBarlines.count >= 2, nextBarlines.count < currentBarlines.count else {
                return (currentBars, detsList)
            }
            currentBarlines = nextBarlines
            currentBars = PageSlicer.sliceSystemIntoBars(
                strip: sysSlice.stripGray,
                systemIdx: sysSlice.system.systemIdx,
                barlineXs: currentBarlines,
                staffCenterY: sysSlice.verifiedCenterY,
                marginPx: marginPx
            )
        }

        return (currentBars, currentBars.map { detectCached($0) })
    }

    private func hasMusicGlyph(in detections: [SymbolDetection], minX: Double, maxX: Double) -> Bool {
        return detections.contains { det in
            guard det.confidence >= 0.25, det.centerX >= minX, det.centerX <= maxX else { return false }
            switch det.kind {
            case .noteheadFilled, .noteheadHalf, .noteheadWhole,
                 .restWhole, .restHalf, .restQuarter, .restEighth, .rest16th, .rest32nd:
                return true
            default:
                return false
            }
        }
    }

    private func isCompactHeaderOnlyBar(_ detections: [SymbolDetection], rightEdgeX: Double) -> Bool {
        if hasMusicGlyph(in: detections, minX: -1e6, maxX: 1e6) {
            return false
        }
        var maxHeaderRightX: Double? = nil
        for det in detections where det.confidence >= 0.25 {
            switch det.kind {
            case .clefTreble, .clefBass, .clefAlto,
                 .accidentalSharp, .accidentalFlat,
                 .timeSigCommon, .timeSigCut,
                 .timeSig0, .timeSig1, .timeSig2, .timeSig3, .timeSig4,
                 .timeSig5, .timeSig6, .timeSig7, .timeSig8, .timeSig9:
                let rx = det.x + det.width
                if maxHeaderRightX == nil || rx > maxHeaderRightX! {
                    maxHeaderRightX = rx
                }
            default:
                break
            }
        }
        guard let headerEnd = maxHeaderRightX else { return false }
        // Distinguish a true empty/rest bar (wide blank staff > ~100px after time sig, e.g. rounds)
        // from a compact `[Clef + Key + TimeSig |:]` header split (gap typically 20..70px).
        return (rightEdgeX - headerEnd) <= 100.0
    }

    private func hasYOLOBarline(
        in detections: [SymbolDetection],
        nearX: Double,
        tolerance: Double,
        minConf: Float = 0.22
    ) -> Bool {
        return detections.contains { det in
            guard det.confidence >= minConf, abs(det.centerX - nearX) <= tolerance else { return false }
            switch det.kind {
            case .barline, .barlineRepeatLeft, .barlineRepeatRight, .barlineDouble, .barlineFinal:
                return true
            default:
                return false
            }
        }
    }

    private func hasStrongSpecialYOLOBarline(in detections: [SymbolDetection], nearX: Double, tolerance: Double) -> Bool {
        return detections.contains { det in
            guard det.confidence >= 0.70, abs(det.centerX - nearX) <= tolerance else { return false }
            switch det.kind {
            case .barlineRepeatLeft, .barlineRepeatRight, .barlineDouble, .barlineFinal:
                return true
            default:
                return false
            }
        }
    }

    private func hasBeamCrossing(in detections: [SymbolDetection], atEdgeX edgeX: Double) -> Bool {
        return detections.contains { det in
            det.kind == .beam && det.confidence >= 0.35
                && (det.x - 10.0) <= edgeX && (det.x + det.width + 10.0) >= edgeX
        }
    }

    private func hasStrongStemAtEdge(in detections: [SymbolDetection], atEdgeX edgeX: Double) -> Bool {
        return detections.contains { det in
            det.kind == .stem && det.confidence >= 0.60 && abs(det.centerX - edgeX) <= 8.0
        }
    }

    private func hasNoteOrStemCollision(in detections: [SymbolDetection], atEdgeX edgeX: Double) -> Bool {
        let noteheads = detections.filter { det in
            guard det.confidence >= 0.35 else { return false }
            switch det.kind {
            case .noteheadFilled, .noteheadHalf, .noteheadWhole:
                return true
            default:
                return false
            }
        }
        // A real barline never cuts directly through a notehead
        for nh in noteheads where nh.confidence >= 0.45 {
            if edgeX >= nh.x - 4.0 && edgeX <= nh.x + nh.width + 4.0 {
                return true
            }
        }
        // A vertical note stem right on the boundary attached to a notehead is a classic false stem split
        for st in detections where st.kind == .stem && st.confidence >= 0.45 && abs(st.centerX - edgeX) <= 10.0 {
            let hasAttachedNotehead = noteheads.contains { nh in
                let horizOK = st.centerX >= nh.x - 14.0 && st.centerX <= (nh.x + nh.width) + 14.0
                let vertOK = (st.y + st.height) >= nh.y - 14.0 && st.y <= (nh.y + nh.height) + 14.0
                return horizOK && vertOK
            }
            if hasAttachedNotehead {
                return true
            }
        }
        return false
    }

    // MARK: - Multi-Measure H-Bar Rest Detection & Expansion

    /// Detects a printed multi-measure H-bar rest (e.g. `4`, `8`, `9` above a thick horizontal rest bar)
    /// and returns the measure count (`2...64`) when present.
    private func detectMultiMeasureRestCount(
        bar: SlicedBar,
        barLocalIdx: Int,
        detections: [SymbolDetection],
        decoded: DecodedBarResult,
        barAbove: [StripTextObservation]
    ) -> Int? {
        // Must have zero pitched notes
        if decoded.measure.events.contains(where: { !$0.isRest }) {
            return nil
        }

        let leftEdgeX = barLeftEdgeX(bar, marginPx: slicer.barMarginPx)
        let rightEdgeX = barRightEdgeX(bar, marginPx: slicer.barMarginPx)

        // Locate the horizontal H-bar rest via wide YOLO `rest_whole` (width >= 65, height >= 20)
        // OR directly from the thick horizontal black bar centered on `staffCenterY`.
        var restCropCenterX: Double? = nil
        if let wideRest = detections
            .filter({ $0.kind == .restWhole && $0.confidence >= 0.30 && $0.width >= 65.0 && $0.height >= 20.0 })
            .max(by: { $0.width < $1.width })
        {
            restCropCenterX = wideRest.centerX
        } else if let span = findHorizontalMultiRestSpan(
            in: bar.cropGray,
            leftX: Int(leftEdgeX.rounded()) + 12,
            rightX: Int(rightEdgeX.rounded()) - 12,
            middleLineY: Int(bar.staffCenterY.rounded())
        ) {
            restCropCenterX = Double(span.0 + span.1) * 0.5
        }

        guard let cropCX = restCropCenterX else { return nil }
        let restStripCX = Double(bar.xStartStrip) + (cropCX - leftEdgeX)
        let barX0 = Double(bar.xStartStrip)

        // 1. Check already-extracted `aboveObs` for a pure integer centered above the H-bar rest
        let intCands: [(val: Int, dist: Double)] = barAbove.compactMap { obs in
            guard let sx = obs.stripCenterX else { return nil }
            // Ignore system-start measure numbers sitting over the clef
            if barLocalIdx == 0 && sx < barX0 + 48.0 { return nil }
            let trimmed = obs.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber),
                  let n = Int(trimmed), n >= 2, n <= 64
            else { return nil }
            let dist = abs(sx - restStripCX)
            guard dist <= 75.0 else { return nil }
            return (n, dist)
        }
        if let best = intCands.min(by: { $0.dist < $1.dist }) {
            return best.val
        }

        // 2. Fallback: focused Vision OCR directly on the cropped patch above the H-bar rest
        let midY = Int(bar.staffCenterY.rounded())
        let px0 = max(0, Int(cropCX.rounded()) - 48)
        let px1 = min(bar.cropGray.width, Int(cropCX.rounded()) + 48)
        let py0 = max(0, midY - 104)
        let py1 = max(py0 + 1, midY - 40)
        if px1 - px0 >= 12 && py1 - py0 >= 12 {
            let patch = bar.cropGray.crop(x0: px0, y0: py0, x1: px1, y1: py1)
            if let n = try? ocr.recognizeInteger(in: patch, minValue: 2, maxValue: 64) {
                return n
            }
        }
        return nil
    }

    private func findHorizontalMultiRestSpan(
        in gray: GrayImage,
        leftX: Int,
        rightX: Int,
        middleLineY: Int
    ) -> (Int, Int)? {
        let w = gray.width
        let h = gray.height
        let x0 = max(0, leftX)
        let x1 = min(w - 1, rightX)
        guard x1 - x0 >= 65, middleLineY >= 6, middleLineY + 6 < h else { return nil }

        var runStart = -1
        var bestStart = -1
        var bestEnd = -1
        for x in x0...x1 {
            var darkRows = 0
            for y in (middleLineY - 4)...(middleLineY + 4) {
                if gray.pixels[y * w + x] < 110 {
                    darkRows += 1
                }
            }
            if darkRows >= 7 {
                if runStart < 0 { runStart = x }
                if x - runStart > bestEnd - bestStart {
                    bestStart = runStart
                    bestEnd = x
                }
            } else {
                runStart = -1
            }
        }
        if bestStart >= 0 && (bestEnd - bestStart + 1) >= 65 {
            return (bestStart, bestEnd)
        }
        return nil
    }

    // MARK: - Chord, Rehearsal & Multi-Verse Lyric Alignment Helpers

    private func isRehearsalMark(_ text: String) -> Bool {
        let upper = text.uppercased()
        let keywords = ["INTRO", "VERS", "VERSE", "CHORUS", "REFRAIN", "BRIDGE", "PRE-CHORUS", "OUTRO", "SCHLUSS", "SOLO", "TAG", "INTERLUDE"]
        return keywords.contains { upper.hasPrefix($0) }
    }

    /// Splits space-separated above-staff OCR strings that contain multiple chords (e.g. `"D A/C# Bm"`)
    /// or a leading measure number + chord (e.g. `"47 G"`), interpolating each token's `stripCenterX`
    /// proportionally across `[stripMinX, stripMaxX]` so each chord lands in its own measure.
    private func expandMultiChordObservations(_ observations: [StripTextObservation]) -> [StripTextObservation] {
        var out: [StripTextObservation] = []
        out.reserveCapacity(observations.count)

        for obs in observations {
            let trimmed = obs.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 2 else {
                out.append(obs)
                continue
            }

            // Check if every part is either a valid chord or a leading bar number (e.g. "47 G", "9 D A/C# Bm")
            var chordParts: [(token: String, charStart: Int, charLen: Int)] = []
            var allValid = true
            var cursor = 0
            for (idx, part) in parts.enumerated() {
                let isLeadingNum = (idx == 0) && part.allSatisfy(\.isNumber) && part.count <= 3
                if isLeadingNum {
                    cursor += part.count + 1
                    continue
                }
                if parseCleanChordSymbol(part) != nil {
                    chordParts.append((part, cursor, part.count))
                    cursor += part.count + 1
                } else {
                    allValid = false
                    break
                }
            }

            guard allValid, !chordParts.isEmpty else {
                out.append(obs)
                continue
            }

            let totalChars = max(1, trimmed.count)
            let minX = obs.stripMinX ?? obs.stripCenterX ?? 0.0
            let maxX = obs.stripMaxX ?? obs.stripCenterX ?? minX
            let spanX = max(0.0, maxX - minX)

            for item in chordParts {
                let frac0 = Double(item.charStart) / Double(totalChars)
                let frac1 = Double(item.charStart + item.charLen) / Double(totalChars)
                let fracMid = 0.5 * (frac0 + frac1)
                let subMinX = minX + frac0 * spanX
                let subMaxX = minX + frac1 * spanX
                let subCenterX = minX + fracMid * spanX
                out.append(
                    StripTextObservation(
                        text: item.token,
                        normalizedCenterX: obs.normalizedCenterX,
                        normalizedCenterY: obs.normalizedCenterY,
                        stripCenterX: subCenterX,
                        stripMinX: subMinX,
                        stripMaxX: subMaxX,
                        canonicalCenterY: obs.canonicalCenterY,
                        confidence: obs.confidence
                    )
                )
            }
        }
        return out
    }

    /// Detects a boxed single-letter rehearsal mark (`[A]`..`[Z]`) inside `bands.aboveStaffGray`
    /// by checking for horizontal dark top and bottom border strokes enclosing the letter.
    private func isBoxedRehearsalLetter(obs: StripTextObservation, in bands: InterStaffTextBands) -> Bool {
        let trimmed = obs.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 1, let ch = trimmed.first, ch >= "A" && ch <= "Z" else {
            return false
        }
        guard let sx = obs.stripCenterX, let cyCan = obs.canonicalCenterY, bands.pageToStripScale > 0 else {
            return false
        }
        let gray = bands.aboveStaffGray
        let w = gray.width
        let h = gray.height
        let scale = bands.pageToStripScale
        let cx = Int((sx / scale).rounded())
        let cy = Int((cyCan / scale).rounded())
        let halfW = max(10, Int((18.0 / scale).rounded()))
        let x0 = max(0, cx - halfW)
        let x1 = min(w - 1, cx + halfW)
        guard x1 - x0 >= 14 else { return false }

        let span = x1 - x0 + 1
        let minTopBotOffset = max(6, Int((10.0 / scale).rounded()))
        let maxTopBotOffset = max(minTopBotOffset + 6, Int((34.0 / scale).rounded()))

        func hasHorizontalBorder(yRange: Range<Int>) -> Bool {
            for y in yRange where y >= 0 && y < h {
                let row = y * w
                var dark = 0
                for x in x0...x1 where gray.pixels[row + x] < 150 {
                    dark += 1
                }
                if Double(dark) / Double(span) >= 0.72 {
                    return true
                }
            }
            return false
        }

        let topRange = max(0, cy - maxTopBotOffset)..<max(0, cy - minTopBotOffset)
        let botRange = min(h, cy + minTopBotOffset)..<min(h, cy + maxTopBotOffset)
        return hasHorizontalBorder(yRange: topRange) && hasHorizontalBorder(yRange: botRange)
    }

    private func parseCleanChordSymbol(_ raw: String) -> ChordSymbol? {
        // Strip leading Segno/volta OCR noise (e.g. "gAm" -> "Am", "1D" -> "D") or trailing punctuation,
        // and normalize Cyrillic homoglyphs Vision can emit on handwritten jazz fonts (`Атів` -> `Ami6`, `Bт7` -> `Bm7`).
        var s = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "А", with: "A")
            .replacingOccurrences(of: "В", with: "B")
            .replacingOccurrences(of: "С", with: "C")
            .replacingOccurrences(of: "Е", with: "E")
            .replacingOccurrences(of: "т", with: "m")
            .replacingOccurrences(of: "і", with: "i")
            .replacingOccurrences(of: "о", with: "o")
            .replacingOccurrences(of: "в", with: "6")
        while let last = s.last, last == "," || last == "." || last == ";" || last == ":" || last == "(" {
            if s.uppercased() == "N.C." { break }
            s.removeLast()
        }
        if s.count >= 2 && (s.first == "g" || s.first == "§" || s.first == "$" || s.first == "1" || s.first == "2" || s.first == "3"),
           let second = s.dropFirst().first, "ABCDEFG".contains(second)
        {
            s = String(s.dropFirst())
        } else if s.count >= 3 && s.hasPrefix("1") && ("1234".contains(s.dropFirst().first!)),
                  let third = s.dropFirst(2).first, "ABCDEFG".contains(third)
        {
            // Vision reads volta bracket left hook `|` + `2` + chord `D` as `"12D"`
            s = String(s.dropFirst(2))
        }
        // Normalize common Vision OCR jazz-chord suffix confusions (`Gmit`/`FmiT`/`Gmir` -> `Gmi7`/`Fmi7`, `Dmiq` -> `Dmi9`, `765` -> `7b5`, `769` -> `7b9`)
        if s.hasSuffix("miT") || s.hasSuffix("mit") || s.hasSuffix("mir") {
            s = String(s.dropLast()) + "7"
        } else if s.hasSuffix("miq") {
            s = String(s.dropLast()) + "9"
        } else if s.hasSuffix("°q") || s.hasSuffix("0q") {
            s = String(s.dropLast(2)) + "dim9"
        } else if s.count == 2 && s.hasSuffix("T") && "ABCDEFG".contains(s.first!) {
            s = String(s.dropLast()) + "7"
        }
        if s.contains("765") {
            s = s.replacingOccurrences(of: "765", with: "7b5")
        }
        if s.contains("769") {
            s = s.replacingOccurrences(of: "769", with: "7b9")
        }
        if s.contains("7613") {
            s = s.replacingOccurrences(of: "7613", with: "7b13")
        }
        guard !s.isEmpty, s.count <= 16 else { return nil }
        guard let first = s.first, "ABCDEFGN".contains(first) else { return nil }
        // Reject roadmap directives (handled upstream by RoadmapTextParser) and plain prose words
        if !RoadmapTextParser.parse(s).isEmpty {
            return nil
        }
        let lower = s.lowercased()
        if ["all", "end", "and", "der", "die", "das"].contains(lower) {
            return nil
        }
        let parsed = ChordParser.parse(s)
        let upper = s.uppercased()
        if upper == "N.C." || upper == "NC" { return parsed }
        guard parsed.rootStep != nil else { return nil }
        // Reject stray lowercase garbage after a valid root (e.g., "An", "As" unless valid quality)
        if parsed.quality == .major && !parsed.qualityText.isEmpty && !parsed.qualityText.hasPrefix("add") && !parsed.qualityText.hasPrefix("2") && !parsed.qualityText.hasPrefix("5") {
            return nil
        }
        return parsed
    }

    private func snapObservationToTick(
        obs: StripTextObservation,
        barX0: Double,
        barWidth: Double,
        decoded: DecodedBarResult,
        measureTicks: Int
    ) -> Int {
        if let sx = obs.stripCenterX, !decoded.eventStripXs.isEmpty {
            var bestIdx = 0
            var bestDist = Double.greatestFiniteMagnitude
            for (idx, ex) in decoded.eventStripXs.enumerated() {
                let d = abs(ex - sx)
                if d < bestDist {
                    bestDist = d
                    bestIdx = idx
                }
            }
            if bestDist <= 45.0 {
                return decoded.measure.events[bestIdx].tickOffset
            }
            let relX = max(0.0, min(0.999, (sx - barX0) / barWidth))
            let beatsInBar = max(1, measureTicks / leadSheetDivisions)
            let qBeat = max(0, min(beatsInBar - 1, Int((relX * Double(beatsInBar)).rounded(.down))))
            return qBeat * leadSheetDivisions
        }
        let beatsInBar = max(1, measureTicks / leadSheetDivisions)
        let qBeat = max(0, min(beatsInBar - 1, Int((obs.normalizedCenterX * Double(beatsInBar)).rounded(.down))))
        return qBeat * leadSheetDivisions
    }

    private func assignVerseRows(_ observations: [StripTextObservation]) -> [(obs: StripTextObservation, verse: Int)] {
        guard !observations.isEmpty else { return [] }
        let usable = observations.filter { obs in
            let trimmed = obs.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "-" || trimmed == "–" || trimmed == "—" {
                return false
            }
            let lower = trimmed.lowercased()
            if lower.contains("ccli") || lower.contains("cci ") || lower.contains("copyright")
                || lower.contains("rights reserved") || lower.contains("songselect") || lower.contains("sono #")
            {
                return false
            }
            return true
        }
        guard !usable.isEmpty else { return [] }

        let useCanonicalY = usable.allSatisfy { $0.canonicalCenterY != nil }
        let sortedByY = usable.sorted { a, b in
            if useCanonicalY {
                return (a.canonicalCenterY ?? 0) < (b.canonicalCenterY ?? 0)
            }
            return a.normalizedCenterY < b.normalizedCenterY
        }

        // Cluster lyric lines by vertical Y anchored to each row's top Y (19 canonical px ~= 0.95 staff space)
        // so tightly stacked 3-4 verses under a staff never merge into one verse row.
        var clusters: [(anchorY: Double, meanY: Double, count: Int)] = []
        var assigned: [(StripTextObservation, Int)] = []
        let threshold = useCanonicalY ? 19.0 : 0.12

        for obs in sortedByY {
            let yVal = useCanonicalY ? (obs.canonicalCenterY ?? 0) : obs.normalizedCenterY
            if let bestIdx = clusters.indices.min(by: { abs(clusters[$0].meanY - yVal) < abs(clusters[$1].meanY - yVal) }),
               abs(clusters[bestIdx].meanY - yVal) <= threshold,
               abs(clusters[bestIdx].anchorY - yVal) <= threshold * 1.25
            {
                let c = clusters[bestIdx]
                let newCount = c.count + 1
                clusters[bestIdx] = (
                    anchorY: c.anchorY,
                    meanY: (c.meanY * Double(c.count) + yVal) / Double(newCount),
                    count: newCount
                )
                assigned.append((obs, bestIdx + 1))
            } else {
                clusters.append((anchorY: yVal, meanY: yVal, count: 1))
                assigned.append((obs, clusters.count))
            }
        }
        return assigned
    }

    /// Splits a Vision OCR lyric phrase into individual syllables with explicit syllabic markers
    /// and estimated horizontal center X per syllable across `[spanMinX, spanMaxX]`.
    private func splitLyricSyllables(
        text: String,
        spanMinX: Double,
        spanMaxX: Double
    ) -> [(text: String, syllabic: LyricSyllable.Syllabic, estX: Double)] {
        // Normalize spaced hyphens: "seh - ne" -> "seh-ne", "E - wig-keit" -> "E-wig-keit", "- ben" -> "-ben", "En -" -> "En-"
        var normalized = text
        while normalized.contains(" - ") {
            normalized = normalized.replacingOccurrences(of: " - ", with: "-")
        }
        normalized = normalized.replacingOccurrences(of: " – ", with: "-")
        normalized = normalized.replacingOccurrences(of: " -", with: " -")
        normalized = normalized.replacingOccurrences(of: "- ", with: "- ")

        let rawWords = normalized.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        var syllables: [(text: String, syllabic: LyricSyllable.Syllabic, weight: Double)] = []

        for word in rawWords {
            if word == "-" || word == "–" { continue }
            let leadDash = word.hasPrefix("-")
            let trailDash = word.hasSuffix("-")
            let innerParts = word.split(separator: "-", omittingEmptySubsequences: true).map(String.init)
            guard !innerParts.isEmpty else { continue }

            if innerParts.count == 1 {
                let syl: LyricSyllable.Syllabic
                if leadDash && trailDash { syl = .middle }
                else if trailDash { syl = .begin }
                else if leadDash { syl = .end }
                else { syl = .single }
                syllables.append((innerParts[0], syl, Double(max(2, innerParts[0].count))))
            } else {
                for (idx, part) in innerParts.enumerated() {
                    let syl: LyricSyllable.Syllabic
                    if idx == 0 {
                        syl = leadDash ? .middle : .begin
                    } else if idx == innerParts.count - 1 {
                        syl = trailDash ? .middle : .end
                    } else {
                        syl = .middle
                    }
                    syllables.append((part, syl, Double(max(2, part.count))))
                }
            }
        }
        guard !syllables.isEmpty else { return [] }

        // Merge standalone verse prefix like "1." / "2." / "v1" / "v2" onto the immediately following syllable
        var merged: [(text: String, syllabic: LyricSyllable.Syllabic, weight: Double)] = []
        var i = 0
        while i < syllables.count {
            let cur = syllables[i]
            let cleanedText = cur.text.replacingOccurrences(of: "_", with: "")
            if cleanedText.isEmpty {
                i += 1
                continue
            }
            let lower = cleanedText.lowercased()
            let isVerseNum = (cleanedText.count <= 3 && (cleanedText.hasSuffix(".") || cleanedText.hasSuffix(")")) && cleanedText.dropLast().allSatisfy(\.isNumber))
                || (lower.count >= 2 && lower.count <= 3 && lower.hasPrefix("v") && lower.dropFirst().allSatisfy(\.isNumber))
            if isVerseNum && i + 1 < syllables.count {
                let next = syllables[i + 1]
                let nextClean = next.text.replacingOccurrences(of: "_", with: "")
                if !nextClean.isEmpty {
                    merged.append(("\(cleanedText) \(nextClean)", next.syllabic, cur.weight + next.weight))
                    i += 2
                    continue
                }
            }
            merged.append((cleanedText, cur.syllabic, cur.weight))
            i += 1
        }

        let totalW = max(1.0, merged.map(\.weight).reduce(0.0, +))
        let span = max(0.0, spanMaxX - spanMinX)
        var acc = 0.0
        return merged.map { item in
            let midFrac = (acc + 0.5 * item.weight) / totalW
            acc += item.weight
            return (item.text, item.syllabic, spanMinX + midFrac * span)
        }
    }

    /// Attaches multi-verse lyric syllables across an entire system onto unique sounded noteheads
    /// (`!isRest && !tieStop`), guaranteeing that a syllable near a barline can never duplicate across two bars.
    private func attachLyricsToSystem(
        belowVerseAssignments: [(obs: StripTextObservation, verse: Int)],
        sysDecoded: inout [DecodedBarResult]
    ) {
        // Collect every sounded notehead across all bars in this system in strict left-to-right order
        struct SystemNoteSlot {
            let barIdx: Int
            let evIdx: Int
            let stripX: Double
        }
        var slots: [SystemNoteSlot] = []
        for (bIdx, dec) in sysDecoded.enumerated() {
            for evIdx in dec.measure.events.indices {
                let ev = dec.measure.events[evIdx]
                guard !ev.isRest && !ev.tieStop, evIdx < dec.eventStripXs.count else { continue }
                slots.append(SystemNoteSlot(barIdx: bIdx, evIdx: evIdx, stripX: dec.eventStripXs[evIdx]))
            }
        }
        guard !slots.isEmpty else { return }

        var verseSyllables: [Int: [(text: String, syllabic: LyricSyllable.Syllabic, estX: Double)]] = [:]
        for (obs, verse) in belowVerseAssignments {
            guard let centerX = obs.stripCenterX else { continue }
            let minX = obs.stripMinX ?? centerX
            let maxX = obs.stripMaxX ?? centerX
            let syls = splitLyricSyllables(text: obs.text, spanMinX: minX, spanMaxX: maxX)
            for s in syls {
                verseSyllables[verse, default: []].append(s)
            }
        }

        // Iterate verses in deterministic ascending order (1, 2, 3...)
        for verse in verseSyllables.keys.sorted() {
            guard let rawSyls = verseSyllables[verse] else { continue }
            let sortedSyls = rawSyls.sorted { $0.estX < $1.estX }
            var usedSlots = Set<Int>()

            for syl in sortedSyls {
                var bestSlotIdx: Int? = nil
                var bestDist = Double.greatestFiniteMagnitude
                for (slotIdx, slot) in slots.enumerated() where !usedSlots.contains(slotIdx) {
                    let d = abs(slot.stripX - syl.estX)
                    if d < bestDist {
                        bestDist = d
                        bestSlotIdx = slotIdx
                    }
                }
                guard let slotIdx = bestSlotIdx, bestDist <= 95.0 else { continue }
                usedSlots.insert(slotIdx)
                let slot = slots[slotIdx]
                sysDecoded[slot.barIdx].measure.events[slot.evIdx].lyrics.append(
                    LyricSyllable(verse: verse, text: syl.text, syllabic: syl.syllabic)
                )
            }
        }

        for slot in slots {
            sysDecoded[slot.barIdx].measure.events[slot.evIdx].lyrics.sort { $0.verse < $1.verse }
        }
    }

    // MARK: - Roadmap OCR & Volta Bracket Reconciliation (SongFormEngine)

    private struct SystemFormExtraction {
        var consumedAboveObsIndices: Set<Int>
        var voltaNumbersByBar: [Int: [Int]]
        var voltaBracketBars: Set<Int>
        var voltaBracketStartBars: Set<Int>
        var visualSegnoBars: Set<Int>
        var visualCodaBars: Set<Int>
    }

    private func extractSystemRoadmapAndVoltas(
        bars: [SlicedBar],
        sysDecoded: inout [DecodedBarResult],
        aboveObs: [StripTextObservation],
        rawAboveObs: [StripTextObservation],
        textBands: InterStaffTextBands?
    ) -> SystemFormExtraction {
        var consumed = Set<Int>()
        var voltaNumbersByBar: [Int: [Int]] = [:]
        var voltaBracketBars = Set<Int>()
        var voltaBracketStartBars = Set<Int>()
        var visualSegnoBars = Set<Int>()
        var visualCodaBars = Set<Int>()
        guard !bars.isEmpty else {
            return SystemFormExtraction(
                consumedAboveObsIndices: consumed,
                voltaNumbersByBar: voltaNumbersByBar,
                voltaBracketBars: voltaBracketBars,
                voltaBracketStartBars: voltaBracketStartBars,
                visualSegnoBars: visualSegnoBars,
                visualCodaBars: visualCodaBars
            )
        }

        func barIndexContaining(stripX sx: Double) -> Int {
            if let hit = bars.indices.first(where: { sx >= Double(bars[$0].xStartStrip) - 16.0 && sx <= Double(bars[$0].xEndStrip) + 16.0 }) {
                return hit
            }
            return bars.indices.min { a, b in
                let midA = 0.5 * Double(bars[a].xStartStrip + bars[a].xEndStrip)
                let midB = 0.5 * Double(bars[b].xStartStrip + bars[b].xEndStrip)
                return abs(midA - sx) < abs(midB - sx)
            } ?? 0
        }

        func barIndexNearestRightEdge(stripX sx: Double) -> Int {
            // Right-aligned directives ("D.S. al Coda", "To Coda", "Fine") attach to the bar ending near sx
            // (or the bar containing sx when centered inside a bar).
            if let hit = bars.indices.first(where: { sx >= Double(bars[$0].xStartStrip) && sx <= Double(bars[$0].xEndStrip) + 28.0 }) {
                // If sitting very close to the bar's left edge and a prior bar exists, check whether it's right-aligned on prior bar
                if hit > 0 && sx < Double(bars[hit].xStartStrip) + 18.0 {
                    return hit - 1
                }
                return hit
            }
            return bars.indices.min { a, b in
                abs(Double(bars[a].xEndStrip) - sx) < abs(Double(bars[b].xEndStrip) - sx)
            } ?? (bars.count - 1)
        }

        func barIndexNearestLeftEdge(stripX sx: Double) -> Int {
            // Left-aligned section anchors ("Coda", "Segno") attach to the bar starting near sx.
            if let hit = bars.indices.first(where: { sx >= Double(bars[$0].xStartStrip) - 28.0 && sx <= Double(bars[$0].xEndStrip) }) {
                if hit + 1 < bars.count && sx > Double(bars[hit].xEndStrip) - 18.0 {
                    return hit + 1
                }
                return hit
            }
            return bars.indices.min { a, b in
                abs(Double(bars[a].xStartStrip) - sx) < abs(Double(bars[b].xStartStrip) - sx)
            } ?? 0
        }

        func ensureNav(_ idx: Int) -> MeasureNavigation {
            sysDecoded[idx].measure.navigation ?? MeasureNavigation()
        }

        func barHasVoltaContext(_ idx: Int) -> Bool {
            if voltaBracketBars.contains(idx) { return true }
            if sysDecoded[idx].voltaBracketStripSpan != nil { return true }
            if sysDecoded[idx].measure.barlineRight?.repeatDirection == .backward { return true }
            if idx > 0 && sysDecoded[idx - 1].measure.barlineRight?.repeatDirection == .backward { return true }
            if idx > 0 && (sysDecoded[idx - 1].voltaBracketStripSpan != nil || voltaBracketBars.contains(idx - 1)) { return true }
            if idx + 1 < sysDecoded.count && (sysDecoded[idx + 1].voltaBracketStripSpan != nil || voltaBracketBars.contains(idx + 1)) { return true }
            return false
        }

        // Pass 0 (Geometric): Detect above-staff volta brackets, Segno (𝄋), and Coda (𝄌) directly in `aboveStaffGray`
        if let bands = textBands {
            let brackets = AboveStaffFormDetector.detectVoltaBrackets(in: bands)
            let gray = bands.aboveStaffGray
            let scale = bands.pageToStripScale

            for br in brackets {
                let coveredBars = bars.indices.filter { bIdx in
                    let bX0 = Double(bars[bIdx].xStartStrip)
                    let bX1 = Double(bars[bIdx].xEndStrip)
                    let bW = max(1.0, bX1 - bX0)
                    let overlap = min(br.stripMaxX, bX1) - max(br.stripMinX, bX0)
                    return overlap >= min(70.0, bW * 0.42)
                }
                guard !coveredBars.isEmpty else { continue }
                for bIdx in coveredBars {
                    voltaBracketBars.insert(bIdx)
                }
                if br.hasLeftHook, let firstBar = coveredBars.first {
                    voltaBracketStartBars.insert(firstBar)
                }

                // Crop strictly INSIDE the left corner of the bracket (excluding the left vertical hook & top line!)
                // so `"11"` -> `"1."`, `"12"` / `"72"` -> `"2."`, `"12D"` -> `"2."`.
                if br.hasLeftHook, let firstBar = coveredBars.first {
                    let cx0 = min(gray.width - 1, br.pageX0 + max(3, Int((6.0 / scale).rounded())))
                    let cx1 = min(gray.width, min(br.pageX1, br.pageX0 + Int((76.0 / scale).rounded())))
                    let cy0 = min(gray.height - 1, br.pageLineY + max(2, Int((3.0 / scale).rounded())))
                    let cy1 = min(gray.height, br.pageLineY + max(br.hookHeightPage + 4, Int((34.0 / scale).rounded())))
                    if cx1 - cx0 >= 6 && cy1 - cy0 >= 8 {
                        let patch = gray.crop(x0: cx0, y0: cy0, x1: cx1, y1: cy1)
                        if let nums = try? ocr.recognizeVoltaLabel(in: patch) {
                            for bIdx in coveredBars {
                                voltaNumbersByBar[bIdx] = nums
                            }
                        }
                    }
                    // If hook-excluded OCR missed a bold single digit glued to a chord (e.g. `"1D"` / `"12D"`),
                    // check aboveObs near `br.stripMinX` for glued hook+digit+chord patterns.
                    if voltaNumbersByBar[firstBar] == nil {
                        for obs in rawAboveObs {
                            guard let ox = obs.stripCenterX,
                                  ox >= br.stripMinX - 18.0 && ox <= br.stripMinX + 95.0
                            else { continue }
                            let t = obs.text.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let glued = RoadmapTextParser.extractLeadingVoltaPrefix(from: t) {
                                for bIdx in coveredBars { voltaNumbersByBar[bIdx] = glued.voltaNumbers }
                                break
                            }
                            // Hook `|` OCR'd as `1` or `7` directly before volta digit (`11`->[1], `12`->[2], `72`->[2], `12D`->[2])
                            if t == "11" {
                                for bIdx in coveredBars { voltaNumbersByBar[bIdx] = [1] }
                                break
                            } else if t == "12" || t == "72" || (t.hasPrefix("12") && t.count >= 3 && "ABCDEFG".contains(t.dropFirst(2).first!)) {
                                for bIdx in coveredBars { voltaNumbersByBar[bIdx] = [2] }
                                break
                            } else if t == "13" || t == "73" {
                                for bIdx in coveredBars { voltaNumbersByBar[bIdx] = [3] }
                                break
                            }
                        }
                    }
                }
            }

            let glyphs = AboveStaffFormDetector.detectSegnoAndCodaGlyphs(in: bands)
            for sx in glyphs.segnoStripXs {
                let bIdx = barIndexNearestLeftEdge(stripX: sx)
                var nav = ensureNav(bIdx)
                nav.segno = true
                sysDecoded[bIdx].measure.navigation = nav
                visualSegnoBars.insert(bIdx)
            }
            for cx in glyphs.codaStripXs {
                let bIdx = barIndexContaining(stripX: cx)
                let bX0 = Double(bars[bIdx].xStartStrip)
                let bX1 = Double(bars[bIdx].xEndStrip)
                let bMid = 0.5 * (bX0 + bX1)
                var nav = ensureNav(bIdx)
                if cx <= bMid {
                    nav.coda = true
                } else {
                    nav.toCoda = true
                }
                sysDecoded[bIdx].measure.navigation = nav
                visualCodaBars.insert(bIdx)
            }

            // Geometric boxed rehearsal marks ([A], [B], [C], [D], ..., [Z]):
            // Crop strictly inside the 4 border strokes so Apple Vision reads single stylized letters cleanly.
            let rehearsalBoxes = AboveStaffFormDetector.detectRehearsalBoxes(in: bands)
            for box in rehearsalBoxes {
                let patch = gray.crop(
                    x0: box.innerPageX0,
                    y0: box.innerPageY0,
                    x1: box.innerPageX1,
                    y1: box.innerPageY1
                )
                if let mark = try? ocr.recognizeRehearsalMark(in: patch) {
                    let bIdx = barIndexNearestLeftEdge(stripX: box.stripCenterX)
                    if sysDecoded[bIdx].measure.rehearsalMark == nil {
                        sysDecoded[bIdx].measure.rehearsalMark = mark
                    }
                    // Consume any overlapping aboveObs inside the box so boxed [A]-[G] never leaks as a chord
                    let boxY0Strip = Double(box.pageY0) * scale - 10.0
                    let boxY1Strip = Double(box.pageY1) * scale + 10.0
                    for (obsIdx, obs) in aboveObs.enumerated() {
                        guard let ox = obs.stripCenterX,
                              ox >= box.stripMinX - 8.0 && ox <= box.stripMaxX + 8.0
                        else { continue }
                        if let oy = obs.canonicalCenterY {
                            if oy >= boxY0Strip && oy <= boxY1Strip {
                                consumed.insert(obsIdx)
                            }
                        } else if obs.text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == mark {
                            consumed.insert(obsIdx)
                        }
                    }
                }
            }
        }

        for (obsIdx, obs) in aboveObs.enumerated() {
            let cleaned = obs.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, let sx = obs.stripCenterX else { continue }

            let tokens = RoadmapTextParser.parse(cleaned, allowBareVoltaDigit: false)
            if !tokens.isEmpty {
                consumed.insert(obsIdx)
                for tok in tokens {
                    switch tok {
                    case .jump(let j):
                        let bIdx = barIndexNearestRightEdge(stripX: sx)
                        var nav = ensureNav(bIdx)
                        nav.jump = j
                        sysDecoded[bIdx].measure.navigation = nav
                    case .toCoda:
                        let bIdx = barIndexNearestRightEdge(stripX: sx)
                        var nav = ensureNav(bIdx)
                        nav.toCoda = true
                        sysDecoded[bIdx].measure.navigation = nav
                    case .coda:
                        let bIdx = barIndexNearestLeftEdge(stripX: sx)
                        var nav = ensureNav(bIdx)
                        nav.coda = true
                        sysDecoded[bIdx].measure.navigation = nav
                    case .segno:
                        let bIdx = barIndexNearestLeftEdge(stripX: sx)
                        var nav = ensureNav(bIdx)
                        nav.segno = true
                        sysDecoded[bIdx].measure.navigation = nav
                    case .fine:
                        let bIdx = barIndexNearestRightEdge(stripX: sx)
                        var nav = ensureNav(bIdx)
                        nav.fine = true
                        sysDecoded[bIdx].measure.navigation = nav
                    case .repeatCount(let count):
                        // Attach "Play Nx" to the nearest repeat-end bar in this system (within 220px), else containing bar
                        let repeatBars = sysDecoded.indices.filter {
                            sysDecoded[$0].measure.barlineRight?.repeatDirection == .backward
                        }
                        if let bestRep = repeatBars.min(by: {
                            abs(Double(bars[$0].xEndStrip) - sx) < abs(Double(bars[$1].xEndStrip) - sx)
                        }), abs(Double(bars[bestRep].xEndStrip) - sx) <= 260.0 {
                            sysDecoded[bestRep].measure.barlineRight?.repeatTimes = count
                        } else {
                            let bIdx = barIndexNearestRightEdge(stripX: sx)
                            if sysDecoded[bIdx].measure.barlineRight?.repeatDirection == .backward {
                                sysDecoded[bIdx].measure.barlineRight?.repeatTimes = count
                            }
                        }
                    case .voltaNumbers(let nums):
                        let bIdx = barIndexContaining(stripX: sx)
                        if barHasVoltaContext(bIdx) && voltaNumbersByBar[bIdx] == nil {
                            voltaNumbersByBar[bIdx] = nums
                        }
                    }
                }
                continue
            }

            // Glued volta prefix + chord (e.g. "1D", "2D", "1. Am7", "2. G7")
            if let glued = RoadmapTextParser.extractLeadingVoltaPrefix(from: cleaned),
               parseCleanChordSymbol(glued.remainder) != nil
            {
                let bIdx = barIndexContaining(stripX: sx)
                if barHasVoltaContext(bIdx) && voltaNumbersByBar[bIdx] == nil {
                    voltaNumbersByBar[bIdx] = glued.voltaNumbers
                }
            }
        }

        // Second pass for bars with YOLO `volta_bracket` that still need a volta numeral:
        // check `rawAboveObs` (allowing bare digits strictly inside the left corner of the bracket)
        // and fall back to focused Vision OCR on the bracket corner patch.
        for bIdx in bars.indices {
            guard voltaNumbersByBar[bIdx] == nil,
                  let span = sysDecoded[bIdx].voltaBracketStripSpan
            else { continue }

            let leftWindowMaxX = span.minX + min(120.0, max(56.0, (span.maxX - span.minX) * 0.65))
            for obs in rawAboveObs {
                guard let sx = obs.stripCenterX,
                      sx >= span.minX - 24.0 && sx <= leftWindowMaxX
                else { continue }
                let txt = obs.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if let tok = RoadmapTextParser.parseFirst(txt, allowBareVoltaDigit: true),
                   case .voltaNumbers(let nums) = tok
                {
                    voltaNumbersByBar[bIdx] = nums
                    break
                }
                if let glued = RoadmapTextParser.extractLeadingVoltaPrefix(from: txt) {
                    voltaNumbersByBar[bIdx] = glued.voltaNumbers
                    break
                }
            }

            if voltaNumbersByBar[bIdx] == nil, let vb = sysDecoded[bIdx].voltaBracketCropBox {
                let gray = bars[bIdx].cropGray
                let px0 = max(0, Int(vb.x.rounded()) - 4)
                let px1 = min(gray.width, Int((vb.x + min(vb.width, 72.0)).rounded()) + 6)
                let py0 = max(0, Int(vb.y.rounded()) - 4)
                let py1 = min(gray.height, Int((vb.y + max(vb.height, 28.0)).rounded()) + 12)
                if px1 - px0 >= 10 && py1 - py0 >= 10 {
                    let patch = gray.crop(x0: px0, y0: py0, x1: px1, y1: py1)
                    if let nums = try? ocr.recognizeVoltaLabel(in: patch) {
                        voltaNumbersByBar[bIdx] = nums
                    }
                }
            }
        }

        return SystemFormExtraction(
            consumedAboveObsIndices: consumed,
            voltaNumbersByBar: voltaNumbersByBar,
            voltaBracketBars: voltaBracketBars,
            voltaBracketStartBars: voltaBracketStartBars,
            visualSegnoBars: visualSegnoBars,
            visualCodaBars: visualCodaBars
        )
    }

    private func reconcileScoreForm(
        measures: inout [Measure],
        barHasVoltaBracket: [Bool],
        barStartsNewVoltaBracket: [Bool],
        barExplicitVoltaNums: [[Int]?],
        barYOLOCodaFromGlyph: [Bool],
        barYOLOSegnoFromGlyph: [Bool]
    ) {
        let n = measures.count
        guard n > 0, barHasVoltaBracket.count == n, barExplicitVoltaNums.count == n else { return }

        // 1. Resolve volta numbers across single-bar & multi-bar volta brackets
        var resolvedVoltas: [[Int]?] = barExplicitVoltaNums

        // Propagate explicit volta numbers forward across contiguous bars sharing a `volta_bracket`
        // until a repeatEnd barline, a D.S./D.C. jump, or a brand-new volta bracket's left hook starts.
        for i in 0..<n {
            if resolvedVoltas[i] == nil && barHasVoltaBracket[i] && i > 0 && !barStartsNewVoltaBracket[i] {
                if let prevNums = resolvedVoltas[i - 1],
                   measures[i - 1].barlineRight?.repeatDirection != .backward,
                   measures[i - 1].navigation?.jump == nil,
                   barHasVoltaBracket[i - 1]
                {
                    resolvedVoltas[i] = prevNums
                }
            }
        }

        // Infer missing volta numbers on clear `volta_bracket` runs (e.g. `[1]` before `:|`, `[2]` right after `:|`, `[3]` after `D.S.`)
        var idx = 0
        while idx < n {
            guard barHasVoltaBracket[idx] && resolvedVoltas[idx] == nil else {
                idx += 1
                continue
            }
            var endIdx = idx
            while endIdx + 1 < n
                && barHasVoltaBracket[endIdx + 1]
                && !barStartsNewVoltaBracket[endIdx + 1]
                && resolvedVoltas[endIdx + 1] == nil
                && measures[endIdx].barlineRight?.repeatDirection != .backward
                && measures[endIdx].navigation?.jump == nil
            {
                endIdx += 1
            }

            let endsWithRepeat = measures[endIdx].barlineRight?.repeatDirection == .backward
            let prevTerminatesVolta = (idx > 0) && (
                measures[idx - 1].barlineRight?.repeatDirection == .backward
                    || measures[idx - 1].navigation?.jump != nil
                    || barStartsNewVoltaBracket[idx]
            )
            let prevMaxVolta: Int? = prevTerminatesVolta ? resolvedVoltas[idx - 1]?.max() : nil

            let inferred: [Int]?
            if let prevMax = prevMaxVolta {
                inferred = [prevMax + 1]
            } else if endsWithRepeat {
                inferred = [1]
            } else if idx > 0 && measures[idx - 1].barlineRight?.repeatDirection == .backward {
                inferred = [2]
            } else {
                inferred = nil
            }

            if let inferred {
                for b in idx...endIdx {
                    resolvedVoltas[b] = inferred
                }
            }
            idx = endIdx + 1
        }

        // Convert resolved volta runs into clean `VoltaEnding(numbers:startType:endType:)`
        var vIdx = 0
        while vIdx < n {
            guard let nums = resolvedVoltas[vIdx], !nums.isEmpty else {
                vIdx += 1
                continue
            }
            var endIdx = vIdx
            while endIdx + 1 < n
                && resolvedVoltas[endIdx + 1] == nums
                && measures[endIdx].barlineRight?.repeatDirection != .backward
            {
                endIdx += 1
            }
            let closeType: VoltaEnding.EndingType = (measures[endIdx].barlineRight?.repeatDirection == .backward)
                ? .stop
                : .discontinue
            for b in vIdx...endIdx {
                let st: VoltaEnding.EndingType? = (b == vIdx) ? .start : nil
                let et: VoltaEnding.EndingType? = (b == endIdx) ? closeType : nil
                measures[b].ending = VoltaEnding(numbers: nums, startType: st, endType: et)
            }
            vIdx = endIdx + 1
        }

        // 2. Deduplicate barline-straddling YOLO Segno detections (prefer start of the right-hand measure)
        for i in 0..<(n - 1) {
            if barYOLOSegnoFromGlyph[i] && barYOLOSegnoFromGlyph[i + 1]
                && measures[i].navigation?.segno == true && measures[i + 1].navigation?.segno == true
            {
                measures[i].navigation?.segno = false
            }
        }

        // 3. Reconcile Coda vs To-Coda roles & disambiguate bare D.S./D.C. jumps using Fine/Coda marks
        let hasAnyFine = measures.contains { $0.navigation?.fine == true }
        let hasAnyToCodaOrMultiCoda: Bool = {
            let tcCount = measures.filter { $0.navigation?.toCoda == true }.count
            let cdCount = measures.filter { $0.navigation?.coda == true }.count
            return tcCount > 0 || cdCount >= 2
        }()
        for i in 0..<n {
            if let jmp = measures[i].navigation?.jump {
                if jmp == .dalSegno {
                    if hasAnyToCodaOrMultiCoda {
                        measures[i].navigation?.jump = .dalSegnoAlCoda
                    } else if hasAnyFine {
                        measures[i].navigation?.jump = .dalSegnoAlFine
                    }
                } else if jmp == .daCapo {
                    if hasAnyToCodaOrMultiCoda {
                        measures[i].navigation?.jump = .daCapoAlCoda
                    } else if hasAnyFine {
                        measures[i].navigation?.jump = .daCapoAlFine
                    }
                }
            }
        }

        let codaJumpIdx = measures.firstIndex { $0.navigation?.jump?.jumpsToCoda == true }
        for i in 0..<(n - 1) {
            if barYOLOCodaFromGlyph[i] && barYOLOCodaFromGlyph[i + 1]
                && measures[i].navigation?.toCoda == true && measures[i + 1].navigation?.coda == true
            {
                if let jIdx = codaJumpIdx, i < jIdx {
                    // Before the D.S./D.C. al Coda jump -> this is the "To Coda" exit at bar i
                    measures[i + 1].navigation?.coda = false
                } else {
                    // At or after the jump -> this is the Coda section start at bar i+1
                    measures[i].navigation?.toCoda = false
                }
            }
        }
        if let jIdx = codaJumpIdx {
            let hasCodaAfterJump = measures.indices.contains { $0 > jIdx && measures[$0].navigation?.coda == true }
            if hasCodaAfterJump {
                for i in 0..<jIdx where measures[i].navigation?.coda == true {
                    measures[i].navigation?.coda = false
                    measures[i].navigation?.toCoda = true
                }
            }
        }
        // Clear duplicate `coda` flag on a bar that already has explicit `toCoda`
        for i in 0..<n {
            if measures[i].navigation?.toCoda == true && measures[i].navigation?.coda == true {
                measures[i].navigation?.coda = false
            }
        }

        // 4. Clean up empty MeasureNavigation structs
        for i in 0..<n {
            if let nav = measures[i].navigation, nav.isEmpty {
                measures[i].navigation = nil
            }
        }
    }
}
