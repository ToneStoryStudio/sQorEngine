import Foundation

/// Structured musical roadmap directive parsed from above-staff OCR text (`InterStaffTextBands`).
/// Notation-agnostic roadmap text parser (`D.S. al Coda`, `D.C. al Fine`, `To Coda`, `Fine`, `Play 4x`, voltas).
public enum RoadmapToken: Codable, Sendable, Hashable {
    case jump(FormJump)
    case segno
    case coda
    case toCoda
    case fine
    case repeatCount(Int)          // 2...16 (e.g. "Play 4x", "Repeat 3x", "x4")
    case voltaNumbers([Int])       // e.g. [1], [2], [1, 2, 3], [4]
}

/// Clean-room parser for Western music notation roadmap & repeat directives from Vision OCR strings.
public enum RoadmapTextParser {
    /// Parses one OCR text line into zero or more structured `RoadmapToken` directives.
    ///
    /// - Parameters:
    ///   - rawText: Above-staff OCR string (e.g. `"D.S. al Coda"`, `"Play 4x"`, `"1.-3."`, `"To Coda 𝄌"`).
    ///   - allowBareVoltaDigit: When `true` (e.g. text located strictly inside a detected `volta_bracket`),
    ///     accepts an unadorned single digit `"1"`..`"8"` as `.voltaNumbers([n])`. Default `false` so
    ///     bare bar numbers or multi-measure rest counts (`"4"`, `"8"`) never false-trigger.
    public static func parse(
        _ rawText: String,
        allowBareVoltaDigit: Bool = false
    ) -> [RoadmapToken] {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Normalize typographic dashes, multiplication signs, and whitespace
        let normalized = trimmed
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "×", with: "x")
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var tokens: [RoadmapToken] = []

        // 1. D.S. / Dal Segno / D.C. / Da Capo jumps (most specific first)
        if let jump = parseJump(normalized) {
            tokens.append(.jump(jump))
        }

        // 2. To Coda / Al Coda / Coda heading / Segno heading / Fine
        if tokens.isEmpty {
            if isToCoda(normalized) {
                tokens.append(.toCoda)
            } else if isStandaloneCoda(normalized) {
                tokens.append(.coda)
            } else if isStandaloneSegno(normalized) {
                tokens.append(.segno)
            } else if isStandaloneFine(normalized) {
                tokens.append(.fine)
            }
        } else {
            // Handle rare combined line like "D.S. al Coda (Play 2x)" -> still extract repeatCount below
        }

        // 3. Repeat counts ("Play 4x", "Repeat 3x", "4x", "x4", "4 times")
        if let count = parseRepeatCount(normalized) {
            tokens.append(.repeatCount(count))
        }

        // 4. Volta numbers ("1.", "2.", "1. 2.", "1-3.", "1.-3.", "1, 2", "1.–2.")
        if tokens.isEmpty, let voltaNums = parseVoltaNumbers(normalized, allowBareDigit: allowBareVoltaDigit) {
            tokens.append(.voltaNumbers(voltaNums))
        }

