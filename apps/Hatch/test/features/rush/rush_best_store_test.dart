import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hatch/core/storage/app_database.dart';
import 'package:hatch/features/rush/data/rush_best_store.dart';

void main() {
  late AppDatabase db;
  late RushBestStore store;

  Future<void> createProfile(int id) async {
    await db
        .into(db.profiles)
        .insert(
          ProfilesCompanion.insert(
            id: Value(id),
            glyphSeed: id * 17,
            createdAt: DateTime(2026, 8),
          ),
        );
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    store = RushBestStore(db);
    await createProfile(1);
    await createProfile(2);
  });

  tearDown(() => db.close());

  Future<void> putRaw(int profileId, String value) => db
      .into(db.rushBests)
      .insertOnConflictUpdate(
        RushBestsCompanion.insert(
          profileId: Value(profileId),
          cumulativeMsJson: value,
          updatedAt: DateTime(2026, 8),
        ),
      );

  test('a missing row reads as null so the first run races solo', () async {
    expect(await store.read(1), isNull);
  });

  test('write/read round-trips through the typed rush_bests table', () async {
    await store.write(1, [1200, 2500, 4100]);
    expect(await store.read(1), [1200, 2500, 4100]);
    expect(await db.select(db.settings).get(), isEmpty);
  });

  test('writing again overwrites the stored best', () async {
    await store.write(1, [2000, 4000]);
    await store.write(1, [1000, 1900]);
    expect(await store.read(1), [1000, 1900]);
  });

  test('one row per profile, whatever the round length: a best set over '
      'five eggs is the same ghost a sixteen-egg round races', () async {
    await store.write(1, [2000, 4000, 6000, 8000, 10000]);
    expect(await store.read(1), hasLength(5));
    expect(await store.read(2), isNull);
  });

  test('profiles are stored independently', () async {
    await store.write(1, [100]);
    await store.write(2, [300]);
    expect(await store.read(1), [100]);
    expect(await store.read(2), [300]);
  });

  test('a corrupt or empty row reads as no ghost, never a crash', () async {
    await putRaw(1, 'not json at all');
    expect(await store.read(1), isNull);

    await putRaw(1, '{"nope": true}');
    expect(await store.read(1), isNull);

    await putRaw(1, '[]');
    expect(await store.read(1), isNull);
  });
}
