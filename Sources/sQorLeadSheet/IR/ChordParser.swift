import Foundation

/// High-level chord quality categories mapped cleanly to MusicXML `<kind>` and MIDI voicings.
public enum ChordQuality: String, CaseIterable, Codable, Sendable, Hashable {
    case major
    case minor
    case dominant
    case majorSeventh = "major-seventh"
    case minorSeventh = "minor-seventh"
    case halfDiminished = "half-diminished"
    case diminished
    case diminishedSeventh = "diminished-seventh"
    case augmented
    case augmentedSeventh = "augmented-seventh"
    case minorMajorSeventh = "major-minor"
    case sixth = "major-sixth"
    case minorSixth = "minor-sixth"
    case dominantNinth = "dominant-ninth"
    case majorNinth = "major-ninth"
    case minorNinth = "minor-ninth"
    case dominantEleventh = "dominant-11th"
    case dominantThirteenth = "dominant-13th"
    case suspendedSecond = "suspended-second"
    case suspendedFourth = "suspended-fourth"
    case power
    case none
}

/// Degree modification on a chord (e.g., b9, #11, add9, no3).
public struct ChordDegree: Codable, Sendable, Hashable {
    public enum ModificationType: String, Codable, Sendable, Hashable {
        case add
        case alter
        case subtract
    }

    public var value: Int
    public var alter: Int
    public var type: ModificationType

    public init(value: Int, alter: Int = 0, type: ModificationType = .add) {
        self.value = value
        self.alter = alter
        self.type = type
    }
}

/// Structured chord symbol representation with lossless display suffix & slash bass.
public struct ChordSymbol: Codable, Sendable, Hashable {
    /// Display string such as "Cmaj7", "D7b9/F#", "Bm7b5", "N.C.".
    public var symbol: String
    /// Root pitch step (`nil` for "N.C.").
    public var rootStep: PitchStep?
    /// Root alteration (-2...2).
    public var rootAlter: Int
    /// Suffix text after the root (and before any slash bass), e.g., "maj7", "m7b5", "7b9".
    public var qualityText: String
    /// Parsed structural chord quality.
    public var quality: ChordQuality
    /// Parsed chord extensions / alterations.
    public var degrees: [ChordDegree]
    /// Optional slash-chord bass pitch step.
    public var bassStep: PitchStep?
    /// Optional slash-chord bass alteration (-2...2).
    public var bassAlter: Int

    public init(
        symbol: String,
        rootStep: PitchStep?,
        rootAlter: Int = 0,
        qualityText: String = "",
        quality: ChordQuality = .major,
        degrees: [ChordDegree] = [],
        bassStep: PitchStep? = nil,
        bassAlter: Int = 0
    ) {
        self.symbol = symbol
        self.rootStep = rootStep
        self.rootAlter = rootAlter
        self.qualityText = qualityText
        self.quality = quality
        self.degrees = degrees
        self.bassStep = bassStep
        self.bassAlter = bassAlter
    }

    public var isNoChord: Bool {
        rootStep == nil || quality == .none
    }

    /// Formats a step + alter as e.g. "C", "F#", "Bb".
    public static func formatPitchClass(step: PitchStep, alter: Int) -> String {
        switch alter {
        case -2: return "\(step.letter)bb"
        case -1: return "\(step.letter)b"
        case 0: return step.letter
        case 1: return "\(step.letter)#"
        case 2: return "\(step.letter)##"
        default: return step.letter
        }
    }

    /// Rebuilds canonical `symbol` string from `rootStep`, `rootAlter`, `qualityText`, `bassStep`, `bassAlter`.
    public var formattedSymbol: String {
        guard let root = rootStep else { return "N.C." }
        var out = Self.formatPitchClass(step: root, alter: rootAlter) + qualityText
        if let bass = bassStep {
            out += "/" + Self.formatPitchClass(step: bass, alter: bassAlter)
        }
        return out
    }

