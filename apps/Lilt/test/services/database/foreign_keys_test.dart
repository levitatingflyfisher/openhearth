import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lilt/services/database/database.dart';

/// The schema declares relational links:
/// - `sessions.round_id -> ranking_rounds.id ON DELETE CASCADE`
/// - `elo_match_rows.session_id -> sessions.id ON DELETE CASCADE`
/// SQLite enforces them only with `PRAGMA foreign_keys = ON`, set per
/// connection in [AppDatabase.migration.beforeOpen].
/// `shortlist_entries.name_id` intentionally has no hard FK because bundled
/// names live in memory and retired catalog IDs must never abort restore.
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  test('foreign keys are on', () async {
    final row = await db.customSelect('PRAGMA foreign_keys').getSingle();
    expect(row.data.values.single, 1);
  });

  test('deleting a ranking round cascades to sessions and comparisons',
      () async {
    await db.sessionDao.insertRoundWithSession(
      round: RankingRoundsCompanion.insert(
        id: 'r1',
        poolIds: '["a","b"]',
        genderFilter: 'all',
        poolSize: 2,
        createdAt: DateTime(2026),
      ),
      session: SessionsCompanion.insert(
        id: 's1',
        roundId: 'r1',
        createdAt: DateTime(2026),
      ),
    );
    await db.eloMatchesDao.insertMatch(EloMatchRowsCompanion.insert(
      sessionId: 's1',
      nameIdA: 'a',
      nameIdB: 'b',
      outcome: 'aWins',
      matchedAt: DateTime(2026),
    ));

    await (db.delete(db.rankingRounds)..where((t) => t.id.equals('r1'))).go();
    expect(await db.select(db.sessions).get(), isEmpty);
    expect(await db.select(db.eloMatchRows).get(), isEmpty);
  });

  test('a session for a ranking round that does not exist is refused',
      () async {
    await expectLater(
      db.sessionDao.insertSession(SessionsCompanion.insert(
        id: 'orphan',
        roundId: 'missing-round',
        createdAt: DateTime(2026),
      )),
      throwsA(isA<SqliteException>()),
    );
  });

  test('a comparison for a session that does not exist is refused', () async {
    await expectLater(
      db.eloMatchesDao.insertMatch(EloMatchRowsCompanion.insert(
        sessionId: 'nope',
        nameIdA: 'a',
        nameIdB: 'b',
        outcome: 'aWins',
        matchedAt: DateTime(2026),
      )),
      throwsA(isA<SqliteException>()),
    );
  });

  test('shortlist entries accept bundled or retired catalog IDs without FK error',
      () async {
    await db.shortlistDao.add(ShortlistEntriesCompanion.insert(
      id: 'e1',
      nameId: 'retired-catalog-name-f',
      addedAt: DateTime(2026),
    ));
    final rows = await db.shortlistDao.getAll();
    expect(rows.single.nameId, 'retired-catalog-name-f');
  });
}
