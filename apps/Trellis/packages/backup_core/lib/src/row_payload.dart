import 'dart:convert';
import 'dart:typed_data';

import 'espalier_backup.dart';
import 'trellis_import.dart' show trellisAppDomain;

/// The tables of one backup payload: table name -> ordered row maps.
///
/// DB-agnostic on purpose: the storage adapter (Drift native or drift-wasm)
/// decides how rows become SQL; this package never sees a database.
typedef RowTables = Map<String, List<Map<String, Object?>>>;

/// Legacy v1 11-table set kept for donor importer compatibility.
const List<String> espalierBackupTables = [
  'profiles',
  'works',
  'segments',
  'layers',
  'alignments',
  'positions',
  'feeds',
  'courses',
  'cards',
  'revlog',
  'playerPositions',
];

/// Canonical v2 first-class table set of the Trellis backup payload.
///
/// Every user-owned table travels as a first-class top-level table entry
/// (no untyped riders stuffed inside parent rows). `consents` is deliberately
/// absent and rejected on both encode and decode (ADR-0003 law 6).
const List<String> trellisBackupTables = [
  'profiles',
  'works',
  'segments',
  'segmentLinks',
  'layers',
  'translationSentences',
  'alignments',
  'positions',
  'playerPositions',
  'feeds',
  'episodes',
  'versions',
  'audiobooks',
  'audiobookFiles',
  'captures',
  'wordLedger',
  'readingDays',
  'queue',
  'savedViews',
  'dailyReviewCards',
  'courses',
  'cardImages',
  'cards',
  'revlog',
  'knowledgeCaptures',
  'listeningBuckets',
  'householdPin',
];

/// The one table name that must never appear in a payload, in or out.
const String _forbiddenTable = 'consents';

/// The decoded result of [RowPayload.decode].
class DecodedPayload {
  final int schemaVersion;
  final DateTime? createdAt;

  /// Always carries every table in [trellisBackupTables]; tables absent
  /// from an older v1 file decode as empty lists.
  final RowTables tables;

  const DecodedPayload({
    required this.schemaVersion,
    required this.createdAt,
    required this.tables,
  });
}

/// Versioned JSON payload of DB-agnostic row maps inside the encrypted OHBK
/// envelope, matching the fleet-standard `{app, schemaVersion, createdAt,
/// payload}` shape of `sanctuary_backup_ui`'s `BackupEnvelope`.
abstract final class RowPayload {
  /// Bumped to v2 when all 27 user tables promoted from nested riders to
  /// first-class top-level payload tables under `app: 'trellis'`.
  static const int schemaVersion = 2;

  /// Encodes [tables] as envelope JSON in UTF-8 bytes.
  ///
  /// Tables omitted from [tables] are written as empty lists so every backup
  /// carries the full canonical shape. Throws [ArgumentError] on a
  /// `consents` table (consents never travel) or any unknown table name.
  static Uint8List encode(RowTables tables, {required DateTime createdAt}) {
    for (final name in tables.keys) {
      if (name == _forbiddenTable) {
        throw ArgumentError.value(
          name,
          'tables',
          'consents never travel; they are re-asked on the target device',
        );
      }
      if (!trellisBackupTables.contains(name)) {
        throw ArgumentError.value(name, 'tables', 'unknown backup table');
      }
    }
    final payload = <String, Object?>{
      for (final name in trellisBackupTables) name: tables[name] ?? const [],
    };
    final envelope = <String, Object?>{
      'app': trellisAppDomain,
      'schemaVersion': schemaVersion,
      'createdAt': createdAt.toUtc().toIso8601String(),
      'payload': payload,
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(envelope)));
  }

  /// Decodes and validates bytes produced by [encode] (v2 `trellis`) as well
  /// as legacy v1 `espalier` backups.
  ///
  /// Throws [FormatException] for non-JSON bytes, a payload stamped for
  /// another app, a schemaVersion newer than this build understands, a
  /// missing/malformed payload, or a payload containing a `consents` table.
  static DecodedPayload decode(Uint8List bytes) {
    final Object? root;
    try {
      root = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const FormatException('Backup payload is not valid JSON');
    }
    if (root is! Map<String, dynamic>) {
      throw const FormatException('Backup payload is not a JSON object');
    }

    final version = root['schemaVersion'];
    if (version is! int) {
      throw const FormatException('Missing schemaVersion in backup envelope');
    }
    if (version > schemaVersion) {
      throw FormatException(
          'Backup schema v$version is newer than this app understands '
          '(v$schemaVersion). Update the app, then restore');
    }

    final app = root['app'];
    final validV2 = version >= 2 && app == trellisAppDomain;
    final validLegacyV1 = version == 1 && app == legacyEspalierAppDomain;
    if (!validV2 && !validLegacyV1) {
      throw FormatException(
          "Not a backup for this app (app='${app ?? 'missing'}', v$version)");
    }

    final payload = root['payload'];
    if (payload is! Map<String, dynamic>) {
      throw const FormatException('Missing payload in backup file');
    }
    if (payload.containsKey(_forbiddenTable)) {
      throw const FormatException(
          'Backup contains a consents table; consents never travel, '
          'so it is not imported');
    }

    final tables = <String, List<Map<String, Object?>>>{};
    for (final name in trellisBackupTables) {
      final raw = payload[name];
      if (raw == null) {
        tables[name] = const [];
        continue;
      }
      if (raw is! List) {
        throw FormatException("Backup table '$name' is not a list");
      }
      tables[name] = [
        for (final row in raw)
          if (row is Map<String, dynamic>)
            row.cast<String, Object?>()
          else
            throw FormatException("Backup table '$name' holds a non-map row"),
      ];
    }

    final createdRaw = root['createdAt'];
    final created =
        createdRaw is String ? DateTime.tryParse(createdRaw)?.toUtc() : null;

    return DecodedPayload(
      schemaVersion: version,
      createdAt: created,
      tables: tables,
    );
  }
}
