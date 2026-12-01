import 'dart:convert';
import 'dart:math' as math;
import 'package:drift/drift.dart';
import 'package:elo_engine/elo_engine.dart';
import 'package:uuid/uuid.dart';
import 'package:lilt/services/database/daos/session_dao.dart';
import 'package:lilt/services/database/daos/elo_matches_dao.dart';
import 'package:lilt/services/database/database.dart'
    show RankingRoundsCompanion, SessionsCompanion, EloMatchRowsCompanion;
import '../models/name_session.dart';
import '../models/ranking.dart';
import 'names_repository.dart';

class _LiveEloRankingEngine implements LiveRankingEngine {
  final EloEngine _engine;
  int _nonSkipMatchCount;

  _LiveEloRankingEngine(this._engine, this._nonSkipMatchCount);

  @override
  NamePair? get next {
    final proposal = _engine.nextMatch();
    return proposal == null
        ? null
        : NamePair(proposal.itemA.id, proposal.itemB.id);
  }

  @override
  bool get isConverged => _engine.isConverged;

  @override
  int get nonSkipMatchCount => _nonSkipMatchCount;

  @override
  void applyMatch(String idA, String idB, ComparisonOutcome outcome) {
    _engine.record(idA, idB, MatchOutcome.values.byName(outcome.name));
    if (outcome != ComparisonOutcome.skip) {
      _nonSkipMatchCount++;
    }
  }
}

class SessionRepository {
  final SessionDao _sessionDao;
  final EloMatchesDao _matchesDao;
  // Kept in the constructor signature so existing DI wiring stays stable.
  // ignore: unused_field
  final NamesRepository _namesRepo;
  final _uuid = const Uuid();

  SessionRepository(this._sessionDao, this._matchesDao, this._namesRepo);

  /// Creates a new [RankingRounds] aggregate and its first participant session.
  Future<NameSession> createSession({
    String? participantLabel,
    required List<String> poolIds,
    required String genderFilter,
    required int poolSize,
  }) async {
    final now = DateTime.now();
    final roundId = _uuid.v4();
    final sessionId = _uuid.v4();
    await _sessionDao.insertRoundWithSession(
      round: RankingRoundsCompanion.insert(
        id: roundId,
        poolIds: jsonEncode(poolIds),
        genderFilter: genderFilter,
        poolSize: poolSize,
        createdAt: now,
      ),
      session: SessionsCompanion.insert(
        id: sessionId,
        roundId: roundId,
        participantLabel: Value(participantLabel),
        createdAt: now,
      ),
    );
    return (await getSession(sessionId))!;
  }

  /// Creates Partner B's session inside Partner A's [RankingRounds] aggregate,
  /// sharing the exact pool, filter, lock state, and delete lifecycle.
  /// Throws [StateError] if [partnerAId] is unknown or already paired.
  Future<NameSession> createPartnerSession(String partnerAId) async {
    final a = await _sessionDao.getSession(partnerAId);
    if (a == null) throw StateError('Session $partnerAId not found');
    final existing = await _sessionDao.getSessionsForRound(a.round.id);
    if (existing.length >= 2) {
      throw StateError('Round ${a.round.id} already has two participants');
    }
    final id = _uuid.v4();
    await _sessionDao.insertSession(SessionsCompanion.insert(
      id: id,
      roundId: a.round.id,
      participantLabel: const Value('Partner B'),
      createdAt: DateTime.now(),
    ));
    return (await getSession(id))!;
  }

  /// Unlocks the peeking lock on [sessionId]'s round so the finished partner
  /// can view their own results immediately. Both sessions and all recorded
  /// comparisons stay intact inside the round.
  Future<void> endPairing(String sessionId) async {
    final row = await _sessionDao.getSession(sessionId);
    if (row == null) return;
    await _sessionDao.unlockRound(row.round.id);
  }

