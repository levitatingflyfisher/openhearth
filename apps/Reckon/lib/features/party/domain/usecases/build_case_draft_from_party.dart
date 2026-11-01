import '../../../case/domain/entities/case.dart';
import '../../../case/domain/entities/criterion.dart';
import '../../../case/presentation/case_summary_screen.dart';
import '../entities/party.dart';
import '../entities/party_result.dart';

/// Builds a pre-filled [CaseDraft] from a ReckonParty vote and its tallied
/// result so a group decision flows straight into Reckon's decision workflow.
///
/// Honesty law: when [party.resultsSealed] is true (an open serious vote),
/// never inspect or leak tally order or counts into the draft; use the first
/// two declared options instead.
class BuildCaseDraftFromParty {
  const BuildCaseDraftFromParty();

  CaseDraft call(Party party, Object result) {
    final labels = {for (final o in party.options) o.id: o.label};
    final defaultA = party.options.isNotEmpty ? party.options.first.label : '';
    final defaultB = party.options.length > 1 ? party.options[1].label : '';
    final stakes = party.considered ? Stakes.high : Stakes.medium;

    if (party.resultsSealed) {
      return CaseDraft(
        question: party.title,
        optionA: defaultA,
        optionB: defaultB,
        stakes: stakes,
        regretHorizon: RegretHorizon.months,
        deadline: null,
        statedCriteria: const [],
        category: 'group',
      );
    }

    var optionA = defaultA;
    var optionB = defaultB;
    final criteria = <Criterion>[];

    if (result is ApprovalResult && result.tallies.isNotEmpty) {
      optionA = labels[result.tallies.first.optionId] ?? defaultA;
      if (result.tallies.length > 1) {
        optionB = labels[result.tallies[1].optionId] ?? defaultB;
      }
      if (result.ballotCount > 0) {
        final top = result.tallies.first;
        final runner = result.tallies.length > 1 ? result.tallies[1] : null;
        final summary = runner == null
            ? 'Group approval (${result.ballotCount} votes): '
                '$optionA ${top.percentage.round()}%'
            : 'Group approval (${result.ballotCount} votes): '
                '$optionA ${top.percentage.round()}% vs '
                '$optionB ${runner.percentage.round()}%';
        criteria.add(Criterion(label: summary, weight: 3));
      }
    } else if (result is RankedResult) {
      final order = _rankedFinalists(party, result);
      if (order.isNotEmpty) {
        optionA = labels[order.first] ?? defaultA;
      }
      if (order.length > 1) {
        optionB = labels[order[1]] ?? defaultB;
      }
      if (result.ballotCount > 0) {
        final consensus = result.pairwiseConsensus;
        final note = consensus == null
            ? 'Group ranked vote (${result.ballotCount} votes): '
                '$optionA led $optionB'
            : consensus.agreesWithIrv
                ? 'Group ranked vote (${result.ballotCount} votes): '
                    '$optionA won both instant-runoff and pairwise consensus'
                : 'Group ranked vote (${result.ballotCount} votes): '
                    'instant-runoff and pairwise consensus split between '
                    '$optionA and $optionB';
        criteria.add(Criterion(label: note, weight: 3));
      }
    }

    return CaseDraft(
      question: party.title,
      optionA: optionA,
      optionB: optionB,
      stakes: stakes,
      regretHorizon: RegretHorizon.months,
      deadline: null,
      statedCriteria: criteria,
      category: 'group',
    );
  }

  List<String> _rankedFinalists(Party party, RankedResult result) {
    final ordered = <String>[];
    void addUnique(String? id) {
      if (id != null && !ordered.contains(id)) ordered.add(id);
    }

    addUnique(result.winnerId);
    final consensus = result.pairwiseConsensus;
    if (consensus != null) {
      addUnique(consensus.condorcetWinnerId);
      for (final id in consensus.rankedPairsOrder) {
        addUnique(id);
      }
    }
    if (result.rounds.isNotEmpty) {
      for (final t in result.rounds.last.tallies) {
        addUnique(t.optionId);
      }
      for (final t in result.rounds.first.tallies) {
        addUnique(t.optionId);
      }
    }
    for (final o in party.options) {
      addUnique(o.id);
    }
    return ordered;
  }
}
