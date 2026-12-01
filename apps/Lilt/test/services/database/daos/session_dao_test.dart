import 'dart:convert';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:lilt/services/database/database.dart';

Future<void> _insertSolo(AppDatabase db, String id, {String? label}) =>
    db.sessionDao.insertRoundWithSession(
      round: RankingRoundsCompanion.insert(
        id: 'round-$id',
        poolIds: jsonEncode(['eliot-m', 'james-m']),
        genderFilter: 'm',
        poolSize: 2,
        createdAt: DateTime(2026, 1, 1),
      ),
      session: SessionsCompanion.insert(
        id: id,
        roundId: 'round-$id',
        participantLabel: Value(label),
        createdAt: DateTime(2026, 1, 1),
      ),
    );

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  test('insertRoundWithSession + getSession round-trip', () async {
    await _insertSolo(db, 's1', label: 'Partner A');
    final joined = await db.sessionDao.getSession('s1');
    expect(joined, isNotNull);
    expect(joined!.session.participantLabel, 'Partner A');
    expect(joined.session.isComplete, isFalse);
    expect(joined.round.resultsLocked, isTrue);
  });

  test('getSession returns null for unknown id', () async {
    expect(await db.sessionDao.getSession('nope'), isNull);
  });

  test('markComplete sets isComplete and completedAt', () async {
    await _insertSolo(db, 's1');
    await db.sessionDao.markComplete('s1');
    final joined = await db.sessionDao.getSession('s1');
    expect(joined!.session.isComplete, isTrue);
    expect(joined.session.completedAt, isNotNull);
  });

  test('getAllSessions returns all rows', () async {
    await _insertSolo(db, 's1');
    await _insertSolo(db, 's2');
    expect((await db.sessionDao.getAllSessions()).length, 2);
  });

  test('clearAll hides rounds; deleteClearedForever removes only cleared',
      () async {
    await _insertSolo(db, 's1');
    await db.sessionDao.clearAll(DateTime(2026, 9, 27));
    await _insertSolo(db, 's2');
    expect(await db.sessionDao.getSession('s1'), isNull);
    expect((await db.sessionDao.getClearedSessions()).single.session.id, 's1');
    await db.sessionDao.deleteClearedForever();
    expect(await db.sessionDao.getClearedSessions(), isEmpty);
    expect((await db.sessionDao.getAllSessions()).single.session.id, 's2');
  });
}
