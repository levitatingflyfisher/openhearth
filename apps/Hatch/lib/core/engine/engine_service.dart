import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:mastery_core/mastery_core.dart';

import '../storage/app_database.dart';

/// Bridges mastery_core and SQLite: one engine per profile, fed AnswerEvents
/// and vignette completions, persisted transactionally to the append-only
/// ledger (`answer_events` + `vignette_completions`) alongside the cached
/// `engine_snapshots` blob.
///
/// Transitions are staged on an isolated engine clone before committing to
/// SQLite so a rolled-back write or retired-service error never leaves a
/// mutated in-memory MasteryEngine. If a stored snapshot is missing or
/// unreadable, the engine is rebuilt from the ledger (quarantining unreadable
/// snapshot text in `quarantined_snapshots`).
class EngineService extends ChangeNotifier {
  EngineService(this._db, this.profileId);

  final AppDatabase _db;
  final int profileId;

  late MasteryEngine _engine;
  var _loaded = false;
  Future<void> _writeQueue = Future.value();

  /// Set when the provider lets this service go (a restore or a profile
  /// removal resets it, see `stored_data_caches.dart`). From then on the
  /// database holds data this engine never saw, so it must never write: its
  /// snapshot would replace the restored progress.
  var _retired = false;

  @override
  void dispose() {
    _retired = true;
    super.dispose();
  }

  void _refuseIfRetired() {
    if (_retired) {
      throw StateError(
        'EngineService for profile $profileId was retired; its progress is '
        'out of date and must not be saved',
      );
    }
  }

  /// Direct engine access for read-only queries (samplerView, stats,
  /// familyStatus, nextVignette, pendingRequeues, pendingRequeueEntries).
  /// Mutations must go through [record] / [completeVignette] or they will not
  /// be persisted.
  MasteryEngine get engine {
    assert(_loaded, 'EngineService.load() must complete before use');
    return _engine;
  }

  Future<void> load() async {
    final now = clock.now();
    final row = await (_db.select(
      _db.engineSnapshots,
    )..where((t) => t.profileId.equals(profileId))).getSingleOrNull();
    if (row == null) {
      final hasLedger = await _hasLedgerEntries();
      if (hasLedger) {
        final rebuilt = await _rebuildFromLedger(fallbackNow: now);
        await _persistSnapshotJson(jsonEncode(rebuilt.snapshot()), at: now);
        _engine = rebuilt;
      } else {
        _engine = MasteryEngine.fresh(now: now);
      }
    } else {
      try {
        _engine = MasteryEngine.fromSnapshot(
          jsonDecode(row.json) as Map<String, Object?>,
        );
      } on FormatException {
        _engine = await _recoverFromCorruptSnapshot(row.json, now: now);
      } on TypeError {
        _engine = await _recoverFromCorruptSnapshot(row.json, now: now);
      } on ArgumentError {
        // `byName` on an unknown enum value in a snapshot from another build.
        _engine = await _recoverFromCorruptSnapshot(row.json, now: now);
      }
    }
    _loaded = true;
  }

  Future<bool> _hasLedgerEntries() async {
    final answer = await (_db.select(_db.answerEvents)
          ..where((t) => t.profileId.equals(profileId))
          ..limit(1))
        .getSingleOrNull();
    if (answer != null) return true;
    final vignette = await (_db.select(_db.vignetteCompletions)
          ..where((t) => t.profileId.equals(profileId))
          ..limit(1))
        .getSingleOrNull();
    return vignette != null;
  }

  /// An unreadable snapshot must not lock the child out or discard her
  /// progress. Quarantine the raw text in `quarantined_snapshots`, replay the
  /// append-only ledger (`answer_events` + `vignette_completions`) to rebuild
  /// mastery state, and replace the corrupt cache row in one transaction.
  Future<MasteryEngine> _recoverFromCorruptSnapshot(
    String unreadable, {
    required DateTime now,
  }) async {
    final rebuilt = await _rebuildFromLedger(fallbackNow: now);
    final rebuiltJson = jsonEncode(rebuilt.snapshot());
    await _db.transaction(() async {
      await _db
          .into(_db.quarantinedSnapshots)
          .insert(
            QuarantinedSnapshotsCompanion.insert(
              profileId: profileId,
              kind: 'engine',
              payload: unreadable,
              quarantinedAt: now,
            ),
          );
      await _persistSnapshotJson(rebuiltJson, at: now);
    });
    return rebuilt;
  }

