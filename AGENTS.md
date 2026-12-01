# AGENTS.md

Architectural guide for contributors and AI agents working in the OpenHearth monorepo. Nested guides (`packages/AGENTS.md`, `packages/<pkg>/AGENTS.md`, `native/hearthSync/AGENTS.md`) refine rules for their subdirectories; this file states the fleet-wide canonical architecture.

Authority order when sources disagree: reality > tests > code > comments > prose.

## Canonical Architecture ("One Thing For Everything")

Every cross-cutting capability in OpenHearth has one canonical implementation. Wire new apps and refactors to these stacks:

| Concern | Canonical Stack | Location |
|---|---|---|
| **Encrypted peer sync & pairing** | `oh_courier` (X25519 PAKE / RFC 9382 SPAKE2 pairing, `OHBC` v2 epoch-bound frames, Direct LAN Drop, Negentropy range reconciliation, seekable AEAD media & per-album capability keys) | `packages/oh_courier/` |
| **Native sync kernel & relays** | `hearthSync` pure-Rust kernel (`hearth_sync_kernel`) + Rust (`relay/`) and Go (`go-relay/`) reference relays validated against shared vectors | `native/hearthSync/` |
| **Backup containers & vault archives** | `sanctuary_auth_core`: `OHBK` v3 streaming chunked AEAD (`ChunkedGhostBackup`, no 10 MiB cap; legacy `OHBK` v2 read support) + `OHVA` v1 binary manifest+blob archive framing (`VaultArchiveCodec`) + `sanctuary_backup_ui` | `packages/sanctuary_auth_core/`, `packages/sanctuary_backup_ui/` |
| **Companion PWA crypto parity** | `web/pwas/shared/ohbk.js` implementing RFC 8439 ChaCha20-Poly1305 parity with `sanctuary_auth_core` for `folio`, `lucida`, and `tally` PWAs | `web/pwas/shared/ohbk.js`, `web/pwas/test/` |
| **Shared on-device model vault & IPC** | `apps/Domovoi` SQLite WAL IPC + Android `KeystoreVault` for hardware-backed secret storage (`v0-models`), queried via `packages/oh_domovoi_client` | `apps/Domovoi/`, `packages/oh_domovoi_client/` |
| **Encrypted photo/video streaming** | Lucida `KSL3` native BoringSSL chunked AEAD streaming (`ChunkedAeadMediaDataSource`) with O(1)-RAM seekable playback and `.lcthumb` sidecars | `apps/Lucida/` |
| **Design tokens & fleet conformance** | `openhearth_design` (`packages/ohStyle/`), `oh_fleet_conformance`, `oh_release_kit` | `packages/ohStyle/`, `packages/oh_fleet_conformance/`, `packages/oh_release_kit/` |
| **Android release APKs** | Mandatory `scripts/build-release-apk.sh` producing version-bumped arm64 split APKs targeting `v0-apks` | `scripts/build-release-apk.sh` |

## Demolished Stacks (Never Re-Introduce)

- **No `SyncOrchestrator` / `CloudflareSyncService` / `ThreeWayMerge`**: All sync uses `oh_courier` + `native/hearthSync`.
- **No plaintext `.ohbk.json` backups**: All backups use authenticated `OHBK` v3 (`OHVA` v1 inside when archiving blobs).
- **No ephemeral per-session encryption keys in Folio or Tally**: Keys are app-scoped and persisted through `sanctuary_auth_core` secure storage.
- **No fat non-split APKs or ad-hoc `flutter build apk` releases**: Every Android release APK must go through `scripts/build-release-apk.sh`.
- **Never touch `~/.android/debug.keystore`**: Do not inspect, modify, copy, or overwrite signing keystores.

## Verification Commands

Run workspace dependency resolution once from the repo root, then test touched packages sequentially (`-j 1` keeps RAM bounded):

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

# Individual app tests (example)
(cd apps/Lucida && flutter test --no-pub -j 1)

# Mandatory Android release build (add --upload to publish to v0-apks)
./scripts/build-release-apk.sh <AppName> [--bump-patch] [--upload]
```

## Working Rules & Hygiene

- **Local-first and privacy-first**: No ads, no telemetry, no mandatory cloud accounts.
- **Never commit build or local artifacts**: Keep `build/`, `.dart_tool/`, `coverage/`, `CLAUDE.md`, and local notes out of git.
- **Zero private leaks**: Never commit home paths, hostnames, Tailscale IPs, personal emails, or machine specs.
- **Midnight-UTC monthly history**: Set `GIT_AUTHOR_DATE` and `GIT_COMMITTER_DATE` to `YYYY-MM-01T00:00:00Z` on every commit. No AI attribution lines (`Co-Authored-By`, etc.).
- **Default branch**: `master` only.
