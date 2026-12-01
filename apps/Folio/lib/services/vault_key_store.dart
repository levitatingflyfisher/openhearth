import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Platform secure key store for the Folio vault Data Encryption Key (DEK).
///
/// Production builds store the 32-byte random DEK inside OS secure storage
/// (Android Keystore, iOS Keychain, Linux Secret Service, or app-scoped web
/// storage) and NEVER in plaintext `SharedPreferences`.
abstract interface class VaultKeyStore {
  /// Returns the persisted 32-byte vault DEK, or `null` when none exists.
  Future<Uint8List?> readVaultDek();

  /// Persists the 32-byte vault [dek] into platform secure storage.
  Future<void> writeVaultDek(Uint8List dek);

  /// Removes the persisted vault DEK from platform secure storage.
  Future<void> deleteVaultDek();
}

/// Production [VaultKeyStore] backed by [FlutterSecureStorage].
///
/// Namespaces the storage slot under `oh_<appId>_vault_dek_v1` so apps sharing
/// a single web origin never collide.
class FlutterVaultKeyStore implements VaultKeyStore {
  FlutterVaultKeyStore({
    FlutterSecureStorage? storage,
    this.appId = 'folio',
  }) : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  final String appId;

  String get _storageKey => 'oh_${appId}_vault_dek_v1';

  @override
  Future<Uint8List?> readVaultDek() async {
    final encoded = await _storage.read(key: _storageKey);
    if (encoded == null || encoded.isEmpty) return null;
    try {
      final decoded = base64Decode(encoded);
      if (decoded.length != 32) return null;
      return Uint8List.fromList(decoded);
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> writeVaultDek(Uint8List dek) async {
    if (dek.length != 32) {
      throw ArgumentError('Vault DEK must be 32 bytes; got ${dek.length}');
    }
    await _storage.write(key: _storageKey, value: base64Encode(dek));
  }

  @override
  Future<void> deleteVaultDek() => _storage.delete(key: _storageKey);
}

/// Pure in-memory [VaultKeyStore] for deterministic unit and widget tests.
class InMemoryVaultKeyStore implements VaultKeyStore {
  Uint8List? _dek;

  @override
  Future<Uint8List?> readVaultDek() async {
    final current = _dek;
    return current == null ? null : Uint8List.fromList(current);
  }

  @override
  Future<void> writeVaultDek(Uint8List dek) async {
    if (dek.length != 32) {
      throw ArgumentError('Vault DEK must be 32 bytes; got ${dek.length}');
    }
    _dek = Uint8List.fromList(dek);
  }

  @override
  Future<void> deleteVaultDek() async {
    _dek = null;
  }
}
