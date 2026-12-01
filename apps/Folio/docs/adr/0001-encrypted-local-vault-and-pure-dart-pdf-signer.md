# ADR-0001: Encrypted Local Vault and Pure-Dart PDF 1.4 Signer

- **Status:** Accepted
- **Date:** 2026-12-04

## Context

Household documents (passports, tax returns, insurance policies, medical records) are among the most sensitive files a family holds. Cloud document vaults and online PDF signers require trusting remote operators with unencrypted or recoverable copies. Folio must work completely offline (Ghost-tier, zero `INTERNET` permission), keep files encrypted at rest, stay searchable in milliseconds, and sign PDFs cleanly across Android, Linux, and headless test environments.

## Decision

1. **Reuse `sanctuary_auth_core` and `sanctuary_backup_ui`:** Derive app-isolated keys via HKDF-SHA256 (`appDomain: 'folio'`), split into separate catalog and blob encryption keys, and seal every blob with ChaCha20-Poly1305 AEAD (`EnvelopeCipher`) binding the blob identifier into AAD.
2. **In-memory BM25 inverted index (`VaultSearchIndex`):** Index decrypted metadata and OCR text in memory after unlock so search takes milliseconds without maintaining a plaintext SQLite FTS table on disk.
3. **Pure-Dart PDF 1.4 writer (`PureDartPdfSigner`):** Emit standards-compliant `%PDF-1.4` files with exact 10-digit `xref` byte offsets, Standard-14 Type1 fonts, vector handwritten signature paths, printed signer name, UTC ISO-8601 date stamp, and a SHA-256 tamper-evident audit footer.

## Consequences

- **Positive:** Plaintext metadata, search indexes, and document blobs never touch disk. PDF signing works identically in pure Dart with zero native font or renderer dependencies and small binary size.
- **Trade-off:** Signing an arbitrary multi-page third-party PDF currently produces a certified signed PDF referencing the source SHA-256 rather than visually compositing ink directly onto rendered pages of the original PDF. Visual multi-page compositing remains a tracked roadmap problem in `VISION.md`.
