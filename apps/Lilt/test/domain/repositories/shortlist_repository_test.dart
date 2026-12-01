import 'dart:async';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lilt/domain/models/name.dart';
import 'package:lilt/domain/models/shortlist_entry.dart';
import 'package:lilt/services/database/database.dart';
import 'package:lilt/domain/repositories/names_repository.dart';
import 'package:lilt/domain/repositories/shortlist_repository.dart';

void main() {
  late AppDatabase db;
  late NamesRepository namesRepo;
  late ShortlistRepository repo;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    namesRepo = NamesRepository(
      db.namesDao,
      initialCatalog: const [
        Name(id: 'eliot-m', display: 'Eliot', gender: NameGender.male),
        Name(id: 'clara-f', display: 'Clara', gender: NameGender.female),
      ],
    );
    repo = ShortlistRepository(db.shortlistDao, namesRepo);
  });

  tearDown(() => db.close());

  test('add + getAll returns entries with hydrated Name from bundled catalog',
      () async {
    await repo.add('eliot-m');
    final entries = await repo.getAll();
    expect(entries.length, 1);
    expect(entries.first.name.display, 'Eliot');
    expect(entries.first.note, isNull);
  });

  test('resolves custom names and retired catalog IDs gracefully', () async {
    await namesRepo.addCustomName(const Name(
      id: 'zephyr-m',
      display: 'Zephyr',
      gender: NameGender.male,
      isCustom: true,
    ));
    await repo.add('zephyr-m', note: 'Custom pick');
    await repo.add('old-retired-f', note: 'Still saved');

    final entries = await repo.getAll();
    final byId = {for (final e in entries) e.name.id: e};
    expect(byId['zephyr-m']!.name.display, 'Zephyr');
    expect(byId['zephyr-m']!.name.isCustom, isTrue);
    expect(byId['old-retired-f']!.name.display, 'Old-Retired');
    expect(byId['old-retired-f']!.name.gender, NameGender.female);
    expect(byId['old-retired-f']!.note, 'Still saved');
  });

  test('watchAll emits updates automatically on add and remove', () async {
    final added = Completer<List<ShortlistEntry>>();
    final removed = Completer<void>();
    var seenAdd = false;
    final sub = repo.watchAll().listen((list) {
      if (list.length == 1 && !added.isCompleted) {
        seenAdd = true;
        added.complete(list);
      } else if (seenAdd && list.isEmpty && !removed.isCompleted) {
        removed.complete();
      }
    });
    addTearDown(sub.cancel);

    await repo.add('eliot-m');
    final first = await added.future.timeout(const Duration(seconds: 2));
    expect(first.single.name.display, 'Eliot');

    await repo.remove(first.single.id);
    await removed.future.timeout(const Duration(seconds: 2));
  });

  test('isInShortlist false when absent', () async {
    expect(await repo.isInShortlist('eliot-m'), isFalse);
  });

  test('isInShortlist true after add', () async {
    await repo.add('eliot-m');
    expect(await repo.isInShortlist('eliot-m'), isTrue);
  });

  test('add is idempotent: a repeated add does not create a duplicate',
      () async {
    await repo.add('eliot-m');
    await repo.add('eliot-m');
    expect((await repo.getAll()).length, 1,
        reason: 'adding an already-shortlisted name must not duplicate it');
  });

  test('updateNote persists note', () async {
    await repo.add('eliot-m');
    final id = (await repo.getAll()).first.id;
    await repo.updateNote(id, 'Top pick');
    expect((await repo.getAll()).first.note, 'Top pick');
  });

  test('remove deletes entry', () async {
    await repo.add('eliot-m');
    final id = (await repo.getAll()).first.id;
    await repo.remove(id);
    expect(await repo.getAll(), isEmpty);
  });
}
