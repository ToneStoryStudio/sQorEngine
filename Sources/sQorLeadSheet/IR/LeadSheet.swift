import Foundation
import sQorCore

/// Canonical ticks per quarter note across the entire IR and all exporters.
public let leadSheetDivisions: Int = 480

/// Musical clef on a single 5-line staff.
public enum Clef: String, CaseIterable, Codable, Sendable, Hashable {
    case treble
    case treble8vb
    case bass
    case alto
    case tenor

    /// Diatonic index of the middle (3rd) staff line.
    /// Treble: B4 (4*7 + 6 = 34), Treble8vb: B3 (27), Bass: D3 (22), Alto: C4 (28), Tenor: A3 (26).
    public var middleLineDiatonicIndex: Int {
        switch self {
        case .treble: return Pitch(step: .B, octave: 4).diatonicIndex
        case .treble8vb: return Pitch(step: .B, octave: 3).diatonicIndex
        case .bass: return Pitch(step: .D, octave: 3).diatonicIndex
        case .alto: return Pitch(step: .C, octave: 4).diatonicIndex
        case .tenor: return Pitch(step: .A, octave: 3).diatonicIndex
        }
    }

    public var sign: String {
        switch self {
        case .treble, .treble8vb: return "G"
        case .bass: return "F"
        case .alto, .tenor: return "C"
        }
    }

    /// 1-based staff line (from bottom = 1 to top = 5) where the clef sign sits.
    public var line: Int {
        switch self {
        case .treble, .treble8vb: return 2
        case .bass: return 4
        case .alto: return 3
        case .tenor: return 4
        }
    }

    public var octaveChange: Int? {
        switch self {
        case .treble8vb: return -1
        default: return nil
        }
    }
}

public enum KeyMode: String, CaseIterable, Codable, Sendable, Hashable {
    case major
    case minor
}

/// Key signature represented by circle-of-fifths count (-7...7) and mode.
public struct KeySignature: Codable, Sendable, Hashable {
    /// -7 (Cb/Abm) through 0 (C/Am) through +7 (C#/A#m).
    public var fifths: Int
    public var mode: KeyMode

    public init(fifths: Int, mode: KeyMode = .major) {
        self.fifths = max(-7, min(7, fifths))
        self.mode = mode
    }

    public static let cMajor = KeySignature(fifths: 0, mode: .major)

    public var prefersFlats: Bool {
        fifths < 0
    }

    /// Default alteration (-1, 0, +1) applied by this key signature to a diatonic step.
    public func alteration(for step: PitchStep) -> Int {
        let sharpOrder: [PitchStep] = [.F, .C, .G, .D, .A, .E, .B]
        let flatOrder: [PitchStep] = [.B, .E, .A, .D, .G, .C, .F]
        if fifths > 0 {
            return sharpOrder.prefix(fifths).contains(step) ? 1 : 0
        } else if fifths < 0 {
            return flatOrder.prefix(-fifths).contains(step) ? -1 : 0
        }
        return 0
    }

    /// Tonic pitch class step and alteration for this key.
    public var tonic: (step: PitchStep, alter: Int) {
        let majorTonics: [Int: (PitchStep, Int)] = [
            -7: (.C, -1), -6: (.G, -1), -5: (.D, -1), -4: (.A, -1), -3: (.E, -1), -2: (.B, -1), -1: (.F, 0),
            0: (.C, 0),
            1: (.G, 0), 2: (.D, 0), 3: (.A, 0), 4: (.E, 0), 5: (.B, 0), 6: (.F, 1), 7: (.C, 1),
        ]
        let minorTonics: [Int: (PitchStep, Int)] = [
            -7: (.A, -1), -6: (.E, -1), -5: (.B, -1), -4: (.F, 0), -3: (.C, 0), -2: (.G, 0), -1: (.D, 0),
            0: (.A, 0),
            1: (.E, 0), 2: (.B, 0), 3: (.F, 1), 4: (.C, 1), 5: (.G, 1), 6: (.D, 1), 7: (.A, 1),
        ]
        switch mode {
        case .major: return majorTonics[fifths] ?? (.C, 0)
        case .minor: return minorTonics[fifths] ?? (.A, 0)
        }
    }

