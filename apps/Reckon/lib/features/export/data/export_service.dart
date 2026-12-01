import '../../../core/database/app_database.dart';
import '../../case/domain/entities/case.dart';
import '../../case/domain/entities/criterion.dart';
import '../../case/domain/entities/poll.dart';
import '../../forecasters/domain/entities/forecaster.dart';
import '../../outside_view/domain/entities/citation.dart';
import '../../outside_view/domain/entities/outside_view.dart';
import '../../outside_view/domain/entities/user_profile.dart';
import '../../party/data/local_party_repository.dart';
import '../../party/domain/entities/group.dart';
import '../../party/domain/entities/party.dart';
import '../../predictions/domain/entities/model_prediction.dart';
import '../domain/entities/export_bundle.dart';

/// Gathers every user-owned row from the database into an [ExportBundle].
/// Reference-class seed content is excluded because it is bundled with the app,
/// not user data.
class ExportService {
  ExportService(this._db);
  final AppDatabase _db;

  Future<ExportBundle> gather({DateTime? now}) async {
    final cases = await _db.select(_db.cases).get();
    final polls = await _db.select(_db.polls).get();
    final outsideViews = await _db.select(_db.outsideViews).get();
    final resolutions = await _db.select(_db.resolutions).get();
    final predictions = await _db.select(_db.modelPredictions).get();
    final profileRow = await (_db.select(_db.userProfile)
          ..where((t) => t.id.equals(1)))
        .getSingleOrNull();
    final groupRows = await _db.select(_db.groups).get();
    final memberRows = await _db.select(_db.groupMembers).get();
    final partyRows = await _db.select(_db.parties).get();
    final ballotRows = await _db.select(_db.partyBallots).get();
    final forecasterRows = await _db.select(_db.forecasters).get();
    final communityRows = await _db.select(_db.communityForecasts).get();

    final pollsByCase = <String, List<Poll>>{};
    for (final row in polls) {
      pollsByCase.putIfAbsent(row.caseId, () => []).add(_toPoll(row));
    }
    for (final list in pollsByCase.values) {
      list.sort((a, b) => a.pollNumber.compareTo(b.pollNumber));
    }

    final outsideByCase = {
      for (final row in outsideViews) row.caseId: _toOutsideView(row),
    };
    final resolutionByCase = {
      for (final row in resolutions) row.caseId: _toResolution(row),
    };
    final predictionsByCase = <String, List<ModelPrediction>>{};
    for (final row in predictions) {
      predictionsByCase.putIfAbsent(row.caseId, () => []).add(_toPrediction(row));
    }
    for (final list in predictionsByCase.values) {
      list.sort((a, b) => a.predictedAt.compareTo(b.predictedAt));
    }

    final sortedCases = [...cases]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    return ExportBundle(
      generatedAt: now ?? DateTime.now(),
      profile: _toProfile(profileRow),
      cases: sortedCases
          .map((row) => CaseExport(
                case_: _toCase(row),
                polls: pollsByCase[row.id] ?? const [],
                outsideView: outsideByCase[row.id],
                resolution: resolutionByCase[row.id],
                predictions: predictionsByCase[row.id] ?? const [],
              ))
          .toList(),
      groups: groupRows
          .map((r) => Group(
                id: r.id,
                name: r.name,
                createdAt: r.createdAt,
                archived: r.archived,
              ))
          .toList(),
      groupMembers: memberRows
          .map((r) => GroupMember(
                id: r.id,
                groupId: r.groupId,
                memberId: r.memberId,
                displayName: r.displayName,
                joinedAt: r.joinedAt,
              ))
          .toList(),
      parties: partyRows.map(LocalPartyRepository.partyFromRow).toList(),
      partyBallots: ballotRows
          .map((r) => PartyBallotExport(
                id: r.id,
                partyId: r.partyId,
                method: VotingMethod.values.firstWhere(
                  (m) => m.name == r.method,
                  orElse: () => VotingMethod.approval,
                ),
                approvals: r.approvals.cast<String>(),
                ranking: r.ranking.cast<String>(),
                submittedAt: r.submittedAt,
                memberId: r.memberId,
                revision: r.revision,
              ))
          .toList(),
      forecasters: forecasterRows
          .map((r) => Forecaster(
                id: r.id,
                displayName: r.displayName,
                kind: ForecasterKind.values.firstWhere(
                  (k) => k.name == r.kind,
                  orElse: () => ForecasterKind.persona,
                ),
                config: r.configJson,
                enabled: r.enabled,
                createdAt: r.createdAt,
              ))
          .toList(),
      communityForecastIds: communityRows.map((r) => r.id).toList(),
    );
  }

  Case _toCase(CaseRow row) => Case(
        id: row.id,
        createdAt: row.createdAt,
        deadline: row.deadline,
        status: CaseStatus.values.firstWhere(
          (e) => e.name == row.status,
          orElse: () => CaseStatus.open,
        ),
        question: row.question,
        optionA: row.optionA,
        optionB: row.optionB,
        statedCriteria: row.statedCriteria
            .map((raw) => Criterion.fromJson(raw as Map<String, dynamic>))
            .toList(),
        stakes: Stakes.values.firstWhere(
          (e) => e.name == row.stakes,
          orElse: () => Stakes.medium,
        ),
        regretHorizon: RegretHorizon.values.firstWhere(
          (e) => e.name == row.regretHorizon,
          orElse: () => RegretHorizon.months,
        ),
        category: row.category,
        communityVisible: row.communityVisible,
      );

  Poll _toPoll(PollRow row) => Poll(
        id: row.id,
        caseId: row.caseId,
        createdAt: row.createdAt,
        pollNumber: row.pollNumber,
        lean: row.lean,
        confidence: Confidence.values.firstWhere(
          (e) => e.name == row.confidence,
          orElse: () => Confidence.medium,
        ),
        rationale: row.rationale,
        revealed: row.revealed,
      );

  OutsideView _toOutsideView(OutsideViewRow row) => OutsideView(
        id: row.id,
        caseId: row.caseId,
        generatedAt: row.generatedAt,
        baseRateSummary: row.baseRateSummary,
        referenceClassUsed: row.referenceClassUsed,
        uncertaintyLevel: row.uncertaintyLevel,
        stratificationFactors: row.stratificationFactors,
        llmMode: row.llmMode,
        modelVersion: row.modelVersion,
        citations: Citation.listFromDynamic(row.citations),
      );

  ResolutionExport _toResolution(ResolutionRow row) => ResolutionExport(
        decidedAt: row.decidedAt,
        chosenOption: row.chosenOption,
        resolutionCheckDate: row.resolutionCheckDate,
        satisfactionScore: row.satisfactionScore,
        reflection: row.reflection,
      );

  ModelPrediction _toPrediction(ModelPredictionRow row) => ModelPrediction(
        id: row.id,
        caseId: row.caseId,
        modelVersion: row.modelVersion,
        kind: PredictionKind.values.firstWhere(
          (k) => k.name == row.kind,
          orElse: () => PredictionKind.outsideView,
        ),
        predictedAt: row.predictedAt,
        payload: row.payload,
        score: row.score,
        scoredAt: row.scoredAt,
      );

  UserProfile _toProfile(UserProfileRow? row) => UserProfile(
        sesBracket: row?.sesBracket,
        religiosity: row?.religiosity,
        relationshipStatus: row?.relationshipStatus,
      );
}
