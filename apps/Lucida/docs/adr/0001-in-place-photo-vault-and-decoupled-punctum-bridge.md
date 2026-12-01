# ADR 0001: In-Place Photo Vault and Decoupled PunctumTemporis Bridge

## Context

Families want rich curation, fast search, non-destructive film edits, and strict sharing safety without surrendering their original photo folders to proprietary containers or coupling independent OpenHearth apps into a monolith.

## Decision

1. Index photos in-place by local/NAS `sourcePath` with SHA-256 content hashes for deduplication and bit-rot verification, storing ratings, rights clearances, hierarchical tags, and edit recipes in a local JSON index, standard `.xmp` sidecars, and encrypted `.ohbk` backups.
2. Connect to `PunctumTemporis` exclusively through an open, versioned JSON handoff contract (`openhearth.lucida.punctum_handoff.v1`) keyed by `YYYY-MM-DD` `dayKey`, plus read-only import of PunctumTemporis `metadata.json` `clips` maps. Zero cross-package Dart imports are permitted.

## Consequences

- Original photo files remain readable by any OS or backup tool forever.
- Either Lucida or PunctumTemporis can be installed, upgraded, or removed independently without breaking the other.
