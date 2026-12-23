import Foundation
import sQorCore

/// Persistent musical state carried sequentially across measures of a lead sheet.
public struct LeadSheetDecoderState: Sendable {
    public var resolver: PitchStateResolver
    public var activeTimeSignature: TimeSignature
    public var pendingTieFromPrevBar: Bool
    public var hasEmittedInitialAttributes: Bool

    public init(
        clef: Clef = .treble,
        keySignature: KeySignature = .cMajor,
        timeSignature: TimeSignature = .commonTime,
        middleLineY: Double = Double(PageSlicer.staffCenterY)
    ) {
        self.resolver = PitchStateResolver(clef: clef, keySignature: keySignature, middleLineY: middleLineY)
        self.activeTimeSignature = timeSignature
        self.pendingTieFromPrevBar = false
        self.hasEmittedInitialAttributes = false
    }
}

/// Decoded single-bar result preserving exact horizontal crop coordinates (`eventCenterXs`)
/// so chords and multi-verse lyrics can snap directly onto notehead onset ticks, plus
/// detected YOLO form-bracket geometry (`volta_bracket`, `segno`, `coda`) for OCR pairing.
public struct DecodedBarResult: Sendable {
    public var measure: Measure
    /// Horizontal center X in `SlicedBar` crop pixels for each event in `measure.events`.
    public var eventCropXs: [Double]
    /// Horizontal center X in canonical `staffSpace = 20px` strip coordinates for each event.
    public var eventStripXs: [Double]
    /// Bounding box of a detected `volta_bracket` inside `bar.cropGray`, if any.
    public var voltaBracketCropBox: (x: Double, y: Double, width: Double, height: Double)?
    /// Horizontal `[minX, maxX]` span of a detected `volta_bracket` in canonical strip coordinates.
    public var voltaBracketStripSpan: (minX: Double, maxX: Double)?
    /// Canonical strip X of a YOLO-detected `segno` sign, if any.
    public var yoloSegnoStripX: Double?
    /// Canonical strip X of a YOLO-detected `coda` sign, if any.
    public var yoloCodaStripX: Double?

    public init(
        measure: Measure,
        eventCropXs: [Double],
        eventStripXs: [Double],
        voltaBracketCropBox: (x: Double, y: Double, width: Double, height: Double)? = nil,
        voltaBracketStripSpan: (minX: Double, maxX: Double)? = nil,
        yoloSegnoStripX: Double? = nil,
        yoloCodaStripX: Double? = nil
    ) {
        self.measure = measure
        self.eventCropXs = eventCropXs
        self.eventStripXs = eventStripXs
        self.voltaBracketCropBox = voltaBracketCropBox
        self.voltaBracketStripSpan = voltaBracketStripSpan
        self.yoloSegnoStripX = yoloSegnoStripX
        self.yoloCodaStripX = yoloCodaStripX
    }
}

