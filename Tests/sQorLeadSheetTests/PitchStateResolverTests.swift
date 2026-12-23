import Testing
@testable import sQorLeadSheet

@Suite("PitchStateResolver (dy/10px, Clefs, Key Sig, Bar Accidentals, Ties)")
struct PitchStateResolverTests {
    @Test("Resolves dy/10px diatonic steps on treble and bass clefs")
    func dyDiatonicSteps() {
        // Treble middle line (y=160) = B4.
        // 1 step up (y=150) = C5; 2 steps down (y=180) = G4; 6 steps down (y=220) = C4 (middle C).
        var treble = PitchStateResolver(clef: .treble, keySignature: .cMajor, middleLineY: 160.0)
        #expect(treble.resolve(DetectedNotehead(centerY: 160.0)).pitch == Pitch(step: .B, octave: 4))
        #expect(treble.resolve(DetectedNotehead(centerY: 150.0)).pitch == Pitch(step: .C, octave: 5))
        #expect(treble.resolve(DetectedNotehead(centerY: 180.0)).pitch == Pitch(step: .G, octave: 4))
        #expect(treble.resolve(DetectedNotehead(centerY: 220.0)).pitch == Pitch(step: .C, octave: 4))

        // Bass middle line (y=160) = D3. 4 steps up (y=120) = A3; 2 steps down (y=180) = B2.
        var bass = PitchStateResolver(clef: .bass, keySignature: KeySignature(fifths: -1), middleLineY: 160.0)
        #expect(bass.resolve(DetectedNotehead(centerY: 160.0)).pitch == Pitch(step: .D, octave: 3))
        #expect(bass.resolve(DetectedNotehead(centerY: 180.0)).pitch == Pitch(step: .B, alter: -1, octave: 2))
    }

    @Test("Bar accidentals persist within measure and reset at barline")
    func barAccidentalPersistenceAndReset() {
        var resolver = PitchStateResolver(clef: .treble, keySignature: KeySignature(fifths: 1), middleLineY: 160.0)
        // F5 is 4 steps above B4 -> y = 120. In G major, default F5 is F#5.
        let r1 = resolver.resolve(DetectedNotehead(centerY: 120.0))
        #expect(r1.pitch == Pitch(step: .F, alter: 1, octave: 5))
        #expect(r1.accidentalDisplay == nil)

        // Explicit natural cancels F#5 to F5 for the rest of the bar
        let r2 = resolver.resolve(DetectedNotehead(centerY: 120.0, explicitAccidental: .natural))
        #expect(r2.pitch == Pitch(step: .F, alter: 0, octave: 5))
        #expect(r2.accidentalDisplay == .natural)

        // Subsequent F5 in same bar stays natural
        let r3 = resolver.resolve(DetectedNotehead(centerY: 120.0))
        #expect(r3.pitch == Pitch(step: .F, alter: 0, octave: 5))
        #expect(r3.accidentalDisplay == nil)

        // After barline reset, F5 reverts to key signature F#5
        resolver.resetMeasure()
        let r4 = resolver.resolve(DetectedNotehead(centerY: 120.0))
        #expect(r4.pitch == Pitch(step: .F, alter: 1, octave: 5))
    }

    @Test("Tied accidental carries across barline without altering subsequent untied notes")
    func tiedAccidentalAcrossBarline() {
        var resolver = PitchStateResolver(clef: .treble, keySignature: .cMajor, middleLineY: 160.0)
        // C5 (y=150) gets C#5 and starts a tie across the barline
        let start = resolver.resolve(DetectedNotehead(centerY: 150.0, explicitAccidental: .sharp, startsTie: true))
        #expect(start.pitch == Pitch(step: .C, alter: 1, octave: 5))

        resolver.resetMeasure()

        // Tied arrival in next bar inherits C#5
        let arrival = resolver.resolve(DetectedNotehead(centerY: 150.0, isTieContinuation: true))
        #expect(arrival.pitch == Pitch(step: .C, alter: 1, octave: 5))

        // Next untied C5 in the new bar reverts to C natural (key sig)
        let afterTie = resolver.resolve(DetectedNotehead(centerY: 150.0))
        #expect(afterTie.pitch == Pitch(step: .C, alter: 0, octave: 5))
    }
}
