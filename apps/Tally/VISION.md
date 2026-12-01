# Vision: OpenHearth Tally Receipt Scanner

## The One Idea

Household receipts should go straight from paper to your own plain-text `hledger` / Glean journal on your own phone, with zero cloud OCR servers, zero bank-scraping middlemen, and exact cent-level arithmetic.

Bank statements only tell you that you spent `$84.12` at a big-box store. Paper receipts tell you how much of that trip was `expenses:groceries`, how much was `expenses:household`, and how much was `expenses:pharmacy`. Tally bridges that gap locally in seconds, one-handed, and hands Glean a balanced transaction that will remain readable fifty years from now.

## Honest Scorecard

| Area | Current Status | Honest Limitation |
|---|---|---|
| Deterministic thermal receipt parsing | Shipped & tested | Handles common US/EU thermal layouts, weighted produce, coupons, and split taxes; heavily skewed or multi-column wholesale receipts may still need quick manual line edits. |
| Arithmetic math verification | Shipped & tested | Flags `sum(lines) + tax + tip != total` to the exact cent and balances unitemized residuals explicitly so `hledger` never rejects a journal. |
| Glean `hledger` `.journal` export | Shipped & tested | Produces verified double-entry transactions with proportional largest-remainder tax splitting or separate tax postings; direct Glean folder sync uses local filesystem write or copy-to-clipboard. |
| On-device camera / DocTR & Tesseract-5 | Interface ready | `ReceiptOcrEngine` and `DocTrOcrEngine` adapter are wired offline; bundled native ONNX Runtime FFI weights and camera viewfinder integration remain open problems. |
| Encrypted `.ohbk` backup | Shipped & tested | Wired to `sanctuary_backup_ui` + `sanctuary_auth_core` with preview-before-restore and startup vault maintenance. |
| Ghost-tier privacy | Enforced by test | `AndroidManifest.xml` declares zero `<uses-permission>` entries, pinned by both unit tests and `oh_fleet_conformance` C4. |

## Open Problems (Roadmap)

1. **Bundled offline DocTR / Tesseract-5 weights**: Package quantized local detection and recognition `.onnx` models while staying within the fleet APK size budget (`budgets.json`).
2. **One-handed camera deskew capture**: Add local camera frame capture and perspective crop directly feeding `ReceiptOcrEngine` with zero cloud fallback.
3. **Custom merchant-to-category rules**: Let households teach Tally local merchant and item keyword overrides that travel inside the `.ohbk` backup.
