# Tally Documentation Hub

Organized using the Diataxis framework.

## Tutorials

- **First receipt to Glean**: Open Tally, tap **Scan receipt**, tap **Try sample**, inspect the line-item category splits and math-check banner, tap **Save receipt**, then tap **Journal** to preview and save a balanced `.journal` entry.

## How-To Guides

- **Import a local OCR text file**: Open **Scan receipt**, enter the path to a `.txt` or `.ocr` capture under **Local file path**, and tap **Import from local path**.
- **Fix an OCR math mismatch**: When the yellow **Math mismatch** banner appears on the capture screen, edit the misread line item price or tap **Set total to ...** to reconcile line items, tax, and tip before saving.
- **Set up encrypted `.ohbk` backups**: Open **Settings**, scroll to **Encrypted backup (.ohbk)**, tap **Set up encrypted backup**, write down your 12 recovery words, and export an encrypted archive.

## Reference

- **Supported expense categories**: `expenses:groceries`, `expenses:household`, `expenses:pharmacy`, `expenses:dining`, `expenses:fuel`, `expenses:hardware`, `expenses:personal`, `expenses:other` (plus `expenses:taxes:sales` when proportional tax allocation is off, and `expenses:unitemized` when exporting a receipt with an unresolved math difference).
- **Supported payment accounts**: `liabilities:credit-card`, `assets:checking`, `assets:cash`.
- **Journal format**: Standard `hledger` double-entry transactions tagged with `; tally-id:<id>, source:tally`.

## Explanation

- [ADR 0001: Local-first integer-cent parsing and balanced hledger export](adr/0001-local-first-parser-and-hledger-export.md)