  Future<NameSession?> getSession(String id) async {
    final row = await _sessionDao.getSession(id);
    return row == null ? null : _toModel(row);
  }

  Future<List<NameSession>> getSessionsForRound(String roundId) async {
    final rows = await _sessionDao.getSessionsForRound(roundId);
    return rows.map(_toModel).toList();
  }

  /// Returns `(partnerA, partnerB)` if [roundId] is a live couple round with
  /// two participants, or null otherwise.
  Future<(NameSession, NameSession)?> getCoupleForRound(String roundId) async {
    final rows = await _sessionDao.getSessionsForRound(roundId);
    if (rows.length != 2) return null;
    final models = rows.map(_toModel).toList();
    final a = models.firstWhere(
      (s) => s.participantLabel == 'Partner A',
      orElse: () => models.first,
    );
    final b = models.firstWhere((s) => s.id != a.id);
    return (a, b);
  }

  Future<List<NameSession>> getAllSessions() async {
    final rows = await _sessionDao.getAllSessions();
    return rows.map(_toModel).toList();
  }

  /// Reactive stream of live sessions, most recent first.
  Stream<List<NameSession>> watchAllSessions() => _sessionDao
      .watchAllSessions()
      .map((rows) => rows.map(_toModel).toList());

  /// Constructs an EloEngine from the persisted match history for [sessionId].
  /// Ratings are never stored in SQLite; history is authoritative on disk.
  ///
  /// Domain-internal: screens read [ranking], [coupleRanking], [methodology],
  /// or [openLiveEngine] instead, so `elo_engine` types never reach the UI
  /// (VISION invariant 5).
  Future<EloEngine> buildEngine(String sessionId,
      {double convergenceTau = 0.90}) async {
    final row = await _sessionDao.getSession(sessionId);
    if (row == null) throw StateError('Session $sessionId not found');

    final poolIds = (jsonDecode(row.round.poolIds) as List).cast<String>();
    final matchRows = await _matchesDao.getMatchesForSession(sessionId);

    // Include every unique pool ID (plus any ID referenced in match history)
    // so retired catalog names never break replay.
    final itemIds = <String>{
      ...poolIds,
      for (final m in matchRows) ...[m.nameIdA, m.nameIdB],
    };
    final items = itemIds.map((id) => EloItem(id: id)).toList();
    final history = matchRows
        .map((m) => EloMatch(
              idA: m.nameIdA,
              idB: m.nameIdB,
              outcome: MatchOutcome.values.byName(m.outcome),
              timestamp: m.matchedAt,
            ))
        .toList();

    return EloEngine(
      items: items,
      history: history,
      config: EloConfig(convergenceTau: convergenceTau),
    );
  }

  /// Opens an active, incremental [LiveRankingEngine] for [sessionId], replaying
  /// persisted history once so subsequent picks update in O(1) without full
  /// SQLite replays.
  Future<LiveRankingEngine> openLiveEngine(String sessionId,
      {double convergenceTau = 0.90}) async {
    final engine =
        await buildEngine(sessionId, convergenceTau: convergenceTau);
    final nonSkipCount =
        engine.history.where((m) => m.outcome != MatchOutcome.skip).length;
    return _LiveEloRankingEngine(engine, nonSkipCount);
  }

  /// The session's ranking, best first, with the next pair to compare.
  Future<SessionRanking> ranking(String sessionId,
      {double convergenceTau = 0.90}) async {
    final engine =
        await buildEngine(sessionId, convergenceTau: convergenceTau);
    final rankings = engine.rankings;
    final mean = rankings.isEmpty
        ? 0.0
        : rankings.map((i) => i.rating).reduce((a, b) => a + b) /
            rankings.length;
    final next = engine.nextMatch();
    return SessionRanking(
      ranked: [
        for (final i in rankings)
          RankedName(
            id: i.id,
            rating: i.rating,
            // Elo expectation against a name of the pool's mean rating.
            winChance:
                1 / (1 + math.pow(10, (mean - i.rating) / 400).toDouble()),
          ),
      ],
      next: next == null ? null : NamePair(next.itemA.id, next.itemB.id),
      isConverged: engine.isConverged,
    );
  }