    /// Interval semitones above the root for simple MIDI playback voicings.
    public var voicingIntervals: [Int] {
        guard !isNoChord else { return [] }
        var intervals: [Int]
        switch quality {
        case .major: intervals = [0, 4, 7]
        case .minor: intervals = [0, 3, 7]
        case .dominant: intervals = [0, 4, 7, 10]
        case .majorSeventh: intervals = [0, 4, 7, 11]
        case .minorSeventh: intervals = [0, 3, 7, 10]
        case .halfDiminished: intervals = [0, 3, 6, 10]
        case .diminished: intervals = [0, 3, 6]
        case .diminishedSeventh: intervals = [0, 3, 6, 9]
        case .augmented: intervals = [0, 4, 8]
        case .augmentedSeventh: intervals = [0, 4, 8, 10]
        case .minorMajorSeventh: intervals = [0, 3, 7, 11]
        case .sixth: intervals = [0, 4, 7, 9]
        case .minorSixth: intervals = [0, 3, 7, 9]
        case .dominantNinth: intervals = [0, 4, 7, 10, 14]
        case .majorNinth: intervals = [0, 4, 7, 11, 14]
        case .minorNinth: intervals = [0, 3, 7, 10, 14]
        case .dominantEleventh: intervals = [0, 4, 7, 10, 14, 17]
        case .dominantThirteenth: intervals = [0, 4, 7, 10, 14, 21]
        case .suspendedSecond: intervals = [0, 2, 7]
        case .suspendedFourth: intervals = [0, 5, 7]
        case .power: intervals = [0, 7]
        case .none: intervals = []
        }

        for deg in degrees {
            let base: Int
            switch deg.value {
            case 2: base = 2
            case 4: base = 5
            case 5: base = 7
            case 6: base = 9
            case 9: base = 14
            case 11: base = 17
            case 13: base = 21
            default: continue
            }
            let semi = base + deg.alter
            switch deg.type {
            case .add:
                if !intervals.contains(semi) { intervals.append(semi) }
            case .alter:
                intervals.removeAll { $0 == base }
                if !intervals.contains(semi) { intervals.append(semi) }
            case .subtract:
                intervals.removeAll { $0 == base }
            }
        }
        return intervals.sorted()
    }
}

/// Clean chord-symbol parser handling standard jazz, pop, and Real Book notation.
public enum ChordParser {
    public static func parse(_ raw: String) -> ChordSymbol {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "♯", with: "#")
            .replacingOccurrences(of: "♭", with: "b")
            .replacingOccurrences(of: "Δ", with: "maj")
            .replacingOccurrences(of: "△", with: "maj")
            .replacingOccurrences(of: "ø", with: "m7b5")
            .replacingOccurrences(of: "°", with: "dim")
            .replacingOccurrences(of: "º", with: "dim")

        let upper = trimmed.uppercased()
        if trimmed.isEmpty || upper == "N.C." || upper == "NC" || upper == "NO CHORD" {
            return ChordSymbol(symbol: "N.C.", rootStep: nil, rootAlter: 0, qualityText: "", quality: .none)
        }

        // Split slash bass if the token after '/' is a valid pitch class (not e.g. "6/9").
        var mainPart = trimmed
        var bassStep: PitchStep?
        var bassAlter = 0
        if let slashIdx = trimmed.lastIndex(of: "/") {
            let afterSlash = String(trimmed[trimmed.index(after: slashIdx)...])
            if let parsedBass = parsePitchClassExact(afterSlash) {
                bassStep = parsedBass.step
                bassAlter = parsedBass.alter
                mainPart = String(trimmed[..<slashIdx])
            }
        }

        guard let (rootStep, rootAlter, suffix) = parseLeadingPitchClass(mainPart) else {
            return ChordSymbol(symbol: trimmed, rootStep: nil, rootAlter: 0, qualityText: trimmed, quality: .none)
        }

