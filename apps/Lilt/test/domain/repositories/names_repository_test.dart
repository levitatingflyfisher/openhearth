import 'dart:convert';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lilt/services/database/database.dart';
import 'package:lilt/domain/models/name.dart';
import 'package:lilt/domain/repositories/names_repository.dart';

String _catalogJson(List<Map<String, dynamic>> names) =>
    jsonEncode({'version': 1, 'names': names});

final _sampleCatalog = _catalogJson([
  {
    'id': 'eliot-m',
    'display': 'Eliot',
    'gender': 'm',
    'variants': ['Elliott'],
  },
  {'id': 'james-m', 'display': 'James', 'gender': 'm', 'variants': <String>[]},
  {'id': 'clara-f', 'display': 'Clara', 'gender': 'f', 'variants': <String>[]},
  {'id': 'sage-n', 'display': 'Sage', 'gender': 'n', 'variants': <String>[]},
]);

void main() {
  late AppDatabase db;
  late NamesRepository repo;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = NamesRepository(
      db.namesDao,
      loadAsset: () async => _sampleCatalog,
    );
  });

  tearDown(() => db.close());

  test('isLoaded returns false before ensureLoaded and true after', () async {
    expect(await repo.isLoaded(), isFalse);
    await repo.ensureLoaded();
    expect(await repo.isLoaded(), isTrue);
  });

  test('getAll returns all bundled names without writing them to SQLite',
      () async {
    await repo.ensureLoaded();
    final names = await repo.getAll();
    expect(names.length, 4);
    expect(await db.namesDao.countCustomNames(), 0,
        reason: 'bundled names live read-only in memory, never in CustomNames');
  });

  test('getForFilter(male) returns only male names', () async {
    await repo.ensureLoaded();
    final names = await repo.getForFilter(gender: NameGender.male);
    expect(names.every((n) => n.gender == NameGender.male), isTrue);
    expect(names.length, 2);
  });

  test('getForFilter(null) returns all', () async {
    await repo.ensureLoaded();
    final names = await repo.getForFilter();
    expect(names.length, 4);
  });

  test('getByIds returns only requested names from catalog and custom table',
      () async {
    await repo.ensureLoaded();
    await repo.addCustomName(const Name(
      id: 'zephyr-m',
      display: 'Zephyr',
      gender: NameGender.male,
      isCustom: true,
    ));
    final names = await repo.getByIds(['eliot-m', 'zephyr-m']);
    expect(names.map((n) => n.id).toSet(), {'eliot-m', 'zephyr-m'});
  });

  test('variants are decoded from bundled catalog JSON', () async {
    await repo.ensureLoaded();
    final names = await repo.getByIds(['eliot-m']);
    expect(names.first.variants, ['Elliott']);
  });

  test('addCustomName persists in CustomNames and merges with bundled catalog',
      () async {
    await repo.ensureLoaded();
    await repo.addCustomName(const Name(
      id: 'zephyr-m',
      display: 'Zephyr',
      gender: NameGender.male,
      isCustom: true,
    ));
    final names = await repo.getAll();
    expect(names.length, 5);
    expect(names.any((n) => n.id == 'zephyr-m' && n.isCustom), isTrue);
  });

  test(
      'fresh-install custom names restored before ensureLoaded never suppress '
      'loading the bundled catalog', () async {
    // Simulate backup restore inserting custom names before startup catalog load.
    await db.namesDao.insertCustomName(CustomNamesCompanion.insert(
      id: 'zephyr-m',
      display: 'Zephyr',
      gender: 'm',
      variants: '[]',
    ));

    expect(await repo.isLoaded(), isFalse);
    await repo.ensureLoaded();
    expect(await repo.isLoaded(), isTrue);

    final all = await repo.getAll();
    expect(
      all.map((n) => n.id).toSet(),
      {'eliot-m', 'james-m', 'clara-f', 'sage-n', 'zephyr-m'},
    );
  });

  test('updated bundled catalog asset propagates automatically on next startup',
      () async {
    await repo.ensureLoaded();
    expect((await repo.getByIds(['aurora-f'])), isEmpty);

    // Next app launch ships an updated assets/data/names.json against the same DB.
    final updatedCatalog = _catalogJson([
      {'id': 'eliot-m', 'display': 'Eliot', 'gender': 'm', 'variants': <String>[]},
      {'id': 'aurora-f', 'display': 'Aurora', 'gender': 'f', 'variants': <String>[]},
    ]);
    final nextLaunchRepo = NamesRepository(
      db.namesDao,
      loadAsset: () async => updatedCatalog,
    );
    await nextLaunchRepo.ensureLoaded();
    final all = await nextLaunchRepo.getAll();
    expect(all.map((n) => n.id).toSet(), {'eliot-m', 'aurora-f'});
  });

  test('Name.fallbackFromId synthesizes readable display and gender for retired IDs',
      () {
    final hyphenated = Name.fallbackFromId('mary-kate-f');
    expect(hyphenated.display, 'Mary-Kate');
    expect(hyphenated.gender, NameGender.female);

    final male = Name.fallbackFromId('eliot-m');
    expect(male.display, 'Eliot');
    expect(male.gender, NameGender.male);

    final plain = Name.fallbackFromId('legacyname');
    expect(plain.display, 'Legacyname');
    expect(plain.gender, NameGender.neutral);
  });
}
