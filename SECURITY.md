# Security Policy

`sQorEngine` is a **100% offline, on-device** SwiftPM SDK with zero network calls and zero third-party Swift package dependencies. Its primary attack surface is parsing untrusted input files (PDFs, raster images, `.mlmodelc` bundles, and `.mxl`/JSON fixtures).

## Supported Versions

| Version | Supported |
| --- | --- |
| `1.0.x` | Yes |

## Reporting a Vulnerability

Please **do not** report security vulnerabilities (such as memory corruption, unsafe buffer bounds issues, XML/zip-slip parser bugs, or crashes on crafted PDFs) in public GitHub issues.

Instead, report them privately via one of:
- **GitHub Private Vulnerability Reporting:** Use the **"Report a vulnerability"** button in the **Security** tab of this repository.
- **Email:** [info@tonestory.studio](mailto:info@tonestory.studio) with subject `[Security] sQorEngine` and reproduction steps (using non-copyrighted or synthetic files).

We aim to acknowledge reports within 3 business days and coordinate a fix before public disclosure.
