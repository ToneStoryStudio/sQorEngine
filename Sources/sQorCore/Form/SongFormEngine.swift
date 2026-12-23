import Foundation

/// Standard Western musical roadmap jump directives attached to the end of a measure.
public enum FormJump: String, Codable, Sendable, Hashable {
    case daCapo                  // D.C. (jump to bar 0, play to end)
    case daCapoAlFine            // D.C. al Fine (jump to bar 0, stop at Fine)
    case daCapoAlCoda            // D.C. al Coda (jump to bar 0, jump at To Coda -> Coda)
    case dalSegno                // D.S. (jump to Segno, play to end)
    case dalSegnoAlFine          // D.S. al Fine (jump to Segno, stop at Fine)
    case dalSegnoAlCoda          // D.S. al Coda (jump to Segno, jump at To Coda -> Coda)

    public var isDaCapo: Bool {
        switch self {
        case .daCapo, .daCapoAlFine, .daCapoAlCoda: return true
        case .dalSegno, .dalSegnoAlFine, .dalSegnoAlCoda: return false
        }
    }

    public var isDalSegno: Bool {
        !isDaCapo
    }

    public var stopsAtFine: Bool {
        self == .daCapoAlFine || self == .dalSegnoAlFine
    }

    public var jumpsToCoda: Bool {
        self == .daCapoAlCoda || self == .dalSegnoAlCoda
    }

    public var displayLabel: String {
        switch self {
        case .daCapo: return "D.C."
        case .daCapoAlFine: return "D.C. al Fine"
        case .daCapoAlCoda: return "D.C. al Coda"
        case .dalSegno: return "D.S."
        case .dalSegnoAlFine: return "D.S. al Fine"
        case .dalSegnoAlCoda: return "D.S. al Coda"
        }
    }
}

/// Notation-agnostic structural descriptor for one physical measure (`0 ..< measureCount`).
/// Clean-room, notation-agnostic song form unfolding engine (shared across pitched & percussion scores).
public struct FormMeasure: Codable, Sendable, Hashable {
    public var index: Int
    public var repeatStart: Bool
    public var repeatEnd: Bool
    public var repeatCount: Int?
    public var voltaNumbers: [Int]?
    public var voltaStart: Bool
    public var voltaEnd: Bool
    public var hasSegno: Bool
    public var hasCoda: Bool
    public var hasToCoda: Bool
    public var hasFine: Bool
    public var jump: FormJump?
    public var rehearsalMark: String?

    public init(
        index: Int,
        repeatStart: Bool = false,
        repeatEnd: Bool = false,
        repeatCount: Int? = nil,
        voltaNumbers: [Int]? = nil,
        voltaStart: Bool = false,
        voltaEnd: Bool = false,
        hasSegno: Bool = false,
        hasCoda: Bool = false,
        hasToCoda: Bool = false,
        hasFine: Bool = false,
        jump: FormJump? = nil,
        rehearsalMark: String? = nil
    ) {
        self.index = index
        self.repeatStart = repeatStart
        self.repeatEnd = repeatEnd
        self.repeatCount = repeatCount
        self.voltaNumbers = voltaNumbers
        self.voltaStart = voltaStart
        self.voltaEnd = voltaEnd
        self.hasSegno = hasSegno
        self.hasCoda = hasCoda
        self.hasToCoda = hasToCoda
        self.hasFine = hasFine
        self.jump = jump
        self.rehearsalMark = rehearsalMark
    }
}

/// Configuration for deterministic song-form unfolding.
public struct FormOptions: Sendable, Hashable {
    /// Standard Western engraving practice: repeats are NOT taken again during a D.C./D.S. pass
    /// unless explicitly marked ("con ripetizione"). Default: `false`.
    public var playRepeatsAfterJump: Bool
    /// Hard safety ceiling against malformed OMR graphs (default: `max(256, measureCount * 8)`).
    public var maxExpandedMeasures: Int?

    public init(
        playRepeatsAfterJump: Bool = false,
        maxExpandedMeasures: Int? = nil
    ) {
        self.playRepeatsAfterJump = playRepeatsAfterJump
        self.maxExpandedMeasures = maxExpandedMeasures
    }
}

