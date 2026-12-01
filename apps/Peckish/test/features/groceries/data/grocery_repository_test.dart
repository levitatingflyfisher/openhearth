import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peckish/core/storage/app_database.dart';
import 'package:peckish/features/groceries/data/grocery_repository.dart';
import 'package:peckish/features/groceries/domain/grocery_item.dart';
import 'package:peckish/features/plan/data/plan_repository.dart';
import 'package:peckish/features/plan/domain/plan_entry.dart';
import 'package:peckish/features/recipes/data/recipe_repository.dart';
import 'package:peckish/features/recipes/domain/recipe.dart';
import 'package:peckish/features/sync/data/sync_engine.dart';

void main() {
  late AppDatabase db;
  late GroceryRepository repo;
  late PlanRepository plan;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = GroceryRepository(db, idGenerator: _counterIds());
    plan = PlanRepository(db);
    final recipes = RecipeRepository(db);
    await recipes.create(Recipe(
      id: 'r-tacos',
      title: 'Tacos',
      servings: 4,
      createdAt: DateTime(2026, 7, 25),
      ingredients: const [
        RecipeIngredient(id: 'i-1', text: '1 lb ground beef'),
        RecipeIngredient(id: 'i-2', text: '1 onion'),
        RecipeIngredient(id: 'i-3', text: '8 corn tortillas'),
      ],
    ));
    await recipes.create(Recipe(
      id: 'r-soup',
      title: 'Soup',
      servings: 6,
      createdAt: DateTime(2026, 7, 25),
      ingredients: const [
        RecipeIngredient(id: 'i-4', text: '1 onion'),
        RecipeIngredient(id: 'i-5', text: '2 cups milk'),
      ],
    ));
    await plan.upsert(const PlanEntry(
        id: 'p-1',
        day: '2026-07-27',
        slot: PlanSlot.dinner,
        kind: PlanKind.recipe,
        refId: 'r-tacos'));
    await plan.upsert(const PlanEntry(
        id: 'p-2',
        day: '2026-07-28',
        slot: PlanSlot.dinner,
        kind: PlanKind.recipe,
        refId: 'r-soup'));
  });

  tearDown(() => db.close());

  test('regenerate pulls every planned recipe line, aggregating duplicates',
      () async {
    await repo.regenerateFromPlan(['2026-07-27', '2026-07-28']);
    final items = await repo.getAll();
    final names = items.map((i) => i.name).toList();
    expect(names, contains('1 lb ground beef'));
    expect(names, contains('2 cups milk'));
    // "1 onion" appears in both recipes → one line, counted
    expect(names.where((n) => n.contains('onion')), hasLength(1));
    expect(names.singleWhere((n) => n.contains('onion')), '2× 1 onion');
  });

  test('lines are aisle-classified', () async {
    await repo.regenerateFromPlan(['2026-07-27', '2026-07-28']);
    final items = await repo.getAll();
    GroceryAisle aisleOf(String needle) =>
        items.firstWhere((i) => i.name.contains(needle)).aisle;
    expect(aisleOf('beef'), GroceryAisle.meat);
    expect(aisleOf('onion'), GroceryAisle.produce);
    expect(aisleOf('milk'), GroceryAisle.dairy);
    expect(aisleOf('tortillas'), GroceryAisle.bakery);
  });

  test('manual items survive regeneration', () async {
    await repo.addManual('Birthday candles');
    await repo.regenerateFromPlan(['2026-07-27']);
    final names = (await repo.getAll()).map((i) => i.name);
    expect(names, contains('Birthday candles'));
  });

  test('checked items survive regen and are not re-added as duplicates',
      () async {
    await repo.regenerateFromPlan(['2026-07-27']);
    final onion =
        (await repo.getAll()).firstWhere((i) => i.name.contains('onion'));
    await repo.setChecked(onion.id, checked: true);
    await repo.regenerateFromPlan(['2026-07-27']);
    final onions = (await repo.getAll())
        .where((i) => i.name.toLowerCase().contains('onion'));
    expect(onions, hasLength(1));
    expect(onions.single.checked, isTrue);
  });

  test('unchecked generated items are replaced on regen (plan changed)',
      () async {
    await repo.regenerateFromPlan(['2026-07-27', '2026-07-28']);
    expect((await repo.getAll()).map((i) => i.name), contains('2 cups milk'));
    // soup drops off the plan
    await plan.remove('p-2');
    await repo.regenerateFromPlan(['2026-07-27', '2026-07-28']);
    final names = (await repo.getAll()).map((i) => i.name).toList();
    expect(names, isNot(contains('2 cups milk')));
    expect(names.singleWhere((n) => n.contains('onion')), '1 onion');
  });

  test('check, uncheck, clearChecked', () async {
    await repo.addManual('Milk');
    await repo.addManual('Eggs');
    final items = await repo.getAll();
    await repo.setChecked(items.first.id, checked: true);
    await repo.clearChecked();
    final remaining = await repo.getAll();
    expect(remaining, hasLength(1));
    expect(remaining.single.checked, isFalse);
  });

  test('clearChecked reports what it took, and restore puts exactly that back',
      () async {
    // The Undo for "Clear checked" (lens audit humane-05): it restores the
    // rows it cleared, and only those.
    await repo.addManual('Milk');
    await repo.addManual('Eggs');
    await repo.addManual('Bread');
    final items = await repo.getAll();
    final milk = items.singleWhere((i) => i.name == 'Milk');
    final eggs = items.singleWhere((i) => i.name == 'Eggs');
    await repo.setChecked(milk.id, checked: true);
    await repo.setChecked(eggs.id, checked: true);

    final cleared = await repo.clearChecked();
    expect(cleared.toSet(), {milk.id, eggs.id});
    expect((await repo.getAll()).map((i) => i.name), ['Bread']);

    await repo.restore(cleared);
    final back = await repo.getAll();
    expect(back.map((i) => i.name).toSet(), {'Milk', 'Eggs', 'Bread'});
    expect(back.where((i) => i.checked).map((i) => i.name).toSet(),
        {'Milk', 'Eggs'},
        reason: 'they come back as they were: checked');
  });

  test('a restored row is stamped newer than its tombstone', () async {
    // Household sync is last-write-wins on the HLC: a restore that kept
    // the tombstone's stamp would lose to the deletion on the other phone.
    await repo.addManual('Milk');
    final id = (await repo.getAll()).single.id;
    await repo.remove(id);
    final tomb = await (db.select(db.groceryItems)
          ..where((g) => g.id.equals(id)))
        .getSingle();
    await repo.restore([id]);
    final row = await (db.select(db.groceryItems)
          ..where((g) => g.id.equals(id)))
        .getSingle();
    expect(row.isDeleted, isFalse);
    expect(row.hlc!.compareTo(tomb.hlc!), greaterThan(0));
  });

  group('PK-3: plan derivation separated from shopping-trip state', () {
    test('dismissing a derived item stays dismissed across regenerations in '
        'the same week, and reappears in a fresh week cycle', () async {
      await repo.regenerateFromPlan(['2026-07-27']);
      final onion =
          (await repo.getAll()).firstWhere((i) => i.name.contains('onion'));
      await repo.remove(onion.id);
      expect((await repo.getAll()).any((i) => i.name.contains('onion')),
          isFalse);

      // Re-running regenerate for the same week must NOT resurrect it.
      await repo.regenerateFromPlan(['2026-07-27', '2026-07-28']);
      expect((await repo.getAll()).any((i) => i.name.contains('onion')),
          isFalse,
          reason: 'a dismissed item must stay dismissed for the current week');

      // Undo restores it immediately.
      await repo.restore([onion.id]);
      expect((await repo.getAll()).any((i) => i.name.contains('onion')),
          isTrue);

      // Dismiss again, then plan Tacos for the NEXT week (2026-08-03):
      // a fresh week cycle produces a fresh onion for the new trip.
      await repo.remove(onion.id);
      await plan.upsert(const PlanEntry(
        id: 'p-next-week',
        day: '2026-08-03',
        slot: PlanSlot.dinner,
        kind: PlanKind.recipe,
        refId: 'r-tacos',
      ));
      await repo.regenerateFromPlan(['2026-08-03']);
      expect((await repo.getAll()).any((i) => i.name.contains('onion')),
          isTrue,
          reason: 'next week starts a fresh shopping-trip cycle');
    });

    test('clearChecked on a derived item stays cleared across same-week '
        'regeneration and restores checked on Undo', () async {
      await repo.regenerateFromPlan(['2026-07-27']);
      final onion =
          (await repo.getAll()).firstWhere((i) => i.name.contains('onion'));
      await repo.setChecked(onion.id, checked: true);
      final cleared = await repo.clearChecked();
      expect(cleared, [onion.id]);
      expect((await repo.getAll()).any((i) => i.name.contains('onion')),
          isFalse);

      await repo.regenerateFromPlan(['2026-07-27']);
      expect((await repo.getAll()).any((i) => i.name.contains('onion')),
          isFalse);

      await repo.restore(cleared);
      final restored =
          (await repo.getAll()).firstWhere((i) => i.name.contains('onion'));
      expect(restored.checked, isTrue);
    });

    test('unchanged regeneration produces zero HLC churn', () async {
      await repo.regenerateFromPlan(['2026-07-27']);
      final before = {
        for (final r in await db.select(db.groceryItems).get()) r.id: r.hlc,
      };
      await repo.regenerateFromPlan(['2026-07-27']);
      final after = {
        for (final r in await db.select(db.groceryItems).get()) r.id: r.hlc,
      };
      expect(after, before);
    });

    test(
        'LAN sync: partner A checks off or dismisses a derived item while '
        'partner B regenerates before syncing -> A shopping state wins on both',
        () async {
      final partnerB = AppDatabase(NativeDatabase.memory());
      addTearDown(partnerB.close);
      final repoB = GroceryRepository(partnerB);

      // Sync recipes + plan to Partner B (B has not even generated groceries
      // yet, which is the hardest case where B's first regen has a newer HLC
      // than A's check-off and dismissal).
      await SyncEngine(partnerB).apply(await SyncEngine(db).buildChangeset());

      // Partner A generates the list, checks off onion, and dismisses beef.
      await repo.regenerateFromPlan(['2026-07-27']);
      final itemsA = await repo.getAll();
      final onionA = itemsA.firstWhere((i) => i.name.contains('onion'));
      final beefA = itemsA.firstWhere((i) => i.name.contains('beef'));
      await repo.setChecked(onionA.id, checked: true);
      await repo.remove(beefA.id);

      // Later (strictly newer HLC), Partner B taps Regenerate for the same
      // week (and even includes 2026-07-28, changing onion count to 2x!).
      await repoB.regenerateFromPlan(['2026-07-27', '2026-07-28']);

      // Bidirectional LAN sync between A and B.
      await SyncEngine(partnerB).apply(await SyncEngine(db).buildChangeset());
      await SyncEngine(db).apply(await SyncEngine(partnerB).buildChangeset());

      final finalA = await repo.getAll();
      final finalB = await repoB.getAll();

      // Onion MUST stay checked on BOTH devices.
      final finalOnionA = finalA.firstWhere((i) => i.name.contains('onion'));
      final finalOnionB = finalB.firstWhere((i) => i.name.contains('onion'));
      expect(finalOnionA.checked, isTrue);
      expect(finalOnionB.checked, isTrue);

      // Beef MUST stay dismissed on BOTH devices.
      expect(finalA.any((i) => i.name.contains('beef')), isFalse);
      expect(finalB.any((i) => i.name.contains('beef')), isFalse);
    });
  });
}

/// Deterministic ids for tests.
String Function() _counterIds() {
  var n = 0;
  return () => 'g-${n++}';
}
