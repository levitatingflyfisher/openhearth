// lib/features/habits/data/habit_marks_dao.dart
import 'dart:async';

import 'package:drift/drift.dart';
import 'package:furrow/core/storage/app_database.dart';
import 'package:furrow/features/habits/domain/habit_entry.dart';

part 'habit_marks_dao.drift.dart';

/// Combines two streams, emitting whenever both have produced at least one
/// value and either updates afterward. Cancels both subscriptions cleanly on
/// cancel and forwards errors immediately.
Stream<R> _combineLatest2<A, B, R>(
  Stream<A> streamA,
  Stream<B> streamB,
  R Function(A a, B b) combine,
) {
  late StreamController<R> controller;
  StreamSubscription<A>? subA;
  StreamSubscription<B>? subB;
  var hasA = false;
  var hasB = false;
  late A lastA;
  late B lastB;
  var doneA = false;
  var doneB = false;

  void maybeEmit() {
    if (hasA && hasB && !controller.isClosed) {
      controller.add(combine(lastA, lastB));
    }
  }

  void maybeClose() {
    if (doneA && doneB && !controller.isClosed) {
      controller.close();
    }
  }

  controller = StreamController<R>(
    onListen: () {
      subA = streamA.listen(
        (a) {
          lastA = a;
          hasA = true;
          maybeEmit();
        },
        onError: controller.addError,
        onDone: () {
          doneA = true;
          maybeClose();
        },
      );
      subB = streamB.listen(
        (b) {
          lastB = b;
          hasB = true;
          maybeEmit();
        },
        onError: controller.addError,
        onDone: () {
          doneB = true;
          maybeClose();
        },
      );
    },
    onPause: () {
      subA?.pause();
      subB?.pause();
    },
    onResume: () {
      subA?.resume();
      subB?.resume();
    },
    onCancel: () async {
      await Future.wait([
        if (subA != null) subA!.cancel(),
        if (subB != null) subB!.cancel(),
      ]);
    },
  );
  return controller.stream;
}

