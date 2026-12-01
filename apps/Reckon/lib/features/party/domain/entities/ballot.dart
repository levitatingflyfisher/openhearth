import 'party.dart';

/// One participant's vote in a [Party].
///
/// A ballot carries both shapes; which one is meaningful depends on the
/// party's [VotingMethod]:
///   * [VotingMethod.approval] — [approvals], an unordered set of approved
///     option ids (order irrelevant, duplicates impossible).
///   * [VotingMethod.ranked] — [ranking], an ordered list of option ids,
///     most→least preferred, with no duplicates.
///
/// Construct via [Ballot.approval] or [Ballot.ranked] so the unused shape is
/// always empty and the populated shape is validated against a [Party].
class Ballot {
  const Ballot._({
    required this.id,
    required this.method,
    required this.approvals,
    required this.ranking,
    this.memberId,
    this.revision = 1,
  });

  /// Deterministic local ballot id for an attributed (group) voter.
  /// Scoped by [partyId] so rows across different parties never collide on the
  /// SQLite primary key.
  static String attributedId(String partyId, String memberId) =>
      'member:$partyId:$memberId';

  /// Total order for deterministic, iteration-order-independent merging of two
  /// ballots for the same attributed member: higher [revision] wins, breaking
  /// ties lexicographically on [id].
  static bool supersedes(Ballot candidate, Ballot current) {
    if (candidate.revision != current.revision) {
      return candidate.revision > current.revision;
    }
    return candidate.id.compareTo(current.id) > 0;
  }

  /// An approval ballot: the participant approves [approvedOptionIds].
  ///
  /// Order and repetition are irrelevant; they collapse into a set. Every id
  /// must reference an option that exists on [party].
  factory Ballot.approval({
    required String id,
    required Party party,
    required Iterable<String> approvedOptionIds,
    String? memberId,
    int revision = 1,
  }) {
    assert(party.votingMethod == VotingMethod.approval,
        'approval ballot built for a ${party.votingMethod.name} party');
    if (revision < 0) {
      throw ArgumentError.value(revision, 'revision', 'must be non-negative');
    }
    final approvals = approvedOptionIds.toSet();
    final valid = party.optionIds;
    final unknown = approvals.difference(valid);
    if (unknown.isNotEmpty) {
      throw ArgumentError.value(
        unknown,
        'approvedOptionIds',
        'approval ballot references unknown option(s)',
      );
    }
    return Ballot._(
      id: id,
      method: VotingMethod.approval,
      approvals: Set.unmodifiable(approvals),
      ranking: const [],
      memberId: memberId,
      revision: revision,
    );
  }

  /// A ranked ballot: [rankedOptionIds] ordered most-to-least preferred.
  ///
  /// The list must contain no duplicates and every id must reference an option
  /// that exists on [party]. A ballot may rank a subset of options (a
  /// truncated ballot is legal).
  factory Ballot.ranked({
    required String id,
    required Party party,
    required List<String> rankedOptionIds,
    String? memberId,
    int revision = 1,
  }) {
    assert(party.votingMethod == VotingMethod.ranked,
        'ranked ballot built for a ${party.votingMethod.name} party');
    if (revision < 0) {
      throw ArgumentError.value(revision, 'revision', 'must be non-negative');
    }
    if (rankedOptionIds.toSet().length != rankedOptionIds.length) {
      throw ArgumentError.value(
        rankedOptionIds,
        'rankedOptionIds',
        'ranked ballot contains duplicate preferences',
      );
    }
    final valid = party.optionIds;
    final unknown = rankedOptionIds.where((o) => !valid.contains(o)).toSet();
    if (unknown.isNotEmpty) {
      throw ArgumentError.value(
        unknown,
        'rankedOptionIds',
        'ranked ballot references unknown option(s)',
      );
    }
    return Ballot._(
      id: id,
      method: VotingMethod.ranked,
      approvals: const {},
      ranking: List.unmodifiable(rankedOptionIds),
      memberId: memberId,
      revision: revision,
    );
  }

  final String id;
  final VotingMethod method;

  /// Who cast this ballot, for group (attributed) decisions: the member's
  /// stable ghost account id. Null = the original anonymous ballot. Note for
  /// the yellow paper: attribution is visible to *group members* (it rides
  /// inside the encrypted blobs they can decrypt) but never to the relay.
  final String? memberId;

  /// Monotonic revision for attributed ballots (0 for legacy wire ballots that
  /// predate revision tracking, starting at 1 for newly cast ballots).
  final int revision;

  /// Approved option ids (approval ballots). Empty for ranked ballots.
  final Set<String> approvals;

  /// Ordered preferences most→least (ranked ballots). Empty for approval.
  final List<String> ranking;

  /// Whether this ballot expresses no preference at all (a blank vote).
  bool get isEmpty => method == VotingMethod.approval
      ? approvals.isEmpty
      : ranking.isEmpty;
}
