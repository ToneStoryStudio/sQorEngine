import Foundation
import Testing
@testable import sQorLeadSheet

@Suite("Pluggable Exporters (JSON v1, MIDI, ABC, ChordPro) & XML Quarantine")
struct ExportersTests {
    @Test("JSONExporter v1 exports flat LLM-friendly JSON and round-trips cleanly")
    func jsonRoundTrip() throws {
        let demo = LeadSheet.sampleDemo()
        let data = try JSONExporter().export(demo)
        let text = String(decoding: data, as: UTF8.self)

        #expect(text.contains(#""schemaVersion" : "sQorLeadSheet/v1""#))
        #expect(text.contains(#""symbol" : "D7b9/F#""#))
        #expect(text.contains(#""pitch" : "Eb5""#))

        let decoded = try JSONExporter.decode(data)
        #expect(decoded.metadata.title == demo.metadata.title)
        #expect(decoded.measures.count == demo.measures.count)
        #expect(decoded.measures[2].chords[1].chord.symbol == "D7b9/F#")
        #expect(decoded.measures[2].events.last?.pitch == Pitch(step: .E, alter: -1, octave: 5))
    }

    @Test("MIDIExporter emits valid SMF Format 1 with merged tied notes and chord track")
    func midiExportStructure() throws {
        let demo = LeadSheet.sampleDemo()
        let midi = try MIDIExporter(includeChordTrack: true).export(demo)

        // Verify "MThd" header, length 6, format 1, 3 tracks, 480 PPQ
        #expect(Array(midi.prefix(4)) == [0x4D, 0x54, 0x68, 0x64])
        let format = UInt16(midi[8]) << 8 | UInt16(midi[9])
        let trackCount = UInt16(midi[10]) << 8 | UInt16(midi[11])
        let ppq = UInt16(midi[12]) << 8 | UInt16(midi[13])
        #expect(format == 1)
        #expect(trackCount == 3)
        #expect(ppq == 480)

        // Walk all MTrk chunk boundaries cleanly to EOF
        var cursor = 14
        var chunks = 0
        while cursor < midi.count {
            #expect(Array(midi[cursor..<(cursor + 4)]) == [0x4D, 0x54, 0x72, 0x6B])
            let len = Int(UInt32(midi[cursor + 4]) << 24 | UInt32(midi[cursor + 5]) << 16 | UInt32(midi[cursor + 6]) << 8 | UInt32(midi[cursor + 7]))
            cursor += 8 + len
            chunks += 1
        }
        #expect(chunks == 3)
        #expect(cursor == midi.count)
    }

    @Test("ABCExporter and ChordProExporter emit readable lead-sheet text")
    func abcAndChordProExport() throws {
        let demo = LeadSheet.sampleDemo()

        let abc = String(decoding: try ABCExporter().export(demo), as: UTF8.self)
        #expect(abc.contains("T:Autumn Harbor"))
        #expect(abc.contains("K:G"))
        #expect(abc.contains("\"Gmaj7\""))
        #expect(abc.contains("\"D7b9/F#\""))
        #expect(abc.contains("w: "))

        let cho = String(decoding: try ChordProExporter().export(demo), as: UTF8.self)
        #expect(cho.contains("{title: Autumn Harbor}"))
        #expect(cho.contains("{comment: Section A}"))
        #expect(cho.contains("[Gmaj7]"))
        #expect(cho.contains("[D7b9/F#]"))
    }

    @Test("Multi-verse lyrics export deterministically across JSON, ABC, and ChordPro")
    func multiVerseExport() throws {
        // Intentionally attach verse 2 before verse 1 to verify ascending verse sorting
        let ev1 = NoteEvent(
            tickOffset: 0,
            durationTicks: 480,
            pitch: Pitch(step: .C, octave: 4),
            lyrics: [
                LyricSyllable(verse: 2, text: "Sec", syllabic: .begin),
                LyricSyllable(verse: 1, text: "First", syllabic: .single),
            ]
        )
        let ev2 = NoteEvent(
            tickOffset: 480,
            durationTicks: 480,
            pitch: Pitch(step: .D, octave: 4),
            lyrics: [
                LyricSyllable(verse: 2, text: "ond", syllabic: .end),
                LyricSyllable(verse: 1, text: "line", syllabic: .single),
            ]
        )
        let sheet = LeadSheet(
            metadata: LeadSheetMetadata(title: "Two Verses"),
            measures: [
                Measure(
                    number: 1,
                    clef: .treble,
                    keySignature: .cMajor,
                    timeSignature: .commonTime,
                    chords: [ChordEvent(tickOffset: 0, chord: ChordParser.parse("Cmaj7"))],
                    events: [ev1, ev2]
                )
            ]
        )

        let jsonDoc = JSONExporter().makeDocument(from: sheet)
        #expect(jsonDoc.measures[0].notes[0].lyric == "First")
        #expect(jsonDoc.measures[0].notes[1].lyric == "line")

        let abc = ABCExporter().renderString(sheet)
        #expect(abc.contains("w: First line"))
        #expect(abc.contains("w: Sec- ond"))

        let cho = ChordProExporter().renderString(sheet)
        #expect(cho.contains("[Cmaj7]First line"))
        #expect(cho.contains("{start_of_verse: Verse 2}"))
        #expect(cho.contains("Second"))
        #expect(cho.contains("{end_of_verse}"))
    }

