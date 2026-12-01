import 'package:clock/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hatch/core/storage/app_database.dart';
import 'package:hatch/features/habitats/data/habitat_store.dart';
import 'package:hatch/features/habitats/domain/habitat_layout.dart';
import 'package:hatch/features/rush/data/rush_best_store.dart';

void main() {
  test(
    'v1 -> v2 migration promotes habitat, rush best, and quarantined blobs '
    'out of settings, drops orphans, and keeps device settings intact',
    () async {
      final migratedAt = DateTime.utc(2026, 12, 1, 9);
      final executor = NativeDatabase.memory(
        setup: (rawDb) {
          rawDb.execute('''
            CREATE TABLE profiles (
              id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
              name TEXT NOT NULL DEFAULT '',
              glyph_seed INTEGER NOT NULL,
              palette_index INTEGER NOT NULL DEFAULT 0,
              created_at INTEGER NOT NULL
            );
          ''');
          rawDb.execute('''
            CREATE TABLE answer_events (
              id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
              profile_id INTEGER NOT NULL REFERENCES profiles (id),
              fact_a INTEGER NOT NULL,
              fact_b INTEGER NOT NULL,
              direction INTEGER NOT NULL,
              kind INTEGER NOT NULL,
              rung INTEGER NOT NULL,
              correct INTEGER NOT NULL,
              latency_ms INTEGER NULL,
              production INTEGER NOT NULL,
              at INTEGER NOT NULL
            );
          ''');
          rawDb.execute('''
            CREATE TABLE engine_snapshots (
              profile_id INTEGER NOT NULL REFERENCES profiles (id),
              json TEXT NOT NULL,
              updated_at INTEGER NOT NULL,
              PRIMARY KEY (profile_id)
            );
          ''');
          rawDb.execute('''
            CREATE TABLE settings (
              key TEXT NOT NULL,
              value TEXT NOT NULL,
              PRIMARY KEY (key)
            );
          ''');
          rawDb.execute('PRAGMA user_version = 1;');

          rawDb.execute(
            "INSERT INTO profiles (id, name, glyph_seed, palette_index, created_at) "
            "VALUES (1, 'Ada', 7, 0, 1786000000), (2, 'Leo', 11, 1, 1786000100);",
          );
          rawDb.execute('''
            INSERT INTO settings (key, value) VALUES
              ('sound_muted', '1'),
              ('habitat.1', '{"v":1,"biome":"pond","slots":{"0":"2x3"}}'),
              ('habitat.99', '{"v":1,"biome":"hill","slots":{"1":"4x4"}}'),
              ('habitat.aside.1.2026-11-10T09:00:00.000Z', '{"corrupt_hab'),
              ('engine.aside.1.2026-11-10T10:00:00.000Z', '{"corrupt_eng'),
              ('engine.aside.99.2026-11-10T10:00:00.000Z', '{"orphan_eng'),
              ('rush.best.1', '[1200,2400,3600]'),
              ('rush.best.1.4', '[100,200,300,400]'),
              ('rush.best.2.4', '[2000,4000,6000,8000]'),
              ('rush.best.2.8', '[1500,3000,4500,6000,7500,9000,10500,12000]'),
              ('rush.best.99', '[500,1000]');
          ''');
        },
      );

      final db = AppDatabase(executor);
      addTearDown(db.close);

      await withClock(Clock.fixed(migratedAt), () async {
        // Trigger schema open + v1->v2 upgrade.
        final profiles = await db.select(db.profiles).get();
        expect(profiles, hasLength(2));
      });

      // Habitats migrated for profile 1, orphan 99 discarded.
      expect(
        await HabitatStore(db).load(1),
        const HabitatLayout(biome: HabitatBiome.pond, slots: {0: '2x3'}),
      );
      expect(await db.select(db.habitats).get(), hasLength(1));

      // Rush bests migrated: current row wins for profile 1; quickest legacy
      // per-count row by pace (1500/egg) wins for profile 2; orphan 99 dropped.
      expect(await RushBestStore(db).read(1), [1200, 2400, 3600]);
      expect(await RushBestStore(db).read(2), hasLength(8));
      expect(await db.select(db.rushBests).get(), hasLength(2));

      // Quarantined snapshots migrated for profile 1, orphan 99 dropped.
      final quarantined = await db.select(db.quarantinedSnapshots).get();
      expect(quarantined, hasLength(2));
      expect(quarantined.every((q) => q.profileId == 1), isTrue);
      expect(quarantined.map((q) => q.kind).toSet(), {'habitat', 'engine'});
      expect(
        quarantined.firstWhere((q) => q.kind == 'habitat').payload,
        '{"corrupt_hab',
      );
      expect(
        quarantined.firstWhere((q) => q.kind == 'engine').payload,
        '{"corrupt_eng',
      );

      // Settings contains ONLY genuine device-wide preferences.
      final remainingSettings = await db.select(db.settings).get();
      expect(remainingSettings, hasLength(1));
      expect(remainingSettings.single.key, 'sound_muted');
      expect(remainingSettings.single.value, '1');
    },
  );
}
