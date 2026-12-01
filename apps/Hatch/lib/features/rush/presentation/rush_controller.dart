import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:mastery_core/mastery_core.dart';

import '../../../core/engine/engine_service.dart';
import '../../../shared/answer/answer_input.dart';
import '../../../shared/audio/sound_cue.dart';
import '../../../shared/painters/painters.dart';
import '../data/rush_best_store.dart';
import '../domain/rush_copy.dart';
import '../domain/rush_ghost.dart';

/// Where the round is right now. The screen renders per phase; juice phases
/// (sweep/teach) end when the screen's animation completes and it calls
/// [RushController.advance].
enum RushPhase { assembling, prompt, sweep, teach, done, empty }

/// Drives one Hatch Rush round over [EngineService] and mastery_core's
/// [RoundCursor]. Every answer is persisted through [EngineService] the moment
/// it lands, and round sequencing (requeues preserving AskDirection,
/// prerequisite probes, and personalized MotorBaseline speed tiers) stays in
/// mastery_core.
///
/// Time flows only through package:clock and is used solely for the ghost
/// race and the stored best run; it is never surfaced as a clock, countdown
/// or visible number anywhere (refuse-list).
class RushController extends ChangeNotifier {
  RushController({
    required EngineService engine,
    required RushBestStore bestStore,
    void Function(SoundCue cue)? playCue,
  }) : _engine = engine,
       _bestStore = bestStore,
       _playCue = playCue ?? _silent;

  static void _silent(SoundCue _) {}

  /// Below this the round would not feel like a rush; the screen shows the
  /// friendly "more eggs" state instead.
  static const minRoundEvents = 6;

  /// The teach moment, compressed for the arcade register: long enough to
  /// read the shortfall/overflow, short enough to keep the round's pulse.
  static const teachDuration = Duration(milliseconds: 1200);

  final EngineService _engine;
  final RushBestStore _bestStore;
  final void Function(SoundCue cue) _playCue;
  final AnswerStopwatch _stopwatch = AnswerStopwatch();

  RushPhase _phase = RushPhase.assembling;
  RoundCursor? _cursor;
  int _target = 0;
  int _hatched = 0;
  final List<int> _cumulativeMs = [];
  DateTime? _startedAt;
  RushGhost? _ghost;
  SweepTier _sweepTier = SweepTier.medium;
  ShortfallOverflow? _teach;
  Rung _teachRung = Rung.bare;
  RushOutcome? _outcome;
  bool _recording = false;
  bool _disposed = false;

  RushPhase get phase => _phase;

  RoundEventSpec? get current => _cursor?.current;

  /// Eggs hatched so far (correct retrievals). Fills the event dots and the
  /// caterpillar: position in the round, NOT a timer.
  int get hatched => _hatched;

  /// Total eggs this round owes: the assembled size, plus any prerequisite
  /// probes or stale requeue debts swept in at the end (law-8 closure).
  int get target => _target;

  RushGhost? get ghost => _ghost;
  SweepTier get sweepTier => _sweepTier;
  ShortfallOverflow? get teach => _teach;
  Rung get teachRung => _teachRung;
  RushOutcome? get outcome => _outcome;

  /// Recorded per completed event for the best-run store; exposed for tests,
  /// never for display.
  List<int> get cumulativeMs => List.unmodifiable(_cumulativeMs);

  /// Prompt orientation respects the asked direction (a reversed ask shows
  /// bxa, the twin ordering, law 4).
  int get promptA {
    final spec = current;
    if (spec == null) return 0;
    return spec.direction == AskDirection.forward ? spec.fact.a : spec.fact.b;
  }

  int get promptB {
    final spec = current;
    if (spec == null) return 0;
    return spec.direction == AskDirection.forward ? spec.fact.b : spec.fact.a;
  }

  double get selfProgress => _target == 0 ? 0 : _hatched / _target;

  int get elapsedMs {
    final started = _startedAt;
    return started == null ? 0 : clock.now().difference(started).inMilliseconds;
  }

  /// The ghost's live track position, or null on a first run (solo race).
  /// Pace-matched against the CURRENT [_target], so a round that grows
  /// mid-flight stretches the ghost with it rather than handing the child a
  /// race she cannot lose.
  double? get ghostProgress => _ghost?.progressAtFor(elapsedMs, _target);

