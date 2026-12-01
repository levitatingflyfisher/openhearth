import 'engine.dart';
import 'events.dart';
import 'fact.dart';
import 'views.dart';

/// Pedagogical round progression cursor owned by mastery_core.
///
/// Tracks the active queue of events for one Nursery (piecing) or Rush (bee)
/// round, handling vignette practice synthesis, remediation re-asks,
/// prerequisite probes on chronic misses, and typed requeue continuation that
/// preserves AskDirection. UI controllers drive choreography and call cursor
/// transitions without duplicating sequencing rules.
class RoundCursor {
  RoundCursor._({
    required this.intent,
    required List<RoundEventSpec> events,
    VignetteSpec? pendingVignette,
  }) : _events = events,
       _pendingVignette = pendingVignette;

  /// Opens a new round against [engine] at [now]. When [checkVignette] is true
  /// and [engine.nextVignette] returns a due vignette, the cursor pauses at
  /// [pendingVignette] until [onVignetteCompleted] is called.
  factory RoundCursor.start(
    MasteryEngine engine, {
    required RoundIntent intent,
    required DateTime now,
    bool checkVignette = false,
  }) {
    if (checkVignette) {
      final due = engine.nextVignette();
      if (due != null) {
        return RoundCursor._(
          intent: intent,
          events: [],
          pendingVignette: due,
        );
      }
    }
    final round = engine.assembleRound(intent, now: now);
    return RoundCursor._(
      intent: intent,
      events: List<RoundEventSpec>.of(round.events),
    );
  }

  final RoundIntent intent;
  final List<RoundEventSpec> _events;
  int _index = 0;
  VignetteSpec? _pendingVignette;

  List<RoundEventSpec> get events => List.unmodifiable(_events);
  int get index => _index;
  int get completedCount => _index < _events.length ? _index : _events.length;
  RoundEventSpec? get current =>
      _index < _events.length ? _events[_index] : null;
  VignetteSpec? get pendingVignette => _pendingVignette;
  bool get isComplete => _pendingVignette == null && _index >= _events.length;

  /// Populates the round after the child finishes watching [pendingVignette]:
  /// leads with [practiceCount] forced practices for the taught family, then
  /// appends the engine's freshly assembled round.
  void onVignetteCompleted(
    MasteryEngine engine, {
    required DateTime now,
    int practiceCount = 3,
  }) {
    final spec = _pendingVignette;
    if (spec == null) {
      return;
    }
    _pendingVignette = null;
    final practices = engine.vignettePracticeSpecs(spec, count: practiceCount);
    final assembled = engine.assembleRound(intent, now: now).events;
    _events
      ..clear()
      ..addAll(practices)
      ..addAll(assembled);
    _index = 0;
  }

  /// Applies pedagogical queue updates produced by recording [answered].
  ///
  /// - If [result.prerequisiteProbe] is set (chronic failure, law 5), inserts
  ///   a diagnostic probe for the prerequisite component fact immediately next
  ///   (at `index + 1`).
  /// - In [RoundIntent.bee] rounds, a miss that opened a requeue appends a
  ///   typed re-ask (preserving [answered.direction] and using the fact's
  ///   current demoted rung) to the end of the queue.
  ///
  /// Returns the net change in round completion obligations (used by Rush to
  /// keep its target egg count accurate).
  int onAnswerRecorded(
    MasteryEngine engine, {
    required RoundEventSpec answered,
    required RecordResult result,
    required bool correct,
    required DateTime now,
  }) {
    var deltaObligations = 0;

    final prereq = result.prerequisiteProbe;
    if (prereq != null) {
      final nextIndex = _index + 1;
      final alreadyNext =
          nextIndex < _events.length &&
          _events[nextIndex].fact == prereq &&
          _events[nextIndex].kind == EventKind.probe;
      if (!alreadyNext) {
        _events.insert(
          nextIndex,
          engine.prerequisiteProbeSpec(prereq, now: now),
        );
        deltaObligations++;
      }
    }

    if (intent == RoundIntent.bee && !correct) {
      if (result.requeue != null) {
        _events.add(
          engine.reAskSpec(
            fact: answered.fact,
            direction: answered.direction,
            intent: RoundIntent.bee,
            now: now,
          ),
        );
      } else {
        deltaObligations--;
      }
    }

    return deltaObligations;
  }

  /// Inserts a remediation re-ask immediately after the current slot once a
  /// strategy replay (or show-me reveal) has finished playing.
  void insertRemediation(
    MasteryEngine engine, {
    required Fact fact,
    required AskDirection direction,
    StrategyRoute? strategyHint,
  }) {
    _events.insert(
      _index + 1,
      engine.remediationSpec(
        fact: fact,
        direction: direction,
        strategyHint: strategyHint,
      ),
    );
  }

  /// Advances to the next event. When the initial queue is exhausted, checks
  /// [engine.pendingRequeueEntries] and appends typed continuation asks (with
  /// each missed AskDirection preserved) so a round never closes with open
  /// requeue debt (law 8). Returns null when the round is complete.
  RoundEventSpec? advance(MasteryEngine engine, {required DateTime now}) {
    _index++;
    if (_index < _events.length) {
      return _events[_index];
    }
    if (engine.pendingRequeueEntries.isNotEmpty) {
      final continuations = engine.requeueSpecs(intent: intent, now: now);
      if (continuations.isNotEmpty) {
        _events.addAll(continuations);
        return _events[_index];
      }
    }
    return null;
  }
}
