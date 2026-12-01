import 'package:drift/drift.dart';

import 'package:peckish/core/storage/app_database.dart';
import 'package:peckish/features/diary/domain/diary_entry.dart';
import 'package:peckish/features/food/domain/macro_set.dart';
import 'package:peckish/features/recipes/domain/recipe.dart';
import 'package:peckish/features/sync/data/sync_clock.dart';

/// The recipe box: full CRUD with per-ingredient CRDT stamps and tombstones so
/// concurrent recipe metadata edits and ingredient edits merge cleanly across
/// household devices instead of clobbering one another.
class RecipeRepository {
  RecipeRepository(this._db);

  final AppDatabase _db;

  SyncClock get _clock => SyncClock.of(_db);

  Future<void> create(Recipe recipe) async {
    final s = await _clock.stamp();
    final row = _recipeRow(recipe).copyWith(
      hlc: Value(s.hlc),
      nodeId: Value(s.nodeId),
      isDeleted: const Value(false),
    );
    await _db.transaction(() async {
      await _db.into(_db.recipes).insert(row);
      await _upsertIngredients(
        recipe.id,
        recipe.ingredients,
        stamp: s,
        existingById: const {},
      );
    });
  }

  Future<void> update(Recipe recipe) async {
    final s = await _clock.stamp();
    await _db.transaction(() async {
      final existingParent = await (_db.select(_db.recipes)
            ..where((r) => r.id.equals(recipe.id)))
          .getSingleOrNull();
      final parentChanged = existingParent == null ||
          existingParent.isDeleted ||
          existingParent.hlc == null ||
          !_sameParentFields(existingParent, recipe);
      if (parentChanged) {
        final row = _recipeRow(recipe).copyWith(
          hlc: Value(s.hlc),
          nodeId: Value(s.nodeId),
          isDeleted: const Value(false),
        );
        await _db.into(_db.recipes).insertOnConflictUpdate(row);
      }

      final existingChildren = await (_db.select(_db.recipeIngredients)
            ..where((i) => i.recipeId.equals(recipe.id)))
          .get();
      final existingById = {for (final c in existingChildren) c.id: c};
      final incomingIds = {for (final item in recipe.ingredients) item.id};

      await _upsertIngredients(
        recipe.id,
        recipe.ingredients,
        stamp: s,
        existingById: existingById,
      );

      for (final child in existingChildren) {
        if (!child.isDeleted && !incomingIds.contains(child.id)) {
          await (_db.update(_db.recipeIngredients)
                ..where((i) => i.id.equals(child.id)))
              .write(RecipeIngredientsCompanion(
            isDeleted: const Value(true),
            hlc: Value(s.hlc),
            nodeId: Value(s.nodeId),
          ));
        }
      }
    });
  }

  Future<void> setArchived(String id, {required bool archived}) async {
    final s = await _clock.stamp();
    await (_db.update(_db.recipes)..where((r) => r.id.equals(id)))
        .write(RecipesCompanion(
      archived: Value(archived),
      hlc: Value(s.hlc),
      nodeId: Value(s.nodeId),
    ));
  }

  Future<void> delete(String id) async {
    final s = await _clock.stamp();
    await _db.transaction(() async {
      await (_db.update(_db.recipeIngredients)
            ..where((i) => i.recipeId.equals(id) & i.isDeleted.equals(false)))
          .write(RecipeIngredientsCompanion(
        isDeleted: const Value(true),
        hlc: Value(s.hlc),
        nodeId: Value(s.nodeId),
      ));
      await (_db.update(_db.recipes)..where((r) => r.id.equals(id)))
          .write(RecipesCompanion(
        isDeleted: const Value(true),
        hlc: Value(s.hlc),
        nodeId: Value(s.nodeId),
      ));
    });
  }

