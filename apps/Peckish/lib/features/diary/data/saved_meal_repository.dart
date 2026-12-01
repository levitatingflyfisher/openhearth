import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import 'package:peckish/core/storage/app_database.dart';
import 'package:peckish/features/diary/data/diary_repository.dart';
import 'package:peckish/features/diary/domain/diary_entry.dart';
import 'package:peckish/features/diary/domain/saved_meal.dart';
import 'package:peckish/features/food/domain/macro_set.dart';
import 'package:peckish/features/sync/data/sync_clock.dart';

/// Staples: create a named bundle once, relog it forever in one tap.
/// Items are snapshots: deleting or editing a meal never touches diary entries
/// already logged from it. Household-shared: both meal rows and child item rows
/// carry HLC stamps and tombstones so concurrent renames and item edits merge
/// cleanly across devices.
class SavedMealRepository {
  SavedMealRepository(this._db, {String Function()? idGenerator})
      : _newId = idGenerator ?? const Uuid().v4;

  final AppDatabase _db;
  final String Function() _newId;

  SyncClock get _clock => SyncClock.of(_db);

  Future<SavedMealsCompanion> _stamp(SavedMealsCompanion row) async {
    final s = await _clock.stamp();
    return row.copyWith(hlc: Value(s.hlc), nodeId: Value(s.nodeId));
  }

  Future<void> create(SavedMeal meal) async {
    final s = await _clock.stamp();
    final row = SavedMealsCompanion(
      id: Value(meal.id),
      name: Value(meal.name),
      position: Value(meal.position),
      createdAt: Value(meal.createdAt),
      lastUsedAt: Value(meal.lastUsedAt),
      archived: Value(meal.archived),
      hlc: Value(s.hlc),
      nodeId: Value(s.nodeId),
      isDeleted: const Value(false),
    );
    await _db.transaction(() async {
      await _db.into(_db.savedMeals).insert(row);
      for (final (index, item) in meal.items.indexed) {
        await _db
            .into(_db.savedMealItems)
            .insert(_itemRow(meal.id, index, item, s));
      }
    });
  }

  Future<void> rename(String id, String name) async =>
      (_db.update(_db.savedMeals)..where((m) => m.id.equals(id)))
          .write(await _stamp(SavedMealsCompanion(name: Value(name))));

  /// Updates the staple's item list with item-level HLC stamping and
  /// tombstones so unchanged items keep their stamps and concurrent meal
  /// renames on another device are preserved on sync.
  Future<void> replaceItems(String id, List<SavedMealItem> items) async {
    final s = await _clock.stamp();
    await _db.transaction(() async {
      final existing = await (_db.select(_db.savedMealItems)
            ..where((i) => i.mealId.equals(id)))
          .get();
      final existingById = {for (final row in existing) row.id: row};
      final incomingIds = {for (final item in items) item.id};

      for (final (index, item) in items.indexed) {
        final prev = existingById[item.id];
        if (prev != null &&
            !prev.isDeleted &&
            prev.hlc != null &&
            _sameItemFields(prev, index, item)) {
          continue;
        }
        await _db
            .into(_db.savedMealItems)
            .insertOnConflictUpdate(_itemRow(id, index, item, s));
      }

      for (final row in existing) {
        if (!row.isDeleted && !incomingIds.contains(row.id)) {
          await (_db.update(_db.savedMealItems)
                ..where((i) => i.id.equals(row.id)))
              .write(SavedMealItemsCompanion(
            isDeleted: const Value(true),
            hlc: Value(s.hlc),
            nodeId: Value(s.nodeId),
          ));
        }
      }
    });
  }

  Future<void> reorder(List<String> idsInOrder) async {
    final stamps = <SavedMealsCompanion>[
      for (final _ in idsInOrder) const SavedMealsCompanion(),
    ];
    for (var i = 0; i < stamps.length; i++) {
      stamps[i] = await _stamp(stamps[i]);
    }
    await _db.transaction(() async {
      for (final (index, id) in idsInOrder.indexed) {
        await (_db.update(_db.savedMeals)..where((m) => m.id.equals(id)))
            .write(stamps[index].copyWith(position: Value(index)));
      }
    });
  }

  Future<void> setArchived(String id, {required bool archived}) async =>
      (_db.update(_db.savedMeals)..where((m) => m.id.equals(id)))
          .write(await _stamp(SavedMealsCompanion(archived: Value(archived))));

  Future<void> delete(String id) async {
    final s = await _clock.stamp();
    await _db.transaction(() async {
      await (_db.update(_db.savedMealItems)
            ..where((i) => i.mealId.equals(id) & i.isDeleted.equals(false)))
          .write(SavedMealItemsCompanion(
        isDeleted: const Value(true),
        hlc: Value(s.hlc),
        nodeId: Value(s.nodeId),
      ));
      await (_db.update(_db.savedMeals)..where((m) => m.id.equals(id)))
          .write(SavedMealsCompanion(
        isDeleted: const Value(true),
        hlc: Value(s.hlc),
        nodeId: Value(s.nodeId),
      ));
    });
  }

