import Foundation
import sQorCore
import sQorLeadSheet

private func printUsage() {
    let text = """
    sqor-leadsheet — offline Lead-Sheet OMR & Exporter CLI (sQorEngine / sQorLeadSheet v1)

    USAGE:
      sqor-leadsheet demo [--format <fmt>] [--transpose <semitones>] [--out <path>]
      sqor-leadsheet convert <input.json|input.pdf> [--format <fmt>] [--transpose <semitones>] [--model <path.mlmodelc>] [--debug-boxes <dir>] [--out <path>]
      sqor-leadsheet batch --out-dir <dir> [--formats <fmt1,fmt2>] [--model <path.mlmodelc>] [--transpose <semitones>] [--list <paths.txt>] [<input1.pdf> ...]
      sqor-leadsheet slice <input.pdf|image> [--out-dir <dir>] [--ocr]

    FORMATS:
      musicxml (default) | mxl | json | midi | abc | chordpro
    """
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

private func parseFlag(_ name: String, in args: [String]) -> String? {
    guard let idx = args.firstIndex(of: name), idx + 1 < args.count else {
        return nil
    }
    return args[idx + 1]
}

private func writeJSONLine(_ obj: [String: Any]) {
    if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
       let line = String(data: data, encoding: .utf8) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
        fflush(stdout)
    }
}

private func runBatch(args: [String]) throws -> Int32 {
    guard let outDirPath = parseFlag("--out-dir", in: args) else {
        FileHandle.standardError.write(Data("Error: batch requires --out-dir <dir>\n".utf8))
        return 2
    }
    let outDir = URL(fileURLWithPath: outDirPath)
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

    let formatsRaw = parseFlag("--formats", in: args) ?? "json,musicxml"
    var formats: [ExportFormat] = []
    for part in formatsRaw.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !part.isEmpty {
        guard let fmt = ExportFormat(argument: part) else {
            FileHandle.standardError.write(Data("Error: unknown format '\(part)' in --formats\n".utf8))
            return 2
        }
        formats.append(fmt)
    }
    if formats.isEmpty {
        FileHandle.standardError.write(Data("Error: --formats must specify at least one format\n".utf8))
        return 2
    }

    let transposeSemitones: Int
    if let tStr = parseFlag("--transpose", in: args) {
        guard let parsed = Int(tStr) else {
            FileHandle.standardError.write(Data("Error: invalid --transpose integer '\(tStr)'\n".utf8))
            return 2
        }
        transposeSemitones = parsed
    } else {
        transposeSemitones = 0
    }

    var inputPaths: [String] = []
    if let listPath = parseFlag("--list", in: args) {
        let content = try String(contentsOfFile: listPath, encoding: .utf8)
        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !trimmed.hasPrefix("#") {
                inputPaths.append(trimmed)
            }
        }
    }

    let flagsWithValues: Set<String> = ["--out-dir", "--formats", "--model", "--transpose", "--list"]
    var i = 1
    while i < args.count {
        let token = args[i]
        if flagsWithValues.contains(token) {
            i += 2
            continue
        }
        if token.hasPrefix("--") {
            i += 1
            continue
        }
        inputPaths.append(token)
        i += 1
    }

    if inputPaths.isEmpty {
        FileHandle.standardError.write(Data("Error: batch requires input paths via --list or positional arguments\n".utf8))
        return 2
    }

    let detector: LeadSheetDetector?
    if let modelPath = parseFlag("--model", in: args) {
        let tLoad = Date()
        detector = try LeadSheetDetector(modelURL: URL(fileURLWithPath: modelPath))
        let loadMs = Int(Date().timeIntervalSince(tLoad) * 1000.0)
        FileHandle.standardError.write(Data("Loaded CoreML model in \(loadMs) ms for \(inputPaths.count) files\n".utf8))
    } else {
        detector = nil
    }
    let recognizer = LeadSheetRecognizer(detector: detector)

    for path in inputPaths {
        autoreleasepool {
            let inputURL = URL(fileURLWithPath: path)
            let stem = inputURL.deletingPathExtension().lastPathComponent
            let ext = inputURL.pathExtension.lowercased()
            let t0 = Date()
            do {
                var sheet: LeadSheet
                if ext == "json" {
                    let data = try Data(contentsOf: inputURL)
                    sheet = try JSONExporter.decode(data)
                } else if ext == "pdf" || ext == "png" || ext == "jpg" || ext == "jpeg" {
                    sheet = try recognizer.recognize(pdfURL: inputURL)
                } else {
                    throw NSError(domain: "sqor-leadsheet", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: "Unsupported input extension '.\(ext)'"
                    ])
                }

                if transposeSemitones != 0 {
                    sheet = sheet.transpose(semitones: transposeSemitones)
                }

                var outputs: [String: String] = [:]
                for fmt in formats {
                    let data = try sheet.export(as: fmt)
                    let outURL = outDir.appendingPathComponent("\(stem).\(fmt.fileExtension)")
                    try data.write(to: outURL, options: .atomic)
                    outputs[fmt.rawValue] = outURL.path
                }

                let elapsedMs = Int(Date().timeIntervalSince(t0) * 1000.0)
                writeJSONLine([
                    "input": path,
                    "stem": stem,
                    "ok": true,
                    "bars": sheet.measures.count,
                    "elapsed_ms": elapsedMs,
                    "outputs": outputs
                ])
            } catch {
                let elapsedMs = Int(Date().timeIntervalSince(t0) * 1000.0)
                writeJSONLine([
                    "input": path,
                    "stem": stem,
                    "ok": false,
                    "elapsed_ms": elapsedMs,
                    "error": error.localizedDescription
                ])
            }
        }
    }
    return 0
}