    /// Display name such as "Bb major" or "F# minor".
    public var displayName: String {
        let t = tonic
        let acc = t.alter == 1 ? "#" : (t.alter == -1 ? "b" : "")
        return "\(t.step.letter)\(acc) \(mode.rawValue)"
    }
}

/// Time signature (e.g., 4/4, 3/4, 6/8, 2/2).
public struct TimeSignature: Codable, Sendable, Hashable {
    public var beats: Int
    public var beatType: Int
    public var symbol: TimeSymbol?

    public enum TimeSymbol: String, Codable, Sendable, Hashable {
        case common
        case cut
    }

    public init(beats: Int, beatType: Int, symbol: TimeSymbol? = nil) {
        self.beats = max(1, beats)
        self.beatType = max(1, beatType)
        self.symbol = symbol
    }

    public static let commonTime = TimeSignature(beats: 4, beatType: 4, symbol: .common)
    public static let cutTime = TimeSignature(beats: 2, beatType: 2, symbol: .cut)
    public static let threeFour = TimeSignature(beats: 3, beatType: 4)

    /// Full measure duration in canonical `leadSheetDivisions` (480 ticks = quarter note).
    public var measureDurationTicks: Int {
        (beats * leadSheetDivisions * 4) / beatType
    }

    public var displayString: String {
        "\(beats)/\(beatType)"
    }
}

/// Barline styles and repeat markers.
public struct Barline: Codable, Sendable, Hashable {
    public enum Style: String, Codable, Sendable, Hashable {
        case regular
        case dotted
        case dashed
        case heavy
        case lightLight = "light-light"
        case lightHeavy = "light-heavy"
        case heavyLight = "heavy-light"
        case heavyHeavy = "heavy-heavy"
    }

    public enum RepeatDirection: String, Codable, Sendable, Hashable {
        case forward
        case backward
    }

    public var style: Style
    public var repeatDirection: RepeatDirection?
    public var repeatTimes: Int?

    public init(style: Style = .regular, repeatDirection: RepeatDirection? = nil, repeatTimes: Int? = nil) {
        self.style = style
        self.repeatDirection = repeatDirection
        self.repeatTimes = repeatTimes
    }

    public static let repeatStart = Barline(style: .heavyLight, repeatDirection: .forward)
    public static let repeatEnd = Barline(style: .lightHeavy, repeatDirection: .backward)
    public static let doubleBar = Barline(style: .lightLight)
    public static let finalBar = Barline(style: .lightHeavy)
}

/// First/second (volta) ending bracket attached to a measure.
public struct VoltaEnding: Codable, Sendable, Hashable {
    public enum EndingType: String, Codable, Sendable, Hashable {
        case start
        case stop
        case discontinue
    }

    public var numbers: [Int]
    public var startType: EndingType?
    public var endType: EndingType?

    public init(numbers: [Int], startType: EndingType? = .start, endType: EndingType? = nil) {
        self.numbers = numbers
        self.startType = startType
        self.endType = endType
    }
}

/// Musical roadmap navigation marks attached to a measure (Segno, Coda, To Coda, Fine, D.S./D.C. jumps).
public struct MeasureNavigation: Codable, Sendable, Hashable {
    public var segno: Bool
    public var coda: Bool
    public var toCoda: Bool
    public var fine: Bool
    public var jump: FormJump?

    public init(
        segno: Bool = false,
        coda: Bool = false,
        toCoda: Bool = false,
        fine: Bool = false,
        jump: FormJump? = nil
    ) {
        self.segno = segno
        self.coda = coda
        self.toCoda = toCoda
        self.fine = fine
        self.jump = jump
    }

    public var isEmpty: Bool {
        !segno && !coda && !toCoda && !fine && jump == nil
    }
}

