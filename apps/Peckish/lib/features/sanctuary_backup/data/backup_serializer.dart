import 'package:crdt/crdt.dart';
import 'package:drift/drift.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../../../core/storage/app_database.dart';
import '../../diary/data/diary_repository.dart';
import '../../diary/data/saved_meal_repository.dart';
import '../../diary/data/targets_repository.dart';
import '../../food/data/custom_food_repository.dart';
import '../../food/data/food_usage_repository.dart';
import '../../groceries/data/grocery_repository.dart';
import '../../plan/data/plan_repository.dart';
import '../../recipes/data/recipe_repository.dart';
import '../../settings/data/export_serializer.dart';
import '../../sync/data/sync_clock.dart';

/// Serializes Peckish's user data to/from a JSON [Uint8List] for encrypted
/// backup via `sanctuary_backup_ui`.
///
/// Encrypted backups (schema v2) are deliberately separated from portable
/// plaintext exports ([PeckishExport], schema v1):
/// - [snapshot] builds a human-readable [PeckishExport] of live user records
///   for plain-JSON export (`buildPlainExport`), omitting sync metadata and
///   tombstones.
/// - [dumpAll] and [restoreAll] produce and restore a full CRDT-preserving v2
///   encrypted backup containing every user table row verbatim (`hlc`,
///   `nodeId`, `isDeleted` tombstones, child CRDT rows, grocery trip state,
///   and the `sync.hlc` clock watermark). On restore, rows keep their original
///   stamps (never re-stamped as fresh writes) and `sync.hlc` advances to
///   `max(current, restored)` under a distinct `sync.node_id` so historical
///   rows never clobber newer peer edits during LAN sync.
/// - Legacy v1 encrypted backups (stored in [PeckishExport] shape) remain
///   restorable via the v1 compatibility path.
///
/// [UserPrefs] shell keys (theme) and the bundled USDA spine intentionally
/// stay outside the backup, matching `AppDatabase.eraseUserData()`.
class PeckishBackupSerializer
    implements BackupSerializer, PreviewableBackupSerializer {
  final AppDatabase _db;

  const PeckishBackupSerializer(this._db);

  static const String _appId = 'peckish';

  /// Schema version for CRDT-preserving encrypted Sanctuary backups.
  /// Legacy v1 backups (`PeckishExport` shape) remain accepted on restore.
  static const int backupSchemaVersion = 2;

  /// Everything live the app holds as one portable export value (used by the
  /// plain-JSON export path; excludes tombstones and internal sync stamps).
  Future<PeckishExport> snapshot() async {
    final allEntries = await (_db.select(_db.diaryEntries)).get();
    final diary = DiaryRepository(_db);
    final days = allEntries.map((e) => e.day).toSet().toList()..sort();
    return PeckishExport(
      createdAt: DateTime.now(),
      customFoods:
          await CustomFoodRepository(_db).getAll(includeArchived: true),
      diaryEntries: [
        for (final day in days) ...await diary.entriesForDay(day),
      ],
      savedMeals: await SavedMealRepository(_db).getAll(includeArchived: true),
      recipes: await RecipeRepository(_db).getAll(includeArchived: true),
      planEntries: await PlanRepository(_db).getAll(),
      groceryItems: await GroceryRepository(_db).getAll(),
      foodUsages: await FoodUsageRepository(_db).getAll(),
      targets: await TargetsRepository(_db).get(),
    );
  }

  /// Dumps the complete CRDT-preserving v2 backup envelope (read-only).
  @override
  Future<Uint8List> dumpAll() async {
    final customFoods = await _db.select(_db.customFoods).get();
    final diaryEntries = await _db.select(_db.diaryEntries).get();
    final savedMeals = await _db.select(_db.savedMeals).get();
    final savedMealItems = await _db.select(_db.savedMealItems).get();
    final recipes = await _db.select(_db.recipes).get();
    final recipeIngredients = await _db.select(_db.recipeIngredients).get();
    final planEntries = await _db.select(_db.planEntries).get();
    final groceryItems = await _db.select(_db.groceryItems).get();
    final foodUsages = await _db.select(_db.foodUsages).get();
    final targetsRow = await (_db.select(_db.targets)
          ..where((t) => t.id.equals(1)))
        .getSingleOrNull();

    final itemsByMeal = <String, List<SavedMealItemRow>>{};
    for (final item in savedMealItems) {
      (itemsByMeal[item.mealId] ??= []).add(item);
    }
    final ingredientsByRecipe = <String, List<RecipeIngredientRow>>{};
    for (final ing in recipeIngredients) {
      (ingredientsByRecipe[ing.recipeId] ??= []).add(ing);
    }

    final storedHlc = await _readPref(SyncClock.hlcPref);
    final storedNodeId = await _readPref(SyncClock.nodeIdPref);
    final watermark = _maxHlc([
      storedHlc,
      for (final r in customFoods) r.hlc,
      for (final r in savedMeals) r.hlc,
      for (final r in savedMealItems) r.hlc,
      for (final r in recipes) r.hlc,
      for (final r in recipeIngredients) r.hlc,
      for (final r in planEntries) r.hlc,
      for (final r in groceryItems) r.hlc,
      for (final r in groceryItems) r.tripHlc,
    ]);

    final payload = <String, Object?>{
      'customFoods': [
        for (final r in customFoods)
          {
            'id': r.id,
            'name': r.name,
            'servingLabel': r.servingLabel,
            'kcal': r.kcal,
            'proteinG': r.proteinG,
            'carbG': r.carbG,
            'fatG': r.fatG,
            'createdAt': r.createdAt.toUtc().toIso8601String(),
            'archived': r.archived,
            'barcode': r.barcode,
            'hlc': r.hlc,
            'nodeId': r.nodeId,
            'isDeleted': r.isDeleted,
          },
      ],
      'diaryEntries': [
        for (final e in diaryEntries)
          {
            'id': e.id,
            'day': e.day,
            'at': e.at.toUtc().toIso8601String(),
            'foodKind': e.foodKind.name,
            'usdaFdcId': e.usdaFdcId,
            'customFoodId': e.customFoodId,
            'label': e.label,
            'qty': e.qty,
            'unitLabel': e.unitLabel,
            'grams': e.grams,
            'kcal': e.kcal,
            'proteinG': e.proteinG,
            'carbG': e.carbG,
            'fatG': e.fatG,
            'source': e.source.name,
            'createdAt': e.createdAt.toUtc().toIso8601String(),
          },
      ],
      'savedMeals': [
        for (final m in savedMeals)
          {
            'id': m.id,
            'name': m.name,
            'position': m.position,
            'createdAt': m.createdAt.toUtc().toIso8601String(),
            'lastUsedAt': m.lastUsedAt?.toUtc().toIso8601String(),
            'archived': m.archived,
            'hlc': m.hlc,
            'nodeId': m.nodeId,
            'isDeleted': m.isDeleted,
            'items': [
              for (final i in itemsByMeal[m.id] ?? const <SavedMealItemRow>[])
                {
                  'id': i.id,
                  'position': i.position,
                  'foodKind': i.foodKind.name,
                  'usdaFdcId': i.usdaFdcId,
                  'customFoodId': i.customFoodId,
                  'label': i.label,
                  'qty': i.qty,
                  'unitLabel': i.unitLabel,
                  'grams': i.grams,
                  'kcal': i.kcal,
                  'proteinG': i.proteinG,
                  'carbG': i.carbG,
                  'fatG': i.fatG,
                  'hlc': i.hlc,
                  'nodeId': i.nodeId,
                  'isDeleted': i.isDeleted,
                },
            ],
          },
      ],
      'recipes': [
        for (final r in recipes)
          {
            'id': r.id,
            'title': r.title,
            'servings': r.servings,
            'sourceUrl': r.sourceUrl,
            'instructions': r.instructions,
            'declaredKcal': r.declaredKcal,
            'declaredProteinG': r.declaredProteinG,
            'declaredCarbG': r.declaredCarbG,
            'declaredFatG': r.declaredFatG,
            'createdAt': r.createdAt.toUtc().toIso8601String(),
            'archived': r.archived,
            'hlc': r.hlc,
            'nodeId': r.nodeId,
            'isDeleted': r.isDeleted,
            'ingredients': [
              for (final i in ingredientsByRecipe[r.id] ??
                  const <RecipeIngredientRow>[])
                {
                  'id': i.id,
                  'position': i.position,
                  'line': i.line,
                  'foodKind': i.foodKind?.name,
                  'usdaFdcId': i.usdaFdcId,
                  'customFoodId': i.customFoodId,
                  'grams': i.grams,
                  'kcal': i.kcal,
                  'proteinG': i.proteinG,
                  'carbG': i.carbG,
                  'fatG': i.fatG,
                  'hlc': i.hlc,
                  'nodeId': i.nodeId,
                  'isDeleted': i.isDeleted,
                },
            ],
          },
      ],
      'planEntries': [
        for (final p in planEntries)
          {
            'id': p.id,
            'day': p.day,
            'slot': p.slot.name,
            'kind': p.kind.name,
            'refId': p.refId,
            'note': p.note,
            'hlc': p.hlc,
            'nodeId': p.nodeId,
            'isDeleted': p.isDeleted,
          },
      ],
      'groceryItems': [
        for (final g in groceryItems)
          {
            'id': g.id,
            'name': g.name,
            'aisle': g.aisle.name,
            'checked': g.checked,
            'dismissed': g.dismissed,
            'tripHlc': g.tripHlc,
            'tripNodeId': g.tripNodeId,
            'manual': g.manual,
            'sourceRecipeId': g.sourceRecipeId,
            'createdAt': g.createdAt.toUtc().toIso8601String(),
            'hlc': g.hlc,
            'nodeId': g.nodeId,
            'isDeleted': g.isDeleted,
          },
      ],
      'foodUsages': [
        for (final u in foodUsages)
          {
            'identityKey': u.identityKey,
            'foodKind': u.foodKind.name,
            'usdaFdcId': u.usdaFdcId,
            'customFoodId': u.customFoodId,
            'label': u.label,
            'qty': u.qty,
            'unitLabel': u.unitLabel,
            'grams': u.grams,
            'kcal': u.kcal,
            'proteinG': u.proteinG,
            'carbG': u.carbG,
            'fatG': u.fatG,
            'useCount': u.useCount,
            'at': u.at.toUtc().toIso8601String(),
            'hidden': u.hidden,
          },
      ],
      'targets': targetsRow == null
          ? <String, Object?>{}
          : <String, Object?>{
              'kcal': targetsRow.kcal,
              'proteinG': targetsRow.proteinG,
              'carbG': targetsRow.carbG,
              'fatG': targetsRow.fatG,
              'kcalRole': targetsRow.kcalRole,
              'proteinRole': targetsRow.proteinRole,
              'carbRole': targetsRow.carbRole,
              'fatRole': targetsRow.fatRole,
            },
      'syncState': <String, Object?>{
        'hlc': ?watermark,
        if (storedNodeId != null && storedNodeId.isNotEmpty)
          'nodeId': storedNodeId,
      },
    };

    return BackupEnvelope.wrap(
      appId: _appId,
      schemaVersion: backupSchemaVersion,
      createdAt: DateTime.now(),
      payload: payload,
    );
  }

  /// Dry-run validation and summary for preview-before-restore and export
  /// verify-by-read-back: validates identically to [restoreAll] without writing.
  @override
  Future<BackupManifest> describeBackup(Uint8List plaintext) async {
    final unwrapped = _unwrap(plaintext);
    if (unwrapped.schemaVersion < backupSchemaVersion) {
      _parseLegacyV1(unwrapped);
      return BackupEnvelope.describe(plaintext);
    }
    final parsed = _CrdtBackupPayload.fromMap(unwrapped.payload);
    return BackupManifest(
      appId: _appId,
      schemaVersion: unwrapped.schemaVersion,
      createdAt: unwrapped.createdAt,
      tableCounts: parsed.liveTableCounts,
    );
  }

  /// Envelope validation via the shared fleet helper: rejects a blob from
  /// a different app or a future schema.
  UnwrappedBackup _unwrap(Uint8List data) => BackupEnvelope.unwrap(
        data,
        expectedAppId: _appId,
        currentSchemaVersion: backupSchemaVersion,
      );

  /// **Destructive** wipe-and-replace restore inside a single transaction.
  ///
  /// For v2 backups: restores every row verbatim with its original `hlc`,
  /// `nodeId`, `isDeleted` tombstones, and shopping-trip state, then advances
  /// `sync.hlc` to `max(current, restored)` under a distinct `sync.node_id`.
  ///
  /// For legacy v1 backups: falls back to the `PeckishExport` replay path for
  /// backward compatibility with historical backups.
  @override
  Future<void> restoreAll(Uint8List data) async {
    final unwrapped = _unwrap(data);
    if (unwrapped.schemaVersion < backupSchemaVersion) {
      await _restoreLegacyV1(_parseLegacyV1(unwrapped));
      return;
    }

    final parsed = _CrdtBackupPayload.fromMap(unwrapped.payload);
    final restoredWatermark = _maxHlc([
      parsed.syncHlc,
      ...parsed.allRowHlcs,
    ]);

    await _db.transaction(() async {
      await _db.eraseUserData();
      await _db.batch((b) {
        if (parsed.customFoods.isNotEmpty) {
          b.insertAll(_db.customFoods, parsed.customFoods);
        }
        if (parsed.diaryEntries.isNotEmpty) {
          b.insertAll(_db.diaryEntries, parsed.diaryEntries);
        }
        if (parsed.savedMeals.isNotEmpty) {
          b.insertAll(_db.savedMeals, parsed.savedMeals);
        }
        if (parsed.savedMealItems.isNotEmpty) {
          b.insertAll(_db.savedMealItems, parsed.savedMealItems);
        }
        if (parsed.recipes.isNotEmpty) {
          b.insertAll(_db.recipes, parsed.recipes);
        }
        if (parsed.recipeIngredients.isNotEmpty) {
          b.insertAll(_db.recipeIngredients, parsed.recipeIngredients);
        }
        if (parsed.planEntries.isNotEmpty) {
          b.insertAll(_db.planEntries, parsed.planEntries);
        }
        if (parsed.groceryItems.isNotEmpty) {
          b.insertAll(_db.groceryItems, parsed.groceryItems);
        }
        if (parsed.foodUsages.isNotEmpty) {
          b.insertAll(_db.foodUsages, parsed.foodUsages);
        }
        if (parsed.targets != null) {
          b.insert(_db.targets, parsed.targets!);
        }
      });

      await SyncClock.of(_db).advanceForRestore(
        restoredHlc: restoredWatermark,
        backupNodeId: parsed.sourceNodeId,
      );
    });
  }

  PeckishExport _parseLegacyV1(UnwrappedBackup unwrapped) {
    final map = <String, dynamic>{
      ...unwrapped.payload,
      'app': _appId,
      'schemaVersion': unwrapped.schemaVersion,
    };
    return PeckishExport.fromMap(map);
  }

  Future<void> _restoreLegacyV1(PeckishExport export) async {
    await _db.transaction(() async {
      await _db.eraseUserData();

      final customs = CustomFoodRepository(_db);
      for (final food in export.customFoods) {
        await customs.create(food);
      }
      final diary = DiaryRepository(_db);
      for (final entry in export.diaryEntries) {
        await diary.log(entry);
      }
      final meals = SavedMealRepository(_db);
      for (final meal in export.savedMeals) {
        await meals.create(meal);
      }
      final recipes = RecipeRepository(_db);
      for (final recipe in export.recipes) {
        await recipes.create(recipe);
      }
      final plan = PlanRepository(_db);
      for (final p in export.planEntries) {
        await plan.upsert(p);
      }
      final groceries = GroceryRepository(_db);
      for (final g in export.groceryItems) {
        await groceries.upsert(g);
      }
      final usage = FoodUsageRepository(_db);
      for (final u in export.foodUsages) {
        await usage.put(u);
      }
      await TargetsRepository(_db).set(export.targets);
    });
  }

  Future<String?> _readPref(String key) async {
    final row = await (_db.select(_db.userPrefs)
          ..where((p) => p.key.equals(key)))
        .getSingleOrNull();
    return row?.value;
  }

  static String? _maxHlc(Iterable<String?> candidates) {
    Hlc? best;
    for (final raw in candidates) {
      if (raw == null || raw.isEmpty) continue;
      final Hlc parsed;
      try {
        parsed = Hlc.parse(raw);
      } catch (_) {
        continue;
      }
      if (best == null ||
          parsed.dateTime.isAfter(best.dateTime) ||
          (parsed.dateTime.isAtSameMomentAs(best.dateTime) &&
              parsed.counter > best.counter)) {
        best = parsed;
      }
    }
    return best?.toString();
  }
}

