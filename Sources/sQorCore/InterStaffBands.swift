import CoreGraphics
import Foundation

/// Full-height inter-staff grayscale bands extracted directly from a deskewed page image
/// so chord symbols, rehearsal boxes, volta brackets, and multi-verse lyrics (1–4+ lines)
/// are never clipped by the 320px CoreML symbol strip.
public struct InterStaffTextBands: Sendable {
    public let systemIdx: Int
    /// Horizontal start pixel on the deskewed page (matches `DetectedSystem.xLeft` minus margin).
    public let pageXLeft: Int
    /// Horizontal end pixel on the deskewed page (matches `DetectedSystem.xRight` plus margin).
    public let pageXRight: Int
    /// Scale factor from deskewed page pixels to canonical `staffSpace = 20px` strip coordinates.
    public let pageToStripScale: Double
    /// Full unclipped above-staff band (from inter-system whitespace gutter down to just above top staff line).
    public let aboveStaffGray: GrayImage
    /// Full unclipped below-staff band (just below bottom staff line down to inter-system whitespace gutter).
    public let belowStaffGray: GrayImage

    public init(
        systemIdx: Int,
        pageXLeft: Int,
        pageXRight: Int,
        pageToStripScale: Double,
        aboveStaffGray: GrayImage,
        belowStaffGray: GrayImage
    ) {
        self.systemIdx = systemIdx
        self.pageXLeft = pageXLeft
        self.pageXRight = pageXRight
        self.pageToStripScale = pageToStripScale
        self.aboveStaffGray = aboveStaffGray
        self.belowStaffGray = belowStaffGray
    }
}

