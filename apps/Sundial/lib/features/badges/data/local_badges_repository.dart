// lib/features/badges/data/local_badges_repository.dart
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:sundial/core/storage/app_database.dart';
import 'package:sundial/features/badges/data/badges_dao.dart';
import 'package:sundial/features/badges/domain/badges_repository.dart';
import 'package:sundial/features/sessions/data/sessions_dao.dart';

class LocalBadgesRepository implements BadgesRepository {
  LocalBadgesRepository(this._badgesDao, this._sessionsDao);
  final BadgesDao _badgesDao;
  final SessionsDao _sessionsDao;

  /// Pure projection of badge attainment from cumulative session totals plus
  /// persisted first-celebration markers (`Badges.earnedAt`).
  ///
  /// Persisted markers ensure earned milestones are never revoked (operator
  /// ruling) and deduplicate confetti, while session-total derivation ensures
  /// milestones are immediately reflected whenever sessions cross a threshold
  /// (including imports and edits) without waiting for a separate write latch.
  static List<Badge> deriveBadges(
    List<Badge> catalog,
    int totalSeconds, {
    int derivedEarnedAtMs = 1,
  }) {
    final totalHours = totalSeconds ~/ 3600;
    return [
      for (final badge in catalog)
        if (badge.earnedAt != null)
          badge
        else if (totalHours >= badge.thresholdHours)
          badge.copyWith(earnedAt: Value(derivedEarnedAtMs))
        else
          badge,
    ];
  }

  @override
  Stream<List<Badge>> watchAllBadges() {
    late StreamController<List<Badge>> controller;
    StreamSubscription<List<Badge>>? badgesSub;
    StreamSubscription<int>? totalsSub;
    List<Badge>? latestCatalog;
    int? latestTotalSecs;

    void emitIfReady() {
      final catalog = latestCatalog;
      final totalSecs = latestTotalSecs;
      if (catalog == null || totalSecs == null || controller.isClosed) return;
      controller.add(deriveBadges(catalog, totalSecs));
    }

    controller = StreamController<List<Badge>>(
      onListen: () {
        badgesSub = _badgesDao.watchAll().listen(
          (rows) {
            latestCatalog = rows;
            emitIfReady();
          },
          onError: controller.addError,
        );
        totalsSub = _sessionsDao.watchAllTimeSeconds().listen(
          (secs) {
            latestTotalSecs = secs;
            emitIfReady();
          },
          onError: controller.addError,
        );
      },
      onCancel: () async {
        await badgesSub?.cancel();
        await totalsSub?.cancel();
      },
    );
    return controller.stream;
  }

  @override
  Future<List<Badge>> checkAndAwardMilestones() async {
    final totalSecs = await _sessionsDao.watchAllTimeSeconds().first;
    final totalHours = totalSecs ~/ 3600;

    final allBadges = await _badgesDao.getAll();
    final newlyAwarded = <Badge>[];
    final now = DateTime.now().millisecondsSinceEpoch;

    for (final badge in allBadges) {
      if (badge.earnedAt == null && totalHours >= badge.thresholdHours) {
        await _badgesDao.markEarned(badge.id, now);
        newlyAwarded.add(badge.copyWith(earnedAt: Value(now)));
      }
    }

    return newlyAwarded;
  }

  @override
  Future<void> restoreEarnedBadges(Map<String, int> earnedByIdMs) async {
    final known = {for (final b in await _badgesDao.getAll()) b.id};
    for (final entry in earnedByIdMs.entries) {
      if (!known.contains(entry.key)) continue;
      await _badgesDao.markEarned(entry.key, entry.value);
    }
  }
}
