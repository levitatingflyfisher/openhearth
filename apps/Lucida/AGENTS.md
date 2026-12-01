# Lucida Agent Guide

## Non-Negotiable Architecture Rules

1. **Ghost-Tier Zero-Network Surface:** Never add `android.permission.INTERNET` or any network permission to `android/app/src/main/AndroidManifest.xml`. `test/ghost_conformance_test.dart` enforces `androidPermissions: {}`.
2. **In-Place Originals:** Never trap or move original user photo files into opaque blobs. Keep `sourcePath` pointing to the user's real local/NAS folder and store edits non-destructively in `catalog.json`, XMP/JSON sidecars, and `.ohbk` backups.
3. **Decoupled PunctumTemporis Interop:** Never add a Dart dependency on `apps/PunctumTemporis`. All handoff flows through `lib/services/punctum_bridge.dart` using `openhearth.lucida.punctum_handoff.v1` and `YYYY-MM-DD` `dayKey`s.
4. **Fleet Conformance:** Run `flutter analyze` and `flutter test` after every change. Keep `oh_fleet_conformance` (C1, C2, C3, C4, C8, C10, C11, C14, C15) and 320dp x 2.0x accessibility sweeps 100% green.
5. **Ergonomic UX:** Keep primary actions centre-low and >= 48x48dp, use `OhBarActions` + `OhBarAction` in top bars, use `OhUndoBar` for soft deletes, and use `showOhConfirm` before overriding a `Private` clearance share guard.
