# OpenHearth Lucida Photo Vault

A Ghost-tier, local-first household photo archive, digital asset manager (DAM), and memory timeline with zero `INTERNET` permission and zero cloud lock-in.

## What Lucida Does

- **In-Place Local & NAS Indexing (Immich-inspired):** Indexes your photos by real filesystem path without trapping originals inside proprietary blobs.
- **SHA-256 Deduplication & Bit-Rot Integrity Audits:** Content-addresses files on ingest to flag exact duplicates and verifies SHA-256 checksums on demand to catch silent storage corruption.
- **Corporate Photo DAM Power Layer:** 0-5 star ratings, Pick/Reject culling flags, color labels, hierarchical controlled tags (`family/kids`, `places/mountains`), Rights & Family Clearance levels (`Private`, `Household`, `Grandparents OK`, `Print Ready`), boolean Dynamic Smart Albums, atomic batch edits, and XMP/JSON sidecar import/export.
- **Apple Photos + Google Photos + Instagram + Snapchat Craft:** Stepped timeline zoom (`Years`, `Months`, `Days`, `All`), Smart Burst Stacks with automatic sharpness-based best-shot selection, natural-language offline search (BM25 + structured DAM filters + pluggable `SigLIP 2` cosine-similarity hook), local "On This Day" & Throwback cards, People & Pets clusters, offline Places clustering without cloud map tiles, non-destructive film LUT presets (`Natural`, `Warm Hearth`, `Portra Soft`, `Ilford B&W`, `Golden Kodachrome`), quick caption and film date-stamp overlays, and 1-tap EXIF/GPS strip with Private clearance share guards.
- **Decoupled PunctumTemporis Handoff:** Optional open JSON contract (`lucida_punctum_handoff.v1.json`) keyed by `YYYY-MM-DD` day keys, with zero cross-package Dart dependency on `apps/PunctumTemporis`.
- **Encrypted `.ohbk` Catalog Backups:** Backed by `sanctuary_backup_ui` and `openhearth_design`.

## Privacy Architecture

- **Application ID:** `com.openhearth.lucida`
- **Android permissions:** Zero (`<uses-permission>` is empty, verified by `test/ghost_conformance_test.dart`).
- **License:** MIT (see `LICENSE`).
