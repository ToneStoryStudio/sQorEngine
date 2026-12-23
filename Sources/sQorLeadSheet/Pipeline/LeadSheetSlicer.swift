import CoreGraphics
import Foundation
import sQorCore

/// One sliced single-staff system on a lead-sheet page, pairing `sQorCore.PageSlicer`'s
/// canonical `320px` (`staffCenterY = 172`, `1 staffSpace = 20px`) atomic bar crops with
/// full unclipped inter-staff bands for chords, rehearsal marks, and multi-verse lyrics.
public struct LeadSheetSystemSlice: Sendable {
    public let pageNumber: Int
    public let system: DetectedSystem
    public let stripGray: GrayImage
    public let verifiedCenterY: Double
    public let xLeftOnStrip: Int
    public let barlineXs: [Int]
    public let bars: [SlicedBar]
    public let textBands: InterStaffTextBands?

    public init(
        pageNumber: Int,
        system: DetectedSystem,
        stripGray: GrayImage,
        verifiedCenterY: Double,
        xLeftOnStrip: Int,
        barlineXs: [Int],
        bars: [SlicedBar],
        textBands: InterStaffTextBands?
    ) {
        self.pageNumber = pageNumber
        self.system = system
        self.stripGray = stripGray
        self.verifiedCenterY = verifiedCenterY
        self.xLeftOnStrip = xLeftOnStrip
        self.barlineXs = barlineXs
        self.bars = bars
        self.textBands = textBands
    }
}

/// Complete sliced output for one page of a lead-sheet PDF or camera capture.
public struct LeadSheetPageSlice: Sendable {
    public let pageNumber: Int
    public let pageWidth: Int
    public let pageHeight: Int
    public let skewAngleDegrees: Double
    public let globalStaffSpace: Double
    public let detectedBPM: Double?
    public let detectedSwing: Bool
    public let pageHeaderGray: GrayImage?
    public let systems: [LeadSheetSystemSlice]

    public var totalBars: Int {
        systems.reduce(0) { $0 + $1.bars.count }
    }
}

/// Complete sliced output across all requested pages of a lead sheet.
public struct LeadSheetDocumentSlice: Sendable {
    public let sourceURL: URL
    public let totalPagesInDocument: Int
    public let pages: [LeadSheetPageSlice]

    public var detectedBPM: Double? {
        pages.compactMap(\.detectedBPM).first
    }

    public var detectedSwing: Bool {
        pages.contains(where: \.detectedSwing)
    }

    public var allBars: [SlicedBar] {
        pages.flatMap { $0.systems.flatMap(\.bars) }
    }
}

/// Production lead-sheet slicer backed directly by `sQorCore.PageSlicer`.
/// Uses the exact shared `320px` (`staffSpace = 20px`, `staffCenterY = 172`) 1-bar contract
/// plus full-height inter-staff bands for chords, roadmaps, and stacked multi-verse lyrics.
public struct LeadSheetSlicer: Sendable {
    public var targetPDFHeight: Int
    public var barMarginPx: Int
    /// Lead sheets frequently contain compact `2/4`, whole-note, or pickup bars narrower than 240px.
    public var minBarWidthPx: Int

    public init(targetPDFHeight: Int = 2400, barMarginPx: Int = 24, minBarWidthPx: Int = 140) {
        self.targetPDFHeight = targetPDFHeight
        self.barMarginPx = barMarginPx
        self.minBarWidthPx = minBarWidthPx
    }

