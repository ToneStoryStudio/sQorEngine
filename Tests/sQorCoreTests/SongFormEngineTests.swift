import Foundation
import Testing
@testable import sQorCore

@Suite("SongFormEngine & RoadmapTextParser (Shared Notation-Agnostic Form Engine)")
struct SongFormEngineTests {

    private func makeLinear(_ count: Int) -> [FormMeasure] {
        (0..<count).map { FormMeasure(index: $0) }
    }

    // MARK: - Linear & Repeat Tests

    @Test("Linear score without form markers unfolds 0..<N with hasNonLinearForm == false")
    func linearScore() {
        let timeline = SongFormEngine.unfold(makeLinear(8))
        #expect(timeline.steps.map(\.measureIndex) == Array(0..<8))
        #expect(timeline.hasNonLinearForm == false)
        #expect(timeline.diagnostics.isEmpty)
        #expect(timeline.steps.allSatisfy { $0.passNumber == 1 && !$0.inJumpPass && $0.transition == .linear })
    }

    @Test("Empty measure list returns empty FormTimeline")
    func emptyScore() {
        let timeline = SongFormEngine.unfold([])
        #expect(timeline.steps.isEmpty)
        #expect(timeline.diagnostics.isEmpty)
        #expect(timeline.hasNonLinearForm == false)
    }

    @Test("Simple |: ... :| repeat unfolds twice cleanly")
    func simpleRepeat() {
        var bars = makeLinear(6)
        bars[1].repeatStart = true
        bars[3].repeatEnd = true

        let timeline = SongFormEngine.unfold(bars)
        #expect(timeline.steps.map(\.measureIndex) == [0, 1, 2, 3, 1, 2, 3, 4, 5])
        #expect(timeline.hasNonLinearForm == true)
        #expect(timeline.diagnostics.isEmpty)
        #expect(timeline.steps[4].transition == .repeatJump)
        #expect(timeline.steps[4].passNumber == 2)
        #expect(timeline.steps[7].passNumber == 1)
    }

    @Test("Implicit bar-0 repeat (:| with no |:) repeats from bar 0 and emits diagnostic")
    func implicitBarZeroRepeat() {
        var bars = makeLinear(5)
        bars[2].repeatEnd = true

        let timeline = SongFormEngine.unfold(bars)
        #expect(timeline.steps.map(\.measureIndex) == [0, 1, 2, 0, 1, 2, 3, 4])
        #expect(timeline.hasNonLinearForm == true)
        #expect(timeline.diagnostics.contains { $0.kind == .unmatchedRepeatEnd && $0.measureIndex == 2 })
    }

    @Test("Multi-pass drum groove repeat (Play 4x, repeatCount: 4) and 1-bar groove repeat")
    func drumMultiPassRepeat() {
        // 2-bar groove repeated 4x
        var bars = makeLinear(4)
        bars[1].repeatStart = true
        bars[2].repeatEnd = true
        bars[2].repeatCount = 4

        let timeline = SongFormEngine.unfold(bars)
        #expect(timeline.steps.map(\.measureIndex) == [0, 1, 2, 1, 2, 1, 2, 1, 2, 3])
        #expect(timeline.steps.map(\.passNumber) == [1, 1, 1, 2, 2, 3, 3, 4, 4, 1])
        #expect(timeline.diagnostics.isEmpty)

        // 1-bar groove `|: groove :|` Play 4x
        var oneBarGroove = makeLinear(3)
        oneBarGroove[1].repeatStart = true
        oneBarGroove[1].repeatEnd = true
        oneBarGroove[1].repeatCount = 4

        let t2 = SongFormEngine.unfold(oneBarGroove)
        #expect(t2.steps.map(\.measureIndex) == [0, 1, 1, 1, 1, 2])
        #expect(t2.steps.map(\.passNumber) == [1, 1, 2, 3, 4, 1])
        #expect(t2.diagnostics.isEmpty)
    }

    // MARK: - Volta Bracket Tests

