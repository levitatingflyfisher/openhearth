import 'package:elo_engine/elo_engine.dart';

import '../entities/ballot.dart';
import '../entities/party.dart';
import '../entities/party_result.dart';

/// Computes pairwise Condorcet / Tideman Ranked Pairs and Bradley-Terry
/// consensus over ranked group-vote ballots using `elo_engine`.
class ComputePairwiseConsensus {
  const ComputePairwiseConsensus();

  PairwiseConsensus? call(
    Party party,
    List<Ballot> ballots, {
    String? irvWinnerId,
  }) {
    final usable = ballots.where((b) => b.ranking.isNotEmpty).toList();
    if (party.options.length < 2 || usable.isEmpty) {
      return null;
    }

    final items = [
      for (final o in party.options) EloItem(id: o.id),
    ];
    final engine = EloEngine(
      items: items,
      config: const EloConfig(
        enabledAlgorithms: {
          AlgorithmId.elo,
          AlgorithmId.rankedPairs,
          AlgorithmId.schulze,
          AlgorithmId.bradleyTerry,
        },
      ),
    );

    final optionIds = [for (final o in party.options) o.id];
    var comparisons = 0;

    for (final ballot in usable) {
      final ranked = ballot.ranking;
      final rankedSet = ranked.toSet();
      // Every higher-ranked option beats every lower-ranked option.
      for (var i = 0; i < ranked.length; i++) {
        for (var j = i + 1; j < ranked.length; j++) {
          engine.record(ranked[i], ranked[j], MatchOutcome.aWins);
          comparisons++;
        }
      }
      // On partial ballots, every ranked option beats every unranked option.
      if (ranked.length < optionIds.length) {
        for (final winner in ranked) {
          for (final unranked in optionIds) {
            if (!rankedSet.contains(unranked)) {
              engine.record(winner, unranked, MatchOutcome.aWins);
              comparisons++;
            }
          }
        }
      }
    }

    if (comparisons == 0) return null;

    final analysis = engine.compareAlgorithms();
    final rankedPairsIds = [
      for (final item in analysis.rankedPairsRanking ?? engine.rankings)
        item.id,
    ];
    final bradleyTerryIds = [
      for (final item in analysis.bradleyTerryRanking ?? engine.rankings)
        item.id,
    ];

    // Check for a strict Condorcet winner directly from the pairwise matrix.
    final matrix = PairwiseMatrix.fromHistory(optionIds, engine.history);
    String? condorcetWinnerId;
    for (var i = 0; i < matrix.n; i++) {
      var beatsAll = true;
      for (var j = 0; j < matrix.n; j++) {
        if (i == j) continue;
        if (matrix.wins[i][j] <= matrix.wins[j][i]) {
          beatsAll = false;
          break;
        }
      }
      if (beatsAll) {
        condorcetWinnerId = optionIds[i];
        break;
      }
    }

    final topPairwiseId =
        condorcetWinnerId ?? (rankedPairsIds.isEmpty ? null : rankedPairsIds.first);
    final agreesWithIrv =
        irvWinnerId == null || topPairwiseId == null || irvWinnerId == topPairwiseId;

    return PairwiseConsensus(
      rankedPairsOrder: rankedPairsIds,
      bradleyTerryOrder: bradleyTerryIds,
      condorcetWinnerId: condorcetWinnerId,
      agreesWithIrv: agreesWithIrv,
      pairwiseComparisonCount: comparisons,
    );
  }
}