/// Deterministic glyph-driven pitched melody, meter, key-signature, and barline decoder.
/// Converts raw `SymbolDetection` boxes from `LeadSheetDetector` into a structured `Measure`
/// at `leadSheetDivisions = 480` ticks per quarter note — zero rigid quantization grid.
public enum LeadSheetBarDecoder {
    /// Decodes a single `SlicedBar` and its detected musical symbols, advancing `state`.
    public static func decodeBar(
        measureNumber: Int,
        bar: SlicedBar,
        detections: [SymbolDetection],
        state: inout LeadSheetDecoderState,
        tempoBPMForFirstBar: Double? = nil
    ) -> DecodedBarResult {
        state.resolver.middleLineY = bar.staffCenterY
        state.resolver.resetMeasure()

        let cropW = Double(bar.cropGray.width)
        let barSpan = max(1, bar.xEndStrip - bar.xStartStrip)
        let leftCropMargin: Int
        if bar.xStartStrip == 0 && bar.cropGray.width >= barSpan + 48 {
            leftCropMargin = 24
        } else {
            leftCropMargin = bar.xStartStrip - max(0, bar.xStartStrip - 24)
        }
        let leftMarginX = Double(bar.padLeft + leftCropMargin)
        let rightMarginX = min(cropW, leftMarginX + Double(barSpan))
        let midY = bar.staffCenterY

        // 1. Suppress symbols sitting inside a detected tempo mark box (e.g. `♩ = 142`)
        let tempoBoxes = detections.filter { $0.kind == .tempoMark && $0.confidence >= 0.30 }
        let filtered = detections.filter { det in
            if det.kind == .tempoMark { return false }
            let isSmallNotation = isNotehead(det.kind) || det.kind == .stem || det.kind == .augmentationDot || isFlag(det.kind)
            if isSmallNotation && det.y + det.height < midY - 46.0 {
                let insideTempo = tempoBoxes.contains { tb in
                    det.centerX >= tb.x - 6.0 && det.centerX <= tb.x + tb.width + 6.0
                        && det.centerY >= tb.y - 8.0 && det.centerY <= tb.y + tb.height + 6.0
                }
                if insideTempo { return false }
            }
            return true
        }

        // 2. Collect candidate noteheads & rests early so we know where musical content starts
        let noteheads = filtered
            .filter { isNotehead($0.kind) && $0.confidence >= 0.25 && $0.centerX >= leftMarginX - 4.0 && $0.centerX <= rightMarginX + 4.0 }
            .sorted { $0.centerX < $1.centerX }
        let rests = filtered
            .filter { isRest($0.kind) && $0.confidence >= 0.25 && $0.centerX >= leftMarginX - 4.0 && $0.centerX <= rightMarginX + 4.0 }
            .sorted { $0.centerX < $1.centerX }

        let firstMusicX = min(
            noteheads.first?.centerX ?? rightMarginX,
            rests.first?.centerX ?? rightMarginX
        )

        // 2b. Barlines (left boundary / system-start repeat `|:` before first note, and right boundary)
        let leftBarline = decodeLeftBarline(in: filtered, leftMarginX: leftMarginX, firstMusicX: firstMusicX)
        let rightBarline = decodeRightBarline(in: filtered, rightMarginX: rightMarginX)

        // 2c. Song-form YOLO primitives (`volta_bracket`, `segno`, `coda`)
        let minVoltaOverlap = min(36.0, Double(barSpan) * 0.22)
        let bestVoltaBracket = filtered
            .filter { det in
                guard det.kind == .voltaBracket, det.confidence >= 0.25, det.centerY < midY - 10.0 else {
                    return false
                }
                let overlap = min(det.x + det.width, rightMarginX + 6.0) - max(det.x, leftMarginX - 6.0)
                return overlap >= minVoltaOverlap
            }
            .max { $0.confidence < $1.confidence }

        let voltaCropBox = bestVoltaBracket.map { (x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        let voltaStripSpan: (minX: Double, maxX: Double)? = bestVoltaBracket.map { vb in
            let sMin = Double(bar.xStartStrip) + (vb.x - leftMarginX)
            let sMax = Double(bar.xStartStrip) + (vb.x + vb.width - leftMarginX)
            return (minX: sMin, maxX: sMax)
        }

        let bestSegno = filtered
            .filter { det in
                det.kind == .segno && det.confidence >= 0.30
                    && det.centerY < midY + 12.0
                    && det.centerX >= leftMarginX - 24.0
                    && det.centerX <= rightMarginX - min(18.0, Double(barSpan) * 0.15)
            }
            .max { $0.confidence < $1.confidence }

        let bestCoda = filtered
            .filter { det in
                det.kind == .coda && det.confidence >= 0.30
                    && det.centerY < midY + 12.0
                    && det.centerX >= leftMarginX - 24.0
                    && det.centerX <= rightMarginX + 18.0
            }
            .max { $0.confidence < $1.confidence }

        var nav = MeasureNavigation()
        var yoloSegnoStripX: Double? = nil
        var yoloCodaStripX: Double? = nil
        if let sg = bestSegno {
            nav.segno = true
            yoloSegnoStripX = Double(bar.xStartStrip) + (sg.centerX - leftMarginX)
        }
        if let cd = bestCoda {
            yoloCodaStripX = Double(bar.xStartStrip) + (cd.centerX - leftMarginX)
            if cd.centerX <= leftMarginX + Double(barSpan) * 0.48 {
                nav.coda = true
            } else {
                nav.toCoda = true
            }
        }

        // 3. Header Clef
        var emittedClef: Clef? = nil
        let clefDets = filtered
            .filter { ($0.kind == .clefTreble || $0.kind == .clefBass || $0.kind == .clefAlto) && $0.confidence >= 0.35 }
            .sorted { $0.centerX < $1.centerX }
        let headerClefDet = clefDets.first { $0.centerX < leftMarginX + min(180.0, cropW * 0.45) }
        if let hc = headerClefDet {
            let newClef: Clef
            if hc.kind == .clefBass {
                newClef = .bass
            } else if hc.kind == .clefAlto {
                newClef = .alto
            } else if hasTrebleOctaveBelowDigit(in: bar.cropGray, clefBox: hc, middleLineY: midY) {
                newClef = .treble8vb
            } else {
                newClef = .treble
            }
            if !state.hasEmittedInitialAttributes || newClef != state.resolver.clef {
                state.resolver.setClef(newClef)
                emittedClef = newClef
            }
        } else if !state.hasEmittedInitialAttributes {
            emittedClef = state.resolver.clef
        }

        // 4. Time Signature (header or mid-bar meter switch like 4/4 -> 2/4; strictly left of rightMarginX to ignore courtesy meters)
        var emittedTimeSig: TimeSignature? = nil
        var timeSigMinX: Double = rightMarginX
        if let (parsedTS, tsX) = decodeTimeSignature(in: filtered, middleLineY: midY, maxX: min(firstMusicX + 24.0, rightMarginX - 18.0)) {
            timeSigMinX = tsX
            if !state.hasEmittedInitialAttributes || parsedTS != state.activeTimeSignature {
                state.activeTimeSignature = parsedTS
                emittedTimeSig = parsedTS
            }
        } else if !state.hasEmittedInitialAttributes {
            emittedTimeSig = state.activeTimeSignature
        }

        // 5. Key Signature (accidentals immediately following a system-start clef, before time sig & first note)
        var emittedKeySig: KeySignature? = nil
        var consumedAccidentalIndices = Set<Int>()
        let allAccidentals = filtered.enumerated().filter { isAccidental($0.element.kind) && $0.element.confidence >= 0.25 }

        if let hc = headerClefDet {
            let ksUpperX = min(firstMusicX - 18.0, timeSigMinX - 8.0)
            let ksZoneMinX = hc.x + hc.width - 6.0
            let ksCands = allAccidentals
                .filter { _, det in
                    (det.kind == .accidentalSharp || det.kind == .accidentalFlat)
                        && det.centerX >= ksZoneMinX
                        && det.centerX <= ksUpperX
                        && det.centerY >= midY - 56.0
                        && det.centerY <= midY + 46.0
                }
                .sorted { $0.element.centerX < $1.element.centerX }

            // Require tight key-signature packing (consecutive accidentals within 34px) and no notehead right next to them
            var ksCluster: [(Int, SymbolDetection)] = []
            for item in ksCands {
                let nearNote = noteheads.contains { nh in
                    nh.centerX > item.element.centerX && (nh.centerX - item.element.centerX) <= 28.0 && abs(nh.centerY - item.element.centerY) <= 18.0
                }
                if nearNote { break }
                if let prev = ksCluster.last, (item.element.centerX - prev.1.centerX) > 38.0 {
                    break
                }
                if ksCluster.isEmpty || ksCluster[0].1.kind == item.element.kind {
                    ksCluster.append(item)
                }
            }

            if !ksCluster.isEmpty && ksCluster.count <= 7 {
                for (origIdx, _) in ksCluster {
                    consumedAccidentalIndices.insert(origIdx)
                }
                let fifths = (ksCluster[0].1.kind == .accidentalSharp) ? ksCluster.count : -ksCluster.count
                let newKey = KeySignature(fifths: fifths, mode: .major)
                if !state.hasEmittedInitialAttributes || newKey.fifths != state.resolver.keySignature.fifths {
                    state.resolver.setKeySignature(newKey)
                    emittedKeySig = newKey
                }
            } else if !state.hasEmittedInitialAttributes {
                emittedKeySig = state.resolver.keySignature
            }
        } else if !state.hasEmittedInitialAttributes {
            emittedKeySig = state.resolver.keySignature
        }

        // 6. Gather auxiliary rhythmic primitives
        let stems = filtered.filter { $0.kind == .stem && $0.confidence >= 0.18 }
        let rawBeams = filtered.filter { $0.kind == .beam && $0.confidence >= 0.20 }
        let beams = extendUnderRegressedBeams(rawBeams, in: bar.cropGray)
        let flags = filtered.filter { isFlag($0.kind) && $0.confidence >= 0.20 }
        let dots = filtered.filter { $0.kind == .augmentationDot && $0.confidence >= 0.16 }
        let ties = filtered.filter { $0.kind == .tieArc && $0.confidence >= 0.20 }
        let slurs = filtered.filter { $0.kind == .slurArc && $0.confidence >= 0.22 }
        let tuplets = filtered.filter { tupletValue(of: $0.kind) != nil && $0.confidence >= 0.15 }
        let tupletBrackets = filtered.filter { $0.kind == .tupletBracket && $0.confidence >= 0.18 }
        let articulations = filtered.filter { ($0.kind == .accent || $0.kind == .fermata) && $0.confidence >= 0.25 }

        // 7. Cluster simultaneous noteheads (double-stops / chord tones within 14px horizontally)
        struct RawMusicalItem {
            var isRest: Bool
            var centerX: Double
            var noteheads: [SymbolDetection]
            var restDet: SymbolDetection?
        }

        var rawItems: [RawMusicalItem] = []
        var nhClusters: [[SymbolDetection]] = []
        for nh in noteheads {
            if var last = nhClusters.last, let anchor = last.first, abs(nh.centerX - anchor.centerX) <= 14.0 {
                last.append(nh)
                nhClusters[nhClusters.count - 1] = last
            } else {
                nhClusters.append([nh])
            }
        }
        for cluster in nhClusters {
            // Sort highest pitch (smallest Y) first
            let sorted = cluster.sorted { $0.centerY < $1.centerY }
            let meanX = sorted.map(\.centerX).reduce(0.0, +) / Double(sorted.count)
            rawItems.append(RawMusicalItem(isRest: false, centerX: meanX, noteheads: sorted, restDet: nil))
        }
        for r in rests {
            // Avoid double-counting a rest that sits right on top of a notehead column
            let overlapsNote = rawItems.contains { abs($0.centerX - r.centerX) <= 12.0 }
            if !overlapsNote {
                rawItems.append(RawMusicalItem(isRest: true, centerX: r.centerX, noteheads: [], restDet: r))
            }
        }
        rawItems.sort { $0.centerX < $1.centerX }

        // 8. Compute unscaled durations, ties, accidentals, and pitches for each event
        let inlineAccidentals = allAccidentals.filter { !consumedAccidentalIndices.contains($0.offset) }
        var usedInlineAcc = Set<Int>()

        var decodedEvents: [NoteEvent] = []
        var eventBaseTicks: [Int] = []
        var eventCropXs: [Double] = []
        var eventPrimaryYs: [Double?] = []
        var cursorTick = 0

        // Detect cross-barline tie out (a tie arc starting near the last note and reaching toward rightMarginX)
        let lastNoteIndex = rawItems.lastIndex(where: { !$0.isRest })
        var crossBarTieOut = false

        for (itemIdx, item) in rawItems.enumerated() {
            if item.isRest, let rDet = item.restDet {
                var ticks = baseRestTicks(for: rDet.kind, measureTicks: state.activeTimeSignature.measureDurationTicks)
                let dotCount = countDotsRightOf(box: rDet, dots: dots)
                ticks = applyDots(ticks: ticks, dotCount: dotCount)

                // Single whole-measure rest in 2/4 or 3/4 often uses a whole rest symbol
                if rawItems.count == 1 && (rDet.kind == .restWhole || rDet.kind == .restHalf) {
                    ticks = state.activeTimeSignature.measureDurationTicks
                }
                let unscaledRestTicks = ticks
                var restTuplet: TupletInfo? = nil
                if let ratio = findTupletRatio(
                    atX: item.centerX,
                    tuplets: tuplets,
                    brackets: tupletBrackets,
                    beams: beams,
                    activeTimeSignature: state.activeTimeSignature
                ) {
                    ticks = max(40, (ticks * ratio.normal) / ratio.actual)
                    restTuplet = TupletInfo(actualNotes: ratio.actual, normalNotes: ratio.normal)
                }

                decodedEvents.append(NoteEvent(tickOffset: cursorTick, durationTicks: ticks, pitch: nil, tuplet: restTuplet))
                eventBaseTicks.append(unscaledRestTicks)
                eventCropXs.append(item.centerX)
                eventPrimaryYs.append(nil)
                cursorTick += ticks
                continue
            }

            guard let primaryNH = item.noteheads.first else { continue }

            // Match stem, beams, flags, dots
            let matchedStem = findStem(for: item.noteheads, stems: stems)
            var baseTicks: Int
            switch primaryNH.kind {
            case .noteheadWhole:
                baseTicks = min(1920, state.activeTimeSignature.measureDurationTicks)
            case .noteheadHalf:
                // A hollow notehead with NO attached stem is a whole note (standard engraving rule).
                baseTicks = (matchedStem == nil)
                    ? min(1920, state.activeTimeSignature.measureDurationTicks)
                    : 960
            default:
                if let st = matchedStem {
                    let beamCount = countBeams(on: st, beams: beams)
                    if beamCount >= 3 {
                        baseTicks = 60
                    } else if beamCount == 2 {
                        baseTicks = 120
                    } else if beamCount == 1 {
                        baseTicks = 240
                    } else if let flagTicks = findFlagTicks(on: st, flags: flags) {
                        baseTicks = flagTicks
                    } else {
                        baseTicks = 480
                    }
                } else {
                    // Fallback: check flags directly near notehead
                    let nearbyFlag = flags.first { abs($0.centerX - primaryNH.centerX) <= 24.0 }
                    if let f = nearbyFlag {
                        baseTicks = flagDurationTicks(f.kind)
                    } else {
                        baseTicks = 480
                    }
                }
            }

            let dotCount = countDotsRightOf(box: primaryNH, dots: dots)
            let unscaledTicks = applyDots(ticks: baseTicks, dotCount: dotCount)
            var ticks = unscaledTicks

            // Check tuplet ratio if a tuplet numeral / bracket covers this event X
            var tupletInfo: TupletInfo? = nil
            if let ratio = findTupletRatio(
                atX: item.centerX,
                tuplets: tuplets,
                brackets: tupletBrackets,
                beams: beams,
                activeTimeSignature: state.activeTimeSignature
            ) {
                ticks = max(40, (ticks * ratio.normal) / ratio.actual)
                tupletInfo = TupletInfo(actualNotes: ratio.actual, normalNotes: ratio.normal)
            }

            // Tie start / stop detection
            var tieStop = false
            var tieStart = false
            var consumedShortSlurAsTie = false
            if itemIdx == 0 && state.pendingTieFromPrevBar {
                tieStop = true
                state.pendingTieFromPrevBar = false
            }

            // Detect incoming cross-bar tie arc entering the first note from the left barline
            if !tieStop && itemIdx == 0 {
                let incomingTie = ties.contains { t in
                    t.x < item.centerX - 10.0
                        && (t.x + t.width) >= item.centerX - 24.0
                        && (t.x + t.width) <= item.centerX + 18.0
                        && t.x <= leftMarginX + 90.0
                }
                if incomingTie {
                    tieStop = true
                }
            }

            // Look for tie arc (or short slur arc between identical-pitch adjacent notes) connecting previous note to this note
            if !tieStop, let prevIdx = decodedEvents.lastIndex(where: { !$0.isRest }), prevIdx < eventCropXs.count {
                let prevX = eventCropXs[prevIdx]
                let prevY = eventPrimaryYs[prevIdx]
                let samePitchY = prevY.map { abs($0 - primaryNH.centerY) <= 5.0 } ?? false
                let hasTieBetween = ties.contains { t in
                    t.x >= prevX - 18.0 && (t.x + t.width) <= item.centerX + 18.0
                        && t.centerX > prevX - 2.0 && t.centerX < item.centerX + 2.0
                }
                let hasShortSamePitchSlur = samePitchY && slurs.contains { s in
                    s.x >= prevX - 18.0 && (s.x + s.width) <= item.centerX + 18.0
                        && s.centerX > prevX - 2.0 && s.centerX < item.centerX + 2.0
                        && s.width <= (item.centerX - prevX) + 32.0
                }
                if hasTieBetween || hasShortSamePitchSlur {
                    tieStop = true
                    decodedEvents[prevIdx].tieStart = true
                    if hasShortSamePitchSlur {
                        consumedShortSlurAsTie = true
                        decodedEvents[prevIdx].slurStart = false
                    }
                }
            }

            // Look for tie arc from the last note extending toward the right barline
            if itemIdx == lastNoteIndex {
                let outgoingTie = ties.contains { t in
                    t.x >= item.centerX - 10.0 && (t.x + t.width) >= item.centerX + 12.0
                        && (t.x + t.width) >= rightMarginX - 36.0
                }
                if outgoingTie {
                    tieStart = true
                    crossBarTieOut = true
                }
            }

            // Slur start / stop (skip short same-pitch arcs already promoted to ties)
            let slurStart = !consumedShortSlurAsTie && slurs.contains { abs($0.x - item.centerX) <= 18.0 }
            let slurStop = !consumedShortSlurAsTie && slurs.contains { abs(($0.x + $0.width) - item.centerX) <= 18.0 }

            // Inline accidental immediately left of each notehead
            var resolvedPitches: [(Pitch, Accidental?)] = []
            for nh in item.noteheads {
                var explicitAcc: Accidental? = nil
                if let match = inlineAccidentals
                    .filter({ !usedInlineAcc.contains($0.offset) })
                    .filter({ _, acc in
                        let dx = nh.centerX - acc.centerX
                        return dx >= 6.0 && dx <= 42.0 && abs(acc.centerY - nh.centerY) <= 16.0
                    })
                    .min(by: { abs(nh.centerX - $0.element.centerX) < abs(nh.centerX - $1.element.centerX) })
                {
                    usedInlineAcc.insert(match.offset)
                    explicitAcc = accidentalFromKind(match.element.kind)
                }

                let resolved = state.resolver.resolve(
                    DetectedNotehead(
                        centerY: nh.centerY,
                        explicitAccidental: explicitAcc,
                        isTieContinuation: tieStop,
                        startsTie: tieStart
                    )
                )
                resolvedPitches.append(resolved)
            }

            // Articulations (accent / fermata aligned near X)
            var evArticulations: [Articulation] = []
            for art in articulations where abs(art.centerX - item.centerX) <= 20.0 {
                if art.kind == .accent && !evArticulations.contains(.accent) {
                    evArticulations.append(.accent)
                } else if art.kind == .fermata && !evArticulations.contains(.fermata) {
                    evArticulations.append(.fermata)
                }
            }

            let primary = resolvedPitches[0]
            let extras = resolvedPitches.dropFirst().map(\.0)

            decodedEvents.append(
                NoteEvent(
                    tickOffset: cursorTick,
                    durationTicks: ticks,
                    pitch: primary.0,
                    extraPitches: extras,
                    accidentalDisplay: primary.1,
                    tieStart: tieStart,
                    tieStop: tieStop,
                    slurStart: slurStart,
                    slurStop: slurStop,
                    tuplet: tupletInfo,
                    articulations: evArticulations
                )
            )
            eventBaseTicks.append(unscaledTicks)
            eventCropXs.append(item.centerX)
            eventPrimaryYs.append(primaryNH.centerY)
            cursorTick += ticks
        }

        // Beat-sum-aware tuplet reconciliation & clean bracketStart/bracketStop assignment
        let measureTicks = state.activeTimeSignature.measureDurationTicks
        if !decodedEvents.isEmpty {
            reconcileTupletsWithBeatSum(
                events: &decodedEvents,
                baseTicks: eventBaseTicks,
                cropXs: eventCropXs,
                tuplets: tuplets,
                brackets: tupletBrackets,
                measureTicks: measureTicks,
                activeTimeSignature: state.activeTimeSignature
            )
            cursorTick = decodedEvents.reduce(0) { $0 + $1.durationTicks }
        }

        // If no notes/rests were detected, emit a clean whole-measure rest
        if decodedEvents.isEmpty {
            decodedEvents = [NoteEvent(tickOffset: 0, durationTicks: measureTicks, pitch: nil)]
            eventCropXs = [0.5 * (leftMarginX + rightMarginX)]
        }

        // Mark pickup bar if measure 1 is genuinely shorter than a full measure
        let isPickup = (measureNumber == 1) && (cursorTick > 0) && (cursorTick < measureTicks)

        state.pendingTieFromPrevBar = crossBarTieOut
        state.hasEmittedInitialAttributes = true

        // Map crop X -> strip X (`xStrip = bar.xStartStrip + (cropX - leftMarginX)`)
        let eventStripXs = eventCropXs.map { Double(bar.xStartStrip) + ($0 - leftMarginX) }

        let measure = Measure(
            number: measureNumber,
            isPickup: isPickup,
            clef: emittedClef,
            keySignature: emittedKeySig,
            timeSignature: emittedTimeSig,
            tempoBPM: measureNumber == 1 ? tempoBPMForFirstBar : nil,
            barlineLeft: leftBarline,
            barlineRight: rightBarline,
            navigation: nav.isEmpty ? nil : nav,
            chords: [],
            events: decodedEvents
        )

        return DecodedBarResult(
            measure: measure,
            eventCropXs: eventCropXs,
            eventStripXs: eventStripXs,
            voltaBracketCropBox: voltaCropBox,
            voltaBracketStripSpan: voltaStripSpan,
            yoloSegnoStripX: yoloSegnoStripX,
            yoloCodaStripX: yoloCodaStripX
        )
    }

    // MARK: - Helpers

    private static func isNotehead(_ kind: SymbolDetection.Kind) -> Bool {
        kind == .noteheadFilled || kind == .noteheadHalf || kind == .noteheadWhole
    }

    private static func isRest(_ kind: SymbolDetection.Kind) -> Bool {
        switch kind {
        case .restWhole, .restHalf, .restQuarter, .restEighth, .rest16th, .rest32nd:
            return true
        default:
            return false
        }
    }

    private static func isFlag(_ kind: SymbolDetection.Kind) -> Bool {
        switch kind {
        case .flagUp8th, .flagDown8th, .flagUp16th, .flagDown16th, .flagUp32nd, .flagDown32nd:
            return true
        default:
            return false
        }
    }

    private static func isAccidental(_ kind: SymbolDetection.Kind) -> Bool {
        switch kind {
        case .accidentalSharp, .accidentalFlat, .accidentalNatural, .accidentalDoubleSharp, .accidentalDoubleFlat:
            return true
        default:
            return false
        }
    }

    private static func accidentalFromKind(_ kind: SymbolDetection.Kind) -> Accidental? {
        switch kind {
        case .accidentalSharp: return .sharp
        case .accidentalFlat: return .flat
        case .accidentalNatural: return .natural
        case .accidentalDoubleSharp: return .doubleSharp
        case .accidentalDoubleFlat: return .doubleFlat
        default: return nil
        }
    }

    private static func timeSigDigit(of kind: SymbolDetection.Kind) -> Int? {
        switch kind {
        case .timeSig0: return 0
        case .timeSig1: return 1
        case .timeSig2: return 2
        case .timeSig3: return 3
        case .timeSig4: return 4
        case .timeSig5: return 5
        case .timeSig6: return 6
        case .timeSig7: return 7
        case .timeSig8: return 8
        case .timeSig9: return 9
        default: return nil
        }
    }

    private static func tupletValue(of kind: SymbolDetection.Kind) -> Int? {
        switch kind {
        case .tuplet2: return 2
        case .tuplet3: return 3
        case .tuplet4: return 4
        case .tuplet5: return 5
        case .tuplet6: return 6
        case .tuplet7: return 7
        default: return nil
        }
    }

    private static func decodeLeftBarline(
        in detections: [SymbolDetection],
        leftMarginX: Double,
        firstMusicX: Double
    ) -> Barline? {
        // An opening repeat barline (`|:`) may sit either right on `leftMarginX` (mid-system)
        // OR immediately after a system-start clef + key signature (before the first notehead/rest).
        let repeatCands = detections.filter { det in
            (det.kind == .barlineRepeatLeft || det.kind == .barlineRepeatRight)
                && det.confidence >= 0.30
                && det.centerX >= leftMarginX - 10.0
                && det.centerX < firstMusicX - 8.0
        }
        if !repeatCands.isEmpty {
            return .repeatStart
        }
        return nil
    }

    private static func decodeRightBarline(
        in detections: [SymbolDetection],
        rightMarginX: Double
    ) -> Barline? {
        let special = detections
            .filter { det in
                abs(det.centerX - rightMarginX) <= 38.0 && det.confidence >= 0.30
                    && (det.kind == .barlineRepeatLeft || det.kind == .barlineRepeatRight
                        || det.kind == .barlineDouble || det.kind == .barlineFinal)
            }
            .sorted { $0.confidence > $1.confidence }

        guard let top = special.first else { return nil }
        switch top.kind {
        case .barlineRepeatRight, .barlineRepeatLeft:
            return .repeatEnd
        case .barlineDouble:
            return .doubleBar
        case .barlineFinal:
            return .finalBar
        default:
            return nil
        }
    }

    private static func decodeTimeSignature(
        in detections: [SymbolDetection],
        middleLineY: Double,
        maxX: Double
    ) -> (TimeSignature, Double)? {
        if let common = detections.first(where: { $0.kind == .timeSigCommon && $0.confidence >= 0.35 && $0.centerX <= maxX }) {
            return (.commonTime, common.x)
        }
        if let cut = detections.first(where: { $0.kind == .timeSigCut && $0.confidence >= 0.35 && $0.centerX <= maxX }) {
            return (.cutTime, cut.x)
        }

        let digits = detections
            .filter { det in
                timeSigDigit(of: det.kind) != nil
                    && det.confidence >= 0.30
                    && det.centerX <= maxX
                    && det.centerY >= middleLineY - 50.0
                    && det.centerY <= middleLineY + 50.0
            }
            .sorted { $0.centerX < $1.centerX }

        guard digits.count >= 2 else { return nil }

        // Keep digits horizontally clustered around the leftmost time-sig group
        let anchorX = digits[0].centerX
        let group = digits.filter { abs($0.centerX - anchorX) <= 44.0 }
        let rawTop = group.filter { $0.centerY < middleLineY }
        let rawBot = group.filter { $0.centerY >= middleLineY }
        let topDigits = dedupeRowDigits(rawTop)
        var botDigits = dedupeRowDigits(rawBot)
        guard !topDigits.isEmpty, !botDigits.isEmpty else { return nil }

        // Resolve contested bottom `8` vs `2` under top `2` (`2/2` vs `2/8` is ~500:1 in lead sheets;
        // Leland font's bottom `2` can fire both `time_sig_2` and `time_sig_8` on the same box).
        if topDigits.count == 1, botDigits.count == 1,
           topDigits[0].kind == .timeSig2, botDigits[0].kind == .timeSig8,
           let competingTwo = detections.first(where: {
               $0.kind == .timeSig2
                   && $0.confidence >= 0.18
                   && abs($0.centerX - botDigits[0].centerX) < 14.0
                   && $0.centerY >= middleLineY
           })
        {
            botDigits[0] = competingTwo
        }

        let numStr = topDigits.compactMap { timeSigDigit(of: $0.kind).map(String.init) }.joined()
        let denStr = botDigits.compactMap { timeSigDigit(of: $0.kind).map(String.init) }.joined()
        guard let beats = Int(numStr), let beatType = Int(denStr),
              (1...16).contains(beats),
              [2, 4, 8, 16].contains(beatType)
        else { return nil }

        let minX = group.map(\.x).min() ?? anchorX
        return (TimeSignature(beats: beats, beatType: beatType), minX)
    }

    /// Class-agnostic horizontal NMS for stacked time-signature digits so overlapping
    /// multi-class predictions at the same position (e.g. `time_sig_2` 0.95 + `time_sig_3` 0.38)
    /// resolve cleanly to the highest-confidence digit instead of concatenating into `"23"`.
    private static func dedupeRowDigits(_ row: [SymbolDetection]) -> [SymbolDetection] {
        let byConf = row.sorted { $0.confidence > $1.confidence }
        var kept: [SymbolDetection] = []
        for det in byConf {
            if kept.contains(where: { abs($0.centerX - det.centerX) < 14.0 }) {
                continue
            }
            kept.append(det)
        }
        return kept.sorted { $0.centerX < $1.centerX }
    }

    /// Detects an isolated `8` octave-below numeral immediately beneath a `clef_treble` (`treble-8vb`).
    /// Anchored to canonical `middleLineY` (`staffSpace = 20px`) rather than `clefBox.maxY`,
    /// because YOLO sometimes expands the `clef_treble` box downward to enclose the `8`.
    private static func hasTrebleOctaveBelowDigit(
        in gray: GrayImage,
        clefBox: SymbolDetection,
        middleLineY: Double
    ) -> Bool {
        let w = gray.width
        let h = gray.height
        guard w > 0, h > 0, gray.pixels.count == w * h else { return false }

        let xStart = max(0, Int(clefBox.centerX.rounded()) - 18)
        let xEnd = min(w, Int(clefBox.centerX.rounded()) + 18)
        guard xEnd - xStart >= 10 else { return false }

        let threshold: UInt8 = 140

        // Normal treble clef curls terminate by `middleLineY + 74` (`~3.7 staffSpaces`).
        // Locate the first white (or nearly-white) separator row between `midY + 66` and `midY + 80`
        // below the clef's lower curl; fall back to `midY + 75` if the `8` barely touches the tail.
        let gapSearchStart = max(0, Int((middleLineY + 66.0).rounded()))
        let gapSearchEnd = min(h, Int((middleLineY + 80.0).rounded()))
        var yStart = max(0, Int((middleLineY + 75.0).rounded()))
        if gapSearchEnd > gapSearchStart {
            for y in gapSearchStart..<gapSearchEnd {
                let row = y * w
                var darkInRow = 0
                for x in xStart..<xEnd where gray.pixels[row + x] < threshold {
                    darkInRow += 1
                }
                if darkInRow == 0 {
                    yStart = y + 1
                    break
                }
            }
        }
        let yEnd = min(h, Int((middleLineY + 104.0).rounded()))
        guard yEnd - yStart >= 10 else { return false }

        var minX = xEnd
        var maxX = -1
        var minY = yEnd
        var maxY = -1
        var darkCount = 0

        for y in yStart..<yEnd {
            let row = y * w
            for x in xStart..<xEnd {
                if gray.pixels[row + x] < threshold {
                    darkCount += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        guard darkCount >= 35, darkCount <= 280, maxX >= minX, maxY >= minY else {
            return false
        }
        let bw = maxX - minX + 1
        let bh = maxY - minY + 1
        guard bw >= 7, bw <= 22, bh >= 10, bh <= 26 else {
            return false
        }
        let aspect = Double(bh) / Double(bw)
        guard aspect >= 0.85, aspect <= 2.4 else {
            return false
        }

        let blobCenterX = Double(minX + maxX) * 0.5
        guard abs(blobCenterX - clefBox.centerX) <= 12.0 else {
            return false
        }

        // Verify horizontal isolation (clean white guard bands left and right so lyrics cannot trigger)
        let leftGuardX0 = max(0, minX - 6)
        let leftGuardX1 = max(0, minX - 1)
        let rightGuardX0 = min(w, maxX + 2)
        let rightGuardX1 = min(w, maxX + 7)
        var guardDark = 0
        for y in minY...maxY {
            let row = y * w
            if leftGuardX1 > leftGuardX0 {
                for x in leftGuardX0..<leftGuardX1 where gray.pixels[row + x] < threshold {
                    guardDark += 1
                }
            }
            if rightGuardX1 > rightGuardX0 {
                for x in rightGuardX0..<rightGuardX1 where gray.pixels[row + x] < threshold {
                    guardDark += 1
                }
            }
        }
        if guardDark > 4 {
            return false
        }

        // Verify bottom clearance (an isolated `8` ends before the bottom of the search band)
        if maxY >= yEnd - 1 {
            return false
        }

        return true
    }

    private static func baseRestTicks(for kind: SymbolDetection.Kind, measureTicks: Int) -> Int {
        switch kind {
        case .restWhole: return measureTicks
        case .restHalf: return 960
        case .restQuarter: return 480
        case .restEighth: return 240
        case .rest16th: return 120
        case .rest32nd: return 60
        default: return 480
        }
    }

    private static func flagDurationTicks(_ kind: SymbolDetection.Kind) -> Int {
        switch kind {
        case .flagUp8th, .flagDown8th: return 240
        case .flagUp16th, .flagDown16th: return 120
        case .flagUp32nd, .flagDown32nd: return 60
        default: return 480
        }
    }

    private static func findStem(for noteheads: [SymbolDetection], stems: [SymbolDetection]) -> SymbolDetection? {
        guard let topNH = noteheads.first, let botNH = noteheads.last else { return nil }
        let minX = noteheads.map(\.x).min()!
        let maxX = noteheads.map { $0.x + $0.width }.max()!
        let minY = topNH.y - 12.0
        let maxY = botNH.y + botNH.height + 12.0

        return stems
            .filter { st in
                let nearHoriz = st.centerX >= minX - 10.0 && st.centerX <= maxX + 10.0
                let touchesVert = (st.y + st.height) >= minY && st.y <= maxY
                return nearHoriz && touchesVert
            }
            .min { a, b in
                let distA = min(abs(a.centerX - minX), abs(a.centerX - maxX))
                let distB = min(abs(b.centerX - minX), abs(b.centerX - maxX))
                return distA < distB
            }
    }

    /// Extends YOLO `beam` boxes left/right when regression clips the outer ends of wide beams
    /// (especially horizontal beams sitting directly on a staff line), strictly tracing continuous
    /// thick beam ink (`>= 5px` vertical thickness at canonical `staffSpace = 20px`) in `cropGray`
    /// so thin `2–3px` staff lines never trigger false beam extension.
    private static func extendUnderRegressedBeams(
        _ beams: [SymbolDetection],
        in gray: GrayImage
    ) -> [SymbolDetection] {
        let w = gray.width
        let h = gray.height
        guard !beams.isEmpty, w >= 24, h >= 24, gray.pixels.count == w * h else {
            return beams
        }

        let darkThresh: UInt8 = 155
        let minBeamThick = 5
        let maxBeamThick = 18

        enum ColHit {
            case beam(centerY: Double)
            case stemCrossing
            case miss
        }

        func probeColumn(x: Int, nearY yGuess: Double, searchHalf: Int) -> ColHit {
            guard x >= 0 && x < w else { return .miss }
            let yLo = max(0, Int(yGuess.rounded()) - searchHalf)
            let yHi = min(h - 1, Int(yGuess.rounded()) + searchHalf)
            guard yLo <= yHi else { return .miss }

            var bestLen = 0
            var bestStart = 0
            var bestEnd = -1
            var y = yLo
            while y <= yHi {
                if gray.pixels[y * w + x] < darkThresh {
                    // Expand full contiguous vertical run even outside [yLo, yHi] so true thickness is measured
                    var r0 = y
                    while r0 > 0 && gray.pixels[(r0 - 1) * w + x] < darkThresh && (y - r0) < 32 {
                        r0 -= 1
                    }
                    var r1 = y
                    while r1 + 1 < h && gray.pixels[(r1 + 1) * w + x] < darkThresh && (r1 - r0) < 36 {
                        r1 += 1
                    }
                    let len = r1 - r0 + 1
                    if len > bestLen {
                        bestLen = len
                        bestStart = r0
                        bestEnd = r1
                    }
                    y = r1 + 1
                } else {
                    y += 1
                }
            }

            if bestLen >= minBeamThick && bestLen <= maxBeamThick {
                return .beam(centerY: 0.5 * Double(bestStart + bestEnd))
            }
            if bestLen > maxBeamThick {
                let yc = max(0, min(h - 1, Int(yGuess.rounded())))
                if gray.pixels[yc * w + x] < darkThresh {
                    return .stemCrossing
                }
            }
            return .miss
        }

        return beams.map { bm in
            guard bm.width >= 10.0 else { return bm }
            let boxX0 = max(0, min(w - 1, Int(bm.x.rounded())))
            let boxX1 = max(0, min(w - 1, Int((bm.x + bm.width).rounded())))
            guard boxX1 > boxX0 + 4 else { return bm }

            let searchHalf = max(6, Int((bm.height * 0.5).rounded()) + 3)
            let sampleOffset = min(8, (boxX1 - boxX0) / 4)
            let xL = min(boxX1, boxX0 + sampleOffset)
            let xR = max(boxX0, boxX1 - sampleOffset)

            // Anchor left and right Y centers on real thick beam ink inside the YOLO box
            var yL: Double? = nil
            for dx in 0...min(10, boxX1 - xL) {
                if case .beam(let cy) = probeColumn(x: xL + dx, nearY: bm.centerY, searchHalf: searchHalf) {
                    yL = cy
                    break
                }
            }
            var yR: Double? = nil
            for dx in 0...min(10, xR - boxX0) {
                if case .beam(let cy) = probeColumn(x: xR - dx, nearY: bm.centerY, searchHalf: searchHalf) {
                    yR = cy
                    break
                }
            }
            guard let anchorYL = yL ?? yR, let anchorYR = yR ?? yL else {
                return bm
            }

            let rawSlope = (anchorYR - anchorYL) / max(1.0, Double(xR - xL))
            let slope = max(-0.35, min(0.35, rawSlope))

            func walk(startX: Int, startY: Double, step: Int, maxSteps: Int) -> (endX: Int, endY: Double) {
                var curX = startX
                var curY = startY
                var lastGoodX = startX
                var lastGoodY = startY
                var missStreak = 0
                var stemStreak = 0

                for _ in 0..<maxSteps {
                    curX += step
                    if curX < 0 || curX >= w { break }
                    let expectedY = curY + slope * Double(step)
                    switch probeColumn(x: curX, nearY: expectedY, searchHalf: 5) {
                    case .beam(let cy):
                        curY = 0.65 * expectedY + 0.35 * cy
                        lastGoodX = curX
                        lastGoodY = curY
                        missStreak = 0
                        stemStreak = 0
                    case .stemCrossing:
                        stemStreak += 1
                        if stemStreak > 6 { return (lastGoodX, lastGoodY) }
                        curY = expectedY
                        lastGoodX = curX
                        lastGoodY = curY
                        missStreak = 0
                    case .miss:
                        missStreak += 1
                        if missStreak > 2 { return (lastGoodX, lastGoodY) }
                        curY = expectedY
                    }
                }
                return (lastGoodX, lastGoodY)
            }

            let leftWalk = walk(startX: boxX0, startY: anchorYL, step: -1, maxSteps: 180)
            let rightWalk = walk(startX: boxX1, startY: anchorYR, step: 1, maxSteps: 180)

            let newMinX = min(bm.x, Double(leftWalk.endX))
            let newMaxX = max(bm.x + bm.width, Double(rightWalk.endX))
            let newMinY = min(bm.y, min(leftWalk.endY, rightWalk.endY) - 5.0)
            let newMaxY = max(bm.y + bm.height, max(leftWalk.endY, rightWalk.endY) + 5.0)

            return SymbolDetection(
                kind: bm.kind,
                x: newMinX,
                y: newMinY,
                width: max(bm.width, newMaxX - newMinX),
                height: max(bm.height, newMaxY - newMinY),
                confidence: bm.confidence
            )
        }
    }

    private static func countBeams(on stem: SymbolDetection, beams: [SymbolDetection]) -> Int {
        var matching: [SymbolDetection] = []
        for bm in beams {
            let coversX = stem.centerX >= bm.x - 10.0 && stem.centerX <= (bm.x + bm.width) + 10.0
            let coversY = bm.centerY >= stem.y - 18.0 && bm.centerY <= (stem.y + stem.height) + 18.0
            if coversX && coversY {
                matching.append(bm)
            }
        }
        // Merge duplicate overlapping detections at nearly identical Y
        matching.sort { $0.centerY < $1.centerY }
        var distinct = 0
        var lastY: Double? = nil
        for m in matching {
            if let ly = lastY, abs(m.centerY - ly) < 6.0 {
                continue
            }
            distinct += 1
            lastY = m.centerY
        }
        return distinct
    }

    private static func findFlagTicks(on stem: SymbolDetection, flags: [SymbolDetection]) -> Int? {
        let matched = flags
            .filter { fl in
                let horizOK = fl.x <= stem.centerX + 16.0 && (fl.x + fl.width) >= stem.centerX - 8.0
                let vertOK = (fl.y + fl.height) >= stem.y - 14.0 && fl.y <= (stem.y + stem.height) + 14.0
                return horizOK && vertOK
            }
            .max { $0.confidence < $1.confidence }
        return matched.map { flagDurationTicks($0.kind) }
    }

    private static func countDotsRightOf(box: SymbolDetection, dots: [SymbolDetection]) -> Int {
        let rightEdge = box.x + box.width
        let nearby = dots
            .filter { d in
                let dx = d.centerX - rightEdge
                return dx >= -2.0 && dx <= 30.0 && abs(d.centerY - box.centerY) <= 14.0
            }
            .sorted { $0.centerX < $1.centerX }
        if nearby.isEmpty { return 0 }
        if nearby.count >= 2 && (nearby[1].centerX - nearby[0].centerX) >= 6.0 && (nearby[1].centerX - nearby[0].centerX) <= 18.0 {
            return 2
        }
        return 1
    }

    private static func applyDots(ticks: Int, dotCount: Int) -> Int {
        switch dotCount {
        case 1: return (ticks * 3) / 2
        case 2: return (ticks * 7) / 4
        default: return ticks
        }
    }

    private static func findTupletRatio(
        atX x: Double,
        tuplets: [SymbolDetection],
        brackets: [SymbolDetection],
        beams: [SymbolDetection],
        activeTimeSignature: TimeSignature
    ) -> (actual: Int, normal: Int)? {
        let isCompoundEighth = (activeTimeSignature.beatType == 8)

        // Check if any tuplet bracket spans x
        for br in brackets where x >= br.x - 14.0 && x <= (br.x + br.width) + 14.0 {
            if let tup = tuplets.first(where: { $0.centerX >= br.x - 18.0 && $0.centerX <= (br.x + br.width) + 18.0 }),
               var actual = tupletValue(of: tup.kind)
            {
                // In binary meters (4/4, 2/2, 2/4, 3/4), handwritten italic `3` frequently fires `tuplet_2`;
                // 2:3 duplets belong to compound /8 meters (6/8, 9/8, 12/8).
                if actual == 2 && !isCompoundEighth {
                    actual = 3
                }
                return (actual, defaultTupletNormal(for: actual))
            }
            // Bracket detected with missed numeral -> default to 3:2 triplet in non-compound meters
            if !isCompoundEighth {
                return (3, 2)
            }
        }

        guard !tuplets.isEmpty else { return nil }

        // Check if a beamed group spans x and has a tuplet numeral centered near it
        for bm in beams where x >= bm.x - 10.0 && x <= (bm.x + bm.width) + 10.0 {
            if let tup = tuplets.first(where: {
                $0.centerX >= bm.x - 8.0 && $0.centerX <= (bm.x + bm.width) + 8.0
                    && abs($0.centerY - bm.centerY) <= 44.0
            }), var actual = tupletValue(of: tup.kind) {
                if actual == 2 && !isCompoundEighth {
                    actual = 3
                }
                return (actual, defaultTupletNormal(for: actual))
            }
        }

        return nil
    }

    /// Measure-level beat-sum reconciliation for tuplet brackets and unbracketed triplet groups,
    /// plus clean `bracketStart` / `bracketStop` assignment and sequential `tickOffset` recomputation.
    private static func reconcileTupletsWithBeatSum(
        events: inout [NoteEvent],
        baseTicks: [Int],
        cropXs: [Double],
        tuplets: [SymbolDetection],
        brackets: [SymbolDetection],
        measureTicks: Int,
        activeTimeSignature: TimeSignature
    ) {
        guard events.count == baseTicks.count, events.count == cropXs.count else { return }

        var curTotal = events.reduce(0) { $0 + $1.durationTicks }

        // 1. If beat sum is off, test candidate tuplet ratios on each detected tuplet bracket
        if curTotal != measureTicks {
            let candidates: [(Int, Int)] = activeTimeSignature.beatType == 8
                ? [(2, 3), (3, 2), (1, 1)]
                : [(3, 2), (5, 4), (6, 4), (1, 1)]
            for br in brackets {
                let covered = events.indices.filter { idx in
                    cropXs[idx] >= br.x - 18.0 && cropXs[idx] <= (br.x + br.width) + 18.0
                }
                guard covered.count >= 2 else { continue }
                let otherSum = events.indices.reduce(0) { acc, idx in
                    covered.contains(idx) ? acc : acc + events[idx].durationTicks
                }
                for (a, n) in candidates {
                    let candSum = covered.reduce(0) { acc, idx in
                        acc + max(40, (baseTicks[idx] * n) / a)
                    }
                    if otherSum + candSum == measureTicks {
                        for idx in covered {
                            events[idx].durationTicks = max(40, (baseTicks[idx] * n) / a)
                            events[idx].tuplet = (a == 1 && n == 1) ? nil : TupletInfo(actualNotes: a, normalNotes: n)
                        }
                        curTotal = measureTicks
                        break
                    }
                }
                if curTotal == measureTicks { break }
            }
        }

        // 2. If beat sum is still off and a floating tuplet numeral sits over 3 consecutive equal-base events
        //    (e.g. a quarter-note triplet whose thin bracket wasn't detected), promote to exact 3:2 triplet
        if curTotal != measureTicks && activeTimeSignature.beatType != 8 && !tuplets.isEmpty && events.count >= 3 {
            for tup in tuplets where tupletValue(of: tup.kind) == 3 || tupletValue(of: tup.kind) == 2 {
                // Find a 3-event window horizontally bracketing `tup.centerX`
                for startIdx in 0...(events.count - 3) {
                    let endIdx = startIdx + 2
                    guard tup.centerX >= cropXs[startIdx] - 24.0 && tup.centerX <= cropXs[endIdx] + 24.0 else {
                        continue
                    }
                    guard baseTicks[startIdx] == baseTicks[startIdx + 1] && baseTicks[startIdx + 1] == baseTicks[endIdx] else {
                        continue
                    }
                    let otherSum = events.indices.reduce(0) { acc, idx in
                        (idx >= startIdx && idx <= endIdx) ? acc : acc + events[idx].durationTicks
                    }
                    let tripletSum = (startIdx...endIdx).reduce(0) { acc, idx in
                        acc + max(40, (baseTicks[idx] * 2) / 3)
                    }
                    if otherSum + tripletSum == measureTicks {
                        for idx in startIdx...endIdx {
                            events[idx].durationTicks = max(40, (baseTicks[idx] * 2) / 3)
                            events[idx].tuplet = TupletInfo(actualNotes: 3, normalNotes: 2)
                        }
                        curTotal = measureTicks
                        break
                    }
                }
                if curTotal == measureTicks { break }
            }
        }

        // 3. Recompute sequential tickOffsets & set clean bracketStart / bracketStop on contiguous tuplet runs
        var cursor = 0
        for i in events.indices {
            events[i].tickOffset = cursor
            cursor += events[i].durationTicks
            if events[i].tuplet != nil {
                let prevSame = (i > 0) && (events[i - 1].tuplet?.actualNotes == events[i].tuplet?.actualNotes)
                let nextSame = (i + 1 < events.count) && (events[i + 1].tuplet?.actualNotes == events[i].tuplet?.actualNotes)
                events[i].tuplet?.bracketStart = !prevSame
                events[i].tuplet?.bracketStop = !nextSame
            }
        }
    }

    private static func defaultTupletNormal(for actual: Int) -> Int {
        switch actual {
        case 2: return 3
        case 3: return 2
        case 4: return 3
        case 5, 6, 7: return 4
        default: return 2
        }
    }
}
