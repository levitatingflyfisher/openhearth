import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart' show Value;

import '../../../core/storage/app_database.dart';
import '../../../core/storage/legacy_settings_migrator.dart';

/// Best-run storage over the typed Drift `rush_bests` table (foreign-keyed to
/// `profiles.id` with `ON DELETE CASCADE`, and carried explicitly in OHBK
/// backups).
///
/// One row per profile, not one per round length: a run's comparable quantity
/// is its pace (see [RushGhost.pace]), and pace holds across lengths, so one
/// stored curve serves every round the child plays.
class RushBestStore {
  RushBestStore(this._db);

  final AppDatabase _db;

  /// The stored best run as cumulative ms per hatched egg, or null when this
  /// profile has never finished a round (the first run races solo).
  /// A corrupt row degrades to null so Hatch Rush never crashes on stale data.
  Future<List<int>?> read(int profileId) async {
    final row = await (_db.select(
      _db.rushBests,
    )..where((t) => t.profileId.equals(profileId))).getSingleOrNull();
    if (row == null) return null;
    final run = decodeRushRunJson(row.cumulativeMsJson);
    return run == null || run.isEmpty ? null : run;
  }

  Future<void> write(int profileId, List<int> cumulativeMs) => _db
      .into(_db.rushBests)
      .insertOnConflictUpdate(
        RushBestsCompanion.insert(
          profileId: Value(profileId),
          cumulativeMsJson: jsonEncode(cumulativeMs),
          updatedAt: clock.now(),
        ),
      );
}
