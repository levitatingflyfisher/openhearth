import 'dart:async';

import 'package:elo_engine/elo_engine.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/curriculum.dart';
import '../../../core/providers.dart';
import '../../../core/utils/id.dart';
import '../../ranking/data/matches_dao.dart';
import '../../ranking/data/rounds_dao.dart';
import '../../ranking/data/sessions_dao.dart';
import '../../ranking/domain/round_service.dart';
import '../content/data/menswear_repository.dart';
import '../content/domain/menswear_term.dart';

/// Number of non-skip lean picks before the round completes. Set above
/// [kMinPicksForArchetype] (20) so a completed round always clears the Field
/// Guide's confidence gate.
const int kLeanPickTarget = 24;

enum LeanRoundPhase { loading, pairing, complete, error }

class LeanPair {
  const LeanPair(this.termA, this.termB);
  final MenswearTerm termA;
  final MenswearTerm termB;
}

class LeanRoundState {
  const LeanRoundState({
    this.phase = LeanRoundPhase.loading,
    this.currentPair,
    this.pickCount = 0,
    this.target = kLeanPickTarget,
    this.canUndo = false,
    this.errorMessage,
    this.error,
  });

  final LeanRoundPhase phase;
  final LeanPair? currentPair;
  final int pickCount;
  final int target;
  final bool canUndo;
  final String? errorMessage;

  /// The failure behind [LeanRoundPhase.error], for the Details view only.
  final Object? error;

  double get progress => target == 0 ? 0 : (pickCount / target).clamp(0.0, 1.0);

  static const _absent = Object();

  LeanRoundState copyWith({
    LeanRoundPhase? phase,
    Object? currentPair = _absent,
    int? pickCount,
    int? target,
    bool? canUndo,
    Object? errorMessage = _absent,
    Object? error = _absent,
  }) =>
      LeanRoundState(
        phase: phase ?? this.phase,
        currentPair: identical(currentPair, _absent)
            ? this.currentPair
            : currentPair as LeanPair?,
        pickCount: pickCount ?? this.pickCount,
        target: target ?? this.target,
        canUndo: canUndo ?? this.canUndo,
        errorMessage: identical(errorMessage, _absent)
            ? this.errorMessage
            : errorMessage as String?,
        error: identical(error, _absent) ? this.error : error,
      );
}

final leanRoundControllerProvider = NotifierProvider.autoDispose.family<
    LeanRoundController,
    LeanRoundState,
    ({String memberId, String? roundId})>(LeanRoundController.new);

/// Drives a single-member menswear lean round over the curated lean pool.
/// Shares the parameterized [RoundService] engine with [RoundController],
/// configured with [kLeanPickTarget] decisions.
class LeanRoundController extends Notifier<LeanRoundState> {
  LeanRoundController(({String memberId, String? roundId}) args)
      : memberId = args.memberId,
        _externalRoundId = args.roundId;

  final String memberId;
  final String? _externalRoundId;
  late RoundsDao _roundsDao;
  late SessionsDao _sessionsDao;
  late MatchesDao _matchesDao;
  late MenswearRepository _repo;

  @override
  LeanRoundState build() {
    _roundsDao = ref.watch(roundsDaoProvider);
    _sessionsDao = ref.watch(sessionsDaoProvider);
    _matchesDao = ref.watch(matchesDaoProvider);
    _repo = ref.watch(menswearRepositoryProvider);
    _processing = false;
    _lastMatchId = null;
    final gen = ++_loadGeneration;
    var active = true;
    ref.onDispose(() => active = false);
    unawaited(_init(gen, () => active && ref.mounted && gen == _loadGeneration));
    return const LeanRoundState();
  }

  bool _processing = false;
  int _loadGeneration = 0;
  String? _lastMatchId;
  late RoundService _service;
  late Map<String, MenswearTerm> _byId;
  late String _roundId;
  late String _sessionId;

  String get roundId => _roundId;

