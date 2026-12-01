import '../../../case/domain/entities/case.dart';
import '../../../case/domain/entities/poll.dart';
import '../../../forecasters/domain/entities/forecaster.dart';
import '../../../outside_view/domain/entities/outside_view.dart';
import '../../../outside_view/domain/entities/user_profile.dart';
import '../../../party/domain/entities/group.dart';
import '../../../party/domain/entities/party.dart';
import '../../../predictions/domain/entities/model_prediction.dart';

class ExportBundle {
  const ExportBundle({
    required this.generatedAt,
    required this.profile,
    required this.cases,
    this.groups = const [],
    this.groupMembers = const [],
    this.parties = const [],
    this.partyBallots = const [],
    this.forecasters = const [],
    this.communityForecastIds = const [],
  });

  final DateTime generatedAt;
  final UserProfile profile;
  final List<CaseExport> cases;
  final List<Group> groups;
  final List<GroupMember> groupMembers;
  final List<Party> parties;
  final List<PartyBallotExport> partyBallots;
  final List<Forecaster> forecasters;
  final List<String> communityForecastIds;
}

class PartyBallotExport {
  const PartyBallotExport({
    required this.id,
    required this.partyId,
    required this.method,
    required this.approvals,
    required this.ranking,
    required this.submittedAt,
    this.memberId,
    this.revision = 0,
  });

  final String id;
  final String partyId;
  final VotingMethod method;
  final List<String> approvals;
  final List<String> ranking;
  final DateTime submittedAt;
  final String? memberId;
  final int revision;
}

class CaseExport {
  const CaseExport({
    required this.case_,
    required this.polls,
    this.outsideView,
    this.resolution,
    this.predictions = const [],
  });

  final Case case_;
  final List<Poll> polls;
  final OutsideView? outsideView;
  final ResolutionExport? resolution;

  /// The forecaster-duel prediction/track-record rows logged against this
  /// case (`model_predictions`, kind `duelForecast` and others).
  final List<ModelPrediction> predictions;
}

class ResolutionExport {
  const ResolutionExport({
    required this.decidedAt,
    required this.chosenOption,
    required this.resolutionCheckDate,
    this.satisfactionScore,
    this.reflection,
  });

  final DateTime decidedAt;
  final String chosenOption;
  final DateTime resolutionCheckDate;
  final int? satisfactionScore;
  final String? reflection;
}
