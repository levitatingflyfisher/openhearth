/// OpenHearth identity primitives: Ghost tier identity, key derivation, and
/// encrypted OHBK backup containers.
///
/// Public API for consuming apps:
///   - [authNotifierProvider]: Riverpod provider for auth state
///   - [AuthNotifier]: state manager (generate seed, confirm ack, record backup)
///   - [AuthState]: immutable state model (includes [syncChannelId])
///   - [AuthTier]: ghost / token / named
///   - [SecureKeyStore] / [FlutterSecureKeyStore]: keychain abstraction
///   - [secureKeyStoreProvider]: Riverpod provider (auto-scoped by appDomain on web)
///   - [GhostBackup]: single-shot OHBK v2 encrypted blob (<= 10 MiB)
///   - [ChunkedGhostBackup]: streaming OHBK v3 chunked AEAD container (no 10 MiB cap)
///   - [VaultArchiveCodec]: raw binary manifest + blob archive framing (OHVA v1)
///   - [EnvelopeCipher] / [CipherEnvelope]: raw encrypt/decrypt
///   - [OpenHearthMnemonic]: BIP39 mnemonic generate / validate / derive
///   - [DerivedKeys] / [KeyDerivation]: HKDF domain-separated keys
library;

export 'src/state/auth_tier.dart';
export 'src/state/auth_state.dart';
export 'src/state/auth_notifier.dart';
export 'src/storage/secure_key_store.dart';
export 'src/storage/secure_key_store_provider.dart';
export 'src/exceptions.dart';
export 'src/backup/ghost_backup.dart';
export 'src/backup/chunked_ghost_backup.dart';
export 'src/backup/vault_archive.dart';
export 'src/bip39/mnemonic.dart';
export 'src/crypto/envelope_cipher.dart';
export 'src/crypto/crypto_service.dart';
export 'src/crypto/key_derivation.dart';
export 'src/sync/device_id.dart';
export 'src/util/hex.dart';
