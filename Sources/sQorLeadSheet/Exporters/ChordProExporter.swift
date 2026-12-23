import Foundation

/// Clean ChordPro (`.cho`) exporter pairing inline `[Chord]` markers with lyrics and sections.
public struct ChordProExporter: LeadSheetExporter, Sendable {
    public var barsPerLine: Int

    public var format: ExportFormat { .chordpro }

    public init(barsPerLine: Int = 4) {
        self.barsPerLine = max(1, barsPerLine)
    }

    public func export(_ leadSheet: LeadSheet) throws -> Data {
        Data(renderString(leadSheet).utf8)
    }

    public func renderString(_ leadSheet: LeadSheet) -> String {
        let initialKey = leadSheet.measures.compactMap(\.keySignature).first ?? .cMajor
        let initialTime = leadSheet.measures.compactMap(\.timeSignature).first ?? .commonTime

        var lines: [String] = []
        lines.append("{title: \(leadSheet.metadata.title)}")
        if let subtitle = leadSheet.metadata.subtitle, !subtitle.isEmpty {
            lines.append("{subtitle: \(subtitle)}")
        }
        if let composer = leadSheet.metadata.composer, !composer.isEmpty {
            lines.append("{composer: \(composer)}")
        }
        if let lyricist = leadSheet.metadata.lyricist, !lyricist.isEmpty {
            lines.append("{lyricist: \(lyricist)}")
        }
        lines.append("{key: \(initialKey.displayName)}")
        lines.append("{time: \(initialTime.displayString)}")
        lines.append("{tempo: \(Int(leadSheet.metadata.tempoBPM.rounded()))}")
        lines.append("")

        let allVerses = Set(
            leadSheet.measures.flatMap { m in
                m.events.flatMap { $0.lyrics.map(\.verse) }
            }
        ).sorted()
        let primaryVerse = allVerses.first ?? 1

        func renderVerseLines(verse: Int, includeChords: Bool, includeRehearsal: Bool) -> [String] {
            var outLines: [String] = []
            var currentLineParts: [String] = []
            var barsOnLine = 0

            func flushLine() {
                let line = currentLineParts.joined(separator: " ").trimmingCharacters(in: .whitespaces)
                if !line.isEmpty {
                    outLines.append(line)
                }
                currentLineParts.removeAll()
                barsOnLine = 0
            }

            for measure in leadSheet.measures {
                if includeRehearsal, let mark = measure.rehearsalMark, !mark.isEmpty {
                    flushLine()
                    outLines.append("{comment: Section \(mark)}")
                }

                let sortedChords = measure.chords.sorted { $0.tickOffset < $1.tickOffset }
                let sortedEvents = measure.events.sorted { $0.tickOffset < $1.tickOffset }
                var chordCursor = 0
                var measureBuffer = ""

                for ev in sortedEvents {
                    if includeChords {
                        while chordCursor < sortedChords.count && sortedChords[chordCursor].tickOffset <= ev.tickOffset {
                            measureBuffer += "[\(sortedChords[chordCursor].chord.symbol)]"
                            chordCursor += 1
                        }
                    }
                    if let lyric = ev.lyrics.first(where: { $0.verse == verse }) {
                        measureBuffer += lyric.text
                        if lyric.syllabic == .single || lyric.syllabic == .end {
                            measureBuffer += " "
                        }
                    }
                }
                if includeChords {
                    while chordCursor < sortedChords.count {
                        measureBuffer += "[\(sortedChords[chordCursor].chord.symbol)] "
                        chordCursor += 1
                    }
                }

                let trimmed = measureBuffer.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    currentLineParts.append(trimmed)
                }
                if !measure.isPickup {
                    barsOnLine += 1
                    if barsOnLine >= barsPerLine {
                        flushLine()
                    }
                }
            }

            flushLine()
            return outLines
        }

        lines.append(contentsOf: renderVerseLines(verse: primaryVerse, includeChords: true, includeRehearsal: true))

        for extraVerse in allVerses.dropFirst() {
            let verseLines = renderVerseLines(verse: extraVerse, includeChords: false, includeRehearsal: false)
            if !verseLines.isEmpty {
                lines.append("")
                lines.append("{start_of_verse: Verse \(extraVerse)}")
                lines.append(contentsOf: verseLines)
                lines.append("{end_of_verse}")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }
}