private func runSliceDiagnostic(args: [String]) throws -> Int32 {
    guard args.count >= 2 else {
        FileHandle.standardError.write(Data("Error: slice requires an input PDF or image path\n".utf8))
        return 2
    }
    let inputURL = URL(fileURLWithPath: args[1])
    let outDirPath = parseFlag("--out-dir", in: args)
    let runOCR = args.contains("--ocr")

    let slicer = LeadSheetSlicer()
    let doc = try slicer.slice(url: inputURL)
    let ocr = VisionChordsLyrics()

    print("Source: \(inputURL.lastPathComponent) (\(doc.totalPagesInDocument) pages)")
    if let bpm = doc.detectedBPM {
        print("Detected Tempo: \(Int(bpm.rounded())) BPM (swing=\(doc.detectedSwing))")
    }

    if let outDirPath {
        let outDir = URL(fileURLWithPath: outDirPath)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    }

    var totalBars = 0
    for page in doc.pages {
        print(String(format: "\nPage %d: skew=%.2f deg, staffSpace=%.2f px, systems=%d, bars=%d",
                     page.pageNumber, page.skewAngleDegrees, page.globalStaffSpace, page.systems.count, page.totalBars))
        for sys in page.systems {
            totalBars += sys.bars.count
            let aboveH = sys.textBands?.aboveStaffGray.height ?? 0
            let belowH = sys.textBands?.belowStaffGray.height ?? 0
            print(String(format: "  System %d: centerY=%.1f, sp=%.2f, strip=%dx%d, barlines=%d, bars=%d, bands=(above:%dpx, below:%dpx)",
                         sys.system.systemIdx, sys.verifiedCenterY, sys.system.staffSpace,
                         sys.stripGray.width, sys.stripGray.height, sys.barlineXs.count, sys.bars.count,
                         aboveH, belowH))

            if let outDirPath {
                let outDir = URL(fileURLWithPath: outDirPath)
                let prefix = String(format: "p%02d_s%02d", page.pageNumber, sys.system.systemIdx)
                try sys.stripGray.writeStripBarlinesPNG(
                    barlineXs: sys.barlineXs,
                    staffCenterY: sys.verifiedCenterY,
                    to: outDir.appendingPathComponent("\(prefix)_strip_barlines.png")
                )
                if let bands = sys.textBands {
                    try bands.aboveStaffGray.writePNG(to: outDir.appendingPathComponent("\(prefix)_above.png"))
                    try bands.belowStaffGray.writePNG(to: outDir.appendingPathComponent("\(prefix)_below.png"))
                }
                for bar in sys.bars {
                    let bName = String(format: "%@_b%02d.png", prefix, bar.barIdx)
                    try bar.cropGray.writePNG(to: outDir.appendingPathComponent(bName))
                }
            }

            if runOCR, let bands = sys.textBands {
                do {
                    let above = try ocr.recognizeAboveStaff(in: bands)
                    let below = try ocr.recognizeBelowStaff(in: bands)
                    if !above.isEmpty {
                        print("    Above OCR: \(above.map(\.text).joined(separator: " | "))")
                    }
                    if !below.isEmpty {
                        print("    Below OCR: \(below.map(\.text).joined(separator: " | "))")
                    }
                } catch {
                    print("    OCR error: \(error.localizedDescription)")
                }
            }
        }
    }
    print("\nTotal sliced atomic bars: \(totalBars)")
    return 0
}

