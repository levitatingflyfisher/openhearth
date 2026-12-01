import 'dart:math' as math;

import 'package:study_core/study_core.dart';
import 'package:test/test.dart';

void main() {
  group('NeuroFSRS-v6+ physics and monotonicity laws', () {
    test('Law 1: R(0, S) == 1.0, R(S, S) == 0.9, strict time decay, exact inverse',
        () {
      final rng = math.Random(42);
      for (var i = 0; i < 1000; i++) {
        final s = 0.1 + rng.nextDouble() * 1500.0;
        final alpha = 0.05 + rng.nextDouble() * 0.75;
        expect(fsrs6Retrievability(0.0, s, alpha), closeTo(1.0, 1e-12));
        expect(fsrs6Retrievability(s, s, alpha), closeTo(0.9, 1e-12));

        final t1 = rng.nextDouble() * 400.0;
        final t2 = t1 + 0.01 + rng.nextDouble() * 400.0;
        expect(
          fsrs6Retrievability(t2, s, alpha),
          lessThan(fsrs6Retrievability(t1, s, alpha)),
        );

        final targetR = 0.70 + rng.nextDouble() * 0.27;
        final ivl = fsrs6AnalyticInterval(s, alpha, desiredRetention: targetR);
        expect(fsrs6Retrievability(ivl, s, alpha), closeTo(targetR, 1e-9));
      }
    });

    test('Laws 2, 3, 4: grade ordering, lapse contraction, and interval floor over 1000 trials',
        () {
      final rng = math.Random(2026);
      for (var i = 0; i < 1000; i++) {
        final prevS = 0.2 + rng.nextDouble() * 500.0;
        final prevD = 1.0 + rng.nextDouble() * 9.0;
        final prevAlpha = 0.05 + rng.nextDouble() * 0.75;
        final prevIvl = 1 + rng.nextInt(200);
        final elapsed = 1 + rng.nextInt(300);

        final base = NeuroFsrsCardState(
          itemId: 'card-$i',
          stability: prevS,
          difficulty: prevD,
          alpha: prevAlpha,
          dueEpochDay: 1000 + prevIvl,
          lastIntervalDays: prevIvl,
          reps: 2 + rng.nextInt(10),
          lapses: rng.nextInt(4),
          lastReviewEpochDay: 1000,
        );

        final results = [
          for (final g in Grade.values)
            scheduleNeuroFsrsAnalyticalFallback(
              state: base,
              grade: g,
              todayEpochDay: 1000 + elapsed,
            ),
        ];

        // Law 3: Lapse contraction S'(Again) <= S_prev
        expect(results[0].nextState.stability, lessThanOrEqualTo(prevS + 1e-9));

        // Law 2: Grade ordering S'(1) <= S'(2) <= S'(3) <= S'(4)
        expect(
          results[0].nextState.stability,
          lessThanOrEqualTo(results[1].nextState.stability + 1e-9),
        );
        expect(
          results[1].nextState.stability,
          lessThanOrEqualTo(results[2].nextState.stability + 1e-9),
        );
        expect(
          results[2].nextState.stability,
          lessThanOrEqualTo(results[3].nextState.stability + 1e-9),
        );

        // Law 4: Trellis monotonic interval floor on Hard/Good/Easy
        for (final idx in const [1, 2, 3]) {
          expect(
            results[idx].intervalDays,
            greaterThanOrEqualTo(math.min(kFsrsMaxIntervalDays, prevIvl + 1)),
          );
          expect(results[idx].nextState.alpha, inInclusiveRange(0.05, 0.80));
          expect(results[idx].nextState.difficulty, inInclusiveRange(1.0, 10.0));
        }
        expect(results[0].intervalDays, lessThanOrEqualTo(results[1].intervalDays));
        expect(results[1].intervalDays, lessThanOrEqualTo(results[2].intervalDays));
        expect(results[2].intervalDays, lessThanOrEqualTo(results[3].intervalDays));
      }
    });

    test('buildNeuroFsrsTensorInputs matches exact 18-dim training layout', () {
      final initial = NeuroFsrsCardState.initial('item-1', 20000);
      final inp0 = buildNeuroFsrsTensorInputs(
        state: initial,
        grade: Grade.good,
        todayEpochDay: 20000,
        rung: 2,
        itemType: ItemType.qa,
      );
      expect(inp0.inputX.length, 18);
      expect(inp0.prevH.length, 96);
      expect(inp0.userU.length, 16);
      expect(inp0.prevS.single, 0.0);
      expect(inp0.prevD.single, 5.0);
      expect(inp0.inputX[0], 0.0); // log1p(0)
      expect(inp0.inputX[1], 0.0); // log1p(0)
      expect(inp0.inputX[2], 1.0); // is_same_day
      expect(inp0.inputX[3], 0.0); // sched_ratio
      expect(inp0.inputX[4], 0.0); // Again
      expect(inp0.inputX[5], 0.0); // Hard
      expect(inp0.inputX[6], 1.0); // Good
      expect(inp0.inputX[7], 0.0); // Easy
      expect(inp0.inputX[8], 0.0); // log1p(0)
      expect(inp0.inputX[9], closeTo(0.5, 1e-6)); // d / 10
      expect(inp0.inputX[10], 1.0); // r_pred on first review
      expect(inp0.inputX[14], closeTo(0.5, 1e-6)); // rung 2 / 4
      expect(inp0.inputX[15], closeTo(0.35, 1e-6)); // qa scalar
      expect(inp0.inputX[16], 0.0); // prereq_avg_r
      expect(inp0.inputX[17], 0.0); // log1p(duration)
    });

    test('NeuroFsrsCardState JSON roundtrip preserves hidden state and alpha', () {
      final h = List<double>.generate(96, (i) => (i - 48) * 0.01);
      final state = NeuroFsrsCardState(
        itemId: 'k-1',
        stability: 10.205731,
        difficulty: 1.42269,
        alpha: 0.422221,
        dueEpochDay: 20014,
        lastIntervalDays: 10,
        reps: 2,
        lapses: 0,
        lastReviewEpochDay: 20004,
        hiddenState: h,
      );
      final restored = NeuroFsrsCardState.fromJson('k-1', state.toJson());
      expect(restored.stability, closeTo(state.stability, 1e-9));
      expect(restored.difficulty, closeTo(state.difficulty, 1e-9));
      expect(restored.alpha, closeTo(state.alpha, 1e-9));
      expect(restored.lastIntervalDays, 10);
      expect(restored.hiddenState.length, 96);
      expect(restored.hiddenState[0], closeTo(-0.48, 1e-9));
      expect(restored.hiddenState[95], closeTo(0.47, 1e-9));
    });
  });

  group('TrellisPrereq-DAG solver (Tarjan SCC + FAS + Hasse)', () {
    test('reconstructs scrambled 5-concept chain and prunes transitive shortcuts', () {
      // Concepts: 0=Backprop, 1=Limits, 2=Transformers, 3=Derivatives, 4=Chain Rule
      // True chain: 1 -> 3 -> 4 -> 0 -> 2, plus transitive shortcuts 1->4 and 3->0.
      final order = [1, 3, 4, 0, 2];
      final rank = {for (var idx = 0; idx < order.length; idx++) order[idx]: idx};
      final pairProbs = <(int, int), PrereqPairProbs>{};
      for (var i = 0; i < 5; i++) {
        for (var j = 0; j < 5; j++) {
          if (i == j) continue;
          final ri = rank[i]!;
          final rj = rank[j]!;
          if (rj == ri + 1) {
            pairProbs[(i, j)] = const PrereqPairProbs(
              none: 0.05,
              aBeforeB: 0.90,
              bBeforeA: 0.05,
            );
          } else if (ri == rj + 1) {
            pairProbs[(i, j)] = const PrereqPairProbs(
              none: 0.05,
              aBeforeB: 0.05,
              bBeforeA: 0.90,
            );
          } else if ((i == 1 && j == 4) || (i == 3 && j == 0)) {
            // Transitive shortcuts that Hasse reduction must prune.
            pairProbs[(i, j)] = const PrereqPairProbs(
              none: 0.25,
              aBeforeB: 0.70,
              bBeforeA: 0.05,
            );
          } else if ((i == 4 && j == 1) || (i == 0 && j == 3)) {
            pairProbs[(i, j)] = const PrereqPairProbs(
              none: 0.25,
              aBeforeB: 0.05,
              bBeforeA: 0.70,
            );
          } else {
            pairProbs[(i, j)] = const PrereqPairProbs(
              none: 0.90,
              aBeforeB: 0.05,
              bBeforeA: 0.05,
            );
          }
        }
      }

      final dag = reconstructPrereqDag(
        nodeCount: 5,
        pairProbs: pairProbs,
        usedNeuralModel: true,
      );
      expect(dag.isAcyclic, isTrue);
      expect(dag.removedCycleEdges, isEmpty);
      expect(dag.prunedTransitiveEdges.length, 2);
      expect(dag.topoOrder, [1, 3, 4, 0, 2]);
      expect(
        dag.hasseEdges.map((e) => (e.from, e.to)).toSet(),
        {(1, 3), (3, 4), (4, 0), (0, 2)},
      );
    });

    test('breaks a 3-cycle by removing the weakest edge via Tarjan SCC', () {
      final pairProbs = <(int, int), PrereqPairProbs>{
        (0, 1): const PrereqPairProbs(none: 0.05, aBeforeB: 0.90, bBeforeA: 0.05),
        (1, 0): const PrereqPairProbs(none: 0.05, aBeforeB: 0.05, bBeforeA: 0.90),
        (1, 2): const PrereqPairProbs(none: 0.05, aBeforeB: 0.85, bBeforeA: 0.10),
        (2, 1): const PrereqPairProbs(none: 0.05, aBeforeB: 0.10, bBeforeA: 0.85),
        // Weak cycle-closing edge 2 -> 0 (0.60)
        (2, 0): const PrereqPairProbs(none: 0.30, aBeforeB: 0.60, bBeforeA: 0.10),
        (0, 2): const PrereqPairProbs(none: 0.30, aBeforeB: 0.10, bBeforeA: 0.60),
      };
      final dag = reconstructPrereqDag(nodeCount: 3, pairProbs: pairProbs);
      expect(dag.isAcyclic, isTrue);
      expect(dag.removedCycleEdges.length, 1);
      expect((dag.removedCycleEdges.first.from, dag.removedCycleEdges.first.to), (2, 0));
      expect(dag.topoOrder, [0, 1, 2]);
    });

    test('heuristic fallback recovers declared and title-mentioned prereqs', () {
      const nodes = [
        KnowledgeNode(
          id: 'n1',
          title: 'Limits',
          summary: 'Approaching a value arbitrarily closely.',
          intake: 'Foundation of calculus.',
          items: [],
        ),
        KnowledgeNode(
          id: 'n2',
          title: 'Derivatives',
          summary: 'Defined using Limits of difference quotients.',
          intake: 'Instantaneous rate of change.',
          items: [],
        ),
      ];
      final scores = scorePrereqPairsHeuristic(nodes);
      final dag = reconstructPrereqDag(nodeCount: 2, pairProbs: scores);
      expect(dag.isAcyclic, isTrue);
      expect(dag.topoOrder, [0, 1]);
      expect(dag.hasseEdges.map((e) => (e.from, e.to)).toList(), [(0, 1)]);
    });
  });

  group('TrellisGrader-Tiny suggestion mapping and abstention', () {
    test('abstains honestly when confidence is below 0.55 or entropy is high', () {
      final out = mapGraderProbsToSuggestion(
        gradeProbs: const [0.35, 0.40, 0.25],
        contraProb: 0.10,
        coverage: 0.45,
      );
      expect(out.abstained, isTrue);
      expect(out.suggestedGrade, isNull);
      expect(out.advisoryMessage, 'Uncertain read, rate it yourself');
    });

    test('suggests Easy only on >=0.92 Got It, 0 missing spans, low contra, no hints', () {
      final easy = mapGraderProbsToSuggestion(
        gradeProbs: const [0.01, 0.04, 0.95],
        contraProb: 0.01,
        coverage: 0.98,
        expandedHints: false,
      );
      expect(easy.abstained, isFalse);
      expect(easy.suggestedGrade, Grade.easy);

      final goodBecauseHints = mapGraderProbsToSuggestion(
        gradeProbs: const [0.01, 0.04, 0.95],
        contraProb: 0.01,
        coverage: 0.98,
        expandedHints: true,
      );
      expect(goodBecauseHints.suggestedGrade, Grade.good);
    });

    test('fallback heuristic delegates cleanly to keyword coverage', () {
      final out = fallbackHeuristicRecallGrade(
        acceptableAnchors: const ['jacobian', 'taylor', 'linear'],
        rubric: 'First-order Taylor Jacobian linear approximation.',
        recall: 'It uses a first-order Taylor Jacobian around the estimate.',
      );
      expect(out.usedNeuralModel, isFalse);
      expect(out.coverage, closeTo(2 / 3, 1e-6));
      expect(out.suggestedGrade, Grade.good);
      expect(out.spans.where((s) => s.tag == RecallSpanTag.covered).length, 2);
      expect(out.spans.where((s) => s.tag == RecallSpanTag.missing).length, 1);
    });
  });
}