/// Tuplet timing ratio (e.g., 3:2 for triplets).
public struct TupletInfo: Codable, Sendable, Hashable {
    public var actualNotes: Int
    public var normalNotes: Int
    public var bracketStart: Bool
    public var bracketStop: Bool

    public init(actualNotes: Int, normalNotes: Int, bracketStart: Bool = false, bracketStop: Bool = false) {
        self.actualNotes = actualNotes
        self.normalNotes = normalNotes
        self.bracketStart = bracketStart
        self.bracketStop = bracketStop
    }
}

/// Articulation marks attached to a melody note.
public enum Articulation: String, CaseIterable, Codable, Sendable, Hashable {
    case staccato
    case accent
    case tenuto
    case marcato = "strong-accent"
    case fermata
}

/// Lyric syllable attached to a melody note.
public struct LyricSyllable: Codable, Sendable, Hashable {
    public enum Syllabic: String, Codable, Sendable, Hashable {
        case single
        case begin
        case middle
        case end
    }

    public var verse: Int
    public var text: String
    public var syllabic: Syllabic
    public var extend: Bool

    public init(verse: Int = 1, text: String, syllabic: Syllabic = .single, extend: Bool = false) {
        self.verse = max(1, verse)
        self.text = text
        self.syllabic = syllabic
        self.extend = extend
    }
}

/// A single melody note or rest event within a measure.
public struct NoteEvent: Codable, Sendable, Hashable {
    /// Start offset from the beginning of the measure in ticks (`480 == quarter note`).
    public var tickOffset: Int
    /// Sounding/notated duration in ticks (`480 == quarter note`).
    public var durationTicks: Int
    /// Primary melody pitch (`nil` denotes a rest).
    public var pitch: Pitch?
    /// Optional extra simultaneous pitches (for cue notes / double-stops on the melody staff).
    public var extraPitches: [Pitch]
    /// Explicit accidental to display if overridden/cautionary.
    public var accidentalDisplay: Accidental?
    public var tieStart: Bool
    public var tieStop: Bool
    public var slurStart: Bool
    public var slurStop: Bool
    public var tuplet: TupletInfo?
    public var lyrics: [LyricSyllable]
    public var articulations: [Articulation]
    public var isGrace: Bool

    public init(
        tickOffset: Int,
        durationTicks: Int,
        pitch: Pitch?,
        extraPitches: [Pitch] = [],
        accidentalDisplay: Accidental? = nil,
        tieStart: Bool = false,
        tieStop: Bool = false,
        slurStart: Bool = false,
        slurStop: Bool = false,
        tuplet: TupletInfo? = nil,
        lyrics: [LyricSyllable] = [],
        articulations: [Articulation] = [],
        isGrace: Bool = false
    ) {
        self.tickOffset = tickOffset
        self.durationTicks = durationTicks
        self.pitch = pitch
        self.extraPitches = extraPitches
        self.accidentalDisplay = accidentalDisplay
        self.tieStart = tieStart
        self.tieStop = tieStop
        self.slurStart = slurStart
        self.slurStop = slurStop
        self.tuplet = tuplet
        self.lyrics = lyrics
        self.articulations = articulations
        self.isGrace = isGrace
    }

    public var isRest: Bool {
        pitch == nil
    }

    /// 1-based quarter-note beat position inside the measure (tick 0 -> beat 1.0).
    public var beat: Double {
        1.0 + Double(tickOffset) / Double(leadSheetDivisions)
    }

    /// Duration expressed in quarter-note beats.
    public var durationBeats: Double {
        Double(durationTicks) / Double(leadSheetDivisions)
    }
}

/// Chord symbol placement inside a measure.
public struct ChordEvent: Codable, Sendable, Hashable {
    /// Start offset from the beginning of the measure in ticks (`480 == quarter note`).
    public var tickOffset: Int
    /// Parsed structured chord symbol.
    public var chord: ChordSymbol

    public init(tickOffset: Int, chord: ChordSymbol) {
        self.tickOffset = tickOffset
        self.chord = chord
    }

    public init(tickOffset: Int, symbol: String) {
        self.tickOffset = tickOffset
        self.chord = ChordParser.parse(symbol)
    }

