import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:mastery_core/mastery_core.dart';

import '../../../core/engine/engine_service.dart';
import '../../../shared/answer/answer_input.dart';
import '../../../shared/audio/sound_cue.dart';
import '../../../shared/painters/cell_fill_sweep.dart';
import '../../../shared/painters/shortfall_overflow.dart';
import '../../../shared/scene/seeded.dart';

export 'package:mastery_core/mastery_core.dart' show StrategyOffer;

/// Where the round is right now. Per event the flow is
/// building? -> answering -> feedback -> next; a 3rd consecutive miss detours
/// through strategyOffer -> strategyPlaying -> a remediation re-ask.
enum NurseryPhase {
  idle,
  vignette,
  building,
  answering,
  feedbackCorrect,
  feedbackMiss,
  strategyOffer,
  strategyPlaying,
  celebrating,
  hatching,
  done,
}

/// The Nursery UI choreography controller over one EngineService and its
/// mastery_core [RoundCursor]. Pedagogical sequencing (vignette practice
/// synthesis, remediation and prerequisite-probe insertion, typed requeue
/// continuation, and personalized MotorBaseline speed tiers) lives in
/// mastery_core; this controller sequences UI phases and sound cues.
class NurseryController extends ChangeNotifier {
  NurseryController(this._service, {void Function(SoundCue cue)? playCue})
    : _playCue = playCue ?? _silent;

  static void _silent(SoundCue cue) {}

  static const practiceCount = 3;

  final EngineService _service;
  final void Function(SoundCue cue) _playCue;

  /// Read-only reach into the engine (requeue debts, sampler, stats).
  EngineService get service => _service;

  /// Prompt->first-key latency for the current ask (engine law 3).
  final AnswerStopwatch stopwatch = AnswerStopwatch();

  NurseryPhase _phase = NurseryPhase.idle;
  RoundCursor? _cursor;
  StrategyOffer? _strategyOffer;
  StrategyRoute? _playingRoute;
  bool _showMeReveal = false;
  final List<Fact> _hatchQueue = [];
  int _hatchIndex = 0;
  SweepTier _sweepTier = SweepTier.slow;
  ShortfallOverflow? _shortfall;
  bool _submitting = false;

  NurseryPhase get phase => _phase;
  List<RoundEventSpec> get events => _cursor?.events ?? const [];
  int get eventIndex => _cursor?.index ?? 0;
  int get completedCount => _cursor?.completedCount ?? 0;
  RoundEventSpec? get current => _cursor?.current;
  VignetteSpec? get vignette => _cursor?.pendingVignette;
  StrategyOffer? get strategyOffer => _strategyOffer;

  /// The route now playing as a mini-vignette; null while phase is
  /// strategyPlaying means the "show me" reveal instead.
  StrategyRoute? get playingRoute => _playingRoute;
  bool get showMeReveal => _showMeReveal;

  List<Fact> get hatchQueue => List.unmodifiable(_hatchQueue);
  int get hatchIndex => _hatchIndex;
  Fact? get currentHatch =>
      _phase == NurseryPhase.hatching && _hatchIndex < _hatchQueue.length
      ? _hatchQueue[_hatchIndex]
      : null;
  SweepTier get sweepTier => _sweepTier;
  ShortfallOverflow? get shortfall => _shortfall;

  /// Display order respects the asked direction (reversed shows bxa).
  (int, int) displayFactors(RoundEventSpec spec) =>
      spec.direction == AskDirection.forward
      ? (spec.fact.a, spec.fact.b)
      : (spec.fact.b, spec.fact.a);

  /// Recognition (choice buttons) only for review asks still on picture
  /// rungs; everything else is production on the numpad.
  bool isChoice(RoundEventSpec spec) =>
      spec.kind == EventKind.review &&
      (spec.rung == Rung.grid || spec.rung == Rung.bundled);

  bool needsConstruction(RoundEventSpec spec) =>
      spec.kind == EventKind.construct ||
      spec.kind == EventKind.vignettePractice;

  /// Distractors + the true product in a seeded shuffle (stable per event,
  /// no wall-clock randomness).
  List<int> choiceOptions(RoundEventSpec spec) {
    final options = [...spec.choiceDistractors, spec.fact.product];
    final seed = seededInt(seedFor(spec.fact.a, spec.fact.b), eventIndex);
    for (var i = options.length - 1; i > 0; i--) {
      final j = seededPick(seed, i, i + 1);
      final swap = options[i];
      options[i] = options[j];
      options[j] = swap;
    }
    return options;
  }

  /// Starts (or restarts) a round. If the engine owes a strategy vignette it
  /// plays first; completion is only recorded when the child finishes it, so
  /// an interrupted vignette simply replays next time.
  void startRound() {
    _hatchQueue.clear();
    _hatchIndex = 0;
    _strategyOffer = null;
    _playingRoute = null;
    _showMeReveal = false;
    _shortfall = null;
    _cursor = _service.startRound(RoundIntent.piecing, checkVignette: true);
    if (_cursor!.pendingVignette != null) {
      _phase = NurseryPhase.vignette;
      notifyListeners();
      return;
    }
    _beginCurrentEvents();
  }

  /// The child finished watching the vignette: persist completion, then let
  /// the cursor synthesize the guided practices and assembled round.
  Future<void> vignetteFinished() async {
    final cursor = _cursor;
    final spec = cursor?.pendingVignette;
    if (cursor == null || spec == null || _phase != NurseryPhase.vignette) {
      return;
    }
    await _service.completeVignette(spec.family);
    _playCue(SoundCue.chime);
    cursor.onVignetteCompleted(
      _service.engine,
      now: clock.now(),
      practiceCount: practiceCount,
    );
    _beginCurrentEvents();
  }

