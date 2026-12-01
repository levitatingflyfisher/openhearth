import 'dart:convert';
import 'dart:typed_data';

import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../database/database.dart';
import '../sync/crdt_manager.dart';
import '../sync/database_snapshot_codec.dart';

/// Serializes and restores StillLife encrypted backups (`.ohbk` metadata
/// snapshot and the metadata entry inside `.ohbkz` full-snapshot containers).
///
/// Strictly separated from human-readable `JsonExportService` (which formats
/// decimal dollars) and explicit file `ImportService` (upsert-merge):
/// - Serializes exact integer-cent monetary columns (`*Cents`), CRDT stamps
///   (`hlc`, `nodeId`, `isDeleted`, `deletedWithItemAt`), and the `syncHlc`
///   watermark directly from [AppDatabase] via [DatabaseSnapshotCodec].
/// - Restores as a true point-in-time wipe-and-replace transaction so items
///   created after the backup do not survive restore.
/// - Backward-compatible with legacy v1 envelopes (float dollar keys, absent
///   `schemaVersion` / `createdAt`).
///
/// NOTE on the two ids: the JSON envelope's `app` key is `'still_life'`
/// (shipped wire value for backward compatibility), while the vault/config
/// appId is `'stilllife'`.
class StillLifeBackupSerializer
    implements BackupSerializer, PreviewableBackupSerializer {
  final AppDatabase _db;
  final CrdtManager? _crdtManager;
  final DatabaseSnapshotCodec _codec;

  /// The envelope's `app` value.
  static const String _wireAppId = 'still_life';

  /// Highest legacy string envelope major version this build can restore.
  static const int currentEnvelopeVersion = 1;

  /// Current int schema version:
  /// - v1: legacy dollar-unit backup metadata.
  /// - v2: typed integer-cent backup metadata with `syncHlc` watermark and
  ///       explicit `deletedWithItemAt` cascade markers.
  static const int currentSchemaVersion = 2;

  StillLifeBackupSerializer({
    required AppDatabase db,
    CrdtManager? crdtManager,
    DatabaseSnapshotCodec? snapshotCodec,
    Future<String?> Function()? photoRootResolver,
  }) : _db = db,
       _crdtManager = crdtManager,
       _codec =
           snapshotCodec ??
           DatabaseSnapshotCodec(db, photoRootResolver: photoRootResolver);

  @override
  Future<Uint8List> dumpAll() async {
    final now = DateTime.now();
    final data = await _codec.exportTypedData(includeMediaHashes: false);
    final storedHlc = await _db.getSyncMetadata('sync_hlc');
    final syncHlc =
        (storedHlc != null && storedHlc.isNotEmpty)
            ? storedHlc
            : (await _db.maxStoredRowHlc())?.toString();

    final envelope = <String, dynamic>{
      'version': '1.0',
      'app': _wireAppId,
      'exportedAt': now.toIso8601String(),
      'createdAt': now.toUtc().toIso8601String(),
      'schemaVersion': currentSchemaVersion,
      if (syncHlc != null && syncHlc.isNotEmpty) 'syncHlc': syncHlc,
      'data': data,
      'photosIncluded': false,
    };
    return Uint8List.fromList(utf8.encode(const JsonEncoder().convert(envelope)));
  }

  /// Dry-run parse behind preview-before-restore and export verification:
  /// validates with the exact gate [restoreAll] applies, then describes
  /// without writing.
  @override
  Future<BackupManifest> describeBackup(Uint8List plaintext) async {
    _requireStillLifeEnvelope(plaintext);
    return BackupEnvelope.describe(plaintext);
  }

  /// Point-in-time wipe-and-replace restore for a bare `.ohbk` metadata backup.
  ///
  /// Clears all user tables in reverse-FK order so post-backup items do not
  /// survive restore, inserts the backup's records verbatim, preserves local
  /// photo/receipt BLOBs only for matching IDs present in the backup, and
  /// advances the sync HLC floor so future edits never regress.
  @override
  Future<void> restoreAll(Uint8List plaintext) async {
    final envelope = _requireStillLifeEnvelope(plaintext);
    final data = envelope['data'] as Map<String, dynamic>? ?? const {};
    final restoredHlc = envelope['syncHlc'] as String?;

    try {
      await _codec.wipeAndReplaceSnapshot(
        data,
        preserveMatchingMediaBlobs: true,
        restoredHlc: restoredHlc,
      );
    } on Object catch (e) {
      throw BackupFormatException('Restore failed: $e');
    }
    await _crdtManager?.syncFloorFromDatabase(restoredHlc: restoredHlc);
  }

  /// Validates and restores a decrypted metadata payload directly inside an
  /// active database transaction (used by `PhotoBackupContainer` for atomic
  /// `.ohbkz` full-snapshot restore with `preserveMatchingMediaBlobs: false`).
  ///
  /// Returns the envelope's optional `syncHlc` watermark so the caller can
  /// refresh in-memory [CrdtManager] state after the outer transaction commits.
  static Future<String?> restorePayloadInTransaction(
    AppDatabase db,
    Uint8List plaintext, {
    required bool preserveMatchingMediaBlobs,
    Future<String?> Function()? photoRootResolver,
  }) async {
    final envelope = _requireStillLifeEnvelope(plaintext);
    final data = envelope['data'] as Map<String, dynamic>? ?? const {};
    final restoredHlc = envelope['syncHlc'] as String?;

    try {
      await DatabaseSnapshotCodec(
        db,
        photoRootResolver: photoRootResolver,
      ).wipeAndReplaceSnapshot(
        data,
        preserveMatchingMediaBlobs: preserveMatchingMediaBlobs,
        restoredHlc: restoredHlc,
      );
    } on Object catch (e) {
      throw BackupFormatException('Restore failed: $e');
    }
    return restoredHlc;
  }

  /// Shared validation gate used by [describeBackup], [restoreAll], and
  /// [restorePayloadInTransaction] so preview and restore can never drift.
  static Map<String, dynamic> _requireStillLifeEnvelope(Uint8List plaintext) {
    final Map<String, dynamic> envelope;
    try {
      final decoded = json.decode(utf8.decode(plaintext));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Root JSON value must be an object');
      }
      envelope = decoded;
    } on FormatException catch (e) {
      throw BackupFormatException(
        'Backup payload is not valid JSON: ${e.message}',
      );
    }

    if (envelope['app'] != _wireAppId) {
      throw BackupFormatException('Not a Still Life backup.');
    }
    final major = _majorVersion(envelope['version']);
    if (major > currentEnvelopeVersion) {
      throw BackupSchemaException(major, currentEnvelopeVersion);
    }

    if (envelope.containsKey('schemaVersion')) {
      BackupEnvelope.unwrap(
        plaintext,
        expectedAppId: _wireAppId,
        currentSchemaVersion: currentSchemaVersion,
      );
    }
    return envelope;
  }

  static int _majorVersion(Object? version) {
    if (version is! String) return 0;
    final dot = version.indexOf('.');
    final head = dot >= 0 ? version.substring(0, dot) : version;
    return int.tryParse(head) ?? 0;
  }
}
