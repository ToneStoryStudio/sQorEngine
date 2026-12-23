import Foundation

/// Supported pluggable export formats for `LeadSheet`.
public enum ExportFormat: String, CaseIterable, Sendable, Hashable {
    case musicxml
    case mxl
    case json
    case midi
    case abc
    case chordpro

    public var fileExtension: String {
        switch self {
        case .musicxml: return "musicxml"
        case .mxl: return "mxl"
        case .json: return "json"
        case .midi: return "mid"
        case .abc: return "abc"
        case .chordpro: return "cho"
        }
    }

    public init?(argument: String) {
        switch argument.lowercased() {
        case "musicxml", "xml": self = .musicxml
        case "mxl": self = .mxl
        case "json": self = .json
        case "midi", "mid": self = .midi
        case "abc": self = .abc
        case "chordpro", "cho", "chopro": self = .chordpro
        default: return nil
        }
    }
}

/// Pluggable exporter protocol consuming the clean `LeadSheet` IR.
public protocol LeadSheetExporter: Sendable {
    var format: ExportFormat { get }
    func export(_ leadSheet: LeadSheet) throws -> Data
}

public extension LeadSheet {
    /// Convenience helper to export directly to any supported format.
    func export(as format: ExportFormat) throws -> Data {
        switch format {
        case .musicxml:
            return try MusicXMLExporter(compressed: false).export(self)
        case .mxl:
            return try MusicXMLExporter(compressed: true).export(self)
        case .json:
            return try JSONExporter().export(self)
        case .midi:
            return try MIDIExporter().export(self)
        case .abc:
            return try ABCExporter().export(self)
        case .chordpro:
            return try ChordProExporter().export(self)
        }
    }
}
