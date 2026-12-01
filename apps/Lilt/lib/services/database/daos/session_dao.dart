import 'package:drift/drift.dart';
import '../database.dart';

part 'session_dao.g.dart';

/// A joined projection of one participant [SessionRow] and its owning
/// [RankingRoundRow].
class SessionWithRound {
  final SessionRow session;
  final RankingRoundRow round;

  const SessionWithRound({required this.session, required this.round});
}

@DriftAccessor(tables: [RankingRounds, Sessions])
class SessionDao extends DatabaseAccessor<AppDatabase> with _$SessionDaoMixin {
  SessionDao(super.db);

  JoinedSelectStatement<HasResultSet, dynamic> _joinedSessions() =>
      select(sessions).join([
        innerJoin(
          rankingRounds,
          rankingRounds.id.equalsExp(sessions.roundId),
        ),
      ]);

  SessionWithRound _mapJoined(TypedResult r) => SessionWithRound(
        session: r.readTable(sessions),
        round: r.readTable(rankingRounds),
      );

  /// A live session by id; a cleared (soft-deleted) round reads as null.
  Future<SessionWithRound?> getSession(String id) async {
    final query = _joinedSessions()
      ..where(sessions.id.equals(id) & rankingRounds.deletedAt.isNull());
    final row = await query.getSingleOrNull();
    return row == null ? null : _mapJoined(row);
  }

  /// All live sessions belonging to [roundId], ordered deterministically
  /// (oldest first, then id).
  Future<List<SessionWithRound>> getSessionsForRound(String roundId) async {
    final query = _joinedSessions()
      ..where(
        sessions.roundId.equals(roundId) & rankingRounds.deletedAt.isNull(),
      )
      ..orderBy([
        OrderingTerm.asc(sessions.createdAt),
        OrderingTerm.asc(sessions.id),
      ]);
    final rows = await query.get();
    return rows.map(_mapJoined).toList();
  }

  /// A live ranking round row by id, or null if missing or soft-deleted.
  Future<RankingRoundRow?> getRound(String roundId) => (select(rankingRounds)
        ..where((t) => t.id.equals(roundId) & t.deletedAt.isNull()))
      .getSingleOrNull();

  /// Every live session; cleared rounds are omitted. Most recent first.
  Future<List<SessionWithRound>> getAllSessions() async {
    final query = _joinedSessions()
      ..where(rankingRounds.deletedAt.isNull())
      ..orderBy([
        OrderingTerm.desc(sessions.createdAt),
        OrderingTerm.desc(sessions.id),
      ]);
    final rows = await query.get();
    return rows.map(_mapJoined).toList();
  }

  /// Reactive stream of every live session, most recent first.
  Stream<List<SessionWithRound>> watchAllSessions() {
    final query = _joinedSessions()
      ..where(rankingRounds.deletedAt.isNull())
      ..orderBy([
        OrderingTerm.desc(sessions.createdAt),
        OrderingTerm.desc(sessions.id),
      ]);
    return query.watch().map((rows) => rows.map(_mapJoined).toList());
  }

  /// Sessions whose round is cleared but not yet deleted forever, most recent
  /// clear first.
  Future<List<SessionWithRound>> getClearedSessions() async {
    final query = _joinedSessions()
      ..where(rankingRounds.deletedAt.isNotNull())
      ..orderBy([
        OrderingTerm.desc(rankingRounds.deletedAt),
        OrderingTerm.desc(sessions.createdAt),
      ]);
    final rows = await query.get();
    return rows.map(_mapJoined).toList();
  }

  /// Reactive stream of soft-deleted sessions, most recently cleared first.
  Stream<List<SessionWithRound>> watchClearedSessions() {
    final query = _joinedSessions()
      ..where(rankingRounds.deletedAt.isNotNull())
      ..orderBy([
        OrderingTerm.desc(rankingRounds.deletedAt),
        OrderingTerm.desc(sessions.createdAt),
      ]);
    return query.watch().map((rows) => rows.map(_mapJoined).toList());
  }

  /// Soft-deletes every live round in one write; returns the affected session
  /// ids so callers can report counts and offer Undo.
  Future<List<String>> clearAll(DateTime at) => transaction(() async {
        final live = await getAllSessions();
        await (update(rankingRounds)..where((t) => t.deletedAt.isNull()))
            .write(RankingRoundsCompanion(deletedAt: Value(at)));
        return [for (final s in live) s.session.id];
      });

  /// Restores the rounds owning [sessionIds]. Because both partners of a
  /// couple belong to one [RankingRounds] row, restoring either half restores
  /// the entire couple atomically.
  Future<void> restore(List<String> sessionIds) => transaction(() async {
        if (sessionIds.isEmpty) return;
        final rows = await (select(sessions)
              ..where((t) => t.id.isIn(sessionIds)))
            .get();
        final roundIds = {for (final r in rows) r.roundId};
        if (roundIds.isEmpty) return;
        await (update(rankingRounds)..where((t) => t.id.isIn(roundIds))).write(
          const RankingRoundsCompanion(deletedAt: Value(null)),
        );
      });

  /// Restores rounds directly by their [roundIds].
  Future<void> restoreRounds(List<String> roundIds) async {
    if (roundIds.isEmpty) return;
    await (update(rankingRounds)..where((t) => t.id.isIn(roundIds))).write(
      const RankingRoundsCompanion(deletedAt: Value(null)),
    );
  }

  /// Hard-deletes cleared rounds only; their sessions and comparisons go with
  /// them through ON DELETE CASCADE (foreign keys are on, see AppDatabase).
  Future<void> deleteClearedForever() =>
      (delete(rankingRounds)..where((t) => t.deletedAt.isNotNull())).go();

  /// Inserts a new [RankingRounds] row and its first participant session
  /// atomically.
  Future<void> insertRoundWithSession({
    required RankingRoundsCompanion round,
    required SessionsCompanion session,
  }) =>
      transaction(() async {
        await into(rankingRounds).insert(round);
        await into(sessions).insert(session);
      });

  /// Inserts a standalone round row (used by tests and backup restore).
  Future<void> insertRound(RankingRoundsCompanion round) =>
      into(rankingRounds).insert(round);

  /// Inserts a participant session into an existing round (FK-enforced).
  Future<void> insertSession(SessionsCompanion session) =>
      into(sessions).insert(session);

  /// Unlocks a couple round's peeking lock while keeping both sessions and
  /// their comparisons intact.
  Future<void> unlockRound(String roundId) =>
      (update(rankingRounds)..where((t) => t.id.equals(roundId))).write(
        const RankingRoundsCompanion(resultsLocked: Value(false)),
      );

  Future<void> markComplete(String id) =>
      (update(sessions)..where((t) => t.id.equals(id))).write(
        SessionsCompanion(
          isComplete: const Value(true),
          completedAt: Value(DateTime.now()),
        ),
      );
}
