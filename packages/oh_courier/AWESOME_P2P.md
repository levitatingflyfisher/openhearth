# Awesome P2P & Local-First Credit and Compatibility Directory

OpenHearth Courier stands on the shoulders of the open-source P2P, E2EE, and local-first community. Below is the engineering credit and compatibility map for each system that informed Courier v2 or pairs cleanly alongside it.

| Project | Category | Core Technique | Compatibility & Credit in OpenHearth Courier |
|---|---|---|---|
| **Ente** (`https://github.com/ente-io/ente`) | E2EE Media Vault | Independent per-file keys, separate ~40 KB thumbnails, 4 MiB streaming AEAD chunks, per-album capability sharing | Direct design lineage for `MediaVault`, seekable 4 MiB AES-256-GCM chunks, and read-only Grandma's Picture Frame shares. |
| **Syncthing** (`https://syncthing.net/`) | LAN & WAN Block Sync | Content-addressed block exchange with local discovery and relay fallback | Ideal companion for continuous desktop and Android folder sync; Courier fills the iPhone Safari PWA and Glean CRDT ledger gap. |
| **LocalSend** (`https://localsend.org/`) | Direct LAN File Drop | Zero-cloud local Wi-Fi HTTP/HTTPS file drop with interactive confirmation | Direct inspiration for Courier v2 `LanDropServer` / `LanDropClient` same-room Wi-Fi drops. |
| **PairDrop** (`https://pairdrop.net/`) | Browser LAN & WebRTC Drop | Zero-install browser-to-browser transfer over local Wi-Fi and WebRTC DataChannels | Shows how Safari and desktop browsers run live local pairing alongside Courier's async Blind Mailboxes. |
| **OpenDrop / Owl** (`https://github.com/seemoo-lab/opendrop`) | Apple AWDL Interop | Open research implementation of Apple AirDrop over AWDL | Documents Apple wireless direct transfer; on stock Android and iOS devices, Courier also receives native Quick Share and AirDrop files via Android `ACTION_SEND` and iOS Share Sheet handoff. |
| **Magic Wormhole** (`https://magic-wormhole.readthedocs.io/`) | PAKE Word Pairing | Interactive SPAKE2 key exchange over human-spoken word codes | Direct cryptographic model for `Spake2Session` (RFC 9382 over NIST P-256) eliminating offline dictionary attacks on 6-word phrases. |
| **Evolu** (`https://www.evolu.dev/`) | Local-First SQLite Sync | Mnemonic-derived E2EE sync relay with local SQLite primary storage | Proven browser-first local-first relay architecture showing minimal blind servers scale cleanly. |
| **Jazz** (`https://jazz.tools/`) | Collaborative Values | Cryptographically signed CoValues with explicit permission groups | Reference model for scoped group permissions alongside Courier's `AlbumCapabilityKey`. |
| **Willow / Meadowcap** (`https://willowprotocol.org/`) | Path & Capability Protocol | Hierarchical paths, 3D range sync, prefix pruning, and delegatable capabilities | Informs Courier's scoped capability links and isolated prefix namespaces between albums, voice chains, and finance ledgers. |
| **Negentropy** (`https://github.com/hoytech/negentropy`) | Set Reconciliation | O(log N) range fingerprint splitting using count and XOR digests | Powers `RangeReconciler` so blind relays stay cursor-free, stateless, and swappable on failover. |
| **Iroh** (`https://www.iroh.computer/`) | QUIC P2P Transport | NAT hole punching over QUIC with relay fallback and BLAKE3 verified streaming | Strong native transport option for Linux/Android peers where raw UDP sockets are allowed. |
| **Keyhive** (`https://www.inkandswitch.com/keyhive/`) | Local-First Access Control | Convergent capability graphs and causal epoch rotation without a central server | Guides Courier's signed `device.revoke` operations and epoch rotation when a phone is lost. |
| **OpenMLS** (`https://openmls.tech/`) | RFC 9420 Group E2EE | TreeKEM forward secrecy and post-compromise security for asynchronous groups | Planned future upgrade path for larger multi-household groups beyond small family circles. |

## Native OS Handoff (Android Quick Share and Apple AirDrop)

When two family members are standing next to each other and already have Android Quick Share or Apple AirDrop open:

1. Export an encrypted `.ohbk` snapshot or share an `AlbumCapabilityKey` `#fragment` card.
2. Send it over Android Quick Share or Apple AirDrop (or Files / Share Sheet).
3. On Android, OpenHearth apps receive the shared file or link via standard `ACTION_SEND` / `ACTION_SEND_MULTIPLE` intent filters and route it through `QuickShareAirDropHandoff.parseIncomingShareText(...)` into `oh_courier`.