private func run() -> Int32 {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let command = args.first, command != "-h", command != "--help", command != "help" else {
        printUsage()
        return args.isEmpty ? 1 : 0
    }

    do {
        if command == "slice" {
            return try runSliceDiagnostic(args: args)
        }
        if command == "batch" {
            return try runBatch(args: args)
        }

        let formatArg = parseFlag("--format", in: args) ?? "musicxml"
        guard let format = ExportFormat(argument: formatArg) else {
            FileHandle.standardError.write(Data("Error: unknown --format '\(formatArg)'\n".utf8))
            return 2
        }

        let transposeSemitones: Int
        if let tStr = parseFlag("--transpose", in: args) {
            guard let parsed = Int(tStr) else {
                FileHandle.standardError.write(Data("Error: invalid --transpose integer '\(tStr)'\n".utf8))
                return 2
            }
            transposeSemitones = parsed
        } else {
            transposeSemitones = 0
        }

        let outPath = parseFlag("--out", in: args)

        var sheet: LeadSheet
        switch command {
        case "demo":
            sheet = LeadSheet.sampleDemo()

        case "convert":
            guard args.count >= 2 else {
                FileHandle.standardError.write(Data("Error: convert requires an input file path (.json or .pdf)\n".utf8))
                return 2
            }
            let inputURL = URL(fileURLWithPath: args[1])
            let ext = inputURL.pathExtension.lowercased()
            if ext == "json" {
                let data = try Data(contentsOf: inputURL)
                sheet = try JSONExporter.decode(data)
            } else if ext == "pdf" || ext == "png" || ext == "jpg" || ext == "jpeg" {
                let detector: LeadSheetDetector?
                if let modelPath = parseFlag("--model", in: args) {
                    detector = try LeadSheetDetector(modelURL: URL(fileURLWithPath: modelPath))
                } else {
                    detector = nil
                }
                let debugBoxesDir = parseFlag("--debug-boxes", in: args).map { URL(fileURLWithPath: $0) }
                let recognizer = LeadSheetRecognizer(detector: detector)
                sheet = try recognizer.recognize(pdfURL: inputURL, debugBoxesDir: debugBoxesDir)
            } else {
                FileHandle.standardError.write(Data("Error: unsupported input extension '.\(ext)'\n".utf8))
                return 2
            }

        default:
            FileHandle.standardError.write(Data("Error: unknown command '\(command)'\n".utf8))
            printUsage()
            return 2
        }

        if transposeSemitones != 0 {
            sheet = sheet.transpose(semitones: transposeSemitones)
        }

        let outputData = try sheet.export(as: format)
        if let outPath {
            let outURL = URL(fileURLWithPath: outPath)
            try outputData.write(to: outURL, options: .atomic)
            FileHandle.standardError.write(Data("Wrote \(outputData.count) bytes (\(format.rawValue)) -> \(outURL.path)\n".utf8))
        } else {
            FileHandle.standardOutput.write(outputData)
        }
        return 0
    } catch {
        FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
        return 1
    }
}

exit(run())
