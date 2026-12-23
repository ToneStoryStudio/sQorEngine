import Foundation
import sQorCore

/// Flat, LLM- and vibe-coder-friendly JSON exporter (`sQorLeadSheet v1`).
public struct JSONExporter: LeadSheetExporter, Sendable {
    public var prettyPrinted: Bool

    public var format: ExportFormat { .json }

    public init(prettyPrinted: Bool = true) {
        self.prettyPrinted = prettyPrinted
    }

    // MARK: - Flat v1 Wire Schema

    public struct Document: Codable, Sendable, Equatable {
        public var schemaVersion: String
        public var divisions: Int
        public var title: String
        public var subtitle: String?
        public var composer: String?
        public var lyricist: String?
        public var arranger: String?
        public var tempoBPM: Double
        public var style: String?
        public var swing: Bool
        public var key: String
        public var timeSignature: String
        public var unfoldedBars: [Int]?
        public var measures: [MeasureDTO]
    }

    public struct NavigationDTO: Codable, Sendable, Equatable {
        public var segno: Bool?
        public var coda: Bool?
        public var toCoda: Bool?
        public var fine: Bool?
        public var jump: String?
    }

    public struct MeasureDTO: Codable, Sendable, Equatable {
        public var bar: Int
        public var isPickup: Bool?
        public var rehearsal: String?
        public var clef: String?
        public var key: KeyDTO?
        public var timeSignature: String?
        public var tempoBPM: Double?
        public var repeatStart: Bool?
        public var repeatEnd: Bool?
        public var repeatTimes: Int?
        public var barlineRight: String?
        public var ending: [Int]?
        public var endingStart: Bool?
        public var endingEnd: Bool?
        public var navigation: NavigationDTO?
        public var layoutBreak: String?
        public var chords: [ChordDTO]
        public var notes: [NoteDTO]
    }

    public struct KeyDTO: Codable, Sendable, Equatable {
        public var fifths: Int
        public var mode: String
        public var name: String
    }

    public struct ChordDTO: Codable, Sendable, Equatable {
        public var beat: Double
        public var tick: Int
        public var symbol: String
        public var root: String?
        public var quality: String
        public var bass: String?
    }

    public struct NoteDTO: Codable, Sendable, Equatable {
        public var beat: Double
        public var tick: Int
        public var durationBeats: Double
        public var durationTicks: Int
        public var pitch: String?
        public var midi: Int?
        public var extraPitches: [String]?
        public var rest: Bool?
        public var tieStart: Bool?
        public var tieStop: Bool?
        public var tuplet: String?
        public var lyric: String?
        public var lyricSyllabic: String?
        public var articulations: [String]?
    }

