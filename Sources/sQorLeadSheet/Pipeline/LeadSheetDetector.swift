import Foundation
import sQorCore

/// Detected musical primitive output by `LeadSheetDetector` (`sqor-leadsheet-v1.mlmodelc`).
public struct SymbolDetection: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, Hashable, CaseIterable {
        // Core rhythmic & barline primitives
        case noteheadFilled = "notehead_solid"
        case noteheadHalf = "notehead_open"
        case noteheadWhole = "notehead_whole"
        case stem = "stem"
        case beam = "beam"
        case flagUp8th = "flag_up_8th"
        case flagDown8th = "flag_down_8th"
        case flagUp16th = "flag_up_16th"
        case flagDown16th = "flag_down_16th"
        case flagUp32nd = "flag_up_32nd"
        case flagDown32nd = "flag_down_32nd"
        case tuplet2 = "tuplet_2"
        case tuplet3 = "tuplet_3"
        case tuplet4 = "tuplet_4"
        case tuplet5 = "tuplet_5"
        case tuplet6 = "tuplet_6"
        case tuplet7 = "tuplet_7"
        case tupletBracket = "tuplet_bracket"
        case restWhole = "rest_whole"
        case restHalf = "rest_half"
        case restQuarter = "rest_quarter"
        case restEighth = "rest_8th"
        case rest16th = "rest_16th"
        case rest32nd = "rest_32nd"
        case barline = "barline"
        case timeSigCommon = "time_sig_common"
        case timeSigCut = "time_sig_cut"
        case timeSig0 = "time_sig_0"
        case timeSig1 = "time_sig_1"
        case timeSig2 = "time_sig_2"
        case timeSig3 = "time_sig_3"
        case timeSig4 = "time_sig_4"
        case timeSig5 = "time_sig_5"
        case timeSig6 = "time_sig_6"
        case timeSig7 = "time_sig_7"
        case timeSig8 = "time_sig_8"
        case timeSig9 = "time_sig_9"
        case tempoMark = "tempo_mark"
        case augmentationDot = "augmentation_dot"
        case accent = "accent"
        case tieArc = "tie_arc"

        // Pitched & Lead-Sheet extensions
        case clefTreble = "clef_treble"
        case clefBass = "clef_bass"
        case clefAlto = "clef_alto"
        case accidentalSharp = "accidental_sharp"
        case accidentalFlat = "accidental_flat"
        case accidentalNatural = "accidental_natural"
        case accidentalDoubleSharp = "accidental_double_sharp"
        case accidentalDoubleFlat = "accidental_double_flat"
        case barlineRepeatLeft = "barline_repeat_left"
        case barlineRepeatRight = "barline_repeat_right"
        case barlineDouble = "barline_double"
        case barlineFinal = "barline_final"
        case voltaBracket = "volta_bracket"
        case segno = "segno"
        case coda = "coda"
        case fermata = "fermata"
        case slurArc = "slur_arc"
    }

    public var kind: Kind
    /// Bounding box in bar-crop pixel coordinates (`320 x W`).
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var confidence: Float

    public var centerX: Double { x + width / 2.0 }
    public var centerY: Double { y + height / 2.0 }

    public init(kind: Kind, x: Double, y: Double, width: Double, height: Double, confidence: Float) {
        self.kind = kind
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.confidence = confidence
    }
}

public enum LeadSheetDetectorError: Error, LocalizedError, Sendable {
    case modelNotFound(URL)

    public var errorDescription: String? {
        switch self {
        case .modelNotFound(let url):
            return "CoreML lead-sheet model not found at \(url.path) (download sqor-leadsheet-v1.mlmodelc.zip from ToneStoryStudio/sQorEngine GitHub Releases)"
        }
    }
}

/// Apple Silicon CoreML YOLO11s lead-sheet symbol detector backed by `sQorCore.YOLOStripDetector`.
/// Uses the exact shared `1 x 3 x 320 x 1280` 1:1 native strip geometry and `nms = False` decode.
public final class LeadSheetDetector: @unchecked Sendable {
    public static let validClasses: [String] = SymbolDetection.Kind.allCases.map(\.rawValue)

    public let modelURL: URL
    private let stripDetector: YOLOStripDetector

    public init(modelURL: URL, classNames: [String] = LeadSheetDetector.validClasses) throws {
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw LeadSheetDetectorError.modelNotFound(modelURL)
        }
        self.modelURL = modelURL
        self.stripDetector = try YOLOStripDetector.shared(modelURL: modelURL, classNames: classNames)
    }

    /// Runs `sqor-leadsheet-v1.mlmodelc` on a canonical `320 x W` `SlicedBar` crop at strict 1:1 scale.
    public func detect(
        in bar: SlicedBar,
        minConfidence: Double = 0.20,
        iouThreshold: Double = 0.60,
        maxDetections: Int = 500
    ) throws -> [SymbolDetection] {
        let rawBoxes = try stripDetector.predictRawBoxes(
            cropGray: bar.cropGray,
            minConf: minConfidence,
            iouThreshold: iouThreshold,
            maxDet: maxDetections
        )
        return rawBoxes.compactMap { box in
            guard let kind = SymbolDetection.Kind(rawValue: box.label) else { return nil }
            return SymbolDetection(
                kind: kind,
                x: box.x1,
                y: box.y1,
                width: box.width,
                height: box.height,
                confidence: Float(box.conf)
            )
        }
    }
}