/// Transition that produced or terminated a `FormStep`.
public enum FormTransition: String, Codable, Sendable, Hashable {
    case linear
    case repeatJump       // :| -> |: (or bar 0)
    case voltaSkip        // skipped non-matching volta bracket
    case daCapoJump       // D.C. -> bar 0
    case dalSegnoJump     // D.S. -> Segno
    case toCodaJump       // To Coda -> Coda
    case fineStop         // Stopped at Fine after D.C./D.S.
    case safetyCapStop    // Stopped by cycle/max-step guard
}

/// A single unfolded playback step referencing a physical measure in the original score.
public struct FormStep: Codable, Sendable, Hashable {
    public let stepIndex: Int
    public let measureIndex: Int
    public let passNumber: Int
    public let inJumpPass: Bool
    public let transition: FormTransition

    public init(
        stepIndex: Int,
        measureIndex: Int,
        passNumber: Int,
        inJumpPass: Bool,
        transition: FormTransition
    ) {
        self.stepIndex = stepIndex
        self.measureIndex = measureIndex
        self.passNumber = passNumber
        self.inJumpPass = inJumpPass
        self.transition = transition
    }
}

/// Non-fatal structural diagnostic emitted when OMR input contains malformed or incomplete form markings.
public struct FormDiagnostic: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, Hashable {
        case unmatchedRepeatEnd
        case missingSegnoTarget
        case missingCodaTarget
        case missingFineTarget
        case brokenVoltaSequence
        case cycleGuardTriggered
    }

    public let kind: Kind
    public let measureIndex: Int
    public let message: String

    public init(kind: Kind, measureIndex: Int, message: String) {
        self.kind = kind
        self.measureIndex = measureIndex
        self.message = message
    }
}

/// Deterministic unfolded playback timeline produced by `SongFormEngine.unfold`.
public struct FormTimeline: Codable, Sendable, Hashable {
    public let steps: [FormStep]
    public let diagnostics: [FormDiagnostic]
    public var hasNonLinearForm: Bool

    public init(
        steps: [FormStep],
        diagnostics: [FormDiagnostic] = [],
        hasNonLinearForm: Bool
    ) {
        self.steps = steps
        self.diagnostics = diagnostics
        self.hasNonLinearForm = hasNonLinearForm
    }
}

/// Clean-room, notation-agnostic musical form unfolder (`|:` / `:|`, multi-pass voltas, `Play Nx`,
/// `D.C.` / `D.S.` / `To Coda` / `Coda` / `Fine`, and malformed-OMR cycle guards).
public enum SongFormEngine {
    private enum JumpGoal: Hashable {
        case none
        case fine
        case coda
    }

    private struct VoltaSpan {
        let startIndex: Int
        let endIndex: Int
        let numbers: [Int]
        let groupId: Int
    }

    private struct VoltaGroup {
        let id: Int
        let spanIndices: [Int]
        let startIndex: Int
        let endIndex: Int
        let maxVolta: Int
    }

    private struct StateKey: Hashable {
        let cursor: Int
        let activeRepeatPass: Int
        let inJumpPass: Bool
        let activeJumpGoal: JumpGoal
        let firedJumps: Set<Int>
    }

