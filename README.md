<p align="center">
  <img src="docs/assets/sqor_leadsheet_icon.png" alt="sQorLeadSheet icon" width="120" />
</p>

<h1 align="center">sQorEngine</h1>

<p align="center">
  <strong>Offline Apple Silicon Optical Music Recognition (OMR) SwiftPM SDK</strong><br/>
  Single-staff pitched lead sheets · Song form unfolding · Tonal transposition · W3C MusicXML 4.0 / MXL / MIDI / JSON / ABC / ChordPro
</p>

<p align="center">
  <a href="https://github.com/ToneStoryStudio/sQorEngine/actions/workflows/ci.yml"><img src="https://github.com/ToneStoryStudio/sQorEngine/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="https://swiftpackageindex.com/ToneStoryStudio/sQorEngine"><img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FToneStoryStudio%2FsQorEngine%2Fbadge%3Ftype%3Dswift-versions" alt="Swift Compatibility" /></a>
  <a href="https://swiftpackageindex.com/ToneStoryStudio/sQorEngine"><img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FToneStoryStudio%2FsQorEngine%2Fbadge%3Ftype%3Dplatforms" alt="Platform Compatibility" /></a>
  <a href="https://huggingface.co/mhebestadt/sqor-leadsheet-v1"><img src="https://img.shields.io/badge/%F0%9F%A4%97%20Hugging%20Face-sqor--leadsheet--v1-yellow" alt="Hugging Face Model Card" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0%20%2F%20Commercial%20OEM-green" alt="Dual License: AGPL-3.0 / Commercial OEM" /></a>
</p>

---

**sQorEngine** is a pure-Swift, on-device OMR engine built for macOS and iOS (CoreML + Apple Vision + Accelerate + PDFKit). It turns printed or PDF single-staff lead sheets—complete with melody, rhythms, tuplets, chord symbols, multi-verse lyrics, boxed rehearsal marks, repeats, voltas, and Segno/Coda roadmaps—into a structured musical intermediate representation (`LeadSheet`) and validates/exports cleanly to **W3C MusicXML 4.0**, **`.mxl`**, **JSON v1**, **form-expanded SMF Format 1 MIDI**, **ABC 2.1**, and **ChordPro**.