    public var beat: Double {
        1.0 + Double(tickOffset) / Double(leadSheetDivisions)
    }
}

/// Explicit source engraving break starting at a measure (independent of musical form/sections).
public enum LayoutBreak: String, Codable, Sendable, Hashable {
    /// Measure starts a new staff line / system in the source engraving.
    case system
    /// Measure starts a new page in the source engraving.
    case page
}

/// A single measure (bar) in a lead sheet.
public struct Measure: Codable, Sendable, Hashable {
    public var number: Int
    public var isPickup: Bool
    public var clef: Clef?
    public var keySignature: KeySignature?
    public var timeSignature: TimeSignature?
    public var tempoBPM: Double?
    public var rehearsalMark: String?
    public var barlineLeft: Barline?
    public var barlineRight: Barline?
    public var ending: VoltaEnding?
    public var navigation: MeasureNavigation?
    /// Optional source engraving system/page break before this measure (used by exporters when preserving source layout).
    public var layoutBreak: LayoutBreak?
    public var chords: [ChordEvent]
    public var events: [NoteEvent]

    public init(
        number: Int,
        isPickup: Bool = false,
        clef: Clef? = nil,
        keySignature: KeySignature? = nil,
        timeSignature: TimeSignature? = nil,
        tempoBPM: Double? = nil,
        rehearsalMark: String? = nil,
        barlineLeft: Barline? = nil,
        barlineRight: Barline? = nil,
        ending: VoltaEnding? = nil,
        navigation: MeasureNavigation? = nil,
        layoutBreak: LayoutBreak? = nil,
        chords: [ChordEvent] = [],
        events: [NoteEvent] = []
    ) {
        self.number = number
        self.isPickup = isPickup
        self.clef = clef
        self.keySignature = keySignature
        self.timeSignature = timeSignature
        self.tempoBPM = tempoBPM
        self.rehearsalMark = rehearsalMark
        self.barlineLeft = barlineLeft
        self.barlineRight = barlineRight
        self.ending = ending
        self.navigation = navigation
        self.layoutBreak = layoutBreak
        self.chords = chords
        self.events = events
    }

    /// Total duration of melody events in ticks.
    public var totalEventTicks: Int {
        events.reduce(0) { $0 + ($1.isGrace ? 0 : $1.durationTicks) }
    }
}

/// Scale-invariant page geometry measured from the source engraving so MusicXML `<defaults>`
/// matches the original printable system width in staff-spaces (preventing orphan bar wraps).
public struct SourcePageLayout: Codable, Sendable, Hashable {
    public var staffHeightMM: Double
    public var pageWidthMM: Double
    public var pageHeightMM: Double
    public var horizontalMarginMM: Double

    public init(
        staffHeightMM: Double,
        pageWidthMM: Double = 210.0,
        pageHeightMM: Double = 297.0,
        horizontalMarginMM: Double = 12.0
    ) {
        self.staffHeightMM = staffHeightMM
        self.pageWidthMM = pageWidthMM
        self.pageHeightMM = pageHeightMM
        self.horizontalMarginMM = horizontalMarginMM
    }
}

/// Top-level lead sheet metadata.
public struct LeadSheetMetadata: Codable, Sendable, Hashable {
    public var title: String
    public var subtitle: String?
    public var composer: String?
    public var lyricist: String?
    public var arranger: String?
    public var tempoBPM: Double
    public var style: String?
    public var swing: Bool
    public var sourceFile: String?
    public var sourcePageCount: Int?
    public var sourceLayout: SourcePageLayout?

    public init(
        title: String = "Untitled Lead Sheet",
        subtitle: String? = nil,
        composer: String? = nil,
        lyricist: String? = nil,
        arranger: String? = nil,
        tempoBPM: Double = 120.0,
        style: String? = nil,
        swing: Bool = false,
        sourceFile: String? = nil,
        sourcePageCount: Int? = nil,
        sourceLayout: SourcePageLayout? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.composer = composer
        self.lyricist = lyricist
        self.arranger = arranger
        self.tempoBPM = tempoBPM
        self.style = style
        self.swing = swing
        self.sourceFile = sourceFile
        self.sourcePageCount = sourcePageCount
        self.sourceLayout = sourceLayout
    }
}

