import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../../../services/database/database.dart';

/// Serializes Lilt's user data to/from a JSON [Uint8List] for encrypted
/// backup via sanctuary_backup_ui.
///
/// Implements [BackupSerializer] and [PreviewableBackupSerializer] directly
/// over [AppDatabase].
///
/// **Scope: user data only, never the bundled name catalog.** The bundled name
/// catalog ships as a read-only asset (`assets/data/names.json`) loaded into
/// memory on startup. SQLite holds only user-authored [CustomNames],
/// [RankingRounds], [Sessions], [EloMatchRows], and [ShortlistEntries].
/// [ShortlistEntries.nameId] has no hard FK into [CustomNames], so restoring
/// backups referencing bundled or retired catalog IDs succeeds cleanly even
/// before the bundled catalog is loaded.
class LiltBackupSerializer
    implements BackupSerializer, PreviewableBackupSerializer {
  static const _appId = 'lilt';

  final AppDatabase _db;

  const LiltBackupSerializer(this._db);

  /// Reads custom names, ranking rounds, sessions, match history, and
  /// shortlist entries and returns the JSON payload as bytes.
  @override
  Future<Uint8List> dumpAll() async {
    final allCustomNames = await _db.select(_db.customNames).get();
    final allRounds = await _db.select(_db.rankingRounds).get();
    final allSessions = await _db.select(_db.sessions).get();
    // Ranking is a sequential Elo replay from this history, and restore
    // re-inserts with fresh autoincrement ids: ordering by id makes the dump
    // order match getMatchesForSession's `ORDER BY id ASC` explicitly.
    final allMatches = await (_db.select(_db.eloMatchRows)
          ..orderBy([(t) => OrderingTerm.asc(t.id)]))
        .get();
    final allShortlist = await _db.select(_db.shortlistEntries).get();

    final stamp = DateTime.now().toUtc().toIso8601String();
    final payload = <String, dynamic>{
      'app': _appId,
      'schemaVersion': _db.schemaVersion,
      'exportedAt': stamp,
      'createdAt': stamp,
      'tables': {
        'customNames': allCustomNames.map((r) => r.toJson()).toList(),
        'rankingRounds': allRounds.map((r) => r.toJson()).toList(),
        'sessions': allSessions.map((r) => r.toJson()).toList(),
        'eloMatchRows': allMatches.map((r) => r.toJson()).toList(),
        'shortlistEntries': allShortlist.map((r) => r.toJson()).toList(),
      },
    };

    return Uint8List.fromList(utf8.encode(jsonEncode(payload)));
  }

  /// Dry-run parse behind preview-before-restore and export verify-by-read:
  /// validates identically to [restoreAll] (wrong app, future schema, missing
  /// tables) and reports row counts without writing.
  @override
  Future<BackupManifest> describeBackup(Uint8List plaintext) async {
    _requireTables(_unwrap(plaintext).payload);
    return BackupEnvelope.describe(plaintext);
  }

  static Map<String, dynamic> _requireTables(Map<String, Object?> payload) {
    final tables = payload['tables'];
    if (tables is! Map<String, dynamic>) {
      throw const FormatException('Missing tables in backup payload');
    }
    return tables;
  }

  UnwrappedBackup _unwrap(Uint8List data) => BackupEnvelope.unwrap(
        data,
        expectedAppId: _appId,
        currentSchemaVersion: _db.schemaVersion,
      );

  /// Restores custom names, ranking rounds, sessions, match history, and
  /// shortlist entries from a JSON [Uint8List] previously created by [dumpAll]
  /// (or a legacy v1/v2/v3 backup).
  ///
  /// Destructive: existing user tables are wiped inside one transaction before
  /// inserting. The read-only bundled catalog is never touched.
  @override
  Future<void> restoreAll(Uint8List data) async {
    final tables = _requireTables(_unwrap(data).payload);

    await _db.transaction(() async {
      // Wipe in reverse FK order.
      await _db.delete(_db.eloMatchRows).go();
      await _db.delete(_db.shortlistEntries).go();
      await _db.delete(_db.sessions).go();
      await _db.delete(_db.rankingRounds).go();
      await _db.delete(_db.customNames).go();

      // Custom names: accept both v4 `customNames` and legacy `nameEntries`.
      final rawNames = tables.containsKey('customNames')
          ? _jsonList(tables, 'customNames')
          : _jsonList(tables, 'nameEntries')
              .where((r) => r['isCustom'] as bool? ?? true)
              .toList();
      for (final row in rawNames) {
        await _db.into(_db.customNames).insert(
              CustomNamesCompanion.insert(
                id: row['id'] as String,
                display: row['display'] as String,
                gender: row['gender'] as String,
                variants: row['variants'] as String,
              ),
            );
      }

      // Rounds and sessions: native v4 format or legacy v1/v2/v3 synthesis.
      if (tables.containsKey('rankingRounds')) {
        for (final row in _jsonList(tables, 'rankingRounds')) {
          await _db.into(_db.rankingRounds).insert(
                RankingRoundsCompanion.insert(
                  id: row['id'] as String,
                  poolIds: row['poolIds'] as String,
                  genderFilter: row['genderFilter'] as String,
                  poolSize: row['poolSize'] as int,
                  resultsLocked: Value(row['resultsLocked'] as bool? ?? true),
                  createdAt: _dateTime(row['createdAt']),
                  deletedAt: Value(_dateTimeOrNull(row['deletedAt'])),
                ),
              );
        }

        for (final row in _jsonList(tables, 'sessions')) {
          await _db.into(_db.sessions).insert(
                SessionsCompanion.insert(
                  id: row['id'] as String,
                  roundId: row['roundId'] as String,
                  participantLabel: Value(row['participantLabel'] as String?),
                  isComplete: Value(row['isComplete'] as bool? ?? false),
                  createdAt: _dateTime(row['createdAt']),
                  completedAt: Value(_dateTimeOrNull(row['completedAt'])),
                ),
              );
        }
      } else {
        await _restoreLegacySessions(tables);
      }

      for (final row in _jsonList(tables, 'eloMatchRows')) {
        await _db.into(_db.eloMatchRows).insert(
              EloMatchRowsCompanion.insert(
                sessionId: row['sessionId'] as String,
                nameIdA: row['nameIdA'] as String,
                nameIdB: row['nameIdB'] as String,
                outcome: row['outcome'] as String,
                matchedAt: _dateTime(row['matchedAt']),
              ),
            );
      }

      for (final row in _jsonList(tables, 'shortlistEntries')) {
        await _db.into(_db.shortlistEntries).insert(
              ShortlistEntriesCompanion.insert(
                id: row['id'] as String,
                nameId: row['nameId'] as String,
                note: Value(row['note'] as String?),
                addedAt: _dateTime(row['addedAt']),
              ),
            );
      }
    });
  }

  /// Synthesizes [RankingRounds] rows when restoring a legacy v1/v2/v3 backup
  /// whose `sessions` rows carried `poolIds`, `partnerSessionId`, and
  /// `deletedAt` directly.
  Future<void> _restoreLegacySessions(Map<String, dynamic> tables) async {
    final legacySessions = _jsonList(tables, 'sessions');
    final byId = {
      for (final r in legacySessions) r['id'] as String: r,
    };
    final sessionToRoundId = <String, String>{};

    for (final row in legacySessions) {
      final id = row['id'] as String;
      if (sessionToRoundId.containsKey(id)) continue;

      final partnerId = row['partnerSessionId'] as String?;
      Map<String, dynamic>? partner;
      var asymmetricUnlock = false;

      if (partnerId != null &&
          partnerId != id &&
          byId.containsKey(partnerId) &&
          !sessionToRoundId.containsKey(partnerId)) {
        partner = byId[partnerId];
        final backPtr = partner!['partnerSessionId'] as String?;
        if (backPtr != id) {
          asymmetricUnlock = true;
        }
      } else if (partnerId == null) {
        for (final candidate in legacySessions) {
          final cid = candidate['id'] as String;
          if (cid == id || sessionToRoundId.containsKey(cid)) continue;
          final candidatePartner = candidate['partnerSessionId'] as String?;
          if (candidatePartner == id) {
            partner = candidate;
            asymmetricUnlock = true;
            break;
          }
        }
      }

      final roundId = 'round-$id';
      sessionToRoundId[id] = roundId;

      var resultsLocked = row['resultsLocked'] as bool? ?? true;
      var createdAt = _dateTime(row['createdAt']);
      var deletedAt = _dateTimeOrNull(row['deletedAt']);

      if (partner != null) {
        final pid = partner['id'] as String;
        sessionToRoundId[pid] = roundId;
        final partnerLocked = partner['resultsLocked'] as bool? ?? true;
        final partnerCreatedAt = _dateTime(partner['createdAt']);
        final partnerDeletedAt = _dateTimeOrNull(partner['deletedAt']);
        resultsLocked = !asymmetricUnlock && resultsLocked && partnerLocked;
        if (partnerCreatedAt.isBefore(createdAt)) {
          createdAt = partnerCreatedAt;
        }
        deletedAt ??= partnerDeletedAt;
      }

      await _db.into(_db.rankingRounds).insert(
            RankingRoundsCompanion.insert(
              id: roundId,
              poolIds: row['poolIds'] as String,
              genderFilter: row['genderFilter'] as String,
              poolSize: row['poolSize'] as int,
              resultsLocked: Value(resultsLocked),
              createdAt: createdAt,
              deletedAt: Value(deletedAt),
            ),
          );
    }

    for (final row in legacySessions) {
      final id = row['id'] as String;
      await _db.into(_db.sessions).insert(
            SessionsCompanion.insert(
              id: id,
              roundId: sessionToRoundId[id]!,
              participantLabel: Value(row['participantLabel'] as String?),
              isComplete: Value(row['isComplete'] as bool? ?? false),
              createdAt: _dateTime(row['createdAt']),
              completedAt: Value(_dateTimeOrNull(row['completedAt'])),
            ),
          );
    }
  }

  List<Map<String, dynamic>> _jsonList(
    Map<String, dynamic> tables,
    String key,
  ) {
    final list = tables[key] as List<dynamic>?;
    if (list == null) return const [];
    return list.cast<Map<String, dynamic>>();
  }

  /// Drift's default serializer encodes DateTime as Unix milliseconds (int).
  DateTime _dateTime(dynamic value) {
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    if (value is String) return DateTime.parse(value);
    throw FormatException('Cannot parse DateTime from: $value');
  }

  DateTime? _dateTimeOrNull(dynamic value) {
    if (value == null) return null;
    return _dateTime(value);
  }
}
