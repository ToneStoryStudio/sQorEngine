import Foundation

/// Raw object detection bounding box in bar-crop pixel coordinates (`320 x W`).
public struct RawBox: Sendable, Equatable {
    public var x1: Double
    public var y1: Double
    public var x2: Double
    public var y2: Double
    public var conf: Double
    public var label: String

    public var xc: Double { 0.5 * (x1 + x2) }
    public var yc: Double { 0.5 * (y1 + y2) }
    public var width: Double { x2 - x1 }
    public var height: Double { y2 - y1 }

    public init(x1: Double, y1: Double, x2: Double, y2: Double, conf: Double, label: String) {
        self.x1 = x1
        self.y1 = y1
        self.x2 = x2
        self.y2 = y2
        self.conf = conf
        self.label = label
    }
}

/// Center-based bounding box coordinates stored in JSON annotations & QA datasets.
public struct AnnotationCoord: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Labeled musical primitive annotation attached to a sliced bar crop.
public struct BarAnnotation: Codable, Sendable, Equatable {
    public var label: String
    public var confidence: Double
    public var coordinates: AnnotationCoord

    public init(label: String, confidence: Double = 1.0, coordinates: AnnotationCoord) {
        self.label = label
        self.confidence = confidence
        self.coordinates = coordinates
    }

    private enum CodingKeys: String, CodingKey {
        case label
        case confidence
        case coordinates
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.label = try container.decode(String.self, forKey: .label)
        self.confidence = try container.decodeIfPresent(Double.self, forKey: .confidence) ?? 1.0
        self.coordinates = try container.decode(AnnotationCoord.self, forKey: .coordinates)
    }
}
