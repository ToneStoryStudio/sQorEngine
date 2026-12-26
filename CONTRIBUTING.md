# Contributing to sQorEngine

Thank you for your interest in **sQorEngine**!

Whether you are reporting a recognition edge case, improving documentation, or submitting a pull request, please review the guidelines below first.

---

## Dual-License Contributor Grant (Important)

`sQorEngine` is dual-licensed under **GNU AGPL-3.0** and a **Commercial OEM License** offered by **ToneStory Studio™** (see [`LICENSE`](LICENSE) and [`COMMERCIAL-LICENSE.md`](COMMERCIAL-LICENSE.md)).

To keep both licensing tracks legally sound, **all accepted pull requests must include a contributor license grant**. By submitting a pull request to this repository, you confirm that:

1. Your contribution is your original work (or you have the right to submit it).
2. You grant **ToneStory Studio™** a perpetual, worldwide, non-exclusive, royalty-free, irrevocable copyright and patent license to use, modify, distribute, and sublicense your contribution under both **AGPL-3.0** and **ToneStory Studio™'s Commercial OEM License**.

For larger contributions, please open an [Issue](https://github.com/ToneStoryStudio/sQorEngine/issues) or [Discussion](https://github.com/ToneStoryStudio/sQorEngine/discussions) first to align on scope before writing code.

---

## Clean-Room & Copyright Hygiene

- **Never upload or commit copyrighted sheet music** (PDFs, scans, crops, or MusicXML exports of copyrighted works) in pull requests, unit tests, issues, or discussions.
- For bug reports and regression tests, use **public-domain / CC0 scores** (e.g. pre-1929 works or PDMX `cc-zero` / `publicdomain`) or minimal synthetic examples engraved in MuseScore or LilyPond.

---

## Engineering Standards

`sQorEngine` is built as a zero-dependency, Apple-native SwiftPM SDK. Please keep pull requests aligned with these invariants:

1. **Swift 6 Strict Concurrency:** `Package.swift` targets `swift-tools-version: 6.0` (Swift 6 language mode). All targets and tests must compile with **zero concurrency warnings and zero errors**. Prefer compiler-checked `Sendable` over `@unchecked Sendable`.
2. **Zero Third-Party Dependencies:** Keep `Package.swift` free of external package dependencies (Apple system frameworks only: CoreML, Vision, Accelerate, PDFKit, CoreGraphics, Foundation, zlib).
3. **Notation-Agnostic `sQorCore`:** Shared page slicing, strip geometry, `YOLOStripDetector`, `PagePreprocessor`, and `Form/` (`SongFormEngine`, `RoadmapTextParser`, `AboveStaffFormDetector`) must remain notation-agnostic with no pitched lead-sheet assumptions.
4. **MusicXML Quarantine & XSD Validation:** `Sources/sQorLeadSheet/Exporters/MusicXMLExporter.swift` is the **sole** Swift file allowed to construct MusicXML markup or `.mxl` containers (enforced automatically by `ExportersTests`). All exported MusicXML changes must pass offline W3C MusicXML 4.0 `xmllint` XSD validation.
5. **No Single-Sheet Overfitting:** Decoder changes should generalize across engravers and fonts, not hard-code heuristics for a single PDF.

---

## Local Verification

Before opening a pull request, run:

```bash
swift test
swift build -c release
```

Both commands must pass cleanly on Apple Silicon macOS with zero errors.
