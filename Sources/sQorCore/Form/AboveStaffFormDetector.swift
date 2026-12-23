import Foundation

/// A volta ending bracket (`┌───────` / `┌───────┐`) detected geometrically in `InterStaffTextBands.aboveStaffGray`.
public struct DetectedVoltaBracket: Sendable, Hashable {
    /// Horizontal start in canonical `staffSpace = 20px` strip coordinates.
    public let stripMinX: Double
    /// Horizontal end in canonical `staffSpace = 20px` strip coordinates.
    public let stripMaxX: Double
    /// Horizontal bounds in `bands.aboveStaffGray` page pixels.
    public let pageX0: Int
    public let pageX1: Int
    /// Vertical top horizontal bar row in `bands.aboveStaffGray` page pixels.
    public let pageLineY: Int
    /// Whether the bracket has a downward vertical hook at its left end.
    public let hasLeftHook: Bool
    /// Whether the bracket has a downward vertical hook at its right end.
    public let hasRightHook: Bool
    /// Hook height in page pixels (used to frame the inner volta-number OCR crop).
    public let hookHeightPage: Int

    public init(
        stripMinX: Double,
        stripMaxX: Double,
        pageX0: Int,
        pageX1: Int,
        pageLineY: Int,
        hasLeftHook: Bool,
        hasRightHook: Bool,
        hookHeightPage: Int
    ) {
        self.stripMinX = stripMinX
        self.stripMaxX = stripMaxX
        self.pageX0 = pageX0
        self.pageX1 = pageX1
        self.pageLineY = pageLineY
        self.hasLeftHook = hasLeftHook
        self.hasRightHook = hasRightHook
        self.hookHeightPage = hookHeightPage
    }
}

/// A closed rectangular rehearsal-mark box (e.g. `[A]`, `[B]`, `[C]`, `[D]`, `[A1]`)
/// detected geometrically in `InterStaffTextBands.aboveStaffGray`.
public struct DetectedRehearsalBox: Sendable, Hashable {
    /// Horizontal center in canonical `staffSpace = 20px` strip coordinates.
    public let stripCenterX: Double
    /// Horizontal bounds in canonical `staffSpace = 20px` strip coordinates.
    public let stripMinX: Double
    public let stripMaxX: Double
    /// Outer bounding box in `bands.aboveStaffGray` page pixels.
    public let pageX0: Int
    public let pageY0: Int
    public let pageX1: Int
    public let pageY1: Int
    /// Inner crop bounds strictly inside the 4 border strokes (ready for isolated Vision OCR).
    public let innerPageX0: Int
    public let innerPageY0: Int
    public let innerPageX1: Int
    public let innerPageY1: Int

    public init(
        stripCenterX: Double,
        stripMinX: Double,
        stripMaxX: Double,
        pageX0: Int,
        pageY0: Int,
        pageX1: Int,
        pageY1: Int,
        innerPageX0: Int,
        innerPageY0: Int,
        innerPageX1: Int,
        innerPageY1: Int
    ) {
        self.stripCenterX = stripCenterX
        self.stripMinX = stripMinX
        self.stripMaxX = stripMaxX
        self.pageX0 = pageX0
        self.pageY0 = pageY0
        self.pageX1 = pageX1
        self.pageY1 = pageY1
        self.innerPageX0 = innerPageX0
        self.innerPageY0 = innerPageY0
        self.innerPageX1 = innerPageX1
        self.innerPageY1 = innerPageY1
    }
}

/// Clean-room, notation-agnostic geometric detector for structural form symbols in `InterStaffTextBands.aboveStaffGray`:
/// - Horizontal volta ending brackets (`┌──────┐` / `┌──────`),
/// - Segno glyphs (`𝄋`: central diagonal-slashed S-body flanked by two symmetric mid-height dots),
/// - Coda glyphs (`𝄌`: hollow oval ring with protruding top/bottom/left/right crosshair axes),
/// - Boxed rehearsal marks (`[A]`, `[B]`, `[C]`, …).
/// Notation-agnostic detector shared across all `sQorCore` consumers.
public enum AboveStaffFormDetector {

    // MARK: - Volta Bracket Detector

