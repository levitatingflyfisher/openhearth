# Folio Documentation Hub

Organized using the Diataxis framework.

## Tutorials

- **First five minutes:** Launch Folio, tap **Add Document**, pick a local file or type a household record, set an optional expiration date, and tap **Encrypt & Save to Vault**.
- **Sign your first form offline:** Open any document (or tap **Sign Form** on the home screen), draw your handwritten signature on the pad, enter your printed name, and tap **Sign & Stamp PDF**.

## How-To Guides

- **Back up your vault:** Open **Vault** (top bar) -> **Encrypted Backup (.ohbk)** -> **Set up encrypted backup** to generate and verify 12 BIP39 recovery words, then tap **Export backup**.
- **Restore a deleted document:** Tap **Undo** on the persistent bottom bar, or open **Vault** -> **Recently Deleted** -> **Restore**.
- **Connect an on-device DocTR / Tesseract-5 delegate:** Override `ocrExtractorProvider` with `LocalOcrExtractor(docTrOcrDelegate: yourLocalRunner)`.

## Reference

- **Vault blob format (`FLV1`):** `4-byte magic ("FLV1") || 12-byte random nonce || 16-byte Poly1305 MAC || ChaCha20 ciphertext`, authenticated with per-record AAD (`openhearth.folio.catalog.v1` or `openhearth.folio.blob.v1:<id>`).
- **HKDF key separation:** Master key derived with `KeyDerivation.fromSeed(seed, appDomain: 'folio')`, then split into distinct catalog (`openhearth.folio.catalog-key.v1`) and blob (`openhearth.folio.blob-key.v1`) 256-bit keys.
- **Signed PDF format:** Standards-compliant `%PDF-1.4` single-page certified document containing Standard-14 Type1 fonts, vector ink path strokes, printed signer name, UTC ISO-8601 timestamp, source SHA-256, and tamper-evident Audit SHA-256.

## Explanation & ADRs

- [Architecture Decision Records](adr/README.md)
- [ADR-0001: Encrypted Local Vault and Pure-Dart PDF 1.4 Signer](adr/0001-encrypted-local-vault-and-pure-dart-pdf-signer.md)
