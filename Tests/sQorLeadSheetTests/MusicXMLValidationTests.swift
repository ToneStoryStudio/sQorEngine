import Foundation
import Testing
@testable import sQorLeadSheet

@Suite("MusicXML 4.0 Automated xmllint XSD Verification")
struct MusicXMLValidationTests {
    private var schemaDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("schemas/musicxml-4.0")
    }

    private func validateWithXMLLint(xmlData: Data, schemaFilename: String = "musicxml.xsd") throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sqor-xml-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let xmlURL = tmpDir.appendingPathComponent("test.xml")
        try xmlData.write(to: xmlURL)

        let schemaURL = schemaDir.appendingPathComponent(schemaFilename)
        let catalogURL = schemaDir.appendingPathComponent("catalog.xml")
        #expect(FileManager.default.fileExists(atPath: schemaURL.path), "Missing XSD schema at \(schemaURL.path)")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/xmllint")
        proc.arguments = ["--nonet", "--noout", "--schema", schemaURL.path, xmlURL.path]
        var env = ProcessInfo.processInfo.environment
        env["XML_CATALOG_FILES"] = catalogURL.path
        proc.environment = env

        let stderrPipe = Pipe()
        proc.standardError = stderrPipe
        proc.standardOutput = Pipe()

        try proc.run()
        proc.waitUntilExit()

        let stderrText = String(decoding: stderrPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(proc.terminationStatus == 0, "xmllint validation failed:\n\(stderrText)")
    }

    @Test("Sample demo LeadSheet validates cleanly against W3C MusicXML 4.0 XSD")
    func validateSampleDemo() throws {
        let xml = try MusicXMLExporter(compressed: false).export(LeadSheet.sampleDemo())
        try validateWithXMLLint(xmlData: xml)
    }

    @Test("Transposed LeadSheets (+2, -3, +1) validate cleanly against MusicXML 4.0 XSD")
    func validateTransposedScores() throws {
        let demo = LeadSheet.sampleDemo()
        for semitones in [2, -3, 1, -5] {
            let transposed = demo.transpose(semitones: semitones)
            let xml = try MusicXMLExporter(compressed: false).export(transposed)
            try validateWithXMLLint(xmlData: xml)
        }
    }

    @Test("Complex notation (bass clef, mid-note harmony offset, N.C., grace note, double-stop, double-flat, slurs) validates against XSD")
    func validateComplexEdgeCases() throws {
        let sheet = LeadSheet(
            metadata: LeadSheetMetadata(
                title: "Edge Case & Verification <Suite>",
                composer: "Test & Co.",
                arranger: "sQor",
                tempoBPM: 96
            ),
            measures: [
                Measure(
                    number: 1,
                    clef: .bass,
                    keySignature: KeySignature(fifths: -3, mode: .minor),
                    timeSignature: .cutTime,
                    chords: [
                        ChordEvent(tickOffset: 0, symbol: "Cm9"),
                        ChordEvent(tickOffset: 480, symbol: "N.C."), // mid-note offset inside whole note!
                    ],
                    events: [
                        NoteEvent(
                            tickOffset: 0,
                            durationTicks: 120,
                            pitch: Pitch(step: .B, alter: -1, octave: 2),
                            isGrace: true
                        ),
                        NoteEvent(
                            tickOffset: 0,
                            durationTicks: 1920,
                            pitch: Pitch(step: .C, octave: 3),
                            extraPitches: [Pitch(step: .G, octave: 3)],
                            slurStart: true,
                            lyrics: [LyricSyllable(verse: 1, text: "Hold", syllabic: .single, extend: true)],
                            articulations: [.accent, .tenuto]
                        ),
                    ]
                ),
                Measure(
                    number: 2,
                    clef: .treble8vb,
                    keySignature: KeySignature(fifths: 4, mode: .major),
                    timeSignature: .threeFour,
                    barlineRight: .finalBar,
                    chords: [
                        ChordEvent(tickOffset: 0, symbol: "Eaug7/G#"),
                    ],
                    events: [
                        NoteEvent(
                            tickOffset: 0,
                            durationTicks: 1440,
                            pitch: Pitch(step: .B, alter: -2, octave: 3),
                            accidentalDisplay: .doubleFlat,
                            slurStop: true,
                            articulations: [.staccato, .fermata]
                        ),
                    ]
                ),
            ]
        )

        let xml = try MusicXMLExporter(compressed: false).export(sheet)
        let xmlString = String(decoding: xml, as: UTF8.self)
        #expect(xmlString.contains("<offset>480</offset>"))
        #expect(xmlString.contains("<accidental>flat-flat</accidental>"))
        #expect(xmlString.contains("<clef-octave-change>-1</clef-octave-change>"))
        #expect(xmlString.contains("Edge Case &amp; Verification &lt;Suite&gt;"))

        try validateWithXMLLint(xmlData: xml)
    }

    @Test("Compressed .mxl container unzips cleanly and both container.xml & score.musicxml pass XSD")
    func validateMXLContainer() throws {
        let mxlData = try MusicXMLExporter(compressed: true).export(LeadSheet.sampleDemo())

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sqor-mxl-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let mxlURL = tmpDir.appendingPathComponent("demo.mxl")
        try mxlData.write(to: mxlURL)

        let extractDir = tmpDir.appendingPathComponent("extracted")
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-q", mxlURL.path, "-d", extractDir.path]
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0, "unzip failed on generated .mxl archive")

        let containerData = try Data(contentsOf: extractDir.appendingPathComponent("META-INF/container.xml"))
        let scoreData = try Data(contentsOf: extractDir.appendingPathComponent("score.musicxml"))

        try validateWithXMLLint(xmlData: containerData, schemaFilename: "container.xsd")
        try validateWithXMLLint(xmlData: scoreData, schemaFilename: "musicxml.xsd")
    }

    @Test("Song form navigation (Segno, Coda, To Coda, Fine, D.S. al Coda, multi-bar voltas, repeatTimes) validates against XSD")
    func validateSongFormNavigation() throws {
        let quarterC = NoteEvent(tickOffset: 0, durationTicks: 1920, pitch: Pitch(step: .C, octave: 4))
        let sheet = LeadSheet(
            metadata: LeadSheetMetadata(title: "Form XSD Verification", tempoBPM: 120),
            measures: [
                Measure(
                    number: 1,
                    clef: .treble,
                    keySignature: .cMajor,
                    timeSignature: .commonTime,
                    barlineLeft: .repeatStart,
                    navigation: MeasureNavigation(segno: true),
                    events: [quarterC]
                ),
                Measure(
                    number: 2,
                    ending: VoltaEnding(numbers: [1, 2], startType: .start, endType: nil),
                    navigation: MeasureNavigation(toCoda: true),
                    events: [quarterC]
                ),
                Measure(
                    number: 3,
                    barlineRight: Barline(style: .lightHeavy, repeatDirection: .backward, repeatTimes: 3),
                    ending: VoltaEnding(numbers: [1, 2], startType: nil, endType: .stop),
                    events: [quarterC]
                ),
                Measure(
                    number: 4,
                    ending: VoltaEnding(numbers: [3], startType: .start, endType: .discontinue),
                    navigation: MeasureNavigation(fine: true),
                    events: [quarterC]
                ),
                Measure(
                    number: 5,
                    barlineRight: .doubleBar,
                    navigation: MeasureNavigation(jump: .dalSegnoAlCoda),
                    events: [quarterC]
                ),
                Measure(
                    number: 6,
                    barlineRight: .finalBar,
                    navigation: MeasureNavigation(coda: true),
                    events: [quarterC]
                ),
            ]
        )

        let xml = try MusicXMLExporter(compressed: false).export(sheet)
        let xmlStr = String(decoding: xml, as: UTF8.self)
        #expect(xmlStr.contains("<segno/>"))
        #expect(xmlStr.contains(#"<sound segno="segno"/>"#))
        #expect(xmlStr.contains("<coda/>"))
        #expect(xmlStr.contains(#"<sound coda="coda"/>"#))
        #expect(xmlStr.contains(#"<sound tocoda="coda"/>"#))
        #expect(xmlStr.contains(#"<sound fine="yes"/>"#))
        #expect(xmlStr.contains(#"<sound dalsegno="segno"/>"#))
        #expect(xmlStr.contains(#"times="3""#))

        try validateWithXMLLint(xmlData: xml)
    }

    @Test("Source layout breaks (<print new-system> / <print new-page>) validate against W3C MusicXML 4.0 XSD")
    func validateSourceLayoutBreaks() throws {
        let wholeC = NoteEvent(tickOffset: 0, durationTicks: 1920, pitch: Pitch(step: .C, octave: 4))
        let sheet = LeadSheet(
            metadata: LeadSheetMetadata(
                title: "Layout Breaks XSD",
                tempoBPM: 120,
                sourceLayout: SourcePageLayout(staffHeightMM: 5.6, pageWidthMM: 210.0, pageHeightMM: 297.0, horizontalMarginMM: 10.0)
            ),
            measures: [
                Measure(number: 1, clef: .treble, keySignature: .cMajor, timeSignature: .commonTime, rehearsalMark: "A", events: [wholeC]),
                Measure(number: 2, events: [wholeC]),
                Measure(number: 3, rehearsalMark: "B", layoutBreak: .system, events: [wholeC]),
                Measure(number: 4, rehearsalMark: "C", layoutBreak: .page, events: [wholeC]),
            ]
        )

        let preserved = try MusicXMLExporter(compressed: false, preserveSourceLayout: true).export(sheet)
        let preservedStr = String(decoding: preserved, as: UTF8.self)
        #expect(preservedStr.contains(#"<print new-system="yes"/>"#))
        #expect(preservedStr.contains(#"<print new-page="yes"/>"#))
        try validateWithXMLLint(xmlData: preserved)

        let reflowed = try MusicXMLExporter(compressed: false, preserveSourceLayout: false).export(sheet)
        let reflowedStr = String(decoding: reflowed, as: UTF8.self)
        #expect(!reflowedStr.contains("<print"))
        try validateWithXMLLint(xmlData: reflowed)
    }
}