- **100% Offline & On-Device**: Zero cloud calls, zero Python runtime dependencies at inference time.
- **Clean-Room Weights**: The companion `sqor-leadsheet-v1.mlmodelc` CoreML model (available on [GitHub Releases](https://github.com/ToneStoryStudio/sQorEngine/releases/tag/v1.0.0)) is trained strictly on public-domain & CC0 scores re-engraved across open music fonts.
- **Zero-Regression Architecture**: Notation-agnostic page slicing and song-form unfolding live in `sQorCore`; pitched lead-sheet decoding and exporters live in `sQorLeadSheet`; XML generation is quarantined to a single file (`MusicXMLExporter.swift`) and verified offline against the official W3C MusicXML 4.0 XSDs.

---

## Before / After Visual Showcase (CC0)

End-to-end offline recognition of *"The Bells of St. Mary's"* (Emmet Adams & Douglas Furber, 1917 — Public Domain / CC0, 34 bars, 8 systems), exported by `sqor-leadsheet` to W3C MusicXML 4.0 and re-engraved unmodified in MuseScore 4:

| Input PDF (CC0) | sQorEngine Output (W3C MusicXML 4.0 → MuseScore 4) |
| :---: | :---: |
| <img src="docs/assets/showcase_input.png" alt="Input CC0 PDF — The Bells of St. Mary's" width="430" /> | <img src="docs/assets/showcase_output.png" alt="sQorEngine MusicXML 4.0 output re-engraved in MuseScore 4" width="430" /> |

<sub>34 / 34 bars aligned (100.0%) · 8 / 8 source system breaks preserved · 100.0% Full Note F1 · 100.0% Beat-Sum Validity · W3C MusicXML 4.0 XSD valid. When no tempo marking is present on the lead sheet, a default tempo of <strong>120 BPM</strong> (♩ = 120) is assumed.</sub>

---

## Quick Start (SwiftPM)

Add `sQorEngine` to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/ToneStoryStudio/sQorEngine.git", from: "1.0.1"),
]
```

Recognize a PDF lead sheet, transpose tonally, unfold song form, and export:

```swift
import Foundation
import sQorLeadSheet

let detector = try LeadSheetDetector(
    modelURL: URL(fileURLWithPath: "sqor-leadsheet-v1.mlmodelc")
)
let recognizer = LeadSheetRecognizer(detector: detector)

// 1. Recognize PDF -> structured LeadSheet IR + normalized [0, 1] playhead bar layouts
let (sheet, barLayouts) = try recognizer.recognizeWithLayout(
    pdfURL: URL(fileURLWithPath: "lead_sheet.pdf")
)

// 2. Transpose tonally (+2 semitones) and unfold repeats, voltas, Segno/Coda roadmaps
let transposed = sheet.transpose(semitones: 2)
let timeline = transposed.unfoldForm()
print("\(transposed.metadata.title): \(transposed.measures.count) bars -> \(timeline.steps.count) unfolded steps")

// 3. Export to W3C MusicXML 4.0, compressed .mxl, JSON v1, MIDI, ABC, or ChordPro
let musicXML = try transposed.export(as: .musicxml)
let midiData = try transposed.export(as: .midi)
try musicXML.write(to: URL(fileURLWithPath: "out.musicxml"))
try midiData.write(to: URL(fileURLWithPath: "out.mid"))
```

---

## Pretrained Clean-Room Model Weights

Compiled Apple CoreML weights (`sqor-leadsheet-v1.mlmodelc.zip`, ~31 MB zipped / ~36 MB unzipped, 58 pitched + roadmap symbol classes, `1×3×320×1280` input) are distributed via [GitHub Releases](https://github.com/ToneStoryStudio/sQorEngine/releases/tag/v1.0.0) and mirrored on [Hugging Face (`mhebestadt/sqor-leadsheet-v1`)](https://huggingface.co/mhebestadt/sqor-leadsheet-v1) rather than stored in Git history:

```bash
# Download & unzip v1.0.0 weights + CC0 sample PDF
curl -L -o sqor-leadsheet-v1.mlmodelc.zip \
  https://github.com/ToneStoryStudio/sQorEngine/releases/download/v1.0.0/sqor-leadsheet-v1.mlmodelc.zip
unzip sqor-leadsheet-v1.mlmodelc.zip

curl -L -o bells_of_st_marys_cc0.pdf \
  https://github.com/ToneStoryStudio/sQorEngine/releases/download/v1.0.0/bells_of_st_marys_cc0.pdf
```

---

## CLI (`sqor-leadsheet`)

Build in **release** mode (pixel-processing pipelines are 20–50× faster than debug builds):

```bash
swift build -c release
swift test
```

Convert a lead sheet PDF to MusicXML, MXL, JSON, MIDI, ABC, or ChordPro:

```bash
# Convert the CC0 sample PDF -> W3C MusicXML 4.0 (optionally --transpose 2)
.build/release/sqor-leadsheet convert bells_of_st_marys_cc0.pdf \
  --model sqor-leadsheet-v1.mlmodelc \
  --format musicxml \
  --out bells_of_st_marys.musicxml

# Batch convert multiple PDFs (single CoreML model load)
.build/release/sqor-leadsheet batch \
  --out-dir ./exports \
  --formats musicxml,midi,json \
  --model sqor-leadsheet-v1.mlmodelc \
  sheet1.pdf sheet2.pdf

# Inspect system/bar slicing + Vision OCR bands
.build/release/sqor-leadsheet slice sheet.pdf --ocr --out-dir /tmp/slice_dbg

# Export the built-in demo LeadSheet without needing a model
.build/release/sqor-leadsheet demo --format musicxml --out /tmp/demo.musicxml
```

---

## Verified Held-Out PDMX Benchmarks

All evaluations below were run **out-of-distribution across engravers**: `sqor-leadsheet-v1.mlmodelc` trained strictly on clean-room **LilyPond 2.26** 4-font renders (`emmentaler`, `gonville`, `beethoven`, `lilyjazz`) and was evaluated blind against unseen **MuseScore 4.6.5** PDFs from the held-out `test` split of the public-domain / CC0 PDMX benchmark on an Apple M4 Pro:

| Metric | 15-Sheet Golden Canary Lock *(stress suite)* | 84 Unseen Gold-Tier PDMX `test` PDFs *(160.9s)* | 16 Unseen PDMX `test` Segno / Coda Scores *(47.7s)* |
| --- | ---: | ---: | ---: |
| **Bar Alignment** | **100.0%** (`15/15` exact) | **99.8%** (`80/84` exact) | **99.7%** (`14/16` exact) |
| **Initial Clef / Key / Time Sig** | **100.0%** (`15/15`) | **100.0%** (`84/84`) | **100.0%** (`16/16`) |
| **W3C MusicXML 4.0 XSD Pass Rate** | **100.0%** (`15/15`) | **100.0%** (`84/84`) | **100.0%** (`16/16`) |
| **Beat-Sum Validity** | 89.8% | **95.6%** | 87.0% |
| **Pitch-Seq F1** *(all / bar-aligned)* | **99.8% / 99.8%** | **97.8% / 99.7%** | 91.5% / 91.3% |
| **Onset + Pitch F1** | **97.4%** | **96.0%** | 88.7% |
| **Full Note F1** *(all / bar-aligned)* | **95.8% / 95.8%** | **95.3% / 97.8%** | 87.1% / 86.7% |
| **Chord Symbol F1** | **94.5%** (`14` scores) | **90.6%** (`84` scores) | **91.2%** (`13` scores) |
| **Lyric Token F1** | 85.9% (`12` scores) | **87.8%** (`81` scores) | 84.1% (`8` scores) |
| **Repeat Barline F1** | **100.0%** (`9` scores) | **96.5%** (`32` scores) | **92.6%** (`11` scores) |
| **Volta Ending F1** | **100.0%** (`4` scores) | **95.1%** (`13` scores) | 74.9% (`5` scores) |
| **Roadmap Mark F1** *(Segno / Coda / D.S.)* | **100.0%** (`3` scores) | 60.0% (`11` scores) | **78.1%** (`16` scores) |
| **Form Unfold F1** | **100.0%** (`9/9` exact) | **96.6%** (`33` scores) | **91.0%** (`13` scores) |

---

## Products & Architecture

- **`sQorCore`**: Notation-agnostic page normalization, illumination flattening, deskew, gutter follower, 5-line comb staff detector, canonical 1-bar slicer (`1 staffSpace = 20px`, `320px` strip, `staffCenterY = 172`, `strideMultiple = 32`, `BARLINE_MARGIN_PX = 24`), `InterStaffTextBands`, pluggable `PagePreprocessor` protocol, `YOLOStripDetector` (`1×3×320×1280` 1:1 letterbox + sliding window + raw CoreML decode + class-aware NMS), and **`Form/`** (`SongFormEngine`, `RoadmapTextParser`, `AboveStaffFormDetector`).
- **`sQorLeadSheet`**:
  - `IR/`: `LeadSheet` (`divisions = 480`), `Measure` (`LayoutBreak`, `MeasureNavigation`, `VoltaEnding`), `NoteEvent`, `Pitch`, `ChordSymbol` + `ChordParser`, `SourcePageLayout`, tonal `transpose(semitones:)`, and `unfoldForm()`.
  - `Pipeline/`: `LeadSheetSlicer`, `LeadSheetDetector` (58-class pitched + roadmap CoreML detector), `LeadSheetBarDecoder` (pixel-verified beam-ink extension, glyph-driven rhythm/tuplets, `treble-8vb`, key-sig clustering, mid-bar meter switches, ties/slurs, repeats), `PitchStateResolver`, `VisionChordsLyrics` (English-only tiled chord OCR, CoreText anchor-line boxed rehearsal mark OCR, Page-1 title/composer OCR, chunked multi-verse lyric recovery), and `LeadSheetRecognizer` (YOLO-guided false-barline veto, multi-measure rest expansion, source layout preservation, `recognizeWithLayout` playhead geometry).
  - `Exporters/` *(XML quarantined strictly to `MusicXMLExporter.swift`)*: W3C MusicXML 4.0 (`.musicxml` / `.mxl`), JSON v1, form-expanded tie-safe MIDI (SMF Format 1), ABC 2.1, and ChordPro.
- **`sqor-leadsheet`**: macOS CLI for slicing diagnostics, PDF/image conversion, batch export, transposition, debug overlays, and multi-format export.

---

## Licensing

`sQorEngine` is **dual-licensed** by **ToneStory Studio™**:

1. **GNU Affero General Public License v3.0 (AGPL-3.0)** — Free for open-source projects, academic research, and evaluation. See [`LICENSE`](LICENSE).
2. **Commercial OEM License** — Available for proprietary / closed-source apps (including iOS & macOS App Store distribution) and commercial server deployments without AGPL-3.0 copyleft obligations. See [`COMMERCIAL-LICENSE.md`](COMMERCIAL-LICENSE.md) or contact **[info@tonestory.studio](mailto:info@tonestory.studio)** · **[https://sqor.tonestory.studio](https://sqor.tonestory.studio)**.

Third-party notices (including the bundled offline W3C MusicXML 4.0 XSD schemas in `schemas/musicxml-4.0/`) are listed in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
