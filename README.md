# sQorEngine

Offline Apple Silicon Optical Music Recognition (OMR) SwiftPM SDK (`macOS 13+`, `iOS 16+`) for single-staff pitched lead sheets, song form unfolding, tonal transposition, and multi-format export (W3C MusicXML 4.0 / `.mxl`, JSON v1, SMF Format 1 MIDI, ABC, and ChordPro).

## Products & Targets

- **`sQorCore`**: Notation-agnostic page normalization, illumination flattening, deskew, gutter follower, 5-line comb staff detector, atomic 1-bar slicer (`1 staffSpace = 20px`, `320px` strip, `staffCenterY = 172`, `strideMultiple = 32`, `BARLINE_MARGIN_PX = 24`), `InterStaffTextBands` (dynamic whitespace-gutter splitter with ink-gated top & right-margin extensions), `PagePreprocessor` pluggable preprocessing protocol, `YOLOStripDetector` (`1 × 3 × 320 × 1280` 1:1 center-letterbox + sliding window + raw CoreML decode + class-aware NMS), and **`Form/`** (`SongFormEngine`, `RoadmapTextParser`, `AboveStaffFormDetector` for volta brackets, Segno `𝄋`, Coda `𝄌`, and boxed rehearsal marks `[A]`–`[Z]`).
- **`sQorLeadSheet`**: Pitched lead-sheet OMR & export SDK:
  - `IR/`: `LeadSheet` (`divisions = 480`), `Measure` (`LayoutBreak`, `MeasureNavigation`, `VoltaEnding`), `NoteEvent`, `Pitch`, `ChordSymbol` + `ChordParser`, `SourcePageLayout`, tonal `transpose(semitones:)`, and `unfoldForm()`.
  - `Pipeline/`: `LeadSheetSlicer`, `LeadSheetDetector` (58-class pitched+roadmap CoreML detector), `LeadSheetBarDecoder` (pixel-verified beam-ink extension, glyph-driven whole/half/beamed/flagged/dotted/tuplet rhythm, `treble-8vb`, key-sig clustering, mid-bar meter switches, ties/slurs, repeats), `PitchStateResolver`, `VisionChordsLyrics` (English-only tiled chord OCR, CoreText anchor-line boxed rehearsal mark OCR, Page-1 title/composer OCR, per-word `VNRecognizedText.boundingBox(for:)` + whitespace-gutter chunked multi-verse lyric recovery), and `LeadSheetRecognizer` (YOLO-guided false-barline veto, multi-measure H-bar rest expansion, system-wide lyric alignment, source layout break preservation, `recognizeWithLayout` playhead geometry).
  - `Exporters/` *(XML quarantined strictly to `MusicXMLExporter.swift`)*: W3C MusicXML 4.0 (`.musicxml` / `.mxl` with `<defaults>` source scaling, `<print>` system/page breaks, `<rehearsal>`, `<segno/>`, `<coda/>`, `<sound>`), JSON v1, form-expanded tie-safe MIDI (SMF Format 1), ABC 2.1, and ChordPro.
- **`sqor-leadsheet`**: macOS CLI for slicing diagnostics, PDF/image conversion, batch evaluation, transposition, debug overlay export, and multi-format export.

## Build, Test & CLI

```bash
# Build & run all unit + W3C MusicXML 4.0 XSD + XML quarantine tests
swift build --disable-sandbox
swift test --disable-sandbox

# Inspect system/bar slicing + Vision OCR bands
.build/release/sqor-leadsheet slice /path/to/sheet.pdf --ocr --out-dir /tmp/slice_dbg

# End-to-end PDF -> MusicXML / MXL / JSON / MIDI / ABC / ChordPro
.build/release/sqor-leadsheet convert /path/to/sheet.pdf \
  --model /path/to/best_leadsheet.mlmodelc \
  --debug-boxes /tmp/pred_boxes \
  --format musicxml --out /tmp/out.musicxml

# Batch mode (single CoreML model load across a JSONL manifest)
.build/release/sqor-leadsheet batch /path/to/manifest.jsonl \
  --model /path/to/best_leadsheet.mlmodelc
```

## Licensing

Planned **Dual-License / Open-Core** distribution (community license + Commercial OEM License via ToneStory Studio). Offline W3C MusicXML 4.0 XSD schemas in `schemas/musicxml-4.0/` are distributed under the W3C Community Final Specification Agreement.
