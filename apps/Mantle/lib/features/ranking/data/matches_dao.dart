import 'package:drift/drift.dart';
import '../../../core/db/database.dart';
import '../../../core/utils/id.dart';
import '../domain/round_models.dart';

part 'matches_dao.g.dart';

@DriftAccessor(tables: [RankingMatches])
class MatchesDao extends DatabaseAccessor<MantleDatabase>
    with _$MatchesDaoMixin {
  MatchesDao(super.db);

  /// Record a match outcome and persist it with a monotonic per-session
  /// [sequence] number so Elo replay order never depends on 1-second
  /// [decidedAt] timestamps or incidental rowids.
  ///
  /// [outcome] must be `'aWins'` or `'bWins'`.
  /// [id] is optional; if omitted, a new ID is generated.
  Future<void> record({
    required String sessionId,
    required String idA,
    required String idB,
    required String outcome,
    DateTime? decidedAt,
    String? id,
    int? sequence,
  }) async {
    assert(outcome == 'aWins' || outcome == 'bWins', 'outcome must be aWins or bWins, got: $outcome');
    final now = decidedAt ?? DateTime.now();
    final matchId = id ?? secureHexId();
    await attachedDatabase.transaction(() async {
      final seq = sequence ?? await _nextSequence(sessionId);
      await into(rankingMatches).insert(
        RankingMatchesCompanion.insert(
          id: matchId,
          sessionId: sessionId,
          idA: idA,
          idB: idB,
          outcome: outcome,
          sequence: Value(seq),
          decidedAt: now,
        ),
      );
    });
  }

  Future<int> _nextSequence(String sessionId) async {
    final row = await customSelect(
      'SELECT COALESCE(MAX(sequence), 0) AS max_seq '
      'FROM ranking_matches WHERE session_id = ?',
      variables: [Variable.withString(sessionId)],
      readsFrom: {rankingMatches},
    ).getSingle();
    return row.read<int>('max_seq') + 1;
  }

  /// Delete one match by [id] (an undone pick).
  Future<void> deleteById(String id) =>
      (delete(rankingMatches)..where((t) => t.id.equals(id))).go();

  /// Return raw [RankingMatch] rows for [sessionId], ordered by [sequence] ASC.
  Future<List<RankingMatch>> rawForSession(String sessionId) =>
      (select(rankingMatches)
            ..where((t) => t.sessionId.equals(sessionId))
            ..orderBy([
              (t) => OrderingTerm.asc(t.sequence),
              (t) => OrderingTerm.asc(t.decidedAt),
            ]))
          .get();

  /// Return all matches for [sessionId] as domain [MatchRow] DTOs,
  /// ordered by [sequence] ascending.
  Future<List<MatchRow>> forSession(String sessionId) async {
    final rows = await rawForSession(sessionId);

    return rows
        .map((r) => MatchRow(
              idA: r.idA,
              idB: r.idB,
              outcome: r.outcome,
              decidedAt: r.decidedAt,
            ))
        .toList();
  }

  /// Batch-load all matches for a list of [sessionIds] in a single query,
  /// ordered by [sequence] ascending within each session.
  ///
  /// Returns a map keyed by session ID. Sessions with no matches are
  /// represented as empty lists. This avoids an N+1 per-session query on
  /// the reveal hot path.
  Future<Map<String, List<MatchRow>>> forRound(
      List<String> sessionIds) async {
    if (sessionIds.isEmpty) return {};

    final rows = await (select(rankingMatches)
          ..where((t) => t.sessionId.isIn(sessionIds))
          ..orderBy([
            (t) => OrderingTerm.asc(t.sequence),
            (t) => OrderingTerm.asc(t.decidedAt),
          ]))
        .get();

    // Pre-populate all session IDs with empty lists so callers never get null.
    final result = <String, List<MatchRow>>{
      for (final id in sessionIds) id: [],
    };

    for (final r in rows) {
      result[r.sessionId]!.add(MatchRow(
        idA: r.idA,
        idB: r.idB,
        outcome: r.outcome,
        decidedAt: r.decidedAt,
      ));
    }

    return result;
  }
}
