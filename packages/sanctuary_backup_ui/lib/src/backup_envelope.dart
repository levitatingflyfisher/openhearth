import 'dart:convert';
import 'dart:typed_data';

import 'backup_serializer.dart';
import 'legacy_envelope_decoder.dart';

/// The decoded result of [BackupEnvelope.unwrap]: a validated backup payload
/// plus the envelope metadata needed for preview and staleness display.
class UnwrappedBackup {
  /// Schema version recorded at backup time (<= the app's current version).
  final int schemaVersion;

  /// When the backup was created, or null for pre-v2 backups that never
  /// stamped one (shown as "unknown age" in preview, never an error).
  final DateTime? createdAt;

  /// The app's own data, exactly as it passed to [BackupEnvelope.wrap].
  final Map<String, Object?> payload;

  const UnwrappedBackup({
    required this.schemaVersion,
    required this.createdAt,
    required this.payload,
  });
}

/// Lenient, read-only description of a backup payload for
/// preview-before-restore. Unlike [BackupEnvelope.unwrap] it never rejects:
/// missing fields are null so the UI can say "unknown" instead of refusing
/// to describe a legacy file.
class BackupManifest {
  final String? appId;
  final int? schemaVersion;
  final DateTime? createdAt;

  /// Row count per table, for "12 sessions, 2 profiles" preview lines.
  final Map<String, int> tableCounts;

  const BackupManifest({
    required this.appId,
    required this.schemaVersion,
    required this.createdAt,
    required this.tableCounts,
  });
}

/// The fleet-standard canonical backup envelope:
/// `{app, schemaVersion, createdAt, payload}`, JSON-encoded to UTF-8 bytes.
///
/// Legacy pre-standardization layouts (`tables`, `data`, flat root keys,
/// `exportedAt`/`generatedAt` timestamps, or omitted `app` key) are decoded
/// read-only via [LegacyEnvelopeDecoder] so the canonical format stays clean
/// while historical backups remain restorable.
abstract final class BackupEnvelope {
  /// Encodes [payload] under the canonical envelope. [createdAt] is always
  /// stored as UTC ISO-8601.
  static Uint8List wrap({
    required String appId,
    required int schemaVersion,
    required DateTime createdAt,
    required Map<String, Object?> payload,
  }) {
    final envelope = <String, Object?>{
      'app': appId,
      'schemaVersion': schemaVersion,
      'createdAt': createdAt.toUtc().toIso8601String(),
      'payload': payload,
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(envelope)));
  }

  /// Decodes and validates an envelope produced by [wrap], delegating any
  /// pre-standardization v1 layout to [LegacyEnvelopeDecoder].
  ///
  /// Throws [FormatException] for malformed JSON, a mismatched `app`, or a
  /// missing `schemaVersion`; throws [BackupSchemaException] when the
  /// backup's schema is newer than [currentSchemaVersion].
  static UnwrappedBackup unwrap(
    Uint8List plaintext, {
    required String expectedAppId,
    required int currentSchemaVersion,
    bool requireAppKey = true,
  }) {
    final decoded = _decodeJsonMap(plaintext);

    if (LegacyEnvelopeDecoder.isCanonicalEnvelope(decoded)) {
      final app = decoded['app'] as String;
      if (app != expectedAppId) {
        throw FormatException("Not a backup for this app (app='$app')");
      }
      final version = decoded['schemaVersion'] as int;
      if (version > currentSchemaVersion) {
        throw BackupSchemaException(version, currentSchemaVersion);
      }
      return UnwrappedBackup(
        schemaVersion: version,
        createdAt: LegacyEnvelopeDecoder.parseTimestamp(decoded),
        payload: decoded['payload'] as Map<String, dynamic>,
      );
    }

    return LegacyEnvelopeDecoder.unwrapLegacy(
      decoded,
      expectedAppId: expectedAppId,
      currentSchemaVersion: currentSchemaVersion,
      requireAppKey: requireAppKey,
    );
  }

  /// Lenient description for preview: reports whatever envelope metadata is
  /// present (nulls for anything missing) and per-table row counts. Only
  /// throws [FormatException] when the bytes are not a JSON object at all.
  static BackupManifest describe(Uint8List plaintext) {
    final decoded = _decodeJsonMap(plaintext);
    final app = decoded['app'];
    final version = decoded['schemaVersion'];
    return BackupManifest(
      appId: app is String ? app : null,
      schemaVersion: version is int ? version : null,
      createdAt: LegacyEnvelopeDecoder.parseTimestamp(decoded),
      tableCounts: LegacyEnvelopeDecoder.extractTableCounts(decoded),
    );
  }

  static Map<String, dynamic> _decodeJsonMap(Uint8List plaintext) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(plaintext));
    } on Object {
      throw const FormatException('Backup payload is not valid JSON');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Backup payload is not a JSON object');
    }
    return decoded;
  }
}
