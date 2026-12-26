# Changelog

All notable changes to `sQorEngine` are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.1] - 2026-12-26

### Changed
- Upgraded `Package.swift` to `swift-tools-version: 6.0` (Swift 6 language mode enforced across all library, CLI, and test targets with zero concurrency warnings or errors).
- Replaced nonisolated mutable static state in `YOLOStripDetector` with a lock-encapsulated `DetectorCache` using atomic `insertIfAbsent` semantics.
- Upgraded `LeadSheetDetector` from `@unchecked Sendable` to compiler-verified `Sendable`.
- Updated `README.md` with live Swift Package Index compatibility badges.

### Added
- Compile-time `Sendable` conformance regression tests for public `sQorCore` and `sQorLeadSheet` types (`55` tests passing).

## [1.0.0] - 2026-12-23

### Added
- Initial public release of `sQorEngine` (`sQorCore`, `sQorLeadSheet`, and `sqor-leadsheet` CLI) for macOS 13+ and iOS 16+.
- Pure-Swift offline OMR pipeline for single-staff pitched lead sheets (melody, rhythms, tuplets, chord symbols, multi-verse lyrics, rehearsal marks, repeats, voltas, and Segno/Coda roadmaps).
- Notation-agnostic `SongFormEngine` and tonal `transpose(semitones:)`.
- Offline W3C MusicXML 4.0 XSD-validated exporters (`.musicxml`, `.mxl`, JSON v1, form-expanded SMF Format 1 MIDI, ABC 2.1, and ChordPro) with strict XML quarantine in `MusicXMLExporter.swift`.
- Clean-room pretrained CoreML weights (`sqor-leadsheet-v1.mlmodelc.zip`) and CC0 sample PDF on GitHub Releases and Hugging Face (`mhebestadt/sqor-leadsheet-v1`).
