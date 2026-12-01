import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/database/app_database.dart';
import '../../case/domain/entities/case.dart';
import '../../case/domain/entities/poll.dart';
import '../../outside_view/domain/entities/outside_view.dart';
import '../domain/entities/export_bundle.dart';

/// Rehydrates [AppDatabase] from an [ExportBundle], the mirror image of
/// [ExportService.gather()]. Used by the encrypted-backup restore path
/// (`lib/features/sanctuary_backup/data/backup_serializer.dart`).
///
/// **Destructive.** Wipes every user-owned table in [AppDatabase] (leaving only
/// bundled `reference_classes` untouched) and re-inserts inside ONE transaction
/// in FK-safe order (children before parents on wipe, parents before children
/// on insert). A failure anywhere rolls the whole transaction back.
class ImportService {
  ImportService(this._db, {Uuid? uuid}) : _uuid = uuid ?? const Uuid();
  final AppDatabase _db;
  final Uuid _uuid;

  Future<void> restoreAll(ExportBundle bundle) async {
    await _db.transaction(() async {
      // Wipe children before parents (PRAGMA foreign_keys = ON).
      await _db.delete(_db.resolutions).go();
      await _db.delete(_db.modelPredictions).go();
      await _db.delete(_db.outsideViews).go();
      await _db.delete(_db.polls).go();
      await _db.delete(_db.cases).go();
      await _db.delete(_db.partyBallots).go();
      await _db.delete(_db.parties).go();
      await _db.delete(_db.groupMembers).go();
      await _db.delete(_db.groups).go();
      await _db.delete(_db.forecasters).go();
      await _db.delete(_db.communityForecasts).go();

      // Re-insert parents before children.
      for (final entry in bundle.cases) {
        await _db.into(_db.cases).insert(_caseCompanion(entry.case_));

        for (final poll in entry.polls) {
          await _db.into(_db.polls).insert(_pollCompanion(poll));
        }

        final outsideView = entry.outsideView;
        if (outsideView != null) {
          await _db
              .into(_db.outsideViews)
              .insert(_outsideViewCompanion(outsideView));
        }

        final resolution = entry.resolution;
        if (resolution != null) {
          await _db.into(_db.resolutions).insert(
                ResolutionsCompanion.insert(
                  id: _uuid.v4(),
                  caseId: entry.case_.id,
                  decidedAt: resolution.decidedAt,
                  chosenOption: resolution.chosenOption,
                  resolutionCheckDate: resolution.resolutionCheckDate,
                  satisfactionScore: Value(resolution.satisfactionScore),
                  reflection: Value(resolution.reflection),
                ),
              );
        }

        for (final prediction in entry.predictions) {
          await _db.into(_db.modelPredictions).insert(
                ModelPredictionsCompanion.insert(
                  id: prediction.id,
                  caseId: entry.case_.id,
                  modelVersion: prediction.modelVersion,
                  kind: prediction.kind.name,
                  predictedAt: prediction.predictedAt,
                  payload: prediction.payload,
                  score: Value(prediction.score),
                  scoredAt: Value(prediction.scoredAt),
                ),
              );
        }
      }

      for (final group in bundle.groups) {
        await _db.into(_db.groups).insert(
              GroupsCompanion.insert(
                id: group.id,
                name: group.name,
                createdAt: group.createdAt,
                archived: Value(group.archived),
              ),
            );
      }

      for (final member in bundle.groupMembers) {
        await _db.into(_db.groupMembers).insert(
              GroupMembersCompanion.insert(
                id: member.id,
                groupId: member.groupId,
                memberId: member.memberId,
                displayName: member.displayName,
                joinedAt: member.joinedAt,
              ),
            );
      }

      for (final party in bundle.parties) {
        await _db.into(_db.parties).insert(
              PartiesCompanion.insert(
                id: party.id,
                title: party.title,
                votingMethod: party.votingMethod.name,
                options: [
                  for (final o in party.options) {'id': o.id, 'label': o.label},
                ],
                createdAt: party.createdAt,
                closed: Value(party.closed),
                groupId: Value(party.groupId),
                considered: Value(party.considered),
              ),
            );
      }

      for (final ballot in bundle.partyBallots) {
        await _db.into(_db.partyBallots).insert(
              PartyBallotsCompanion.insert(
                id: ballot.id,
                partyId: ballot.partyId,
                method: ballot.method.name,
                approvals: ballot.approvals,
                ranking: ballot.ranking,
                submittedAt: ballot.submittedAt,
                memberId: Value(ballot.memberId),
                revision: Value(ballot.revision),
              ),
            );
      }

      for (final forecaster in bundle.forecasters) {
        await _db.into(_db.forecasters).insert(
              ForecastersCompanion.insert(
                id: forecaster.id,
                displayName: forecaster.displayName,
                kind: forecaster.kind.name,
                configJson: forecaster.config,
                enabled: Value(forecaster.enabled),
                createdAt: forecaster.createdAt,
              ),
            );
      }

      for (final id in bundle.communityForecastIds) {
        await _db.into(_db.communityForecasts).insert(
              CommunityForecastsCompanion.insert(id: id),
            );
      }

      await _db.into(_db.userProfile).insertOnConflictUpdate(
            UserProfileCompanion.insert(
              id: const Value(1),
              sesBracket: Value(bundle.profile.sesBracket),
              religiosity: Value(bundle.profile.religiosity),
              relationshipStatus: Value(bundle.profile.relationshipStatus),
            ),
          );
    });
  }

  CasesCompanion _caseCompanion(Case c) => CasesCompanion.insert(
        id: c.id,
        createdAt: c.createdAt,
        deadline: Value(c.deadline),
        status: c.status.name,
        question: c.question,
        optionA: c.optionA,
        optionB: c.optionB,
        statedCriteria: c.statedCriteria.map((crit) => crit.toJson()).toList(),
        stakes: c.stakes.name,
        regretHorizon: c.regretHorizon.name,
        category: Value(c.category),
        communityVisible: Value(c.communityVisible),
      );

  PollsCompanion _pollCompanion(Poll p) => PollsCompanion.insert(
        id: p.id,
        caseId: p.caseId,
        createdAt: p.createdAt,
        pollNumber: p.pollNumber,
        lean: p.lean,
        rationale: Value(p.rationale),
        confidence: p.confidence.name,
        revealed: Value(p.revealed),
      );

  OutsideViewsCompanion _outsideViewCompanion(OutsideView v) =>
      OutsideViewsCompanion.insert(
        id: v.id,
        caseId: v.caseId,
        generatedAt: v.generatedAt,
        baseRateSummary: v.baseRateSummary,
        referenceClassUsed: v.referenceClassUsed,
        uncertaintyLevel: v.uncertaintyLevel,
        stratificationFactors: v.stratificationFactors,
        llmMode: v.llmMode,
        modelVersion: v.modelVersion,
        citations: Value(v.citations.map((c) => c.toJson()).toList()),
      );
}
