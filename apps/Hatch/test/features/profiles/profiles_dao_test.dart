import 'package:clock/clock.dart';
import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hatch/core/storage/app_database.dart';
import 'package:hatch/features/habitats/data/habitat_store.dart';
import 'package:hatch/features/habitats/domain/habitat_layout.dart';
import 'package:hatch/features/profiles/data/profiles_dao.dart';
import 'package:hatch/features/rush/data/rush_best_store.dart';

void main() {
  late AppDatabase db;
  late ProfilesDao dao;

  final fixed = DateTime(2026, 8, 6, 9);

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    dao = ProfilesDao(db);
  });

  tearDown(() => db.close());

  Future<int> seedEventFor(int profileId) async {
    return db
        .into(db.answerEvents)
        .insert(
          AnswerEventsCompanion.insert(
            profileId: profileId,
            factA: 3,
            factB: 8,
            direction: 0,
            kind: 4, // EventKind.bee.index per the contract
            rung: 3,
            correct: true,
            latencyMs: const Value(1800),
            production: true,
            at: fixed,
          ),
        );
  }

  Future<void> seedAllProfileOwnedRows(int profileId) async {
    await seedEventFor(profileId);
    await db
        .into(db.vignetteCompletions)
        .insert(
          VignetteCompletionsCompanion.insert(
            profileId: profileId,
            family: 'x2',
            completedAt: fixed,
          ),
        );
    await db
        .into(db.engineSnapshots)
        .insert(
          EngineSnapshotsCompanion.insert(
            profileId: Value(profileId),
            json: '{"v":1}',
            updatedAt: fixed,
          ),
        );
    await HabitatStore(db).save(
      profileId,
      const HabitatLayout(biome: HabitatBiome.pond, slots: {0: '2x3'}),
    );
    await RushBestStore(db).write(profileId, const [1200, 2400]);
    await db
        .into(db.quarantinedSnapshots)
        .insert(
          QuarantinedSnapshotsCompanion.insert(
            profileId: profileId,
            kind: 'engine',
            payload: '{"corrupt',
            quarantinedAt: fixed,
          ),
        );
  }

  group('createProfile', () {
    test(
      'creates with empty name, a glyph seed, and clock-driven createdAt',
      () async {
        final id = await withClock(
          Clock.fixed(fixed),
          () => dao.createProfile(),
        );
        final rows = await dao.watchAll().first;

        expect(rows, hasLength(1));
        expect(rows.single.id, id);
        expect(rows.single.name, isEmpty);
        expect(rows.single.createdAt, fixed);
      },
    );

    test('rotates paletteIndex across successive profiles', () async {
      await dao.createProfile();
      await dao.createProfile();
      final rows = await dao.watchAll().first;
      expect(rows[0].paletteIndex, isNot(rows[1].paletteIndex));
    });

    test('distinct profiles get distinct glyph seeds', () async {
      await dao.createProfile();
      await dao.createProfile();
      final rows = await dao.watchAll().first;
      expect(rows[0].glyphSeed, isNot(rows[1].glyphSeed));
    });
  });

  group('rename', () {
    test('updates the name in place', () async {
      final id = await dao.createProfile();
      await dao.rename(id, 'Ada');
      final rows = await dao.watchAll().first;
      expect(rows.single.name, 'Ada');
    });
  });

  group('remove and ON DELETE CASCADE', () {
    test(
      'deletes the profile and cascades events, vignettes, snapshot, habitat, '
      'rush best, and quarantined snapshots while preserving device settings',
      () async {
        await db
            .into(db.settings)
            .insert(
              SettingsCompanion.insert(key: 'sound_muted', value: '1'),
            );
        final id = await dao.createProfile();
        await seedAllProfileOwnedRows(id);

        await dao.remove(id);

        expect(await dao.watchAll().first, isEmpty);
        expect(await db.select(db.answerEvents).get(), isEmpty);
        expect(await db.select(db.vignetteCompletions).get(), isEmpty);
        expect(await db.select(db.engineSnapshots).get(), isEmpty);
        expect(await db.select(db.habitats).get(), isEmpty);
        expect(await db.select(db.rushBests).get(), isEmpty);
        expect(await db.select(db.quarantinedSnapshots).get(), isEmpty);
        final settings = await db.select(db.settings).get();
        expect(settings, hasLength(1));
        expect(settings.single.key, 'sound_muted');
      },
    );

    test(
      'raw DELETE FROM profiles cascades all child tables via SQLite FK',
      () async {
        final id = await dao.createProfile();
        await seedAllProfileOwnedRows(id);

        await (db.delete(db.profiles)..where((t) => t.id.equals(id))).go();

        expect(await db.select(db.answerEvents).get(), isEmpty);
        expect(await db.select(db.vignetteCompletions).get(), isEmpty);
        expect(await db.select(db.engineSnapshots).get(), isEmpty);
        expect(await db.select(db.habitats).get(), isEmpty);
        expect(await db.select(db.rushBests).get(), isEmpty);
        expect(await db.select(db.quarantinedSnapshots).get(), isEmpty);
      },
    );

    test('leaves other profiles untouched', () async {
      final keep = await dao.createProfile();
      final drop = await dao.createProfile();
      await seedAllProfileOwnedRows(keep);
      await seedAllProfileOwnedRows(drop);

      await dao.remove(drop);

      final rows = await dao.watchAll().first;
      expect(rows.single.id, keep);
      expect(
        (await db.select(db.answerEvents).get()).single.profileId,
        keep,
      );
      expect(
        (await db.select(db.vignetteCompletions).get()).single.profileId,
        keep,
      );
      expect((await db.select(db.habitats).get()).single.profileId, keep);
      expect((await db.select(db.rushBests).get()).single.profileId, keep);
      expect(
        (await db.select(db.quarantinedSnapshots).get()).single.profileId,
        keep,
      );
    });
  });
}
