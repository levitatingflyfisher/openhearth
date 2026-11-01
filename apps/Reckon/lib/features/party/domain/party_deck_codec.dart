import 'dart:convert';

import 'entities/party.dart';
import 'entities/party_draft.dart';
import 'entities/party_result.dart';

/// Offline JSON bundle for exporting and importing a group vote deck
/// (question, options, voting method, and optional unsealed consensus summary)
/// between Reckon decisions and ReckonParty sessions with zero network calls.
class PartyDeckBundle {
  const PartyDeckBundle({
    required this.title,
    required this.options,
    required this.votingMethod,
    this.considered = false,
    this.sourceCaseId,
    this.consensusWinnerLabel,
    this.ballotCount,
  });

  static const int currentSchemaVersion = 1;

  final String title;
  final List<String> options;
  final VotingMethod votingMethod;
  final bool considered;
  final String? sourceCaseId;
  final String? consensusWinnerLabel;
  final int? ballotCount;

  /// Creates an exportable bundle from a [Party] and optional tallied result.
  /// Never exports tallies while [party.resultsSealed] is true.
  factory PartyDeckBundle.fromParty(Party party, {Object? result}) {
    final labels = {for (final o in party.options) o.id: o.label};
    String? winner;
    int? count;
    if (!party.resultsSealed && result != null) {
      if (result is ApprovalResult) {
        count = result.ballotCount;
        if (result.winnerIds.isNotEmpty) {
          winner = labels[result.winnerIds.first];
        }
      } else if (result is RankedResult) {
        count = result.ballotCount;
        if (result.winnerId != null) {
          winner = labels[result.winnerId];
        }
      }
    }
    return PartyDeckBundle(
      title: party.title,
      options: [for (final o in party.options) o.label],
      votingMethod: party.votingMethod,
      considered: party.considered,
      consensusWinnerLabel: winner,
      ballotCount: count,
    );
  }

  PartyDraft toPartyDraft({String? groupId}) => PartyDraft(
        title: title,
        options: options,
        votingMethod: votingMethod,
        groupId: groupId,
        considered: considered,
        sourceCaseId: sourceCaseId,
      );

  Map<String, dynamic> toJson() => {
        'schemaVersion': currentSchemaVersion,
        'title': title,
        'options': options,
        'votingMethod': votingMethod.name,
        'considered': considered,
        if (sourceCaseId != null) 'sourceCaseId': sourceCaseId,
        if (consensusWinnerLabel != null)
          'consensusWinnerLabel': consensusWinnerLabel,
        if (ballotCount != null) 'ballotCount': ballotCount,
      };

  String encode() => jsonEncode(toJson());

  factory PartyDeckBundle.decode(String rawJson) {
    final parsed = jsonDecode(rawJson);
    if (parsed is! Map<String, dynamic>) {
      throw const FormatException('PartyDeckBundle must be a JSON object');
    }
    final version = parsed['schemaVersion'];
    if (version != currentSchemaVersion) {
      throw FormatException('Unsupported deck schemaVersion: $version');
    }
    final title = (parsed['title'] as String? ?? '').trim();
    if (title.isEmpty) {
      throw const FormatException('PartyDeckBundle title must not be empty');
    }
    final rawOptions = parsed['options'];
    if (rawOptions is! List) {
      throw const FormatException('PartyDeckBundle options must be a list');
    }
    final options = [
      for (final o in rawOptions)
        if (o is String && o.trim().isNotEmpty) o.trim(),
    ];
    if (options.length < 2) {
      throw const FormatException(
        'PartyDeckBundle requires at least two non-empty options',
      );
    }
    final methodName = parsed['votingMethod'] as String? ?? 'approval';
    final method = VotingMethod.values.firstWhere(
      (m) => m.name == methodName,
      orElse: () => VotingMethod.approval,
    );
    return PartyDeckBundle(
      title: title,
      options: options,
      votingMethod: method,
      considered: parsed['considered'] == true,
      sourceCaseId: parsed['sourceCaseId'] as String?,
      consensusWinnerLabel: parsed['consensusWinnerLabel'] as String?,
      ballotCount: parsed['ballotCount'] as int?,
    );
  }
}
