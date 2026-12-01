import 'dart:convert';
import 'dart:typed_data';

import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../../../core/database/app_database.dart';
import '../../case/domain/entities/case.dart';
import '../../case/domain/entities/criterion.dart';
import '../../case/domain/entities/poll.dart';
import '../../export/data/export_service.dart';
import '../../export/data/import_service.dart';
import '../../export/domain/entities/export_bundle.dart';
import '../../forecasters/domain/entities/forecaster.dart';
import '../../outside_view/domain/entities/citation.dart';
import '../../outside_view/domain/entities/outside_view.dart';
import '../../outside_view/domain/entities/user_profile.dart';
import '../../party/domain/entities/group.dart';
import '../../party/domain/entities/party.dart';
import '../../party/sync/party_key_store.dart';
import '../../predictions/domain/entities/model_prediction.dart';

class _ParsedBackup {
  const _ParsedBackup({
    required this.bundle,
    required this.partyKeys,
    required this.groupKeys,
  });

  final ExportBundle bundle;
  final Map<String, PartySyncInfo> partyKeys;
  final Map<String, PartySyncInfo> groupKeys;
}

/// Serializes all Reckon user data (every user-owned table plus [PartyKeyStore]
/// entries) to/from a JSON [Uint8List] for encrypted backup via
/// sanctuary_backup_ui.
///
/// Keeps the flat legacy top-level shape (`profile`, `cases`) and appends
/// additive top-level sections (`groups`, `groupMembers`, `parties`,
/// `partyBallots`, `forecasters`, `communityForecasts`, `partyKeys`) so older
/// backups continue to restore cleanly and older readers ignore unknown keys.
class ReckonBackupSerializer
    implements BackupSerializer, PreviewableBackupSerializer {
  ReckonBackupSerializer(this._db, {PartyKeyStore? keyStore})
      : _keyStore = keyStore;

  final AppDatabase _db;
  final PartyKeyStore? _keyStore;

  static const _appId = 'reckon';

  @override
  Future<Uint8List> dumpAll() async {
    final bundle = await ExportService(_db).gather();
    final partyKeys = await _keyStore?.listAllParties() ?? const {};
    final groupKeys = await _keyStore?.listAllGroups() ?? const {};

    // WIRE-COMPAT: stays FLAT at top level (no `payload` nesting) because
    // shipped Reckon readers look for top-level `profile` and `cases`.
    // New sections are additive top-level keys.
    final payload = <String, dynamic>{
      'app': _appId,
      'schemaVersion': _db.schemaVersion,
      'generatedAt': bundle.generatedAt.toIso8601String(),
      'createdAt': bundle.generatedAt.toUtc().toIso8601String(),
      'profile': {
        'sesBracket': bundle.profile.sesBracket,
        'religiosity': bundle.profile.religiosity,
        'relationshipStatus': bundle.profile.relationshipStatus,
      },
      'cases': bundle.cases.map(_caseToJson).toList(),
      'groups': bundle.groups.map(_groupToJson).toList(),
      'groupMembers': bundle.groupMembers.map(_groupMemberToJson).toList(),
      'parties': bundle.parties.map(_partyToJson).toList(),
      'partyBallots': bundle.partyBallots.map(_partyBallotToJson).toList(),
      'forecasters': bundle.forecasters.map(_forecasterToJson).toList(),
      'communityForecasts': bundle.communityForecastIds,
      'partyKeys': {
        'parties': {
          for (final e in partyKeys.entries) e.key: e.value.toJson(),
        },
        'groups': {
          for (final e in groupKeys.entries) e.key: e.value.toJson(),
        },
      },
    };

    return Uint8List.fromList(utf8.encode(jsonEncode(payload)));
  }

  /// The dry-run parse behind preview-before-restore and export
  /// verify-by-read-back: validates exactly like [restoreAll] (wrong app,
  /// future schema, missing cases, malformed profile, or any unparseable
  /// section), without writing.
  @override
  Future<BackupManifest> describeBackup(Uint8List plaintext) async {
    _parseBackup(_unwrap(plaintext)); // throws what restoreAll would
    return BackupEnvelope.describe(plaintext);
  }

  UnwrappedBackup _unwrap(Uint8List data) => BackupEnvelope.unwrap(
        data,
        expectedAppId: _appId,
        currentSchemaVersion: _db.schemaVersion,
      );

  _ParsedBackup _parseBackup(UnwrappedBackup unwrapped) {
    final payload = unwrapped.payload;
    final cases = payload['cases'];
    if (cases is! List<dynamic>) {
      throw const FormatException('Missing cases in backup payload');
    }
    final profile = payload['profile'];
    if (profile is! Map<String, dynamic>?) {
      throw const FormatException('Malformed profile in backup payload');
    }

    final groups = _optList(payload, 'groups').map(_groupFromJson).toList();
    final groupMembers =
        _optList(payload, 'groupMembers').map(_groupMemberFromJson).toList();
    final parties = _optList(payload, 'parties').map(_partyFromJson).toList();
    final partyBallots =
        _optList(payload, 'partyBallots').map(_partyBallotFromJson).toList();
    final forecasters =
        _optList(payload, 'forecasters').map(_forecasterFromJson).toList();

    final rawCommunity = payload['communityForecasts'];
    if (rawCommunity != null && rawCommunity is! List<dynamic>) {
      throw const FormatException(
          'Malformed communityForecasts in backup payload');
    }
    final communityIds =
        ((rawCommunity as List<dynamic>?) ?? const []).cast<String>();

    final partyKeysMap = <String, PartySyncInfo>{};
    final groupKeysMap = <String, PartySyncInfo>{};
    final rawKeySection = payload['partyKeys'];
    if (rawKeySection != null) {
      if (rawKeySection is! Map<String, dynamic>) {
        throw const FormatException('Malformed partyKeys in backup payload');
      }
      final rawP = rawKeySection['parties'];
      if (rawP != null) {
        if (rawP is! Map<String, dynamic>) {
          throw const FormatException(
              'Malformed partyKeys.parties in backup payload');
        }
        for (final e in rawP.entries) {
          partyKeysMap[e.key] =
              PartySyncInfo.fromJson(e.value as Map<String, dynamic>);
        }
      }
      final rawG = rawKeySection['groups'];
      if (rawG != null) {
        if (rawG is! Map<String, dynamic>) {
          throw const FormatException(
              'Malformed partyKeys.groups in backup payload');
        }
        for (final e in rawG.entries) {
          groupKeysMap[e.key] =
              PartySyncInfo.fromJson(e.value as Map<String, dynamic>);
        }
      }
    }

    final bundle = ExportBundle(
      generatedAt: unwrapped.createdAt ?? DateTime.now(),
      profile: UserProfile(
        sesBracket: profile?['sesBracket'] as String?,
        religiosity: profile?['religiosity'] as String?,
        relationshipStatus: profile?['relationshipStatus'] as String?,
      ),
      cases: cases.cast<Map<String, dynamic>>().map(_caseFromJson).toList(),
      groups: groups,
      groupMembers: groupMembers,
      parties: parties,
      partyBallots: partyBallots,
      forecasters: forecasters,
      communityForecastIds: communityIds,
    );

    return _ParsedBackup(
      bundle: bundle,
      partyKeys: partyKeysMap,
      groupKeys: groupKeysMap,
    );
  }

  List<Map<String, dynamic>> _optList(
    Map<String, dynamic> payload,
    String key,
  ) {
    final value = payload[key];
    if (value == null) return const [];
    if (value is! List<dynamic>) {
      throw FormatException('Malformed $key in backup payload');
    }
    return value.cast<Map<String, dynamic>>();
  }

  @override
  Future<void> restoreAll(Uint8List data) async {
    final parsed = _parseBackup(_unwrap(data));
    await ImportService(_db).restoreAll(parsed.bundle);
    await _keyStore?.replaceAll(
      parties: parsed.partyKeys,
      groups: parsed.groupKeys,
    );
  }

  Map<String, dynamic> _groupToJson(Group g) => {
        'id': g.id,
        'name': g.name,
        'createdAt': g.createdAt.toIso8601String(),
        'archived': g.archived,
      };

  Group _groupFromJson(Map<String, dynamic> json) => Group(
        id: json['id'] as String,
        name: json['name'] as String,
        createdAt: _dateTime(json['createdAt'])!,
        archived: json['archived'] as bool? ?? false,
      );

  Map<String, dynamic> _groupMemberToJson(GroupMember m) => {
        'id': m.id,
        'groupId': m.groupId,
        'memberId': m.memberId,
        'displayName': m.displayName,
        'joinedAt': m.joinedAt.toIso8601String(),
      };

  GroupMember _groupMemberFromJson(Map<String, dynamic> json) => GroupMember(
        id: json['id'] as String,
        groupId: json['groupId'] as String,
        memberId: json['memberId'] as String,
        displayName: json['displayName'] as String,
        joinedAt: _dateTime(json['joinedAt'])!,
      );

  Map<String, dynamic> _partyToJson(Party p) => {
        'id': p.id,
        'title': p.title,
        'votingMethod': p.votingMethod.name,
        'options': [
          for (final o in p.options) {'id': o.id, 'label': o.label},
        ],
        'createdAt': p.createdAt.toIso8601String(),
        'closed': p.closed,
        'groupId': p.groupId,
        'considered': p.considered,
      };

  Party _partyFromJson(Map<String, dynamic> json) => Party(
        id: json['id'] as String,
        title: json['title'] as String,
        votingMethod: VotingMethod.values.firstWhere(
          (m) => m.name == json['votingMethod'],
          orElse: () => VotingMethod.approval,
        ),
        options: [
          for (final o
              in (json['options'] as List).cast<Map<String, dynamic>>())
            PartyOption(id: o['id'] as String, label: o['label'] as String),
        ],
        createdAt: _dateTime(json['createdAt'])!,
        closed: json['closed'] as bool? ?? false,
        groupId: json['groupId'] as String?,
        considered: json['considered'] as bool? ?? false,
      );

  Map<String, dynamic> _partyBallotToJson(PartyBallotExport b) => {
        'id': b.id,
        'partyId': b.partyId,
        'method': b.method.name,
        'approvals': b.approvals,
        'ranking': b.ranking,
        'submittedAt': b.submittedAt.toIso8601String(),
        'memberId': b.memberId,
        'revision': b.revision,
      };

  PartyBallotExport _partyBallotFromJson(Map<String, dynamic> json) =>
      PartyBallotExport(
        id: json['id'] as String,
        partyId: json['partyId'] as String,
        method: VotingMethod.values.firstWhere(
          (m) => m.name == json['method'],
          orElse: () => VotingMethod.approval,
        ),
        approvals: ((json['approvals'] as List?) ?? const []).cast<String>(),
        ranking: ((json['ranking'] as List?) ?? const []).cast<String>(),
        submittedAt: _dateTime(json['submittedAt'])!,
        memberId: json['memberId'] as String?,
        revision: (json['revision'] as int?) ?? 0,
      );

  Map<String, dynamic> _forecasterToJson(Forecaster f) => {
        'id': f.id,
        'displayName': f.displayName,
        'kind': f.kind.name,
        'config': f.config,
        'enabled': f.enabled,
        'createdAt': f.createdAt.toIso8601String(),
      };

  Forecaster _forecasterFromJson(Map<String, dynamic> json) => Forecaster(
        id: json['id'] as String,
        displayName: json['displayName'] as String,
        kind: ForecasterKind.values.firstWhere(
          (k) => k.name == json['kind'],
          orElse: () => ForecasterKind.persona,
        ),
        config: (json['config'] as Map<String, dynamic>?) ?? const {},
        enabled: json['enabled'] as bool? ?? true,
        createdAt: _dateTime(json['createdAt'])!,
      );

  Map<String, dynamic> _caseToJson(CaseExport e) => {
        'id': e.case_.id,
        'createdAt': e.case_.createdAt.toIso8601String(),
        'deadline': e.case_.deadline?.toIso8601String(),
        'status': e.case_.status.name,
        'question': e.case_.question,
        'optionA': e.case_.optionA,
        'optionB': e.case_.optionB,
        'statedCriteria': e.case_.statedCriteria.map((c) => c.toJson()).toList(),
        'stakes': e.case_.stakes.name,
        'regretHorizon': e.case_.regretHorizon.name,
        'category': e.case_.category,
        'communityVisible': e.case_.communityVisible,
        'polls': e.polls.map(_pollToJson).toList(),
        'outsideView':
            e.outsideView == null ? null : _outsideViewToJson(e.outsideView!),
        'resolution':
            e.resolution == null ? null : _resolutionToJson(e.resolution!),
        'predictions': e.predictions.map(_predictionToJson).toList(),
      };

  Map<String, dynamic> _pollToJson(Poll p) => {
        'id': p.id,
        'caseId': p.caseId,
        'createdAt': p.createdAt.toIso8601String(),
        'pollNumber': p.pollNumber,
        'lean': p.lean,
        'rationale': p.rationale,
        'confidence': p.confidence.name,
        'revealed': p.revealed,
      };

  Map<String, dynamic> _outsideViewToJson(OutsideView v) => {
        'id': v.id,
        'caseId': v.caseId,
        'generatedAt': v.generatedAt.toIso8601String(),
        'baseRateSummary': v.baseRateSummary,
        'referenceClassUsed': v.referenceClassUsed,
        'uncertaintyLevel': v.uncertaintyLevel,
        'stratificationFactors': v.stratificationFactors,
        'llmMode': v.llmMode,
        'modelVersion': v.modelVersion,
        'citations': v.citations.map((c) => c.toJson()).toList(),
      };

  Map<String, dynamic> _predictionToJson(ModelPrediction p) => {
        'id': p.id,
        'caseId': p.caseId,
        'modelVersion': p.modelVersion,
        'kind': p.kind.name,
        'predictedAt': p.predictedAt.toIso8601String(),
        'payload': p.payload,
        'score': p.score,
        'scoredAt': p.scoredAt?.toIso8601String(),
      };

  Map<String, dynamic> _resolutionToJson(ResolutionExport r) => {
        'decidedAt': r.decidedAt.toIso8601String(),
        'chosenOption': r.chosenOption,
        'resolutionCheckDate': r.resolutionCheckDate.toIso8601String(),
        'satisfactionScore': r.satisfactionScore,
        'reflection': r.reflection,
      };

  CaseExport _caseFromJson(Map<String, dynamic> json) {
    final pollsJson = (json['polls'] as List<dynamic>?) ?? const [];
    final outsideViewJson = json['outsideView'] as Map<String, dynamic>?;
    final resolutionJson = json['resolution'] as Map<String, dynamic>?;
    final predictionsJson = (json['predictions'] as List<dynamic>?) ?? const [];

    return CaseExport(
      case_: Case(
        id: json['id'] as String,
        createdAt: _dateTime(json['createdAt'])!,
        deadline: _dateTime(json['deadline']),
        status: CaseStatus.values.firstWhere(
          (e) => e.name == json['status'],
          orElse: () => CaseStatus.open,
        ),
        question: json['question'] as String,
        optionA: json['optionA'] as String,
        optionB: json['optionB'] as String,
        statedCriteria: ((json['statedCriteria'] as List<dynamic>?) ?? const [])
            .cast<Map<String, dynamic>>()
            .map(Criterion.fromJson)
            .toList(),
        stakes: Stakes.values.firstWhere(
          (e) => e.name == json['stakes'],
          orElse: () => Stakes.medium,
        ),
        regretHorizon: RegretHorizon.values.firstWhere(
          (e) => e.name == json['regretHorizon'],
          orElse: () => RegretHorizon.months,
        ),
        category: json['category'] as String?,
        communityVisible: json['communityVisible'] as bool? ?? false,
      ),
      polls: pollsJson.cast<Map<String, dynamic>>().map(_pollFromJson).toList(),
      outsideView:
          outsideViewJson == null ? null : _outsideViewFromJson(outsideViewJson),
      resolution:
          resolutionJson == null ? null : _resolutionFromJson(resolutionJson),
      predictions: predictionsJson
          .cast<Map<String, dynamic>>()
          .map(_predictionFromJson)
          .toList(),
    );
  }

  Poll _pollFromJson(Map<String, dynamic> json) => Poll(
        id: json['id'] as String,
        caseId: json['caseId'] as String,
        createdAt: _dateTime(json['createdAt'])!,
        pollNumber: json['pollNumber'] as int,
        lean: json['lean'] as int,
        confidence: Confidence.values.firstWhere(
          (e) => e.name == json['confidence'],
          orElse: () => Confidence.medium,
        ),
        rationale: json['rationale'] as String?,
        revealed: json['revealed'] as bool? ?? false,
      );

  OutsideView _outsideViewFromJson(Map<String, dynamic> json) => OutsideView(
        id: json['id'] as String,
        caseId: json['caseId'] as String,
        generatedAt: _dateTime(json['generatedAt'])!,
        baseRateSummary: json['baseRateSummary'] as String,
        referenceClassUsed: json['referenceClassUsed'] as String,
        uncertaintyLevel: json['uncertaintyLevel'] as String,
        stratificationFactors:
            (json['stratificationFactors'] as Map<String, dynamic>?) ?? const {},
        llmMode: json['llmMode'] as String,
        modelVersion: json['modelVersion'] as String,
        citations: Citation.listFromDynamic(
          json['citations'] as List<dynamic>?,
        ),
      );

  ModelPrediction _predictionFromJson(Map<String, dynamic> json) =>
      ModelPrediction(
        id: json['id'] as String,
        caseId: json['caseId'] as String,
        modelVersion: json['modelVersion'] as String,
        kind: PredictionKind.values.firstWhere(
          (k) => k.name == json['kind'],
          orElse: () => PredictionKind.outsideView,
        ),
        predictedAt: _dateTime(json['predictedAt'])!,
        payload: (json['payload'] as Map<String, dynamic>?) ?? const {},
        score: (json['score'] as num?)?.toDouble(),
        scoredAt: _dateTime(json['scoredAt']),
      );

  ResolutionExport _resolutionFromJson(Map<String, dynamic> json) =>
      ResolutionExport(
        decidedAt: _dateTime(json['decidedAt'])!,
        chosenOption: json['chosenOption'] as String,
        resolutionCheckDate: _dateTime(json['resolutionCheckDate'])!,
        satisfactionScore: json['satisfactionScore'] as int?,
        reflection: json['reflection'] as String?,
      );

  DateTime? _dateTime(dynamic value) {
    if (value == null) return null;
    if (value is String) return DateTime.parse(value);
    throw FormatException('Cannot parse DateTime from: $value');
  }
}
