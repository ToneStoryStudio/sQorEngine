import Foundation

/// A single rectified canonical `320px` (`staffSpace = 20px`) system strip produced by an optional
/// external page preprocessor (e.g., a camera perspective/dewarp module injected by a host app).
public struct PreprocessedSystemStrip: Sendable {
    public let system: DetectedSystem
    public let stripGray: GrayImage
    public let verifiedCenterY: Double
    public let xLeftOnStrip: Int

    public init(
        system: DetectedSystem,
        stripGray: GrayImage,
        verifiedCenterY: Double,
        xLeftOnStrip: Int
    ) {
        self.system = system
        self.stripGray = stripGray
        self.verifiedCenterY = verifiedCenterY
        self.xLeftOnStrip = xLeftOnStrip
    }
}

/// Output of an external page preprocessing pass consumed by `LeadSheetSlicer`.
public struct PreprocessedPageResult: Sendable {
    public let rectifiedSystems: [PreprocessedSystemStrip]
    public let headerPageGray: GrayImage
    public let headerFirstSystem: DetectedSystem?
    public let coarseDeskewDegrees: Double
    public let globalStaffSpace: Double

    public init(
        rectifiedSystems: [PreprocessedSystemStrip],
        headerPageGray: GrayImage,
        headerFirstSystem: DetectedSystem?,
        coarseDeskewDegrees: Double = 0.0,
        globalStaffSpace: Double = PageSlicer.staffSpacePx
    ) {
        self.rectifiedSystems = rectifiedSystems
        self.headerPageGray = headerPageGray
        self.headerFirstSystem = headerFirstSystem
        self.coarseDeskewDegrees = coarseDeskewDegrees
        self.globalStaffSpace = globalStaffSpace
    }
}

/// Pluggable page preprocessing hook (such as mobile camera perspective/ribbon unwarping)
/// injected by host apps or commercial extensions without coupling `sQorCore` to camera code.
public protocol PagePreprocessor: Sendable {
    func preprocessPage(_ rawGray: GrayImage) -> PreprocessedPageResult
}
