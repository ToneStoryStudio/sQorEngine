import Foundation
import zlib

/// Quarantined MusicXML 4.0 Exporter (`.musicxml` and compressed `.mxl`).
///
/// ARCHITECTURE RULE ("Quarantine XML at the Edge"):
/// This is the ONLY file in `sQorLeadSheet` that constructs or touches MusicXML markup
/// or `.mxl` container packaging. All upstream IR and OMR logic remains 100% XML-free.
public struct MusicXMLExporter: LeadSheetExporter, Sendable {
    public var compressed: Bool
    public var softwareName: String
    public var encodingDate: String?
    /// When `true`, emits `<print new-system="yes"/>` and `<print new-page="yes"/>` matching the source engraving's bar layout.
    public var preserveSourceLayout: Bool

    public var format: ExportFormat {
        compressed ? .mxl : .musicxml
    }

    public init(
        compressed: Bool = false,
        softwareName: String = "sQorLeadSheet",
        encodingDate: String? = nil,
        preserveSourceLayout: Bool = true
    ) {
        self.compressed = compressed
        self.softwareName = softwareName
        self.encodingDate = encodingDate
        self.preserveSourceLayout = preserveSourceLayout
    }

    /// Exports to UTF-8 `.musicxml` XML bytes or a compressed `.mxl` ZIP container.
    public func export(_ leadSheet: LeadSheet) throws -> Data {
        let xmlString = renderXMLString(leadSheet)
        let xmlData = Data(xmlString.utf8)
        if !compressed {
            return xmlData
        }
        return try buildMXLContainer(scoreXML: xmlData, rootFilename: "score.musicxml")
    }