public extension PageSlicer {
    /// Extracts full unclipped above-staff and below-staff bands for each detected system on a
    /// deskewed page, dynamically locating the widest blank horizontal whitespace gutter between
    /// consecutive staves so stacked multi-verse lyrics (3–4 verses) never bleed into the next
    /// system's chord symbols or rehearsal marks.
    static func extractInterStaffTextBands(
        from pageGray: GrayImage,
        systems: [DetectedSystem],
        maxAboveStaffSpaces: Double = 9.0,
        maxBelowStaffSpaces: Double = 13.0
    ) -> [InterStaffTextBands] {
        guard !systems.isEmpty else { return [] }
        let sorted = systems.sorted { $0.centerY < $1.centerY }
        let w = pageGray.width
        let h = pageGray.height

        // Precompute split row `gapSplitY[i]` between system `i` (lyrics below) and system `i + 1` (chords above).
        var gapSplitY: [Int] = []
        gapSplitY.reserveCapacity(max(0, sorted.count - 1))

        for i in 0..<(sorted.count - 1) {
            let cur = sorted[i]
            let nxt = sorted[i + 1]
            let spCur = max(4.0, cur.staffSpace)
            let spNxt = max(4.0, nxt.staffSpace)
            let curBot = Int(ceil(cur.centerY + 2.0 * spCur + 0.25 * spCur))
            let nxtTop = Int(floor(nxt.centerY - 2.0 * spNxt - 0.25 * spNxt))
            let x0 = max(0, min(cur.xLeft, nxt.xLeft))
            let x1 = min(w, max(cur.xRight, nxt.xRight))

            if nxtTop <= curBot + 4 || x1 <= x0 + 8 {
                gapSplitY.append((curBot + nxtTop) / 2)
                continue
            }

            // Search the middle 70% of the gap for the widest contiguous band of near-blank rows
            // (separating previous system's bottom-most lyric line from next system's top-most chord/box).
            let span = nxtTop - curBot
            let searchLo = max(0, curBot + Int(Double(span) * 0.20))
            let searchHi = min(h - 1, nxtTop - Int(Double(span) * 0.15))
            let rowWidth = Double(x1 - x0)

            var isBlank = [Bool](repeating: false, count: max(0, searchHi - searchLo + 1))
            for y in searchLo...searchHi {
                let rowOff = y * w
                var dark = 0
                for x in x0..<x1 where pageGray.pixels[rowOff + x] < 200 {
                    dark += 1
                }
                isBlank[y - searchLo] = (Double(dark) / rowWidth) < 0.002
            }

            // Find the best blank run (widest run, preferring runs in the lower half of the inter-system gap
            // since multi-verse lyrics sit below the upper staff while chords sit closer to the lower staff).
            var bestScore = -1.0
            var bestMidY = curBot + Int(Double(span) * 0.60)
            var runStart: Int? = nil

            func finishRun(endIdx: Int) {
                guard let s = runStart else { return }
                let len = endIdx - s
                if len >= 2 {
                    let midY = searchLo + (s + endIdx) / 2
                    let relPos = Double(midY - curBot) / Double(max(1, span))
                    // Slight preference for gutters in 0.45...0.85 so 3-verse lyric blocks stay intact
                    let posBonus = (relPos >= 0.45 && relPos <= 0.88) ? 1.25 : 1.0
                    let score = Double(len) * posBonus
                    if score > bestScore {
                        bestScore = score
                        bestMidY = midY
                    }
                }
                runStart = nil
            }

            for idx in 0..<isBlank.count {
                if isBlank[idx] {
                    if runStart == nil { runStart = idx }
                } else {
                    finishRun(endIdx: idx)
                }
            }
            finishRun(endIdx: isBlank.count)
            gapSplitY.append(bestMidY)
        }

        var results: [InterStaffTextBands] = []
        results.reserveCapacity(sorted.count)

        for (i, sys) in sorted.enumerated() {
            let sp = max(4.0, sys.staffSpace)
            let scale = Self.staffSpacePx / sp
            let staffTopY = sys.centerY - 2.0 * sp
            let staffBotY = sys.centerY + 2.0 * sp

            let aboveTopLimit: Double
            if i > 0 {
                aboveTopLimit = max(Double(gapSplitY[i - 1]), staffTopY - maxAboveStaffSpaces * sp)
            } else {
                aboveTopLimit = max(0.0, staffTopY - maxAboveStaffSpaces * sp)
            }
            var aboveY0 = max(0, Int(floor(aboveTopLimit)))
            let aboveY1 = max(aboveY0 + 1, min(h, Int(ceil(staffTopY - 0.15 * sp))))

            let marginX = Int(round(28.0 / scale))
            let x0 = max(0, sys.xLeft - marginX)
            let defaultX1 = min(w, sys.xRight + marginX)

            // Ink-gated top extension: if a tall rehearsal box (e.g. boxed [A]/[D] stacked above
            // an instruction box) touches the top edge `aboveY0`, walk upward only until 3 blank
            // rows clear it (capped safely below `gapSplitY[i - 1]` and `maxAboveStaffSpaces + 4.5` sp).
            let extendedMinTopY: Int
            if i > 0 {
                extendedMinTopY = max(gapSplitY[i - 1], Int(floor(staffTopY - (maxAboveStaffSpaces + 4.5) * sp)))
            } else {
                extendedMinTopY = max(0, Int(floor(staffTopY - (maxAboveStaffSpaces + 4.5) * sp)))
            }
            if aboveY0 > extendedMinTopY && defaultX1 > x0 {
                func rowHasInk(_ y: Int) -> Bool {
                    let rowOff = y * w
                    var dark = 0
                    for x in x0..<defaultX1 where pageGray.pixels[rowOff + x] < 165 {
                        dark += 1
                        if dark >= 2 { return true }
                    }
                    return false
                }
                if rowHasInk(aboveY0) || (aboveY0 + 1 < aboveY1 && rowHasInk(aboveY0 + 1)) {
                    var y = aboveY0 - 1
                    var blankStreak = 0
                    var topInkY = aboveY0
                    while y >= extendedMinTopY {
                        if rowHasInk(y) {
                            topInkY = y
                            blankStreak = 0
                        } else {
                            blankStreak += 1
                            if blankStreak >= 3 { break }
                        }
                        y -= 1
                    }
                    aboveY0 = max(extendedMinTopY, topInkY - 4)
                }
            }

            let belowBotLimit: Double
            if i < gapSplitY.count {
                belowBotLimit = min(Double(gapSplitY[i]), staffBotY + maxBelowStaffSpaces * sp)
            } else {
                belowBotLimit = min(Double(h), staffBotY + maxBelowStaffSpaces * sp)
            }
            let belowY0 = max(0, min(h - 1, Int(floor(staffBotY + 0.15 * sp))))
            let belowY1 = max(belowY0 + 1, min(h, Int(ceil(belowBotLimit))))

            // Only extend `aboveStaffGray` into the right page margin when dark ink actually extends
            // past `defaultX1` (e.g. right-aligned "D.S. al Coda", "D.S. al Fine", "To Coda", "Play 4x").
            // When the right margin is blank paper, keeping `defaultX1` preserves exact tiling & single-letter chord OCR.
            let maxRightAboveX = min(w, sys.xRight + Int(round(240.0 / scale)))
            var x1Above = defaultX1
            if maxRightAboveX > defaultX1 + 4 {
                var lastInkX = defaultX1
                var rightDarkCount = 0
                for y in aboveY0..<aboveY1 {
                    let rowOff = y * w
                    for x in defaultX1..<maxRightAboveX where pageGray.pixels[rowOff + x] < 165 {
                        rightDarkCount += 1
                        if x > lastInkX { lastInkX = x }
                    }
                }
                if rightDarkCount >= 12 {
                    x1Above = min(w, lastInkX + Int(round(16.0 / scale)))
                }
            }
            let x1Below = defaultX1

            let aboveCrop = pageGray.crop(x0: x0, y0: aboveY0, x1: x1Above, y1: aboveY1)
            let belowCrop = pageGray.crop(x0: x0, y0: belowY0, x1: x1Below, y1: belowY1)

            results.append(
                InterStaffTextBands(
                    systemIdx: sys.systemIdx,
                    pageXLeft: x0,
                    pageXRight: x1Above,
                    pageToStripScale: scale,
                    aboveStaffGray: aboveCrop,
                    belowStaffGray: belowCrop
                )
            )
        }
        return results
    }
}