@DriftAccessor(tables: [DailyMarks, DurationSessions])
class HabitMarksDao extends DatabaseAccessor<AppDatabase>
    with _$HabitMarksDaoMixin {
  HabitMarksDao(super.db);

  // DailyMarks (binary and count, composite PK (habitId, dateDay))

  Stream<List<DailyMark>> watchDailyForDay(String dateDay) =>
      (select(dailyMarks)..where((t) => t.dateDay.equals(dateDay))).watch();

  Stream<List<DailyMark>> watchDailyForHabit(String habitId) =>
      (select(dailyMarks)
            ..where((t) => t.habitId.equals(habitId))
            ..orderBy([(t) => OrderingTerm.desc(t.dateDay)]))
          .watch();

  Stream<List<DailyMark>> watchAllDaily() => select(dailyMarks).watch();

  Future<List<DailyMark>> getAllDaily() => select(dailyMarks).get();

  Future<DailyMark?> getDailyMark(String habitId, String dateDay) =>
      (select(dailyMarks)
            ..where((t) => t.habitId.equals(habitId) & t.dateDay.equals(dateDay)))
          .getSingleOrNull();

  Future<void> upsertDailyMark(DailyMarksCompanion c) =>
      into(dailyMarks).insertOnConflictUpdate(c);

  Future<void> insertDailyMarkRow(DailyMark m) =>
      into(dailyMarks).insertOnConflictUpdate(m);

  Future<int> deleteDailyMark(String habitId, String dateDay) =>
      (delete(dailyMarks)
            ..where((t) => t.habitId.equals(habitId) & t.dateDay.equals(dateDay)))
          .go();

  Future<int> deleteDailyForHabit(String habitId) =>
      (delete(dailyMarks)..where((t) => t.habitId.equals(habitId))).go();

  // DurationSessions (append-only session logs, id PK)

  Stream<List<DurationSession>> watchSessionsForDay(String dateDay) =>
      (select(durationSessions)..where((t) => t.dateDay.equals(dateDay)))
          .watch();

  Stream<List<DurationSession>> watchSessionsForHabit(String habitId) =>
      (select(durationSessions)
            ..where((t) => t.habitId.equals(habitId))
            ..orderBy([
              (t) => OrderingTerm.desc(t.dateDay),
              (t) => OrderingTerm.desc(t.createdAt),
            ]))
          .watch();

  Stream<List<DurationSession>> watchAllSessions() =>
      select(durationSessions).watch();

  Future<List<DurationSession>> getAllSessions() =>
      select(durationSessions).get();

  Future<void> insertSession(DurationSessionsCompanion c) =>
      into(durationSessions).insert(c);

  Future<void> insertSessionRow(DurationSession s) =>
      into(durationSessions).insertOnConflictUpdate(s);

  Future<int> deleteSessionById(String id) =>
      (delete(durationSessions)..where((t) => t.id.equals(id))).go();

  Future<int> deleteSessionsForHabit(String habitId) =>
      (delete(durationSessions)..where((t) => t.habitId.equals(habitId))).go();

  /// SUM of duration seconds for a habit on a day.
  Stream<int> watchSecondsForHabitDay(String habitId, String dateDay) {
    final s = durationSessions.durationSecs.sum();
    return (selectOnly(durationSessions)
          ..addColumns([s])
          ..where(durationSessions.habitId.equals(habitId) &
              durationSessions.dateDay.equals(dateDay)))
        .map((r) => r.read(s) ?? 0)
        .watchSingle();
  }

  /// All-time SUM of duration seconds for a habit (Deep Hours award).
  Stream<int> watchSecondsForHabit(String habitId) {
    final s = durationSessions.durationSecs.sum();
    return (selectOnly(durationSessions)
          ..addColumns([s])
          ..where(durationSessions.habitId.equals(habitId)))
        .map((r) => r.read(s) ?? 0)
        .watchSingle();
  }

  Future<int> secondsForHabit(String habitId) async {
    final s = durationSessions.durationSecs.sum();
    final row = await (selectOnly(durationSessions)
          ..addColumns([s])
          ..where(durationSessions.habitId.equals(habitId)))
        .getSingleOrNull();
    return row?.read(s) ?? 0;
  }

  // Combined HabitEntry projections across DailyMarks and DurationSessions

  static List<HabitEntry> _mergeEntries(
    List<DailyMark> daily,
    List<DurationSession> sessions, {
    bool sortNewestFirst = false,
  }) {
    final entries = <HabitEntry>[
      for (final m in daily) DailyMarkEntry(m),
      for (final s in sessions) DurationSessionEntry(s),
    ];
    if (sortNewestFirst) {
      entries.sort((a, b) {
        final byDay = b.dateDay.compareTo(a.dateDay);
        if (byDay != 0) return byDay;
        return b.createdAt.compareTo(a.createdAt);
      });
    }
    return entries;
  }

  Stream<List<HabitEntry>> watchEntriesForDay(String dateDay) => _combineLatest2(
        watchDailyForDay(dateDay),
        watchSessionsForDay(dateDay),
        _mergeEntries,
      );

  Stream<List<HabitEntry>> watchEntriesForHabit(String habitId) =>
      _combineLatest2(
        watchDailyForHabit(habitId),
        watchSessionsForHabit(habitId),
        (d, s) => _mergeEntries(d, s, sortNewestFirst: true),
      );

  Stream<List<HabitEntry>> watchAllEntries() => _combineLatest2(
        watchAllDaily(),
        watchAllSessions(),
        _mergeEntries,
      );

  Future<List<HabitEntry>> getAllEntries() async {
    final daily = await getAllDaily();
    final sessions = await getAllSessions();
    return _mergeEntries(daily, sessions);
  }
}
