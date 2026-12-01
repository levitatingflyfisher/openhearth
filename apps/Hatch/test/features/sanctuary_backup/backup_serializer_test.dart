import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hatch/core/storage/app_database.dart';
import 'package:hatch/features/habitats/data/habitat_store.dart';
import 'package:hatch/features/habitats/domain/habitat_layout.dart';
import 'package:hatch/features/rush/data/rush_best_store.dart';
import 'package:hatch/features/sanctuary_backup/data/backup_serializer.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

void main() {
  late AppDatabase db;
  late HatchBackupSerializer serializer;

  final fixed = DateTime.utc(2026, 8, 6, 9);

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    serializer = HatchBackupSerializer(db);
  });

  tearDown(() => db.close());

  Future<int> seedProfile({String name = 'Ada'}) async {
    return db
        .into(db.profiles)
        .insert(
          ProfilesCompanion.insert(
            name: Value(name),
            glyphSeed: 42,
            paletteIndex: const Value(1),
            createdAt: fixed,
          ),
        );
  }

  Future<void> seedEvent(int profileId) async {
    await db
        .into(db.answerEvents)
        .insert(
          AnswerEventsCompanion.insert(
            profileId: profileId,
            factA: 3,
            factB: 8,
            direction: 1,
            kind: 4,
            rung: 3,
            correct: true,
            latencyMs: const Value(1750),
            production: true,
            at: fixed,
            atMs: Value(fixed.millisecondsSinceEpoch),
          ),
        );
  }

  Future<void> seedSnapshot(int profileId) async {
    await db
        .into(db.engineSnapshots)
        .insert(
          EngineSnapshotsCompanion.insert(
            profileId: Value(profileId),
            json: '{"version":1}',
            updatedAt: fixed,
          ),
        );
  }

  group('dumpAll', () {
    test(
      'wraps the fleet envelope: app id, schema version 2, createdAt',
      () async {
        final bytes = await withClock(
          Clock.fixed(fixed),
          () async => serializer.dumpAll(),
        );
        final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;

        expect(json['app'], 'hatch');
        expect(json['schemaVersion'], 2);
        expect(json['createdAt'], fixed.toIso8601String());
        expect(json['payload'], isA<Map<String, dynamic>>());
      },
    );

    test(
      'payload carries every profile with events, vignettes, snapshot, '
      'habitat, rush best, and quarantined snapshots',
      () async {
        final id = await seedProfile();
        await seedEvent(id);
        await seedSnapshot(id);
        await db
            .into(db.vignetteCompletions)
            .insert(
              VignetteCompletionsCompanion.insert(
                profileId: id,
                family: 'x2',
                completedAt: fixed,
                afterAnswerEventId: const Value(1),
              ),
            );
        await withClock(Clock.fixed(fixed), () async {
          await HabitatStore(db).save(
            id,
            const HabitatLayout(biome: HabitatBiome.pond, slots: {0: '2x3'}),
          );
          await RushBestStore(db).write(id, const [1100, 2200]);
        });
        await db
            .into(db.quarantinedSnapshots)
            .insert(
              QuarantinedSnapshotsCompanion.insert(
                profileId: id,
                kind: 'engine',
                payload: '{"broken',
                quarantinedAt: fixed,
              ),
            );

        final bytes = await serializer.dumpAll();
        final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
        final payload = json['payload'] as Map<String, dynamic>;

        expect(payload['profiles'], hasLength(1));
        expect(payload['answerEvents'], hasLength(1));
        expect(payload['vignetteCompletions'], hasLength(1));
        expect(payload['engineSnapshots'], hasLength(1));
        expect(payload['habitats'], hasLength(1));
        expect(payload['rushBests'], hasLength(1));
        expect(payload['quarantinedSnapshots'], hasLength(1));

        final event =
            (payload['answerEvents'] as List).single as Map<String, dynamic>;
        expect(event['factA'], 3);
        expect(event['factB'], 8);
        expect(event['direction'], 1);
        expect(event['production'], true);
        expect(event['latencyMs'], 1750);
      },
    );
  });

  group('describeBackup', () {
    test('reports row counts without writing', () async {
      final id = await seedProfile();
      await seedEvent(id);

      final manifest = await serializer.describeBackup(
        await serializer.dumpAll(),
      );

      expect(manifest.appId, 'hatch');
      expect(manifest.schemaVersion, 2);
      expect(manifest.tableCounts['profiles'], 1);
      expect(manifest.tableCounts['answerEvents'], 1);
    });

    test('rejects a payload from a different app', () async {
      final foreign = BackupEnvelope.wrap(
        appId: 'furrow',
        schemaVersion: 2,
        createdAt: fixed,
        payload: const {'profiles': []},
      );
      expect(
        () => serializer.describeBackup(foreign),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects a future schema version', () async {
      final future = BackupEnvelope.wrap(
        appId: 'hatch',
        schemaVersion: 99,
        createdAt: fixed,
        payload: const {'profiles': []},
      );
      expect(
        () => serializer.describeBackup(future),
        throwsA(isA<BackupSchemaException>()),
      );
    });
  });

  group('restoreAll', () {
    test(
      'replaces local data and round-trips all per-profile domain tables',
      () async {
        final backedUpId = await seedProfile(name: 'Ada');
        await seedEvent(backedUpId);
        await seedSnapshot(backedUpId);
        await db
            .into(db.vignetteCompletions)
            .insert(
              VignetteCompletionsCompanion.insert(
                profileId: backedUpId,
                family: 'x2',
                completedAt: fixed,
                afterAnswerEventId: const Value(1),
              ),
            );
        await withClock(Clock.fixed(fixed), () async {
          await HabitatStore(db).save(
            backedUpId,
            const HabitatLayout(biome: HabitatBiome.hill, slots: {4: '3x8'}),
          );
          await RushBestStore(db).write(backedUpId, const [1400, 2800, 4200]);
        });
        await db
            .into(db.quarantinedSnapshots)
            .insert(
              QuarantinedSnapshotsCompanion.insert(
                profileId: backedUpId,
                kind: 'habitat',
                payload: '{"bad',
                quarantinedAt: fixed,
              ),
            );
        await db
            .into(db.settings)
            .insert(SettingsCompanion.insert(key: 'sound_muted', value: '1'));

        final bytes = await serializer.dumpAll();

        // Mutate local state after the backup was taken.
        await db.delete(db.profiles).go();
        await db.delete(db.settings).go();
        final strayId = await seedProfile(name: 'Stray');
        await seedEvent(strayId);

        await serializer.restoreAll(bytes);

        final profiles = await db.select(db.profiles).get();
        expect(profiles.single.name, 'Ada');
        expect(profiles.single.id, backedUpId);
        final events = await db.select(db.answerEvents).get();
        expect(events.single.profileId, backedUpId);
        expect(events.single.at.toUtc(), fixed);
        final vignettes = await db.select(db.vignetteCompletions).get();
        expect(vignettes.single.profileId, backedUpId);
        expect(vignettes.single.family, 'x2');
        expect(vignettes.single.afterAnswerEventId, 1);
        final snapshots = await db.select(db.engineSnapshots).get();
        expect(snapshots.single.json, '{"version":1}');
        expect(
          await HabitatStore(db).load(backedUpId),
          const HabitatLayout(biome: HabitatBiome.hill, slots: {4: '3x8'}),
        );
        expect(
          await RushBestStore(db).read(backedUpId),
          const [1400, 2800, 4200],
        );
        final quarantined = await db.select(db.quarantinedSnapshots).get();
        expect(quarantined, hasLength(1));
        expect(quarantined.single.kind, 'habitat');
        expect(quarantined.single.payload, '{"bad');
        final settings = await db.select(db.settings).get();
        expect(settings, hasLength(1));
        expect(settings.single.key, 'sound_muted');
      },
    );

    test(
      'restoring a legacy v1 backup promotes per-profile settings KV rows into '
      'typed tables and drops orphaned profile keys',
      () async {
        final v1Backup = BackupEnvelope.wrap(
          appId: 'hatch',
          schemaVersion: 1,
          createdAt: fixed,
          payload: {
            'profiles': [
              {
                'id': 3,
                'name': 'Ada',
                'glyphSeed': 7,
                'paletteIndex': 0,
                'createdAt': fixed.toIso8601String(),
              },
            ],
            'engineSnapshots': const [],
            'answerEvents': const [],
            'settings': [
              {'key': 'sound_muted', 'value': '1'},
              {
                'key': 'habitat.3',
                'value': '{"v":1,"biome":"pond","slots":{"2":"3x4"}}',
              },
              {'key': 'habitat.99', 'value': '{"v":1,"biome":"hill"}'},
              {
                'key': 'habitat.aside.3.2026-11-10T09:00:00.000Z',
                'value': '{"bad_hab',
              },
              {
                'key': 'engine.aside.3.2026-11-10T10:00:00.000Z',
                'value': '{"bad_eng',
              },
              {'key': 'rush.best.3.4', 'value': '[2000,4000,6000,8000]'},
              {
                'key': 'rush.best.3.8',
                'value': '[1500,3000,4500,6000,7500,9000,10500,12000]',
              },
              {'key': 'rush.best.99', 'value': '[100,200]'},
            ],
          },
        );

        await withClock(Clock.fixed(fixed), () async {
          await serializer.restoreAll(v1Backup);
        });

        expect(
          await HabitatStore(db).load(3),
          const HabitatLayout(biome: HabitatBiome.pond, slots: {2: '3x4'}),
        );
        // Quickest legacy per-count run by pace (1500/egg over 8 eggs) wins.
        expect(await RushBestStore(db).read(3), hasLength(8));

        final quarantined = await db.select(db.quarantinedSnapshots).get();
        expect(quarantined, hasLength(2));
        expect(quarantined.map((q) => q.kind).toSet(), {'habitat', 'engine'});
        expect(quarantined.every((q) => q.profileId == 3), isTrue);

        // Settings retains strictly device-wide preferences.
        final settings = await db.select(db.settings).get();
        expect(settings, hasLength(1));
        expect(settings.single.key, 'sound_muted');
        expect(settings.single.value, '1');
      },
    );

    test('rejects a wrong-app payload without touching local data', () async {
      await seedProfile(name: 'Keep');
      final foreign = BackupEnvelope.wrap(
        appId: 'furrow',
        schemaVersion: 2,
        createdAt: fixed,
        payload: const {'profiles': []},
      );

      await expectLater(
        serializer.restoreAll(foreign),
        throwsA(isA<FormatException>()),
      );
      final profiles = await db.select(db.profiles).get();
      expect(profiles.single.name, 'Keep');
    });

    test('a bad row aborts the whole restore transactionally', () async {
      await seedProfile(name: 'Keep');
      final malformed = BackupEnvelope.wrap(
        appId: 'hatch',
        schemaVersion: 2,
        createdAt: fixed,
        payload: {
          'profiles': [
            {
              'id': 1,
              'name': 'Ok',
              'glyphSeed': 1,
              'paletteIndex': 0,
              'createdAt': fixed.toIso8601String(),
            },
            {'id': 2, 'name': 'Broken'}, // missing required fields
          ],
        },
      );

      await expectLater(serializer.restoreAll(malformed), throwsA(anything));
      final profiles = await db.select(db.profiles).get();
      expect(
        profiles.single.name,
        'Keep',
        reason: 'a failed restore must leave prior state untouched',
      );
    });
  });
}