  /// Assembles a bee round and opens the race. Also serves as the instant
  /// "again?" restart: it re-reads the best run so the shadow the child just
  /// set immediately races the next round.
  Future<void> begin() async {
    _cursor = null;
    _target = 0;
    _hatched = 0;
    _cumulativeMs.clear();
    _ghost = null;
    _teach = null;
    _outcome = null;
    _recording = false;

    final cursor = _engine.startRound(RoundIntent.bee);
    if (cursor.events.length < minRoundEvents) {
      _phase = RushPhase.empty;
      _notify();
      return;
    }
    _cursor = cursor;
    _target = cursor.events.length;
    final best = await _bestStore.read(_engine.profileId);
    _ghost = best == null || best.isEmpty ? null : RushGhost(best);
    _startedAt = clock.now();
    _playCue(SoundCue.rushStart);
    _phase = RushPhase.prompt;
    _stopwatch.promptShown();
    _notify();
  }

  /// First numpad key marks latency (prompt->first keypress, engine law 3).
  void onFirstKey() => _stopwatch.keyPressed();

  /// Records the answer against the real engine, then hands the screen a
  /// sweep (correct) or a teach moment (wrong). The [RoundCursor] appends
  /// typed re-asks on misses and inserts prerequisite probes on chronic misses.
  Future<void> submit(int answer) async {
    if (_phase != RushPhase.prompt || _recording) return;
    final cursor = _cursor;
    final spec = cursor?.current;
    if (cursor == null || spec == null) return;
    _recording = true;
    final latency = _stopwatch.firstKeyLatencyMs;
    final correct = answer == spec.fact.product;
    final now = clock.now();
    late final RecordResult result;
    try {
      result = await _engine.record(
        AnswerEvent(
          fact: spec.fact,
          direction: spec.direction,
          kind: spec.kind,
          rung: spec.rung,
          correct: correct,
          latencyMs: latency,
          production: true,
          at: now,
        ),
      );
    } finally {
      _recording = false;
    }
    final delta = cursor.onAnswerRecorded(
      _engine.engine,
      answered: spec,
      result: result,
      correct: correct,
      now: now,
    );
    _target += delta;
    if (correct) {
      _cumulativeMs.add(elapsedMs);
      _hatched++;
      final tier = latency == null ? SpeedTier.medium : result.speedTier;
      _sweepTier = SweepTier.fromSpeedTier(tier);
      _phase = RushPhase.sweep;
      _playCue(SoundCue.settle);
      _playCue(switch (_sweepTier) {
        SweepTier.fast => SoundCue.sweepFast,
        SweepTier.medium => SoundCue.sweepMedium,
        SweepTier.slow => SoundCue.sweepSlow,
      });
    } else {
      _teach = ShortfallOverflow(a: promptA, b: promptB, answer: answer);
      _teachRung = spec.rung;
      _phase = RushPhase.teach;
      _playCue(SoundCue.miss);
    }
    _notify();
  }

  /// Called by the screen when the sweep/teach choreography finishes; moves
  /// to the next prompt or closes the round once no requeue debt remains.
  Future<void> advance() async {
    if (_phase != RushPhase.sweep && _phase != RushPhase.teach) return;
    final cursor = _cursor;
    if (cursor == null) return;
    _teach = null;
    final before = cursor.events.length;
    final next = cursor.advance(_engine.engine, now: clock.now());
    final added = cursor.events.length - before;
    if (added > 0) _target += added;
    if (next == null) {
      await _finish();
      return;
    }
    _phase = RushPhase.prompt;
    _stopwatch.promptShown();
    _notify();
  }

  Future<void> again() => begin();

  Future<void> _finish() async {
    final run = RushGhost(_cumulativeMs);
    final best = await _bestStore.read(_engine.profileId);
    final standing = best == null || best.isEmpty ? null : RushGhost(best);
    if (_cumulativeMs.isEmpty) {
      // Nothing was hatched, so there is nothing to store or celebrate; the
      // round still closes warmly rather than dead-ending.
      _outcome = RushOutcome.goodRush;
    } else if (standing == null) {
      _outcome = RushOutcome.firstRush;
      await _bestStore.write(_engine.profileId, _cumulativeMs);
    } else if (run.pace < standing.pace) {
      // Pace, not total: this round may be longer than the stored one, and
      // "quicker" has to mean quicker per egg or every long round loses.
      _outcome = RushOutcome.personalBest;
      await _bestStore.write(_engine.profileId, _cumulativeMs);
    } else {
      // Slower than her best is still a completed round: warm, never
      // negative, and the stored best stays hers to race again.
      _outcome = RushOutcome.goodRush;
    }
    _phase = RushPhase.done;
    _playCue(SoundCue.trayDone);
    if (_outcome != RushOutcome.goodRush) _playCue(SoundCue.chime);
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
