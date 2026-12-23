import Foundation
import sQorCore

/// Standard MIDI File (SMF Format 1, `480 PPQ`) exporter producing `.mid` binaries.
/// Emits Track 0 (tempo/meter/key meta map), Track 1 (melody with tied notes merged),
/// and optionally Track 2 (piano chord accompaniment).
public struct MIDIExporter: LeadSheetExporter, Sendable {
    public var includeChordTrack: Bool
    public var expandForm: Bool
    public var formOptions: FormOptions
    public var melodyVelocity: UInt8
    public var chordVelocity: UInt8
    public var melodyProgram: UInt8
    public var chordProgram: UInt8

    public var format: ExportFormat { .midi }

    public init(
        includeChordTrack: Bool = true,
        expandForm: Bool = true,
        formOptions: FormOptions = FormOptions(),
        melodyVelocity: UInt8 = 92,
        chordVelocity: UInt8 = 64,
        melodyProgram: UInt8 = 0, // Acoustic Grand Piano
        chordProgram: UInt8 = 4   // Electric Piano 1
    ) {
        self.includeChordTrack = includeChordTrack
        self.expandForm = expandForm
        self.formOptions = formOptions
        self.melodyVelocity = melodyVelocity
        self.chordVelocity = chordVelocity
        self.melodyProgram = melodyProgram
        self.chordProgram = chordProgram
    }

    private struct TimedEvent {
        let tick: Int
        let order: Int // ensures note-offs (0) precede note-ons (1) at same tick
        let bytes: [UInt8]
    }

