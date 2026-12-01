import 'package:mastery_core/mastery_core.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  group('typed requeue entries', () {
    test('pendingRequeueEntries preserves AskDirection and survives snapshot', () {
      final engine = matureEngine();
      const missed = Fact(3, 8);
      engine.record(
        ev(
          missed,
          at: onDay(3),
          direction: AskDirection.reversed,
          correct: false,
          latencyMs: 3000,
        ),
      );

      expect(engine.pendingRequeueEntries, [
        const RequeueEntry(fact: missed, direction: AskDirection.reversed),
      ]);

      final restored = MasteryEngine.fromSnapshot(engine.snapshot());
      expect(restored.pendingRequeueEntries, [
        const RequeueEntry(fact: missed, direction: AskDirection.reversed),
      ]);

      final specs = restored.requeueSpecs(
        intent: RoundIntent.bee,
        now: onDay(3, minute: 1),
      );
      expect(specs, hasLength(1));
      expect(specs.single.fact, missed);
      expect(specs.single.direction, AskDirection.reversed);
      expect(specs.single.kind, EventKind.bee);
    });
  });

  group('RoundCursor', () {
    test('vignette flow synthesizes guided practices then assembled round', () {
      final engine = MasteryEngine.fresh(now: day0);
      final cursor = engine.startRound(
        RoundIntent.piecing,
        now: day0,
        checkVignette: true,
      );

      expect(cursor.pendingVignette, isNotNull);
      expect(cursor.pendingVignette!.family, Family.x2);
      expect(cursor.events, isEmpty);

      engine.markVignetteComplete(Family.x2, now: day0);
      cursor.onVignetteCompleted(engine, now: day0);

      expect(cursor.pendingVignette, isNull);
      expect(cursor.events.length, greaterThan(3));
      for (final spec in cursor.events.take(3)) {
        expect(spec.kind, EventKind.vignettePractice);
        expect(spec.rung, Rung.grid);
        expect(spec.direction, AskDirection.forward);
        expect(spec.fact.a, greaterThan(0));
      }
    });

    test('inserts prerequisiteProbe immediately after 5th consecutive miss', () {
      final engine = matureEngine();
      // 4x7 is owned by Family.x4 (foldDouble -> component fact 2x7).
      const derivedFact = Fact(4, 7);
      const expectedComponent = Fact(2, 7);
      // Seed 4x7 as started so misses are non-probe misses.
      engine.record(
        ev(
          derivedFact,
          at: onDay(3),
          kind: EventKind.review,
          rung: Rung.labeled,
          correct: true,
          latencyMs: 2500,
        ),
      );

      final cursor = engine.startRound(
        RoundIntent.piecing,
        now: onDay(3, minute: 1),
      );
      final currentSpec = cursor.current!;

      RecordResult? lastResult;
      for (var i = 0; i < 5; i++) {
        lastResult = engine.record(
          ev(
            derivedFact,
            at: onDay(3, minute: 2 + i),
            kind: EventKind.review,
            rung: Rung.labeled,
            correct: false,
            latencyMs: 3200,
          ),
        );
      }
      expect(lastResult!.prerequisiteProbe, expectedComponent);

      final delta = cursor.onAnswerRecorded(
        engine,
        answered: currentSpec,
        result: lastResult,
        correct: false,
        now: onDay(3, minute: 10),
      );
      expect(delta, 1);

      final next = cursor.advance(engine, now: onDay(3, minute: 11));
      expect(next, isNotNull);
      expect(next!.fact, expectedComponent);
      expect(next.kind, EventKind.probe);
      expect(next.direction, AskDirection.forward);
    });

    test('piecing continuation preserves AskDirection on reversed requeues', () {
      final engine = matureEngine();
      final cursor = engine.startRound(
        RoundIntent.piecing,
        now: onDay(3),
      );
      // Drain the initial queue without triggering misses on those items.
      while (cursor.index < cursor.events.length - 1) {
        cursor.advance(engine, now: onDay(3, minute: 1));
      }
      // Record a reversed miss that is not yet in the queue.
      const missed = Fact(2, 9);
      engine.record(
        ev(
          missed,
          at: onDay(3, minute: 2),
          direction: AskDirection.reversed,
          kind: EventKind.review,
          rung: Rung.bare,
          correct: false,
          latencyMs: 3000,
        ),
      );

      final continuation = cursor.advance(engine, now: onDay(3, minute: 3));
      expect(continuation, isNotNull);
      expect(continuation!.fact, missed);
      expect(continuation.direction, AskDirection.reversed);
      expect(continuation.kind, EventKind.review);
    });

    test('bee continuation preserves AskDirection for leftover requeues', () {
      final engine = matureEngine();
      final cursor = engine.startRound(
        RoundIntent.bee,
        now: onDay(3),
      );
      // Drain initial events.
      while (cursor.index < cursor.events.length - 1) {
        cursor.advance(engine, now: onDay(3, minute: 1));
      }
      const leftover = Fact(2, 7);
      engine.record(
        ev(
          leftover,
          at: onDay(3, minute: 2),
          direction: AskDirection.reversed,
          kind: EventKind.bee,
          rung: Rung.bare,
          correct: false,
          latencyMs: 2800,
        ),
      );

      final continuation = cursor.advance(engine, now: onDay(3, minute: 3));
      expect(continuation, isNotNull);
      expect(continuation!.fact, leftover);
      expect(continuation.direction, AskDirection.reversed);
      expect(continuation.kind, EventKind.bee);
    });

    test('insertRemediation seats a labeled remediation ask immediately next', () {
      final engine = matureEngine();
      final cursor = engine.startRound(RoundIntent.piecing, now: onDay(3));
      const fact = Fact(4, 6);
      cursor.insertRemediation(
        engine,
        fact: fact,
        direction: AskDirection.reversed,
        strategyHint: StrategyRoute.foldDouble,
      );

      final next = cursor.advance(engine, now: onDay(3, minute: 1));
      expect(next, isNotNull);
      expect(next!.fact, fact);
      expect(next.direction, AskDirection.reversed);
      expect(next.kind, EventKind.remediation);
      expect(next.rung, Rung.labeled);
      expect(next.strategyHint, StrategyRoute.foldDouble);
    });
  });

  group('personalized MotorBaseline speed tiers', () {
    test('classifies latency relative to each learner motor baseline', () {
      final fastTypist = MasteryEngine.fresh(now: day0);
      final slowMotor = MasteryEngine.fresh(now: day0);

      // Feed 12 symbolic production samples to personalize each MotorBaseline.
      for (var i = 0; i < 12; i++) {
        final fact = Fact(2, 2 + (i % 8));
        fastTypist.record(
          ev(
            fact,
            at: onDay(0, minute: i + 1),
            kind: EventKind.review,
            rung: Rung.bare,
            correct: true,
            latencyMs: 400,
            production: true,
          ),
        );
        slowMotor.record(
          ev(
            fact,
            at: onDay(0, minute: i + 1),
            kind: EventKind.review,
            rung: Rung.bare,
            correct: true,
            latencyMs: 1300,
            production: true,
          ),
        );
      }

      // fastTypist: baseline 400 + 1700 recall budget = 2100ms fast threshold.
      // slowMotor: baseline 1300 + 1700 recall budget = 3000ms fast threshold.
      expect(fastTypist.fastThresholdMs, 2100);
      expect(slowMotor.fastThresholdMs, 3000);

      // Same 2400ms latency is medium for fastTypist, fast for slowMotor.
      expect(fastTypist.classifyLatency(2400), SpeedTier.medium);
      expect(slowMotor.classifyLatency(2400), SpeedTier.fast);

      // Untimed respects fallback.
      expect(fastTypist.classifyLatency(null), SpeedTier.slow);
      expect(
        fastTypist.classifyLatency(null, untimedFallback: SpeedTier.medium),
        SpeedTier.medium,
      );

      // RecordResult carries the pre-sample SpeedTier.
      final resFast = fastTypist.record(
        ev(
          const Fact(2, 5),
          at: onDay(0, minute: 30),
          kind: EventKind.review,
          rung: Rung.bare,
          correct: true,
          latencyMs: 2400,
          production: true,
        ),
      );
      final resSlow = slowMotor.record(
        ev(
          const Fact(2, 5),
          at: onDay(0, minute: 30),
          kind: EventKind.review,
          rung: Rung.bare,
          correct: true,
          latencyMs: 2400,
          production: true,
        ),
      );
      expect(resFast.speedTier, SpeedTier.medium);
      expect(resSlow.speedTier, SpeedTier.fast);
    });
  });
}
