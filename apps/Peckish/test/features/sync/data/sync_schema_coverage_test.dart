import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peckish/core/storage/app_database.dart';
import 'package:peckish/features/sync/data/sync_engine.dart';

// PK-2 exhaustive Drift schema-coverage guard:
// 1. Every table declared in AppDatabase must be explicitly classified as
//    either household-synced or local-only/reference so new tables cannot be
//    forgotten silently.
// 2. For every synced table, every Drift column descriptor (`table.$columns`)
//    is populated with a non-null, non-default value, serialized through
//    SyncEngine.buildChangeset -> JSON -> SyncEngine.apply into a fresh
//    database, and verified column-by-column directly against raw SQLite rows.
//    Adding a column to any synced table without wiring it into SyncEngine
//    immediately fails this test.
void main() {
  const syncedTableNames = {
    'custom_foods',
    'saved_meals',
    'saved_meal_items',
    'recipes',
    'recipe_ingredients',
    'plan_entries',
    'grocery_items',
  };

  const localOnlyOrReferenceTableNames = {
    'user_prefs',
    'usda_foods',
    'usda_portions',
    'diary_entries',
    'food_usages',
    'targets',
  };

  test('every Drift table in AppDatabase is explicitly classified for sync',
      () {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final actualTables = {for (final t in db.allTables) t.actualTableName};
    final classified = {
      ...syncedTableNames,
      ...localOnlyOrReferenceTableNames,
    };

    expect(
      syncedTableNames.intersection(localOnlyOrReferenceTableNames),
      isEmpty,
    );
    expect(
      actualTables,
      classified,
      reason: 'Every Drift table must be explicitly wired into SyncEngine or '
          'declared local-only/reference.',
    );
  });

  test(
      'every Drift column on every synced table round-trips losslessly through '
      'SyncEngine buildChangeset and apply', () async {
    final source = AppDatabase(NativeDatabase.memory());
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    addTearDown(target.close);

    final stamp = '2026-07-25T12:00:00.000Z-0001-node-a';
    final tripStamp = '2026-07-25T12:05:00.000Z-0002-node-a';
    final createdAt = DateTime.utc(2026, 7, 25, 10, 30);
    final lastUsedAt = DateTime.utc(2026, 7, 25, 11, 45);

    // Seed EVERY column of EVERY synced table with non-null, non-default values
    // so a missing column in SyncEngine can never pass via null == null.
    await source.into(source.customFoods).insert(CustomFoodsCompanion(
          id: const Value('cf-cov'),
          name: const Value('Scanned Oat Milk'),
          servingLabel: const Value('240 ml'),
          kcal: const Value(120.5),
          proteinG: const Value(3.5),
          carbG: const Value(16.2),
          fatG: const Value(5.1),
          createdAt: Value(createdAt),
          archived: const Value(true),
          barcode: const Value('190646630016'),
          hlc: Value(stamp),
          nodeId: const Value('node-a'),
          isDeleted: const Value(true),
        ));

    await source.into(source.savedMeals).insert(SavedMealsCompanion(
          id: const Value('m-cov'),
          name: const Value('Morning Bowl'),
          position: const Value(3),
          createdAt: Value(createdAt),
          lastUsedAt: Value(lastUsedAt),
          archived: const Value(true),
          hlc: Value(stamp),
          nodeId: const Value('node-a'),
          isDeleted: const Value(true),
        ));

    await source.into(source.savedMealItems).insert(SavedMealItemsCompanion(
          id: const Value('mi-cov'),
          mealId: const Value('m-cov'),
          position: const Value(2),
          foodKind: const Value(FoodKindDb.custom),
          usdaFdcId: const Value(171077),
          customFoodId: const Value('cf-cov'),
          label: const Value('Oat Milk'),
          qty: const Value(1.5),
          unitLabel: const Value('cup'),
          grams: const Value(360.0),
          kcal: const Value(180.0),
          proteinG: const Value(5.2),
          carbG: const Value(24.3),
          fatG: const Value(7.6),
          hlc: Value(stamp),
          nodeId: const Value('node-a'),
          isDeleted: const Value(true),
        ));

    await source.into(source.recipes).insert(RecipesCompanion(
          id: const Value('r-cov'),
          title: const Value('Chili'),
          servings: const Value(6.0),
          sourceUrl: const Value('https://example.com/chili'),
          instructions: const Value('Simmer for 45 minutes.'),
          declaredKcal: const Value(410.0),
          declaredProteinG: const Value(31.0),
          declaredCarbG: const Value(35.0),
          declaredFatG: const Value(14.5),
          createdAt: Value(createdAt),
          archived: const Value(true),
          hlc: Value(stamp),
          nodeId: const Value('node-a'),
          isDeleted: const Value(true),
        ));

    await source
        .into(source.recipeIngredients)
        .insert(RecipeIngredientsCompanion(
          id: const Value('ri-cov'),
          recipeId: const Value('r-cov'),
          position: const Value(4),
          line: const Value('2 cans black beans'),
          foodKind: const Value(FoodKindDb.usda),
          usdaFdcId: const Value(173735),
          customFoodId: const Value('cf-cov'),
          grams: const Value(450.0),
          kcal: const Value(510.0),
          proteinG: const Value(33.0),
          carbG: const Value(92.0),
          fatG: const Value(2.5),
          hlc: Value(stamp),
          nodeId: const Value('node-a'),
          isDeleted: const Value(true),
        ));

    await source.into(source.planEntries).insert(PlanEntriesCompanion(
          id: const Value('p-cov'),
          day: const Value('2026-07-27'),
          slot: const Value(PlanSlotDb.dinner),
          kind: const Value(PlanKindDb.recipe),
          refId: const Value('r-cov'),
          note: const Value('Extra cilantro'),
          hlc: Value(stamp),
          nodeId: const Value('node-a'),
          isDeleted: const Value(true),
        ));

    await source.into(source.groceryItems).insert(GroceryItemsCompanion(
          id: const Value('g-cov'),
          name: const Value('2 cans black beans'),
          aisle: const Value(GroceryAisleDb.pantry),
          checked: const Value(true),
          dismissed: const Value(true),
          tripHlc: Value(tripStamp),
          tripNodeId: const Value('node-a'),
          manual: const Value(true),
          sourceRecipeId: const Value('r-cov'),
          createdAt: Value(createdAt),
          hlc: Value(stamp),
          nodeId: const Value('node-a'),
          isDeleted: const Value(true),
        ));

    // Round-trip through JSON string just like the real LAN wire.
    final changeset = await SyncEngine(source).buildChangeset();
    final decoded = SyncChangeset.fromJsonString(changeset.toJsonString());
    final merge = await SyncEngine(target).apply(decoded);
    expect(merge.isSuccess, isTrue, reason: merge.error);

    final syncedTables = [
      for (final t in source.allTables)
        if (syncedTableNames.contains(t.actualTableName)) t,
    ];
    expect(syncedTables.length, syncedTableNames.length);

    for (final table in syncedTables) {
      final tableName = table.actualTableName;
      final srcRow =
          await source.customSelect('SELECT * FROM $tableName').getSingle();
      final dstRow =
          await target.customSelect('SELECT * FROM $tableName').getSingle();

      for (final col in table.$columns) {
        final colName = col.$name;
        expect(
          srcRow.data[colName],
          isNotNull,
          reason: 'Test fixture must populate non-null value for '
              '$tableName.$colName so null == null cannot mask drift.',
        );
        expect(
          dstRow.data[colName],
          srcRow.data[colName],
          reason: '$tableName.$colName failed to round-trip through SyncEngine',
        );
      }
    }
  });
}
