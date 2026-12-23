import Foundation
import Testing
import sQorCore
@testable import sQorLeadSheet

@Suite("LeadSheetBarDecoder (Whole/Half, KeySig, Meter Switch, Ties, Repeats)")
struct LeadSheetBarDecoderTests {
    private func makeDummyBar(width: Int = 360, xStartStrip: Int = 0) -> SlicedBar {
        let gray = GrayImage(width: width, height: PageSlicer.cropHeightPx, pixels: [UInt8](repeating: 255, count: width * PageSlicer.cropHeightPx))
        return SlicedBar(
            systemIdx: 0,
            barIdx: 0,
            xStartStrip: xStartStrip,
            xEndStrip: xStartStrip + max(1, width - 48),
            cropGray: gray,
            staffCenterY: Double(PageSlicer.staffCenterY),
            padLeft: 0
        )
    }

    @Test("Hollow notehead without stem decodes as whole note; with stem decodes as half note")
    func wholeVsHalfNotehead() {
        var state = LeadSheetDecoderState()
        let bar1 = makeDummyBar(width: 360)
        // Bar 1: treble clef, 1 sharp (F5 -> G major), 4/4, hollow notehead on G4 (y=192) with NO stem
        let dets1: [SymbolDetection] = [
            SymbolDetection(kind: .clefTreble, x: 26, y: 112, width: 40, height: 120, confidence: 0.99),
            SymbolDetection(kind: .accidentalSharp, x: 74, y: 112, width: 16, height: 42, confidence: 0.97),
            SymbolDetection(kind: .timeSig4, x: 102, y: 132, width: 26, height: 38, confidence: 0.97),
            SymbolDetection(kind: .timeSig4, x: 102, y: 172, width: 26, height: 38, confidence: 0.97),
            SymbolDetection(kind: .noteheadHalf, x: 155, y: 183, width: 24, height: 18, confidence: 0.60),
        ]
        let res1 = LeadSheetBarDecoder.decodeBar(measureNumber: 1, bar: bar1, detections: dets1, state: &state, tempoBPMForFirstBar: 142)
        #expect(res1.measure.clef == .treble)
        #expect(res1.measure.keySignature == KeySignature(fifths: 1, mode: .major))
        #expect(res1.measure.timeSignature == TimeSignature(beats: 4, beatType: 4))
        #expect(res1.measure.events.count == 1)
        #expect(res1.measure.events[0].pitch == Pitch(step: .G, alter: 0, octave: 4))
        #expect(res1.measure.events[0].durationTicks == 1920) // Whole note!

        // Bar 2: 2/4 meter switch, hollow notehead on A4 (y=182) WITH stem -> half note (960 ticks)
        let bar2 = makeDummyBar(width: 240, xStartStrip: 312)
        let dets2: [SymbolDetection] = [
            SymbolDetection(kind: .timeSig2, x: 34, y: 132, width: 24, height: 38, confidence: 0.96),
            SymbolDetection(kind: .timeSig4, x: 34, y: 172, width: 24, height: 38, confidence: 0.96),
            SymbolDetection(kind: .noteheadHalf, x: 102, y: 173, width: 22, height: 18, confidence: 0.95),
            SymbolDetection(kind: .stem, x: 120, y: 118, width: 4, height: 64, confidence: 0.94),
        ]
        let res2 = LeadSheetBarDecoder.decodeBar(measureNumber: 2, bar: bar2, detections: dets2, state: &state)
        #expect(res2.measure.timeSignature == TimeSignature(beats: 2, beatType: 4))
        #expect(res2.measure.events.count == 1)
        #expect(res2.measure.events[0].pitch == Pitch(step: .A, alter: 0, octave: 4))
        #expect(res2.measure.events[0].durationTicks == 960) // Half note!
    }

