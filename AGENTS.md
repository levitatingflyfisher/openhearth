# AGENTS.md

Architectural guide for contributors and AI agents working in the OpenHearth monorepo. Read [README.md](README.md) for the full app/package roster, and read each app's `VISION.md` (plus nested `packages/AGENTS.md`, `packages/<pkg>/AGENTS.md`, and `native/hearthSync/AGENTS.md`) before touching a subsystem.

> Every line here was written by an AI assistant. Treat claims as hypotheses to verify. Authority order: **reality > tests > code > comments > prose.**

## Philosophy & Canonical Architecture

**Local-first, MIT-licensed household tools where privacy is structural, not promised.** Every app works fully offline in Ghost mode with zero account, zero ads, and zero telemetry; opt-in sync uses end-to-end encrypted blobs over blind relays. Each cross-cutting capability has one canonical stack shared across the fleet:

| Concern | Canonical Stack | Location |
|---|---|---|
| **Encrypted peer sync & pairing** | `oh_courier`: X25519 PAKE / RFC 9382 SPAKE2 pairing, `OHBC` v2 epoch-bound frames, Direct LAN Drop, Negentropy range reconciliation, seekable AEAD media & per-album capability keys | `packages/oh_courier/` |
| **Native sync kernel & relays** | `hearthSync`: pure-Rust kernel (`hearth_sync_kernel`) + Rust (`relay/`) and Go (`go-relay/`) reference relays validated against shared conformance vectors | `native/hearthSync/` |
| **Encrypted backups & archives** | `sanctuary_auth_core`: `OHBK` v3 streaming chunked AEAD (`ChunkedGhostBackup`, legacy `OHBK` v2 read support) + `OHVA` v1 binary manifest+blob archive framing (`VaultArchiveCodec`) + app-scoped secure keys + `sanctuary_backup_ui` | `packages/sanctuary_auth_core/`, `packages/sanctuary_backup_ui/` |
| **Companion PWA crypto parity** | `web/pwas/shared/ohbk.js` implementing RFC 8439 ChaCha20-Poly1305 parity with `sanctuary_auth_core` for `folio`, `lucida`, and `tally` | `web/pwas/shared/ohbk.js`, `web/pwas/test/` |
| **On-device model vault & IPC** | `apps/Domovoi`: SQLite WAL IPC + Android `KeystoreVault` hardware-backed secret storage (`v0-models`), queried via `packages/oh_domovoi_client` | `apps/Domovoi/`, `packages/oh_domovoi_client/` |
| **Encrypted video streaming** | Lucida `KSL3`: native BoringSSL chunked AEAD streaming (`ChunkedAeadMediaDataSource`) for O(1)-RAM seekable encrypted playback and `.lcthumb` sidecars | `apps/Lucida/` |
| **Design grammar & fleet gates** | `openhearth_design` (`packages/ohStyle/`), `oh_fleet_conformance` (fleet invariants as executable tests), `oh_release_kit` | `packages/ohStyle/`, `packages/oh_fleet_conformance/`, `packages/oh_release_kit/` |
| **Android release APKs** | Mandatory `scripts/build-release-apk.sh` building version-bumped `--split-per-abi` `arm64-v8a` release APKs for `v0-apks` | `scripts/build-release-apk.sh` |

## Hard Operational Boundaries

- **Always build and upload Android release APKs via `scripts/build-release-apk.sh <AppName> [--bump-patch] [--upload]`.**
- **Never touch `~/.android/debug.keystore`.** Do not inspect, modify, copy, or overwrite signing keystores.
- **Follow the `hearthbuild` SOP and per-app `VISION.md`:** keep apps Clean-Architecture separated (domain / data / presentation), honor user choice on Android Auto Backup (`android:allowBackup`), and verify every UI change visually.

## Verification Commands

Resolve the Dart Pub Workspace once at repo root, then test touched packages sequentially (`-j 1` bounds RAM):

```bash
flutter pub get

# Shared crypto, sync, conformance, and release tooling
(cd packages/sanctuary_auth_core && flutter test --no-pub -j 1)
(cd packages/oh_courier && flutter test --no-pub -j 1)
(cd packages/oh_fleet_conformance && flutter test --no-pub -j 1)
(cd packages/oh_release_kit && dart test)

# Companion PWA RFC 8439 parity and conformance tests
node --test web/pwas/test/*.test.mjs

# Native sync kernel and Go relay
(cd native/hearthSync && cargo test)
(cd native/hearthSync/go-relay && go vet ./... && go test -race -p 1 ./...)

# Mandatory Android release APK build
./scripts/build-release-apk.sh <AppName> [--bump-patch] [--upload]
```

## Hygiene

- **Branch:** `master` only.
- **Zero private leaks or build artifacts:** never commit `build/`, `.dart_tool/`, `coverage/`, `CLAUDE.md`, home paths, hostnames, Tailscale IPs, or machine specs.
- **Midnight-UTC commits:** set `GIT_AUTHOR_DATE` and `GIT_COMMITTER_DATE` to `YYYY-MM-01T00:00:00Z`. Zero AI attribution lines; zero Unicode em-dashes.