  Future<void> _init(int gen, bool Function() isCurrent) async {
    try {
      final pool = await _repo.leanPool();
      if (!isCurrent()) return;
      if (pool.length < 2) {
        state = state.copyWith(
            phase: LeanRoundPhase.error,
            errorMessage: 'The lean pool is too small to run a round.');
        return;
      }
      _byId = {for (final t in pool) t.id: t};
      _service = RoundService(
        pool.map((t) => t.id).toList(),
        targetDecisions: kLeanPickTarget,
      );

      final roundId = _externalRoundId ?? secureHexId();
      final sessionId = secureHexId();
      final now = DateTime.now();

      await _roundsDao.attachedDatabase.transaction(() async {
        if (_externalRoundId == null) {
          await _roundsDao.create(
            id: roundId,
            deckVersion: 1,
            curriculum: kCurriculumMenswearTutor,
            createdAt: now,
          );
        }
        await _sessionsDao.create(
          id: sessionId,
          roundId: roundId,
          memberId: memberId,
          domain: kMenswearDomainKey,
          createdAt: now,
        );
      });
      if (!isCurrent()) return;

      _roundId = roundId;
      _sessionId = sessionId;

      state = state.copyWith(
        phase: LeanRoundPhase.pairing,
        target: _service.targetDecisions,
        currentPair: _proposePair(),
        canUndo: false,
      );
    } catch (e) {
      if (!isCurrent()) return;
      state = state.copyWith(
          phase: LeanRoundPhase.error,
          errorMessage: 'The round couldn’t start. Nothing was lost.',
          error: e);
    }
  }

  Future<void> chooseA() => _record(MatchOutcome.aWins);
  Future<void> chooseB() => _record(MatchOutcome.bWins);
  Future<void> skip() => _record(MatchOutcome.skip);

  /// Undoes the last non-skip pick in the current lean round via the shared
  /// [RoundService] engine and deletes its persisted match row.
  Future<void> undo() async {
    if (_processing || state.phase != LeanRoundPhase.pairing) return;
    final matchId = _lastMatchId;
    if (matchId == null) return;
    _processing = true;
    try {
      final pairIds = _service.undoLastDecision();
      if (pairIds == null) return;
      await _matchesDao.deleteById(matchId);
      _lastMatchId = null;
      final termA = _byId[pairIds.$1];
      final termB = _byId[pairIds.$2];
      state = state.copyWith(
        pickCount: _service.decisionCount,
        currentPair:
            (termA != null && termB != null) ? LeanPair(termA, termB) : _proposePair(),
        canUndo: false,
      );
    } finally {
      _processing = false;
    }
  }

  Future<void> _record(MatchOutcome outcome) async {
    if (_processing) return;
    _processing = true;
    try {
      if (state.phase != LeanRoundPhase.pairing) return;
      final pair = state.currentPair;
      if (pair == null) return;

      _service.recordDecision(pair.termA.id, pair.termB.id, outcome);

      if (outcome == MatchOutcome.skip) {
        state = state.copyWith(currentPair: _proposePair());
        return;
      }

      final matchId = secureHexId();
      await _matchesDao.record(
        id: matchId,
        sessionId: _sessionId,
        idA: pair.termA.id,
        idB: pair.termB.id,
        outcome: outcome.name,
      );
      _lastMatchId = matchId;
      final newCount = _service.decisionCount;

      if (_service.isComplete) {
        await _sessionsDao.markComplete(_sessionId);
        _lastMatchId = null;
        state = state.copyWith(
          phase: LeanRoundPhase.complete,
          pickCount: newCount,
          currentPair: null,
          canUndo: false,
        );
      } else {
        state = state.copyWith(
          pickCount: newCount,
          currentPair: _proposePair(),
          canUndo: true,
        );
      }
    } finally {
      _processing = false;
    }
  }

  LeanPair? _proposePair() {
    final p = _service.nextPair();
    if (p == null) return null;
    return LeanPair(_byId[p.itemA.id]!, _byId[p.itemB.id]!);
  }
}