    @Test("Right-margin courtesy time signature is ignored; system-start repeat barline sets barlineLeft")
    func courtesyTimeSigAndRepeatStart() {
        var state = LeadSheetDecoderState(clef: .treble, keySignature: KeySignature(fifths: 1, mode: .major), timeSignature: .commonTime)
        state.hasEmittedInitialAttributes = true
        let bar = makeDummyBar(width: 460)

        let dets: [SymbolDetection] = [
            SymbolDetection(kind: .clefTreble, x: 26, y: 112, width: 40, height: 120, confidence: 0.99),
            SymbolDetection(kind: .accidentalSharp, x: 72, y: 112, width: 16, height: 42, confidence: 0.97),
            // Opening repeat barline `|:` sitting after clef + key sig, before first note
            SymbolDetection(kind: .barlineRepeatRight, x: 96, y: 132, width: 20, height: 80, confidence: 0.85),
            // Quarter note G4 (y=192)
            SymbolDetection(kind: .noteheadFilled, x: 140, y: 183, width: 20, height: 18, confidence: 0.98),
            SymbolDetection(kind: .stem, x: 158, y: 125, width: 4, height: 66, confidence: 0.95),
            // Two beamed eighth notes G4 -> G4 tied by a short slur_arc
            SymbolDetection(kind: .noteheadFilled, x: 210, y: 183, width: 20, height: 18, confidence: 0.98),
            SymbolDetection(kind: .stem, x: 228, y: 125, width: 4, height: 66, confidence: 0.95),
            SymbolDetection(kind: .noteheadFilled, x: 270, y: 183, width: 20, height: 18, confidence: 0.98),
            SymbolDetection(kind: .stem, x: 288, y: 125, width: 4, height: 66, confidence: 0.95),
            SymbolDetection(kind: .beam, x: 228, y: 124, width: 64, height: 10, confidence: 0.95),
            SymbolDetection(kind: .slurArc, x: 220, y: 202, width: 62, height: 16, confidence: 0.92),
            // Courtesy 2/4 time signature OUTSIDE rightMarginX (= 460 - 24 = 436)
            SymbolDetection(kind: .timeSig2, x: 438, y: 132, width: 20, height: 38, confidence: 0.85),
            SymbolDetection(kind: .timeSig4, x: 438, y: 172, width: 20, height: 38, confidence: 0.92),
        ]

        let res = LeadSheetBarDecoder.decodeBar(measureNumber: 9, bar: bar, detections: dets, state: &state)
        #expect(res.measure.barlineLeft == .repeatStart)
        #expect(res.measure.timeSignature == nil) // Courtesy 2/4 outside right barline ignored!
        #expect(state.activeTimeSignature == .commonTime)
        #expect(res.measure.events.count == 3)
        #expect(res.measure.events[0].durationTicks == 480)
        #expect(res.measure.events[1].durationTicks == 240)
        #expect(res.measure.events[1].tieStart == true)
        #expect(res.measure.events[2].durationTicks == 240)
        #expect(res.measure.events[2].tieStop == true)
    }

    @Test("Dotted quarter rest + flagged eighth note + incoming cross-bar tie")
    func dottedRestAndIncomingTie() {
        var state = LeadSheetDecoderState(clef: .treble, keySignature: KeySignature(fifths: 1, mode: .major), timeSignature: .commonTime)
        state.hasEmittedInitialAttributes = true
        let bar = makeDummyBar(width: 360)

        let dets: [SymbolDetection] = [
            SymbolDetection(kind: .tieArc, x: 10, y: 210, width: 70, height: 16, confidence: 0.80),
            SymbolDetection(kind: .noteheadFilled, x: 74, y: 203, width: 20, height: 18, confidence: 0.98), // E4
            SymbolDetection(kind: .stem, x: 92, y: 145, width: 4, height: 66, confidence: 0.94),
            SymbolDetection(kind: .restQuarter, x: 165, y: 142, width: 22, height: 56, confidence: 0.96),
            SymbolDetection(kind: .augmentationDot, x: 194, y: 160, width: 10, height: 10, confidence: 0.95),
            SymbolDetection(kind: .noteheadFilled, x: 260, y: 213, width: 20, height: 18, confidence: 0.98), // D4
            SymbolDetection(kind: .stem, x: 278, y: 155, width: 4, height: 66, confidence: 0.94),
            SymbolDetection(kind: .flagUp8th, x: 279, y: 155, width: 18, height: 42, confidence: 0.96),
            SymbolDetection(kind: .barlineRepeatLeft, x: 332, y: 132, width: 20, height: 80, confidence: 0.96),
        ]

        let res = LeadSheetBarDecoder.decodeBar(measureNumber: 10, bar: bar, detections: dets, state: &state)
        #expect(res.measure.barlineRight == .repeatEnd)
        #expect(res.measure.events.count == 3)
        #expect(res.measure.events[0].tieStop == true)
        #expect(res.measure.events[0].pitch == Pitch(step: .E, alter: 0, octave: 4))
        #expect(res.measure.events[1].isRest == true)
        #expect(res.measure.events[1].durationTicks == 720) // Dotted quarter rest!
        #expect(res.measure.events[2].pitch == Pitch(step: .D, alter: 0, octave: 4))
        #expect(res.measure.events[2].durationTicks == 240) // Flagged 8th note!
    }

