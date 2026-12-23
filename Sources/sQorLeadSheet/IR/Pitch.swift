import Foundation

/// Diatonic pitch class step (C = 0 through B = 6).
public enum PitchStep: Int, CaseIterable, Codable, Sendable, Hashable {
    case C = 0
    case D = 1
    case E = 2
    case F = 3
    case G = 4
    case A = 5
    case B = 6

    /// Natural semitone offset within an octave (C = 0 ... B = 11).
    public var naturalSemitone: Int {
        switch self {
        case .C: return 0
        case .D: return 2
        case .E: return 4
        case .F: return 5
        case .G: return 7
        case .A: return 9
        case .B: return 11
        }
    }

    public var letter: String {
        switch self {
        case .C: return "C"
        case .D: return "D"
        case .E: return "E"
        case .F: return "F"
        case .G: return "G"
        case .A: return "A"
        case .B: return "B"
        }
    }

    public init?(letter: Character) {
        switch letter.uppercased() {
        case "C": self = .C
        case "D": self = .D
        case "E": self = .E
        case "F": self = .F
        case "G": self = .G
        case "A": self = .A
        case "B": self = .B
        default: return nil
        }
    }
}

/// Written accidental symbol.
public enum Accidental: String, CaseIterable, Codable, Sendable, Hashable {
    case doubleFlat = "double-flat"
    case flat = "flat"
    case natural = "natural"
    case sharp = "sharp"
    case doubleSharp = "double-sharp"

    public var alter: Int {
        switch self {
        case .doubleFlat: return -2
        case .flat: return -1
        case .natural: return 0
        case .sharp: return 1
        case .doubleSharp: return 2
        }
    }

    public var symbol: String {
        switch self {
        case .doubleFlat: return "bb"
        case .flat: return "b"
        case .natural: return ""
        case .sharp: return "#"
        case .doubleSharp: return "##"
        }
    }

    public init?(alter: Int) {
        switch alter {
        case -2: self = .doubleFlat
        case -1: self = .flat
        case 0: self = .natural
        case 1: self = .sharp
        case 2: self = .doubleSharp
        default: return nil
        }
    }
}

/// Scientific pitch with explicit enharmonic spelling (`step` + `alter` + `octave`).
public struct Pitch: Codable, Sendable, Hashable {
    public var step: PitchStep
    /// Chromatic alteration in semitones: -2 (bb), -1 (b), 0 (natural), +1 (#), +2 (##).
    public var alter: Int
    /// Scientific pitch notation octave (C4 = middle C = MIDI 60).
    public var octave: Int

    public init(step: PitchStep, alter: Int = 0, octave: Int) {
        self.step = step
        self.alter = alter
        self.octave = octave
    }

    /// MIDI note number (0...127, where C4 = 60).
    public var midiNote: Int {
        (octave + 1) * 12 + step.naturalSemitone + alter
    }

    /// Continuous diatonic index (C0 = 0, D0 = 1, ..., C4 = 28).
    public var diatonicIndex: Int {
        octave * 7 + step.rawValue
    }

    /// Human-readable pitch name (e.g., "C4", "F#4", "Bb3").
    public var name: String {
        let acc: String
        switch alter {
        case -2: acc = "bb"
        case -1: acc = "b"
        case 0: acc = ""
        case 1: acc = "#"
        case 2: acc = "##"
        default:
            acc = alter > 0 ? String(repeating: "#", count: alter) : String(repeating: "b", count: -alter)
        }
        return "\(step.letter)\(acc)\(octave)"
    }

    /// Creates a pitch from a continuous diatonic index and chromatic alteration.
    public init(diatonicIndex: Int, alter: Int = 0) {
        let octave = Int(floor(Double(diatonicIndex) / 7.0))
        let stepRaw = ((diatonicIndex % 7) + 7) % 7
        self.step = PitchStep(rawValue: stepRaw)!
        self.alter = alter
        self.octave = octave
    }

    /// Creates a pitch from a MIDI note number using sharp or flat enharmonic preference.
    public init(midiNote: Int, preferFlats: Bool = false) {
        let clamped = max(0, min(127, midiNote))
        let octave = (clamped / 12) - 1
        let pc = ((clamped % 12) + 12) % 12
        let tableSharp: [(PitchStep, Int)] = [
            (.C, 0), (.C, 1), (.D, 0), (.D, 1), (.E, 0), (.F, 0),
            (.F, 1), (.G, 0), (.G, 1), (.A, 0), (.A, 1), (.B, 0),
        ]
        let tableFlat: [(PitchStep, Int)] = [
            (.C, 0), (.D, -1), (.D, 0), (.E, -1), (.E, 0), (.F, 0),
            (.G, -1), (.G, 0), (.A, -1), (.A, 0), (.B, -1), (.B, 0),
        ]
        let pair = preferFlats ? tableFlat[pc] : tableSharp[pc]
        self.step = pair.0
        self.alter = pair.1
        self.octave = octave
    }

    /// Parses pitch strings such as "C4", "F#5", "Bb3", "Ebb4", "G##3".
    public static func parse(_ raw: String) -> Pitch? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, let step = PitchStep(letter: first) else {
            return nil
        }
        var idx = trimmed.index(after: trimmed.startIndex)
        var alter = 0
        while idx < trimmed.endIndex {
            let ch = trimmed[idx]
            if ch == "#" || ch == "♯" {
                alter += 1
            } else if ch == "b" || ch == "♭" {
                alter -= 1
            } else if ch == "♮" {
                alter = 0
            } else {
                break
            }
            idx = trimmed.index(after: idx)
        }
        guard let octave = Int(trimmed[idx...]) else {
            return nil
        }
        return Pitch(step: step, alter: alter, octave: octave)
    }
}
