import Foundation
import Testing
@testable import sQorLeadSheet

@Suite("LeadSheet IR, ChordParser, and Transposition")
struct LeadSheetIRTests {
    @Test("Pitch MIDI & parsing invariants")
    func pitchParsingAndMIDI() {
        #expect(Pitch(step: .C, octave: 4).midiNote == 60)
        #expect(Pitch(step: .A, octave: 4).midiNote == 69)
        #expect(Pitch.parse("F#4") == Pitch(step: .F, alter: 1, octave: 4))
        #expect(Pitch.parse("Bb3") == Pitch(step: .B, alter: -1, octave: 3))
        #expect(Pitch.parse("Ebb4") == Pitch(step: .E, alter: -2, octave: 4))
        #expect(Pitch.parse("F#4")?.name == "F#4")
        #expect(Pitch.parse("Bb3")?.name == "Bb3")
    }

    @Test("ChordParser handles jazz, slash, 6/9, Unicode, and N.C. symbols")
    func chordParsing() {
        let c1 = ChordParser.parse("D7b9/F#")
        #expect(c1.rootStep == .D)
        #expect(c1.rootAlter == 0)
        #expect(c1.quality == .dominant)
        #expect(c1.bassStep == .F)
        #expect(c1.bassAlter == 1)
        #expect(c1.degrees.contains(ChordDegree(value: 9, alter: -1, type: .add)))

        let c2 = ChordParser.parse("G6/9")
        #expect(c2.rootStep == .G)
        #expect(c2.quality == .sixth)
        #expect(c2.bassStep == nil) // "6/9" must not misparse "9" as slash bass

        let c3 = ChordParser.parse("Bø")
        #expect(c3.rootStep == .B)
        #expect(c3.quality == .halfDiminished)

        let c4 = ChordParser.parse("B♭Δ7")
        #expect(c4.rootStep == .B)
        #expect(c4.rootAlter == -1)
        #expect(c4.quality == .majorSeventh)

        let c5 = ChordParser.parse("Fma7")
        #expect(c5.quality == .majorSeventh)
        let c6 = ChordParser.parse("Gmi7")
        #expect(c6.quality == .minorSeventh)
        let c7 = ChordParser.parse("Emi7b5")
        #expect(c7.quality == .halfDiminished)
        let c8 = ChordParser.parse("Ab07(b13)")
        #expect(c8.quality == .diminishedSeventh)
        #expect(c8.degrees.contains(where: { $0.value == 13 && $0.alter == -1 }))
        let c9 = ChordParser.parse("F°7")
        #expect(c9.quality == .diminishedSeventh)

        let nc = ChordParser.parse("N.C.")
        #expect(nc.isNoChord)
        #expect(nc.rootStep == nil)
        #expect(nc.quality == .none)
    }

    @Test("LeadSheet.transpose(semitones:) transposes keys, melody, and slash chords tonally")
    func transposition() {
        let demo = LeadSheet.sampleDemo() // Key: G major (1 sharp)

        // +2 semitones: G major -> A major (3 sharps)
        let up2 = demo.transpose(semitones: 2)
        #expect(up2.measures[0].keySignature == KeySignature(fifths: 3, mode: .major))
        // Pickup D4 -> E4
        #expect(up2.measures[0].events[0].pitch == Pitch(step: .E, octave: 4))
        // Bar 1 chords: Gmaj7 -> Amaj7, Em7 -> F#m7
        #expect(up2.measures[1].chords[0].chord.symbol == "Amaj7")
        #expect(up2.measures[1].chords[1].chord.symbol == "F#m7")
        // Bar 2 slash chord: D7b9/F# -> E7b9/G#
        #expect(up2.measures[2].chords[1].chord.symbol == "E7b9/G#")
        // Bar 2 accidental Eb5 -> F5 (natural in A major -> explicit natural accidental)
        #expect(up2.measures[2].events.last?.pitch == Pitch(step: .F, alter: 0, octave: 5))
        #expect(up2.measures[2].events.last?.accidentalDisplay == .natural)

        // -2 semitones: G major -> F major (1 flat)
        let down2 = demo.transpose(semitones: -2)
        #expect(down2.measures[0].keySignature == KeySignature(fifths: -1, mode: .major))
        #expect(down2.measures[1].chords[0].chord.symbol == "Fmaj7")
        #expect(down2.measures[1].chords[1].chord.symbol == "Dm7")
        #expect(down2.measures[2].chords[1].chord.symbol == "C7b9/E")

        // Round-trip +5 then -5 preserves every MIDI pitch exactly
        let roundTrip = demo.transpose(semitones: 5).transpose(semitones: -5)
        let origMIDIs = demo.measures.flatMap(\.events).compactMap { $0.pitch?.midiNote }
        let rtMIDIs = roundTrip.measures.flatMap(\.events).compactMap { $0.pitch?.midiNote }
        #expect(origMIDIs == rtMIDIs)
        #expect(roundTrip.measures[0].keySignature == demo.measures[0].keySignature)
    }

    @Test("Public sQorLeadSheet types conform to Sendable under Swift 6 language mode")
    func sendableConformances() {
        func requireSendable<T: Sendable>(_: T.Type) {}
        requireSendable(LeadSheet.self)
        requireSendable(LeadSheetDetector.self)
        requireSendable(LeadSheetRecognizer.self)
        requireSendable(LeadSheetSlicer.self)
        requireSendable(VisionChordsLyrics.self)
        requireSendable(MusicXMLExporter.self)
        requireSendable(MIDIExporter.self)
        requireSendable(JSONExporter.self)
        requireSendable(ABCExporter.self)
        requireSendable(ChordProExporter.self)
    }
}