  void _beginCurrentEvents() {
    if (current == null) {
      _completeRound();
      return;
    }
    _enterEvent();
  }

  void _enterEvent() {
    final spec = current;
    if (spec == null) {
      _completeRound();
      return;
    }
    if (needsConstruction(spec)) {
      _phase = NurseryPhase.building;
    } else {
      _phase = NurseryPhase.answering;
      stopwatch.promptShown();
    }
    notifyListeners();
  }

  /// The construct surface finished its manipulation; the answer step begins
  /// now, so latency measures recall of the just-built tray.
  void constructionComplete() {
    if (_phase != NurseryPhase.building) return;
    _phase = NurseryPhase.answering;
    stopwatch.promptShown();
    notifyListeners();
  }

  void answerKeyPressed() => stopwatch.keyPressed();

  Future<void> submitAnswer(int value, {required bool production}) async {
    if (_phase != NurseryPhase.answering || _submitting) return;
    final cursor = _cursor;
    final spec = cursor?.current;
    if (cursor == null || spec == null) return;
    _submitting = true;
    final correct = value == spec.fact.product;
    final now = clock.now();
    late final RecordResult result;
    try {
      result = await _service.record(
        AnswerEvent(
          fact: spec.fact,
          direction: spec.direction,
          kind: spec.kind,
          rung: spec.rung,
          correct: correct,
          latencyMs: stopwatch.firstKeyLatencyMs,
          production: production,
          at: now,
        ),
      );
    } finally {
      _submitting = false;
    }
    cursor.onAnswerRecorded(
      _service.engine,
      answered: spec,
      result: result,
      correct: correct,
      now: now,
    );
    if (result.factFired) _hatchQueue.add(spec.fact);
    if (result.familiesUnlocked.isNotEmpty) _playCue(SoundCue.chime);
    if (correct) {
      _shortfall = null;
      _sweepTier = SweepTier.fromSpeedTier(result.speedTier);
      _phase = NurseryPhase.feedbackCorrect;
      _playCue(SoundCue.settle);
    } else {
      final (a, b) = displayFactors(spec);
      _shortfall = ShortfallOverflow(a: a, b: b, answer: value);
      _strategyOffer = result.offerStrategySwitch == null
          ? null
          : _service.engine.strategyOfferFor(
              spec.fact,
              spec.direction,
              result.offerStrategySwitch!,
            );
      _phase = NurseryPhase.feedbackMiss;
      _playCue(SoundCue.miss);
    }
    notifyListeners();
  }

  /// The feedback choreography finished. A miss that tripped the 3rd-miss
  /// threshold pauses into the strategy offer; otherwise the cursor advances
  /// (handling any prerequisite probe or end-of-round typed requeue debts).
  void feedbackDone() {
    if (_phase == NurseryPhase.feedbackCorrect) {
      _advance();
      return;
    }
    if (_phase != NurseryPhase.feedbackMiss) return;
    _shortfall = null;
    if (_strategyOffer != null) {
      _phase = NurseryPhase.strategyOffer;
      notifyListeners();
      return;
    }
    _advance();
  }

  void chooseStrategy(StrategyRoute route) {
    if (_phase != NurseryPhase.strategyOffer) return;
    _playingRoute = route;
    _showMeReveal = false;
    _phase = NurseryPhase.strategyPlaying;
    notifyListeners();
  }

  /// The flash-count reveal: free, never shames, still followed by the
  /// re-ask (closure requires re-retrieval, not observation).
  void chooseShowMe() {
    if (_phase != NurseryPhase.strategyOffer) return;
    _playingRoute = null;
    _showMeReveal = true;
    _phase = NurseryPhase.strategyPlaying;
    notifyListeners();
  }

  /// The chosen route (or reveal) finished playing: insert a remediation
  /// re-ask unfolded to labeled and advance to it immediately.
  void strategyPlayed() {
    if (_phase != NurseryPhase.strategyPlaying) return;
    final cursor = _cursor;
    final offer = _strategyOffer;
    if (cursor == null || offer == null) return;
    final route = _playingRoute;
    _strategyOffer = null;
    _playingRoute = null;
    _showMeReveal = false;
    cursor.insertRemediation(
      _service.engine,
      fact: offer.fact,
      direction: offer.direction,
      strategyHint: route,
    );
    _advance();
  }

  void _advance() {
    final cursor = _cursor;
    if (cursor == null) {
      _completeRound();
      return;
    }
    final next = cursor.advance(_service.engine, now: clock.now());
    if (next != null) {
      _enterEvent();
      return;
    }
    _completeRound();
  }

  void _completeRound() {
    _phase = NurseryPhase.celebrating;
    _playCue(SoundCue.trayDone);
    notifyListeners();
  }

  void celebrationDone() {
    if (_phase != NurseryPhase.celebrating) return;
    _hatchIndex = 0;
    _phase = _hatchQueue.isEmpty ? NurseryPhase.done : NurseryPhase.hatching;
    notifyListeners();
  }

  void advanceHatch() {
    if (_phase != NurseryPhase.hatching) return;
    _hatchIndex++;
    if (_hatchIndex >= _hatchQueue.length) {
      _phase = NurseryPhase.done;
    }
    notifyListeners();
  }
}
