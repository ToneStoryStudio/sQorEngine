# Third-Party Notices

`sQorEngine` includes or relies on the following third-party specifications, schemas, and public-domain resources.

---

## 1. W3C MusicXML 4.0 XML Schemas (`schemas/musicxml-4.0/`)

The offline XML Schema Definition (XSD) and XML Catalog files located in `schemas/musicxml-4.0/` (`musicxml.xsd`, `container.xsd`, `xlink.xsd`, `catalog.xml`) are bundled verbatim for offline MusicXML 4.0 validation in `swift test`:

- **Copyright**: Copyright © 2004–2021 the Contributors to the MusicXML Specification.
- **Publisher**: W3C Music Notation Community Group.
- **License**: W3C Community Final Specification Agreement (FSA)
  - Full Agreement: https://www.w3.org/community/about/agreements/final/
  - Human-Readable Summary: https://www.w3.org/community/about/agreements/fsa-deed/

### W3C XML Namespace Schema (`schemas/musicxml-4.0/xml.xsd`)

- **Source**: World Wide Web Consortium (W3C), http://www.w3.org/XML/1998/namespace
- **License**: W3C Software and Document Notice and License (https://www.w3.org/Consortium/Legal/2015/copyright-software-and-document).

---

## 2. README Showcase Visual (`docs/assets/showcase_input.png`, `docs/assets/showcase_output.png`)

- **Work**: *"The Bells of St. Mary's"* (Emmet Adams & Douglas Furber, 1917).
- **Status**: Public Domain / CC0 (`cc-zero` slice of the PDMX held-out test set), rendered via MuseScore 4.

---

## 3. Pretrained Clean-Room CoreML Weights (GitHub Release Asset)

The companion `sqor-leadsheet-v1.mlmodelc.zip` release asset (distributed via GitHub Releases, not checked into Git) was trained clean-room strictly on public-domain and CC0 single-staff pitched scores from the PDMX corpus (`subset:no_license_conflict`), re-engraved with GNU LilyPond 2.26 across open music fonts (Emmentaler, Gonville, Beethoven, LilyJazz).

- **PDMX Corpus**: Long et al., *"PDMX: A Large-Scale Public Domain MusicXML Dataset for Symbolic Music Processing"* (Zenodo / CC-BY 4.0 metadata; strictly `publicdomain` and `cc-zero` score slices used).
- **Apple System Frameworks**: Uses Apple CoreML, Vision, PDFKit, CoreGraphics, and Accelerate on macOS 13+ / iOS 16+.
