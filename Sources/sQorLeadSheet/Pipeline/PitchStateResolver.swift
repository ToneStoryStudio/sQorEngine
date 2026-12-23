import Foundation

/// Detected notehead input fed into `PitchStateResolver`.
public struct DetectedNotehead: Sendable, Hashable {
    /// Vertical center of the notehead in pixels inside a normalized bar crop
    /// (`320×1280`, where `1.0 staffSpace = 20px` and `y` increases downward).
    public var centerY: Double
    /// Optional explicit accidental detected immediately to the left of the notehead.
    public var explicitAccidental: Accidental?
    /// Whether this notehead is the arrival/continuation of a tie from the previous note.
    public var isTieContinuation: Bool
    /// Whether this notehead initiates a tie to the following note.
    public var startsTie: Bool

    public init(
        centerY: Double,
        explicitAccidental: Accidental? = nil,
        isTieContinuation: Bool = false,
        startsTie: Bool = false
    ) {
        self.centerY = centerY
        self.explicitAccidental = explicitAccidental
        self.isTieContinuation = isTieContinuation
        self.startsTie = startsTie
    }
}

/// Stateful pitch resolver turning normalized vertical pixel positions (`dy / 10px`)
/// into exact spelled `Pitch` values using clef, key signature, bar accidentals, and ties.
public struct PitchStateResolver: Sendable {
    /// Normalized vertical distance between two adjacent staff lines (`1.0 staffSpace = 20px`).
    public static let staffSpacePx: Double = 20.0
    /// Half a staff space = one diatonic step (`10px`).
    public static let diatonicStepPx: Double = 10.0

    public var clef: Clef
    public var keySignature: KeySignature
    /// Y-coordinate (in normalized crop pixels) of the middle (3rd) staff line.
    public var middleLineY: Double

    /// Measure-local accidentals keyed by `diatonicIndex`, cleared on `resetMeasure()`.
    private var barAccidentals: [Int: Int] = [:]
    /// Active tied alterations keyed by `diatonicIndex`, preserved across barlines until consumed.
    private var activeTies: [Int: Int] = [:]

    public init(
        clef: Clef = .treble,
        keySignature: KeySignature = .cMajor,
        middleLineY: Double = 160.0
    ) {
        self.clef = clef
        self.keySignature = keySignature
        self.middleLineY = middleLineY
    }

    /// Resets measure-scoped accidental state at a barline while preserving active ties.
    public mutating func resetMeasure() {
        barAccidentals.removeAll()
    }

    /// Updates clef mid-piece (e.g., clef change).
    public mutating func setClef(_ newClef: Clef) {
        self.clef = newClef
    }

    /// Updates key signature mid-piece and resets bar accidentals.
    public mutating func setKeySignature(_ newKey: KeySignature) {
        self.keySignature = newKey
        barAccidentals.removeAll()
    }

    /// Resolves a detected notehead into a spelled `Pitch` and optional explicit accidental.
    public mutating func resolve(_ notehead: DetectedNotehead) -> (pitch: Pitch, accidentalDisplay: Accidental?) {
        // Image Y increases downward; higher pitch = smaller Y -> positive dy.
        let dy = middleLineY - notehead.centerY
        let diatonicStepsFromMiddle = Int((dy / Self.diatonicStepPx).rounded())
        let diatonicIndex = clef.middleLineDiatonicIndex + diatonicStepsFromMiddle

        let base = Pitch(diatonicIndex: diatonicIndex, alter: 0)
        let alter: Int
        var displayAccidental: Accidental? = nil

        if notehead.isTieContinuation, let tiedAlter = activeTies.removeValue(forKey: diatonicIndex) {
            // Tie carries the prior sounding alteration across barlines without altering
            // subsequent untied notes on the same diatonic step in the new measure.
            alter = tiedAlter
            if let explicit = notehead.explicitAccidental {
                displayAccidental = explicit
            }
        } else if let explicit = notehead.explicitAccidental {
            alter = explicit.alter
            barAccidentals[diatonicIndex] = alter
            displayAccidental = explicit
        } else if let active = barAccidentals[diatonicIndex] {
            alter = active
        } else {
            alter = keySignature.alteration(for: base.step)
        }

        if notehead.startsTie {
            activeTies[diatonicIndex] = alter
        }

        let pitch = Pitch(step: base.step, alter: alter, octave: base.octave)
        return (pitch, displayAccidental)
    }
}
