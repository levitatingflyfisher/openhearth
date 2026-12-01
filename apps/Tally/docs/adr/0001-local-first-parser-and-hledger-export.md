# ADR 0001: Local-First Integer-Cent Parsing and Balanced hledger Export

- **Status**: Accepted
- **Date**: 2026-12-04

## Context

Receipt scanning apps commonly send photos to cloud OCR APIs, round prices with IEEE-754 floating-point math, and lock line items inside proprietary databases. That conflicts with OpenHearth's Ghost-tier privacy posture and Glean's plain-text `hledger` accounting model.

## Decision

1. **Zero-permission offline architecture**: `AndroidManifest.xml` declares zero `<uses-permission>` entries. Raw receipt text parsing runs purely in Dart (`ReceiptParser`), behind a pluggable offline `ReceiptOcrEngine` interface ready for local RapidOCR ONNX weights.
2. **Integer-cent arithmetic**: Every line item, subtotal, tax, tip, and total is stored as exact integer cents.
3. **Largest-remainder proportional tax allocation**: When splitting sales tax across multiple expense categories, `HledgerExporter` uses the Hamilton (largest-remainder) method so allocated cent shares always sum to the exact receipt tax total.
4. **Guaranteed double-entry balance**: Every exported transaction passes an internal `HledgerExporter.verifyJournal` check confirming exact 0-cent sum. Unresolved receipt math discrepancies are surfaced in the UI and, if exported as-is, balanced explicitly with an `expenses:unitemized` posting rather than emitting invalid `hledger` syntax.

## Consequences

- `hledger` and Glean can ingest every Tally `.journal` file without rounding drift.
- Native camera and ONNX FFI model integration can be plugged into `ReceiptOcrEngine` later without modifying the parser, exporter, backup serializer, or UI screens.
