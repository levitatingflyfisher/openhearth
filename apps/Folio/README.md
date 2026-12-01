# OpenHearth Folio Document Vault & PDF Signer

A local-first, Ghost-tier encrypted household document vault and offline PDF signer in the OpenHearth fleet.

## What Folio Does

- **Encrypted local vault at rest:** Every household document blob and the vault catalog are encrypted locally using ChaCha20-Poly1305 AEAD (`EnvelopeCipher`) with HKDF-SHA256 domain separation (`folio`) and BIP39 12-word recovery phrases via `sanctuary_auth_core`.
- **Vital household organization:** Categorizes documents across six household groups (`Identity & Passports`, `Tax & Finance`, `Insurance & Legal`, `Medical & School`, `Home & Warranties`, `Signed Forms`) with SHA-256 content hashes and 60-day renewal expiration alerts.
- **Instant offline search & OCR hook:** Local in-memory BM25 inverted index across titles, tags, notes, and extracted text, paired with a pluggable on-device OCR extractor (`LocalOcrExtractor`, with a DocTR / Tesseract-5 delegate hook).
- **Handwritten signature pad & pure-Dart PDF 1.4 signer:** Smooth Bezier touch/mouse signature capture with reusable encrypted vault signatures and a standards-compliant pure-Dart PDF 1.4 writer embedding vector ink strokes, printed signer name, UTC ISO-8601 timestamp, and a tamper-evident SHA-256 audit footer.
- **Encrypted `.ohbk` backups:** Integrated with `sanctuary_backup_ui` for recovery-word backup export, preview-before-restore, generational local vault snapshots, and plain JSON sovereignty export.
- **Ghost-tier privacy by architecture:** Zero `INTERNET` permission in `android/app/src/main/AndroidManifest.xml`, pinned by automated test guards.

## Running & Testing

```bash
flutter pub get --offline
flutter analyze
flutter test
```

## Documentation

- [VISION.md](VISION.md) - design thesis, honest scorecard, and problem-oriented roadmap.
- [AGENTS.md](AGENTS.md) - codebase map and working rules for contributors.
- [docs/README.md](docs/README.md) - Diataxis documentation hub and Architecture Decision Records.

## License

MIT License. See [LICENSE](LICENSE).
