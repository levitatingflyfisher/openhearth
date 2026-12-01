# OpenHearth Courier (`oh_courier`)

Zero-config end-to-end encrypted household sync, live LAN drop, and media sharing engine for OpenHearth apps (`Glean`, `Tally`, `Lucida`, `Folio`, `Lullaby`, and Safari/Desktop companion PWAs).

## Five v2 Capabilities

1. **Interactive RFC 9382 SPAKE2 Word Pairing (`spake2_pake.dart`):**
   - Prime-order NIST P-256 SPAKE2 using official RFC 9382 `M` and `N` generator points, on-curve point validation, explicit mutual key confirmation (`cA`, `cB`), and 6-digit SAS verification.
   - Eliminates offline dictionary attacks against spoken 6-word pairing phrases (at most 1 online guess per session), complementing default 256-bit QR `#fragment` pairing.
2. **OPFS Durable Browser Storage + `.ohbk` Archival Export:**
   - Companion Safari/Desktop PWA writes primary copies to the Origin Private File System (OPFS) with automatic IndexedDB fallback and explicit `.ohbk` / 50-year plain-text `hledger` export.
3. **Live Running Pairing & Direct LAN Drop (`lan_drop.dart`):**
   - When two devices are awake on the same Wi-Fi, `LanDropServer` and `LanDropClient` execute interactive SPAKE2 pairing and direct local HTTP AES-256-GCM transfer without touching WAN relays, while keeping Blind Mailbox async sync for asleep phones ("Purse Problem").
   - **Android Quick Share and Apple AirDrop Handoff:** OpenHearth apps register Android `ACTION_SEND` / `ACTION_SEND_MULTIPLE` intent filters (and iOS Share Sheet / Files import) so an encrypted `.ohbk` snapshot or `#v=2&cap=album...` capability card handed over native Quick Share or AirDrop opens directly inside `OpenHearth Courier` via `QuickShareAirDropHandoff`.
4. **Ente-Aligned 4 E2EE Media Patterns (`media_vault.dart`):**
   - **Separate encrypted ~40 KB thumbnail vs independent 256-bit `file_key`:** photo grids and shared frames fetch tiny encrypted thumbnails without downloading full 4K video files.
   - **4 MiB (`4,194,304` B) chunked streaming AEAD decryption:** `AES-256-GCM` with per-chunk derived nonces (`baseNonce XOR chunkIndex`) and chunk-index AAD (`courier-v2|media|<fileId>|chunk|<i>|final=<0|1>`) enables random-access seeking inside encrypted 4K video without decrypting the whole file into RAM.
   - **Per-album capability keys (`AlbumCapabilityKey`):** issue read-only **Grandma's Picture Frame** (`AlbumScope.readOnlyFrame`) or **Async Voice/Audio Chain** (`AlbumScope.voiceChain`) links that decrypt only files wrapped for that album while maintaining cryptographic isolation from `Glean` ledgers and `Folio` vaults.
   - **Resumable chunked uploads + per-family keyed convergent dedup:** `HMAC-SHA256(family_blob_dedup_key, chunk)` deduplicates repeated family media chunks with zero cross-family confirmation leakage and resumes cleanly after mid-upload disconnects.
5. **Universal 4-Method `CourierTransport` Plugins (`transports/`):**
   - Minimal 4-verb interface (`put`, `get`, `listRange`, `watch`) over opaque ciphertext objects with Negentropy XOR range fingerprints.
   - Four tested adapters: `BlindMailboxCourierTransport` (default zero-config HTTP/Worker path), `LocalSendV2Adapter` (LocalSend v2 LAN discovery + `/prepare-upload` / `/upload`), `BlossomRelayAdapter` (BUD-01/02 content-addressed encrypted blobs + Negentropy range sync), and `FolderBridgeTransport` (universal S3/WebDAV/USB/Syncthing/Stove dumb-folder drop-box with zero network sockets for Ghost-tier apps).
6. **1-Tap EXIF Policy (`exif_policy.dart`):**
   - `ExifSharePolicy.keepFullExif` (default for spouse/family Courier sync) preserves original capture timestamp, camera metadata, and GPS byte-for-byte.
   - `ExifSharePolicy.stripGpsAndExif` (default for external shares) strips JPEG APP1 (EXIF/XMP/GPS), APP13 (IPTC), and COM comments while keeping image scan bytes intact.
7. **Awesome P2P & Local-First Credit Directory:**
   - Full architectural credit and compatibility guide in [AWESOME_P2P.md](AWESOME_P2P.md).

## Direct Wire Alignment with `native/hearthSync/`

`packages/oh_courier` and `native/hearthSync/` serve complementary layers of the OpenHearth sync stack and share strict architectural alignment:

- **Signed Causal Ops & Deterministic Replay:** Both authenticate every operation with device `Ed25519` keys over canonical serialization, identify ops by `SHA-256`, reject forged or revoked-device ops, and replay deterministically regardless of network arrival order.
- **Data-Blind Store-and-Forward Relays:** Both treat WAN relays (`native/hearthSync/relay/`, `native/hearthSync/go-relay/`, and Courier's HTTP Blind Mailboxes) as untrusted ciphertext stores with zero plaintext and zero household identity metadata.
- **Same-Wi-Fi Fast-Path + Offline Resilience:** Both prefer direct local Wi-Fi when peers are co-located (`native/hearthSync` ADR 0014 and `LanDropServer` / `LanDropClient`), while preserving local primary ownership when offline.
- **Where `oh_courier` Extends the Stack:** `oh_courier` provides pure-Dart + zero-dependency Browser WebCrypto (`courier.js`) wire parity for iPhone Safari PWAs, interactive RFC 9382 SPAKE2 pairing, Negentropy range reconciliation, and Ente-style 4 MiB seekable E2EE media vaults + per-album capability sharing.

## Verification

```bash
dart analyze
dart test
```