    /// Renders a strictly MusicXML 4.0 XSD-compliant `<score-partwise version="4.0">` document.
    public func renderXMLString(_ leadSheet: LeadSheet) -> String {
        var lines: [String] = []
        lines.append(#"<?xml version="1.0" encoding="UTF-8"?>"#)
        lines.append(#"<score-partwise version="4.0">"#)

        // <work>
        lines.append("  <work>")
        lines.append("    <work-title>\(escapeXML(leadSheet.metadata.title))</work-title>")
        lines.append("  </work>")

        if let subtitle = leadSheet.metadata.subtitle, !subtitle.isEmpty {
            lines.append("  <movement-title>\(escapeXML(subtitle))</movement-title>")
        }

        // <identification>
        lines.append("  <identification>")
        if let composer = leadSheet.metadata.composer, !composer.isEmpty {
            lines.append(#"    <creator type="composer">\#(escapeXML(composer))</creator>"#)
        }
        if let lyricist = leadSheet.metadata.lyricist, !lyricist.isEmpty {
            lines.append(#"    <creator type="lyricist">\#(escapeXML(lyricist))</creator>"#)
        }
        if let arranger = leadSheet.metadata.arranger, !arranger.isEmpty {
            lines.append(#"    <creator type="arranger">\#(escapeXML(arranger))</creator>"#)
        }
        let dateStr = encodingDate ?? isoDateToday()
        lines.append("    <encoding>")
        lines.append("      <software>\(escapeXML(softwareName))</software>")
        lines.append("      <encoding-date>\(escapeXML(dateStr))</encoding-date>")
        lines.append("    </encoding>")
        lines.append("  </identification>")

        // <defaults> matching source printable width in staff-spaces so preserved system breaks never orphan-wrap
        if preserveSourceLayout, let layout = leadSheet.metadata.sourceLayout, layout.staffHeightMM > 1.0 {
            let tenthsPerMM = 40.0 / layout.staffHeightMM
            let pageH = String(format: "%.2f", layout.pageHeightMM * tenthsPerMM)
            let pageW = String(format: "%.2f", layout.pageWidthMM * tenthsPerMM)
            let hMargin = String(format: "%.2f", layout.horizontalMarginMM * tenthsPerMM)
            let vMargin = String(format: "%.2f", 12.0 * tenthsPerMM)
            let mmStr = String(format: "%.2f", layout.staffHeightMM)
            lines.append("  <defaults>")
            lines.append("    <scaling>")
            lines.append("      <millimeters>\(mmStr)</millimeters>")
            lines.append("      <tenths>40</tenths>")
            lines.append("    </scaling>")
            lines.append("    <page-layout>")
            lines.append("      <page-height>\(pageH)</page-height>")
            lines.append("      <page-width>\(pageW)</page-width>")
            lines.append(#"      <page-margins type="both">"#)
            lines.append("        <left-margin>\(hMargin)</left-margin>")
            lines.append("        <right-margin>\(hMargin)</right-margin>")
            lines.append("        <top-margin>\(vMargin)</top-margin>")
            lines.append("        <bottom-margin>\(vMargin)</bottom-margin>")
            lines.append("      </page-margins>")
            lines.append("    </page-layout>")
            lines.append("  </defaults>")
        }

        // <part-list>
        lines.append("  <part-list>")
        lines.append(#"    <score-part id="P1">"#)
        lines.append("      <part-name>Melody</part-name>")
        lines.append("    </score-part>")
        lines.append("  </part-list>")

        // <part id="P1">
        lines.append(#"  <part id="P1">"#)
        let divisions = max(1, leadSheet.divisions)
        var emittedDivisions = false

        for (measureIdx, measure) in leadSheet.measures.enumerated() {
            let measureNum = String(measure.number)
            let implicitAttr = measure.isPickup ? #" implicit="yes""# : ""
            lines.append(#"    <measure number="\#(escapeXML(measureNum))"\#(implicitAttr)>"#)

            // Source system / page break (<print> placed at top of measure per MusicXML 4.0 convention)
            if preserveSourceLayout, measureIdx > 0, let layoutBreak = measure.layoutBreak {
                switch layoutBreak {
                case .page:
                    lines.append(#"      <print new-page="yes"/>"#)
                case .system:
                    lines.append(#"      <print new-system="yes"/>"#)
                }
            }

            // Left barline (repeat start and/or volta ending start)
            if let leftBar = renderLeftBarline(barline: measure.barlineLeft, ending: measure.ending) {
                lines.append(contentsOf: leftBar)
            }

            // <attributes>
            let needsDivisions = !emittedDivisions
            let hasAttributes = needsDivisions
                || measure.keySignature != nil
                || measure.timeSignature != nil
                || measure.clef != nil
            if hasAttributes {
                lines.append("      <attributes>")
                if needsDivisions {
                    lines.append("        <divisions>\(divisions)</divisions>")
                    emittedDivisions = true
                }
                if let key = measure.keySignature {
                    lines.append("        <key>")
                    lines.append("          <fifths>\(key.fifths)</fifths>")
                    lines.append("          <mode>\(key.mode.rawValue)</mode>")
                    lines.append("        </key>")
                }
                if let time = measure.timeSignature {
                    let symAttr = time.symbol.map { #" symbol="\#($0.rawValue)""# } ?? ""
                    lines.append("        <time\(symAttr)>")
                    lines.append("          <beats>\(time.beats)</beats>")
                    lines.append("          <beat-type>\(time.beatType)</beat-type>")
                    lines.append("        </time>")
                }
                if let clef = measure.clef {
                    lines.append("        <clef>")
                    lines.append("          <sign>\(clef.sign)</sign>")
                    lines.append("          <line>\(clef.line)</line>")
                    if let oct = clef.octaveChange {
                        lines.append("          <clef-octave-change>\(oct)</clef-octave-change>")
                    }
                    lines.append("        </clef>")
                }
                lines.append("      </attributes>")
            }

            // Rehearsal mark
            if let mark = measure.rehearsalMark, !mark.isEmpty {
                lines.append(#"      <direction placement="above">"#)
                lines.append("        <direction-type>")
                lines.append(#"          <rehearsal enclosure="square">\#(escapeXML(mark))</rehearsal>"#)
                lines.append("        </direction-type>")
                lines.append("      </direction>")
            }

            // Tempo direction (explicit measure tempo or top-level metadata tempo on first measure)
            let tempoToEmit = measure.tempoBPM ?? (measureIdx == 0 ? leadSheet.metadata.tempoBPM : nil)
            if let bpm = tempoToEmit, bpm > 0 {
                let rounded = bpm.rounded() == bpm ? String(Int(bpm)) : String(format: "%.1f", bpm)
                lines.append(#"      <direction placement="above">"#)
                lines.append("        <direction-type>")
                lines.append("          <metronome>")
                lines.append("            <beat-unit>quarter</beat-unit>")
                lines.append("            <per-minute>\(rounded)</per-minute>")
                lines.append("          </metronome>")
                lines.append("        </direction-type>")
                lines.append(#"        <sound tempo="\#(rounded)"/>"#)
                lines.append("      </direction>")
            }

            // Start-of-measure roadmap anchors (Segno / Coda)
            if let nav = measure.navigation {
                if nav.segno {
                    lines.append(#"      <direction placement="above">"#)
                    lines.append("        <direction-type>")
                    lines.append("          <segno/>")
                    lines.append("        </direction-type>")
                    lines.append(#"        <sound segno="segno"/>"#)
                    lines.append("      </direction>")
                }
                if nav.coda {
                    lines.append(#"      <direction placement="above">"#)
                    lines.append("        <direction-type>")
                    lines.append("          <coda/>")
                    lines.append("        </direction-type>")
                    lines.append(#"        <sound coda="coda"/>"#)
                    lines.append("      </direction>")
                }
            }

            // Interleave <harmony> elements cleanly with <note> events using tickOffset
            let sortedChords = measure.chords.sorted { $0.tickOffset < $1.tickOffset }
            let sortedEvents = measure.events.sorted { $0.tickOffset < $1.tickOffset }
            var chordCursor = 0

            for event in sortedEvents {
                // Emit chords starting at or before this event
                while chordCursor < sortedChords.count && sortedChords[chordCursor].tickOffset <= event.tickOffset {
                    let ce = sortedChords[chordCursor]
                    lines.append(contentsOf: renderHarmony(ce.chord, offset: nil))
                    chordCursor += 1
                }

                // Emit chords falling strictly inside this sustained event using MusicXML <offset>
                let eventEnd = event.tickOffset + (event.isGrace ? 0 : event.durationTicks)
                while chordCursor < sortedChords.count && sortedChords[chordCursor].tickOffset < eventEnd {
                    let ce = sortedChords[chordCursor]
                    let delta = ce.tickOffset - event.tickOffset
                    lines.append(contentsOf: renderHarmony(ce.chord, offset: delta > 0 ? delta : nil))
                    chordCursor += 1
                }

                lines.append(contentsOf: renderNote(event, divisions: divisions))
            }

            // Any trailing chords after the last note (or in a chord-only measure)
            while chordCursor < sortedChords.count {
                let ce = sortedChords[chordCursor]
                lines.append(contentsOf: renderHarmony(ce.chord, offset: nil))
                chordCursor += 1
            }

            // End-of-measure roadmap triggers (To Coda, Fine, D.C./D.S. jumps)
            if let nav = measure.navigation {
                if nav.toCoda {
                    lines.append(#"      <direction placement="above">"#)
                    lines.append("        <direction-type>")
                    lines.append("          <words>To Coda</words>")
                    lines.append("        </direction-type>")
                    lines.append(#"        <sound tocoda="coda"/>"#)
                    lines.append("      </direction>")
                }
                if nav.fine {
                    lines.append(#"      <direction placement="above">"#)
                    lines.append("        <direction-type>")
                    lines.append("          <words>Fine</words>")
                    lines.append("        </direction-type>")
                    lines.append(#"        <sound fine="yes"/>"#)
                    lines.append("      </direction>")
                }
                if let jump = nav.jump {
                    let soundAttr = jump.isDaCapo ? #"dacapo="yes""# : #"dalsegno="segno""#
                    lines.append(#"      <direction placement="above">"#)
                    lines.append("        <direction-type>")
                    lines.append("          <words>\(escapeXML(jump.displayLabel))</words>")
                    lines.append("        </direction-type>")
                    lines.append("        <sound \(soundAttr)/>")
                    lines.append("      </direction>")
                }
            }

            // Right barline (repeat end, final bar, double bar, and/or volta ending stop/discontinue)
            if let rightBar = renderRightBarline(barline: measure.barlineRight, ending: measure.ending) {
                lines.append(contentsOf: rightBar)
            }

            lines.append("    </measure>")
        }

        lines.append("  </part>")
        lines.append("</score-partwise>")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - XML Element Renderers

    private func renderLeftBarline(barline: Barline?, ending: VoltaEnding?) -> [String]? {
        let startType = ending?.startType
        guard barline != nil || startType != nil else { return nil }

        var out: [String] = []
        out.append(#"      <barline location="left">"#)
        if let bar = barline {
            out.append("        <bar-style>\(bar.style.rawValue)</bar-style>")
        }
        if let end = ending, let startType {
            let nums = end.numbers.map(String.init).joined(separator: ",")
            out.append(#"        <ending number="\#(escapeXML(nums))" type="\#(startType.rawValue)"/>"#)
        }
        if let bar = barline, let rep = bar.repeatDirection {
            let timesAttr = bar.repeatTimes.map { #" times="\#($0)""# } ?? ""
            out.append(#"        <repeat direction="\#(rep.rawValue)"\#(timesAttr)/>"#)
        }
        out.append("      </barline>")
        return out
    }

    private func renderRightBarline(barline: Barline?, ending: VoltaEnding?) -> [String]? {
        let endCloseType = ending?.endType
        guard barline != nil || endCloseType != nil else { return nil }

        var out: [String] = []
        out.append(#"      <barline location="right">"#)
        if let bar = barline {
            out.append("        <bar-style>\(bar.style.rawValue)</bar-style>")
        }
        if let end = ending, let closeType = endCloseType {
            let nums = end.numbers.map(String.init).joined(separator: ",")
            out.append(#"        <ending number="\#(escapeXML(nums))" type="\#(closeType.rawValue)"/>"#)
        }
        if let bar = barline, let rep = bar.repeatDirection {
            let timesAttr = bar.repeatTimes.map { #" times="\#($0)""# } ?? ""
            out.append(#"        <repeat direction="\#(rep.rawValue)"\#(timesAttr)/>"#)
        }
        out.append("      </barline>")
        return out
    }

    private func renderHarmony(_ chord: ChordSymbol, offset: Int?) -> [String] {
        var out: [String] = []
        out.append(#"      <harmony placement="above">"#)
        if let rootStep = chord.rootStep {
            out.append("        <root>")
            out.append("          <root-step>\(rootStep.letter)</root-step>")
            if chord.rootAlter != 0 {
                out.append("          <root-alter>\(chord.rootAlter)</root-alter>")
            }
            out.append("        </root>")
            let textAttr = chord.qualityText.isEmpty ? "" : #" text="\#(escapeXML(chord.qualityText))""#
            out.append("        <kind\(textAttr)>\(chord.quality.rawValue)</kind>")
            if let bassStep = chord.bassStep {
                out.append("        <bass>")
                out.append("          <bass-step>\(bassStep.letter)</bass-step>")
                if chord.bassAlter != 0 {
                    out.append("          <bass-alter>\(chord.bassAlter)</bass-alter>")
                }
                out.append("        </bass>")
            }
            for deg in chord.degrees {
                out.append("        <degree>")
                out.append("          <degree-value>\(deg.value)</degree-value>")
                out.append("          <degree-alter>\(deg.alter)</degree-alter>")
                out.append("          <degree-type>\(deg.type.rawValue)</degree-type>")
                out.append("        </degree>")
            }
        } else {
            // MusicXML 4.0 compliant "N.C." encoding
            out.append("        <root>")
            out.append(#"          <root-step text="">C</root-step>"#)
            out.append("        </root>")
            out.append(#"        <kind text="N.C.">none</kind>"#)
        }
        if let off = offset {
            out.append("        <offset>\(off)</offset>")
        }
        out.append("      </harmony>")
        return out
    }

    private func renderNote(_ event: NoteEvent, divisions: Int) -> [String] {
        var out: [String] = []
        out.append(contentsOf: renderSinglePitchNote(
            event: event,
            pitch: event.pitch,
            isChordTone: false,
            divisions: divisions
        ))
        for extra in event.extraPitches {
            out.append(contentsOf: renderSinglePitchNote(
                event: event,
                pitch: extra,
                isChordTone: true,
                divisions: divisions
            ))
        }
        return out
    }

    private func renderSinglePitchNote(
        event: NoteEvent,
        pitch: Pitch?,
        isChordTone: Bool,
        divisions: Int
    ) -> [String] {
        var out: [String] = []
        out.append("      <note>")
        if event.isGrace {
            out.append("        <grace/>")
        }
        if isChordTone {
            out.append("        <chord/>")
        }

        if let p = pitch {
            out.append("        <pitch>")
            out.append("          <step>\(p.step.letter)</step>")
            if p.alter != 0 {
                out.append("          <alter>\(p.alter)</alter>")
            }
            out.append("          <octave>\(p.octave)</octave>")
            out.append("        </pitch>")
        } else {
            out.append("        <rest/>")
        }

        if !event.isGrace {
            out.append("        <duration>\(max(1, event.durationTicks))</duration>")
        }

        if pitch != nil {
            if event.tieStop {
                out.append(#"        <tie type="stop"/>"#)
            }
            if event.tieStart {
                out.append(#"        <tie type="start"/>"#)
            }
        }

        out.append("        <voice>1</voice>")

        let (noteType, dotCount) = resolveNoteType(
            durationTicks: event.durationTicks,
            divisions: divisions,
            tuplet: event.tuplet
        )
        if let noteType {
            out.append("        <type>\(noteType)</type>")
            for _ in 0..<dotCount {
                out.append("        <dot/>")
            }
        }

        if !isChordTone, pitch != nil, let acc = event.accidentalDisplay {
            out.append("        <accidental>\(xmlAccidental(acc))</accidental>")
        }

        if let tuplet = event.tuplet {
            out.append("        <time-modification>")
            out.append("          <actual-notes>\(tuplet.actualNotes)</actual-notes>")
            out.append("          <normal-notes>\(tuplet.normalNotes)</normal-notes>")
            out.append("        </time-modification>")
        }

        // <notations>
        if !isChordTone {
            var notations: [String] = []
            if pitch != nil {
                if event.tieStop {
                    notations.append(#"          <tied type="stop"/>"#)
                }
                if event.tieStart {
                    notations.append(#"          <tied type="start"/>"#)
                }
            }
            if event.slurStart {
                notations.append(#"          <slur type="start" number="1"/>"#)
            }
            if event.slurStop {
                notations.append(#"          <slur type="stop" number="1"/>"#)
            }
            if let tuplet = event.tuplet {
                if tuplet.bracketStart {
                    notations.append(#"          <tuplet type="start" number="1"/>"#)
                }
                if tuplet.bracketStop {
                    notations.append(#"          <tuplet type="stop" number="1"/>"#)
                }
            }

            let standardArticulations = event.articulations.filter { $0 != .fermata }
            if !standardArticulations.isEmpty {
                notations.append("          <articulations>")
                for art in standardArticulations {
                    notations.append("            <\(art.rawValue)/>")
                }
                notations.append("          </articulations>")
            }
            if event.articulations.contains(.fermata) {
                notations.append("          <fermata/>")
            }

            if !notations.isEmpty {
                out.append("        <notations>")
                out.append(contentsOf: notations)
                out.append("        </notations>")
            }

            // <lyric>
            for lyric in event.lyrics {
                out.append(#"        <lyric number="\#(lyric.verse)">"#)
                out.append("          <syllabic>\(lyric.syllabic.rawValue)</syllabic>")
                out.append("          <text>\(escapeXML(lyric.text))</text>")
                if lyric.extend {
                    out.append("          <extend/>")
                }
                out.append("        </lyric>")
            }
        }

        out.append("      </note>")
        return out
    }

    private func xmlAccidental(_ acc: Accidental) -> String {
        switch acc {
        case .doubleFlat: return "flat-flat"
        case .flat: return "flat"
        case .natural: return "natural"
        case .sharp: return "sharp"
        case .doubleSharp: return "double-sharp"
        }
    }

    /// Maps tick duration + optional tuplet ratio back to MusicXML `<type>` + `<dot/>` count.
    private func resolveNoteType(
        durationTicks: Int,
        divisions: Int,
        tuplet: TupletInfo?
    ) -> (type: String?, dots: Int) {
        let normalizedTicks: Int
        if let t = tuplet, t.normalNotes > 0 {
            normalizedTicks = (durationTicks * t.actualNotes) / t.normalNotes
        } else {
            normalizedTicks = durationTicks
        }

        // Scale relative to canonical 480 divisions
        let scaled = divisions == 480 ? normalizedTicks : Int((Double(normalizedTicks) * 480.0 / Double(divisions)).rounded())

        let table: [(Int, String, Int)] = [
            (3840, "breve", 0),
            (3360, "whole", 2),
            (2880, "whole", 1),
            (1920, "whole", 0),
            (1680, "half", 2),
            (1440, "half", 1),
            (960, "half", 0),
            (840, "quarter", 2),
            (720, "quarter", 1),
            (480, "quarter", 0),
            (420, "eighth", 2),
            (360, "eighth", 1),
            (240, "eighth", 0),
            (210, "16th", 2),
            (180, "16th", 1),
            (120, "16th", 0),
            (90, "32nd", 1),
            (60, "32nd", 0),
            (30, "64th", 0),
        ]

        for (ticks, name, dots) in table where ticks == scaled {
            return (name, dots)
        }
        return (nil, 0)
    }

    private func escapeXML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private func isoDateToday() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    // MARK: - Quarantined .mxl Container Packaging (In-Memory PKZIP + zlib Deflate)

    private func buildMXLContainer(scoreXML: Data, rootFilename: String) throws -> Data {
        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container>
          <rootfiles>
            <rootfile full-path="\(escapeXML(rootFilename))" media-type="application/vnd.recordare.musicxml+xml"/>
          </rootfiles>
        </container>
        """
        let entries: [(name: String, data: Data)] = [
            ("META-INF/container.xml", Data(containerXML.utf8)),
            (rootFilename, scoreXML),
        ]
        return try MinimalZipWriter.archive(entries: entries)
    }
}

/// Zero-dependency in-memory PKZIP writer (deflate via system `zlib`) for `.mxl` export.
private enum MinimalZipWriter {
    enum ZipError: Error {
        case compressionFailed
    }

    static func archive(entries: [(name: String, data: Data)]) throws -> Data {
        var out = Data()
        var centralDirectory = Data()

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = computeCRC32(entry.data)
            let compressed = try rawDeflate(entry.data)
            let useDeflate = compressed.count < entry.data.count
            let payload = useDeflate ? compressed : entry.data
            let method: UInt16 = useDeflate ? 8 : 0
            let localHeaderOffset = UInt32(out.count)

            // Local file header (30 bytes + filename)
            out.appendLE(UInt32(0x04034b50)) // signature
            out.appendLE(UInt16(20))         // version needed (2.0)
            out.appendLE(UInt16(0x0800))     // UTF-8 filename flag
            out.appendLE(method)
            out.appendLE(UInt16(0))          // mod time
            out.appendLE(UInt16(0))          // mod date
            out.appendLE(crc)
            out.appendLE(UInt32(payload.count))
            out.appendLE(UInt32(entry.data.count))
            out.appendLE(UInt16(nameData.count))
            out.appendLE(UInt16(0))          // extra field length
            out.append(nameData)
            out.append(payload)

            // Central directory file header (46 bytes + filename)
            centralDirectory.appendLE(UInt32(0x02014b50))
            centralDirectory.appendLE(UInt16(20))     // version made by
            centralDirectory.appendLE(UInt16(20))     // version needed
            centralDirectory.appendLE(UInt16(0x0800)) // UTF-8 flag
            centralDirectory.appendLE(method)
            centralDirectory.appendLE(UInt16(0))
            centralDirectory.appendLE(UInt16(0))
            centralDirectory.appendLE(crc)
            centralDirectory.appendLE(UInt32(payload.count))
            centralDirectory.appendLE(UInt32(entry.data.count))
            centralDirectory.appendLE(UInt16(nameData.count))
            centralDirectory.appendLE(UInt16(0)) // extra
            centralDirectory.appendLE(UInt16(0)) // comment
            centralDirectory.appendLE(UInt16(0)) // disk start
            centralDirectory.appendLE(UInt16(0)) // internal attrs
            centralDirectory.appendLE(UInt32(0)) // external attrs
            centralDirectory.appendLE(localHeaderOffset)
            centralDirectory.append(nameData)
        }

        let cdOffset = UInt32(out.count)
        let cdSize = UInt32(centralDirectory.count)
        out.append(centralDirectory)

        // End of central directory record (22 bytes)
        out.appendLE(UInt32(0x06054b50))
        out.appendLE(UInt16(0)) // disk number
        out.appendLE(UInt16(0)) // cd disk
        out.appendLE(UInt16(entries.count))
        out.appendLE(UInt16(entries.count))
        out.appendLE(cdSize)
        out.appendLE(cdOffset)
        out.appendLE(UInt16(0)) // comment length

        return out
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(crc32(0, ptr, uInt(data.count)))
        }
    }

    private static func rawDeflate(_ data: Data) throws -> Data {
        if data.isEmpty { return Data() }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS, // raw deflate (no zlib/gzip header) for ZIP
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { throw ZipError.compressionFailed }
        defer { deflateEnd(&stream) }

        let bound = Int(deflateBound(&stream, uLong(data.count)))
        var out = Data(count: max(64, bound))

        let status: Int32 = data.withUnsafeBytes { srcRaw in
            out.withUnsafeMutableBytes { dstRaw in
                stream.next_in = UnsafeMutablePointer(mutating: srcRaw.bindMemory(to: Bytef.self).baseAddress!)
                stream.avail_in = uInt(data.count)
                stream.next_out = dstRaw.bindMemory(to: Bytef.self).baseAddress!
                stream.avail_out = uInt(bound)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { throw ZipError.compressionFailed }
        out.count = Int(stream.total_out)
        return out
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