/// Clean, XML-free Lead Sheet Intermediate Representation (`sQorLeadSheet v1`).
public struct LeadSheet: Codable, Sendable, Hashable {
    public static let currentSchemaVersion = "sQorLeadSheet/v1"

    public var schemaVersion: String
    public var divisions: Int
    public var metadata: LeadSheetMetadata
    public var measures: [Measure]

    public init(
        metadata: LeadSheetMetadata = LeadSheetMetadata(),
        measures: [Measure] = [],
        divisions: Int = leadSheetDivisions,
        schemaVersion: String = LeadSheet.currentSchemaVersion
    ) {
        self.schemaVersion = schemaVersion
        self.divisions = divisions
        self.metadata = metadata
        self.measures = measures
    }

    /// Projects this lead sheet's measures into notation-agnostic `sQorCore.FormMeasure` nodes.
    public var formMeasures: [FormMeasure] {
        measures.enumerated().map { idx, m in
            FormMeasure(
                index: idx,
                repeatStart: m.barlineLeft?.repeatDirection == .forward,
                repeatEnd: m.barlineRight?.repeatDirection == .backward,
                repeatCount: m.barlineRight?.repeatTimes,
                voltaNumbers: m.ending?.numbers,
                voltaStart: m.ending?.startType == .start,
                voltaEnd: m.ending?.endType == .stop || m.ending?.endType == .discontinue,
                hasSegno: m.navigation?.segno ?? false,
                hasCoda: m.navigation?.coda ?? false,
                hasToCoda: m.navigation?.toCoda ?? false,
                hasFine: m.navigation?.fine ?? false,
                jump: m.navigation?.jump,
                rehearsalMark: m.rehearsalMark
            )
        }
    }

    /// Deterministically unfolds repeats, voltas, and D.C./D.S./Coda/Fine jumps via `sQorCore.SongFormEngine`.
    public func unfoldForm(options: FormOptions = FormOptions()) -> FormTimeline {
        SongFormEngine.unfold(formMeasures, options: options)
    }

