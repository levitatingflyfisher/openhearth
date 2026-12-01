import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lilt/services/database/database.dart';

/// Schema migration tests across v1, v2, v3 -> v4:
/// - v4 separates user-authored custom names into `custom_names` and drops the
///   bundled-catalog-mixed `name_entries` table.
/// - v4 rebuilds `shortlist_entries` without hard FK to `name_entries`.
/// - v4 introduces first-class `ranking_rounds` owning shared pool/lock/delete
///   state, with `sessions.round_id -> ranking_rounds.id ON DELETE CASCADE` and
///   `elo_match_rows.session_id -> sessions.id ON DELETE CASCADE`.
void main() {
  test('a v1 database upgrades to v4 and keeps its sessions and matches',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory(setup: (raw) {
      raw.execute('CREATE TABLE "name_entries" ("id" TEXT NOT NULL, '
          '"display" TEXT NOT NULL, "gender" TEXT NOT NULL, '
          '"variants" TEXT NOT NULL, "is_custom" INTEGER NOT NULL DEFAULT 0 '
          'CHECK ("is_custom" IN (0, 1)), PRIMARY KEY ("id"))');
      raw.execute('CREATE TABLE "sessions" ("id" TEXT NOT NULL, '
          '"participant_label" TEXT NULL, "pool_ids" TEXT NOT NULL, '
          '"gender_filter" TEXT NOT NULL, "pool_size" INTEGER NOT NULL, '
          '"is_complete" INTEGER NOT NULL DEFAULT 0 CHECK ("is_complete" IN (0, 1)), '
          '"results_locked" INTEGER NOT NULL DEFAULT 1 CHECK ("results_locked" IN (0, 1)), '
          '"created_at" INTEGER NOT NULL, "completed_at" INTEGER NULL, '
          'PRIMARY KEY ("id"))');
      raw.execute('CREATE TABLE "elo_match_rows" ("id" INTEGER NOT NULL '
          'PRIMARY KEY AUTOINCREMENT, "session_id" TEXT NOT NULL REFERENCES '
          'sessions (id) ON DELETE CASCADE, "name_id_a" TEXT NOT NULL, '
          '"name_id_b" TEXT NOT NULL, "outcome" TEXT NOT NULL, '
          '"matched_at" INTEGER NOT NULL)');
      raw.execute('CREATE TABLE "shortlist_entries" ("id" TEXT NOT NULL, '
          '"name_id" TEXT NOT NULL REFERENCES name_entries (id), '
          '"note" TEXT NULL, "added_at" INTEGER NOT NULL, PRIMARY KEY ("id"))');
      raw.execute("INSERT INTO name_entries (id, display, gender, variants, is_custom) "
          "VALUES ('eliot-m', 'Eliot', 'm', '[]', 0)");
      raw.execute("INSERT INTO name_entries (id, display, gender, variants, is_custom) "
          "VALUES ('zephyr-m', 'Zephyr', 'm', '[]', 1)");
      raw.execute("INSERT INTO sessions (id, participant_label, pool_ids, "
          "gender_filter, pool_size, created_at) "
          "VALUES ('old', 'Partner A', '[\"eliot-m\",\"zephyr-m\"]', 'm', 2, 1000)");
      raw.execute("INSERT INTO elo_match_rows (session_id, name_id_a, name_id_b, "
          "outcome, matched_at) VALUES ('old', 'eliot-m', 'zephyr-m', 'aWins', 1001)");
      raw.execute("INSERT INTO shortlist_entries (id, name_id, note, added_at) "
          "VALUES ('sh1', 'eliot-m', 'classic', 1002)");
      raw.execute('PRAGMA user_version = 1');
    }));
    addTearDown(db.close);

    final joined = await db.sessionDao.getSession('old');
    expect(joined, isNotNull);
    expect(joined!.round.poolIds, '["eliot-m","zephyr-m"]');
    expect(joined.round.deletedAt, isNull);
    expect(joined.round.resultsLocked, isTrue);

    // Only custom names migrated into custom_names; bundled row dropped.
    final custom = await db.namesDao.getAllCustomNames();
    expect(custom.map((c) => c.id), ['zephyr-m']);

    // Shortlist and matches survived intact.
    final shortlist = await db.shortlistDao.getAll();
    expect(shortlist.single.nameId, 'eliot-m');
    expect(shortlist.single.note, 'classic');

    final matches = await db.eloMatchesDao.getMatchesForSession('old');
    expect(matches, hasLength(1));
    expect(matches.single.outcome, 'aWins');

    final fkIssues = await db.customSelect('PRAGMA foreign_key_check').get();
    expect(fkIssues, isEmpty);

    final version = await db.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.single, db.schemaVersion);
    expect(db.schemaVersion, 4);
  });

  test('a v3 couple database upgrades to v4 sharing one RankingRound and preserving cascade',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory(setup: (raw) {
      raw.execute('CREATE TABLE "name_entries" ("id" TEXT NOT NULL, '
          '"display" TEXT NOT NULL, "gender" TEXT NOT NULL, '
          '"variants" TEXT NOT NULL, "is_custom" INTEGER NOT NULL DEFAULT 0 '
          'CHECK ("is_custom" IN (0, 1)), PRIMARY KEY ("id"))');
      raw.execute('CREATE TABLE "sessions" ("id" TEXT NOT NULL, '
          '"participant_label" TEXT NULL, "pool_ids" TEXT NOT NULL, '
          '"gender_filter" TEXT NOT NULL, "pool_size" INTEGER NOT NULL, '
          '"is_complete" INTEGER NOT NULL DEFAULT 0 CHECK ("is_complete" IN (0, 1)), '
          '"results_locked" INTEGER NOT NULL DEFAULT 1 CHECK ("results_locked" IN (0, 1)), '
          '"created_at" INTEGER NOT NULL, "completed_at" INTEGER NULL, '
          '"partner_session_id" TEXT NULL, "deleted_at" INTEGER NULL, '
          'PRIMARY KEY ("id"))');
      raw.execute('CREATE TABLE "elo_match_rows" ("id" INTEGER NOT NULL '
          'PRIMARY KEY AUTOINCREMENT, "session_id" TEXT NOT NULL REFERENCES '
          'sessions (id) ON DELETE CASCADE, "name_id_a" TEXT NOT NULL, '
          '"name_id_b" TEXT NOT NULL, "outcome" TEXT NOT NULL, '
          '"matched_at" INTEGER NOT NULL)');
      raw.execute('CREATE TABLE "shortlist_entries" ("id" TEXT NOT NULL, '
          '"name_id" TEXT NOT NULL REFERENCES name_entries (id), '
          '"note" TEXT NULL, "added_at" INTEGER NOT NULL, PRIMARY KEY ("id"))');

      // Mutually paired couple (pa, pb)
      raw.execute("INSERT INTO sessions (id, participant_label, pool_ids, "
          "gender_filter, pool_size, is_complete, results_locked, created_at, "
          "partner_session_id) VALUES ('pa', 'Partner A', '[\"a\",\"b\"]', "
          "'all', 2, 1, 1, 2000, 'pb')");
      raw.execute("INSERT INTO sessions (id, participant_label, pool_ids, "
          "gender_filter, pool_size, is_complete, results_locked, created_at, "
          "partner_session_id) VALUES ('pb', 'Partner B', '[\"a\",\"b\"]', "
          "'all', 2, 1, 1, 2010, 'pa')");
      // Asymmetrically unpaired couple (ua cleared its side, ub still points to ua)
      raw.execute("INSERT INTO sessions (id, participant_label, pool_ids, "
          "gender_filter, pool_size, is_complete, results_locked, created_at, "
          "partner_session_id) VALUES ('ua', 'Partner A', '[\"a\",\"b\"]', "
          "'all', 2, 1, 1, 3000, NULL)");
      raw.execute("INSERT INTO sessions (id, participant_label, pool_ids, "
          "gender_filter, pool_size, is_complete, results_locked, created_at, "
          "partner_session_id) VALUES ('ub', 'Partner B', '[\"a\",\"b\"]', "
          "'all', 2, 0, 1, 3010, 'ua')");
      // Soft-deleted solo session
      raw.execute("INSERT INTO sessions (id, participant_label, pool_ids, "
          "gender_filter, pool_size, is_complete, results_locked, created_at, "
          "deleted_at) VALUES ('del', NULL, '[\"a\",\"b\"]', 'all', 2, 0, 1, 4000, 4500)");
      raw.execute("INSERT INTO elo_match_rows (session_id, name_id_a, name_id_b, "
          "outcome, matched_at) VALUES ('pa', 'a', 'b', 'aWins', 2001)");
      raw.execute("INSERT INTO elo_match_rows (session_id, name_id_a, name_id_b, "
          "outcome, matched_at) VALUES ('del', 'a', 'b', 'bWins', 4001)");
      raw.execute('PRAGMA user_version = 3');
    }));
    addTearDown(db.close);

    final pa = (await db.sessionDao.getSession('pa'))!;
    final pb = (await db.sessionDao.getSession('pb'))!;
    expect(pa.round.id, equals(pb.round.id));
    expect(pa.round.resultsLocked, isTrue);

    final ua = (await db.sessionDao.getSession('ua'))!;
    final ub = (await db.sessionDao.getSession('ub'))!;
    expect(ua.round.id, equals(ub.round.id));
    expect(ua.round.resultsLocked, isFalse,
        reason: 'asymmetric partner pointer from endPairing unlocks the round');

    // Soft-deleted session stays in cleared list and cascades on hard delete.
    expect(await db.sessionDao.getSession('del'), isNull);
    final cleared = await db.sessionDao.getClearedSessions();
    expect(cleared.single.session.id, 'del');

    await db.sessionDao.deleteClearedForever();
    expect(await db.eloMatchesDao.getMatchesForSession('del'), isEmpty);
    expect(await db.eloMatchesDao.getMatchesForSession('pa'), hasLength(1));

    final fkIssues = await db.customSelect('PRAGMA foreign_key_check').get();
    expect(fkIssues, isEmpty);
  });
}