    @Test("Quarantine check: only MusicXMLExporter.swift references MusicXML markup")
    func xmlQuarantineCheck() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sourcesDir = repoRoot.appendingPathComponent("Sources/sQorLeadSheet")
        let fm = FileManager.default
        let enumerator = fm.enumerator(at: sourcesDir, includingPropertiesForKeys: nil)

        var filesWithXMLMarkup: [String] = []
        while let fileURL = enumerator?.nextObject() as? URL {
            guard fileURL.pathExtension == "swift" else { continue }
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            if contents.contains("<score-partwise") || contents.contains("<harmony") || contents.contains("<part-list") {
                filesWithXMLMarkup.append(fileURL.lastPathComponent)
            }
        }
        #expect(filesWithXMLMarkup == ["MusicXMLExporter.swift"])
    }

    @Test("LeadSheet.unfoldForm, JSON navigation round-trip, and MIDIExporter form expansion & tie-safety")
    func formExpansionAndJSONRoundTrip() throws {
        // sampleDemo has pickup bar 0, |: bar 1, bar 2, [1] bar 3 :|, [2] bar 4 -> [0, 1, 2, 3, 1, 2, 4]
        let demo = LeadSheet.sampleDemo()
        let timeline = demo.unfoldForm()
        #expect(timeline.hasNonLinearForm == true)
        #expect(timeline.steps.map(\.measureIndex) == [0, 1, 2, 3, 1, 2, 4])

        // JSON exports unfoldedBars and round-trips navigation + repeatTimes
        let demoJSON = JSONExporter().makeDocument(from: demo)
        #expect(demoJSON.unfoldedBars == [0, 1, 2, 3, 1, 2, 4])

        // MIDI expanded form produces strictly more bytes/events than linear form
        let midiExpanded = try MIDIExporter(includeChordTrack: true, expandForm: true).export(demo)
        let midiLinear = try MIDIExporter(includeChordTrack: true, expandForm: false).export(demo)
        #expect(midiExpanded.count > midiLinear.count)

        // D.S. al Coda + dangling tie across repeat jump: verify JSON round-trip and clean MIDI output
        let tiedNote = NoteEvent(tickOffset: 0, durationTicks: 1920, pitch: Pitch(step: .G, octave: 4), tieStart: true)
        let normalNote = NoteEvent(tickOffset: 0, durationTicks: 1920, pitch: Pitch(step: .C, octave: 5))
        let navSheet = LeadSheet(
            metadata: LeadSheetMetadata(title: "Nav Roundtrip", tempoBPM: 120),
            measures: [
                Measure(number: 1, clef: .treble, keySignature: .cMajor, timeSignature: .commonTime,
                        navigation: MeasureNavigation(segno: true), events: [normalNote]),
                Measure(number: 2, navigation: MeasureNavigation(toCoda: true), events: [tiedNote]),
                Measure(number: 3, barlineRight: Barline(style: .lightHeavy, repeatDirection: .backward, repeatTimes: 3),
                        navigation: MeasureNavigation(jump: .dalSegnoAlCoda), events: [tiedNote]),
                Measure(number: 4, barlineRight: .finalBar, navigation: MeasureNavigation(coda: true), events: [normalNote]),
            ]
        )

        let jsonData = try JSONExporter().export(navSheet)
        let decoded = try JSONExporter.decode(jsonData)
        #expect(decoded.measures[0].navigation?.segno == true)
        #expect(decoded.measures[1].navigation?.toCoda == true)
        #expect(decoded.measures[2].navigation?.jump == .dalSegnoAlCoda)
        #expect(decoded.measures[2].barlineRight?.repeatTimes == 3)
        #expect(decoded.measures[3].navigation?.coda == true)

        let navMIDI = try MIDIExporter(includeChordTrack: false, expandForm: true).export(navSheet)
        #expect(Array(navMIDI.prefix(4)) == [0x4D, 0x54, 0x68, 0x64])
    }

    @Test("Source layoutBreak (.system/.page) round-trips through JSONExporter and drives ABCExporter line breaks")
    func layoutBreakJSONAndABC() throws {
        let wholeC = NoteEvent(tickOffset: 0, durationTicks: 1920, pitch: Pitch(step: .C, octave: 4))
        let sheet = LeadSheet(
            metadata: LeadSheetMetadata(title: "Layout Break Test", tempoBPM: 120),
            measures: [
                Measure(number: 1, clef: .treble, keySignature: .cMajor, timeSignature: .commonTime, rehearsalMark: "A", events: [wholeC]),
                Measure(number: 2, events: [wholeC]),
                Measure(number: 3, rehearsalMark: "B", layoutBreak: .system, events: [wholeC]),
                Measure(number: 4, rehearsalMark: "C", layoutBreak: .page, events: [wholeC]),
            ]
        )

        let jsonData = try JSONExporter().export(sheet)
        let decoded = try JSONExporter.decode(jsonData)
        #expect(decoded.measures[0].layoutBreak == nil)
        #expect(decoded.measures[1].layoutBreak == nil)
        #expect(decoded.measures[2].layoutBreak == .system)
        #expect(decoded.measures[3].layoutBreak == .page)

        // Transposition preserves source layout breaks
        let transposed = sheet.transpose(semitones: 2)
        #expect(transposed.measures[2].layoutBreak == .system)
        #expect(transposed.measures[3].layoutBreak == .page)

        // ABCExporter preserves source system/page breaks by default (3 lines: [1,2], [3], [4])
        let abc = ABCExporter(barsPerLine: 4, preserveSourceLayout: true).renderString(sheet)
        let bodyLines = abc.split(separator: "\n").filter { !$0.contains(":") }
        #expect(bodyLines.count == 3)
    }
}