    /// Built-in clean-room sample lead sheet exercising pickup bar, key signature, chords,
    /// slash chords, lyrics, ties, triplets, accidentals, rehearsal marks, and repeats.
    public static func sampleDemo() -> LeadSheet {
        let meta = LeadSheetMetadata(
            title: "Autumn Harbor",
            subtitle: "sQorLeadSheet Reference Demo",
            composer: "Clean-Room Example",
            lyricist: "Clean-Room Example",
            tempoBPM: 112,
            style: "Medium Swing",
            swing: true
        )

        // Bar 0: Pickup (anacrusis) in G major, 4/4, quarter note pickup
        let m0 = Measure(
            number: 0,
            isPickup: true,
            clef: .treble,
            keySignature: KeySignature(fifths: 1, mode: .major),
            timeSignature: .commonTime,
            tempoBPM: 112,
            events: [
                NoteEvent(
                    tickOffset: 0,
                    durationTicks: 480,
                    pitch: Pitch(step: .D, octave: 4),
                    lyrics: [LyricSyllable(text: "Down", syllabic: .single)]
                ),
            ]
        )

        // Bar 1: Gmaj7 (beat 1) -> Em7 (beat 3), dotted quarter + eighth + half tied
        let m1 = Measure(
            number: 1,
            rehearsalMark: "A",
            barlineLeft: .repeatStart,
            chords: [
                ChordEvent(tickOffset: 0, symbol: "Gmaj7"),
                ChordEvent(tickOffset: 960, symbol: "Em7"),
            ],
            events: [
                NoteEvent(
                    tickOffset: 0,
                    durationTicks: 720,
                    pitch: Pitch(step: .B, octave: 4),
                    lyrics: [LyricSyllable(text: "by", syllabic: .single)]
                ),
                NoteEvent(
                    tickOffset: 720,
                    durationTicks: 240,
                    pitch: Pitch(step: .A, octave: 4),
                    lyrics: [LyricSyllable(text: "the", syllabic: .single)]
                ),
                NoteEvent(
                    tickOffset: 960,
                    durationTicks: 960,
                    pitch: Pitch(step: .G, octave: 4),
                    tieStart: true,
                    lyrics: [LyricSyllable(text: "har", syllabic: .begin)]
                ),
            ]
        )

        // Bar 2: Am7 -> D7b9/F#, tied quarter + triplet eighths + half note
        let m2 = Measure(
            number: 2,
            chords: [
                ChordEvent(tickOffset: 0, symbol: "Am7"),
                ChordEvent(tickOffset: 960, symbol: "D7b9/F#"),
            ],
            events: [
                NoteEvent(
                    tickOffset: 0,
                    durationTicks: 480,
                    pitch: Pitch(step: .G, octave: 4),
                    tieStop: true
                ),
                NoteEvent(
                    tickOffset: 480,
                    durationTicks: 160,
                    pitch: Pitch(step: .F, alter: 1, octave: 4),
                    tuplet: TupletInfo(actualNotes: 3, normalNotes: 2, bracketStart: true),
                    lyrics: [LyricSyllable(text: "bor", syllabic: .end)]
                ),
                NoteEvent(
                    tickOffset: 640,
                    durationTicks: 160,
                    pitch: Pitch(step: .G, octave: 4),
                    tuplet: TupletInfo(actualNotes: 3, normalNotes: 2),
                    lyrics: [LyricSyllable(text: "lights", syllabic: .single)]
                ),
                NoteEvent(
                    tickOffset: 800,
                    durationTicks: 160,
                    pitch: Pitch(step: .A, octave: 4),
                    tuplet: TupletInfo(actualNotes: 3, normalNotes: 2, bracketStop: true),
                    lyrics: [LyricSyllable(text: "at", syllabic: .single)]
                ),
                NoteEvent(
                    tickOffset: 960,
                    durationTicks: 960,
                    pitch: Pitch(step: .E, alter: -1, octave: 5),
                    accidentalDisplay: .flat,
                    lyrics: [LyricSyllable(text: "night", syllabic: .single)]
                ),
            ]
        )

        // Bar 3: 1st ending -> repeat back
        let m3 = Measure(
            number: 3,
            barlineRight: .repeatEnd,
            ending: VoltaEnding(numbers: [1], startType: .start, endType: .stop),
            chords: [
                ChordEvent(tickOffset: 0, symbol: "Bm7b5"),
                ChordEvent(tickOffset: 960, symbol: "E7alt"),
            ],
            events: [
                NoteEvent(
                    tickOffset: 0,
                    durationTicks: 960,
                    pitch: Pitch(step: .D, octave: 5),
                    lyrics: [LyricSyllable(text: "wait", syllabic: .single)]
                ),
                NoteEvent(
                    tickOffset: 960,
                    durationTicks: 480,
                    pitch: nil // quarter rest
                ),
                NoteEvent(
                    tickOffset: 1440,
                    durationTicks: 480,
                    pitch: Pitch(step: .D, octave: 4),
                    lyrics: [LyricSyllable(text: "Down", syllabic: .single)]
                ),
            ]
        )

        // Bar 4: 2nd ending -> final bar
        let m4 = Measure(
            number: 4,
            barlineRight: .finalBar,
            ending: VoltaEnding(numbers: [2], startType: .start, endType: .discontinue),
            chords: [
                ChordEvent(tickOffset: 0, symbol: "G6/9"),
            ],
            events: [
                NoteEvent(
                    tickOffset: 0,
                    durationTicks: 1920,
                    pitch: Pitch(step: .G, octave: 4),
                    lyrics: [LyricSyllable(text: "home.", syllabic: .single)],
                    articulations: [.fermata]
                ),
            ]
        )

        return LeadSheet(metadata: meta, measures: [m0, m1, m2, m3, m4])
    }
}
