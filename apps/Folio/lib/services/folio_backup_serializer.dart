import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import 'vault_service.dart';

/// Magic bytes for a framed OpenHearth Vault Archive (`OHVA`).
const List<int> _kOhvaMagic = <int>[0x4F, 0x48, 0x56, 0x41];

/// Conformant OpenHearth backup serializer for Folio.
///
/// Emits raw binary `OHVA` v1 vault archives via [VaultArchiveCodec] (zero
/// base64 inflation) paired with chunked streaming `OHBK` v3 encryption via
/// [ChunkedGhostBackup] (no 10 MiB cap), while retaining read-only restore and
/// preview compatibility for legacy JSON [BackupEnvelope] payloads.
class FolioBackupSerializer
    implements BackupSerializer, PreviewableBackupSerializer {
  FolioBackupSerializer(this._vault, {Clock? backupClock})
      : _clock = backupClock ?? const Clock();

  static const String appId = 'folio';
  static const int currentSchemaVersion = 1;
  static const String defaultAadContext = 'folio-backup/v1';

  final VaultService _vault;
  final Clock _clock;

  /// Returns true when [bytes] starts with the binary `OHVA` archive header.
  static bool isVaultArchive(Uint8List bytes) {
    if (bytes.length < _kOhvaMagic.length) return false;
    for (var i = 0; i < _kOhvaMagic.length; i++) {
      if (bytes[i] != _kOhvaMagic[i]) return false;
    }
    return true;
  }

  /// Streams the entire vault as a raw binary `OHVA` v1 archive encrypted inside
  /// a chunked `OHBK` v3 container with zero base64 inflation and no 10 MiB cap.
  Stream<Uint8List> exportChunkedOhbkStream(
    Uint8List key,
    EnvelopeCipher cipher, {
    String context = defaultAadContext,
    int chunkSize = defaultOhbkChunkSize,
  }) {
    final archiveStream = _vault.exportVaultArchiveStream(
      appId: appId,
      schemaVersion: currentSchemaVersion,
      createdAt: _clock.now().toUtc(),
    );
    return ChunkedGhostBackup.exportStream(
      archiveStream,
      key,
      cipher,
      context: context,
      chunkSize: chunkSize,
    );
  }

  /// Convenience helper that collects [exportChunkedOhbkStream] into bytes.
  Future<Uint8List> exportChunkedOhbkBytes(
    Uint8List key,
    EnvelopeCipher cipher, {
    String context = defaultAadContext,
    int chunkSize = defaultOhbkChunkSize,
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in exportChunkedOhbkStream(
      key,
      cipher,
      context: context,
      chunkSize: chunkSize,
    )) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// Streams and atomically restores a chunked `OHBK` v3 vault archive without
  /// holding the full archive in memory or disturbing the live vault on failure.
  Future<void> importChunkedOhbkStream(
    Stream<List<int>> encryptedStream,
    Uint8List key,
    EnvelopeCipher cipher, {
    String context = defaultAadContext,
  }) async {
    final decryptedArchiveStream = ChunkedGhostBackup.importStream(
      encryptedStream,
      key,
      cipher,
      context: context,
    );
    await _vault.restoreFromArchiveStream(
      decryptedArchiveStream,
      validateManifest: _validateArchiveManifest,
    );
  }

  /// Decrypts and atomically restores either a chunked `OHBK` v3 container or
  /// a legacy single-shot `OHBK` v1/v2 container.
  Future<void> importChunkedOhbkBytes(
    Uint8List encryptedBytes,
    Uint8List key,
    EnvelopeCipher cipher, {
    String context = defaultAadContext,
  }) async {
    if (ChunkedGhostBackup.isChunkedOhbk(encryptedBytes)) {
      await importChunkedOhbkStream(
        Stream<List<int>>.value(encryptedBytes),
        key,
        cipher,
        context: context,
      );
      return;
    }
    final plaintext = await GhostBackup.import(
      encryptedBytes,
      key,
      cipher,
      context: context,
    );
    await restoreAll(plaintext);
  }

  @override
  Future<Uint8List> dumpAll() async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in _vault.exportVaultArchiveStream(
      appId: appId,
      schemaVersion: currentSchemaVersion,
      createdAt: _clock.now().toUtc(),
    )) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  @override
  Future<void> restoreAll(Uint8List plaintext) async {
    if (isVaultArchive(plaintext)) {
      await _vault.restoreFromArchiveStream(
        Stream<List<int>>.value(plaintext),
        validateManifest: _validateArchiveManifest,
      );
      return;
    }

    // Read-only backwards compatibility for legacy JSON BackupEnvelope payloads.
    final unwrapped = BackupEnvelope.unwrap(
      plaintext,
      expectedAppId: appId,
      currentSchemaVersion: currentSchemaVersion,
    );
    await _vault.restoreFromPlaintextPayload(unwrapped.payload);
  }

  @override
  Future<BackupManifest> describeBackup(Uint8List plaintext) async {
    if (isVaultArchive(plaintext)) {
      final manifest = await VaultArchiveCodec.decodeStream(
        Stream<List<int>>.value(plaintext),
        onEntry: (name, byteLength, data) async {
          await data.drain<void>();
        },
      );
      _validateArchiveManifest(manifest);
      final docs = manifest['documents'];
      final sigs = manifest['signatures'];
      final createdAtRaw = manifest['createdAt'];
      final createdAt = createdAtRaw is String
          ? DateTime.tryParse(createdAtRaw)?.toUtc()
          : null;
      return BackupManifest(
        appId: manifest['app'] as String?,
        schemaVersion: manifest['schemaVersion'] as int?,
        createdAt: createdAt,
        tableCounts: <String, int>{
          'documents': docs is List ? docs.length : 0,
          'signatures': sigs is List ? sigs.length : 0,
        },
      );
    }

    // Validate legacy JSON envelope before returning preview manifest.
    BackupEnvelope.unwrap(
      plaintext,
      expectedAppId: appId,
      currentSchemaVersion: currentSchemaVersion,
    );
    return BackupEnvelope.describe(plaintext);
  }

  static void _validateArchiveManifest(Map<String, dynamic> manifest) {
    final app = manifest['app'];
    if (app != appId) {
      throw FormatException("Not a backup for this app (app='$app')");
    }
    final version = manifest['schemaVersion'];
    if (version is! int) {
      throw const FormatException('Archive manifest is missing schemaVersion');
    }
    if (version > currentSchemaVersion) {
      throw BackupSchemaException(version, currentSchemaVersion);
    }
    if (manifest['documents'] is! List || manifest['signatures'] is! List) {
      throw const FormatException(
        'Archive manifest is missing documents or signatures lists',
      );
    }
  }
}
