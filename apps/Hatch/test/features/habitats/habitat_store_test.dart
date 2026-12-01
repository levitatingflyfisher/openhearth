import 'package:clock/clock.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hatch/core/storage/app_database.dart';
import 'package:hatch/features/habitats/data/habitat_store.dart';
import 'package:hatch/features/habitats/domain/habitat_layout.dart';

void main() {
  late AppDatabase db;
  late HabitatStore store;

  Future<int> createProfile(int id) async {
    await db
        .into(db.profiles)
        .insert(
          ProfilesCompanion.insert(
            id: Value(id),
            glyphSeed: id * 13,
            createdAt: DateTime(2026, 8),
          ),
        );
    return id;
  }

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = HabitatStore(db);
  });

  tearDown(() => db.close());

  test('round-trips a layout through the typed habitats table', () async {
    await createProfile(7);
    const layout = HabitatLayout(
      biome: HabitatBiome.pond,
      slots: {0: '2x3', 5: '4x7', 8: '5x5'},
    );
    await store.save(7, layout);
    expect(await store.load(7), layout);
    expect(await db.select(db.settings).get(), isEmpty);
  });

  test('profiles never share a habitat shelf', () async {
    await createProfile(3);
    await createProfile(4);
    await store.save(3, const HabitatLayout(biome: HabitatBiome.hill));
    final row = await (db.select(
      db.habitats,
    )..where((t) => t.profileId.equals(3))).getSingleOrNull();
    expect(row, isNotNull);
    // The other profile still gets the default empty meadow.
    expect(await store.load(4), const HabitatLayout());
  });

  test(
    'a saved layout overwrites the previous one (no history, no growth)',
    () async {
      await createProfile(1);
      await store.save(1, const HabitatLayout(slots: {0: '2x3'}));
      await store.save(1, const HabitatLayout(slots: {1: '2x3'}));
      expect(await store.load(1), const HabitatLayout(slots: {1: '2x3'}));
      final rows = await db.select(db.habitats).get();
      expect(rows, hasLength(1));
    },
  );

  test(
    'missing row and corrupt JSON both degrade to the default layout',
    () async {
      await createProfile(9);
      expect(await store.load(9), const HabitatLayout());

      await db
          .into(db.habitats)
          .insertOnConflictUpdate(
            HabitatsCompanion.insert(
              profileId: const Value(9),
              json: 'not json at all',
              updatedAt: DateTime(2026, 8),
            ),
          );
      expect(await store.load(9), const HabitatLayout());

      // Valid JSON, wrong shape.
      await db
          .into(db.habitats)
          .insertOnConflictUpdate(
            HabitatsCompanion.insert(
              profileId: const Value(9),
              json: '[1, 2, 3]',
              updatedAt: DateTime(2026, 8),
            ),
          );
      expect(await store.load(9), const HabitatLayout());
    },
  );

  group('HabitatLayout', () {
    test('fromJson tolerates unknown biomes and bad slots', () {
      final layout = HabitatLayout.fromJson(const {
        'v': 1,
        'biome': 'volcano',
        'slots': {
          '0': '2x3',
          'x': '4x4', // unparseable key: dropped
          '99': '5x5', // out of range: dropped
          '1': 7, // non-string critter: dropped
        },
      });
      expect(layout.biome, HabitatBiome.meadow);
      expect(layout.slots, {0: '2x3'});
    });

    test("place vacates the critter's previous slot", () {
      const start = HabitatLayout(slots: {2: '2x3'});
      final moved = start.place(6, '2x3');
      expect(moved.slots, {6: '2x3'});
    });

    test('place over an occupied slot replaces the occupant', () {
      const start = HabitatLayout(slots: {2: '2x3'});
      expect(start.place(2, '4x7').slots, {2: '4x7'});
    });

    test('clearSlot sends the occupant back to the roster', () {
      const start = HabitatLayout(slots: {2: '2x3', 3: '4x7'});
      expect(start.clearSlot(2).slots, {3: '4x7'});
    });
  });

  test(
    'saving over a corrupt value quarantines it into quarantined_snapshots',
    () async {
      await createProfile(9);
      await db
          .into(db.habitats)
          .insert(
            HabitatsCompanion.insert(
              profileId: const Value(9),
              json: '{"biome": "po',
              updatedAt: DateTime.utc(2026, 11, 9),
            ),
          );
      final at = DateTime.utc(2026, 11, 10, 9);
      await withClock(Clock.fixed(at), () async {
        await store.save(9, const HabitatLayout(biome: HabitatBiome.hill));
      });

      final quarantined = await db.select(db.quarantinedSnapshots).get();
      expect(quarantined, hasLength(1));
      expect(quarantined.single.profileId, 9);
      expect(quarantined.single.kind, 'habitat');
      expect(quarantined.single.payload, '{"biome": "po');
      expect(quarantined.single.quarantinedAt.toUtc(), at);
      expect(await db.select(db.settings).get(), isEmpty);
      expect(
        await store.load(9),
        const HabitatLayout(biome: HabitatBiome.hill),
      );
    },
  );
}