    public func export(_ leadSheet: LeadSheet) throws -> Data {
        let ppq = UInt16(max(1, min(32767, leadSheet.divisions)))

        var metaEvents: [TimedEvent] = []
        var melodyEvents: [TimedEvent] = []
        var chordEvents: [TimedEvent] = []

        // Track names & program changes
        metaEvents.append(TimedEvent(tick: 0, order: 0, bytes: metaText(type: 0x03, text: leadSheet.metadata.title)))
        melodyEvents.append(TimedEvent(tick: 0, order: 0, bytes: metaText(type: 0x03, text: "Melody")))
        melodyEvents.append(TimedEvent(tick: 0, order: 0, bytes: [0xC0, melodyProgram]))
        chordEvents.append(TimedEvent(tick: 0, order: 0, bytes: metaText(type: 0x03, text: "Chords")))
        chordEvents.append(TimedEvent(tick: 0, order: 0, bytes: [0xC1, chordProgram]))

        // Initial tempo
        if leadSheet.metadata.tempoBPM > 0 {
            metaEvents.append(TimedEvent(tick: 0, order: 0, bytes: tempoMeta(bpm: leadSheet.metadata.tempoBPM)))
        }

        // Precompute effective meter, key, and tempo per physical measure so non-linear jumps
        // restore the exact musical context of the target measure.
        var effTime: [TimeSignature] = []
        var effKey: [KeySignature?] = []
        var effBPM: [Double] = []
        effTime.reserveCapacity(leadSheet.measures.count)
        effKey.reserveCapacity(leadSheet.measures.count)
        effBPM.reserveCapacity(leadSheet.measures.count)
        var scanTime = TimeSignature.commonTime
        var scanKey: KeySignature? = nil
        var scanBPM = leadSheet.metadata.tempoBPM > 0 ? leadSheet.metadata.tempoBPM : 120.0
        for m in leadSheet.measures {
            if let ts = m.timeSignature { scanTime = ts }
            if let ks = m.keySignature { scanKey = ks }
            if let bpm = m.tempoBPM, bpm > 0 { scanBPM = bpm }
            effTime.append(scanTime)
            effKey.append(scanKey)
            effBPM.append(scanBPM)
        }

        let playbackIndices: [Int]
        if expandForm {
            playbackIndices = leadSheet.unfoldForm(options: formOptions).steps.map(\.measureIndex)
        } else {
            playbackIndices = Array(leadSheet.measures.indices)
        }

        // Track ongoing tied notes by MIDI pitch
        var activeTiedNotes: Set<UInt8> = []
        var currentTime: TimeSignature? = nil
        var currentKey: KeySignature? = nil
        var currentBPM: Double? = leadSheet.metadata.tempoBPM > 0 ? leadSheet.metadata.tempoBPM : nil
        var prevMeasureIndex: Int? = nil
        var absBarStart = 0

        // Flatten chord spans across the unfolded score
        var flatChords: [(tick: Int, chord: ChordSymbol)] = []

        for measureIdx in playbackIndices {
            guard measureIdx >= 0 && measureIdx < leadSheet.measures.count else { continue }
            let measure = leadSheet.measures[measureIdx]

            // Close any open tied notes cleanly across non-adjacent repeats / D.S. / Coda jumps
            if let prev = prevMeasureIndex, measureIdx != prev + 1, !activeTiedNotes.isEmpty {
                for midi in activeTiedNotes.sorted() {
                    melodyEvents.append(TimedEvent(tick: absBarStart, order: 1, bytes: [0x80, midi, 0]))
                }
                activeTiedNotes.removeAll()
            }

            let targetTime = effTime[measureIdx]
            if currentTime != targetTime || (prevMeasureIndex == nil && measure.timeSignature != nil) {
                currentTime = targetTime
                metaEvents.append(TimedEvent(tick: absBarStart, order: 0, bytes: timeSigMeta(targetTime)))
            }
            if let targetKey = effKey[measureIdx], targetKey != currentKey {
                currentKey = targetKey
                metaEvents.append(TimedEvent(tick: absBarStart, order: 0, bytes: keySigMeta(targetKey)))
            }
            let targetBPM = effBPM[measureIdx]
            if targetBPM > 0 && (currentBPM == nil || abs((currentBPM ?? 0) - targetBPM) > 0.01) {
                currentBPM = targetBPM
                metaEvents.append(TimedEvent(tick: absBarStart, order: 0, bytes: tempoMeta(bpm: targetBPM)))
            }

            for ce in measure.chords.sorted(by: { $0.tickOffset < $1.tickOffset }) {
                flatChords.append((absBarStart + ce.tickOffset, ce.chord))
            }

            let sortedEvents = measure.events.sorted { $0.tickOffset < $1.tickOffset }
            for ev in sortedEvents where !ev.isGrace {
                guard let primary = ev.pitch else { continue }
                let allPitches = [primary] + ev.extraPitches
                let startTick = absBarStart + ev.tickOffset
                let endTick = startTick + max(1, ev.durationTicks)

                for p in allPitches {
                    let midi = UInt8(max(0, min(127, p.midiNote)))
                    let continuingTie = ev.tieStop && activeTiedNotes.contains(midi)
                    if !continuingTie {
                        melodyEvents.append(TimedEvent(tick: startTick, order: 2, bytes: [0x90, midi, melodyVelocity]))
                    }
                    if ev.tieStart {
                        activeTiedNotes.insert(midi)
                    } else {
                        activeTiedNotes.remove(midi)
                        melodyEvents.append(TimedEvent(tick: endTick, order: 1, bytes: [0x80, midi, 0]))
                    }
                }
            }

            let activeTS = currentTime ?? .commonTime
            let barLen = measure.isPickup
                ? max(1, measure.totalEventTicks)
                : max(activeTS.measureDurationTicks, measure.totalEventTicks)
            absBarStart += barLen
            prevMeasureIndex = measureIdx
        }

        // Close any dangling ties at end of piece
        for midi in activeTiedNotes.sorted() {
            melodyEvents.append(TimedEvent(tick: absBarStart, order: 1, bytes: [0x80, midi, 0]))
        }

        // Build chord accompaniment track
        if includeChordTrack {
            for idx in 0..<flatChords.count {
                let (startTick, chord) = flatChords[idx]
                let endTick = (idx + 1 < flatChords.count) ? flatChords[idx + 1].tick : absBarStart
                guard endTick > startTick, let rootStep = chord.rootStep else { continue }

                let rootMidi = Pitch(step: rootStep, alter: chord.rootAlter, octave: 3).midiNote
                var notes: [UInt8] = chord.voicingIntervals.map { UInt8(max(24, min(96, rootMidi + $0))) }
                if let bassStep = chord.bassStep {
                    let bassMidi = UInt8(max(24, min(60, Pitch(step: bassStep, alter: chord.bassAlter, octave: 2).midiNote)))
                    if !notes.contains(bassMidi) {
                        notes.insert(bassMidi, at: 0)
                    }
                }
                for n in notes {
                    chordEvents.append(TimedEvent(tick: startTick, order: 2, bytes: [0x91, n, chordVelocity]))
                    chordEvents.append(TimedEvent(tick: endTick, order: 1, bytes: [0x81, n, 0]))
                }
            }
        }

        var tracks: [Data] = [
            encodeTrack(metaEvents),
            encodeTrack(melodyEvents),
        ]
        if includeChordTrack {
            tracks.append(encodeTrack(chordEvents))
        }

        var out = Data()
        // Header chunk "MThd"
        out.append(contentsOf: [0x4D, 0x54, 0x68, 0x64])
        out.appendBE(UInt32(6))
        out.appendBE(UInt16(1))                 // Format 1
        out.appendBE(UInt16(tracks.count))
        out.appendBE(ppq)

        for track in tracks {
            out.append(track)
        }
        return out
    }

