import Foundation

/// Clean ABC Notation 2.1 (`.abc`) exporter for folk, jazz, and lead-sheet workflows.
public struct ABCExporter: LeadSheetExporter, Sendable {
    public var barsPerLine: Int
    /// When `true` and source system/page breaks are present on measures, breaks ABC lines at those exact points.
    public var preserveSourceLayout: Bool

    public var format: ExportFormat { .abc }

    public init(barsPerLine: Int = 4, preserveSourceLayout: Bool = true) {
        self.barsPerLine = max(1, barsPerLine)
        self.preserveSourceLayout = preserveSourceLayout
    }

    public func export(_ leadSheet: LeadSheet) throws -> Data {
        Data(renderString(leadSheet).utf8)
    }

    public func renderString(_ leadSheet: LeadSheet) -> String {
        let initialKey = leadSheet.measures.compactMap(\.keySignature).first ?? .cMajor
        let initialTime = leadSheet.measures.compactMap(\.timeSignature).first ?? .commonTime
        let unitTicks = max(1, leadSheet.divisions / 2) // L:1/8 = 240 ticks

        var lines: [String] = []
        lines.append("X:1")
        lines.append("T:\(leadSheet.metadata.title)")
        if let composer = leadSheet.metadata.composer, !composer.isEmpty {
            lines.append("C:\(composer)")
        }
        lines.append("M:\(initialTime.beats)/\(initialTime.beatType)")
        lines.append("L:1/8")
        lines.append("Q:1/4=\(Int(leadSheet.metadata.tempoBPM.rounded()))")
        lines.append("K:\(abcKeyString(initialKey))")

        var currentKey = initialKey
        var lineBars: [String] = []
        var lineMeasures: [Measure] = []

        func flushLine() {
            guard !lineBars.isEmpty else { return }
            lines.append(lineBars.joined(separator: " "))
            let versesPresent = Set(
                lineMeasures.flatMap { m in
                    m.events.filter { !$0.isGrace }.flatMap { $0.lyrics.map(\.verse) }
                }
            ).sorted()
            for verse in versesPresent {
                var verseTokens: [String] = []
                for m in lineMeasures {
                    for ev in m.events.sorted(by: { $0.tickOffset < $1.tickOffset }) where !ev.isGrace {
                        if let lyric = ev.lyrics.first(where: { $0.verse == verse }) {
                            switch lyric.syllabic {
                            case .begin, .middle:
                                verseTokens.append("\(lyric.text)-")
                            case .single, .end:
                                verseTokens.append(lyric.text)
                            }
                        } else if ev.pitch != nil && !ev.tieStop {
                            verseTokens.append("*")
                        }
                    }
                }
                let joinedLyrics = verseTokens.joined(separator: " ").trimmingCharacters(in: .whitespaces)
                if !joinedLyrics.isEmpty {
                    lines.append("w: \(joinedLyrics)")
                }
            }
            lineBars.removeAll()
            lineMeasures.removeAll()
        }

        let hasSourceBreaks = preserveSourceLayout && leadSheet.measures.contains { $0.layoutBreak != nil }
        for measure in leadSheet.measures {
            if hasSourceBreaks && measure.layoutBreak != nil {
                flushLine()
            }
            if let k = measure.keySignature {
                currentKey = k
            }
            var barTokens: [String] = []

            var prefix = ""
            if measure.barlineLeft?.repeatDirection == .forward {
                prefix += "|:"
            }
            if let end = measure.ending {
                prefix += "[\(end.numbers.map(String.init).joined(separator: ","))"
            }
            if let mark = measure.rehearsalMark, !mark.isEmpty {
                prefix += "\"^\(mark)\""
            }
            if !prefix.isEmpty {
                barTokens.append(prefix)
            }

            let sortedChords = measure.chords.sorted { $0.tickOffset < $1.tickOffset }
            let sortedEvents = measure.events.sorted { $0.tickOffset < $1.tickOffset }
            var chordCursor = 0

            for ev in sortedEvents where !ev.isGrace {
                var token = ""
                while chordCursor < sortedChords.count && sortedChords[chordCursor].tickOffset <= ev.tickOffset {
                    token += "\"\(sortedChords[chordCursor].chord.symbol)\""
                    chordCursor += 1
                }
                if let tuplet = ev.tuplet, tuplet.bracketStart {
                    token += "(\(tuplet.actualNotes)"
                }

                if let pitch = ev.pitch {
                    token += abcPitch(pitch, key: currentKey, explicit: ev.accidentalDisplay)
                } else {
                    token += "z"
                }

                token += abcDurationSuffix(ticks: ev.durationTicks, unitTicks: unitTicks, tuplet: ev.tuplet)
                if ev.tieStart {
                    token += "-"
                }
                barTokens.append(token)
            }

            while chordCursor < sortedChords.count {
                barTokens.append("\"\(sortedChords[chordCursor].chord.symbol)\"")
                chordCursor += 1
            }

            let rightBar: String
            if measure.barlineRight?.repeatDirection == .backward {
                rightBar = ":|"
            } else if measure.barlineRight?.style == .lightHeavy {
                rightBar = "|]"
            } else if measure.barlineRight?.style == .lightLight {
                rightBar = "||"
            } else {
                rightBar = "|"
            }

            lineBars.append(barTokens.joined(separator: " ") + " " + rightBar)
            lineMeasures.append(measure)

            if !hasSourceBreaks && !measure.isPickup && lineBars.count >= barsPerLine {
                flushLine()
            }
        }

        flushLine()
        return lines.joined(separator: "\n") + "\n"
    }

