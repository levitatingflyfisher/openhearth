import 'dart:async';
import 'package:drift/native.dart';
import 'package:lilt/core/providers/repository_providers.dart';
import 'package:lilt/domain/models/name.dart';
import 'package:lilt/domain/models/ranking.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lilt/core/providers/database_provider.dart';
import 'package:lilt/core/providers/settings_providers.dart';
import 'package:lilt/domain/repositories/names_repository.dart';
import 'package:lilt/domain/repositories/session_repository.dart';
import 'package:lilt/features/matchup/matchup_notifier.dart';
import 'package:lilt/services/database/database.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Counts `openLiveEngine` calls and optionally blocks `recordMatch` so tests
/// can verify incremental updates (zero replay per pick) and shared `_busy`
/// lock serialization between `record()` and `undo()`.
class _CountingSessionRepo extends SessionRepository {
  _CountingSessionRepo(super.sessionDao, super.matchesDao, super.namesRepo);

  int openLiveEngineCalls = 0;
  int recordMatchCalls = 0;
  int undoCalls = 0;
  Completer<void>? recordGate;
  bool failNextRecord = false;

  @override
  Future<LiveRankingEngine> openLiveEngine(String sessionId,
      {double convergenceTau = 0.90}) {
    openLiveEngineCalls++;
    return super.openLiveEngine(sessionId, convergenceTau: convergenceTau);
  }

  @override
  Future<void> recordMatch({
    required String sessionId,
    required String idA,
    required String idB,
    required ComparisonOutcome outcome,
  }) async {
    recordMatchCalls++;
    if (recordGate != null) {
      await recordGate!.future;
    }
    if (failNextRecord) {
      failNextRecord = false;
      throw StateError('Simulated SQLite write error');
    }
    return super.recordMatch(
      sessionId: sessionId,
      idA: idA,
      idB: idB,
      outcome: outcome,
    );
  }

  @override
  Future<void> undoLastMatch(String sessionId) {
    undoCalls++;
    return super.undoLastMatch(sessionId);
  }
}

late AppDatabase _db;
late ProviderContainer _container;
late String _sessionId;
late _CountingSessionRepo _countingRepo;

Future<ProviderContainer> _buildContainer() async {
  _db = AppDatabase.forTesting(NativeDatabase.memory());

  final namesRepo = NamesRepository(
    _db.namesDao,
    initialCatalog: const [
      Name(id: 'a-m', display: 'Alpha', gender: NameGender.male),
      Name(id: 'b-m', display: 'Beta', gender: NameGender.male),
      Name(id: 'c-m', display: 'Charlie', gender: NameGender.male),
    ],
  );
  _countingRepo =
      _CountingSessionRepo(_db.sessionDao, _db.eloMatchesDao, namesRepo);
  final session = await _countingRepo.createSession(
    poolIds: ['a-m', 'b-m', 'c-m'],
    genderFilter: 'm',
    poolSize: 3,
  );
  _sessionId = session.id;

  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();

  return ProviderContainer(overrides: [
    databaseProvider.overrideWithValue(_db),
    namesRepositoryProvider.overrideWithValue(namesRepo),
    sessionRepositoryProvider.overrideWithValue(_countingRepo),
    sharedPreferencesProvider.overrideWithValue(prefs),
  ]);
}

void main() {
  setUp(() async {
    _container = await _buildContainer();
  });

  tearDown(() async {
    _container.dispose();
    await _db.close();
  });

  test('initial state has a next match proposal', () async {
    final state = await _container.read(matchupProvider(_sessionId).future);
    expect(state.next, isNotNull);
    expect(state.isConverged, isFalse);
    expect(state.matchCount, 0);
    expect(_countingRepo.openLiveEngineCalls, 1);
  });

  test('initial state carries idToDisplay map', () async {
    final state = await _container.read(matchupProvider(_sessionId).future);
    expect(state.idToDisplay['a-m'], 'Alpha');
    expect(state.idToDisplay['b-m'], 'Beta');
    expect(state.idToDisplay['c-m'], 'Charlie');
  });

  test('record applies incrementally without replaying full history from SQLite',
      () async {
    final initial = await _container.read(matchupProvider(_sessionId).future);
    final notifier = _container.read(matchupProvider(_sessionId).notifier);
    expect(_countingRepo.openLiveEngineCalls, 1);

    final first = initial.next!;
    await notifier.record(
        first.firstId, first.secondId, ComparisonOutcome.aWins);
    final afterFirst =
        await _container.read(matchupProvider(_sessionId).future);
    expect(afterFirst.matchCount, 1);
    expect(_countingRepo.openLiveEngineCalls, 1,
        reason: 'record updates active EloEngine incrementally, no replay');

    final second = afterFirst.next!;
    await notifier.record(
        second.firstId, second.secondId, ComparisonOutcome.bWins);
    final afterSecond =
        await _container.read(matchupProvider(_sessionId).future);
    expect(afterSecond.matchCount, 2);
    expect(_countingRepo.openLiveEngineCalls, 1);
  });

  test('record persists before mutating live engine: failed write leaves engine unchanged',
      () async {
    final initial = await _container.read(matchupProvider(_sessionId).future);
    final notifier = _container.read(matchupProvider(_sessionId).notifier);
    _countingRepo.failNextRecord = true;

    await expectLater(
      () => notifier.record(
          initial.next!.firstId, initial.next!.secondId, ComparisonOutcome.aWins),
      throwsStateError,
    );

    final after = await _container.read(matchupProvider(_sessionId).future);
    expect(after.matchCount, 0,
        reason: 'live engine must not mutate if persistence throws');
  });

  test('undo replays from SQLite and decrements match count', () async {
    final initial = await _container.read(matchupProvider(_sessionId).future);
    final notifier = _container.read(matchupProvider(_sessionId).notifier);
    final proposal = initial.next!;

    await notifier.record(
        proposal.firstId, proposal.secondId, ComparisonOutcome.aWins);
    expect(_countingRepo.openLiveEngineCalls, 1);

    await notifier.undo();
    final reverted = await _container.read(matchupProvider(_sessionId).future);
    expect(reverted.matchCount, 0);
    expect(_countingRepo.openLiveEngineCalls, 2,
        reason: 'undo reloads and replays from persisted history');
  });

  test('shared _busy lock prevents concurrent undo while record is in flight',
      () async {
    final initial = await _container.read(matchupProvider(_sessionId).future);
    final notifier = _container.read(matchupProvider(_sessionId).notifier);
    final proposal = initial.next!;

    final gate = Completer<void>();
    _countingRepo.recordGate = gate;

    final recordFuture = notifier.record(
        proposal.firstId, proposal.secondId, ComparisonOutcome.aWins);
    // Attempt an overlapping undo and second record while first record awaits DB.
    final undoFuture = notifier.undo();
    final secondRecordFuture = notifier.record(
        proposal.firstId, proposal.secondId, ComparisonOutcome.bWins);

    gate.complete();
    await Future.wait([recordFuture, undoFuture, secondRecordFuture]);

    expect(_countingRepo.recordMatchCalls, 1);
    expect(_countingRepo.undoCalls, 0,
        reason: 'undo must be rejected while _busy lock is held by record');
    final after = await _container.read(matchupProvider(_sessionId).future);
    expect(after.matchCount, 1);
  });
}