        let (quality, degrees) = parseQualityAndDegrees(suffix)
        return ChordSymbol(
            symbol: raw.trimmingCharacters(in: .whitespacesAndNewlines),
            rootStep: rootStep,
            rootAlter: rootAlter,
            qualityText: suffix,
            quality: quality,
            degrees: degrees,
            bassStep: bassStep,
            bassAlter: bassAlter
        )
    }

    private static func parseLeadingPitchClass(_ text: String) -> (PitchStep, Int, String)? {
        guard let first = text.first, let step = PitchStep(letter: first) else {
            return nil
        }
        var idx = text.index(after: text.startIndex)
        var alter = 0
        while idx < text.endIndex && abs(alter) < 2 {
            let ch = text[idx]
            if ch == "#" {
                alter += 1
                idx = text.index(after: idx)
            } else if ch == "b" {
                alter -= 1
                idx = text.index(after: idx)
            } else {
                break
            }
        }
        return (step, alter, String(text[idx...]))
    }

    private static func parsePitchClassExact(_ text: String) -> (step: PitchStep, alter: Int)? {
        guard let (step, alter, rest) = parseLeadingPitchClass(text), rest.isEmpty else {
            return nil
        }
        return (step, alter)
    }

    private static func parseQualityAndDegrees(_ rawSuffix: String) -> (ChordQuality, [ChordDegree]) {
        let s = rawSuffix
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
        if s.isEmpty { return (.major, []) }

        var degrees: [ChordDegree] = []

        // Parse explicit degree alterations / additions cleanly
        if s.contains("b5") && !(s.hasPrefix("m7b5") || s.hasPrefix("min7b5") || s.hasPrefix("-7b5")) {
            degrees.append(ChordDegree(value: 5, alter: -1, type: .alter))
        }
        if s.contains("#5") {
            degrees.append(ChordDegree(value: 5, alter: 1, type: .alter))
        }
        if s.contains("b9") {
            degrees.append(ChordDegree(value: 9, alter: -1, type: .add))
        }
        if s.contains("#9") {
            degrees.append(ChordDegree(value: 9, alter: 1, type: .add))
        }
        if s.contains("#11") {
            degrees.append(ChordDegree(value: 11, alter: 1, type: .add))
        }
        if s.contains("b13") {
            degrees.append(ChordDegree(value: 13, alter: -1, type: .add))
        }
        if s.contains("add9") || s.contains("6/9") {
            degrees.append(ChordDegree(value: 9, alter: 0, type: .add))
        }
        if s.contains("alt") {
            degrees.append(ChordDegree(value: 9, alter: -1, type: .add))
            degrees.append(ChordDegree(value: 5, alter: 1, type: .alter))
        }

        // Order matters: most specific prefixes first.
        if s.hasPrefix("m7b5") || s.hasPrefix("min7b5") || s.hasPrefix("mi7b5") || s.hasPrefix("-7b5") {
            return (.halfDiminished, degrees)
        }
        if s.hasPrefix("mMaj7") || s.hasPrefix("mmaj7") || s.hasPrefix("minMaj7") || s.hasPrefix("miMaj7") || s.hasPrefix("-maj7") {
            return (.minorMajorSeventh, degrees)
        }
        if s.hasPrefix("dim7") || s.hasPrefix("o7") || s.hasPrefix("07") {
            return (.diminishedSeventh, degrees)
        }
        if s.hasPrefix("dim") || s == "o" {
            return (.diminished, degrees)
        }
        if s.hasPrefix("aug7") || s.hasPrefix("+7") {
            return (.augmentedSeventh, degrees)
        }
        if s.hasPrefix("aug") || s.hasPrefix("+") {
            return (.augmented, degrees)
        }
        if s.hasPrefix("maj9") || s.hasPrefix("ma9") || s.hasPrefix("M9") {
            return (.majorNinth, degrees)
        }
        if s.hasPrefix("maj7") || s.hasPrefix("ma7") || s.hasPrefix("M7") || s == "maj" || s == "ma" {
            return (.majorSeventh, degrees)
        }
        if s.hasPrefix("m9") || s.hasPrefix("min9") || s.hasPrefix("mi9") || s.hasPrefix("-9") {
            return (.minorNinth, degrees)
        }
        if s.hasPrefix("m7") || s.hasPrefix("min7") || s.hasPrefix("mi7") || s.hasPrefix("-7") {
            return (.minorSeventh, degrees)
        }
        if s.hasPrefix("m6") || s.hasPrefix("min6") || s.hasPrefix("mi6") || s.hasPrefix("-6") {
            return (.minorSixth, degrees)
        }
        if (s.hasPrefix("m") && !s.hasPrefix("maj") && !s.hasPrefix("ma")) || s.hasPrefix("min") || s.hasPrefix("mi") || s.hasPrefix("-") {
            return (.minor, degrees)
        }
        if s.hasPrefix("sus2") {
            return (.suspendedSecond, degrees)
        }
        if s.hasPrefix("sus4") || s.hasPrefix("sus") {
            return (.suspendedFourth, degrees)
        }
        if s.hasPrefix("6") {
            return (.sixth, degrees)
        }
        if s.hasPrefix("13") {
            return (.dominantThirteenth, degrees)
        }
        if s.hasPrefix("11") {
            return (.dominantEleventh, degrees)
        }
        if s.hasPrefix("9") {
            return (.dominantNinth, degrees)
        }
        if s.hasPrefix("7") {
            return (.dominant, degrees)
        }
        if s == "5" {
            return (.power, degrees)
        }

        return (.major, degrees)
    }
}
