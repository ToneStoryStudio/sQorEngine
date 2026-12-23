import Foundation

/// Tonal-aware chromatic transposition for `KeySignature`, `Pitch`, `ChordSymbol`, and `LeadSheet`.
public extension KeySignature {
    /// Transposes the key signature by `semitones`, wrapping around the circle of fifths
    /// to the simplest enharmonic spelling (preferring -6...6; e.g. Db major over C# major).
    func transposed(bySemitones semitones: Int) -> KeySignature {
        let delta = ((semitones % 12) + 12) % 12
        if delta == 0 { return self }

        // Each +1 semitone corresponds to +7 (or -5) steps on the circle of fifths.
        let rawFifths = fifths + delta * 7
        // Normalize to -6...6 (preferring Db(-5), Gb(-6)/F#(+6), Eb(-3), Bb(-2), Ab(-4)).
        var normalized = ((rawFifths + 6) % 12 + 12) % 12 - 6
        if normalized == -6 && fifths > 0 {
            normalized = 6
        }
        return KeySignature(fifths: normalized, mode: mode)
    }
}

/// Exact tonal interval (diatonic steps + chromatic semitones) between two pitch classes / keys.
struct TonalInterval {
    let diatonicSteps: Int
    let semitones: Int

    /// Computes the exact musical interval from `oldKey` tonic to `newKey` tonic
    /// matching `semitones` (e.g. C major +2 -> D major = (+1 diatonic, +2 semitones);
    /// C major +1 -> Db major = (+1 diatonic, +1 semitone)).
    static func between(oldKey: KeySignature, newKey: KeySignature, semitones: Int) -> TonalInterval {
        let oldTonic = oldKey.tonic
        let newTonic = newKey.tonic

        let octaveShift = Int(floor(Double(semitones) / 12.0))
        let remSemis = semitones - octaveShift * 12 // 0...11

        // Find diatonic step delta in 0...6 from oldTonic.step to newTonic.step.
        var stepDelta = (newTonic.step.rawValue - oldTonic.step.rawValue + 7) % 7
        // Check if stepDelta matches the chromatic distance within +/-2 alterations.
        let naturalDelta = (newTonic.step.naturalSemitone - oldTonic.step.naturalSemitone + 12) % 12
        let actualPitchClassDelta = ((naturalDelta + newTonic.alter - oldTonic.alter) % 12 + 12) % 12

        if actualPitchClassDelta != remSemis {
            // Fallback: pick nearest diatonic step for this chromatic offset.
            let defaultSteps = [0, 1, 1, 2, 2, 3, 4, 4, 5, 5, 6, 6]
            stepDelta = defaultSteps[remSemis]
        }

        // Handle edge case where e.g. B -> C (+1 semitone) wraps octave upward vs C -> B (-1).
        var totalDiatonic = octaveShift * 7 + stepDelta
        // Verify resulting alteration on the tonic isn't off by an octave.
        let testOld = Pitch(step: oldTonic.step, alter: oldTonic.alter, octave: 4)
        let testNewDiatonic = testOld.diatonicIndex + totalDiatonic
        let testNew = Pitch(diatonicIndex: testNewDiatonic, alter: 0)
        let diff = (testOld.midiNote + semitones) - testNew.midiNote
        if diff > 6 {
            totalDiatonic += 7
        } else if diff < -6 {
            totalDiatonic -= 7
        }

        return TonalInterval(diatonicSteps: totalDiatonic, semitones: semitones)
    }

    func apply(to pitch: Pitch, preferFlats: Bool) -> Pitch {
        let targetMidi = pitch.midiNote + semitones
        let targetDiatonic = pitch.diatonicIndex + diatonicSteps
        let basePitch = Pitch(diatonicIndex: targetDiatonic, alter: 0)
        let neededAlter = targetMidi - basePitch.midiNote

        // Avoid awkward triple/double accidentals when a clean enharmonic exists.
        if abs(neededAlter) <= 1 {
            return Pitch(step: basePitch.step, alter: neededAlter, octave: basePitch.octave)
        }
        return Pitch(midiNote: targetMidi, preferFlats: preferFlats)
    }

    func apply(toPitchClass step: PitchStep, alter: Int, preferFlats: Bool) -> (PitchStep, Int) {
        let p = Pitch(step: step, alter: alter, octave: 4)
        let transposed = apply(to: p, preferFlats: preferFlats)
        return (transposed.step, transposed.alter)
    }
}