  Future<List<SavedMeal>> getAll({bool includeArchived = false}) async {
    final mealQ = _db.select(_db.savedMeals)
      ..where((m) => m.isDeleted.equals(false))
      ..orderBy([(m) => OrderingTerm.asc(m.position)]);
    if (!includeArchived) mealQ.where((m) => m.archived.equals(false));
    final meals = await mealQ.get();
    final items = await (_db.select(_db.savedMealItems)
          ..where((i) => i.isDeleted.equals(false))
          ..orderBy([(i) => OrderingTerm.asc(i.position)]))
        .get();
    final byMeal = <String, List<SavedMealItem>>{};
    for (final i in items) {
      byMeal.putIfAbsent(i.mealId, () => []).add(_itemDomain(i));
    }
    return [
      for (final m in meals)
        SavedMeal(
          id: m.id,
          name: m.name,
          position: m.position,
          createdAt: m.createdAt,
          lastUsedAt: m.lastUsedAt,
          archived: m.archived,
          items: byMeal[m.id] ?? const [],
        ),
    ];
  }

  Stream<List<SavedMeal>> watchAll() => _db
      .customSelect(
        'SELECT 1',
        readsFrom: {_db.savedMeals, _db.savedMealItems},
      )
      .watch()
      .asyncMap((_) => getAll());

  /// THE one-tap: copy every item into today's ledger, stamped [at]/[day],
  /// source = tap, and float the staple by stamping lastUsedAt. Goes through
  /// DiaryRepository.log — the single write path — so each item also records
  /// its regular. Returns the new entries' ids, for an Undo.
  Future<List<String>> logMeal(String id,
      {required DateTime at, required String day}) async {
    final meal =
        (await getAll(includeArchived: true)).firstWhere((m) => m.id == id);
    final diary = DiaryRepository(_db);
    final ids = <String>[];
    await _db.transaction(() async {
      for (final item in meal.items) {
        final entryId = _newId();
        ids.add(entryId);
        await diary.log(DiaryEntry(
          id: entryId,
          day: day,
          at: at,
          food: item.food,
          label: item.label,
          qty: item.qty,
          unitLabel: item.unitLabel,
          grams: item.grams,
          macros: item.macros,
          source: EntrySource.tap,
          createdAt: at,
        ));
      }
      await (_db.update(_db.savedMeals)..where((m) => m.id.equals(id)))
          .write(SavedMealsCompanion(lastUsedAt: Value(at)));
    });
    return ids;
  }

  static SavedMealItemsCompanion _itemRow(
    String mealId,
    int position,
    SavedMealItem item,
    ({String hlc, String nodeId}) stamp,
  ) =>
      SavedMealItemsCompanion(
        id: Value(item.id),
        mealId: Value(mealId),
        position: Value(position),
        foodKind: Value(FoodKindDb.values[item.food.kind.index]),
        usdaFdcId: Value(item.food.usdaFdcId),
        customFoodId: Value(item.food.customFoodId),
        label: Value(item.label),
        qty: Value(item.qty),
        unitLabel: Value(item.unitLabel),
        grams: Value(item.grams),
        kcal: Value(item.macros.kcal),
        proteinG: Value(item.macros.proteinG),
        carbG: Value(item.macros.carbG),
        fatG: Value(item.macros.fatG),
        hlc: Value(stamp.hlc),
        nodeId: Value(stamp.nodeId),
        isDeleted: const Value(false),
      );

  static bool _sameItemFields(
    SavedMealItemRow existing,
    int position,
    SavedMealItem item,
  ) =>
      existing.position == position &&
      existing.foodKind == FoodKindDb.values[item.food.kind.index] &&
      existing.usdaFdcId == item.food.usdaFdcId &&
      existing.customFoodId == item.food.customFoodId &&
      existing.label == item.label &&
      existing.qty == item.qty &&
      existing.unitLabel == item.unitLabel &&
      existing.grams == item.grams &&
      existing.kcal == item.macros.kcal &&
      existing.proteinG == item.macros.proteinG &&
      existing.carbG == item.macros.carbG &&
      existing.fatG == item.macros.fatG;

  static SavedMealItem _itemDomain(SavedMealItemRow r) => SavedMealItem(
        id: r.id,
        food: switch (r.foodKind) {
          FoodKindDb.usda => FoodRef.usda(r.usdaFdcId!),
          FoodKindDb.custom => FoodRef.custom(r.customFoodId!),
          FoodKindDb.quick => const FoodRef.quick(),
        },
        label: r.label,
        qty: r.qty,
        unitLabel: r.unitLabel,
        grams: r.grams,
        macros: MacroSet(
          kcal: r.kcal,
          proteinG: r.proteinG,
          carbG: r.carbG,
          fatG: r.fatG,
        ),
      );
}
