# OpenHearth Tally Receipt Scanner

Local-first receipt scanner, line-item splitter, and plain-text Glean `hledger` `.journal` exporter.

- **Package**: `tally`
- **Android Application ID**: `com.openhearth.tally`
- **Privacy tier**: Ghost (zero Android permissions, no `INTERNET` permission, zero telemetry)
- **License**: MIT ([LICENSE](LICENSE))

## What Tally Does

1. **Deterministic offline receipt parsing (`lib/services/receipt_parser.dart`)**: Turns raw thermal receipt OCR text into structured merchant, date, currency, line items (with quantity, unit price, total, and inferred Glean expense category), subtotal, tax, tip, total, and payment account.
2. **Arithmetic verification**: Uses integer-cent arithmetic to flag any mismatch (`sum(lines) + tax + tip != total`) and offers one-tap reconciliation before exporting.
3. **Balanced Glean `.journal` export (`lib/services/hledger_exporter.dart`)**: Emits strictly balanced double-entry plain-text `hledger` transactions with largest-remainder proportional tax allocation (or separate `expenses:taxes:sales` postings), itemized comments, receipt ID tags, and batch chronological export.
4. **Pluggable local OCR (`lib/services/ocr_engine.dart`)**: Clean `ReceiptOcrEngine` interface supporting local `.txt` / `.ocr` capture files today and offline DocTR / Tesseract-5 model adapters without ever touching the network.
5. **Encrypted `.ohbk` backup**: Built on OpenHearth's `sanctuary_backup_ui` and `sanctuary_auth_core` with 12-word recovery phrases, preview-before-restore, and local snapshot retention.

## Running Locally

```bash
cd apps/Tally
flutter pub get
flutter analyze
flutter test
```

## Documentation Spine

- [VISION.md](VISION.md) - The core thesis and honest scorecard
- [AGENTS.md](AGENTS.md) - Repository map and development guide
- [docs/README.md](docs/README.md) - Diataxis documentation hub
- [docs/adr/0001-local-first-parser-and-hledger-export.md](docs/adr/0001-local-first-parser-and-hledger-export.md) - Architecture decision record
