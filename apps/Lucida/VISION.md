# Lucida Photo Vault Vision

## The Problem

Household photo libraries are split between two bad choices: cloud apps that mine family faces and hold originals hostage behind monthly rent, or raw NAS folders that have zero curation, search, or joy.

## What Lucida Aims To Be

One Ghost-tier offline vault that keeps original photo files untouched on local or NAS folders while giving families the speed of Instagram's grid, the clarity of Apple Photos' timeline zoom and burst stacks, the instant recall of Google Photos' semantic/people/place search, the fun of Snapchat's throwbacks and quick captions, the sovereignty of Immich's in-place indexing, and the discipline of a Corporate Photo DAM (ratings, picks, hierarchical tags, rights clearance, smart searches, XMP sidecars, and bit-rot checksum audits).

## Honest Scorecard

- **Strong today:** Pure-Dart in-place indexing, SHA-256 dedup & bit-rot audit, full boolean Corporate DAM query engine, stepped timeline zoom, burst stack best-shot picker, local throwbacks, non-destructive film LUT matrices, EXIF-strip & Private clearance share guard, decoupled `PunctumTemporis` `YYYY-MM-DD` JSON bridge, `.ohbk` encrypted catalog backup, and WCAG 320dp x 2.0x responsive UI.
- **Known limits (honest backlog):** On-device `SigLIP 2` and `YuNet`/`SFace` ONNX model runners are wired via pluggable interfaces with deterministic local fallbacks until bundled model weights are shipped per platform. Full hardware JPEG/HEIC pixel re-encoding with stripped APP1 EXIF blocks on export is prepared via `SharePreparationResult` metadata and ready for native codec hookup.