    private func encodeTrack(_ events: [TimedEvent]) -> Data {
        let sorted = events.sorted { a, b in
            if a.tick != b.tick { return a.tick < b.tick }
            return a.order < b.order
        }
        var body = Data()
        var lastTick = 0
        for ev in sorted {
            let delta = max(0, ev.tick - lastTick)
            appendVLQ(delta, to: &body)
            body.append(contentsOf: ev.bytes)
            lastTick = ev.tick
        }
        // End of Track meta event
        appendVLQ(0, to: &body)
        body.append(contentsOf: [0xFF, 0x2F, 0x00])

        var chunk = Data()
        chunk.append(contentsOf: [0x4D, 0x54, 0x72, 0x6B]) // "MTrk"
        chunk.appendBE(UInt32(body.count))
        chunk.append(body)
        return chunk
    }

    private func metaText(type: UInt8, text: String) -> [UInt8] {
        let utf8 = Array(text.utf8)
        var bytes: [UInt8] = [0xFF, type]
        var vlq = Data()
        appendVLQ(utf8.count, to: &vlq)
        bytes.append(contentsOf: vlq)
        bytes.append(contentsOf: utf8)
        return bytes
    }

    private func tempoMeta(bpm: Double) -> [UInt8] {
        let usPerQuarter = max(1, Int((60_000_000.0 / bpm).rounded()))
        return [
            0xFF, 0x51, 0x03,
            UInt8((usPerQuarter >> 16) & 0xFF),
            UInt8((usPerQuarter >> 8) & 0xFF),
            UInt8(usPerQuarter & 0xFF),
        ]
    }

    private func timeSigMeta(_ ts: TimeSignature) -> [UInt8] {
        let denomPow = UInt8(max(0, Int(log2(Double(max(1, ts.beatType))).rounded())))
        return [0xFF, 0x58, 0x04, UInt8(min(255, ts.beats)), denomPow, 24, 8]
    }

    private func keySigMeta(_ ks: KeySignature) -> [UInt8] {
        let sf = UInt8(bitPattern: Int8(max(-7, min(7, ks.fifths))))
        let mi: UInt8 = ks.mode == .minor ? 1 : 0
        return [0xFF, 0x59, 0x02, sf, mi]
    }

    private func appendVLQ(_ value: Int, to data: inout Data) {
        var v = max(0, value)
        var buffer: [UInt8] = [UInt8(v & 0x7F)]
        v >>= 7
        while v > 0 {
            buffer.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        data.append(contentsOf: buffer.reversed())
    }
}

private extension Data {
    mutating func appendBE(_ value: UInt16) {
        var v = value.bigEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendBE(_ value: UInt32) {
        var v = value.bigEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
