import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peckish/core/storage/app_database.dart';
import 'package:peckish/features/diary/data/diary_repository.dart';
import 'package:peckish/features/diary/data/saved_meal_repository.dart';
import 'package:peckish/features/diary/data/targets_repository.dart';
import 'package:peckish/features/diary/domain/daily_targets.dart';
import 'package:peckish/features/diary/domain/diary_entry.dart';
import 'package:peckish/features/diary/domain/saved_meal.dart';
import 'package:peckish/features/food/data/custom_food_repository.dart';
import 'package:peckish/features/food/data/food_usage_repository.dart';
import 'package:peckish/features/food/domain/custom_food.dart';
import 'package:peckish/features/food/domain/macro_set.dart';
import 'package:peckish/features/groceries/data/grocery_repository.dart';
import 'package:peckish/features/plan/data/plan_repository.dart';
import 'package:peckish/features/plan/domain/plan_entry.dart';
import 'package:peckish/features/recipes/data/recipe_repository.dart';
import 'package:peckish/features/recipes/domain/recipe.dart';
import 'package:peckish/features/sanctuary_backup/backup_config.dart';
import 'package:peckish/features/sanctuary_backup/data/backup_serializer.dart';
import 'package:peckish/features/settings/data/plain_export.dart';
import 'package:peckish/features/sync/data/sync_clock.dart';
import 'package:peckish/features/sync/data/sync_engine.dart';