  /// Validates mutual round membership and computes the merged couple ranking
  /// for [roundId] in the domain layer.
  Future<CoupleRanking> coupleRanking(
    String roundId, {
    int topLimit = 20,
  }) async {
    final pair = await getCoupleForRound(roundId);
    if (pair == null) {
      throw StateError('Couple round not found: $roundId');
    }
    final (sessionA, sessionB) = pair;
    final rankingA = await ranking(sessionA.id);
    final rankingB = await ranking(sessionB.id);
    final matches = computeCoupleOverlap(
      rankingA.ranked,
      rankingB.ranked,
      topLimit: topLimit,
    );
    return CoupleRanking(
      roundId: roundId,
      sessionA: sessionA,
      sessionB: sessionB,
      rankingsA: rankingA.ranked.take(topLimit).toList(),
      rankingsB: rankingB.ranked.take(topLimit).toList(),
      matches: matches,
    );
  }

  /// Pure couple-overlap merge math using each partner's own ranking length
  /// (`rankingsA.length` and `rankingsB.length`) as its score denominator.
  static List<CoupleMatch> computeCoupleOverlap(
    List<RankedName> rankingsA,
    List<RankedName> rankingsB, {
    int topLimit = 20,
  }) {
    if (rankingsA.isEmpty || rankingsB.isEmpty) return const [];
    final nA = rankingsA.length;
    final nB = rankingsB.length;

    final rankMapA = <String, int>{
      for (var i = 0; i < nA; i++) rankingsA[i].id: i,
    };
    final rankMapB = <String, int>{
      for (var i = 0; i < nB; i++) rankingsB[i].id: i,
    };

    final topAIds = rankingsA.take(topLimit).map((r) => r.id).toSet();
    final topBIds = rankingsB.take(topLimit).map((r) => r.id).toSet();
    final overlapIds = topAIds.intersection(topBIds);

    final matches = <CoupleMatch>[];
    for (final id in overlapIds) {
      final rankA = rankMapA[id];
      final rankB = rankMapB[id];
      if (rankA == null || rankB == null) continue;
      final scoreA = (nA - rankA) / nA;
      final scoreB = (nB - rankB) / nB;
      final hm = (2 * scoreA * scoreB) / (scoreA + scoreB);
      matches.add(CoupleMatch(
        nameId: id,
        rankA: rankA,
        rankB: rankB,
        harmonicMean: hm,
      ));
    }

    matches.sort((a, b) {
      final byScore = b.harmonicMean.compareTo(a.harmonicMean);
      if (byScore != 0) return byScore;
      final byRankSum = (a.rankA + a.rankB).compareTo(b.rankA + b.rankB);
      if (byRankSum != 0) return byRankSum;
      return a.nameId.compareTo(b.nameId);
    });
    return matches;
  }

  /// The ensemble's agreement for "Show methodology".
  Future<Methodology> methodology(String sessionId) async {
    final c = (await buildEngine(sessionId)).compareAlgorithms();
    return Methodology(
      kendallTau: c.interAlgorithmKendallTau,
      rankability: c.serialRank?.rankability,
      preferenceDimensions: c.matrixFactorization?.bestRank,
      cycleStrength: c.hodge?.cyclicMagnitude,
      disagreements: [
        for (final d in c.divergences)
          RankDisagreement(
            nameId: d.item.id,
            rankByMethod: {
              for (final e in d.rankByAlgorithm.entries)
                _methodName(e.key): e.value,
            },
            rankSpread: d.rankSpread,
            invertedAcrossFamilies: _invertedAcrossFamilies(d.rankByAlgorithm),
          ),
      ],
    );
  }