    @Test("Standard 1st/2nd ending volta skips 1st ending on pass 2")
    func firstSecondVolta() {
        var bars = makeLinear(6)
        bars[1].repeatStart = true
        bars[3].voltaNumbers = [1]
        bars[3].voltaStart = true
        bars[3].voltaEnd = true
        bars[3].repeatEnd = true
        bars[4].voltaNumbers = [2]
        bars[4].voltaStart = true
        bars[4].voltaEnd = true

        let timeline = SongFormEngine.unfold(bars)
        #expect(timeline.steps.map(\.measureIndex) == [0, 1, 2, 3, 1, 2, 4, 5])
        #expect(timeline.diagnostics.isEmpty)
        #expect(timeline.steps[6].transition == .voltaSkip)
        #expect(timeline.steps[6].passNumber == 2)
        #expect(timeline.steps[7].passNumber == 1)
    }

    @Test("Multi-bar 1st/2nd endings unfold all bars in each volta span")
    func multiBarVoltas() {
        // Bar 0 |:, Bar 1, Bars 2-3 [1] :|, Bars 4-5 [2], Bar 6
        var bars = makeLinear(7)
        bars[0].repeatStart = true
        bars[2].voltaNumbers = [1]
        bars[2].voltaStart = true
        bars[3].voltaNumbers = [1]
        bars[3].voltaEnd = true
        bars[3].repeatEnd = true
        bars[4].voltaNumbers = [2]
        bars[4].voltaStart = true
        bars[5].voltaNumbers = [2]
        bars[5].voltaEnd = true

        let timeline = SongFormEngine.unfold(bars)
        #expect(timeline.steps.map(\.measureIndex) == [0, 1, 2, 3, 0, 1, 4, 5, 6])
        #expect(timeline.diagnostics.isEmpty)
    }

