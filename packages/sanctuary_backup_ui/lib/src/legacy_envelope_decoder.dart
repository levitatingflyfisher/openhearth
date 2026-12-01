import 'backup_envelope.dart';
import 'backup_serializer.dart';

/// Isolated read-only adapter for pre-standardization v1 backup envelopes.
///
/// Earlier fleet apps shipped four hand-rolled JSON layouts before
/// [BackupEnvelope.wrap] standardized `{app, schemaVersion, createdAt, payload}`:
///   1. `{app, schemaVersion, payload}` without `createdAt`
///   2. `{app, schemaVersion, exportedAt, tables}` (Lullaby, Lilt, Furrow, Glass)
///   3. `{app, schemaVersion, createdAt, data}` (StillLife)
///   4. Flat domain keys at the JSON root with `generatedAt` (Bulwark, Reckon)
///   5. Lullaby pre-app-key envelopes omitting `app`
///
/// New exports NEVER emit these layouts. Isolating them here keeps
/// [BackupEnvelope] focused on the canonical v2 schema while preserving
/// backwards-compatible restore of historical user backups.
abstract final class LegacyEnvelopeDecoder {
  /// Returns true when [decoded] matches the canonical v2 envelope shape
  /// emitted by [BackupEnvelope.wrap].
  static bool isCanonicalEnvelope(Map<String, dynamic> decoded) =>
      decoded['app'] is String &&
      decoded['schemaVersion'] is int &&
      decoded['payload'] is Map<String, dynamic>;

  /// Unwraps a legacy v1 envelope map into [UnwrappedBackup].
  static UnwrappedBackup unwrapLegacy(
    Map<String, dynamic> decoded, {
    required String expectedAppId,
    required int currentSchemaVersion,
    required bool requireAppKey,
  }) {
    final app = decoded['app'];
    final appAcceptable = app is String
        ? app == expectedAppId
        : (app == null && !requireAppKey);
    if (!appAcceptable) {
      throw FormatException(
        "Not a backup for this app (app='${app ?? 'missing'}')",
      );
    }

    final version = decoded['schemaVersion'];
    if (version is! int) {
      throw const FormatException('Missing schemaVersion in backup envelope');
    }
    if (version > currentSchemaVersion) {
      throw BackupSchemaException(version, currentSchemaVersion);
    }

    final payload = decoded['payload'];
    return UnwrappedBackup(
      schemaVersion: version,
      createdAt: parseTimestamp(decoded),
      payload: payload is Map<String, dynamic> ? payload : decoded,
    );
  }

  /// Extracts per-table row counts from either canonical or legacy envelope
  /// layouts for preview-before-restore.
  static Map<String, int> extractTableCounts(Map<String, dynamic> decoded) {
    final counts = <String, int>{};
    void countLists(Object? node) {
      if (node is Map<String, dynamic>) {
        for (final entry in node.entries) {
          final value = entry.value;
          if (value is List) counts[entry.key] = value.length;
        }
      }
    }

    if (decoded['payload'] is Map<String, dynamic>) {
      countLists(decoded['payload']);
      return counts;
    }

    // Legacy v1 containers: top-level `tables` or `data`.
    countLists(decoded['tables']);
    countLists(decoded['data']);

    // Legacy v1 flat root layout (rows directly beside metadata).
    if (decoded['tables'] == null && decoded['data'] == null) {
      countLists(decoded);
    }
    return counts;
  }

  /// Parses the creation timestamp across canonical (`createdAt`) and legacy
  /// (`exportedAt`, `generatedAt`) spellings.
  static DateTime? parseTimestamp(Map<String, dynamic> decoded) =>
      _parseIsoUtc(decoded['createdAt']) ??
      _parseIsoUtc(decoded['exportedAt']) ??
      _parseIsoUtc(decoded['generatedAt']);

  static DateTime? _parseIsoUtc(Object? raw) {
    if (raw is! String) return null;
    final parsed = DateTime.tryParse(raw);
    return parsed?.toUtc();
  }
}
