import 'package:drift/drift.dart';

import '../../features/ranking/data/members_dao.dart';
import '../../features/ranking/data/rounds_dao.dart';
import '../../features/ranking/data/sessions_dao.dart';
import '../../features/ranking/data/matches_dao.dart';
import '../../features/reveal/data/charters_dao.dart';
import '../../features/solo/data/discovered_throughlines_dao.dart';
import '../../features/solo/data/read_progress_dao.dart';
import '../../features/solo/data/spot_progress_dao.dart';

import 'connection/connection.dart';
import 'curriculum.dart';

export 'curriculum.dart';
export '../../features/ranking/data/members_dao.dart';
export '../../features/ranking/data/rounds_dao.dart';
export '../../features/ranking/data/sessions_dao.dart';
export '../../features/ranking/data/matches_dao.dart';
export '../../features/reveal/data/charters_dao.dart';
export '../../features/solo/data/discovered_throughlines_dao.dart';
export '../../features/solo/data/read_progress_dao.dart';
export '../../features/solo/data/spot_progress_dao.dart';

part 'database.g.dart';

// ── Tables ──────────────────────────────────────────────────────────────────

@DataClassName('MemberRow')
class Members extends Table {
  TextColumn get id => text()();
  TextColumn get label => text()();
  IntColumn get color => integer()();
  DateTimeColumn get createdAt => dateTime()();

  /// Set when the member is removed; the row is kept so they can be restored
  /// from "Recently removed" (fleet ruling: Undo never expires). Null = active.
  DateTimeColumn get deletedAt => dateTime().nullable()();
  @override
  Set<Column> get primaryKey => {id};
}