    @Test("Overlapping time-sig digit predictions deduplicate cleanly and treble-8vb shifts pitches -12 semitones")
    func overlappingTimeSigAndTreble8vb() {
        var state = LeadSheetDecoderState()
        var bar = makeDummyBar(width: 360)
        // Paint an isolated 12x16 dark `8` numeral centered below the treble clef (centerX=46, y=250..265)
        let w = bar.cropGray.width
        for y in 250..<266 {
            for x in 40..<52 {
                bar.cropGray.pixels[y * w + x] = 20
            }
        }
        let dets: [SymbolDetection] = [
            // Even when YOLO expands clef_treble downward to enclose the `8` (y=112..266):
            SymbolDetection(kind: .clefTreble, x: 26, y: 112, width: 40, height: 154, confidence: 0.99),
            SymbolDetection(kind: .timeSig2, x: 96, y: 132, width: 24, height: 38, confidence: 0.97),
            // Overlapping competing bottom digits (`2` at 0.92 beats `3` at 0.45):
            SymbolDetection(kind: .timeSig2, x: 96, y: 172, width: 24, height: 38, confidence: 0.92),
            SymbolDetection(kind: .timeSig3, x: 97, y: 173, width: 24, height: 38, confidence: 0.45),
            // Notehead on middle staff line (y=172): B3 in treble-8vb (not B4)
            SymbolDetection(kind: .noteheadFilled, x: 180, y: 163, width: 20, height: 18, confidence: 0.99),
            SymbolDetection(kind: .stem, x: 182, y: 172, width: 4, height: 64, confidence: 0.95),
        ]

        let res = LeadSheetBarDecoder.decodeBar(measureNumber: 1, bar: bar, detections: dets, state: &state)
        #expect(res.measure.clef == .treble8vb)
        #expect(res.measure.timeSignature == TimeSignature(beats: 2, beatType: 2))
        #expect(res.measure.events.count == 1)
        #expect(res.measure.events[0].pitch == Pitch(step: .B, alter: 0, octave: 3))
    }

    @Test("Quarter-note triplet with leading rest in 2/2 resolves to 3:2 even when YOLO mislabels italic 3 as tuplet_2")
    func quarterTripletWithRestInCutTime() {
        var state = LeadSheetDecoderState(clef: .treble, keySignature: .cMajor, timeSignature: .cutTime)
        state.hasEmittedInitialAttributes = true
        let bar = makeDummyBar(width: 480)
        // [rest_quarter, E4, D4] under a tuplet bracket with misclassified `tuplet_2`, followed by dotted quarter E4 + eighth D4
        let dets: [SymbolDetection] = [
            SymbolDetection(kind: .tupletBracket, x: 56, y: 100, width: 170, height: 14, confidence: 0.90),
            SymbolDetection(kind: .tuplet2, x: 132, y: 92, width: 16, height: 22, confidence: 0.65),
            SymbolDetection(kind: .restQuarter, x: 64, y: 142, width: 22, height: 56, confidence: 0.97),
            SymbolDetection(kind: .noteheadFilled, x: 130, y: 203, width: 20, height: 18, confidence: 0.98), // E4
            SymbolDetection(kind: .stem, x: 148, y: 145, width: 4, height: 66, confidence: 0.95),
            SymbolDetection(kind: .noteheadFilled, x: 196, y: 213, width: 20, height: 18, confidence: 0.98), // D4
            SymbolDetection(kind: .stem, x: 214, y: 155, width: 4, height: 66, confidence: 0.95),
            // Second half of 2/2 bar: dotted quarter E4 (720) + flagged eighth D4 (240) = 960 ticks
            SymbolDetection(kind: .noteheadFilled, x: 280, y: 203, width: 20, height: 18, confidence: 0.98),
            SymbolDetection(kind: .stem, x: 298, y: 145, width: 4, height: 66, confidence: 0.95),
            SymbolDetection(kind: .augmentationDot, x: 306, y: 207, width: 10, height: 10, confidence: 0.95),
            SymbolDetection(kind: .noteheadFilled, x: 370, y: 213, width: 20, height: 18, confidence: 0.98),
            SymbolDetection(kind: .stem, x: 388, y: 155, width: 4, height: 66, confidence: 0.95),
            SymbolDetection(kind: .flagUp8th, x: 389, y: 155, width: 18, height: 42, confidence: 0.95),
        ]

        let res = LeadSheetBarDecoder.decodeBar(measureNumber: 1, bar: bar, detections: dets, state: &state)
        #expect(res.measure.events.count == 5)
        #expect(res.measure.events[0].isRest == true)
        #expect(res.measure.events[0].durationTicks == 320)
        #expect(res.measure.events[0].tuplet?.actualNotes == 3)
        #expect(res.measure.events[0].tuplet?.bracketStart == true)
        #expect(res.measure.events[1].durationTicks == 320)
        #expect(res.measure.events[2].durationTicks == 320)
        #expect(res.measure.events[2].tuplet?.bracketStop == true)
        #expect(res.measure.events[3].durationTicks == 720)
        #expect(res.measure.events[4].durationTicks == 240)
        #expect(res.measure.totalEventTicks == 1920)
    }