  /// Replays the profile's append-only ledger (`answer_events` interleaved
  /// with `vignette_completions` via `afterAnswerEventId`) into a fresh
  /// MasteryEngine.
  Future<MasteryEngine> _rebuildFromLedger({
    required DateTime fallbackNow,
  }) async {
    final answerRows = await (_db.select(_db.answerEvents)
          ..where((t) => t.profileId.equals(profileId))
          ..orderBy([(t) => OrderingTerm.asc(t.id)]))
        .get();
    final vignetteRows = await (_db.select(_db.vignetteCompletions)
          ..where((t) => t.profileId.equals(profileId))
          ..orderBy([
            (t) => OrderingTerm.asc(t.afterAnswerEventId),
            (t) => OrderingTerm.asc(t.id),
          ]))
        .get();

    final profile = await (_db.select(
      _db.profiles,
    )..where((t) => t.id.equals(profileId))).getSingleOrNull();
    final createdAt = profile?.createdAt ?? fallbackNow;
    final rebuilt = MasteryEngine.fresh(now: createdAt);

    var vIndex = 0;
    void applyVignettesUpTo(int answerId) {
      while (vIndex < vignetteRows.length &&
          vignetteRows[vIndex].afterAnswerEventId <= answerId) {
        final v = vignetteRows[vIndex++];
        final family = Family.values.asNameMap()[v.family];
        if (family != null &&
            rebuilt.familyStatus(family) != FamilyStatus.locked) {
          rebuilt.markVignetteComplete(family, now: v.completedAt);
        }
      }
    }

    applyVignettesUpTo(0);

    for (final row in answerRows) {
      final at = row.atMs != null
          ? DateTime.fromMillisecondsSinceEpoch(row.atMs!)
          : row.at;
      rebuilt.record(
        AnswerEvent(
          fact: Fact(row.factA, row.factB),
          direction: AskDirection.values[row.direction],
          kind: EventKind.values[row.kind],
          rung: Rung.values[row.rung],
          correct: row.correct,
          latencyMs: row.latencyMs,
          production: row.production,
          at: at,
        ),
      );
      applyVignettesUpTo(row.id);
    }

    while (vIndex < vignetteRows.length) {
      final v = vignetteRows[vIndex++];
      final family = Family.values.asNameMap()[v.family];
      if (family != null &&
          rebuilt.familyStatus(family) != FamilyStatus.locked) {
        rebuilt.markVignetteComplete(family, now: v.completedAt);
      }
    }

    return rebuilt;
  }

  RoundSpec assembleRound(RoundIntent intent) =>
      engine.assembleRound(intent, now: clock.now());

  RoundCursor startRound(RoundIntent intent, {bool checkVignette = false}) =>
      engine.startRound(
        intent,
        now: clock.now(),
        checkVignette: checkVignette,
      );

  SamplerView samplerView() => engine.samplerView(now: clock.now());

  EngineStats stats() => engine.stats(now: clock.now());

  Future<T> _enqueueWrite<T>(Future<T> Function() action) {
    _refuseIfRetired();
    final previous = _writeQueue;
    final completer = Completer<T>();
    _writeQueue = previous.then((_) async {
      try {
        final result = await action();
        completer.complete(result);
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<RecordResult> record(AnswerEvent event) async {
    _refuseIfRetired();
    return _enqueueWrite(() async {
      _refuseIfRetired();
      final now = clock.now();
      // Stage transition on a clone first so a failed transaction or retirement
      // never leaves the live in-memory engine diverged from SQLite.
      final staged = engine.clone();
      final result = staged.record(event);
      final nextJson = jsonEncode(staged.snapshot());

      await _db.transaction(() async {
        _refuseIfRetired();
        await _db
            .into(_db.answerEvents)
            .insert(
              AnswerEventsCompanion.insert(
                profileId: profileId,
                factA: event.fact.a,
                factB: event.fact.b,
                direction: event.direction.index,
                kind: event.kind.index,
                rung: event.rung.index,
                correct: event.correct,
                latencyMs: Value(event.latencyMs),
                production: event.production,
                at: event.at,
                atMs: Value(event.at.millisecondsSinceEpoch),
              ),
            );
        await _persistSnapshotJson(nextJson, at: now);
      });

      if (!_retired) {
        _engine = staged;
        notifyListeners();
      }
      return result;
    });
  }

  Future<void> completeVignette(Family family) async {
    _refuseIfRetired();
    return _enqueueWrite(() async {
      _refuseIfRetired();
      final now = clock.now();
      final staged = engine.clone();
      staged.markVignetteComplete(family, now: now);
      final nextJson = jsonEncode(staged.snapshot());

      await _db.transaction(() async {
        _refuseIfRetired();
        final lastEvent =
            await (_db.select(_db.answerEvents)
                  ..where((t) => t.profileId.equals(profileId))
                  ..orderBy([(t) => OrderingTerm.desc(t.id)])
                  ..limit(1))
                .getSingleOrNull();
        await _db
            .into(_db.vignetteCompletions)
            .insert(
              VignetteCompletionsCompanion.insert(
                profileId: profileId,
                family: family.name,
                completedAt: now,
                afterAnswerEventId: Value(lastEvent?.id ?? 0),
              ),
            );
        await _persistSnapshotJson(nextJson, at: now);
      });

      if (!_retired) {
        _engine = staged;
        notifyListeners();
      }
    });
  }

  /// Checks retirement right before writing: a save queued behind a restore
  /// runs after it, and throwing here rolls back the entire transaction.
  Future<void> _persistSnapshotJson(String json, {required DateTime at}) async {
    _refuseIfRetired();
    await _db
        .into(_db.engineSnapshots)
        .insertOnConflictUpdate(
          EngineSnapshotsCompanion.insert(
            profileId: Value(profileId),
            json: json,
            updatedAt: at,
          ),
        );
  }
}
