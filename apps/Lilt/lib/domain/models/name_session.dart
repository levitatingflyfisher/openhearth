class NameSession {
  final String id;

  /// The owning [RankingRounds] aggregate ID. Both partners of a couple share
  /// the same [roundId]; solo sessions have a round with one participant.
  final String roundId;
  final String? participantLabel;
  final List<String> poolIds;
  final String genderFilter; // "m" | "f" | "all"
  final int poolSize;
  final bool isComplete;
  final bool resultsLocked;
  final DateTime createdAt;
  final DateTime? completedAt;

  const NameSession({
    required this.id,
    required this.roundId,
    this.participantLabel,
    required this.poolIds,
    required this.genderFilter,
    required this.poolSize,
    required this.isComplete,
    required this.resultsLocked,
    required this.createdAt,
    this.completedAt,
  });

  NameSession copyWith({
    bool? isComplete,
    bool? resultsLocked,
    DateTime? completedAt,
  }) =>
      NameSession(
        id: id,
        roundId: roundId,
        participantLabel: participantLabel,
        poolIds: poolIds,
        genderFilter: genderFilter,
        poolSize: poolSize,
        isComplete: isComplete ?? this.isComplete,
        resultsLocked: resultsLocked ?? this.resultsLocked,
        createdAt: createdAt,
        completedAt: completedAt ?? this.completedAt,
      );
}
