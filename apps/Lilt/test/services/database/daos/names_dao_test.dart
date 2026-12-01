import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lilt/services/database/database.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() => db.close());

  test('countCustomNames returns 0 on empty database', () async {
    expect(await db.namesDao.countCustomNames(), 0);
  });

  test('insertCustomName persists and getAllCustomNames returns it', () async {
    await db.namesDao.insertCustomName(CustomNamesCompanion.insert(
      id: 'zephyr-m',
      display: 'Zephyr',
      gender: 'm',
      variants: '[]',
    ));
    expect(await db.namesDao.countCustomNames(), 1);
    final all = await db.namesDao.getAllCustomNames();
    expect(all.single.id, 'zephyr-m');
    expect(all.single.display, 'Zephyr');
  });

  test('getCustomNamesByGender returns only matching gender', () async {
    await db.namesDao.insertCustomName(CustomNamesCompanion.insert(
      id: 'zephyr-m',
      display: 'Zephyr',
      gender: 'm',
      variants: '[]',
    ));
    await db.namesDao.insertCustomName(CustomNamesCompanion.insert(
      id: 'cressida-f',
      display: 'Cressida',
      gender: 'f',
      variants: '[]',
    ));
    final males = await db.namesDao.getCustomNamesByGender('m');
    expect(males.length, 1);
    expect(males.first.id, 'zephyr-m');
  });

  test('getCustomNamesByIds returns only requested IDs', () async {
    await db.namesDao.insertCustomName(CustomNamesCompanion.insert(
      id: 'zephyr-m',
      display: 'Zephyr',
      gender: 'm',
      variants: '[]',
    ));
    await db.namesDao.insertCustomName(CustomNamesCompanion.insert(
      id: 'cressida-f',
      display: 'Cressida',
      gender: 'f',
      variants: '[]',
    ));
    await db.namesDao.insertCustomName(CustomNamesCompanion.insert(
      id: 'orion-m',
      display: 'Orion',
      gender: 'm',
      variants: '[]',
    ));
    final result =
        await db.namesDao.getCustomNamesByIds(['zephyr-m', 'orion-m']);
    expect(result.map((r) => r.id).toSet(), {'zephyr-m', 'orion-m'});
  });
}