    private func abcKeyString(_ key: KeySignature) -> String {
        let t = key.tonic
        let acc = t.alter == 1 ? "#" : (t.alter == -1 ? "b" : "")
        let modeSuffix = key.mode == .minor ? "m" : ""
        return "\(t.step.letter)\(acc)\(modeSuffix)"
    }

    private func abcPitch(_ pitch: Pitch, key: KeySignature, explicit: Accidental?) -> String {
        var accPrefix = ""
        let keyAlter = key.alteration(for: pitch.step)
        if let exp = explicit {
            accPrefix = abcAccidental(exp.alter)
        } else if pitch.alter != keyAlter {
            accPrefix = abcAccidental(pitch.alter)
        }

        let letter: String
        let octaveMarks: String
        if pitch.octave <= 4 {
            letter = pitch.step.letter
            octaveMarks = String(repeating: ",", count: max(0, 4 - pitch.octave))
        } else {
            letter = pitch.step.letter.lowercased()
            octaveMarks = String(repeating: "'", count: max(0, pitch.octave - 5))
        }
        return accPrefix + letter + octaveMarks
    }

    private func abcAccidental(_ alter: Int) -> String {
        switch alter {
        case -2: return "__"
        case -1: return "_"
        case 0: return "="
        case 1: return "^"
        case 2: return "^^"
        default: return ""
        }
    }

    private func abcDurationSuffix(ticks: Int, unitTicks: Int, tuplet: TupletInfo?) -> String {
        let normalized: Int
        if let t = tuplet, t.normalNotes > 0 {
            normalized = (ticks * t.actualNotes) / t.normalNotes
        } else {
            normalized = ticks
        }
        let g = gcd(normalized, unitTicks)
        let num = normalized / g
        let den = unitTicks / g
        if num == 1 && den == 1 { return "" }
        if den == 1 { return "\(num)" }
        if num == 1 { return "/\(den)" }
        return "\(num)/\(den)"
    }

    private func gcd(_ a: Int, _ b: Int) -> Int {
        var x = abs(a), y = abs(b)
        while y != 0 { (x, y) = (y, x % y) }
        return max(1, x)
    }
}
