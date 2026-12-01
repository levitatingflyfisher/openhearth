import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peckish/core/storage/app_database.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

// v5 -> v6 adds per-child CRDT columns (hlc, node_id, is_deleted) to
// saved_meal_items and recipe_ingredients, plus independent shopping-trip
// state columns (dismissed, trip_hlc, trip_node_id) to grocery_items.
void main() {
  const savedMealsDdl =
      'CREATE TABLE "saved_meals" ("id" TEXT NOT NULL, "name" TEXT NOT NULL, '
      '"position" INTEGER NOT NULL, "created_at" INTEGER NOT NULL, '
      '"last_used_at" INTEGER, "archived" INTEGER NOT NULL DEFAULT 0, '
      '"hlc" TEXT, "node_id" TEXT, "is_deleted" INTEGER NOT NULL DEFAULT 0, '
      'PRIMARY KEY ("id"))';

  const savedMealItemsDdl =
      'CREATE TABLE "saved_meal_items" ("id" TEXT NOT NULL, '
      '"meal_id" TEXT NOT NULL REFERENCES saved_meals (id), '
      '"position" INTEGER NOT NULL, "food_kind" INTEGER NOT NULL, '
      '"usda_fdc_id" INTEGER, "custom_food_id" TEXT, "label" TEXT NOT NULL, '
      '"qty" REAL NOT NULL, "unit_label" TEXT NOT NULL, "grams" REAL, '
      '"kcal" REAL, "protein_g" REAL, "carb_g" REAL, "fat_g" REAL, '
      'PRIMARY KEY ("id"))';

  const recipesDdl =
      'CREATE TABLE "recipes" ("id" TEXT NOT NULL, "title" TEXT NOT NULL, '
      '"servings" REAL, "source_url" TEXT, "instructions" TEXT NOT NULL '
      'DEFAULT \'\', "declared_kcal" REAL, "declared_protein_g" REAL, '
      '"declared_carb_g" REAL, "declared_fat_g" REAL, '
      '"created_at" INTEGER NOT NULL, "archived" INTEGER NOT NULL DEFAULT 0, '
      '"hlc" TEXT, "node_id" TEXT, "is_deleted" INTEGER NOT NULL DEFAULT 0, '
      'PRIMARY KEY ("id"))';

  const recipeIngredientsDdl =
      'CREATE TABLE "recipe_ingredients" ("id" TEXT NOT NULL, '
      '"recipe_id" TEXT NOT NULL REFERENCES recipes (id), '
      '"position" INTEGER NOT NULL, "line" TEXT NOT NULL, '
      '"food_kind" INTEGER, "usda_fdc_id" INTEGER, "custom_food_id" TEXT, '
      '"grams" REAL, "kcal" REAL, "protein_g" REAL, "carb_g" REAL, '
      '"fat_g" REAL, PRIMARY KEY ("id"))';

  const groceryItemsDdl =
      'CREATE TABLE "grocery_items" ("id" TEXT NOT NULL, "name" TEXT NOT NULL, '
      '"aisle" INTEGER NOT NULL, "checked" INTEGER NOT NULL DEFAULT 0, '
      '"manual" INTEGER NOT NULL DEFAULT 0, "source_recipe_id" TEXT, '
      '"created_at" INTEGER NOT NULL, "hlc" TEXT, "node_id" TEXT, '
      '"is_deleted" INTEGER NOT NULL DEFAULT 0, PRIMARY KEY ("id"))';

  sqlite3.Database seedV5() {
    final raw = sqlite3.sqlite3.openInMemory();
    raw.execute(savedMealsDdl);
    raw.execute(savedMealItemsDdl);
    raw.execute(recipesDdl);
    raw.execute(recipeIngredientsDdl);
    raw.execute(groceryItemsDdl);
    raw.execute('INSERT INTO saved_meals '
        '(id, name, position, created_at, archived, is_deleted) '
        "VALUES ('m-1', 'Breakfast', 0, 0, 0, 0)");
    raw.execute('INSERT INTO saved_meal_items '
        '(id, meal_id, position, food_kind, label, qty, unit_label) '
        "VALUES ('mi-1', 'm-1', 0, 2, 'Oats', 1, 'bowl')");
    raw.execute('INSERT INTO recipes '
        '(id, title, created_at, archived, is_deleted) '
        "VALUES ('r-1', 'Tacos', 0, 0, 0)");
    raw.execute('INSERT INTO recipe_ingredients '
        '(id, recipe_id, position, line) '
        "VALUES ('ri-1', 'r-1', 0, '1 onion')");
    raw.execute('INSERT INTO grocery_items '
        '(id, name, aisle, checked, manual, created_at, is_deleted) '
        "VALUES ('g-1', '1 onion', 0, 1, 0, 0, 0)");
    raw.execute('PRAGMA user_version = 5');
    return raw;
  }

  Future<Set<String>> columnsOf(AppDatabase db, String table) async {
    final info = await db.customSelect('PRAGMA table_info($table)').get();
    return {for (final row in info) row.read<String>('name')};
  }

  test('v5 -> v6 adds child sync and grocery trip columns without losing data',
      () async {
    final db = AppDatabase(NativeDatabase.opened(seedV5()));
    addTearDown(db.close);

    expect(await columnsOf(db, 'saved_meal_items'),
        containsAll(['hlc', 'node_id', 'is_deleted']));
    expect(await columnsOf(db, 'recipe_ingredients'),
        containsAll(['hlc', 'node_id', 'is_deleted']));
    expect(await columnsOf(db, 'grocery_items'),
        containsAll(['dismissed', 'trip_hlc', 'trip_node_id']));

    final ing = await db
        .customSelect('SELECT line, is_deleted FROM recipe_ingredients')
        .getSingle();
    expect(ing.read<String>('line'), '1 onion');
    expect(ing.read<int>('is_deleted'), 0);

    final grocery = await db
        .customSelect('SELECT name, checked, dismissed, trip_hlc '
            'FROM grocery_items')
        .getSingle();
    expect(grocery.read<String>('name'), '1 onion');
    expect(grocery.read<int>('checked'), 1);
    expect(grocery.read<int>('dismissed'), 0);
    expect(grocery.readNullable<String>('trip_hlc'), isNull);
  });

  test('re-entry after columns already landed is a no-op', () async {
    final raw = seedV5();
    raw.execute('ALTER TABLE saved_meal_items ADD COLUMN hlc TEXT');
    raw.execute('ALTER TABLE grocery_items '
        'ADD COLUMN dismissed INTEGER NOT NULL DEFAULT 0');

    final db = AppDatabase(NativeDatabase.opened(raw));
    addTearDown(db.close);

    expect(await columnsOf(db, 'saved_meal_items'),
        containsAll(['hlc', 'node_id', 'is_deleted']));
    expect(await columnsOf(db, 'grocery_items'),
        containsAll(['dismissed', 'trip_hlc', 'trip_node_id']));
  });
}