class _CrdtBackupPayload {
  const _CrdtBackupPayload({
    required this.customFoods,
    required this.diaryEntries,
    required this.savedMeals,
    required this.savedMealItems,
    required this.recipes,
    required this.recipeIngredients,
    required this.planEntries,
    required this.groceryItems,
    required this.foodUsages,
    required this.targets,
    required this.syncHlc,
    required this.sourceNodeId,
    required this.allRowHlcs,
    required this.liveTableCounts,
  });

  final List<CustomFoodsCompanion> customFoods;
  final List<DiaryEntriesCompanion> diaryEntries;
  final List<SavedMealsCompanion> savedMeals;
  final List<SavedMealItemsCompanion> savedMealItems;
  final List<RecipesCompanion> recipes;
  final List<RecipeIngredientsCompanion> recipeIngredients;
  final List<PlanEntriesCompanion> planEntries;
  final List<GroceryItemsCompanion> groceryItems;
  final List<FoodUsagesCompanion> foodUsages;
  final TargetsCompanion? targets;
  final String? syncHlc;
  final String? sourceNodeId;
  final List<String?> allRowHlcs;
  final Map<String, int> liveTableCounts;

  factory _CrdtBackupPayload.fromMap(Map<String, dynamic> raw) {
    final allRowHlcs = <String?>[];
    var liveCustomFoods = 0;
    var liveSavedMeals = 0;
    var liveRecipes = 0;
    var livePlanEntries = 0;
    var liveGroceryItems = 0;

    final customFoods = <CustomFoodsCompanion>[];
    for (final r in _section(raw, 'customFoods')) {
      final isDeleted = r['isDeleted'] as bool? ?? false;
      final hlc = r['hlc'] as String?;
      allRowHlcs.add(hlc);
      if (!isDeleted) liveCustomFoods++;
      customFoods.add(CustomFoodsCompanion(
        id: Value(r['id'] as String),
        name: Value(r['name'] as String),
        servingLabel: Value(r['servingLabel'] as String),
        kcal: Value(_d(r['kcal'])),
        proteinG: Value(_d(r['proteinG'])),
        carbG: Value(_d(r['carbG'])),
        fatG: Value(_d(r['fatG'])),
        createdAt: Value(DateTime.parse(r['createdAt'] as String)),
        archived: Value(r['archived'] as bool? ?? false),
        barcode: Value(r['barcode'] as String?),
        hlc: Value(hlc),
        nodeId: Value(r['nodeId'] as String?),
        isDeleted: Value(isDeleted),
      ));
    }

    final diaryEntries = <DiaryEntriesCompanion>[];
    for (final e in _section(raw, 'diaryEntries')) {
      diaryEntries.add(DiaryEntriesCompanion(
        id: Value(e['id'] as String),
        day: Value(e['day'] as String),
        at: Value(DateTime.parse(e['at'] as String)),
        foodKind: Value(_enum(FoodKindDb.values, e['foodKind'], FoodKindDb.quick)),
        usdaFdcId: Value(e['usdaFdcId'] as int?),
        customFoodId: Value(e['customFoodId'] as String?),
        label: Value(e['label'] as String),
        qty: Value((e['qty'] as num).toDouble()),
        unitLabel: Value(e['unitLabel'] as String),
        grams: Value(_d(e['grams'])),
        kcal: Value(_d(e['kcal'])),
        proteinG: Value(_d(e['proteinG'])),
        carbG: Value(_d(e['carbG'])),
        fatG: Value(_d(e['fatG'])),
        source: Value(
            _enum(EntrySourceDb.values, e['source'], EntrySourceDb.manual)),
        createdAt: Value(DateTime.parse(e['createdAt'] as String)),
      ));
    }

    final savedMeals = <SavedMealsCompanion>[];
    final savedMealItems = <SavedMealItemsCompanion>[];
    for (final m in _section(raw, 'savedMeals')) {
      final mealId = m['id'] as String;
      final isDeleted = m['isDeleted'] as bool? ?? false;
      final hlc = m['hlc'] as String?;
      allRowHlcs.add(hlc);
      if (!isDeleted) liveSavedMeals++;
      savedMeals.add(SavedMealsCompanion(
        id: Value(mealId),
        name: Value(m['name'] as String),
        position: Value(m['position'] as int? ?? 0),
        createdAt: Value(DateTime.parse(m['createdAt'] as String)),
        lastUsedAt: Value(m['lastUsedAt'] is String
            ? DateTime.tryParse(m['lastUsedAt'] as String)
            : null),
        archived: Value(m['archived'] as bool? ?? false),
        hlc: Value(hlc),
        nodeId: Value(m['nodeId'] as String?),
        isDeleted: Value(isDeleted),
      ));
      for (final i in _section(m, 'items')) {
        final itemHlc = i['hlc'] as String?;
        allRowHlcs.add(itemHlc);
        savedMealItems.add(SavedMealItemsCompanion(
          id: Value(i['id'] as String),
          mealId: Value(mealId),
          position: Value(i['position'] as int? ?? 0),
          foodKind:
              Value(_enum(FoodKindDb.values, i['foodKind'], FoodKindDb.quick)),
          usdaFdcId: Value(i['usdaFdcId'] as int?),
          customFoodId: Value(i['customFoodId'] as String?),
          label: Value(i['label'] as String),
          qty: Value((i['qty'] as num).toDouble()),
          unitLabel: Value(i['unitLabel'] as String),
          grams: Value(_d(i['grams'])),
          kcal: Value(_d(i['kcal'])),
          proteinG: Value(_d(i['proteinG'])),
          carbG: Value(_d(i['carbG'])),
          fatG: Value(_d(i['fatG'])),
          hlc: Value(itemHlc),
          nodeId: Value(i['nodeId'] as String?),
          isDeleted: Value(i['isDeleted'] as bool? ?? false),
        ));
      }
    }

    final recipes = <RecipesCompanion>[];
    final recipeIngredients = <RecipeIngredientsCompanion>[];
    for (final r in _section(raw, 'recipes')) {
      final recipeId = r['id'] as String;
      final isDeleted = r['isDeleted'] as bool? ?? false;
      final hlc = r['hlc'] as String?;
      allRowHlcs.add(hlc);
      if (!isDeleted) liveRecipes++;
      recipes.add(RecipesCompanion(
        id: Value(recipeId),
        title: Value(r['title'] as String),
        servings: Value(_d(r['servings'])),
        sourceUrl: Value(r['sourceUrl'] as String?),
        instructions: Value(r['instructions'] as String? ?? ''),
        declaredKcal: Value(_d(r['declaredKcal'])),
        declaredProteinG: Value(_d(r['declaredProteinG'])),
        declaredCarbG: Value(_d(r['declaredCarbG'])),
        declaredFatG: Value(_d(r['declaredFatG'])),
        createdAt: Value(DateTime.parse(r['createdAt'] as String)),
        archived: Value(r['archived'] as bool? ?? false),
        hlc: Value(hlc),
        nodeId: Value(r['nodeId'] as String?),
        isDeleted: Value(isDeleted),
      ));
      for (final i in _section(r, 'ingredients')) {
        final ingHlc = i['hlc'] as String?;
        allRowHlcs.add(ingHlc);
        recipeIngredients.add(RecipeIngredientsCompanion(
          id: Value(i['id'] as String),
          recipeId: Value(recipeId),
          position: Value(i['position'] as int? ?? 0),
          line: Value(i['line'] as String),
          foodKind: Value(i['foodKind'] == null
              ? null
              : _enum(FoodKindDb.values, i['foodKind'], FoodKindDb.quick)),
          usdaFdcId: Value(i['usdaFdcId'] as int?),
          customFoodId: Value(i['customFoodId'] as String?),
          grams: Value(_d(i['grams'])),
          kcal: Value(_d(i['kcal'])),
          proteinG: Value(_d(i['proteinG'])),
          carbG: Value(_d(i['carbG'])),
          fatG: Value(_d(i['fatG'])),
          hlc: Value(ingHlc),
          nodeId: Value(i['nodeId'] as String?),
          isDeleted: Value(i['isDeleted'] as bool? ?? false),
        ));
      }
    }

    final planEntries = <PlanEntriesCompanion>[];
    for (final p in _section(raw, 'planEntries')) {
      final isDeleted = p['isDeleted'] as bool? ?? false;
      final hlc = p['hlc'] as String?;
      allRowHlcs.add(hlc);
      if (!isDeleted) livePlanEntries++;
      planEntries.add(PlanEntriesCompanion(
        id: Value(p['id'] as String),
        day: Value(p['day'] as String),
        slot: Value(_enum(PlanSlotDb.values, p['slot'], PlanSlotDb.other)),
        kind: Value(_enum(PlanKindDb.values, p['kind'], PlanKindDb.note)),
        refId: Value(p['refId'] as String?),
        note: Value(p['note'] as String?),
        hlc: Value(hlc),
        nodeId: Value(p['nodeId'] as String?),
        isDeleted: Value(isDeleted),
      ));
    }

    final groceryItems = <GroceryItemsCompanion>[];
    for (final g in _section(raw, 'groceryItems')) {
      final isDeleted = g['isDeleted'] as bool? ?? false;
      final dismissed = g['dismissed'] as bool? ?? false;
      final hlc = g['hlc'] as String?;
      final tripHlc = g['tripHlc'] as String?;
      allRowHlcs
        ..add(hlc)
        ..add(tripHlc);
      if (!isDeleted && !dismissed) liveGroceryItems++;
      groceryItems.add(GroceryItemsCompanion(
        id: Value(g['id'] as String),
        name: Value(g['name'] as String),
        aisle: Value(
            _enum(GroceryAisleDb.values, g['aisle'], GroceryAisleDb.other)),
        checked: Value(g['checked'] as bool? ?? false),
        dismissed: Value(dismissed),
        tripHlc: Value(tripHlc),
        tripNodeId: Value(g['tripNodeId'] as String?),
        manual: Value(g['manual'] as bool? ?? false),
        sourceRecipeId: Value(g['sourceRecipeId'] as String?),
        createdAt: Value(DateTime.parse(g['createdAt'] as String)),
        hlc: Value(hlc),
        nodeId: Value(g['nodeId'] as String?),
        isDeleted: Value(isDeleted),
      ));
    }

    final foodUsages = <FoodUsagesCompanion>[];
    for (final u in _section(raw, 'foodUsages')) {
      foodUsages.add(FoodUsagesCompanion(
        identityKey: Value(u['identityKey'] as String),
        foodKind:
            Value(_enum(FoodKindDb.values, u['foodKind'], FoodKindDb.quick)),
        usdaFdcId: Value(u['usdaFdcId'] as int?),
        customFoodId: Value(u['customFoodId'] as String?),
        label: Value(u['label'] as String),
        qty: Value((u['qty'] as num).toDouble()),
        unitLabel: Value(u['unitLabel'] as String),
        grams: Value(_d(u['grams'])),
        kcal: Value(_d(u['kcal'])),
        proteinG: Value(_d(u['proteinG'])),
        carbG: Value(_d(u['carbG'])),
        fatG: Value(_d(u['fatG'])),
        useCount: Value(u['useCount'] as int? ?? 1),
        at: Value(DateTime.parse(u['at'] as String)),
        hidden: Value(u['hidden'] as bool? ?? false),
      ));
    }

    TargetsCompanion? targets;
    final rawTargets = raw['targets'];
    if (rawTargets is Map<String, dynamic> && rawTargets.isNotEmpty) {
      targets = TargetsCompanion(
        id: const Value(1),
        kcal: Value(_d(rawTargets['kcal'])),
        proteinG: Value(_d(rawTargets['proteinG'])),
        carbG: Value(_d(rawTargets['carbG'])),
        fatG: Value(_d(rawTargets['fatG'])),
        kcalRole: Value(rawTargets['kcalRole'] as String?),
        proteinRole: Value(rawTargets['proteinRole'] as String?),
        carbRole: Value(rawTargets['carbRole'] as String?),
        fatRole: Value(rawTargets['fatRole'] as String?),
      );
    }

    String? syncHlc;
    String? sourceNodeId;
    final rawSync = raw['syncState'];
    if (rawSync is Map<String, dynamic>) {
      syncHlc = rawSync['hlc'] as String?;
      sourceNodeId = rawSync['nodeId'] as String?;
    }

    return _CrdtBackupPayload(
      customFoods: customFoods,
      diaryEntries: diaryEntries,
      savedMeals: savedMeals,
      savedMealItems: savedMealItems,
      recipes: recipes,
      recipeIngredients: recipeIngredients,
      planEntries: planEntries,
      groceryItems: groceryItems,
      foodUsages: foodUsages,
      targets: targets,
      syncHlc: syncHlc,
      sourceNodeId: sourceNodeId,
      allRowHlcs: allRowHlcs,
      liveTableCounts: {
        'customFoods': liveCustomFoods,
        'diaryEntries': diaryEntries.length,
        'savedMeals': liveSavedMeals,
        'recipes': liveRecipes,
        'planEntries': livePlanEntries,
        'groceryItems': liveGroceryItems,
        'foodUsages': foodUsages.length,
      },
    );
  }

  static List<Map<String, dynamic>> _section(
      Map<String, dynamic> raw, String key) {
    final v = raw[key];
    if (v == null) return const [];
    if (v is! List) {
      throw FormatException("backup section '$key' is not a list");
    }
    return [
      for (final item in v)
        if (item is Map<String, dynamic>)
          item
        else if (item is Map)
          Map<String, dynamic>.from(item)
        else
          throw FormatException("backup section '$key' contains non-object"),
    ];
  }

  static double? _d(Object? v) => (v as num?)?.toDouble();

  static T _enum<T extends Enum>(List<T> values, Object? raw, T fallback) {
    if (raw is String) {
      return values.firstWhere((e) => e.name == raw, orElse: () => fallback);
    }
    if (raw is int && raw >= 0 && raw < values.length) {
      return values[raw];
    }
    return fallback;
  }
}