    public static func detectVoltaBrackets(in bands: InterStaffTextBands) -> [DetectedVoltaBracket] {
        let gray = bands.aboveStaffGray
        let w = gray.width
        let h = gray.height
        let scale = bands.pageToStripScale
        guard w >= 40, h >= 20, scale > 0.1 else { return [] }

        let darkThresh: UInt8 = 165
        let minRunPagePx = max(35, Int((90.0 / scale).rounded()))
        let bottomGuard = max(6, Int((12.0 / scale).rounded()))
        let maxLineThick = max(4, Int((7.5 / scale).rounded()))
        let clearAboveOffset = max(3, Int((5.0 / scale).rounded()))
        let minHookPagePx = max(6, Int((11.0 / scale).rounded()))
        let maxHookPagePx = max(minHookPagePx + 6, Int((64.0 / scale).rounded()))

        guard h - bottomGuard > 4 else { return [] }

        struct RawLine {
            var y: Int
            var x0: Int
            var x1: Int
        }

        var rawLines: [RawLine] = []

        for y in 2..<(h - bottomGuard) {
            let row = y * w
            var runStart = -1
            var gap = 0
            var lastDarkX = -1

            func finishRun() {
                defer {
                    runStart = -1
                    lastDarkX = -1
                    gap = 0
                }
                guard runStart >= 0, lastDarkX >= runStart else { return }
                let len = lastDarkX - runStart + 1
                guard len >= minRunPagePx else { return }

                // Check line is thin (not a solid black block or thick beam): sample vertical thickness at 7 interior points
                var thinSamples = 0
                let sampleCount = 7
                for s in 1...sampleCount {
                    let sx = runStart + (len * s) / (sampleCount + 1)
                    var thick = 0
                    var yy = y
                    while yy < h && gray.pixels[yy * w + sx] < darkThresh && thick <= maxLineThick + 1 {
                        thick += 1
                        yy += 1
                    }
                    var yyUp = y - 1
                    while yyUp >= 0 && gray.pixels[yyUp * w + sx] < darkThresh && thick <= maxLineThick + 1 {
                        thick += 1
                        yyUp -= 1
                    }
                    if thick >= 1 && thick <= maxLineThick {
                        thinSamples += 1
                    }
                }
                guard thinSamples >= 5 else { return }

                // Check white clearance above the horizontal bracket line
                let checkY = y - clearAboveOffset
                if checkY >= 0 {
                    let cRow = checkY * w
                    var darkAbove = 0
                    for x in runStart...lastDarkX where gray.pixels[cRow + x] < darkThresh {
                        darkAbove += 1
                    }
                    if Double(darkAbove) / Double(len) > 0.14 {
                        return
                    }
                }

                rawLines.append(RawLine(y: y, x0: runStart, x1: lastDarkX))
            }

            for x in 0..<w {
                let isDark = gray.pixels[row + x] < darkThresh
                    || (y > 0 && gray.pixels[(y - 1) * w + x] < darkThresh && y + 1 < h && gray.pixels[(y + 1) * w + x] < darkThresh)
                if isDark {
                    if runStart < 0 { runStart = x }
                    lastDarkX = x
                    gap = 0
                } else if runStart >= 0 {
                    gap += 1
                    if gap > 2 {
                        finishRun()
                    }
                }
            }
            finishRun()
        }

        // Merge vertically adjacent rows belonging to the same horizontal bracket stroke
        var merged: [RawLine] = []
        for rl in rawLines {
            if let idx = merged.firstIndex(where: { existing in
                abs(existing.y - rl.y) <= max(3, maxLineThick)
                    && min(existing.x1, rl.x1) - max(existing.x0, rl.x0) >= min(existing.x1 - existing.x0, rl.x1 - rl.x0) / 2
            }) {
                // Keep top-most y and widest x extent
                merged[idx].y = min(merged[idx].y, rl.y)
                merged[idx].x0 = min(merged[idx].x0, rl.x0)
                merged[idx].x1 = max(merged[idx].x1, rl.x1)
            } else {
                merged.append(rl)
            }
        }

        func measureDownwardHook(nearX anchorX: Int, startY: Int) -> Int {
            let xLo = max(0, anchorX - 4)
            let xHi = min(w - 1, anchorX + 4)
            var bestH = 0
            for x in xLo...xHi {
                var run = 0
                var miss = 0
                for y in startY..<min(h, startY + maxHookPagePx) {
                    let dark = gray.pixels[y * w + x] < darkThresh
                        || (x > 0 && gray.pixels[y * w + (x - 1)] < darkThresh)
                        || (x + 1 < w && gray.pixels[y * w + (x + 1)] < darkThresh)
                    if dark {
                        run += 1
                        miss = 0
                    } else {
                        miss += 1
                        if miss > 1 { break }
                    }
                }
                if run > bestH { bestH = run }
            }
            return bestH
        }

        var results: [DetectedVoltaBracket] = []
        for line in merged {
            let leftH = measureDownwardHook(nearX: line.x0, startY: line.y)
            let rightH = measureDownwardHook(nearX: line.x1, startY: line.y)
            let hasLeft = leftH >= minHookPagePx
            let hasRight = rightH >= minHookPagePx
            guard hasLeft || hasRight else { continue }

            // Ensure this isn't a closed box around text (check there is no matching bottom horizontal line
            // directly underneath spanning the whole width, like a boxed title/rehearsal frame)
            let hookH = max(leftH, rightH)
            let botCheckY = line.y + hookH
            if botCheckY < h {
                var bottomDark = 0
                let span = max(1, line.x1 - line.x0 + 1)
                for x in line.x0...line.x1 {
                    let d = gray.pixels[botCheckY * w + x] < darkThresh
                        || (botCheckY > 0 && gray.pixels[(botCheckY - 1) * w + x] < darkThresh)
                        || (botCheckY + 1 < h && gray.pixels[(botCheckY + 1) * w + x] < darkThresh)
                    if d { bottomDark += 1 }
                }
                if Double(bottomDark) / Double(span) > 0.65 {
                    continue
                }
            }

            results.append(
                DetectedVoltaBracket(
                    stripMinX: Double(line.x0) * scale,
                    stripMaxX: Double(line.x1) * scale,
                    pageX0: line.x0,
                    pageX1: line.x1,
                    pageLineY: line.y,
                    hasLeftHook: hasLeft,
                    hasRightHook: hasRight,
                    hookHeightPage: hookH
                )
            )
        }

        return results.sorted { $0.stripMinX < $1.stripMinX }
    }