void main() {
  test('dump -> erase -> restore reproduces the user dataset', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final serializer = PeckishBackupSerializer(db);

    await CustomFoodRepository(db).create(CustomFood(
      id: 'cf-1',
      name: 'Cafe Rio salad',
      servingLabel: '1 salad',
      perServing: const MacroSet(kcal: 640, proteinG: 42),
      createdAt: DateTime.utc(2026, 7, 1),
      barcode: '27000612323',
    ));
    final diary = DiaryRepository(db);
    await diary.log(DiaryEntry(
      id: 'e-1',
      day: '2026-07-25',
      at: DateTime.utc(2026, 7, 25, 12, 30),
      food: const FoodRef.custom('cf-1'),
      label: 'Cafe Rio salad',
      qty: 1,
      unitLabel: '1 salad',
      grams: null,
      macros: const MacroSet(kcal: 640, proteinG: 42),
      source: EntrySource.tap,
      createdAt: DateTime.utc(2026, 7, 25, 12, 30),
    ));
    final meals = SavedMealRepository(db, idGenerator: () => 'gen');
    await meals.create(SavedMeal(
      id: 'm-1',
      name: 'Panda - bad day',
      position: 0,
      createdAt: DateTime.utc(2026, 7, 2),
      items: [
        const SavedMealItem(
          id: 'i-1',
          food: FoodRef.quick(),
          label: 'Orange chicken',
          qty: 1,
          unitLabel: 'serving',
          grams: null,
          macros: MacroSet(kcal: 490),
        ),
      ],
    ));
    await TargetsRepository(db).set(const DailyTargets(
      values: MacroSet(kcal: 3200, proteinG: 180),
      kcalRole: TargetRole.under,
    ));
    final usage = FoodUsageRepository(db);
    await usage.setHidden('c:cf-1', hidden: true);

    final blob = await serializer.dumpAll();
    await db.eraseUserData();
    expect(await diary.entriesForDay('2026-07-25'), isEmpty);
    expect(await usage.getAll(), isEmpty);

    await serializer.restoreAll(blob);

    final restoredFood = (await CustomFoodRepository(db).byId('cf-1'))!;
    expect(restoredFood.perServing.kcal, 640);
    expect(restoredFood.barcode, '27000612323');
    final entries = await diary.entriesForDay('2026-07-25');
    expect(entries.single.macros.proteinG, 42);
    expect(entries.single.food.customFoodId, 'cf-1');
    final meal = (await meals.getAll()).single;
    expect(meal.items.single.label, 'Orange chicken');
    final targets = await TargetsRepository(db).get();
    expect(targets.values.kcal, 3200);
    expect(targets.kcalRole, TargetRole.under,
        reason: 'roles survive the backup round-trip');
    expect(targets.proteinRole, isNull,
        reason: 'an unset role restores unset, not invented');
    final restored = await usage.getAll();
    expect(restored.single.identityKey, 'c:cf-1');
    expect(restored.single.hidden, isTrue,
        reason: 'the exported regular overrides the replay-derived row');
  });

  group('PK-1 CRDT-preserving encrypted backup vs plain export:', () {
    test('plain export excludes deleted grocery items and removed plan cells',
        () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final groceries = GroceryRepository(db);
      await groceries.addManual('Bananas');
      await groceries.addManual('Regretted kombucha');
      final doomed = (await groceries.getAll())
          .firstWhere((g) => g.name == 'Regretted kombucha');
      await groceries.remove(doomed.id);

      final plan = PlanRepository(db);
      await plan.upsert(const PlanEntry(
          id: 'p-live',
          day: '2026-08-03',
          slot: PlanSlot.dinner,
          kind: PlanKind.note,
          note: 'Tacos'));
      await plan.upsert(const PlanEntry(
          id: 'p-doomed',
          day: '2026-08-04',
          slot: PlanSlot.dinner,
          kind: PlanKind.note,
          note: 'Cancelled fondue'));
      await plan.remove('p-doomed');

      final plainJson = await buildPlainExport(db);
      expect(plainJson, contains('Bananas'));
      expect(plainJson, isNot(contains('Regretted kombucha')));
      expect(plainJson, contains('Tacos'));
      expect(plainJson, isNot(contains('Cancelled fondue')));
      expect(plainJson, isNot(contains('p-doomed')));
    });

    test(
        'encrypted backup preserves tombstones verbatim without restoring them '
        'as live rows', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final serializer = PeckishBackupSerializer(db);

      final groceries = GroceryRepository(db);
      await groceries.addManual('Bananas');
      await groceries.addManual('Regretted kombucha');
      final doomedGrocery = (await groceries.getAll())
          .firstWhere((g) => g.name == 'Regretted kombucha');
      await groceries.remove(doomedGrocery.id);

      final plan = PlanRepository(db);
      await plan.upsert(const PlanEntry(
          id: 'p-live',
          day: '2026-08-03',
          slot: PlanSlot.dinner,
          kind: PlanKind.note,
          note: 'Tacos'));
      await plan.upsert(const PlanEntry(
          id: 'p-doomed',
          day: '2026-08-04',
          slot: PlanSlot.dinner,
          kind: PlanKind.note,
          note: 'Cancelled fondue'));
      await plan.remove('p-doomed');

      final beforeGroceryTomb = await (db.select(db.groceryItems)
            ..where((g) => g.id.equals(doomedGrocery.id)))
          .getSingle();
      final beforePlanTomb = await (db.select(db.planEntries)
            ..where((p) => p.id.equals('p-doomed')))
          .getSingle();

      final blob = await serializer.dumpAll();
      final manifest = await serializer.describeBackup(blob);
      expect(manifest.schemaVersion, PeckishBackupSerializer.backupSchemaVersion);
      expect(manifest.tableCounts['groceryItems'], 1,
          reason: 'preview counts live items, not tombstones');
      expect(manifest.tableCounts['planEntries'], 1,
          reason: 'preview counts live plan cells, not tombstones');

      final target = AppDatabase(NativeDatabase.memory());
      addTearDown(target.close);
      await PeckishBackupSerializer(target).restoreAll(blob);

      // Live reads see only live rows.
      expect((await GroceryRepository(target).getAll()).map((g) => g.name),
          ['Bananas']);
      expect((await PlanRepository(target).getAll()).map((p) => p.id),
          ['p-live']);

      // Raw storage retains tombstones with their original stamps.
      final afterGroceryTomb = await (target.select(target.groceryItems)
            ..where((g) => g.id.equals(doomedGrocery.id)))
          .getSingle();
      expect(afterGroceryTomb.isDeleted, isTrue);
      expect(afterGroceryTomb.hlc, beforeGroceryTomb.hlc);
      expect(afterGroceryTomb.nodeId, beforeGroceryTomb.nodeId);

      final afterPlanTomb = await (target.select(target.planEntries)
            ..where((p) => p.id.equals('p-doomed')))
          .getSingle();
      expect(afterPlanTomb.isDeleted, isTrue);
      expect(afterPlanTomb.hlc, beforePlanTomb.hlc);
      expect(afterPlanTomb.nodeId, beforePlanTomb.nodeId);
    });

    test(
        'restored rows keep original HLCs verbatim and never clobber newer '
        'peer edits on subsequent LAN sync', () async {
      final phoneA = AppDatabase(NativeDatabase.memory());
      final phoneB = AppDatabase(NativeDatabase.memory());
      addTearDown(phoneA.close);
      addTearDown(phoneB.close);

      // Step 1: Phone A creates a recipe and custom food, then syncs to B.
      await RecipeRepository(phoneA).create(Recipe(
        id: 'r-1',
        title: 'Old Tacos',
        servings: 4,
        ingredients: const [RecipeIngredient(id: 'i-1', text: '1 onion')],
        createdAt: DateTime.utc(2026, 7, 1),
      ));
      await CustomFoodRepository(phoneA).create(CustomFood(
        id: 'cf-1',
        name: 'Old Oats',
        servingLabel: '1 cup',
        perServing: const MacroSet(kcal: 150),
        createdAt: DateTime.utc(2026, 7, 1),
      ));
      await SyncEngine(phoneB).apply(await SyncEngine(phoneA).buildChangeset());

      final originalRecipeRow = await (phoneA.select(phoneA.recipes)
            ..where((r) => r.id.equals('r-1')))
          .getSingle();
      final sourceNodeId = await SyncClock.of(phoneA).nodeId();
      final backupWatermark = await SyncClock.of(phoneA).currentHlc();

      // Step 2: Phone A takes a backup at T1.
      final oldBackup = await PeckishBackupSerializer(phoneA).dumpAll();

      // Step 3: Later, Phone B edits the recipe and deletes the custom food.
      await RecipeRepository(phoneB).update(Recipe(
        id: 'r-1',
        title: 'New Improved Tacos',
        servings: 6,
        ingredients: const [
          RecipeIngredient(id: 'i-1', text: '1 onion'),
          RecipeIngredient(id: 'i-2', text: '2 limes'),
        ],
        createdAt: DateTime.utc(2026, 7, 1),
      ));
      await CustomFoodRepository(phoneB).delete('cf-1');

      // Step 4: Phone A restores last week's backup onto a replacement phone C
      // (or onto A itself).
      final replacementC = AppDatabase(NativeDatabase.memory());
      addTearDown(replacementC.close);
      await PeckishBackupSerializer(replacementC).restoreAll(oldBackup);

      // Verify rows kept their exact historical HLC/nodeId (NOT re-stamped).
      final restoredRecipeRow = await (replacementC.select(replacementC.recipes)
            ..where((r) => r.id.equals('r-1')))
          .getSingle();
      expect(restoredRecipeRow.hlc, originalRecipeRow.hlc);
      expect(restoredRecipeRow.nodeId, originalRecipeRow.nodeId);
      expect(await SyncEngine(replacementC).stampUnstamped(), 0);

      // Verify replacementC minted a distinct nodeId and advanced sync.hlc
      // to at least the backup's watermark.
      final restoredNodeId = await SyncClock.of(replacementC).nodeId();
      expect(restoredNodeId, isNot(sourceNodeId));
      final restoredHlc = await SyncClock.of(replacementC).currentHlc();
      expect(restoredHlc, isNotNull);
      expect(restoredHlc!.substring(0, 29).compareTo(
          backupWatermark!.substring(0, 29)), greaterThanOrEqualTo(0));

      // Step 5: Replacement phone C syncs bidirectionally with Phone B.
      await SyncEngine(phoneB)
          .apply(await SyncEngine(replacementC).buildChangeset());
      await SyncEngine(replacementC)
          .apply(await SyncEngine(phoneB).buildChangeset());

      // Phone B's newer recipe edit and custom-food deletion MUST win on BOTH.
      expect((await RecipeRepository(phoneB).byId('r-1'))!.title,
          'New Improved Tacos');
      expect((await RecipeRepository(replacementC).byId('r-1'))!.title,
          'New Improved Tacos');
      expect(await CustomFoodRepository(phoneB).byId('cf-1'), isNull);
      expect(await CustomFoodRepository(replacementC).byId('cf-1'), isNull);
    });

    test(
        'restoring onto a device with a newer sync.hlc keeps max(current, '
        'restored) and mints a distinct node_id when matching backup node_id',
        () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final serializer = PeckishBackupSerializer(db);

      await GroceryRepository(db).addManual('Milk');
      final backupNodeId = await SyncClock.of(db).nodeId();
      final backupBlob = await serializer.dumpAll();

      // Advance local clock further after taking backup.
      await GroceryRepository(db).addManual('Eggs');
      await GroceryRepository(db).addManual('Bread');
      final newerLocalHlc = await SyncClock.of(db).currentHlc();

      await serializer.restoreAll(backupBlob);

      final afterNodeId = await SyncClock.of(db).nodeId();
      expect(afterNodeId, isNot(backupNodeId),
          reason: 'restoring onto same nodeId mints a distinct nodeId');
      final afterHlc = await SyncClock.of(db).currentHlc();
      expect(afterHlc, isNotNull);
      // Date+counter prefix must be >= newerLocalHlc's date+counter prefix.
      expect(
        afterHlc!.substring(0, 29).compareTo(newerLocalHlc!.substring(0, 29)),
        greaterThanOrEqualTo(0),
      );
      final nextStamp = await SyncClock.of(db).next();
      expect(
        nextStamp.substring(0, 29).compareTo(newerLocalHlc.substring(0, 29)),
        greaterThan(0),
      );
    });

    test('legacy v1 PeckishExport backups remain restorable', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final serializer = PeckishBackupSerializer(db);

      final legacyV1 = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': 'peckish',
        'schemaVersion': 1,
        'createdAt': '2026-07-25T12:00:00.000Z',
        'customFoods': [
          {
            'id': 'cf-legacy',
            'name': 'Legacy Oats',
            'servingLabel': '1 bowl',
            'perServing': {'kcal': 220},
            'createdAt': '2026-07-01T00:00:00.000Z',
            'archived': false,
            'barcode': '12345678',
          },
        ],
        'groceryItems': [
          {
            'id': 'g-legacy',
            'name': 'Milk',
            'aisle': 'dairy',
            'checked': true,
            'manual': true,
            'createdAt': '2026-07-25T00:00:00.000Z',
          },
        ],
      })));

      final manifest = await serializer.describeBackup(legacyV1);
      expect(manifest.schemaVersion, 1);
      expect(manifest.tableCounts['customFoods'], 1);

      await serializer.restoreAll(legacyV1);
      final food = await CustomFoodRepository(db).byId('cf-legacy');
      expect(food?.name, 'Legacy Oats');
      expect(food?.barcode, '12345678');
      final grocery = (await GroceryRepository(db).getAll()).single;
      expect(grocery.name, 'Milk');
      expect(grocery.checked, isTrue);
      expect(await SyncEngine(db).stampUnstamped(), 0);
    });

    test('restored plan and grocery rows come back stamped for sync', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final serializer = PeckishBackupSerializer(db);
      await GroceryRepository(db).addManual('Milk');
      await PlanRepository(db).upsert(const PlanEntry(
          id: 'p-1',
          day: '2026-08-03',
          slot: PlanSlot.lunch,
          kind: PlanKind.note,
          note: 'Leftovers'));

      final origGrocery = await db.select(db.groceryItems).getSingle();
      final origPlan = await db.select(db.planEntries).getSingle();

      final blob = await serializer.dumpAll();
      await db.eraseUserData();
      await serializer.restoreAll(blob);

      final grocery = await db.select(db.groceryItems).getSingle();
      expect(grocery.hlc, origGrocery.hlc);
      expect(grocery.nodeId, origGrocery.nodeId);
      final cell = await db.select(db.planEntries).getSingle();
      expect(cell.hlc, origPlan.hlc);
      expect(cell.nodeId, origPlan.nodeId);
      expect(await SyncEngine(db).stampUnstamped(), 0,
          reason: 'a restore leaves nothing for the backfill to find');
    });
  });

  test('restore refuses a blob from a different app', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final serializer = PeckishBackupSerializer(db);
    final foreign = '{"app":"lullaby","schemaVersion":1}'.codeUnits;
    expect(
      () => serializer.restoreAll(Uint8List.fromList(foreign)),
      throwsA(anything),
    );
  });

  test('the restore-consequence copy names everything eraseUserData wipes', () {
    final copy = peckishBackupConfig.restoreReplaceConsequence;
    expect(copy, contains('diary'));
    expect(copy, contains('saved meal'));
    expect(copy, contains('custom food'));
    expect(copy, contains('regular'));
    expect(copy, contains('recipe'));
    expect(copy, contains('plan'));
    expect(copy, contains('grocery'));
    expect(copy, contains('target'));
  });
}