    /// Slices all (or selected 1-based) pages of a PDF or image file into atomic 1-bar crops
    /// and unclipped inter-staff text bands. Optionally accepts a custom `PagePreprocessor`
    /// (for example, a mobile camera dewarp plugin) to rectify raw camera captures.
    public func slice(
        url: URL,
        pageNumbers: [Int]? = nil,
        pagePreprocessor: (any PagePreprocessor)? = nil
    ) throws -> LeadSheetDocumentSlice {
        let firstLoad = try GrayImage.load(from: url, pageNum: pageNumbers?.first ?? 1, targetPDFHeight: targetPDFHeight)
        let totalPages = max(1, firstLoad.totalPages)
        let pagesToProcess: [Int]
        if let explicit = pageNumbers, !explicit.isEmpty {
            pagesToProcess = explicit
        } else {
            pagesToProcess = Array(1...totalPages)
        }

        var slicedPages: [LeadSheetPageSlice] = []
        slicedPages.reserveCapacity(pagesToProcess.count)

        for (idx, pageNum) in pagesToProcess.enumerated() {
            let rawGray: GrayImage
            if idx == 0 && pageNum == (pageNumbers?.first ?? 1) {
                rawGray = firstLoad.image
            } else {
                rawGray = try GrayImage.load(from: url, pageNum: pageNum, targetPDFHeight: targetPDFHeight).image
            }

            if let preprocessor = pagePreprocessor {
                let camPage = preprocessor.preprocessPage(rawGray)
                let bpm: Double?
                let swing: Bool
                if pageNum == 1, let hdrSys = camPage.headerFirstSystem {
                    bpm = PageSlicer.detectTempoBPM(in: camPage.headerPageGray, firstSystem: hdrSys)
                    swing = PageSlicer.detectSwingIndication(in: camPage.headerPageGray, firstSystem: hdrSys)
                } else {
                    bpm = nil
                    swing = false
                }

                var systemSlices: [LeadSheetSystemSlice] = []
                for rectSys in camPage.rectifiedSystems {
                    let barXs = PageSlicer.detectBarlinesInStrip(
                        rectSys.stripGray,
                        staffCenterY: rectSys.verifiedCenterY,
                        minBarWidthPx: minBarWidthPx
                    )
                    let bars = PageSlicer.sliceSystemIntoBars(
                        strip: rectSys.stripGray,
                        systemIdx: rectSys.system.systemIdx,
                        barlineXs: barXs,
                        staffCenterY: rectSys.verifiedCenterY,
                        marginPx: barMarginPx
                    )
                    systemSlices.append(
                        LeadSheetSystemSlice(
                            pageNumber: pageNum,
                            system: rectSys.system,
                            stripGray: rectSys.stripGray,
                            verifiedCenterY: rectSys.verifiedCenterY,
                            xLeftOnStrip: rectSys.xLeftOnStrip,
                            barlineXs: barXs,
                            bars: bars,
                            textBands: nil
                        )
                    )
                }
                slicedPages.append(
                    LeadSheetPageSlice(
                        pageNumber: pageNum,
                        pageWidth: camPage.headerPageGray.width,
                        pageHeight: camPage.headerPageGray.height,
                        skewAngleDegrees: camPage.coarseDeskewDegrees,
                        globalStaffSpace: camPage.globalStaffSpace,
                        detectedBPM: bpm,
                        detectedSwing: swing,
                        pageHeaderGray: nil,
                        systems: systemSlices
                    )
                )
            } else {
                let flatGray = PageSlicer.normalizeIllumination(rawGray)
                let (deskewed, angle) = PageSlicer.deskewPage(flatGray)
                let (detectedSystems, globalSp) = PageSlicer.detectSystems(deskewed)
                let systems = appendTrailingStubSystems(
                    in: deskewed,
                    existingSystems: detectedSystems,
                    globalStaffSpace: globalSp
                )
                let bands = PageSlicer.extractInterStaffTextBands(from: deskewed, systems: systems)
                let bandsBySys = Dictionary(uniqueKeysWithValues: bands.map { ($0.systemIdx, $0) })

                let bpm: Double?
                let swing: Bool
                let headerGray: GrayImage?
                if pageNum == 1, let firstSys = systems.first {
                    bpm = PageSlicer.detectTempoBPM(in: deskewed, firstSystem: firstSys)
                    swing = PageSlicer.detectSwingIndication(in: deskewed, firstSystem: firstSys)
                    // Crop the page-1 title/subtitle/composer header strictly above System 0's chords & tempo
                    let headerBot = Int(round(firstSys.topLineY - firstSys.staffSpace * 3.6))
                    if headerBot >= 60 && headerBot < deskewed.height {
                        headerGray = deskewed.crop(x0: 0, y0: 0, x1: deskewed.width, y1: headerBot)
                    } else {
                        headerGray = nil
                    }
                } else {
                    bpm = nil
                    swing = false
                    headerGray = nil
                }

                var systemSlices: [LeadSheetSystemSlice] = []
                systemSlices.reserveCapacity(systems.count)

                for sys in systems {
                    let (strip, centerY, xLeftOnStrip) = PageSlicer.extractNormalizedSystemStrip(deskewed, system: sys)
                    let barXs = PageSlicer.detectBarlinesInStrip(
                        strip,
                        staffCenterY: centerY,
                        minBarWidthPx: minBarWidthPx
                    )
                    let bars = PageSlicer.sliceSystemIntoBars(
                        strip: strip,
                        systemIdx: sys.systemIdx,
                        barlineXs: barXs,
                        staffCenterY: centerY,
                        marginPx: barMarginPx
                    )
                    systemSlices.append(
                        LeadSheetSystemSlice(
                            pageNumber: pageNum,
                            system: sys,
                            stripGray: strip,
                            verifiedCenterY: centerY,
                            xLeftOnStrip: xLeftOnStrip,
                            barlineXs: barXs,
                            bars: bars,
                            textBands: bandsBySys[sys.systemIdx]
                        )
                    )
                }

                slicedPages.append(
                    LeadSheetPageSlice(
                        pageNumber: pageNum,
                        pageWidth: deskewed.width,
                        pageHeight: deskewed.height,
                        skewAngleDegrees: angle,
                        globalStaffSpace: globalSp,
                        detectedBPM: bpm,
                        detectedSwing: swing,
                        pageHeaderGray: headerGray,
                        systems: systemSlices
                    )
                )
            }
        }

        return LeadSheetDocumentSlice(
            sourceURL: url,
            totalPagesInDocument: totalPages,
            pages: slicedPages
        )
    }