    /// Deterministically unfolds a sequence of physical `FormMeasure` bars into playback order.
    /// Guaranteed to terminate in finite time even on malformed or contradictory OMR graphs.
    public static func unfold(
        _ measures: [FormMeasure],
        options: FormOptions = FormOptions()
    ) -> FormTimeline {
        let n = measures.count
        guard n > 0 else {
            return FormTimeline(steps: [], diagnostics: [], hasNonLinearForm: false)
        }

        let maxSteps = max(1, options.maxExpandedMeasures ?? max(256, n * 8))
        var diagnostics: [FormDiagnostic] = []

        // 1. Pre-analyze contiguous volta spans & volta groups + validate volta sequence integrity
        let (spans, groups, spanByBar) = buildVoltaStructure(measures: measures, diagnostics: &diagnostics)

        // 2. State machine walk
        var steps: [FormStep] = []
        steps.reserveCapacity(min(maxSteps, n * 2))

        var cursor = 0
        var repeatStartIndex = 0
        var hasExplicitRepeatStart = false
        var activeRepeatPass = 1
        var passCountByEndBar: [Int: Int] = [:]
        var inJumpPass = false
        var activeJumpGoal: JumpGoal = .none
        var firedJumps: Set<Int> = []
        var reportedUnmatchedEnds: Set<Int> = []
        var pendingTransition: FormTransition = .linear
        var visitedStates: Set<StateKey> = []

        while cursor >= 0 && cursor < n {
            // Resolve volta skipping before emitting the measure
            var skippedVolta = false
            var voltaGuardSteps = 0
            while cursor < n, let spanIdx = spanByBar[cursor] {
                voltaGuardSteps += 1
                if voltaGuardSteps > n + 2 {
                    break
                }
                let span = spans[spanIdx]
                let group = groups[span.groupId]
                let desiredPass: Int
                if inJumpPass && !options.playRepeatsAfterJump {
                    desiredPass = max(1, group.maxVolta)
                } else {
                    desiredPass = activeRepeatPass
                }

                if span.numbers.contains(desiredPass) {
                    break
                } else {
                    // Skip past this volta span to the next bar (next volta span or post-volta section)
                    cursor = span.endIndex + 1
                    skippedVolta = true
                    if pendingTransition == .linear {
                        pendingTransition = .voltaSkip
                    }
                    // If we skipped out of the entire volta group without matching any span, reset repeat pass
                    if cursor >= n || spanByBar[cursor].map({ spans[$0].groupId != span.groupId }) ?? true {
                        activeRepeatPass = 1
                        repeatStartIndex = cursor
                        hasExplicitRepeatStart = false
                    }
                }
            }

            if cursor >= n {
                break
            }

            // Safety ceiling check (maxExpandedMeasures)
            if steps.count >= maxSteps {
                diagnostics.append(FormDiagnostic(
                    kind: .cycleGuardTriggered,
                    measureIndex: cursor,
                    message: "Reached safety ceiling of \(maxSteps) unfolded measures."
                ))
                if let last = steps.last {
                    steps[steps.count - 1] = FormStep(
                        stepIndex: last.stepIndex,
                        measureIndex: last.measureIndex,
                        passNumber: last.passNumber,
                        inJumpPass: last.inJumpPass,
                        transition: .safetyCapStop
                    )
                }
                break
            }

            // Cycle detection via visited machine state
            let stateKey = StateKey(
                cursor: cursor,
                activeRepeatPass: activeRepeatPass,
                inJumpPass: inJumpPass,
                activeJumpGoal: activeJumpGoal,
                firedJumps: firedJumps
            )
            if !visitedStates.insert(stateKey).inserted {
                diagnostics.append(FormDiagnostic(
                    kind: .cycleGuardTriggered,
                    measureIndex: cursor,
                    message: "Detected repeated form state at measure \(cursor) (pass \(activeRepeatPass))."
                ))
                if let last = steps.last {
                    steps[steps.count - 1] = FormStep(
                        stepIndex: last.stepIndex,
                        measureIndex: last.measureIndex,
                        passNumber: last.passNumber,
                        inJumpPass: last.inJumpPass,
                        transition: .safetyCapStop
                    )
                }
                break
            }

            let m = measures[cursor]

            // Entering an explicit `|:` bar updates the active repeat-start anchor
            if m.repeatStart {
                if repeatStartIndex != cursor || !hasExplicitRepeatStart {
                    repeatStartIndex = cursor
                    hasExplicitRepeatStart = true
                }
            }

            // Determine whether this bar stops playback at Fine
            let stopsAtFineHere = inJumpPass && activeJumpGoal == .fine && m.hasFine
            let stepTransition: FormTransition = stopsAtFineHere ? .fineStop : (skippedVolta && pendingTransition == .linear ? .voltaSkip : pendingTransition)

            let stepPassNumber: Int
            if let spanIdx = spanByBar[cursor], inJumpPass && !options.playRepeatsAfterJump {
                stepPassNumber = max(1, groups[spans[spanIdx].groupId].maxVolta)
            } else {
                stepPassNumber = activeRepeatPass
            }

            steps.append(FormStep(
                stepIndex: steps.count,
                measureIndex: cursor,
                passNumber: stepPassNumber,
                inJumpPass: inJumpPass,
                transition: stepTransition
            ))
            pendingTransition = .linear

            // 1. Stop at Fine during a D.C./D.S. al Fine pass
            if stopsAtFineHere {
                break
            }

            // 2. Jump at To Coda during a D.C./D.S. al Coda pass
            if inJumpPass && activeJumpGoal == .coda && m.hasToCoda {
                let targetCoda = measures.indices.first(where: { $0 > cursor && measures[$0].hasCoda })
                    ?? measures.indices.first(where: { measures[$0].hasCoda })
                if let codaIdx = targetCoda {
                    activeJumpGoal = .none
                    activeRepeatPass = 1
                    repeatStartIndex = codaIdx
                    hasExplicitRepeatStart = false
                    cursor = codaIdx
                    pendingTransition = .toCodaJump
                    continue
                } else {
                    diagnostics.append(FormDiagnostic(
                        kind: .missingCodaTarget,
                        measureIndex: cursor,
                        message: "To Coda at measure \(cursor) has no matching Coda target."
                    ))
                    activeJumpGoal = .none
                }
            }

            // 3. Repeat-end `:|` handling
            if m.repeatEnd {
                if !hasExplicitRepeatStart && reportedUnmatchedEnds.insert(cursor).inserted {
                    diagnostics.append(FormDiagnostic(
                        kind: .unmatchedRepeatEnd,
                        measureIndex: cursor,
                        message: "Repeat end at measure \(cursor) has no preceding repeat start; repeating from measure \(repeatStartIndex)."
                    ))
                }

                let shouldHonorRepeat = !inJumpPass || options.playRepeatsAfterJump
                if shouldHonorRepeat {
                    let inferredMaxVolta: Int?
                    if let spanIdx = spanByBar[cursor] {
                        let span = spans[spanIdx]
                        let group = groups[span.groupId]
                        let spanMax = span.numbers.max() ?? 1
                        inferredMaxVolta = max(group.maxVolta, spanMax + 1)
                    } else {
                        inferredMaxVolta = nil
                    }
                    let totalPasses = max(2, m.repeatCount ?? 2, inferredMaxVolta ?? 2)
                    let currentPassForEnd: Int
                    if spanByBar[cursor] != nil {
                        currentPassForEnd = activeRepeatPass
                    } else {
                        currentPassForEnd = passCountByEndBar[cursor, default: 0] + 1
                    }

                    if currentPassForEnd < totalPasses {
                        passCountByEndBar[cursor] = currentPassForEnd
                        activeRepeatPass = currentPassForEnd + 1
                        cursor = repeatStartIndex
                        pendingTransition = .repeatJump
                        continue
                    } else {
                        passCountByEndBar[cursor] = currentPassForEnd
                        activeRepeatPass = 1
                        repeatStartIndex = cursor + 1
                        hasExplicitRepeatStart = false
                    }
                } else {
                    // Ignoring repeats during D.C./D.S. pass
                    activeRepeatPass = 1
                }
            }

            // 4. D.C. / D.S. jumps (fire at most once per bar index)
            if let jump = m.jump, !firedJumps.contains(cursor) {
                firedJumps.insert(cursor)

                if jump.stopsAtFine && !measures.contains(where: \.hasFine) {
                    diagnostics.append(FormDiagnostic(
                        kind: .missingFineTarget,
                        measureIndex: cursor,
                        message: "\(jump.displayLabel) at measure \(cursor) has no Fine target."
                    ))
                }
                if jump.jumpsToCoda && !measures.contains(where: \.hasCoda) {
                    diagnostics.append(FormDiagnostic(
                        kind: .missingCodaTarget,
                        measureIndex: cursor,
                        message: "\(jump.displayLabel) at measure \(cursor) has no Coda target."
                    ))
                }

                let targetGoal: JumpGoal = jump.stopsAtFine ? .fine : (jump.jumpsToCoda ? .coda : .none)

                if jump.isDaCapo {
                    inJumpPass = true
                    activeJumpGoal = targetGoal
                    activeRepeatPass = 1
                    passCountByEndBar.removeAll()
                    repeatStartIndex = 0
                    hasExplicitRepeatStart = measures[0].repeatStart
                    cursor = 0
                    pendingTransition = .daCapoJump
                    continue
                } else {
                    if let segnoIdx = measures.indices.first(where: { measures[$0].hasSegno }) {
                        inJumpPass = true
                        activeJumpGoal = targetGoal
                        activeRepeatPass = 1
                        passCountByEndBar.removeAll()
                        if let priorRepeatStart = measures[0...segnoIdx].lastIndex(where: \.repeatStart) {
                            repeatStartIndex = priorRepeatStart
                            hasExplicitRepeatStart = true
                        } else {
                            repeatStartIndex = 0
                            hasExplicitRepeatStart = false
                        }
                        cursor = segnoIdx
                        pendingTransition = .dalSegnoJump
                        continue
                    } else {
                        diagnostics.append(FormDiagnostic(
                            kind: .missingSegnoTarget,
                            measureIndex: cursor,
                            message: "\(jump.displayLabel) at measure \(cursor) has no Segno target."
                        ))
                    }
                }
            }

            // 5. Advance linearly; if exiting a volta group cleanly, reset repeat pass & implicit repeat anchor
            let nextCursor = cursor + 1
            if let curSpanIdx = spanByBar[cursor] {
                let curGroupId = spans[curSpanIdx].groupId
                let nextInSameGroup = (nextCursor < n) && (spanByBar[nextCursor].map { spans[$0].groupId == curGroupId } ?? false)
                if !nextInSameGroup {
                    activeRepeatPass = 1
                    repeatStartIndex = nextCursor
                    hasExplicitRepeatStart = false
                }
            }
            cursor = nextCursor
        }

        let linearIndices = Array(0..<n)
        let unfoldedIndices = steps.map(\.measureIndex)
        let hasNonLinearForm = unfoldedIndices != linearIndices

        return FormTimeline(
            steps: steps,
            diagnostics: diagnostics,
            hasNonLinearForm: hasNonLinearForm
        )
    }

