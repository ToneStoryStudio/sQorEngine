import Foundation
import Testing
@testable import sQorCore

@Suite("sQorCore Shared Geometry, Inter-Staff Bands & NMS")
struct sQorCoreTests {
    @Test("Locked canonical sQor strip geometry matches 20px staffSpace / 320px height / 172px center")
    func lockedGeometryContract() {
        #expect(PageSlicer.staffSpacePx == 20.0)
        #expect(PageSlicer.cropHeightPx == 320)
        #expect(PageSlicer.staffCenterY == 172)
        #expect(PageSlicer.strideMultiple == 32)
        #expect(YOLOStripDetector.stripHeight == 320)
        #expect(YOLOStripDetector.stripWidth == 1280)
    }

    @Test("InterStaffTextBands splits vertical gaps cleanly between stacked systems")
    func interStaffBandsSplit() {
        let page = GrayImage(width: 1000, height: 1000, fill: 255)
        let s1 = DetectedSystem(systemIdx: 0, topLineY: 200, centerY: 240, staffSpace: 20, xLeft: 80, xRight: 920, combScore: 1.0)
        let s2 = DetectedSystem(systemIdx: 1, topLineY: 600, centerY: 640, staffSpace: 20, xLeft: 80, xRight: 920, combScore: 1.0)

        let bands = PageSlicer.extractInterStaffTextBands(from: page, systems: [s1, s2])
        #expect(bands.count == 2)
        #expect(bands[0].aboveStaffGray.height > 100)
        #expect(bands[0].belowStaffGray.height > 150)
        #expect(bands[1].aboveStaffGray.height > 100)
        #expect(bands[1].belowStaffGray.height > 150)
    }

    @Test("YOLOStripDetector classAwareNMS suppresses overlapping same-class boxes only")
    func classAwareNMSBehavior() {
        let a = RawBox(x1: 10, y1: 10, x2: 30, y2: 30, conf: 0.9, label: "notehead_solid")
        let b = RawBox(x1: 11, y1: 11, x2: 31, y2: 31, conf: 0.7, label: "notehead_solid")
        let c = RawBox(x1: 10, y1: 10, x2: 30, y2: 30, conf: 0.8, label: "accidental_sharp")

        let kept = YOLOStripDetector.classAwareNMS(boxes: [b, c, a], iouThreshold: 0.60, maxDet: 10)
        #expect(kept.count == 2)
        #expect(kept[0].label == "notehead_solid" && kept[0].conf == 0.9)
        #expect(kept[1].label == "accidental_sharp")
    }

    @Test("Public sQorCore types conform to Sendable under Swift 6 language mode")
    func sendableConformances() {
        func requireSendable<T: Sendable>(_: T.Type) {}
        requireSendable(YOLOStripDetector.self)
        requireSendable(GrayImage.self)
        requireSendable(DetectedSystem.self)
        requireSendable(SlicedBar.self)
        requireSendable(InterStaffTextBands.self)
        requireSendable(RawBox.self)
        requireSendable(FormMeasure.self)
        requireSendable(FormTimeline.self)
        requireSendable(FormOptions.self)
    }
}
