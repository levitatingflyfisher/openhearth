import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peckish/core/storage/app_database.dart';
import 'package:peckish/features/diary/data/diary_repository.dart';
import 'package:peckish/features/diary/data/saved_meal_repository.dart';
import 'package:peckish/features/diary/domain/diary_entry.dart';
import 'package:peckish/features/diary/domain/saved_meal.dart';
import 'package:peckish/features/food/data/custom_food_repository.dart';
import 'package:peckish/features/food/domain/custom_food.dart';
import 'package:peckish/features/food/domain/macro_set.dart';
import 'package:peckish/features/groceries/data/grocery_repository.dart';
import 'package:peckish/features/plan/data/plan_repository.dart';
import 'package:peckish/features/plan/domain/plan_entry.dart';
import 'package:peckish/features/recipes/data/recipe_repository.dart';
import 'package:peckish/features/recipes/domain/recipe.dart';
import 'package:peckish/features/sync/data/sync_engine.dart';

// The merge laws, tested on two REAL databases:
//  * per-row LWW — a strictly newer stamp wins, a stale one never clobbers,
//  * tombstones travel and are never resurrected by a stale peer,
//  * children (recipe ingredients) travel with their parent as one unit,
//  * a payload from a NEWER app version is refused before any write,
//  * the diary and targets never enter a changeset — the kitchen is
//    shared, the plate is yours.
void main() {
  late AppDatabase a;
  late AppDatabase b;

  setUp(() {
    a = AppDatabase(NativeDatabase.memory());
    b = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    await a.close();
    await b.close();
  });

  CustomFood food(String id, String name) => CustomFood(
        id: id,
        name: name,
        servingLabel: '1 serving',
        perServing: const MacroSet(kcal: 100),
        createdAt: DateTime(2026),
      );

  test('a full exchange converges two fresh devices', () async {
    await CustomFoodRepository(a).create(food('cf-a', 'From A'));
    await CustomFoodRepository(b).create(food('cf-b', 'From B'));

    // Pull-then-push, like the client does.
    final fromA = await SyncEngine(a).buildChangeset();
    await SyncEngine(b).apply(fromA);
    final fromB = await SyncEngine(b).buildChangeset();
    await SyncEngine(a).apply(fromB);

    final namesA = (await CustomFoodRepository(a).getAll()).map((f) => f.name);
    final namesB = (await CustomFoodRepository(b).getAll()).map((f) => f.name);
    expect(namesA, containsAll(['From A', 'From B']));
    expect(namesB, containsAll(['From A', 'From B']));
  });

  test('LWW: the newer edit wins, the stale one never clobbers', () async {
    await CustomFoodRepository(a).create(food('cf-1', 'Original'));
    // B learns about it, then A renames (strictly later stamp).
    await SyncEngine(b).apply(await SyncEngine(a).buildChangeset());
    await CustomFoodRepository(a).update(food('cf-1', 'Renamed on A'));

    // Stale B → A: must not clobber A's newer name.
    await SyncEngine(a).apply(await SyncEngine(b).buildChangeset());
    expect((await CustomFoodRepository(a).byId('cf-1'))!.name, 'Renamed on A');

    // Newer A → B: must apply.
    await SyncEngine(b).apply(await SyncEngine(a).buildChangeset());
    expect((await CustomFoodRepository(b).byId('cf-1'))!.name, 'Renamed on A');
  });

  test('a tombstone travels, and a stale peer cannot resurrect it', () async {
    await CustomFoodRepository(a).create(food('cf-1', 'Doomed'));
    await SyncEngine(b).apply(await SyncEngine(a).buildChangeset());
    expect(await CustomFoodRepository(b).byId('cf-1'), isNotNull);

    // A deletes (newer stamp); the deletion reaches B.
    await CustomFoodRepository(a).delete('cf-1');
    await SyncEngine(b).apply(await SyncEngine(a).buildChangeset());
    expect(await CustomFoodRepository(b).byId('cf-1'), isNull,
        reason: 'the tombstone must travel');

    // B's stale live row must not resurrect the food on A.
    await SyncEngine(a).apply(await SyncEngine(b).buildChangeset());
    expect(await CustomFoodRepository(a).byId('cf-1'), isNull);
  });

  test('recipes travel with their ingredients as one unit', () async {
    await RecipeRepository(a).create(Recipe(
      id: 'r-1',
      title: 'Tacos',
      servings: 4,
      ingredients: const [
        RecipeIngredient(id: 'i-1', text: '1 onion'),
        RecipeIngredient(id: 'i-2', text: '500 g beef'),
      ],
      createdAt: DateTime(2026),
    ));
    await SyncEngine(b).apply(await SyncEngine(a).buildChangeset());

    final onB = await RecipeRepository(b).byId('r-1');
    expect(onB, isNotNull);
    expect(onB!.ingredients.map((i) => i.text), ['1 onion', '500 g beef']);

    // An edit that changes the ingredient list replaces it wholesale on
    // the peer too.
    await RecipeRepository(a).update(Recipe(
      id: 'r-1',
      title: 'Tacos',
      servings: 4,
      ingredients: const [RecipeIngredient(id: 'i-3', text: '2 onions')],
      createdAt: DateTime(2026),
    ));
    await SyncEngine(b).apply(await SyncEngine(a).buildChangeset());
    expect(
        (await RecipeRepository(b).byId('r-1'))!.ingredients.map((i) => i.text),
        ['2 onions']);
  });

  test('the plate is yours: no diary, no targets in the payload', () async {
    await DiaryRepository(a).log(DiaryEntry(
      id: 'e-1',
      day: '2026-07-26',
      at: DateTime(2026, 7, 26, 12),
      food: const FoodRef.quick(),
      label: 'Private lunch',
      qty: 1,
      unitLabel: 'serving',
      grams: null,
      macros: const MacroSet(kcal: 500),
      source: EntrySource.manual,
      createdAt: DateTime(2026, 7, 26, 12),
    ));

    final changeset = await SyncEngine(a).buildChangeset();
    final json = changeset.toJsonString();
    expect(json, isNot(contains('Private lunch')),
        reason: 'the label lands in diary AND food_usages — neither syncs');
    expect(json, isNot(contains('diary')));
    expect(json, isNot(contains('targets')));
    expect(json, isNot(contains('sage')),
        reason: "matches 'usage'/'foodUsages' — the regulars stay local");
  });

  test('a payload from a newer app version is refused before any write',
      () async {
    await CustomFoodRepository(a).create(food('cf-1', 'Original'));
    final changeset = await SyncEngine(b).buildChangeset();
    final future = SyncChangeset(
      senderNodeId: changeset.senderNodeId,
      senderHlc: changeset.senderHlc,
      data: const {
        'customFoods': [
          {'id': 'cf-1', 'name': 'From the future', 'hlc': '9999'},
        ],
      },
      payloadSchemaVersion: SyncChangeset.currentPayloadSchemaVersion + 1,
    );

    final result = await SyncEngine(a).apply(future);
    expect(result.isSuccess, isFalse);
    expect(result.error, contains('newer'));
    expect((await CustomFoodRepository(a).byId('cf-1'))!.name, 'Original',
        reason: 'nothing may be written before the version gate');
  });

  group('PK-2: barcode and item-level child collection sync', () {
    test('CustomFoods.barcode syncs to peer and resolves via byBarcode',
        () async {
      await CustomFoodRepository(a).create(CustomFood(
        id: 'cf-scan',
        name: 'Tinned Black Beans',
        servingLabel: '1/2 cup',
        perServing: const MacroSet(kcal: 110, proteinG: 7),
        createdAt: DateTime.utc(2026, 7, 1),
        barcode: '0041331124454',
      ));

      await SyncEngine(b).apply(await SyncEngine(a).buildChangeset());

      final onB = await CustomFoodRepository(b).byBarcode('41331124454');
      expect(onB, isNotNull);
      expect(onB!.id, 'cf-scan');
      expect(onB.barcode, '41331124454');
    });

    test(
        'concurrent recipe title edit on A and ingredient addition/edit on B '
        'both survive bidirectional sync', () async {
      final base = Recipe(
        id: 'r-1',
        title: 'Tacos',
        servings: 4,
        instructions: 'Cook beef.',
        ingredients: const [
          RecipeIngredient(id: 'i-1', text: '1 onion'),
          RecipeIngredient(id: 'i-2', text: '500 g beef'),
        ],
        createdAt: DateTime.utc(2026, 7, 1),
      );
      await RecipeRepository(a).create(base);
      await SyncEngine(b).apply(await SyncEngine(a).buildChangeset());

      // Device B edits i-2 and adds i-3 (without changing parent title).
      await RecipeRepository(b).update(base.copyWith(
        ingredients: const [
          RecipeIngredient(id: 'i-1', text: '1 onion'),
          RecipeIngredient(id: 'i-2', text: '600 g beef'),
          RecipeIngredient(id: 'i-3', text: '2 limes'),
        ],
      ));

      // Device A concurrently renames the recipe and updates instructions
      // (without changing ingredients), stamped AFTER B's ingredient write.
      await RecipeRepository(a).update(base.copyWith(
        title: 'Friday Tacos',
        instructions: 'Cook beef with cumin.',
      ));

      // Bidirectional sync in either order must preserve BOTH A's title/notes
      // and B's ingredient edits/additions.
      await SyncEngine(b).apply(await SyncEngine(a).buildChangeset());
      await SyncEngine(a).apply(await SyncEngine(b).buildChangeset());

      final onA = (await RecipeRepository(a).byId('r-1'))!;
      final onB = (await RecipeRepository(b).byId('r-1'))!;
      expect(onA.title, 'Friday Tacos');
      expect(onB.title, 'Friday Tacos');
      expect(onA.instructions, 'Cook beef with cumin.');
      expect(onB.instructions, 'Cook beef with cumin.');
      expect(onA.ingredients.map((i) => i.text).toList(),
          ['1 onion', '600 g beef', '2 limes']);
      expect(onB.ingredients.map((i) => i.text).toList(),
          ['1 onion', '600 g beef', '2 limes']);
    });

    test(
        'concurrent ingredient removal on A and addition on B both survive '
        'bidirectional sync', () async {
      final base = Recipe(
        id: 'r-2',
        title: 'Soup',
        servings: 4,
        ingredients: const [
          RecipeIngredient(id: 'i-1', text: '1 onion'),
          RecipeIngredient(id: 'i-2', text: '2 carrots'),
        ],
        createdAt: DateTime.utc(2026, 7, 1),
      );
      await RecipeRepository(a).create(base);
      await SyncEngine(b).apply(await SyncEngine(a).buildChangeset());

      // A removes i-1.
      await RecipeRepository(a).update(base.copyWith(
        ingredients: const [RecipeIngredient(id: 'i-2', text: '2 carrots')],
      ));
      // B adds i-3.
      await RecipeRepository(b).update(base.copyWith(
        ingredients: const [
          RecipeIngredient(id: 'i-1', text: '1 onion'),
          RecipeIngredient(id: 'i-2', text: '2 carrots'),
          RecipeIngredient(id: 'i-3', text: '3 stalks celery'),
        ],
      ));

      await SyncEngine(b).apply(await SyncEngine(a).buildChangeset());
      await SyncEngine(a).apply(await SyncEngine(b).buildChangeset());

      final onA = (await RecipeRepository(a).byId('r-2'))!;
      final onB = (await RecipeRepository(b).byId('r-2'))!;
      expect(onA.ingredients.map((i) => i.id).toSet(), {'i-2', 'i-3'});
      expect(onB.ingredients.map((i) => i.id).toSet(), {'i-2', 'i-3'});
    });

    test(
        'concurrent saved meal rename on A and item edit on B both survive '
        'bidirectional sync', () async {
      final meal = SavedMeal(
        id: 'm-1',
        name: 'Quick Breakfast',
        position: 0,
        createdAt: DateTime.utc(2026, 7, 1),
        items: const [
          SavedMealItem(
            id: 'mi-1',
            food: FoodRef.quick(),
            label: 'Oats',
            qty: 1,
            unitLabel: 'bowl',
            grams: null,
            macros: MacroSet(kcal: 200),
          ),
        ],
      );
      await SavedMealRepository(a).create(meal);
      await SyncEngine(b).apply(await SyncEngine(a).buildChangeset());

      // B adds an item while A renames the meal.
      await SavedMealRepository(b).replaceItems('m-1', const [
        SavedMealItem(
          id: 'mi-1',
          food: FoodRef.quick(),
          label: 'Oats',
          qty: 1,
          unitLabel: 'bowl',
          grams: null,
          macros: MacroSet(kcal: 200),
        ),
        SavedMealItem(
          id: 'mi-2',
          food: FoodRef.quick(),
          label: 'Banana',
          qty: 1,
          unitLabel: 'medium',
          grams: null,
          macros: MacroSet(kcal: 105),
        ),
      ]);
      await SavedMealRepository(a).rename('m-1', 'Weekday Breakfast');

      await SyncEngine(b).apply(await SyncEngine(a).buildChangeset());
      await SyncEngine(a).apply(await SyncEngine(b).buildChangeset());

      final onA = (await SavedMealRepository(a).getAll()).single;
      final onB = (await SavedMealRepository(b).getAll()).single;
      expect(onA.name, 'Weekday Breakfast');
      expect(onB.name, 'Weekday Breakfast');
      expect(onA.items.map((i) => i.label).toList(), ['Oats', 'Banana']);
      expect(onB.items.map((i) => i.label).toList(), ['Oats', 'Banana']);
    });
  });

  group('PK-4: bounded tombstone compaction', () {
    test(
        'prunes expired tombstones in FK order while preserving live rows, '
        'recent tombstones, unstamped tombstones, and referenced parents',
        () async {
      final now = DateTime.utc(2026, 8, 30, 12);
      const oldHlc = '2026-07-01T00:00:00.000Z-0001-node-a';
      const recentHlc = '2026-08-20T00:00:00.000Z-0001-node-a';

      // Expired tombstone vs recent tombstone vs live old row on custom_foods.
      await a.into(a.customFoods).insert(CustomFoodsCompanion(
            id: const Value('cf-old-tomb'),
            name: const Value('Old deleted'),
            servingLabel: const Value('1'),
            createdAt: Value(DateTime.utc(2026, 6, 1)),
            hlc: const Value(oldHlc),
            nodeId: const Value('node-a'),
            isDeleted: const Value(true),
          ));
      await a.into(a.customFoods).insert(CustomFoodsCompanion(
            id: const Value('cf-recent-tomb'),
            name: const Value('Recent deleted'),
            servingLabel: const Value('1'),
            createdAt: Value(DateTime.utc(2026, 8, 1)),
            hlc: const Value(recentHlc),
            nodeId: const Value('node-a'),
            isDeleted: const Value(true),
          ));
      await a.into(a.customFoods).insert(CustomFoodsCompanion(
            id: const Value('cf-live-old'),
            name: const Value('Live old'),
            servingLabel: const Value('1'),
            createdAt: Value(DateTime.utc(2026, 6, 1)),
            hlc: const Value(oldHlc),
            nodeId: const Value('node-a'),
            isDeleted: const Value(false),
          ));
      await a.into(a.customFoods).insert(CustomFoodsCompanion(
            id: const Value('cf-unstamped-tomb'),
            name: const Value('Unstamped deleted'),
            servingLabel: const Value('1'),
            createdAt: Value(DateTime.utc(2026, 6, 1)),
            hlc: const Value(null),
            nodeId: const Value(null),
            isDeleted: const Value(true),
          ));

      // Recipe whose parent AND child are both expired tombstones -> both prune.
      await a.into(a.recipes).insert(RecipesCompanion(
            id: const Value('r-expired'),
            title: const Value('Old Recipe'),
            createdAt: Value(DateTime.utc(2026, 6, 1)),
            hlc: const Value(oldHlc),
            nodeId: const Value('node-a'),
            isDeleted: const Value(true),
          ));
      await a.into(a.recipeIngredients).insert(RecipeIngredientsCompanion(
            id: const Value('ri-expired'),
            recipeId: const Value('r-expired'),
            position: const Value(0),
            line: const Value('1 onion'),
            hlc: const Value(oldHlc),
            nodeId: const Value('node-a'),
            isDeleted: const Value(true),
          ));

      // Recipe whose parent is expired tombstone, but child is recent tombstone
      // -> child survives AND parent is protected from FK violation.
      await a.into(a.recipes).insert(RecipesCompanion(
            id: const Value('r-protected'),
            title: const Value('Protected Recipe'),
            createdAt: Value(DateTime.utc(2026, 6, 1)),
            hlc: const Value(oldHlc),
            nodeId: const Value('node-a'),
            isDeleted: const Value(true),
          ));
      await a.into(a.recipeIngredients).insert(RecipeIngredientsCompanion(
            id: const Value('ri-recent'),
            recipeId: const Value('r-protected'),
            position: const Value(0),
            line: const Value('2 cloves garlic'),
            hlc: const Value(recentHlc),
            nodeId: const Value('node-a'),
            isDeleted: const Value(true),
          ));

      // Expired plan and grocery tombstones.
      await PlanRepository(a).upsert(const PlanEntry(
        id: 'p-old',
        day: '2026-07-01',
        slot: PlanSlot.dinner,
        kind: PlanKind.note,
        note: 'Old plan',
      ));
      await (a.update(a.planEntries)..where((p) => p.id.equals('p-old'))).write(
        const PlanEntriesCompanion(
          isDeleted: Value(true),
          hlc: Value(oldHlc),
        ),
      );
      await GroceryRepository(a).addManual('Old grocery');
      final gId = (await GroceryRepository(a).getAll()).single.id;
      await (a.update(a.groceryItems)..where((g) => g.id.equals(gId))).write(
        const GroceryItemsCompanion(
          isDeleted: Value(true),
          hlc: Value(oldHlc),
        ),
      );

      final result = await SyncEngine(a).compactTombstones(
        now: now,
        retention: const Duration(days: 30),
      );

      expect(result.prunedByTable['custom_foods'], 1);
      expect(result.prunedByTable['recipe_ingredients'], 1);
      expect(result.prunedByTable['recipes'], 1);
      expect(result.prunedByTable['plan_entries'], 1);
      expect(result.prunedByTable['grocery_items'], 1);
      expect(result.totalPruned, 5);

      final remainingFoods =
          (await a.select(a.customFoods).get()).map((r) => r.id).toSet();
      expect(remainingFoods,
          {'cf-recent-tomb', 'cf-live-old', 'cf-unstamped-tomb'});

      final remainingRecipes =
          (await a.select(a.recipes).get()).map((r) => r.id).toSet();
      expect(remainingRecipes, {'r-protected'});
      final remainingIngs =
          (await a.select(a.recipeIngredients).get()).map((r) => r.id).toSet();
      expect(remainingIngs, {'ri-recent'});
    });

    test('respects maxRows batch cap', () async {
      const oldHlc = '2026-07-01T00:00:00.000Z-0001-node-a';
      for (var i = 0; i < 5; i++) {
        await a.into(a.customFoods).insert(CustomFoodsCompanion(
              id: Value('cf-$i'),
              name: Value('Old $i'),
              servingLabel: const Value('1'),
              createdAt: Value(DateTime.utc(2026, 6, 1)),
              hlc: const Value(oldHlc),
              nodeId: const Value('node-a'),
              isDeleted: const Value(true),
            ));
      }

      final first = await SyncEngine(a).compactTombstones(
        now: DateTime.utc(2026, 8, 30),
        retention: const Duration(days: 30),
        maxRows: 2,
      );
      expect(first.totalPruned, 2);
      expect((await a.select(a.customFoods).get()).length, 3);

      final second = await SyncEngine(a).compactTombstones(
        now: DateTime.utc(2026, 8, 30),
        retention: const Duration(days: 30),
        maxRows: 10,
      );
      expect(second.totalPruned, 3);
      expect(await a.select(a.customFoods).get(), isEmpty);
    });
  });
}
