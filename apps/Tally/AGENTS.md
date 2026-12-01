# AGENTS.md - OpenHearth Tally Receipt Scanner

Map of the codebase and rules for working inside `apps/Tally/`.

## Directory Map

```text
apps/Tally/
  android/                        # Android host (com.openhearth.tally, ZERO permissions)
  docs/                           # Diataxis documentation hub + ADRs
  lib/
    main.dart                     # App entrypoint, ProviderScope, backup startup maintenance
    models/
      receipt.dart                # Immutable Receipt, ReceiptLineItem, MathCheckResult, integer-cent helpers
    services/
      ocr_engine.dart             # Pluggable offline ReceiptOcrEngine (local text + DocTR / Tesseract-5 adapter)
      receipt_parser.dart         # Deterministic thermal receipt OCR parser & category classifier
      hledger_exporter.dart       # Balanced Glean hledger .journal generator + journal verifier
      receipt_repository.dart     # SharedPreferences JSON persistence + JournalFileWriter
      tally_backup_serializer.dart# BackupSerializer + PreviewableBackupSerializer over BackupEnvelope
    state/
      tally_providers.dart        # Riverpod providers, filters, monthly spend summary
    theme/
      tally_theme.dart            # Canonical OhTheme.light() and OhTheme.hearthDark()
    screens/
      home_screen.dart            # Ledger, monthly spend card, filters, OhUndoBar, bottom actions
      capture_screen.dart         # OCR paste/import, math-check banner, line-item split editor
      export_journal_sheet.dart   # Live hledger preview, balance badge, copy & save .journal
      settings_screen.dart        # Glean defaults, BackupSettingsSection, Ghost-tier privacy card
  test/
    flutter_test_config.dart      # Bundled Lora/Nunito + Material font loader
    fleet_conformance_test.dart   # oh_fleet_conformance suite (12 checks)
    services/
      receipt_parser_test.dart    # Parser, math mismatch, multi-currency, OCR engine, JSON roundtrip
      hledger_exporter_test.dart  # Proportional tax, balance verifier, batch export, backup serializer
    widgets/
      tally_ui_test.dart          # End-to-end UI flows, undo delete, manifest zero-INTERNET guard
    a11y/
      accessibility_sweep_test.dart # 320dp x 2.0 linear + Android 14 non-linear + primary action sweep
```

## Non-Negotiable Invariants

1. **Zero network access**: Never add `android.permission.INTERNET` or any HTTP telemetry call. `test/fleet_conformance_test.dart` (C4) and `test/widgets/tally_ui_test.dart` will fail immediately if a permission appears in `AndroidManifest.xml`.
2. **Integer-cent arithmetic**: All monetary amounts are stored as `int` cents. Never compute financial sums in `double`.
3. **Balanced double-entry output**: Every transaction emitted by `HledgerExporter` must pass `HledgerExporter.verifyJournal(...)` with exact 0-cent balance.
4. **Shared OpenHearth primitives**: Keep design tokens in `openhearth_design`, backup flows in `sanctuary_backup_ui` / `sanctuary_auth_core`, top-bar actions in `OhBarActions`, and deliberate delete undo in `OhUndoBar`.
5. **Accessibility at small screens**: Every primary screen must survive `320dp` at `2.0x` linear and Android 14 non-linear scaling, plus `360dp x 1.3` primary-action reachability.

## Verification Commands

```bash
cd apps/Tally
flutter analyze
flutter test
```