    public func makeDocument(from leadSheet: LeadSheet) -> Document {
        let initialKey = leadSheet.measures.compactMap(\.keySignature).first ?? .cMajor
        let initialTime = leadSheet.measures.compactMap(\.timeSignature).first ?? .commonTime

        let measureDTOs: [MeasureDTO] = leadSheet.measures.map { m in
            let chordDTOs = m.chords.sorted { $0.tickOffset < $1.tickOffset }.map { ce in
                ChordDTO(
                    beat: round3(ce.beat),
                    tick: ce.tickOffset,
                    symbol: ce.chord.symbol,
                    root: ce.chord.rootStep.map { ChordSymbol.formatPitchClass(step: $0, alter: ce.chord.rootAlter) },
                    quality: ce.chord.quality.rawValue,
                    bass: ce.chord.bassStep.map { ChordSymbol.formatPitchClass(step: $0, alter: ce.chord.bassAlter) }
                )
            }
            let noteDTOs = m.events.sorted { $0.tickOffset < $1.tickOffset }.map { ev in
                let firstLyric = ev.lyrics.sorted { $0.verse < $1.verse }.first
                return NoteDTO(
                    beat: round3(ev.beat),
                    tick: ev.tickOffset,
                    durationBeats: round3(ev.durationBeats),
                    durationTicks: ev.durationTicks,
                    pitch: ev.pitch?.name,
                    midi: ev.pitch?.midiNote,
                    extraPitches: ev.extraPitches.isEmpty ? nil : ev.extraPitches.map(\.name),
                    rest: ev.isRest ? true : nil,
                    tieStart: ev.tieStart ? true : nil,
                    tieStop: ev.tieStop ? true : nil,
                    tuplet: ev.tuplet.map { "\($0.actualNotes):\($0.normalNotes)" },
                    lyric: firstLyric?.text,
                    lyricSyllabic: firstLyric.flatMap { $0.syllabic == .single ? nil : $0.syllabic.rawValue },
                    articulations: ev.articulations.isEmpty ? nil : ev.articulations.map(\.rawValue)
                )
            }

            let navDTO: NavigationDTO?
            if let nav = m.navigation, !nav.isEmpty {
                navDTO = NavigationDTO(
                    segno: nav.segno ? true : nil,
                    coda: nav.coda ? true : nil,
                    toCoda: nav.toCoda ? true : nil,
                    fine: nav.fine ? true : nil,
                    jump: nav.jump?.rawValue
                )
            } else {
                navDTO = nil
            }

            return MeasureDTO(
                bar: m.number,
                isPickup: m.isPickup ? true : nil,
                rehearsal: m.rehearsalMark,
                clef: m.clef?.rawValue,
                key: m.keySignature.map { KeyDTO(fifths: $0.fifths, mode: $0.mode.rawValue, name: $0.displayName) },
                timeSignature: m.timeSignature?.displayString,
                tempoBPM: m.tempoBPM,
                repeatStart: m.barlineLeft?.repeatDirection == .forward ? true : nil,
                repeatEnd: m.barlineRight?.repeatDirection == .backward ? true : nil,
                repeatTimes: m.barlineRight?.repeatTimes,
                barlineRight: m.barlineRight?.style.rawValue,
                ending: m.ending?.numbers,
                endingStart: m.ending.map { $0.startType == .start },
                endingEnd: m.ending.map { $0.endType == .stop || $0.endType == .discontinue },
                navigation: navDTO,
                layoutBreak: m.layoutBreak?.rawValue,
                chords: chordDTOs,
                notes: noteDTOs
            )
        }

        let timeline = leadSheet.unfoldForm()
        let unfoldedBars: [Int]? = timeline.hasNonLinearForm
            ? timeline.steps.compactMap { step in
                (step.measureIndex >= 0 && step.measureIndex < leadSheet.measures.count)
                    ? leadSheet.measures[step.measureIndex].number
                    : nil
            }
            : nil

        return Document(
            schemaVersion: leadSheet.schemaVersion,
            divisions: leadSheet.divisions,
            title: leadSheet.metadata.title,
            subtitle: leadSheet.metadata.subtitle,
            composer: leadSheet.metadata.composer,
            lyricist: leadSheet.metadata.lyricist,
            arranger: leadSheet.metadata.arranger,
            tempoBPM: leadSheet.metadata.tempoBPM,
            style: leadSheet.metadata.style,
            swing: leadSheet.metadata.swing,
            key: initialKey.displayName,
            timeSignature: initialTime.displayString,
            unfoldedBars: unfoldedBars,
            measures: measureDTOs
        )
    }

    public func export(_ leadSheet: LeadSheet) throws -> Data {
        let doc = makeDocument(from: leadSheet)
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if prettyPrinted {
            formatting.insert(.prettyPrinted)
        }
        encoder.outputFormatting = formatting
        return try encoder.encode(doc)
    }

