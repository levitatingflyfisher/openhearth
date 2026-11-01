import 'dart:math';

import 'package:test/test.dart';
import 'package:elo_engine/elo_engine.dart';
import 'package:elo_engine/src/parametric_algorithms.dart';

void main() {
  DateTime ts() => DateTime.now();

  group('PairwiseMatrix', () {
    test('builds correct win counts from history', () {
      final history = [
        EloMatch(idA: 'a', idB: 'b', outcome: MatchOutcome.aWins, timestamp: ts()),
        EloMatch(idA: 'b', idB: 'c', outcome: MatchOutcome.aWins, timestamp: ts()),
        EloMatch(idA: 'a', idB: 'c', outcome: MatchOutcome.bWins, timestamp: ts()),
      ];
      final m = PairwiseMatrix.fromHistory(['a', 'b', 'c'], history);
      expect(m.wins[0][1], 1); // a beat b
      expect(m.wins[1][2], 1); // b beat c
      expect(m.wins[2][0], 1); // c beat a
      expect(m.wins[1][0], 0); // b never beat a
    });

    test('records ties symmetrically', () {
      final history = [
        EloMatch(idA: 'a', idB: 'b', outcome: MatchOutcome.tie, timestamp: ts()),
      ];
      final m = PairwiseMatrix.fromHistory(['a', 'b'], history);
      expect(m.ties[0][1], 1);
      expect(m.ties[1][0], 1); // symmetric
      expect(m.wins[0][1], 0);
    });

    test('skips are excluded from win and tie counts', () {
      final history = [
        EloMatch(idA: 'a', idB: 'b', outcome: MatchOutcome.skip, timestamp: ts()),
      ];
      final m = PairwiseMatrix.fromHistory(['a', 'b'], history);
      expect(m.wins[0][1], 0);
      expect(m.wins[1][0], 0);
      expect(m.ties[0][1], 0);
    });

    test('matchesBetween counts non-skip comparisons only', () {
      final history = [
        EloMatch(idA: 'a', idB: 'b', outcome: MatchOutcome.aWins, timestamp: ts()),
        EloMatch(idA: 'a', idB: 'b', outcome: MatchOutcome.tie, timestamp: ts()),
        EloMatch(idA: 'a', idB: 'b', outcome: MatchOutcome.skip, timestamp: ts()),
      ];
      final m = PairwiseMatrix.fromHistory(['a', 'b'], history);
      expect(m.matchesBetween(0, 1), 2); // 1 win + 1 tie; skip excluded
    });

    test('winRateMatrix: correct rate with 0.5 tie credit, 0.5 for unseen, 0.0 on diagonal', () {
      // a beat b twice, tied once: effective wins = 2.5 / 3 = 5/6
      final history = [
        EloMatch(idA: 'a', idB: 'b', outcome: MatchOutcome.aWins, timestamp: ts()),
        EloMatch(idA: 'a', idB: 'b', outcome: MatchOutcome.aWins, timestamp: ts()),
        EloMatch(idA: 'a', idB: 'b', outcome: MatchOutcome.tie, timestamp: ts()),
      ];
      final m = PairwiseMatrix.fromHistory(['a', 'b', 'c'], history);
      final w = m.winRateMatrix;
      expect(w[0][1], closeTo(2.5 / 3, 1e-9)); // a: (2 + 0.5) / 3
      expect(w[1][0], closeTo(0.5 / 3, 1e-9)); // b: (0 + 0.5) / 3
      expect(w[0][1] + w[1][0], closeTo(1.0, 1e-9));
      expect(w[1][2], closeTo(0.5, 1e-9));     // b vs c: unseen -> 0.5
      expect(w[0][0], 0.0);                    // diagonal
    });

    test('pure ties score 0.5 instead of 0.0 in winRateMatrix and serialRanking', () {
      // a and b tie 3 times; c loses to both. serialRanking must not drop a/b below 0.5 for tying.
      final history = [
        EloMatch(idA: 'a', idB: 'b', outcome: MatchOutcome.tie, timestamp: ts()),
        EloMatch(idA: 'a', idB: 'b', outcome: MatchOutcome.tie, timestamp: ts()),
        EloMatch(idA: 'a', idB: 'b', outcome: MatchOutcome.tie, timestamp: ts()),
        EloMatch(idA: 'a', idB: 'c', outcome: MatchOutcome.aWins, timestamp: ts()),
        EloMatch(idA: 'b', idB: 'c', outcome: MatchOutcome.aWins, timestamp: ts()),
      ];
      final m = PairwiseMatrix.fromHistory(['a', 'b', 'c', 'd'], history);
      final w = m.winRateMatrix;
      expect(w[0][1], closeTo(0.5, 1e-9));
      expect(w[1][0], closeTo(0.5, 1e-9));

      // d has never played (0.5 average), a and b beat c and tied each other (average > 0.5)
      final serial = serialRanking(m);
      expect(serial.ranking.sublist(0, 2), containsAll(['a', 'b']));
      expect(serial.ranking.last, 'c');

      // Matrix factorization on tie-only matrix produces zero antisymmetric flow (explainedVariance == 0)
      final tieOnly = PairwiseMatrix.fromHistory(['a', 'b', 'c'], [
        EloMatch(idA: 'a', idB: 'b', outcome: MatchOutcome.tie, timestamp: ts()),
        EloMatch(idA: 'b', idB: 'c', outcome: MatchOutcome.tie, timestamp: ts()),
        EloMatch(idA: 'a', idB: 'c', outcome: MatchOutcome.tie, timestamp: ts()),
      ]);
      final mf = matrixFactorizationRanking(tieOnly);
      expect(mf.explainedVariance, closeTo(0.0, 1e-9));
    });

    test('property: tie antisymmetry holds across random match histories', () {
      final rng = Random(42);
      final ids = ['a', 'b', 'c', 'd', 'e', 'f'];
      final outcomes = [
        MatchOutcome.aWins,
        MatchOutcome.bWins,
        MatchOutcome.tie,
        MatchOutcome.skip,
      ];

      for (var trial = 0; trial < 50; trial++) {
        final history = <EloMatch>[];
        final matchCount = 5 + rng.nextInt(40);
        for (var k = 0; k < matchCount; k++) {
          final i = rng.nextInt(ids.length);
          var j = rng.nextInt(ids.length - 1);
          if (j >= i) j++;
          history.add(EloMatch(
            idA: ids[i],
            idB: ids[j],
            outcome: outcomes[rng.nextInt(outcomes.length)],
            timestamp: ts(),
          ));
        }

        final m = PairwiseMatrix.fromHistory(ids, history);
        final w = m.winRateMatrix;

        for (var i = 0; i < m.n; i++) {
          expect(w[i][i], 0.0);
          for (var j = i + 1; j < m.n; j++) {
            // Centred matrix C[i][j] = w[i][j] - 0.5 is antisymmetric: w[i][j] + w[j][i] == 1.0
            expect(w[i][j] + w[j][i], closeTo(1.0, 1e-12));
            // Effective wins sum to matchesBetween(i, j)
            final total = m.matchesBetween(i, j);
            final effIJ = m.wins[i][j] + 0.5 * m.ties[i][j];
            final effJI = m.wins[j][i] + 0.5 * m.ties[j][i];
            expect(effIJ + effJI, closeTo(total.toDouble(), 1e-12));
            if (total > 0) {
              expect(w[i][j] * total + w[j][i] * total, closeTo(total.toDouble(), 1e-12));
            }
          }
        }
      }
    });
  });
}
