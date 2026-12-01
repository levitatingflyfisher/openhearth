import 'dart:typed_data';

import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';

import 'trellis_import.dart' show trellisAppDomain;

/// Legacy provisional HKDF `appDomain` kept strictly for read-only decryption
/// of v1 backups written before Trellis retired the `espalier` codename.
const String legacyEspalierAppDomain = 'espalier';

/// Legacy v1 AAD context label (read-only decrypt fallback).
const String legacyEspalierAadContext = '$legacyEspalierAppDomain-backup/v1';

/// Canonical v2 AAD context label for Trellis backups. Distinct from donor
/// `trellis-backup/v1` so a donor backup can never be mistaken for a
/// full-replace Trellis v2 backup.
const String trellisBackupV2AadContext = '$trellisAppDomain-backup/v2';

/// Backward-compatible aliases pointing to canonical Trellis v2 identifiers.
const String espalierAppDomain = trellisAppDomain;
const String espalierAadContext = trellisBackupV2AadContext;

/// Encrypt/decrypt Trellis's backup payload with sanctuary crypto:
/// BIP39 phrase -> PBKDF2 seed -> HKDF (`trellis` appDomain) master key ->
/// ChaCha20-Poly1305 OHBK envelope with [trellisBackupV2AadContext] as AAD.
///
/// [decrypt] also supports read-only fallback decryption of legacy v1
/// `espalier` backups so existing user backups remain restorable.
abstract final class TrellisBackup {
  /// Mints a fresh 12-word BIP39 recovery phrase via the fleet generator.
  static String newPhrase() => OpenHearthMnemonic.generate();

  /// Whether [phrase] is a valid BIP39 phrase (real words + checksum).
  static bool isValidPhrase(String phrase) =>
      OpenHearthMnemonic.validate(phrase);

  /// Encrypts [payload] (see `RowPayload.encode`) under [phrase] using the
  /// canonical Trellis v2 domain and AAD context.
  ///
  /// Throws [ArgumentError] for an invalid BIP39 phrase.
  static Future<Uint8List> encrypt(Uint8List payload,
      {required String phrase}) async {
    final key = await _masterKey(phrase, appDomain: trellisAppDomain);
    return GhostBackup.export(
      payload,
      key,
      EnvelopeCipher(),
      context: trellisBackupV2AadContext,
    );
  }

  /// Decrypts an OHBK [blob] made by [encrypt] under [phrase], falling back
  /// read-only to the legacy v1 `espalier` domain/AAD when needed.
  ///
  /// Fails closed: a wrong phrase, a tampered byte, or a blob made under any
  /// other appDomain/AAD context throws `CryptoException`. A structurally
  /// invalid blob throws `BackupFormatException`.
  static Future<Uint8List> decrypt(Uint8List blob,
      {required String phrase}) async {
    final seed = await OpenHearthMnemonic.deriveSeed(phrase);
    final v2Keys =
        await KeyDerivation.fromSeed(seed, appDomain: trellisAppDomain);
    try {
      return await GhostBackup.import(
        blob,
        v2Keys.masterEncryptionKey,
        EnvelopeCipher(),
        context: trellisBackupV2AadContext,
      );
    } on CryptoException {
      final legacyKeys = await KeyDerivation.fromSeed(
        seed,
        appDomain: legacyEspalierAppDomain,
      );
      return GhostBackup.import(
        blob,
        legacyKeys.masterEncryptionKey,
        EnvelopeCipher(),
        context: legacyEspalierAadContext,
      );
    }
  }

  static Future<Uint8List> _masterKey(String phrase,
      {required String appDomain}) async {
    final seed = await OpenHearthMnemonic.deriveSeed(phrase);
    final keys = await KeyDerivation.fromSeed(seed, appDomain: appDomain);
    return keys.masterEncryptionKey;
  }
}

/// Backward-compatible alias for [TrellisBackup].
typedef EspalierBackup = TrellisBackup;