public extension Pitch {
    /// Transposes a pitch by `semitones` using a sharp or flat enharmonic preference.
    func transposed(bySemitones semitones: Int, preferFlats: Bool = false) -> Pitch {
        if semitones == 0 { return self }
        return Pitch(midiNote: midiNote + semitones, preferFlats: preferFlats)
    }
}

public extension ChordSymbol {
    /// Transposes root and optional slash-bass of this chord symbol by `semitones`.
    func transposed(bySemitones semitones: Int, preferFlats: Bool = false) -> ChordSymbol {
        guard semitones != 0, let root = rootStep else { return self }
        let newRootPitch = Pitch(step: root, alter: rootAlter, octave: 4)
            .transposed(bySemitones: semitones, preferFlats: preferFlats)

        var newBassStep: PitchStep?
        var newBassAlter = 0
        if let bass = bassStep {
            let nb = Pitch(step: bass, alter: bassAlter, octave: 3)
                .transposed(bySemitones: semitones, preferFlats: preferFlats)
            newBassStep = nb.step
            newBassAlter = nb.alter
        }

        var copy = self
        copy.rootStep = newRootPitch.step
        copy.rootAlter = newRootPitch.alter
        copy.bassStep = newBassStep
        copy.bassAlter = newBassAlter
        copy.symbol = copy.formattedSymbol
        return copy
    }

    internal func transposed(using interval: TonalInterval, preferFlats: Bool) -> ChordSymbol {
        guard interval.semitones != 0, let root = rootStep else { return self }
        let (nrStep, nrAlter) = interval.apply(toPitchClass: root, alter: rootAlter, preferFlats: preferFlats)

        var newBassStep: PitchStep?
        var newBassAlter = 0
        if let bass = bassStep {
            let (nbStep, nbAlter) = interval.apply(toPitchClass: bass, alter: bassAlter, preferFlats: preferFlats)
            newBassStep = nbStep
            newBassAlter = nbAlter
        }

        var copy = self
        copy.rootStep = nrStep
        copy.rootAlter = nrAlter
        copy.bassStep = newBassStep
        copy.bassAlter = newBassAlter
        copy.symbol = copy.formattedSymbol
        return copy
    }
}

public extension LeadSheet {
    /// Returns a new `LeadSheet` transposed by `semitones` (positive = up, negative = down).
    /// Key signatures, melody pitches, cue pitches, and chord symbols (including slash basses)
    /// are transposed consistently with musical enharmonic spelling.
    func transpose(semitones: Int) -> LeadSheet {
        guard semitones != 0 else { return self }

        var result = self
        var currentOldKey = KeySignature.cMajor
        var currentNewKey = currentOldKey.transposed(bySemitones: semitones)
        var currentInterval = TonalInterval.between(oldKey: currentOldKey, newKey: currentNewKey, semitones: semitones)

        result.measures = measures.map { measure in
            var m = measure
            if let oldKey = measure.keySignature {
                currentOldKey = oldKey
                currentNewKey = oldKey.transposed(bySemitones: semitones)
                currentInterval = TonalInterval.between(oldKey: currentOldKey, newKey: currentNewKey, semitones: semitones)
                m.keySignature = currentNewKey
            }

            let preferFlats = currentNewKey.prefersFlats

            m.chords = measure.chords.map { ce in
                ChordEvent(
                    tickOffset: ce.tickOffset,
                    chord: ce.chord.transposed(using: currentInterval, preferFlats: preferFlats)
                )
            }

            // Track accidental state per measure so explicit accidentals remain accurate.
            var activeAlterByDiatonic: [Int: Int] = [:]

            m.events = measure.events.map { ev in
                var newEv = ev
                if let p = ev.pitch {
                    let tp = currentInterval.apply(to: p, preferFlats: preferFlats)
                    newEv.pitch = tp

                    let expectedAlter = activeAlterByDiatonic[tp.diatonicIndex]
                        ?? currentNewKey.alteration(for: tp.step)
                    if tp.alter != expectedAlter {
                        newEv.accidentalDisplay = Accidental(alter: tp.alter)
                        activeAlterByDiatonic[tp.diatonicIndex] = tp.alter
                    } else {
                        newEv.accidentalDisplay = nil
                    }
                }
                if !ev.extraPitches.isEmpty {
                    newEv.extraPitches = ev.extraPitches.map {
                        currentInterval.apply(to: $0, preferFlats: preferFlats)
                    }
                }
                return newEv
            }

            return m
        }

        return result
    }
}