    @Test("Under-regressed YOLO beam box extends along thick beam ink to outer stems without following thin staff lines")
    func clippedBeamExtension() {
        var state = LeadSheetDecoderState(clef: .treble, keySignature: .cMajor, timeSignature: .commonTime)
        state.hasEmittedInitialAttributes = true
        var bar = makeDummyBar(width: 520)
        let w = bar.cropGray.width

        // Draw thin 2px top staff line at y=131..132 across the entire bar
        for y in 131...132 {
            for x in 10..<510 { bar.cropGray.pixels[y * w + x] = 20 }
        }
        // Draw thick 9px horizontal beam at y=126..134 spanning stems 1..4 (x=98..308)
        for y in 126...134 {
            for x in 98...308 { bar.cropGray.pixels[y * w + x] = 10 }
        }
        // Draw vertical 3px stems at x=98, 168, 238, 308 (beamed 8ths) and x=408 (standalone quarter note)
        for sx in [98, 168, 238, 308, 408] {
            for y in 130...196 {
                for dx in -1...1 { bar.cropGray.pixels[y * w + (sx + dx)] = 15 }
            }
        }

        // Clipped YOLO beam box covers ONLY stems 2 & 3 (x=125..280), missing outer stems 1 (98) & 4 (308)
        let dets: [SymbolDetection] = [
            SymbolDetection(kind: .beam, x: 125, y: 126, width: 155, height: 10, confidence: 0.84),
            SymbolDetection(kind: .noteheadFilled, x: 80, y: 188, width: 20, height: 18, confidence: 0.99),
            SymbolDetection(kind: .stem, x: 96, y: 128, width: 4, height: 68, confidence: 0.96),
            SymbolDetection(kind: .noteheadFilled, x: 150, y: 178, width: 20, height: 18, confidence: 0.98),
            SymbolDetection(kind: .stem, x: 166, y: 128, width: 4, height: 68, confidence: 0.96),
            SymbolDetection(kind: .noteheadFilled, x: 220, y: 188, width: 20, height: 18, confidence: 0.99),
            SymbolDetection(kind: .stem, x: 236, y: 128, width: 4, height: 68, confidence: 0.96),
            SymbolDetection(kind: .noteheadFilled, x: 290, y: 178, width: 20, height: 18, confidence: 0.98),
            SymbolDetection(kind: .stem, x: 306, y: 128, width: 4, height: 68, confidence: 0.96),
            // Standalone quarter note at x=408 (connected only by thin 2px staff line -> must stay quarter = 480)
            SymbolDetection(kind: .noteheadFilled, x: 390, y: 178, width: 20, height: 18, confidence: 0.98),
            SymbolDetection(kind: .stem, x: 406, y: 128, width: 4, height: 68, confidence: 0.96),
        ]

        let res = LeadSheetBarDecoder.decodeBar(measureNumber: 22, bar: bar, detections: dets, state: &state)
        #expect(res.measure.events.count == 5)
        #expect(res.measure.events[0].durationTicks == 240)
        #expect(res.measure.events[1].durationTicks == 240)
        #expect(res.measure.events[2].durationTicks == 240)
        #expect(res.measure.events[3].durationTicks == 240)
        #expect(res.measure.events[4].durationTicks == 480)
    }
}
