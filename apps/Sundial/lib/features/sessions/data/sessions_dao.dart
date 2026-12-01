// lib/features/sessions/data/sessions_dao.dart
import 'package:drift/drift.dart';
import 'package:sundial/core/storage/app_database.dart';
import 'package:sundial/features/sessions/domain/session_scope.dart';

part 'sessions_dao.drift.dart';

@DriftAccessor(tables: [Sessions])
class SessionsDao extends DatabaseAccessor<AppDatabase>
    with _$SessionsDaoMixin {
  SessionsDao(super.db);

  Stream<List<Session>> watchAll() =>
      (select(sessions)
            ..orderBy([(t) => OrderingTerm.desc(t.startTime)]))
          .watch();

  Future<void> upsert(SessionsCompanion companion) {
    // Keep scope consistent when callers insert via companion without an
    // explicit scope (for example profileId set -> 'profile').
    final normalized = !companion.scope.present &&
            companion.profileId.present &&
            companion.profileId.value != null
        ? companion.copyWith(scope: const Value(SessionScope.profile))
        : companion;
    return into(sessions).insertOnConflictUpdate(normalized);
  }

  Future<int> deleteById(String id) =>
      (delete(sessions)..where((t) => t.id.equals(id))).go();

  Stream<int> watchSecondsForDay(String dateDay) {
    final s = sessions.durationSecs.sum();
    return (selectOnly(sessions)
          ..addColumns([s])
          ..where(sessions.dateDay.equals(dateDay)))
        .map((r) => r.read(s) ?? 0)
        .watchSingle();
  }

  Stream<int> watchSecondsForYearMonth(String yearMonth) {
    final s = sessions.durationSecs.sum();
    return (selectOnly(sessions)
          ..addColumns([s])
          ..where(sessions.dateDay.like('$yearMonth%')))
        .map((r) => r.read(s) ?? 0)
        .watchSingle();
  }

  Stream<int> watchSecondsForYear(String year) {
    final s = sessions.durationSecs.sum();
    return (selectOnly(sessions)
          ..addColumns([s])
          ..where(sessions.dateDay.like('$year%')))
        .map((r) => r.read(s) ?? 0)
        .watchSingle();
  }

  Stream<int> watchAllTimeSeconds() {
    final s = sessions.durationSecs.sum();
    return (selectOnly(sessions)..addColumns([s]))
        .map((r) => r.read(s) ?? 0)
        .watchSingle();
  }

  Stream<List<Session>> watchForDay(String dateDay) =>
      (select(sessions)..where((t) => t.dateDay.equals(dateDay))).watch();

  /// Returns sessions for [profileId] plus shared household sessions,
  /// or all sessions (including unassigned) when [profileId] is null.
  Stream<List<Session>> watchAllFiltered(String? profileId) {
    if (profileId == null) return watchAll();
    return (select(sessions)
          ..where((t) =>
              t.profileId.equals(profileId) |
              t.scope.equals(SessionScope.household))
          ..orderBy([(t) => OrderingTerm.desc(t.startTime)]))
        .watch();
  }

  /// Profile-filtered seconds for a day. null = all sessions combined.
  Stream<int> watchSecondsForDayFiltered(String dateDay, String? profileId) {
    final s = sessions.durationSecs.sum();
    final q = selectOnly(sessions)
      ..addColumns([s])
      ..where(sessions.dateDay.equals(dateDay));
    if (profileId != null) {
      q.where(sessions.profileId.equals(profileId) |
          sessions.scope.equals(SessionScope.household));
    }
    return q.map((r) => r.read(s) ?? 0).watchSingle();
  }

  /// Profile-filtered seconds for a year-month (e.g. '2026-03'). null = all
  /// sessions combined. A per-profile view includes shared household
  /// (Everyone) sessions, never unassigned sessions from deleted profiles.
  Stream<int> watchSecondsForYearMonthFiltered(
    String yearMonth,
    String? profileId,
  ) {
    final s = sessions.durationSecs.sum();
    final q = selectOnly(sessions)
      ..addColumns([s])
      ..where(sessions.dateDay.like('$yearMonth%'));
    if (profileId != null) {
      q.where(sessions.profileId.equals(profileId) |
          sessions.scope.equals(SessionScope.household));
    }
    return q.map((r) => r.read(s) ?? 0).watchSingle();
  }

  /// Profile-filtered seconds for a year. null = all sessions combined.
  Stream<int> watchSecondsForYearFiltered(String year, String? profileId) {
    final s = sessions.durationSecs.sum();
    final q = selectOnly(sessions)
      ..addColumns([s])
      ..where(sessions.dateDay.like('$year%'));
    if (profileId != null) {
      q.where(sessions.profileId.equals(profileId) |
          sessions.scope.equals(SessionScope.household));
    }
    return q.map((r) => r.read(s) ?? 0).watchSingle();
  }

  /// Profile-filtered all-time seconds. null = all sessions combined.
  Stream<int> watchAllTimeSecondsFiltered(String? profileId) {
    final s = sessions.durationSecs.sum();
    final q = selectOnly(sessions)..addColumns([s]);
    if (profileId != null) {
      q.where(sessions.profileId.equals(profileId) |
          sessions.scope.equals(SessionScope.household));
    }
    return q.map((r) => r.read(s) ?? 0).watchSingle();
  }

  /// Marks every session owned by [profileId] as unassigned before the profile
  /// row is deleted, preserving historical totals without colliding with
  /// shared household ("Everyone") sessions.
  Future<void> markUnassignedForProfile(String profileId) => (update(sessions)
        ..where((t) => t.profileId.equals(profileId)))
      .write(const SessionsCompanion(
        profileId: Value(null),
        scope: Value(SessionScope.unassigned),
      ));

  Future<List<String>> sessionIdsForProfile(String profileId) async =>
      [
        for (final s in await (select(sessions)
              ..where((t) => t.profileId.equals(profileId)))
            .get())
          s.id,
      ];

  Future<void> setProfileId(List<String> ids, String profileId) =>
      (update(sessions)..where((t) => t.id.isIn(ids))).write(
        SessionsCompanion(
          profileId: Value(profileId),
          scope: const Value(SessionScope.profile),
        ),
      );
}