    // MARK: - Segno (𝄋) & Coda (𝄌) Geometric Glyph Detectors

    public static func detectSegnoAndCodaGlyphs(
        in bands: InterStaffTextBands
    ) -> (segnoStripXs: [Double], codaStripXs: [Double]) {
        let gray = bands.aboveStaffGray
        let w = gray.width
        let h = gray.height
        let scale = bands.pageToStripScale
        guard w >= 20, h >= 20, scale > 0.1 else { return ([], []) }

        let darkThresh: UInt8 = 155
        let bottomMargin = max(3, Int((6.0 / scale).rounded()))
        let maxYScan = max(1, h - bottomMargin)

        struct Component {
            var minX: Int
            var minY: Int
            var maxX: Int
            var maxY: Int
            var area: Int

            var width: Int { maxX - minX + 1 }
            var height: Int { maxY - minY + 1 }
            var centerX: Double { 0.5 * Double(minX + maxX) }
            var centerY: Double { 0.5 * Double(minY + maxY) }
        }

        // Fast iterative 8-connected component labeling in [0..<maxYScan, 0..<w]
        var visited = [UInt8](repeating: 0, count: w * maxYScan)
        var components: [Component] = []
        var stack: [Int] = []
        stack.reserveCapacity(256)

        for y in 0..<maxYScan {
            let rowOff = y * w
            for x in 0..<w {
                let idx = rowOff + x
                if visited[idx] != 0 || gray.pixels[idx] >= darkThresh { continue }

                visited[idx] = 1
                stack.removeAll(keepingCapacity: true)
                stack.append(idx)

                var minX = x, maxX = x, minY = y, maxY = y, area = 0
                while let cur = stack.popLast() {
                    let cy = cur / w
                    let cx = cur - cy * w
                    area += 1
                    if cx < minX { minX = cx }
                    if cx > maxX { maxX = cx }
                    if cy < minY { minY = cy }
                    if cy > maxY { maxY = cy }

                    let ny0 = max(0, cy - 1)
                    let ny1 = min(maxYScan - 1, cy + 1)
                    let nx0 = max(0, cx - 1)
                    let nx1 = min(w - 1, cx + 1)
                    for ny in ny0...ny1 {
                        let nRow = ny * w
                        for nx in nx0...nx1 {
                            let nIdx = nRow + nx
                            if visited[nIdx] == 0 && gray.pixels[nIdx] < darkThresh {
                                visited[nIdx] = 1
                                stack.append(nIdx)
                            }
                        }
                    }
                }

                // Ignore tiny dust specks or giant full-width lines
                if area >= 3 && (maxX - minX + 1) <= Int((120.0 / scale).rounded()) {
                    components.append(Component(minX: minX, minY: minY, maxX: maxX, maxY: maxY, area: area))
                }
            }
        }

        var segnoXs: [Double] = []
        var codaXs: [Double] = []

        // 1. Segno (𝄋): tall central S+slash body — detected via either:
        //    (A) Classic detached flanking dots on left & right of body, OR
        //    (B) 180-degree rotational symmetry (rot180IoU >= 0.56) + horizontal asymmetry (mirrorXIoU < 0.68,
        //        rejecting H/X/O/8/I) + 2 top runs & 2 bottom runs (slash valleys) + anti-diagonal continuity (BL->TR).
        let smallDots = components.filter { c in
            let cw = Double(c.width) * scale
            let ch = Double(c.height) * scale
            let aspect = ch / max(0.5, cw)
            return cw >= 2.2 && cw <= 10.5 && ch >= 2.2 && ch <= 10.5 && aspect >= 0.50 && aspect <= 2.0
        }

        for (bodyIdx, body) in components.enumerated() {
            let bw = Double(body.width) * scale
            let bh = Double(body.height) * scale
            guard bh >= 20.0 && bh <= 56.0 && bw >= 12.0 && bw <= 38.0 else { continue }
            let aspect = bh / max(1.0, bw)
            guard aspect >= 1.12 && aspect <= 2.35 else { continue }
            let fill = Double(body.area) / Double(max(1, body.width * body.height))
            guard fill >= 0.22 && fill <= 0.70 else { continue }

            // Require horizontal isolation from sibling large glyphs (rejects letters inside chords/words)
            let horizGapPx = max(2.0, 5.0 / scale)
            let hasAdjacentLargeGlyph = components.enumerated().contains { otherIdx, other in
                guard otherIdx != bodyIdx else { return false }
                guard Double(other.height) >= 0.45 * Double(body.height) else { return false }
                let vOverlap = min(body.maxY, other.maxY) - max(body.minY, other.minY)
                guard Double(vOverlap) >= 0.30 * Double(min(body.height, other.height)) else { return false }
                let hGap = max(other.minX - body.maxX, body.minX - other.maxX)
                return Double(hGap) <= horizGapPx
            }
            if hasAdjacentLargeGlyph { continue }

            // Path A: Detached flanking dots
            let minDotY = Double(body.minY) + 0.18 * Double(body.height)
            let maxDotY = Double(body.maxY) - 0.18 * Double(body.height)
            let leftDot = smallDots.first { d in
                d.centerY >= minDotY && d.centerY <= maxDotY
                    && d.centerX >= Double(body.minX) - 6.0 / scale
                    && d.centerX <= body.centerX - 2.0 / scale
                    && (d.minX != body.minX || d.minY != body.minY)
            }
            let rightDot = smallDots.first { d in
                d.centerY >= minDotY && d.centerY <= maxDotY
                    && d.centerX >= body.centerX + 2.0 / scale
                    && d.centerX <= Double(body.maxX) + 6.0 / scale
                    && (d.minX != body.minX || d.minY != body.minY)
            }
            let pathAMatch: Bool
            if let ld = leftDot, let rd = rightDot,
               abs(ld.centerY - rd.centerY) <= 0.42 * Double(body.height)
            {
                let qW = max(1, body.width / 3)
                let qH = max(1, body.height / 3)
                func hasInk(x0: Int, x1: Int, y0: Int, y1: Int) -> Bool {
                    for yy in max(0, y0)...min(maxYScan - 1, y1) {
                        let r = yy * w
                        for xx in max(0, x0)...min(w - 1, x1) where gray.pixels[r + xx] < darkThresh {
                            return true
                        }
                    }
                    return false
                }
                pathAMatch = hasInk(x0: body.minX, x1: body.minX + qW, y0: body.maxY - qH, y1: body.maxY)
                    && hasInk(x0: body.minX + qW, x1: body.maxX - qW, y0: body.minY + qH, y1: body.maxY - qH)
                    && hasInk(x0: body.maxX - qW, x1: body.maxX, y0: body.minY, y1: body.minY + qH)
            } else {
                pathAMatch = false
            }

            // Path B: Merged-dot Segno (Leland/Bravura/Emmentaler): 180-deg symmetry + L-R asymmetry + slash valleys
            var pathBMatch = false
            if !pathAMatch && fill >= 0.34 && body.width >= 9 && body.height >= 14 {
                let bwPx = body.width
                let bhPx = body.height
                let tightThresh: UInt8 = 145
                var mask = [Bool](repeating: false, count: bwPx * bhPx)
                for dy in 0..<bhPx {
                    let row = (body.minY + dy) * w
                    for dx in 0..<bwPx {
                        mask[dy * bwPx + dx] = gray.pixels[row + body.minX + dx] < tightThresh
                    }
                }

                var rotInter = 0, rotUnion = 0
                var mirInter = 0, mirUnion = 0
                for dy in 0..<bhPx {
                    let rdy = bhPx - 1 - dy
                    for dx in 0..<bwPx {
                        let rdx = bwPx - 1 - dx
                        let a = mask[dy * bwPx + dx]
                        let bRot = mask[rdy * bwPx + rdx]
                        let bMir = mask[dy * bwPx + rdx]
                        if a && bRot { rotInter += 1 }
                        if a || bRot { rotUnion += 1 }
                        if a && bMir { mirInter += 1 }
                        if a || bMir { mirUnion += 1 }
                    }
                }
                let rot180IoU = Double(rotInter) / Double(max(1, rotUnion))
                let mirrorXIoU = Double(mirInter) / Double(max(1, mirUnion))

                if rot180IoU >= 0.56 && mirrorXIoU < 0.70 {
                    // Count horizontal dark segments in top 26% and bottom 26% (slash tip separated from S-loop)
                    let capH = max(2, Int((0.26 * Double(bhPx)).rounded()))
                    func countHorizontalRuns(yStart: Int, yEnd: Int) -> Int {
                        var runs = 0
                        var inRun = false
                        for dx in 0..<bwPx {
                            var colDark = false
                            for dy in yStart..<yEnd where mask[dy * bwPx + dx] {
                                colDark = true
                                break
                            }
                            if colDark && !inRun {
                                runs += 1
                                inRun = true
                            } else if !colDark {
                                inRun = false
                            }
                        }
                        return runs
                    }
                    let topRuns = countHorizontalRuns(yStart: 0, yEnd: capH)
                    let botRuns = countHorizontalRuns(yStart: bhPx - capH, yEnd: bhPx)

                    if topRuns >= 2 && botRuns >= 2 {
                        // Anti-diagonal continuity from bottom-left to top-right (>= 6 / 7 samples)
                        var diagHits = 0
                        for k in 0..<7 {
                            let t = Double(k) / 6.0
                            let px = Int(((0.15 + 0.70 * t) * Double(bwPx - 1)).rounded())
                            let py = Int(((0.90 - 0.80 * t) * Double(bhPx - 1)).rounded())
                            var hit = false
                            for ny in max(0, py - 2)...min(bhPx - 1, py + 2) where !hit {
                                for nx in max(0, px - 2)...min(bwPx - 1, px + 2) {
                                    if mask[ny * bwPx + nx] {
                                        hit = true
                                        break
                                    }
                                }
                            }
                            if hit { diagHits += 1 }
                        }

                        // Reject N / H (continuous straight vertical stem on left or right edge)
                        var leftEdgeDark = 0, rightEdgeDark = 0
                        for dy in 0..<bhPx {
                            if mask[dy * bwPx + 0] || mask[dy * bwPx + 1] { leftEdgeDark += 1 }
                            if mask[dy * bwPx + (bwPx - 1)] || mask[dy * bwPx + (bwPx - 2)] { rightEdgeDark += 1 }
                        }
                        let leftCov = Double(leftEdgeDark) / Double(bhPx)
                        let rightCov = Double(rightEdgeDark) / Double(bhPx)

                        if diagHits >= 6 && leftCov < 0.78 && rightCov < 0.78 {
                            pathBMatch = true
                        }
                    }
                }
            }

            guard pathAMatch || pathBMatch else { continue }

            let sx = body.centerX * scale
            if !segnoXs.contains(where: { abs($0 - sx) < 28.0 }) {
                segnoXs.append(sx)
            }
        }

        // 2. Coda (𝄌): hollow oval ring with protruding top/bottom/left/right crosshair axes
        for c in components {
            let bw = Double(c.width) * scale
            let bh = Double(c.height) * scale
            guard bh >= 20.0 && bh <= 56.0 && bw >= 18.0 && bw <= 52.0 else { continue }
            let aspect = bh / max(1.0, bw)
            guard aspect >= 0.78 && aspect <= 1.55 else { continue }
            let fill = Double(c.area) / Double(max(1, c.width * c.height))
            guard fill >= 0.14 && fill <= 0.48 else { continue }

            let cx = Int(c.centerX.rounded())
            let cy = Int(c.centerY.rounded())
            let bandX = max(2, Int((0.20 * Double(c.width)).rounded()))
            let bandY = max(2, Int((0.20 * Double(c.height)).rounded()))

            // Top & bottom spikes: ink in top 15% and bottom 15% must stay strictly centered horizontally
            let tipRows = max(2, Int((0.14 * Double(c.height)).rounded()))
            var topInCenter = 0, topOutside = 0
            for yy in c.minY..<min(c.maxY + 1, c.minY + tipRows) {
                let r = yy * w
                for xx in c.minX...c.maxX where gray.pixels[r + xx] < darkThresh {
                    if abs(xx - cx) <= bandX { topInCenter += 1 } else { topOutside += 1 }
                }
            }
            var botInCenter = 0, botOutside = 0
            for yy in max(c.minY, c.maxY - tipRows + 1)...c.maxY {
                let r = yy * w
                for xx in c.minX...c.maxX where gray.pixels[r + xx] < darkThresh {
                    if abs(xx - cx) <= bandX { botInCenter += 1 } else { botOutside += 1 }
                }
            }
            guard topInCenter >= 2 && topOutside == 0 && botInCenter >= 2 && botOutside == 0 else { continue }

            // Left & right spikes: ink in left 15% and right 15% must stay strictly centered vertically
            let tipCols = max(2, Int((0.14 * Double(c.width)).rounded()))
            var leftInCenter = 0, leftOutside = 0
            for yy in c.minY...c.maxY {
                let r = yy * w
                for xx in c.minX..<min(c.maxX + 1, c.minX + tipCols) where gray.pixels[r + xx] < darkThresh {
                    if abs(yy - cy) <= bandY { leftInCenter += 1 } else { leftOutside += 1 }
                }
            }
            var rightInCenter = 0, rightOutside = 0
            for yy in c.minY...c.maxY {
                let r = yy * w
                for xx in max(c.minX, c.maxX - tipCols + 1)...c.maxX where gray.pixels[r + xx] < darkThresh {
                    if abs(yy - cy) <= bandY { rightInCenter += 1 } else { rightOutside += 1 }
                }
            }
            guard leftInCenter >= 2 && leftOutside == 0 && rightInCenter >= 2 && rightOutside == 0 else { continue }

            // Continuous central vertical & horizontal crosshair axes (>= 72% coverage)
            var vAxisDark = 0
            for yy in c.minY...c.maxY {
                let r = yy * w
                let hit = ((max(c.minX, cx - 1))...(min(c.maxX, cx + 1))).contains { gray.pixels[r + $0] < darkThresh }
                if hit { vAxisDark += 1 }
            }
            var hAxisDark = 0
            for xx in c.minX...c.maxX {
                let hit = ((max(c.minY, cy - 1))...(min(c.maxY, cy + 1))).contains { gray.pixels[$0 * w + xx] < darkThresh }
                if hit { hAxisDark += 1 }
            }
            guard Double(vAxisDark) / Double(c.height) >= 0.72,
                  Double(hAxisDark) / Double(c.width) >= 0.72
            else { continue }

            // Four-quadrant ring ink (distinguishes 𝄌 from a bare `+` sign)
            let rx = max(2, Int((0.28 * Double(c.width)).rounded()))
            let ry = max(2, Int((0.28 * Double(c.height)).rounded()))
            let quadrants: [(ClosedRange<Int>, ClosedRange<Int>)] = [
                ((c.minX + tipCols)...max(c.minX + tipCols, cx - 2), (c.minY + tipRows)...max(c.minY + tipRows, cy - 2)),
                (min(c.maxX - tipCols, cx + 2)...(c.maxX - tipCols), (c.minY + tipRows)...max(c.minY + tipRows, cy - 2)),
                ((c.minX + tipCols)...max(c.minX + tipCols, cx - 2), min(c.maxY - tipRows, cy + 2)...(c.maxY - tipRows)),
                (min(c.maxX - tipCols, cx + 2)...(c.maxX - tipCols), min(c.maxY - tipRows, cy + 2)...(c.maxY - tipRows)),
            ]
            var filledQuads = 0
            for (xr, yr) in quadrants {
                var qDark = 0
                var qTotal = 0
                for yy in yr where yy >= 0 && yy < maxYScan {
                    let r = yy * w
                    for xx in xr where xx >= 0 && xx < w {
                        qTotal += 1
                        if gray.pixels[r + xx] < darkThresh { qDark += 1 }
                    }
                }
                let qRatio = Double(qDark) / Double(max(1, qTotal))
                // Each quadrant has ring ink (not empty like `+`, and not solid filled block)
                if qDark >= 3 && qRatio >= 0.08 && qRatio <= 0.75 {
                    filledQuads += 1
                }
            }
            guard filledQuads == 4 && rx >= 2 && ry >= 2 else { continue }

            let sx = c.centerX * scale
            if !codaXs.contains(where: { abs($0 - sx) < 28.0 }) {
                codaXs.append(sx)
            }
        }

        return (segnoXs.sorted(), codaXs.sorted())
    }