class Rounds extends Table {
  TextColumn get id => text()();
  IntColumn get deckVersion => integer()();
  TextColumn get curriculum =>
      text().withDefault(const Constant(kCurriculumHouseholdCanon))();
  DateTimeColumn get createdAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

class RankingSessions extends Table {
  TextColumn get id => text()();
  TextColumn get roundId =>
      text().references(Rounds, #id, onDelete: KeyAction.cascade)();
  TextColumn get memberId => text()();
  TextColumn get domain => text()();
  BoolColumn get isComplete =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get resultsLocked =>
      boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('RankingMatch')
@TableIndex(name: 'idx_matches_session_seq', columns: {#sessionId, #sequence})
class RankingMatches extends Table {
  TextColumn get id => text()();
  TextColumn get sessionId =>
      text().references(RankingSessions, #id, onDelete: KeyAction.cascade)();
  TextColumn get idA => text()();
  TextColumn get idB => text()();
  TextColumn get outcome => text()();
  IntColumn get sequence => integer().withDefault(const Constant(0))();
  DateTimeColumn get decidedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

class Charters extends Table {
  TextColumn get id => text()();
  TextColumn get roundId =>
      text().references(Rounds, #id, onDelete: KeyAction.cascade)();
  TextColumn get curriculum =>
      text().withDefault(const Constant(kCurriculumHouseholdCanon))();
  TextColumn get houseName =>
      text().withDefault(const Constant(''))();
  TextColumn get motto =>
      text().withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime()();
  TextColumn get spineItemIds => text()();
  TextColumn get throughlines => text()();
  TextColumn get contestedItemIds => text()();
  TextColumn get bodyOverrides =>
      text().withDefault(const Constant('{}'))();
  @override
  Set<Column> get primaryKey => {id};
}

class SpotProgress extends Table {
  TextColumn get memberId => text()();
  TextColumn get curriculum =>
      text().withDefault(const Constant(kCurriculumHouseholdCanon))();
  TextColumn get questionId => text()();
  IntColumn get seenCount =>
      integer().withDefault(const Constant(0))();
  IntColumn get correctCount =>
      integer().withDefault(const Constant(0))();
  @override
  Set<Column> get primaryKey => {memberId, curriculum, questionId};
}

class ReadProgress extends Table {
  TextColumn get memberId => text()();
  TextColumn get curriculum =>
      text().withDefault(const Constant(kCurriculumHouseholdCanon))();
  TextColumn get itemId => text()();
  BoolColumn get knewIt => boolean()();
  @override
  Set<Column> get primaryKey => {memberId, curriculum, itemId};
}

class DiscoveredThroughlines extends Table {
  TextColumn get memberId => text()();
  TextColumn get throughlineId => text()();
  DateTimeColumn get firstSeenAt => dateTime()();
  @override
  Set<Column> get primaryKey => {memberId, throughlineId};
}

// ── Database ─────────────────────────────────────────────────────────────────

@DriftDatabase(
  tables: [
    Members,
    Rounds,
    RankingSessions,
    RankingMatches,
    Charters,
    SpotProgress,
    ReadProgress,
    DiscoveredThroughlines,
  ],
  daos: [MembersDao, RoundsDao, SessionsDao, MatchesDao, ChartersDao,
         ReadProgressDao, SpotProgressDao, DiscoveredThroughlinesDao],
)
class MantleDatabase extends _$MantleDatabase {
  /// Production constructor: opens the real on-disk database automatically.
  MantleDatabase() : super(openMantleConnection());

  /// In-memory constructor for tests.
  MantleDatabase.forTesting(super.e);

  @override
  int get schemaVersion => 3;

  Future<bool> _tableExists(String name) async {
    final rows = await customSelect(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      variables: [Variable.withString(name)],
    ).get();
    return rows.isNotEmpty;
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
        },
        onCreate: (m) async => m.createAll(),
        onUpgrade: (m, from, to) async {
          // v2: members are soft-deleted.
          if (from < 2) {
            if (await _tableExists('members')) {
              await m.addColumn(members, members.deletedAt);
            } else {
              await m.createTable(members);
            }
          }
          // v3: explicit curriculum discriminators on rounds/charters/progress,
          // monotonic sequence column on ranking_matches, and FK cascades.
          if (from < 3) {
            if (await _tableExists('rounds')) {
              await m.addColumn(rounds, rounds.curriculum);
              if (await _tableExists('ranking_sessions')) {
                await customStatement('''
                  UPDATE rounds
                  SET curriculum = '$kCurriculumMenswearTutor'
                  WHERE id IN (
                    SELECT DISTINCT round_id
                    FROM ranking_sessions
                    WHERE domain = 'menswear'
                  )
                ''');
              }
            } else {
              await m.createTable(rounds);
            }

            if (await _tableExists('ranking_sessions')) {
              await customStatement(
                  'ALTER TABLE ranking_sessions RENAME TO ranking_sessions_old');
              await m.createTable(rankingSessions);
              await customStatement('''
                INSERT INTO ranking_sessions
                  (id, round_id, member_id, domain, is_complete, results_locked, created_at)
                SELECT id, round_id, member_id, domain, is_complete, results_locked, created_at
                FROM ranking_sessions_old
                WHERE round_id IN (SELECT id FROM rounds)
              ''');
              await customStatement('DROP TABLE ranking_sessions_old');
            } else {
              await m.createTable(rankingSessions);
            }

            if (await _tableExists('ranking_matches')) {
              await customStatement('DROP INDEX IF EXISTS idx_matches_session');
              await customStatement(
                  'ALTER TABLE ranking_matches RENAME TO ranking_matches_old');
              await m.createTable(rankingMatches);
              await customStatement('''
                INSERT INTO ranking_matches
                  (id, session_id, id_a, id_b, outcome, sequence, decided_at)
                SELECT
                  id,
                  session_id,
                  id_a,
                  id_b,
                  outcome,
                  ROW_NUMBER() OVER (
                    PARTITION BY session_id
                    ORDER BY decided_at ASC, rowid ASC
                  ),
                  decided_at
                FROM ranking_matches_old
                WHERE session_id IN (SELECT id FROM ranking_sessions)
              ''');
              await customStatement('DROP TABLE ranking_matches_old');
              await m.createIndex(idxMatchesSessionSeq);
            } else {
              await m.createTable(rankingMatches);
              await m.createIndex(idxMatchesSessionSeq);
            }

            if (await _tableExists('charters')) {
              await customStatement(
                  'ALTER TABLE charters RENAME TO charters_old');
              await m.createTable(charters);
              await customStatement('''
                INSERT INTO charters
                  (id, round_id, curriculum, house_name, motto, created_at,
                   spine_item_ids, throughlines, contested_item_ids, body_overrides)
                SELECT
                  c.id,
                  c.round_id,
                  COALESCE(r.curriculum, '$kCurriculumHouseholdCanon'),
                  c.house_name,
                  c.motto,
                  c.created_at,
                  c.spine_item_ids,
                  c.throughlines,
                  c.contested_item_ids,
                  c.body_overrides
                FROM charters_old c
                INNER JOIN rounds r ON r.id = c.round_id
              ''');
              await customStatement('DROP TABLE charters_old');
            } else {
              await m.createTable(charters);
            }

            if (await _tableExists('spot_progress')) {
              await customStatement(
                  'ALTER TABLE spot_progress RENAME TO spot_progress_old');
              await m.createTable(spotProgress);
              await customStatement('''
                INSERT INTO spot_progress
                  (member_id, curriculum, question_id, seen_count, correct_count)
                SELECT
                  member_id,
                  CASE
                    WHEN question_id LIKE 'ms-spot-%'
                      THEN '$kCurriculumMenswearTutor'
                    ELSE '$kCurriculumHouseholdCanon'
                  END,
                  question_id,
                  seen_count,
                  correct_count
                FROM spot_progress_old
              ''');
              await customStatement('DROP TABLE spot_progress_old');
            } else {
              await m.createTable(spotProgress);
            }

            if (await _tableExists('read_progress')) {
              await customStatement(
                  'ALTER TABLE read_progress RENAME TO read_progress_old');
              await m.createTable(readProgress);
              await customStatement('''
                INSERT INTO read_progress
                  (member_id, curriculum, item_id, knew_it)
                SELECT
                  member_id,
                  '$kCurriculumHouseholdCanon',
                  item_id,
                  knew_it
                FROM read_progress_old
              ''');
              await customStatement('DROP TABLE read_progress_old');
            } else {
              await m.createTable(readProgress);
            }

            if (!await _tableExists('discovered_throughlines')) {
              await m.createTable(discoveredThroughlines);
            }
          }
        },
      );
}
