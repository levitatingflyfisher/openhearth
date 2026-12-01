# oh_magic_sync (HearthDrop v1)

Zero-config end-to-end encrypted household sync core for OpenHearth apps (`Glean`, `Tally`, and companion PWAs).

## Architecture

- **Primary Copy Locally:** Every device owns its local ledger and receipt store (`HledgerCrdtStore`) and continues operating indefinitely even if every relay vanishes.
- **Pluggable Blind Mailboxes:** Relays store only opaque `(mailbox_id, op_id, sort_key, bucket_bytes, nonce_b64, ciphertext_b64)` records padded to fixed `4096` or `65536` byte buckets. Zero accounts, zero plaintext, zero family identity.
- **Range-Based Set Reconciliation:** Negentropy-style `(count, xor_sha256)` range fingerprints reconcile deltas across arbitrary relays with no server sequence cursors.
- **Cross-Platform Wire Parity:** Uses standard `AES-256-GCM`, `HKDF-SHA256`, `HMAC-SHA256`, and `Ed25519` verified byte-for-byte against Browser WebCrypto (`magic_sync.js`), Python, and Rust (`Glean`).

## Tests

```bash
dart analyze
dart test
```