    /// Recovers a short trailing 1-bar stub system below the last full-width system
    /// (e.g., a 1-measure final cadence occupying only 10–25% of page width, below `PageSlicer`'s
    /// full-page staff-width threshold). Runs ONLY on pages that already have `>= 1` verified system,
    /// anchored directly to the page's known `xLeft` and `globalStaffSpace`.
    private func appendTrailingStubSystems(
        in gray: GrayImage,
        existingSystems: [DetectedSystem],
        globalStaffSpace sp: Double
    ) -> [DetectedSystem] {
        guard !existingSystems.isEmpty, sp >= 6.0, sp <= 35.0 else {
            return existingSystems
        }

        let w = gray.width
        let h = gray.height
        let staffHeight = 4.0 * sp
        guard w > 120, h > Int(staffHeight * 2.0) else {
            return existingSystems
        }

        // Anchor horizontally to the consistent left margin of the page's systems
        let refXLeft: Int
        if existingSystems.count >= 2 {
            refXLeft = existingSystems.dropFirst().map(\.xLeft).min() ?? existingSystems[0].xLeft
        } else {
            refXLeft = existingSystems[0].xLeft
        }
        let searchX0 = max(0, refXLeft - Int(round(sp * 3.0)))
        let searchX1 = min(w, refXLeft + Int(round(sp * 45.0)))
        let minStubWidth = max(55, Int(round(sp * 4.5)))
        guard searchX1 - searchX0 >= minStubWidth else {
            return existingSystems
        }

        var systems = existingSystems
        let darkThresh: UInt8 = 165

        while let lastSys = systems.last {
            let lastBottomY = lastSys.topLineY + 4.0 * lastSys.staffSpace
            let yScanStart = Int(round(lastBottomY + sp * 2.5))
            let yScanEnd = h - Int(round(staffHeight + sp * 1.5))
            guard yScanEnd > yScanStart else { break }

            var bestYTop: Int? = nil
            var bestScore: Double = 0.0
            var bestXLeft = searchX0
            var bestXRight = searchX0

            for yTop in yScanStart..<yScanEnd {
                let lineYs = (0..<5).map { Int(round(Double(yTop) + Double($0) * sp)) }
                let midYs = (0..<4).map { Int(round(Double(yTop) + (Double($0) + 0.5) * sp)) }
                guard lineYs[0] >= 1, lineYs[4] + 1 < h else { continue }

                // Mark columns where >= 4 of the 5 staff lines have ink within ±1px vertically
                var runStart = -1
                var bestRunStart = -1
                var bestRunEnd = -1
                var gap = 0

                for x in searchX0..<searchX1 {
                    var linesHit = 0
                    for ly in lineYs {
                        if gray.pixels[(ly - 1) * w + x] < darkThresh
                            || gray.pixels[ly * w + x] < darkThresh
                            || gray.pixels[(ly + 1) * w + x] < darkThresh
                        {
                            linesHit += 1
                        }
                    }
                    if linesHit >= 4 {
                        if runStart < 0 { runStart = x }
                        gap = 0
                        let curEnd = x
                        if curEnd - runStart > bestRunEnd - bestRunStart {
                            bestRunStart = runStart
                            bestRunEnd = curEnd
                        }
                    } else if runStart >= 0 {
                        gap += 1
                        if gap > 4 {
                            runStart = -1
                            gap = 0
                        }
                    }
                }

                let runW = bestRunEnd - bestRunStart + 1
                guard runW >= minStubWidth else { continue }
                // Must start near the page's left staff margin
                guard abs(bestRunStart - refXLeft) <= Int(round(sp * 3.5)) else { continue }

                // Verify all 5 individual staff lines have strong horizontal coverage (>= 75%)
                // AND the 4 inter-line midpoints are predominantly white (<= 45% dark)
                var minLineCov = 1.0
                var sumLineCov = 0.0
                for ly in lineYs {
                    var hits = 0
                    for x in bestRunStart...bestRunEnd {
                        if gray.pixels[(ly - 1) * w + x] < darkThresh
                            || gray.pixels[ly * w + x] < darkThresh
                            || gray.pixels[(ly + 1) * w + x] < darkThresh
                        {
                            hits += 1
                        }
                    }
                    let cov = Double(hits) / Double(runW)
                    minLineCov = min(minLineCov, cov)
                    sumLineCov += cov
                }
                guard minLineCov >= 0.72 else { continue }

                var sumMidInk = 0.0
                for my in midYs {
                    var hits = 0
                    for x in bestRunStart...bestRunEnd where gray.pixels[my * w + x] < darkThresh {
                        hits += 1
                    }
                    sumMidInk += Double(hits) / Double(runW)
                }
                let meanMidInk = sumMidInk / 4.0
                guard meanMidInk <= 0.45 else { continue }

                let score = (sumLineCov / 5.0) - meanMidInk
                if score > bestScore {
                    bestScore = score
                    bestYTop = yTop
                    bestXLeft = bestRunStart
                    bestXRight = bestRunEnd
                }
            }

            guard let foundYTop = bestYTop, bestScore >= 0.45 else {
                break
            }

            // Refine exact right edge rightward in case stub extends slightly beyond initial scan window
            let lineYs = (0..<5).map { Int(round(Double(foundYTop) + Double($0) * sp)) }
            var refinedRight = bestXRight
            var missStreak = 0
            for x in bestXRight..<w {
                var hits = 0
                for ly in lineYs {
                    if gray.pixels[(ly - 1) * w + x] < darkThresh
                        || gray.pixels[ly * w + x] < darkThresh
                        || gray.pixels[(ly + 1) * w + x] < darkThresh
                    {
                        hits += 1
                    }
                }
                if hits >= 4 {
                    refinedRight = x
                    missStreak = 0
                } else {
                    missStreak += 1
                    if missStreak > 6 { break }
                }
            }

            let stubSys = DetectedSystem(
                systemIdx: systems.count,
                topLineY: Double(foundYTop),
                centerY: Double(foundYTop) + 2.0 * sp,
                staffSpace: sp,
                xLeft: bestXLeft,
                xRight: refinedRight,
                combScore: bestScore
            )
            systems.append(stubSys)
        }

        return systems
    }
}