  /// Short display name for a ranking method.
  static String _methodName(AlgorithmId id) => switch (id) {
        AlgorithmId.elo => 'Elo',
        AlgorithmId.glicko2 => 'Glicko-2',
        AlgorithmId.bradleyTerry => 'Bradley-Terry',
        AlgorithmId.trueskill => 'TrueSkill',
        AlgorithmId.thurstone => 'Thurstone',
        AlgorithmId.springRank => 'SpringRank',
        AlgorithmId.pageRank => 'PageRank',
        AlgorithmId.markov => 'Markov',
        AlgorithmId.copeland => 'Copeland',
        AlgorithmId.schulze => 'Schulze',
        AlgorithmId.rankedPairs => 'Ranked Pairs',
        AlgorithmId.borda => 'Borda',
        AlgorithmId.hodge => 'Hodge',
        AlgorithmId.serialRank => 'SerialRank',
        AlgorithmId.matrixFactorization => 'MatrixFact',
      };

  /// Heuristic: did a rating-based method and a pairwise method put this
  /// name at opposite ends?
  static bool _invertedAcrossFamilies(Map<AlgorithmId, int> rankByAlgorithm) {
    if (rankByAlgorithm.length < 3) return false;
    final sorted = rankByAlgorithm.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    const ratingBased = {
      AlgorithmId.elo,
      AlgorithmId.glicko2,
      AlgorithmId.bradleyTerry,
      AlgorithmId.trueskill,
      AlgorithmId.thurstone,
    };
    return ratingBased.contains(sorted.first.key) !=
        ratingBased.contains(sorted.last.key);
  }

  /// Persists one comparison to SQLite.
  Future<void> recordMatch({
    required String sessionId,
    required String idA,
    required String idB,
    required ComparisonOutcome outcome,
  }) async {
    await _matchesDao.insertMatch(EloMatchRowsCompanion.insert(
      sessionId: sessionId,
      nameIdA: idA,
      nameIdB: idB,
      outcome: outcome.name,
      matchedAt: DateTime.now(),
    ));
  }

  /// Removes the last recorded comparison.
  Future<void> undoLastMatch(String sessionId) =>
      _matchesDao.deleteLastMatch(sessionId);

  Future<void> markComplete(String sessionId) =>
      _sessionDao.markComplete(sessionId);

  /// Clears every live round, finished or in progress (a soft delete).
  /// Returns the cleared session ids so the caller can report counts and offer
  /// Undo.
  Future<List<String>> clearAllSessions() =>
      _sessionDao.clearAll(DateTime.now());

  /// Sessions in Recently cleared, most recently cleared first.
  Future<List<NameSession>> clearedSessions() async =>
      (await _sessionDao.getClearedSessions()).map(_toModel).toList();

  /// Reactive stream of sessions in Recently cleared, most recently cleared
  /// first.
  Stream<List<NameSession>> watchClearedSessions() => _sessionDao
      .watchClearedSessions()
      .map((rows) => rows.map(_toModel).toList());

  Future<void> restoreSessions(List<String> ids) => _sessionDao.restore(ids);

  /// Empties Recently cleared for good, cascading to sessions and comparisons.
  Future<void> deleteClearedForever() => _sessionDao.deleteClearedForever();

  Future<int> getNonSkipMatchCount(String sessionId) =>
      _matchesDao.getNonSkipMatchCount(sessionId);

  NameSession _toModel(SessionWithRound joined) => NameSession(
        id: joined.session.id,
        roundId: joined.round.id,
        participantLabel: joined.session.participantLabel,
        poolIds: (jsonDecode(joined.round.poolIds) as List).cast<String>(),
        genderFilter: joined.round.genderFilter,
        poolSize: joined.round.poolSize,
        isComplete: joined.session.isComplete,
        resultsLocked: joined.round.resultsLocked,
        createdAt: joined.session.createdAt,
        completedAt: joined.session.completedAt,
      );
}