  /// Undo for [delete]: restores the recipe and its ingredients with a fresh
  /// stamp so the restore wins the household merge over the tombstone.
  Future<void> restore(Recipe recipe) async {
    final s = await _clock.stamp();
    final row = _recipeRow(recipe).copyWith(
      hlc: Value(s.hlc),
      nodeId: Value(s.nodeId),
      isDeleted: const Value(false),
    );
    await _db.transaction(() async {
      await _db.into(_db.recipes).insertOnConflictUpdate(row);
      final incomingIds = {for (final item in recipe.ingredients) item.id};
      for (final (index, item) in recipe.ingredients.indexed) {
        await _db.into(_db.recipeIngredients).insertOnConflictUpdate(
              _ingredientCompanion(recipe.id, index, item, s),
            );
      }
      final existingChildren = await (_db.select(_db.recipeIngredients)
            ..where((i) => i.recipeId.equals(recipe.id)))
          .get();
      for (final child in existingChildren) {
        if (!child.isDeleted && !incomingIds.contains(child.id)) {
          await (_db.update(_db.recipeIngredients)
                ..where((i) => i.id.equals(child.id)))
              .write(RecipeIngredientsCompanion(
            isDeleted: const Value(true),
            hlc: Value(s.hlc),
            nodeId: Value(s.nodeId),
          ));
        }
      }
    });
  }

  Future<Recipe?> byId(String id) async {
    final row = await (_db.select(_db.recipes)
          ..where((r) => r.id.equals(id) & r.isDeleted.equals(false)))
        .getSingleOrNull();
    if (row == null) return null;
    final items = await (_db.select(_db.recipeIngredients)
          ..where((i) => i.recipeId.equals(id) & i.isDeleted.equals(false))
          ..orderBy([(i) => OrderingTerm.asc(i.position)]))
        .get();
    return _toDomain(row, items);
  }

  Future<List<Recipe>> getAll({bool includeArchived = false}) async {
    final q = _db.select(_db.recipes)
      ..where((r) => r.isDeleted.equals(false))
      ..orderBy([(r) => OrderingTerm.asc(r.title)]);
    if (!includeArchived) q.where((r) => r.archived.equals(false));
    final rows = await q.get();
    final items = await (_db.select(_db.recipeIngredients)
          ..where((i) => i.isDeleted.equals(false))
          ..orderBy([(i) => OrderingTerm.asc(i.position)]))
        .get();
    final byRecipe = <String, List<RecipeIngredientRow>>{};
    for (final i in items) {
      byRecipe.putIfAbsent(i.recipeId, () => []).add(i);
    }
    return [
      for (final r in rows) _toDomain(r, byRecipe[r.id] ?? const []),
    ];
  }

  Stream<List<Recipe>> watchAll() => _db
      .customSelect(
        'SELECT 1',
        readsFrom: {_db.recipes, _db.recipeIngredients},
      )
      .watch()
      .asyncMap((_) => getAll());

  Future<void> _upsertIngredients(
    String recipeId,
    List<RecipeIngredient> items, {
    required ({String hlc, String nodeId}) stamp,
    required Map<String, RecipeIngredientRow> existingById,
  }) async {
    for (final (index, item) in items.indexed) {
      final existing = existingById[item.id];
      if (existing != null &&
          !existing.isDeleted &&
          existing.hlc != null &&
          _sameIngredientFields(existing, index, item)) {
        continue;
      }
      await _db.into(_db.recipeIngredients).insertOnConflictUpdate(
            _ingredientCompanion(recipeId, index, item, stamp),
          );
    }
  }

