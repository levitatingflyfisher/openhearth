# AGENTS.md - OpenHearth Folio Map

## Identity & Application ID

- Display title: `OpenHearth Folio Document Vault & PDF Signer` (short `Folio`)
- Package name: `folio`
- Android applicationId: `com.openhearth.folio`
- HKDF app domain: `folio`

## Repository Layout

- `lib/main.dart` - Root `ProviderScope` wiring `sanctuary_auth_core`, `sanctuary_backup_ui`, and `FolioApp`.
- `lib/app.dart` - `MaterialApp` using `OhTheme.light()` / `OhTheme.hearthDark()` and post-first-frame `runStartupMaintenance()`.
- `lib/models/vault_document.dart` - `DocumentCategory`, `ExpirationUrgency`, `ExpirationAlert`, `ExpirationRadarSummary`, `SignedRevision`, `maskSensitiveValue`, `VaultDocument`.
- `lib/models/signature_model.dart` - `SignaturePoint`, `SignatureStroke`, `SavedSignature`, `PdfStampKind`, `PdfPlacedStamp`.
- `lib/services/vault_storage.dart` - `VaultStorageBackend`, `InMemoryVaultStorage`, `FileVaultStorage`.
- `lib/services/vault_service.dart` - Encrypted local vault engine (ChaCha20-Poly1305 AEAD, HKDF domain separation, SHA-256 verification, linked revision history, page bookmarks, vital card metadata, soft-delete, expiration alerts, saved signatures).
- `lib/services/ocr_extractor.dart` - Offline `OcrExtractor`, `LocalOcrExtractor`, `OcrAutoSuggester`, and `RapidOcrOnnxDelegate` hook.
- `lib/services/search_index.dart` - Local BM25 inverted search index (`VaultSearchIndex`).
- `lib/services/pdf_parser.dart` - Pure-Dart multi-page PDF 1.4+ parser (`PureDartPdfParser`) with FlateDecode decompression, literal/hex text extraction, MediaBox/rotation support, and cross-page text search.
- `lib/services/pdf_signer.dart` - Standards-compliant pure-Dart PDF 1.4 multi-page assembler, vector ink & form stamper, and diagonal verification watermark exporter (`PureDartPdfSigner`).
- `lib/services/folio_backup_serializer.dart` - `BackupSerializer` and `PreviewableBackupSerializer` over `BackupEnvelope`.
- `lib/state/folio_providers.dart` - Riverpod providers and `FolioVaultNotifier`.
- `lib/widgets/signature_pad.dart` - Interactive Bezier handwritten signature canvas and `SignaturePadController`.
- `lib/widgets/vital_cards_strip.dart` - Pinned Vital Wallet Cards strip and masked-by-default reveal/copy sheet.
- `lib/widgets/expiration_radar_sheet.dart` - Visual 30/60/90-day Expiration Radar modal sheet.
- `lib/screens/` - `VaultHomeScreen`, `DocumentDetailScreen`, `PdfReaderScreen`, `ScanAssemblerScreen`, `AddDocumentScreen`, `SignatureScreen`, `SettingsScreen`.
- `android/app/src/main/AndroidManifest.xml` - Ghost-tier Android manifest with zero `INTERNET` permission.
- `test/` - Unit, widget, accessibility text-scale sweep (320dp @ 2.0x linear and non-linear), and Ghost-tier manifest & fleet conformance tests.

## Non-Negotiable Invariants

1. **Zero network permission:** `android/app/src/main/AndroidManifest.xml` must never declare `android.permission.INTERNET`.
2. **Exact crypto pins:** Direct cryptographic dependencies in `pubspec.yaml` (`crypto`) stay pinned to exact versions (`3.0.8`), never caret ranges.
3. **Encrypt before disk:** Plaintext document bytes and catalog metadata never touch `VaultStorageBackend`. Every blob binds its storage ID into AEAD AAD.
4. **Non-expiring Undo:** Deliberate document deletes soft-delete immediately and show `OhUndoBar`; permanent purges confirm through `showOhConfirm` with a verb-and-object label.
5. **Ergonomic scale safety:** Every primary screen must render without overflow at 320dp width under both linear 2.0x and Android-14 non-linear 2.0x text scaling.