        return tokens
    }

    /// Convenience helper returning the primary parsed `RoadmapToken`, if any.
    public static func parseFirst(
        _ rawText: String,
        allowBareVoltaDigit: Bool = false
    ) -> RoadmapToken? {
        parse(rawText, allowBareVoltaDigit: allowBareVoltaDigit).first
    }

    /// Splits a leading glued volta prefix from a chord/label string (e.g. `"1D"` -> `([1], "D")`,
    /// `"2. Am7"` -> `([2], "Am7")`, `"1.-3. G"` -> `([1, 2, 3], "G")`) when OCR merges a volta numeral
    /// with the adjacent chord symbol.
    public static func extractLeadingVoltaPrefix(from rawText: String) -> (voltaNumbers: [Int], remainder: String)? {
        let trimmed = rawText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
        guard trimmed.count >= 2 else { return nil }

        // Pattern A: explicit punctuation/range prefix followed by whitespace and remainder:
        // e.g. "1. D", "2. Am7", "1.-3. G7", "1, 2. Cmaj7"
        if let regex = try? NSRegularExpression(pattern: #"^([1-8](?:\s*[\.,\-]+\s*[1-8])*\.?)\s+(.+)$"#),
           let match = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)),
           match.numberOfRanges == 3
        {
            let ns = trimmed as NSString
            let prefix = ns.substring(with: match.range(at: 1))
            let rest = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty,
               prefix.contains(".") || prefix.contains("-") || prefix.contains(","),
               let nums = parseVoltaNumbers(prefix, allowBareDigit: false)
            {
                return (nums, rest)
            }
        }

        // Pattern B: single glued digit immediately before an uppercase chord root letter A..G:
        // e.g. "1D", "2Dm7", "1G/B", "2A7" (never matches "12th" or "1st" since next char must be uppercase A-G)
        let chars = Array(trimmed)
        if let firstDigit = Int(String(chars[0])), (1...4).contains(firstDigit) {
            var idx = 1
            if idx < chars.count && chars[idx] == "." {
                idx += 1
            }
            if idx < chars.count && "ABCDEFG".contains(chars[idx]) {
                let remainder = String(chars[idx...])
                return ([firstDigit], remainder)
            }
        }

        return nil
    }

    // MARK: - Internal Matchers

    private static func parseJump(_ text: String) -> FormJump? {
        let lower = text.lowercased()

        // Strip trailing punctuation like "." or ":"
        let clean = lower.trimmingCharacters(in: CharacterSet(charactersIn: " .,:;()[]"))

        // Recognize coda-target endings including Unicode coda glyph, OCR lookalikes (Ø, ⊕, 𝄌, ©),
        // and right-page-edge clipped stems ("D.S. al Cod", "D.S. al Fi").
        let codaTargetPattern = #"(?:al\s+(?:la\s+)?(?:coda?|𝄌|ø|⊕|©|@|o|q)|to\s+(?:coda?|𝄌|ø|⊕))(?:\b|$)"#
        let fineTargetPattern = #"al\s+fi(?:ne?)?(?:\b|$)"#

        let dsPrefix = #"^(?:d\s*\.?\s*s\s*\.?|dal\s+segno|𝄋)"#
        let dcPrefix = #"^(?:d\s*\.?\s*c\s*\.?|da\s+capo)"#

        if clean.range(of: dsPrefix + #"\s+"# + codaTargetPattern, options: .regularExpression) != nil
            || clean.range(of: #"^d\s*\.\s*s\s*\.?\s*al\s*coda\b"#, options: .regularExpression) != nil
        {
            return .dalSegnoAlCoda
        }
        if clean.range(of: dsPrefix + #"\s+"# + fineTargetPattern, options: .regularExpression) != nil
            || clean.range(of: #"^d\s*\.\s*s\s*\.?\s*al\s*fine\b"#, options: .regularExpression) != nil
        {
            return .dalSegnoAlFine
        }
        if clean.range(of: #"^(?:d\s*\.\s*s\.?|d\.s|ds\.?|dal\s+segno)$"#, options: .regularExpression) != nil {
            // Avoid matching bare "ds" unless punctuated or explicit "D.S." / "DS" uppercase
            if clean == "ds" && text != "DS" {
                return nil
            }
            return .dalSegno
        }

        if clean.range(of: dcPrefix + #"\s+"# + codaTargetPattern, options: .regularExpression) != nil
            || clean.range(of: #"^d\s*\.\s*c\s*\.?\s*al\s*coda\b"#, options: .regularExpression) != nil
        {
            return .daCapoAlCoda
        }
        if clean.range(of: dcPrefix + #"\s+"# + fineTargetPattern, options: .regularExpression) != nil
            || clean.range(of: #"^d\s*\.\s*c\s*\.?\s*al\s*fine\b"#, options: .regularExpression) != nil
        {
            return .daCapoAlFine
        }
        if clean.range(of: #"^(?:d\s*\.\s*c\.?|d\.c|dc\.?|da\s+capo)$"#, options: .regularExpression) != nil {
            if clean == "dc" && text != "DC" {
                return nil
            }
            return .daCapo
        }

        return nil
    }

    private static func isToCoda(_ text: String) -> Bool {
        let lower = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,:;()[]"))
        // "To Coda", "To Cod" (right-edge clip), "To Coda 𝄌", "To Coda <sym>coda</sym>", "Al Coda", "Ø Coda", "⊕ Coda"
        if lower.range(of: #"^(?:[ø⊕𝄌©]\s*)?(?:to|al)\s+(?:la\s+)?(?:coda?|𝄌|ø|⊕|©)(?:\b|$|\s)"#, options: .regularExpression) != nil {
            return true
        }
        if lower.range(of: #"^(?:ø|⊕)\s*\+?\s*coda\b"#, options: .regularExpression) != nil {
            return true
        }
        if lower.range(of: #"^coda\s*(?:ø|⊕)$"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private static func isStandaloneCoda(_ text: String) -> Bool {
        let lower = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,:;()[]"))
        return lower == "coda" || lower == "𝄌" || lower == "𝄌 coda" || lower == "coda 𝄌"
    }

    private static func isStandaloneSegno(_ text: String) -> Bool {
        let lower = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,:;()[]"))
        // Vision OCR frequently reads engraved Segno glyphs (`𝄋`) as standalone `$` or `§`
        return lower == "segno" || lower == "𝄋" || lower == "𝄋 segno" || lower == "$" || lower == "§"
    }

    private static func isStandaloneFine(_ text: String) -> Bool {
        let lower = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,:;()[]"))
        return lower == "fine"
    }

    private static func parseRepeatCount(_ text: String) -> Int? {
        let lower = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,:;()[]"))

        // Patterns:
        // "play 4x", "repeat 3x", "play 4 times", "repeat 3 times", "4 times", "4x", "x4"
        let patterns = [
            #"^(?:(?:play|repeat|rep\.?|loop)\s+)?(\d{1,2})\s*x$"#,
            #"^(?:(?:play|repeat|rep\.?|loop)\s+)?x\s*(\d{1,2})$"#,
            #"^(?:(?:play|repeat|rep\.?|loop)\s+)?(\d{1,2})\s+times?$"#,
            #"\(\s*(?:(?:play|repeat)\s+)?(\d{1,2})\s*x\s*\)"#,
        ]

        for pat in patterns {
            guard let regex = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) else { continue }
            let ns = lower as NSString
            if let match = regex.firstMatch(in: lower, range: NSRange(location: 0, length: ns.length)),
               match.numberOfRanges >= 2
            {
                let numStr = ns.substring(with: match.range(at: 1))
                if let n = Int(numStr), (2...16).contains(n) {
                    return n
                }
            }
        }
        return nil
    }

    private static func parseVoltaNumbers(_ text: String, allowBareDigit: Bool) -> [Int]? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 20 else { return nil }
        // Never match time signatures or fractions ("3/4", "6/8") or chords
        if cleaned.contains("/") || cleaned.contains(":") { return nil }

        // Only allow digits, dots, commas, hyphens, closing parens, and spaces
        let allowed = CharacterSet(charactersIn: "0123456789.,- )")
        guard cleaned.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return nil
        }

        // Single bare digit without punctuation: only allowed when caller explicitly requests it (e.g. inside volta_bracket)
        if cleaned.allSatisfy(\.isNumber) {
            guard allowBareDigit, let n = Int(cleaned), (1...8).contains(n) else {
                return nil
            }
            return [n]
        }

        // Must contain at least one digit
        guard cleaned.contains(where: \.isNumber) else { return nil }

        // Handle range expressions like "1-3.", "1.-3.", "1. - 3.", "1-2"
        // Also handle comma/space/dot lists like "1.", "2.", "1. 2.", "1, 2", "1,2,3.", "1., 2., 3."
        // Split by commas first, or spaces when not adjacent to '-'
        let compactDashes = cleaned
            .replacingOccurrences(of: #"\s*\.\s*-\s*"#, with: "-", options: .regularExpression)
            .replacingOccurrences(of: #"\s*-\s*"#, with: "-", options: .regularExpression)
            .replacingOccurrences(of: #"\)"#, with: ".", options: .regularExpression)

        // Split into chunks separated by comma or whitespace
        let rawChunks = compactDashes
            .split(whereSeparator: { $0 == "," || $0 == " " })
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty }

        guard !rawChunks.isEmpty else { return nil }

        var result: [Int] = []
        for chunk in rawChunks {
            if chunk.contains("-") {
                let bounds = chunk.split(separator: "-", omittingEmptySubsequences: false)
                guard bounds.count == 2,
                      let lo = Int(bounds[0].trimmingCharacters(in: CharacterSet(charactersIn: "."))),
                      let hi = Int(bounds[1].trimmingCharacters(in: CharacterSet(charactersIn: "."))),
                      (1...8).contains(lo),
                      (1...8).contains(hi),
                      lo < hi
                else {
                    return nil
                }
                for v in lo...hi {
                    result.append(v)
                }
            } else {
                // Handle dot-joined digits without spaces like "1.2." or single "1"
                let subParts = chunk.split(separator: ".").map(String.init)
                guard !subParts.isEmpty else { return nil }
                for sp in subParts {
                    guard let v = Int(sp), (1...8).contains(v) else { return nil }
                    result.append(v)
                }
            }
        }

        let uniqueSorted = Array(Set(result)).sorted()
        guard !uniqueSorted.isEmpty else { return nil }
        return uniqueSorted
    }
}