    // MARK: - Volta Span & Group Analysis

    private static func buildVoltaStructure(
        measures: [FormMeasure],
        diagnostics: inout [FormDiagnostic]
    ) -> ([VoltaSpan], [VoltaGroup], [Int: Int]) {
        var spans: [VoltaSpan] = []
        var groups: [VoltaGroup] = []
        var spanByBar: [Int: Int] = [:]

        var i = 0
        let n = measures.count
        while i < n {
            guard let rawNums = measures[i].voltaNumbers else {
                i += 1
                continue
            }

            let cleanNums = Array(Set(rawNums.filter { $0 >= 1 })).sorted()
            if cleanNums.isEmpty || cleanNums.count != Set(rawNums).count {
                diagnostics.append(FormDiagnostic(
                    kind: .brokenVoltaSequence,
                    measureIndex: i,
                    message: "Invalid volta numbers \(rawNums) at measure \(i)."
                ))
            }
            guard !cleanNums.isEmpty else {
                i += 1
                continue
            }

            // Extend contiguous span with identical voltaNumbers until voltaEnd, repeatEnd, or next voltaStart
            var endIdx = i
            while endIdx + 1 < n {
                if measures[endIdx].voltaEnd || measures[endIdx].repeatEnd {
                    break
                }
                let nextM = measures[endIdx + 1]
                if nextM.voltaStart {
                    break
                }
                guard let nextRaw = nextM.voltaNumbers else {
                    break
                }
                let nextClean = Array(Set(nextRaw.filter { $0 >= 1 })).sorted()
                if nextClean != cleanNums {
                    break
                }
                endIdx += 1
            }

            // Attach to previous volta group if immediately adjacent
            let groupId: Int
            if let prevSpan = spans.last, prevSpan.endIndex + 1 == i {
                groupId = prevSpan.groupId
            } else {
                groupId = groups.count
                groups.append(VoltaGroup(id: groupId, spanIndices: [], startIndex: i, endIndex: endIdx, maxVolta: 0))
            }

            let spanIdx = spans.count
            spans.append(VoltaSpan(startIndex: i, endIndex: endIdx, numbers: cleanNums, groupId: groupId))
            for b in i...endIdx {
                spanByBar[b] = spanIdx
            }

            let prevGroup = groups[groupId]
            let updatedMax = max(prevGroup.maxVolta, cleanNums.max() ?? 0)
            groups[groupId] = VoltaGroup(
                id: groupId,
                spanIndices: prevGroup.spanIndices + [spanIdx],
                startIndex: prevGroup.startIndex,
                endIndex: endIdx,
                maxVolta: updatedMax
            )

            i = endIdx + 1
        }

        // Validate each volta group for overlaps, missing 1st ending, or gaps
        for group in groups {
            var seen = Set<Int>()
            var hasOverlap = false
            for sIdx in group.spanIndices {
                for num in spans[sIdx].numbers {
                    if !seen.insert(num).inserted {
                        hasOverlap = true
                    }
                }
            }
            let expected = Set(1...max(1, group.maxVolta))
            if hasOverlap || !seen.contains(1) || seen != expected {
                diagnostics.append(FormDiagnostic(
                    kind: .brokenVoltaSequence,
                    measureIndex: group.startIndex,
                    message: "Volta group starting at measure \(group.startIndex) has non-contiguous or overlapping pass numbers \(seen.sorted())."
                ))
            }
        }

        return (spans, groups, spanByBar)
    }
}