    @Test("Drum 4-pass volta ([1, 2, 3] + [4]) infers 4 passes without explicit Play 4x text")
    func drumFourPassVolta() {
        // Bar 0 |:, Bar 1, Bar 2-3 [1,2,3] :|, Bar 4 [4], Bar 5
        var bars = makeLinear(6)
        bars[0].repeatStart = true
        bars[2].voltaNumbers = [1, 2, 3]
        bars[2].voltaStart = true
        bars[3].voltaNumbers = [1, 2, 3]
        bars[3].voltaEnd = true
        bars[3].repeatEnd = true
        bars[4].voltaNumbers = [4]
        bars[4].voltaStart = true
        bars[4].voltaEnd = true

        let timeline = SongFormEngine.unfold(bars)
        #expect(timeline.steps.map(\.measureIndex) == [
            0, 1, 2, 3,
            0, 1, 2, 3,
            0, 1, 2, 3,
            0, 1, 4, 5,
        ])
        #expect(timeline.diagnostics.isEmpty)
        #expect(timeline.steps[14].transition == .voltaSkip)
        #expect(timeline.steps[14].passNumber == 4)
        #expect(timeline.steps[15].passNumber == 1)
    }

    @Test("Three sequential voltas ([1] :|, [2] :|, [3]) unfold 3 passes even when repeatCount defaults to 2")
    func threeSequentialVoltas() {
        var bars = makeLinear(6)
        bars[0].repeatStart = true
        bars[2].voltaNumbers = [1]
        bars[2].repeatEnd = true
        bars[2].repeatCount = 2
        bars[3].voltaNumbers = [2]
        bars[3].repeatEnd = true
        bars[3].repeatCount = 2
        bars[4].voltaNumbers = [3]

        let timeline = SongFormEngine.unfold(bars)
        #expect(timeline.steps.map(\.measureIndex) == [0, 1, 2, 0, 1, 3, 0, 1, 4, 5])
        #expect(timeline.diagnostics.isEmpty)
    }

    @Test("Drum chart false-positive guard: hi-hat (+/o), cymbal (*X), tempo, and simile markers never trigger RoadmapTextParser")
    func drumChartOCRFalsePositiveGuard() {
        let drumNoise = [
            "+o+o+o", "o+o +", "*XXxxXx*", "7.17", "8", "ø ó", "o to",
            "Ritard", "Rubato", "a tempo", "%", "//", "HH", "Ride", "Fill",
        ]
        for line in drumNoise {
            #expect(RoadmapTextParser.parse(line).isEmpty, "Unexpected roadmap parse for drum OCR '\(line)'")
        }
        // Clipped right-margin roadmap strings and Segno OCR glyphs DO parse cleanly
        #expect(RoadmapTextParser.parseFirst("D.S. al Fi") == .jump(.dalSegnoAlFine))
        #expect(RoadmapTextParser.parseFirst("To Cod") == .toCoda)
        #expect(RoadmapTextParser.parseFirst("To Coda <sym>coda</sym> 1") == .toCoda)
        #expect(RoadmapTextParser.parseFirst("$") == .segno)
        #expect(RoadmapTextParser.parseFirst("§") == .segno)
    }

    // MARK: - D.C. / D.S. / Fine / Coda Tests

    @Test("D.C. al Fine plays straight through Fine on pass 1 and stops at Fine on D.C. pass")
    func daCapoAlFine() {
        var bars = makeLinear(6)
        bars[2].hasFine = true
        bars[5].jump = .daCapoAlFine

        let timeline = SongFormEngine.unfold(bars)
        #expect(timeline.steps.map(\.measureIndex) == [0, 1, 2, 3, 4, 5, 0, 1, 2])
        #expect(timeline.diagnostics.isEmpty)
        #expect(timeline.steps[6].transition == .daCapoJump)
        #expect(timeline.steps[6].inJumpPass == true)
        #expect(timeline.steps.last?.transition == .fineStop)
    }

    @Test("D.C. al Coda ignores To Coda on pass 1 and jumps to Coda on D.C. pass")
    func daCapoAlCoda() {
        var bars = makeLinear(7)
        bars[2].hasToCoda = true
        bars[4].jump = .daCapoAlCoda
        bars[5].hasCoda = true

        let timeline = SongFormEngine.unfold(bars)
        #expect(timeline.steps.map(\.measureIndex) == [0, 1, 2, 3, 4, 0, 1, 2, 5, 6])
        #expect(timeline.diagnostics.isEmpty)
        #expect(timeline.steps[5].transition == .daCapoJump)
        #expect(timeline.steps[8].transition == .toCodaJump)
    }

    @Test("D.S. al Fine jumps to Segno and stops at Fine")
    func dalSegnoAlFine() {
        var bars = makeLinear(6)
        bars[1].hasSegno = true
        bars[3].hasFine = true
        bars[5].jump = .dalSegnoAlFine

        let timeline = SongFormEngine.unfold(bars)
        #expect(timeline.steps.map(\.measureIndex) == [0, 1, 2, 3, 4, 5, 1, 2, 3])
        #expect(timeline.diagnostics.isEmpty)
        #expect(timeline.steps[6].transition == .dalSegnoJump)
        #expect(timeline.steps.last?.transition == .fineStop)
    }

    @Test("D.S. al Coda unfolds Intro -> Segno -> Bridge -> D.S. -> Segno -> To Coda -> Coda")
    func dalSegnoAlCoda() {
        var bars = makeLinear(10)
        bars[2].hasSegno = true
        bars[4].hasToCoda = true
        bars[7].jump = .dalSegnoAlCoda
        bars[8].hasCoda = true

        let timeline = SongFormEngine.unfold(bars)
        #expect(timeline.steps.map(\.measureIndex) == [0, 1, 2, 3, 4, 5, 6, 7, 2, 3, 4, 8, 9])
        #expect(timeline.diagnostics.isEmpty)
        #expect(timeline.steps[8].transition == .dalSegnoJump)
        #expect(timeline.steps[11].transition == .toCodaJump)
    }

    @Test("playRepeatsAfterJump == false skips repeats & takes final volta on D.C. pass; true replays repeats")
    func playRepeatsAfterJumpOption() {
        // Bar 0 |:, Bar 1, Bar 2 [1] :|, Bar 3 [2], Bar 4 Fine, Bar 5, Bar 6 D.C. al Fine
        var bars = makeLinear(7)
        bars[0].repeatStart = true
        bars[2].voltaNumbers = [1]
        bars[2].repeatEnd = true
        bars[3].voltaNumbers = [2]
        bars[4].hasFine = true
        bars[6].jump = .daCapoAlFine

        let standard = SongFormEngine.unfold(bars, options: FormOptions(playRepeatsAfterJump: false))
        #expect(standard.steps.map(\.measureIndex) == [
            0, 1, 2, 0, 1, 3, 4, 5, 6,
            0, 1, 3, 4,
        ])
        #expect(standard.diagnostics.isEmpty)

        let conRipetizione = SongFormEngine.unfold(bars, options: FormOptions(playRepeatsAfterJump: true))
        #expect(conRipetizione.steps.map(\.measureIndex) == [
            0, 1, 2, 0, 1, 3, 4, 5, 6,
            0, 1, 2, 0, 1, 3, 4,
        ])
        #expect(conRipetizione.diagnostics.isEmpty)
    }

    // MARK: - Malformed OMR Stress Tests

    @Test("Malformed OMR: missing Segno target continues linearly with structured diagnostic")
    func missingSegnoTarget() {
        var bars = makeLinear(5)
        bars[3].jump = .dalSegnoAlCoda
        bars[4].hasCoda = true

        let timeline = SongFormEngine.unfold(bars)
        #expect(timeline.steps.map(\.measureIndex) == [0, 1, 2, 3, 4])
        #expect(timeline.diagnostics.contains { $0.kind == .missingSegnoTarget && $0.measureIndex == 3 })
    }

    @Test("Malformed OMR: missing Coda target finishes cleanly with diagnostic")
    func missingCodaTarget() {
        var bars = makeLinear(5)
        bars[1].hasSegno = true
        bars[2].hasToCoda = true
        bars[4].jump = .dalSegnoAlCoda

        let timeline = SongFormEngine.unfold(bars)
        #expect(timeline.steps.map(\.measureIndex) == [0, 1, 2, 3, 4, 1, 2, 3, 4])
        #expect(timeline.diagnostics.contains { $0.kind == .missingCodaTarget })
    }

    @Test("Malformed OMR: contradictory voltas ([2] then [2], no [1]) never hang and emit brokenVoltaSequence")
    func contradictoryVoltas() {
        var bars = makeLinear(5)
        bars[0].repeatStart = true
        bars[2].voltaNumbers = [2]
        bars[2].voltaStart = true
        bars[2].voltaEnd = true
        bars[2].repeatEnd = true
        bars[3].voltaNumbers = [2]
        bars[3].voltaStart = true
        bars[3].voltaEnd = true

        let timeline = SongFormEngine.unfold(bars)
        #expect(!timeline.steps.isEmpty)
        #expect(timeline.steps.count <= 20)
        #expect(timeline.diagnostics.contains { $0.kind == .brokenVoltaSequence })
    }

    @Test("Malformed OMR: excessive repeat count hits maxExpandedMeasures safety cap cleanly")
    func safetyCapGuard() {
        var bars = makeLinear(4)
        bars[0].repeatStart = true
        bars[3].repeatEnd = true
        bars[3].repeatCount = 100

        let timeline = SongFormEngine.unfold(bars, options: FormOptions(maxExpandedMeasures: 12))
        #expect(timeline.steps.count == 12)
        #expect(timeline.diagnostics.contains { $0.kind == .cycleGuardTriggered })
        #expect(timeline.steps.last?.transition == .safetyCapStop)
    }

    @Test("Malformed OMR: missing 2nd ending after [1] :| still skips [1] on pass 2")
    func missingSecondEndingBracket() {
        var bars = makeLinear(5)
        bars[0].repeatStart = true
        bars[2].voltaNumbers = [1]
        bars[2].repeatEnd = true
        // Bar 3 has no volta annotation because OMR missed "2."

        let timeline = SongFormEngine.unfold(bars)
        #expect(timeline.steps.map(\.measureIndex) == [0, 1, 2, 0, 1, 3, 4])
    }

    // MARK: - RoadmapTextParser Tests

    @Test("RoadmapTextParser parses D.S./D.C./Coda/Fine variants and OCR artifacts")
    func roadmapJumpParsing() {
        #expect(RoadmapTextParser.parseFirst("D.S. al Coda") == .jump(.dalSegnoAlCoda))
        #expect(RoadmapTextParser.parseFirst("D.S. al 𝄌") == .jump(.dalSegnoAlCoda))
        #expect(RoadmapTextParser.parseFirst("D.S. al Ø") == .jump(.dalSegnoAlCoda))
        #expect(RoadmapTextParser.parseFirst("Dal Segno al Coda") == .jump(.dalSegnoAlCoda))
        #expect(RoadmapTextParser.parseFirst("D.S. al Fine") == .jump(.dalSegnoAlFine))
        #expect(RoadmapTextParser.parseFirst("Dal Segno al Fine.") == .jump(.dalSegnoAlFine))
        #expect(RoadmapTextParser.parseFirst("D.S.") == .jump(.dalSegno))
        #expect(RoadmapTextParser.parseFirst("D.C. al Coda") == .jump(.daCapoAlCoda))
        #expect(RoadmapTextParser.parseFirst("Da Capo al Coda") == .jump(.daCapoAlCoda))
        #expect(RoadmapTextParser.parseFirst("D.C. al Fine") == .jump(.daCapoAlFine))
        #expect(RoadmapTextParser.parseFirst("Da Capo al Fine") == .jump(.daCapoAlFine))
        #expect(RoadmapTextParser.parseFirst("D.C.") == .jump(.daCapo))
        #expect(RoadmapTextParser.parseFirst("To Coda") == .toCoda)
        #expect(RoadmapTextParser.parseFirst("To Coda 𝄌") == .toCoda)
        #expect(RoadmapTextParser.parseFirst("Al Coda") == .toCoda)
        #expect(RoadmapTextParser.parseFirst("Ø Coda") == .toCoda)
        #expect(RoadmapTextParser.parseFirst("⊕ Coda") == .toCoda)
        #expect(RoadmapTextParser.parseFirst("Coda") == .coda)
        #expect(RoadmapTextParser.parseFirst("CODA") == .coda)
        #expect(RoadmapTextParser.parseFirst("Fine") == .fine)
        #expect(RoadmapTextParser.parseFirst("FINE.") == .fine)
    }

    @Test("RoadmapTextParser parses drum multi-pass repeat counts and volta ranges")
    func roadmapRepeatAndVoltaParsing() {
        #expect(RoadmapTextParser.parseFirst("Play 4x") == .repeatCount(4))
        #expect(RoadmapTextParser.parseFirst("Repeat 3x") == .repeatCount(3))
        #expect(RoadmapTextParser.parseFirst("3x") == .repeatCount(3))
        #expect(RoadmapTextParser.parseFirst("4X") == .repeatCount(4))
        #expect(RoadmapTextParser.parseFirst("x4") == .repeatCount(4))
        #expect(RoadmapTextParser.parseFirst("8 times") == .repeatCount(8))
        #expect(RoadmapTextParser.parseFirst("Play 8×") == .repeatCount(8))

        #expect(RoadmapTextParser.parseFirst("1.") == .voltaNumbers([1]))
        #expect(RoadmapTextParser.parseFirst("2.") == .voltaNumbers([2]))
        #expect(RoadmapTextParser.parseFirst("1. 2.") == .voltaNumbers([1, 2]))
        #expect(RoadmapTextParser.parseFirst("1-3.") == .voltaNumbers([1, 2, 3]))
        #expect(RoadmapTextParser.parseFirst("1.-3.") == .voltaNumbers([1, 2, 3]))
        #expect(RoadmapTextParser.parseFirst("1, 2") == .voltaNumbers([1, 2]))
        #expect(RoadmapTextParser.parseFirst("1.–3.") == .voltaNumbers([1, 2, 3]))
        #expect(RoadmapTextParser.parseFirst("4.") == .voltaNumbers([4]))

        // Bare digits rejected by default (protects bar numbers / multi-measure rests), accepted inside volta bracket
        #expect(RoadmapTextParser.parseFirst("4") == nil)
        #expect(RoadmapTextParser.parseFirst("4", allowBareVoltaDigit: true) == .voltaNumbers([4]))
    }

    @Test("RoadmapTextParser never false-triggers on chords, lyrics, or time signatures")
    func roadmapFalsePositiveGuards() {
        for nonRoadmap in ["C", "D", "Dm7", "G/B", "Fmaj7", "N.C.", "Define", "Finest", "4/4", "6/8", "12", "1x", "100x", "Chorus", "Verse 1"] {
            #expect(RoadmapTextParser.parse(nonRoadmap).isEmpty, "Unexpected parse for \(nonRoadmap)")
        }
    }

    @Test("RoadmapTextParser splits glued volta prefixes like 1D / 2. Am7")
    func roadmapGluedVoltaPrefix() {
        let a = RoadmapTextParser.extractLeadingVoltaPrefix(from: "1D")
        #expect(a?.voltaNumbers == [1])
        #expect(a?.remainder == "D")

        let b = RoadmapTextParser.extractLeadingVoltaPrefix(from: "2Dm7")
        #expect(b?.voltaNumbers == [2])
        #expect(b?.remainder == "Dm7")

        let c = RoadmapTextParser.extractLeadingVoltaPrefix(from: "1.-3. G7")
        #expect(c?.voltaNumbers == [1, 2, 3])
        #expect(c?.remainder == "G7")

        #expect(RoadmapTextParser.extractLeadingVoltaPrefix(from: "D7") == nil)
        #expect(RoadmapTextParser.extractLeadingVoltaPrefix(from: "12 bars") == nil)
    }

    @Test("AboveStaffFormDetector detects compact rehearsal boxes and rejects wide callout boxes & empty frames")
    func rehearsalBoxGeometricDetection() {
        let w = 420
        let h = 110
        var pixels = [UInt8](repeating: 255, count: w * h)

        func drawRect(x0: Int, y0: Int, x1: Int, y1: Int, thick: Int = 2) {
            for t in 0..<thick {
                for x in x0...x1 {
                    pixels[(y0 + t) * w + x] = 20
                    pixels[(y1 - t) * w + x] = 20
                }
                for y in y0...y1 {
                    pixels[y * w + (x0 + t)] = 20
                    pixels[y * w + (x1 - t)] = 20
                }
            }
        }

        // 1. Valid rehearsal box [A] at x=30..72, y=15..60 with an interior 'A'-like stroke
        drawRect(x0: 30, y0: 15, x1: 72, y1: 60)
        for y in 26...49 {
            pixels[y * w + 46] = 20
            pixels[y * w + 56] = 20
        }
        for x in 46...56 {
            pixels[26 * w + x] = 20
            pixels[38 * w + x] = 20
        }

        // 2. Wide instruction callout box ("SOLOS BEGIN HERE") at x=120..300, y=20..52 -> must be rejected
        drawRect(x0: 120, y0: 20, x1: 300, y1: 52)
        for x in 135...285 where x % 6 < 3 {
            for y in 28...44 { pixels[y * w + x] = 20 }
        }

        // 3. Empty square box at x=330..370, y=15..55 -> must be rejected (no interior glyph)
        drawRect(x0: 330, y0: 15, x1: 370, y1: 55)

        let gray = GrayImage(width: w, height: h, pixels: pixels)
        let bands = InterStaffTextBands(
            systemIdx: 0,
            pageXLeft: 0,
            pageXRight: w,
            pageToStripScale: 1.0,
            aboveStaffGray: gray,
            belowStaffGray: GrayImage(width: 10, height: 10, pixels: [UInt8](repeating: 255, count: 100))
        )

        let boxes = AboveStaffFormDetector.detectRehearsalBoxes(in: bands)
        #expect(boxes.count == 1)
        if let first = boxes.first {
            #expect(first.pageX0 == 30 && first.pageX1 == 72)
            #expect(first.pageY0 == 15 && first.pageY1 == 60)
            // Interior crop strictly excludes border strokes
            #expect(first.innerPageX0 > 31 && first.innerPageX1 < 71)
            #expect(first.innerPageY0 > 16 && first.innerPageY1 < 59)
        }
    }
}
