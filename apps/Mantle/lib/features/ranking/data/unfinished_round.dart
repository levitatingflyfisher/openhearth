// lib/features/ranking/data/unfinished_round.dart
//
// Finds a household round left part-way so it can be picked up again
// (audit finding 8). Nothing new is stored: every pick is already a row in
// ranking_matches, so the round is rebuilt by replaying them.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/database.dart';
import '../../../core/providers.dart';
import '../../../core/retry_policy.dart';
import '../../content/domain/domain.dart';
import '../domain/round_service.dart';

/// Where an unfinished round stands, for a given order of members.
class RoundPosition {
  const RoundPosition({
    required this.memberIndex,
    required this.domainIndex,
    required this.decisions,
    required this.atHandoff,
  });

  /// At the hand-off: [memberIndex] is the member who finished; the next
  /// one has not started. Otherwise the member whose turn it is.
  final int memberIndex;
  final int domainIndex;

  /// Picks already made in [domainIndex] (0 at a hand-off).
  final int decisions;
  final bool atHandoff;
}

/// The newest household round, when it is neither finished nor untouched.
class UnfinishedRound {
  UnfinishedRound._(this.roundId, this.sessions, this.matches);

  final String roundId;

  /// (memberId, domain name) → session.
  final Map<(String, String), RankingSession> sessions;

  /// Session id → its picks, in the order they were made.
  final Map<String, List<RankingMatch>> matches;

  Set<String> get memberIds => {for (final k in sessions.keys) k.$1};

  /// True when [currentMemberIds] are exactly the round's people AND every
  /// member has a session for every household domain. Only then is it resumed;
  /// a round for other people or an incomplete/corrupt round starts fresh.
  bool isFor(Iterable<String> currentMemberIds) {
    final currentSet = currentMemberIds.toSet();
    if (memberIds.length != currentSet.length ||
        !memberIds.containsAll(currentSet)) {
      return false;
    }
    for (final memberId in currentSet) {
      for (final d in Domain.values) {
        if (!sessions.containsKey((memberId, d.name))) {
          return false;
        }
      }
    }
    return true;
  }

  /// Where the round stands for [memberOrder] (ids, the round's order).
  /// Validates every `(memberId, domain)` lookup defensively rather than
  /// force-unwrapping.
  RoundPosition position(List<String> memberOrder) {
    for (var mi = 0; mi < memberOrder.length; mi++) {
      for (var di = 0; di < Domain.values.length; di++) {
        final s = sessions[(memberOrder[mi], Domain.values[di].name)];
        if (s == null) {
          return RoundPosition(
            memberIndex: mi,
            domainIndex: di,
            decisions: 0,
            atHandoff: false,
          );
        }
        if (s.isComplete) continue;
        final made = matches[s.id]?.length ?? 0;
        if (mi > 0 && di == 0 && made == 0) {
          return RoundPosition(
              memberIndex: mi - 1,
              domainIndex: Domain.values.length - 1,
              decisions: 0,
              atHandoff: true);
        }
        return RoundPosition(
            memberIndex: mi, domainIndex: di, decisions: made, atHandoff: false);
      }
    }
    // Unreachable for an unfinished round.
    return const RoundPosition(
        memberIndex: 0, domainIndex: 0, decisions: 0, atHandoff: false);
  }
}

/// The newest household canon round, if it was left part-way. A round that is
/// complete, or that nobody has made a pick in, is not offered.
Future<UnfinishedRound?> findUnfinishedRound(MantleDatabase db) async {
  final rounds = await db.roundsDao.forCurriculum(kCurriculumHouseholdCanon);
  for (final round in rounds) {
    final sessions = await db.sessionsDao.forRound(round.id);
    if (sessions.isEmpty) continue;
    final sessionMap = {for (final s in sessions) (s.memberId, s.domain): s};
    final memberIds = {for (final s in sessions) s.memberId};
    final hasAllDomainSessions = memberIds.every(
      (m) => Domain.values.every((d) => sessionMap.containsKey((m, d.name))),
    );
    if (!hasAllDomainSessions) continue;
    if (sessions.every((s) => s.isComplete)) return null;
    final matches = <String, List<RankingMatch>>{};
    var total = 0;
    for (final s in sessions) {
      final rows = await db.matchesDao.rawForSession(s.id);
      matches[s.id] = rows;
      total += rows.length;
    }
    if (total == 0) return null;
    return UnfinishedRound._(round.id, sessionMap, matches);
  }
  return null;
}

/// What Home offers about an unfinished round.
class RoundResumeOffer {
  const RoundResumeOffer.continueWith(this.line) : peopleChanged = false;
  const RoundResumeOffer.setAside()
      : line = 'Your unfinished round was set aside: the people have '
            'changed since.',
        peopleChanged = true;

  /// Where it stands ("Aria is 8 of 12 into Tailoring."), or why it is not
  /// offered.
  final String line;
  final bool peopleChanged;
}

String domainLabel(Domain d) => switch (d) {
      Domain.architecture => 'Architecture',
      Domain.tailoring => 'Tailoring',
      Domain.interiors => 'Interiors',
    };

/// What Home offers about an unfinished round. Home stays alive under
/// Settings, so this is in `storedDataCaches`: Clear all data and a restore
/// reload it.
final roundResumeOfferProvider =
    FutureProvider.autoDispose<RoundResumeOffer?>((ref) async {
  final db = ref.watch(databaseProvider);
  final round = await findUnfinishedRound(db);
  if (round == null) return null;
  final members = await db.membersDao.all();
  if (!round.isFor(members.map((m) => m.id))) {
    return const RoundResumeOffer.setAside();
  }
  final order = [for (final m in members) m.id];
  final p = round.position(order);
  if (p.atHandoff) {
    return RoundResumeOffer.continueWith(
        '${members[p.memberIndex + 1].label}’s turn is next.');
  }
  return RoundResumeOffer.continueWith(
      '${members[p.memberIndex].label} is ${p.decisions} of '
      '$kDecisionsPerDomain into '
      '${domainLabel(Domain.values[p.domainIndex])}.');
}, name: 'roundResumeOfferProvider', retry: noAutoRetry);