    /// Decodes a `sQorLeadSheet v1` flat JSON document back into a `LeadSheet` IR.
    public static func decode(_ data: Data) throws -> LeadSheet {
        let doc = try JSONDecoder().decode(Document.self, from: data)
        let meta = LeadSheetMetadata(
            title: doc.title,
            subtitle: doc.subtitle,
            composer: doc.composer,
            lyricist: doc.lyricist,
            arranger: doc.arranger,
            tempoBPM: doc.tempoBPM,
            style: doc.style,
            swing: doc.swing
        )

        let measures: [Measure] = doc.measures.map { dto in
            let parsedTime: TimeSignature? = dto.timeSignature.flatMap { ts in
                let parts = ts.split(separator: "/")
                guard parts.count == 2, let b = Int(parts[0]), let bt = Int(parts[1]) else { return nil }
                return TimeSignature(beats: b, beatType: bt)
            }
            let parsedKey = dto.key.map {
                KeySignature(fifths: $0.fifths, mode: KeyMode(rawValue: $0.mode) ?? .major)
            }
            let barLeft: Barline? = dto.repeatStart == true ? .repeatStart : nil
            let barRight: Barline?
            if dto.repeatEnd == true {
                barRight = Barline(style: .lightHeavy, repeatDirection: .backward, repeatTimes: dto.repeatTimes)
            } else if let styleStr = dto.barlineRight, let style = Barline.Style(rawValue: styleStr) {
                barRight = Barline(style: style)
            } else {
                barRight = nil
            }
            let ending: VoltaEnding? = dto.ending.map { nums in
                let st: VoltaEnding.EndingType? = (dto.endingStart ?? true) ? .start : nil
                let et: VoltaEnding.EndingType? = (dto.endingEnd ?? true) ? .stop : nil
                return VoltaEnding(numbers: nums, startType: st, endType: et)
            }
            let navigation: MeasureNavigation? = dto.navigation.flatMap { nav in
                let decoded = MeasureNavigation(
                    segno: nav.segno ?? false,
                    coda: nav.coda ?? false,
                    toCoda: nav.toCoda ?? false,
                    fine: nav.fine ?? false,
                    jump: nav.jump.flatMap(FormJump.init(rawValue:))
                )
                return decoded.isEmpty ? nil : decoded
            }

            let chords = dto.chords.map { c in
                ChordEvent(tickOffset: c.tick, symbol: c.symbol)
            }
            let notes = dto.notes.map { n in
                let parsedPitch = n.pitch.flatMap(Pitch.parse)
                let extra = (n.extraPitches ?? []).compactMap(Pitch.parse)
                let tuplet: TupletInfo? = n.tuplet.flatMap { str in
                    let parts = str.split(separator: ":")
                    guard parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]) else { return nil }
                    return TupletInfo(actualNotes: a, normalNotes: b)
                }
                let lyrics: [LyricSyllable] = n.lyric.map { text in
                    let syl = n.lyricSyllabic.flatMap(LyricSyllable.Syllabic.init(rawValue:)) ?? .single
                    return [LyricSyllable(text: text, syllabic: syl)]
                } ?? []
                let arts = (n.articulations ?? []).compactMap(Articulation.init(rawValue:))

                return NoteEvent(
                    tickOffset: n.tick,
                    durationTicks: n.durationTicks,
                    pitch: parsedPitch,
                    extraPitches: extra,
                    tieStart: n.tieStart ?? false,
                    tieStop: n.tieStop ?? false,
                    tuplet: tuplet,
                    lyrics: lyrics,
                    articulations: arts
                )
            }

            return Measure(
                number: dto.bar,
                isPickup: dto.isPickup ?? false,
                clef: dto.clef.flatMap(Clef.init(rawValue:)),
                keySignature: parsedKey,
                timeSignature: parsedTime,
                tempoBPM: dto.tempoBPM,
                rehearsalMark: dto.rehearsal,
                barlineLeft: barLeft,
                barlineRight: barRight,
                ending: ending,
                navigation: navigation,
                layoutBreak: dto.layoutBreak.flatMap(LayoutBreak.init(rawValue:)),
                chords: chords,
                events: notes
            )
        }

        return LeadSheet(
            metadata: meta,
            measures: measures,
            divisions: doc.divisions,
            schemaVersion: doc.schemaVersion
        )
    }

    private func round3(_ value: Double) -> Double {
        (value * 1000.0).rounded() / 1000.0
    }
}
