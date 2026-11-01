import '../../../case/domain/entities/case.dart';
import 'party.dart';

/// Pre-filled draft for starting a group vote directly from an open Reckon
/// decision or an imported option deck.
class PartyDraft {
  const PartyDraft({
    required this.title,
    required this.options,
    this.votingMethod = VotingMethod.approval,
    this.groupId,
    this.considered = false,
    this.sourceCaseId,
  });

  final String title;
  final List<String> options;
  final VotingMethod votingMethod;
  final String? groupId;
  final bool considered;
  final String? sourceCaseId;

  /// Builds a pre-filled group-vote draft from an existing Reckon [Case].
  factory PartyDraft.fromCase(
    Case decision, {
    VotingMethod votingMethod = VotingMethod.approval,
    String? groupId,
  }) =>
      PartyDraft(
        title: decision.question,
        options: [decision.optionA, decision.optionB],
        votingMethod: votingMethod,
        groupId: groupId,
        considered: decision.stakes == Stakes.high,
        sourceCaseId: decision.id,
      );
}