  static RecipeIngredientsCompanion _ingredientCompanion(
    String recipeId,
    int position,
    RecipeIngredient item,
    ({String hlc, String nodeId}) stamp,
  ) =>
      RecipeIngredientsCompanion(
        id: Value(item.id),
        recipeId: Value(recipeId),
        position: Value(position),
        line: Value(item.text),
        foodKind: Value(item.food == null
            ? null
            : FoodKindDb.values[item.food!.kind.index]),
        usdaFdcId: Value(item.food?.usdaFdcId),
        customFoodId: Value(item.food?.customFoodId),
        grams: Value(item.grams),
        kcal: Value(item.macros?.kcal),
        proteinG: Value(item.macros?.proteinG),
        carbG: Value(item.macros?.carbG),
        fatG: Value(item.macros?.fatG),
        hlc: Value(stamp.hlc),
        nodeId: Value(stamp.nodeId),
        isDeleted: const Value(false),
      );

  static bool _sameParentFields(RecipeRow existing, Recipe recipe) =>
      existing.title == recipe.title &&
      existing.servings == recipe.servings &&
      existing.sourceUrl == recipe.sourceUrl &&
      existing.instructions == recipe.instructions &&
      existing.declaredKcal == recipe.declaredPerServing?.kcal &&
      existing.declaredProteinG == recipe.declaredPerServing?.proteinG &&
      existing.declaredCarbG == recipe.declaredPerServing?.carbG &&
      existing.declaredFatG == recipe.declaredPerServing?.fatG &&
      existing.archived == recipe.archived;

  static bool _sameIngredientFields(
    RecipeIngredientRow existing,
    int position,
    RecipeIngredient item,
  ) =>
      existing.position == position &&
      existing.line == item.text &&
      existing.foodKind ==
          (item.food == null
              ? null
              : FoodKindDb.values[item.food!.kind.index]) &&
      existing.usdaFdcId == item.food?.usdaFdcId &&
      existing.customFoodId == item.food?.customFoodId &&
      existing.grams == item.grams &&
      existing.kcal == item.macros?.kcal &&
      existing.proteinG == item.macros?.proteinG &&
      existing.carbG == item.macros?.carbG &&
      existing.fatG == item.macros?.fatG;

  static RecipesCompanion _recipeRow(Recipe r) => RecipesCompanion(
        id: Value(r.id),
        title: Value(r.title),
        servings: Value(r.servings),
        sourceUrl: Value(r.sourceUrl),
        instructions: Value(r.instructions),
        declaredKcal: Value(r.declaredPerServing?.kcal),
        declaredProteinG: Value(r.declaredPerServing?.proteinG),
        declaredCarbG: Value(r.declaredPerServing?.carbG),
        declaredFatG: Value(r.declaredPerServing?.fatG),
        createdAt: Value(r.createdAt),
        archived: Value(r.archived),
      );

  static Recipe _toDomain(RecipeRow r, List<RecipeIngredientRow> items) {
    final declared = MacroSet(
      kcal: r.declaredKcal,
      proteinG: r.declaredProteinG,
      carbG: r.declaredCarbG,
      fatG: r.declaredFatG,
    );
    final declaredEmpty = declared.kcal == null &&
        declared.proteinG == null &&
        declared.carbG == null &&
        declared.fatG == null;
    return Recipe(
      id: r.id,
      title: r.title,
      servings: r.servings,
      sourceUrl: r.sourceUrl,
      instructions: r.instructions,
      declaredPerServing: declaredEmpty ? null : declared,
      createdAt: r.createdAt,
      archived: r.archived,
      ingredients: [
        for (final i in items)
          RecipeIngredient(
            id: i.id,
            text: i.line,
            food: switch (i.foodKind) {
              null => null,
              FoodKindDb.usda => FoodRef.usda(i.usdaFdcId!),
              FoodKindDb.custom => FoodRef.custom(i.customFoodId!),
              FoodKindDb.quick => const FoodRef.quick(),
            },
            grams: i.grams,
            macros: (i.kcal == null &&
                    i.proteinG == null &&
                    i.carbG == null &&
                    i.fatG == null)
                ? null
                : MacroSet(
                    kcal: i.kcal,
                    proteinG: i.proteinG,
                    carbG: i.carbG,
                    fatG: i.fatG,
                  ),
          ),
      ],
    );
  }
}
