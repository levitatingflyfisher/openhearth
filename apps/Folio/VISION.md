# OpenHearth Folio - Vision

## The One Idea

A household's vital papers (passports, tax filings, insurance policies, medical forms, warranties, and signed school slips) should live encrypted on the family's own devices, stay searchable in milliseconds without a cloud account, and be signable offline without uploading private documents to a third-party SaaS portal.

## Honest Scorecard

| Capability | Current Status | Honest Gap |
|---|---|---|
| Local AEAD encryption at rest | Shipped (`ChaCha20-Poly1305` + HKDF `folio` domain + per-blob AAD + SHA-256 verification) | Default first-run key lives in local preferences until the user completes 12-word recovery setup or hardware keystore migration |
| Ghost-tier zero network | Shipped (zero `INTERNET` permission in `AndroidManifest.xml`, enforced by test) | No optional LAN household sync yet |
| Offline full-text search | Shipped (in-memory BM25 index with field weights, prefix matching, and snippets) | Rebuilds in memory on unlock; very large vaults (10,000+ documents) will need an incremental disk index |
| Offline OCR extraction | Shipped (UTF-8 text + uncompressed PDF string extraction + pluggable DocTR / Tesseract-5 delegate) | Bundled neural DocTR weights are not yet packaged in assets; scanned JPEGs/PNGs rely on manual text or an attached native delegate |
| Pure-Dart PDF 1.4 signing | Shipped (standards-compliant `%PDF-1.4` writer with vector ink strokes, UTC ISO-8601 stamp, and SHA-256 audit footer) | Generates a certified signed PDF page referencing the source SHA-256 rather than visually rendering arbitrary multi-page third-party PDF bitmaps underneath the signature |
| Encrypted `.ohbk` backup | Shipped via `sanctuary_backup_ui` with preview-before-restore and startup vault maintenance | Large binary vaults increase `.ohbk` file size because blobs are base64-encoded inside the JSON backup envelope |

## Roadmap (Problems to Solve)

1. **Multi-page PDF visual overlay:** Render arbitrary imported PDF pages on screen so a user can drag their signature directly onto page 3, line 14 of a third-party form and emit an incremental PDF update preserving all original pages.
2. **Bundled offline image OCR:** Package quantized on-device DocTR / Tesseract-5 detection/recognition models behind `LocalOcrExtractor.docTrOcrDelegate` so camera scans of passports and receipts become searchable automatically with zero network access.
3. **Hardware-backed vault lock:** Gate vault unlock behind device biometrics or PIN when the user enables active lock mode.
4. **Streaming binary backup format:** Add chunked binary attachment packing for `.ohbk` backups so multi-hundred-megabyte document archives export quickly with low RAM pressure.
