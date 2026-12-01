import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers/core_providers.dart';
import '../../../core/storage/app_database.dart';
import '../domain/habitat_layout.dart';

/// Persists each profile's habitat in the typed `habitats` table (foreign-keyed
/// to `profiles.id` with `ON DELETE CASCADE`). Unreadable values are quarantined
/// into `quarantined_snapshots` before being overwritten.
class HabitatStore {
  HabitatStore(this._db);

  final AppDatabase _db;

  Future<HabitatLayout> load(int profileId) async {
    final row = await _row(profileId);
    if (row == null) return const HabitatLayout();
    // A corrupt value degrades to an empty meadow, silently: the habitat
    // is decoration and must never turn into an error screen.
    return _decode(row.json) ?? const HabitatLayout();
  }

  Future<Habitat?> _row(int profileId) => (_db.select(
    _db.habitats,
  )..where((t) => t.profileId.equals(profileId))).getSingleOrNull();

  static HabitatLayout? _decode(String value) {
    try {
      return HabitatLayout.fromJson(jsonDecode(value) as Map<String, Object?>);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<void> save(int profileId, HabitatLayout layout) async {
    final now = clock.now();
    await _db.transaction(() async {
      // Load shows a corrupt value as an empty meadow, and this save would
      // overwrite it for good. Quarantine the unreadable payload first.
      final old = await _row(profileId);
      if (old != null && _decode(old.json) == null) {
        await _db
            .into(_db.quarantinedSnapshots)
            .insert(
              QuarantinedSnapshotsCompanion.insert(
                profileId: profileId,
                kind: 'habitat',
                payload: old.json,
                quarantinedAt: now,
              ),
            );
      }
      await _db
          .into(_db.habitats)
          .insertOnConflictUpdate(
            HabitatsCompanion.insert(
              profileId: Value(profileId),
              json: jsonEncode(layout.toJson()),
              updatedAt: now,
            ),
          );
    });
  }
}

final habitatStoreProvider = Provider<HabitatStore>(
  (ref) => HabitatStore(ref.watch(appDatabaseProvider)),
);
