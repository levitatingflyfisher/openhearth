import 'package:drift/drift.dart';

import 'tables.dart';
import 'daos/names_dao.dart';
import 'daos/session_dao.dart';
import 'daos/elo_matches_dao.dart';
import 'daos/shortlist_dao.dart';
import 'connection/connection.dart';

export 'tables.dart';

part 'database.g.dart';

@DriftDatabase(
  tables: [
    CustomNames,
    RankingRounds,
    Sessions,
    EloMatchRows,
    ShortlistEntries,
  ],
  daos: [NamesDao, SessionDao, EloMatchesDao, ShortlistDao],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase() : super(openConnection());

  /// Constructor for in-memory test databases.
  /// Uses [closeStreamsSynchronously] so Drift's stream teardown never leaves
  /// a pending zero-duration timer inside Flutter widget tests.
  AppDatabase.forTesting(QueryExecutor e)
      : super(DatabaseConnection(e, closeStreamsSynchronously: true));

  @override
  int get schemaVersion => 4;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async => m.createAll(),
        // SQLite enforces the declared links (sessions -> ranking_rounds
        // ON DELETE CASCADE, matches -> sessions ON DELETE CASCADE) only when
        // asked, per connection.
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
        },
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            await customStatement(
              'ALTER TABLE sessions ADD COLUMN partner_session_id TEXT',
            );
          }
          if (from < 3) {
            await customStatement(
              'ALTER TABLE sessions ADD COLUMN deleted_at INTEGER',
            );
          }
          if (from < 4) {
            await _migrateToV4(m);
          }
        },
      );

  /// v4 structural migration:
  /// 1. Separates user-authored custom names into [CustomNames] and drops the
  ///    bundled-catalog-mixed `name_entries` table.
  /// 2. Rebuilds `shortlist_entries` without the old FK into `name_entries` so
  ///    bundled and retired catalog IDs resolve cleanly.
  /// 3. Introduces first-class [RankingRounds] owning shared pool, lock, and
  ///    soft-delete fields, with [Sessions] referencing `round_id`
  ///    (`ON DELETE CASCADE`) and [EloMatchRows] referencing `sessions.id`
  ///    (`ON DELETE CASCADE`).
  Future<void> _migrateToV4(Migrator m) async {
    // 1. Custom names table, preserving only is_custom = 1 rows.
    await m.createTable(customNames);
    await customStatement(
      'INSERT OR IGNORE INTO custom_names (id, display, gender, variants) '
      'SELECT id, display, gender, variants FROM name_entries '
      'WHERE is_custom = 1',
    );

    // 2. Rebuild shortlist_entries without hard FK into name_entries.
    await customStatement(
      'ALTER TABLE shortlist_entries RENAME TO _shortlist_entries_v3',
    );
    await m.createTable(shortlistEntries);
    await customStatement(
      'INSERT INTO shortlist_entries (id, name_id, note, added_at) '
      'SELECT id, name_id, note, added_at FROM _shortlist_entries_v3',
    );
    await customStatement('DROP TABLE _shortlist_entries_v3');
    await customStatement('DROP TABLE name_entries');

    // 3. Read legacy sessions before rebuilding sessions and elo_match_rows.
    final oldSessions = await customSelect(
      'SELECT id, participant_label, pool_ids, gender_filter, pool_size, '
      'is_complete, results_locked, created_at, completed_at, '
      'partner_session_id, deleted_at '
      'FROM sessions ORDER BY created_at ASC, id ASC',
    ).get();

    final byId = {
      for (final row in oldSessions) row.read<String>('id'): row,
    };

    // Group linked partners into shared RankingRounds.
    // Note: old endPairing() cleared partner_session_id on one side only, so
    // an asymmetric pointer (B -> A while A -> null) means both belong to the
    // same round with results_locked = 0.
    final sessionToRoundId = <String, String>{};
    final roundRows = <RankingRoundsCompanion>[];

    for (final row in oldSessions) {
      final id = row.read<String>('id');
      if (sessionToRoundId.containsKey(id)) continue;

      final partnerId = row.readNullable<String>('partner_session_id');
      QueryRow? partner;
      var asymmetricUnlock = false;

      if (partnerId != null &&
          partnerId != id &&
          byId.containsKey(partnerId) &&
          !sessionToRoundId.containsKey(partnerId)) {
        partner = byId[partnerId];
        final backPtr = partner!.readNullable<String>('partner_session_id');
        if (backPtr != id) {
          asymmetricUnlock = true;
        }
      } else if (partnerId == null) {
        // Check if another row still points at this row (asymmetric endPairing).
        for (final candidate in oldSessions) {
          final cid = candidate.read<String>('id');
          if (cid == id || sessionToRoundId.containsKey(cid)) continue;
          if (candidate.readNullable<String>('partner_session_id') == id) {
            partner = candidate;
            asymmetricUnlock = true;
            break;
          }
        }
      }

      final roundId = 'round-$id';
      sessionToRoundId[id] = roundId;

      final rowLocked = row.read<int>('results_locked') != 0;
      final rowCreatedSec = row.read<int>('created_at');
      final rowDeletedSec = row.readNullable<int>('deleted_at');

      var resultsLocked = rowLocked;
      var createdSec = rowCreatedSec;
      var deletedSec = rowDeletedSec;

      if (partner != null) {
        final pid = partner.read<String>('id');
        sessionToRoundId[pid] = roundId;
        final partnerLocked = partner.read<int>('results_locked') != 0;
        final partnerCreatedSec = partner.read<int>('created_at');
        final partnerDeletedSec = partner.readNullable<int>('deleted_at');
        resultsLocked = !asymmetricUnlock && rowLocked && partnerLocked;
        if (partnerCreatedSec < createdSec) {
          createdSec = partnerCreatedSec;
        }
        deletedSec ??= partnerDeletedSec;
      }

      roundRows.add(RankingRoundsCompanion.insert(
        id: roundId,
        poolIds: row.read<String>('pool_ids'),
        genderFilter: row.read<String>('gender_filter'),
        poolSize: row.read<int>('pool_size'),
        resultsLocked: Value(resultsLocked),
        createdAt: DateTime.fromMillisecondsSinceEpoch(createdSec * 1000),
        deletedAt: Value(
          deletedSec == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(deletedSec * 1000),
        ),
      ));
    }

    // Rename both elo_match_rows and sessions before recreating so SQLite 3.26+
    // FK-rewriting on RENAME never leaves elo_match_rows pointing at a temp
    // table name.
    await customStatement(
      'ALTER TABLE elo_match_rows RENAME TO _elo_match_rows_v3',
    );
    await customStatement(
      'ALTER TABLE sessions RENAME TO _sessions_v3',
    );

    await m.createTable(rankingRounds);
    await m.createTable(sessions);
    await m.createTable(eloMatchRows);

    for (final round in roundRows) {
      await into(rankingRounds).insert(round);
    }

    for (final row in oldSessions) {
      final id = row.read<String>('id');
      final createdSec = row.read<int>('created_at');
      final completedSec = row.readNullable<int>('completed_at');
      await into(sessions).insert(SessionsCompanion.insert(
        id: id,
        roundId: sessionToRoundId[id]!,
        participantLabel: Value(row.readNullable<String>('participant_label')),
        isComplete: Value(row.read<int>('is_complete') != 0),
        createdAt: DateTime.fromMillisecondsSinceEpoch(createdSec * 1000),
        completedAt: Value(
          completedSec == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(completedSec * 1000),
        ),
      ));
    }

    await customStatement(
      'INSERT INTO elo_match_rows '
      '(id, session_id, name_id_a, name_id_b, outcome, matched_at) '
      'SELECT id, session_id, name_id_a, name_id_b, outcome, matched_at '
      'FROM _elo_match_rows_v3',
    );

    await customStatement('DROP TABLE _elo_match_rows_v3');
    await customStatement('DROP TABLE _sessions_v3');
  }
}