    // MARK: - Boxed Rehearsal Mark Detector ([A], [B], [C], ...)

    /// Detects closed rectangular rehearsal-mark frames (e.g. `[A]`, `[B]`, `[C]`, `[D]`, `[A1]`)
    /// in `bands.aboveStaffGray`, returning inner border-free crop coordinates so OCR can read
    /// single stylized/jazz letters reliably without frame interference.
    public static func detectRehearsalBoxes(in bands: InterStaffTextBands) -> [DetectedRehearsalBox] {
        let gray = bands.aboveStaffGray
        let w = gray.width
        let h = gray.height
        let scale = bands.pageToStripScale
        guard w >= 24, h >= 20, scale > 0.1 else { return [] }

        let darkThresh: UInt8 = 175
        let maxWPage = Int((115.0 / scale).rounded())
        let minWPage = max(12, Int((22.0 / scale).rounded()))
        let maxHPage = Int((96.0 / scale).rounded())
        let minHPage = max(12, Int((22.0 / scale).rounded()))

        // Fast iterative 8-connected components on dark pixels
        var visited = [UInt8](repeating: 0, count: w * h)
        var stack: [Int] = []
        stack.reserveCapacity(256)

        struct BoxCandidate {
            let minX: Int
            let minY: Int
            let maxX: Int
            let maxY: Int
            let innerX0: Int
            let innerY0: Int
            let innerX1: Int
            let innerY1: Int
        }

        var candidates: [BoxCandidate] = []

        for y in 0..<h {
            let rowOff = y * w
            for x in 0..<w {
                let idx = rowOff + x
                if visited[idx] != 0 || gray.pixels[idx] >= darkThresh { continue }

                visited[idx] = 1
                stack.removeAll(keepingCapacity: true)
                stack.append(idx)

                var minX = x, maxX = x, minY = y, maxY = y, area = 0
                while let cur = stack.popLast() {
                    let cy = cur / w
                    let cx = cur - cy * w
                    area += 1
                    if cx < minX { minX = cx }
                    if cx > maxX { maxX = cx }
                    if cy < minY { minY = cy }
                    if cy > maxY { maxY = cy }

                    let ny0 = max(0, cy - 1)
                    let ny1 = min(h - 1, cy + 1)
                    let nx0 = max(0, cx - 1)
                    let nx1 = min(w - 1, cx + 1)
                    for ny in ny0...ny1 {
                        let nRow = ny * w
                        for nx in nx0...nx1 {
                            let nIdx = nRow + nx
                            if visited[nIdx] == 0 && gray.pixels[nIdx] < darkThresh {
                                visited[nIdx] = 1
                                stack.append(nIdx)
                            }
                        }
                    }
                }

                let bw = maxX - minX + 1
                let bh = maxY - minY + 1
                guard bw >= minWPage && bw <= maxWPage && bh >= minHPage && bh <= maxHPage else { continue }

                // Compact rehearsal box aspect (rejects wide text callouts like "SOLOS BEGIN HERE")
                let aspect = Double(bw) / Double(bh)
                guard aspect >= 0.52 && aspect <= 2.15 else { continue }

                // Verify all 4 outer edges have strong continuous border ink (closed rectangle, not volta bracket)
                func horizCoverage(yStart: Int, yEnd: Int) -> Double {
                    var covered = 0
                    for xx in minX...maxX {
                        var hit = false
                        for yy in max(0, yStart)...min(h - 1, yEnd) {
                            if gray.pixels[yy * w + xx] < darkThresh {
                                hit = true
                                break
                            }
                        }
                        if hit { covered += 1 }
                    }
                    return Double(covered) / Double(bw)
                }

                func vertCoverage(xStart: Int, xEnd: Int) -> Double {
                    var covered = 0
                    for yy in minY...maxY {
                        let r = yy * w
                        var hit = false
                        for xx in max(0, xStart)...min(w - 1, xEnd) {
                            if gray.pixels[r + xx] < darkThresh {
                                hit = true
                                break
                            }
                        }
                        if hit { covered += 1 }
                    }
                    return Double(covered) / Double(bh)
                }

                let topCov = horizCoverage(yStart: minY, yEnd: min(maxY, minY + 2))
                let botCov = horizCoverage(yStart: max(minY, maxY - 2), yEnd: maxY)
                let leftCov = vertCoverage(xStart: minX, xEnd: min(maxX, minX + 2))
                let rightCov = vertCoverage(xStart: max(minX, maxX - 2), xEnd: maxX)

                guard topCov >= 0.78 && botCov >= 0.78 && leftCov >= 0.78 && rightCov >= 0.78 else { continue }

                // Measure exact stroke thickness on each side so the interior crop cleanly excludes all 4 borders
                let maxStroke = max(4, min(bw, bh) / 5)
                var topThick = 1
                while topThick < maxStroke && horizCoverage(yStart: minY + topThick, yEnd: minY + topThick) >= 0.60 {
                    topThick += 1
                }
                var botThick = 1
                while botThick < maxStroke && horizCoverage(yStart: maxY - botThick, yEnd: maxY - botThick) >= 0.60 {
                    botThick += 1
                }
                var leftThick = 1
                while leftThick < maxStroke && vertCoverage(xStart: minX + leftThick, xEnd: minX + leftThick) >= 0.60 {
                    leftThick += 1
                }
                var rightThick = 1
                while rightThick < maxStroke && vertCoverage(xStart: maxX - rightThick, xEnd: maxX - rightThick) >= 0.60 {
                    rightThick += 1
                }

                let innerX0 = minX + leftThick + 1
                let innerX1 = maxX - rightThick
                let innerY0 = minY + topThick + 1
                let innerY1 = maxY - botThick
                guard innerX1 - innerX0 >= 5 && innerY1 - innerY0 >= 6 else { continue }

                // Verify interior contains a glyph (not an empty box or solid black square)
                var innerDark = 0
                let innerTotal = (innerX1 - innerX0) * (innerY1 - innerY0)
                for yy in innerY0..<innerY1 {
                    let r = yy * w
                    for xx in innerX0..<innerX1 where gray.pixels[r + xx] < darkThresh {
                        innerDark += 1
                    }
                }
                let innerRatio = Double(innerDark) / Double(max(1, innerTotal))
                guard innerDark >= 6 && innerRatio >= 0.035 && innerRatio <= 0.68 else { continue }

                candidates.append(
                    BoxCandidate(
                        minX: minX,
                        minY: minY,
                        maxX: maxX,
                        maxY: maxY,
                        innerX0: innerX0,
                        innerY0: innerY0,
                        innerX1: innerX1,
                        innerY1: innerY1
                    )
                )
            }
        }

        // Remove any candidate strictly enclosed inside a larger candidate
        let filtered = candidates.filter { c in
            !candidates.contains { outer in
                (outer.minX != c.minX || outer.minY != c.minY || outer.maxX != c.maxX || outer.maxY != c.maxY)
                    && outer.minX <= c.minX && outer.minY <= c.minY
                    && outer.maxX >= c.maxX && outer.maxY >= c.maxY
            }
        }

        return filtered
            .map { c in
                let minXS = Double(c.minX) * scale
                let maxXS = Double(c.maxX) * scale
                return DetectedRehearsalBox(
                    stripCenterX: 0.5 * (minXS + maxXS),
                    stripMinX: minXS,
                    stripMaxX: maxXS,
                    pageX0: c.minX,
                    pageY0: c.minY,
                    pageX1: c.maxX,
                    pageY1: c.maxY,
                    innerPageX0: c.innerX0,
                    innerPageY0: c.innerY0,
                    innerPageX1: c.innerX1,
                    innerPageY1: c.innerY1
                )
            }
            .sorted { $0.stripCenterX < $1.stripCenterX }
    }
}
