import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:peckish/core/storage/app_database.dart';
import 'package:peckish/features/sync/data/sync_clock.dart';

/// The payload exchanged between two Peckish households during a sync.
///
/// `data` carries the five household-SHARED sections (custom foods, saved
/// meals + items, recipes + ingredients, plan entries, grocery items) as raw
/// storage-shaped rows with their sync metadata. The diary and targets are
/// NEVER here: the kitchen is shared, the plate is yours.
class SyncChangeset {
  /// Version of the PAYLOAD semantics (row shapes, units, enum indexes).
  /// Distinct from SyncCodec.protocolVersion, which covers only the crypto
  /// wire. Bump when payload meaning changes so an older peer refuses the
  /// merge instead of silently misreading it.
  static const int currentPayloadSchemaVersion = 1;

  final String senderNodeId;
  final String senderHlc;
  final Map<String, dynamic> data;
  final int payloadSchemaVersion;

  const SyncChangeset({
    required this.senderNodeId,
    required this.senderHlc,
    required this.data,
    this.payloadSchemaVersion = currentPayloadSchemaVersion,
  });

  Map<String, dynamic> toJson() => {
        'senderNodeId': senderNodeId,
        'senderHlc': senderHlc,
        'data': data,
        'payloadSchemaVersion': payloadSchemaVersion,
      };

  factory SyncChangeset.fromJson(Map<String, dynamic> json) => SyncChangeset(
        senderNodeId: json['senderNodeId'] as String? ?? '',
        senderHlc: json['senderHlc'] as String? ?? '',
        data: json['data'] as Map<String, dynamic>? ?? {},
        payloadSchemaVersion: json['payloadSchemaVersion'] as int? ?? 1,
      );

  String toJsonString() => jsonEncode(toJson());

  factory SyncChangeset.fromJsonString(String s) =>
      SyncChangeset.fromJson(json.decode(s) as Map<String, dynamic>);
}

/// Result of applying a remote changeset.
class MergeResult {
  final int recordsApplied;
  final String? error;

  const MergeResult({required this.recordsApplied, this.error});

  bool get isSuccess => error == null;
}

/// Builds and applies [SyncChangeset]s with per-row last-write-wins by HLC.
///
/// The LWW rule, in one sentence: a remote row is applied only when there is
/// no local row with that id, or when the remote stamp compares strictly
/// greater than the local one, so a stale peer can neither clobber a newer
/// edit nor resurrect a newer tombstone (the StillLife sev-8 lesson, baked
/// in from day one here).
class SyncEngine {
  SyncEngine(this._db);

  final AppDatabase _db;

  SyncClock get _clock => SyncClock.of(_db);

  static const int _sqlInChunkSize = 500;

  // ── Build ────────────────────────────────────────────────────────────────

  Future<SyncChangeset> buildChangeset() async {
    final nodeId = await _clock.nodeId();
    final hlc = await _clock.next();

    final customFoods = await _db.select(_db.customFoods).get();
    final meals = await _db.select(_db.savedMeals).get();
    final mealItems = await _db.select(_db.savedMealItems).get();
    final recipes = await _db.select(_db.recipes).get();
    final ingredients = await _db.select(_db.recipeIngredients).get();
    final planEntries = await _db.select(_db.planEntries).get();
    final groceryItems = await _db.select(_db.groceryItems).get();

    // Single-pass O(I) / O(G) grouping replaces O(M*I) / O(R*G) .where() scans.
    final itemsByMeal = <String, List<SavedMealItemRow>>{};
    for (final item in mealItems) {
      (itemsByMeal[item.mealId] ??= []).add(item);
    }
    final ingredientsByRecipe = <String, List<RecipeIngredientRow>>{};
    for (final ing in ingredients) {
      (ingredientsByRecipe[ing.recipeId] ??= []).add(ing);
    }

    return SyncChangeset(
      senderNodeId: nodeId,
      senderHlc: hlc,
      data: {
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
              'createdAt': r.createdAt.toIso8601String(),
              'archived': r.archived,
              ..._meta(r.hlc, r.nodeId, r.isDeleted),
            },
        ],
        'savedMeals': [
          for (final m in meals)
            {
              'id': m.id,
              'name': m.name,
              'position': m.position,
              'createdAt': m.createdAt.toIso8601String(),
              'lastUsedAt': m.lastUsedAt?.toIso8601String(),
              'archived': m.archived,
              ..._meta(m.hlc, m.nodeId, m.isDeleted),
              'items': [
                for (final i in itemsByMeal[m.id] ?? const <SavedMealItemRow>[])
                  {
                    'id': i.id,
                    'position': i.position,
                    'foodKind': i.foodKind.index,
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
              'createdAt': r.createdAt.toIso8601String(),
              'archived': r.archived,
              ..._meta(r.hlc, r.nodeId, r.isDeleted),
              'ingredients': [
                for (final i in ingredientsByRecipe[r.id] ??
                    const <RecipeIngredientRow>[])
                  {
                    'id': i.id,
                    'position': i.position,
                    'line': i.line,
                    'foodKind': i.foodKind?.index,
                    'usdaFdcId': i.usdaFdcId,
                    'customFoodId': i.customFoodId,
                    'grams': i.grams,
                    'kcal': i.kcal,
                    'proteinG': i.proteinG,
                    'carbG': i.carbG,
                    'fatG': i.fatG,
                  },
              ],
            },
        ],
        'planEntries': [
          for (final r in planEntries)
            {
              'id': r.id,
              'day': r.day,
              'slot': r.slot.index,
              'kind': r.kind.index,
              'refId': r.refId,
              'note': r.note,
              ..._meta(r.hlc, r.nodeId, r.isDeleted),
            },
        ],
        'groceryItems': [
          for (final r in groceryItems)
            {
              'id': r.id,
              'name': r.name,
              'aisle': r.aisle.index,
              'checked': r.checked,
              'manual': r.manual,
              'sourceRecipeId': r.sourceRecipeId,
              'createdAt': r.createdAt.toIso8601String(),
              ..._meta(r.hlc, r.nodeId, r.isDeleted),
            },
        ],
      },
    );
  }

  static Map<String, dynamic> _meta(
          String? hlc, String? nodeId, bool isDeleted) =>
      {'hlc': hlc, 'nodeId': nodeId, 'isDeleted': isDeleted};

  /// One-time backfill when sync is first enabled: rows written before sync
  /// existed carry no stamp and would only ever insert-if-absent on peers.
  /// Returns how many rows were stamped.
  Future<int> stampUnstamped() async {
    var stamped = 0;
    Future<void> run(TableInfo table) async {
      final rows = await _db
          .customSelect('SELECT id FROM ${table.actualTableName} '
              'WHERE hlc IS NULL')
          .get();
      if (rows.isEmpty) return;
      final stamps = <(String, String, String)>[];
      for (final row in rows) {
        final s = await _clock.stamp();
        stamps.add((s.hlc, s.nodeId, row.read<String>('id')));
      }
      await _db.batch((b) {
        for (final (hlc, nodeId, id) in stamps) {
          b.customStatement(
            'UPDATE ${table.actualTableName} SET hlc = ?, node_id = ? '
            'WHERE id = ?',
            [hlc, nodeId, id],
          );
        }
      });
      _db.markTablesUpdated({table});
      stamped += stamps.length;
    }

    await _db.transaction(() async {
      await run(_db.customFoods);
      await run(_db.savedMeals);
      await run(_db.recipes);
      await run(_db.planEntries);
      await run(_db.groceryItems);
    });
    return stamped;
  }

  // ── Apply ────────────────────────────────────────────────────────────────

  Future<MergeResult> apply(SyncChangeset remote) async {
    // Fail closed on a payload from a newer app version: its semantics may
    // have changed, and misreading them would corrupt data silently.
    // Nothing is written before this check.
    if (remote.payloadSchemaVersion >
        SyncChangeset.currentPayloadSchemaVersion) {
      return MergeResult(
        recordsApplied: 0,
        error: 'The other device runs a newer version of Peckish (sync '
            'payload v${remote.payloadSchemaVersion}, this app understands '
            'v${SyncChangeset.currentPayloadSchemaVersion}). Update this '
            'app, then sync again.',
      );
    }

    var applied = 0;
    try {
      await _db.transaction(() async {
        applied += await _applyCustomFoods(remote.data['customFoods']);
        applied += await _applySavedMeals(remote.data['savedMeals']);
        applied += await _applyRecipes(remote.data['recipes']);
        applied += await _applyPlanEntries(remote.data['planEntries']);
        applied += await _applyGroceryItems(remote.data['groceryItems']);
      });
      await _clock.merge(remote.senderHlc);
      return MergeResult(recordsApplied: applied);
    } catch (e) {
      return MergeResult(recordsApplied: 0, error: e.toString());
    }
  }

  /// The one LWW decision: apply iff no local row, or remote strictly newer.
  /// A remote row with no stamp can only ever fill a hole.
  static bool _wins(String? remoteHlc, String? localHlc, bool localExists) {
    if (!localExists) return true;
    if (remoteHlc == null || remoteHlc.isEmpty) return false;
    if (localHlc == null || localHlc.isEmpty) return true;
    return remoteHlc.compareTo(localHlc) > 0;
  }

  /// Prefetch `id -> hlc` for [table] in one query to replace N+1 lookups.
  Future<Map<String, String?>> _prefetchHlcs(TableInfo table) async {
    final rows = await _db
        .customSelect('SELECT id, hlc FROM ${table.actualTableName}')
        .get();
    return {
      for (final r in rows) r.read<String>('id'): r.readNullable<String>('hlc'),
    };
  }

  /// Batched section applier for parent-only tables: prefetches all local
  /// stamps once, filters winners in memory via [_wins], and upserts in a
  /// single [DatabaseConnectionUser.batch] call.
  Future<int> _applySection<T extends Table, R>(
    Object? section,
    TableInfo<T, R> table,
    Insertable<R> Function(String id, Map<String, dynamic> row) toCompanion,
  ) async {
    final remoteRows = _rows(section).toList();
    if (remoteRows.isEmpty) return 0;

    final localHlcs = await _prefetchHlcs(table);
    final toUpsert = <Insertable<R>>[];

    for (final row in remoteRows) {
      final id = row['id'] as String?;
      if (id == null) continue;
      final remoteHlc = row['hlc'] as String?;
      final localExists = localHlcs.containsKey(id);
      if (!_wins(remoteHlc, localExists ? localHlcs[id] : null, localExists)) {
        continue;
      }
      localHlcs[id] = remoteHlc;
      toUpsert.add(toCompanion(id, row));
    }

    if (toUpsert.isNotEmpty) {
      await _db.batch((b) {
        b.insertAllOnConflictUpdate(table, toUpsert);
      });
    }
    return toUpsert.length;
  }

  /// Batched section applier for parent + wholesale-replaced child tables
  /// (savedMeals + savedMealItems, recipes + recipeIngredients).
  Future<int> _applySectionWithChildren<T extends Table, R, C extends Table, CR>(
    Object? section,
    TableInfo<T, R> table,
    Insertable<R> Function(String id, Map<String, dynamic> row) toCompanion, {
    required String childrenKey,
    required TableInfo<C, CR> childTable,
    required GeneratedColumn<String> parentColumn,
    required Insertable<CR> Function(
      String parentId,
      String childId,
      Map<String, dynamic> item,
    ) toChildCompanion,
  }) async {
    final remoteRows = _rows(section).toList();
    if (remoteRows.isEmpty) return 0;

    final localHlcs = await _prefetchHlcs(table);
    final toUpsert = <Insertable<R>>[];
    final winningParentIds = <String>[];
    final childrenByParent = <String, List<Insertable<CR>>>{};
    var applied = 0;

    for (final row in remoteRows) {
      final id = row['id'] as String?;
      if (id == null) continue;
      final remoteHlc = row['hlc'] as String?;
      final localExists = localHlcs.containsKey(id);
      if (!_wins(remoteHlc, localExists ? localHlcs[id] : null, localExists)) {
        continue;
      }
      localHlcs[id] = remoteHlc;
      toUpsert.add(toCompanion(id, row));
      winningParentIds.add(id);
      childrenByParent[id] = [
        for (final item in _rows(row[childrenKey]))
          toChildCompanion(
            id,
            item['id'] as String? ?? '${id}_${applied}_i',
            item,
          ),
      ];
      applied++;
    }

    if (toUpsert.isEmpty) return 0;

    final childrenToInsert = <Insertable<CR>>[
      for (final list in childrenByParent.values) ...list,
    ];

    await _db.batch((b) {
      b.insertAllOnConflictUpdate(table, toUpsert);
      for (var i = 0; i < winningParentIds.length; i += _sqlInChunkSize) {
        final end = (i + _sqlInChunkSize < winningParentIds.length)
            ? i + _sqlInChunkSize
            : winningParentIds.length;
        final chunk = winningParentIds.sublist(i, end);
        b.deleteWhere(childTable, (_) => parentColumn.isIn(chunk));
      }
      if (childrenToInsert.isNotEmpty) {
        b.insertAll(childTable, childrenToInsert);
      }
    });
    return applied;
  }

  Future<int> _applyCustomFoods(Object? section) => _applySection(
        section,
        _db.customFoods,
        (id, row) => CustomFoodsCompanion(
          id: Value(id),
          name: Value(row['name'] as String? ?? ''),
          servingLabel: Value(row['servingLabel'] as String? ?? ''),
          kcal: Value(_d(row['kcal'])),
          proteinG: Value(_d(row['proteinG'])),
          carbG: Value(_d(row['carbG'])),
          fatG: Value(_d(row['fatG'])),
          createdAt: Value(_date(row['createdAt'])),
          archived: Value(row['archived'] as bool? ?? false),
          hlc: Value(row['hlc'] as String?),
          nodeId: Value(row['nodeId'] as String?),
          isDeleted: Value(row['isDeleted'] as bool? ?? false),
        ),
      );

  Future<int> _applySavedMeals(Object? section) => _applySectionWithChildren(
        section,
        _db.savedMeals,
        (id, row) => SavedMealsCompanion(
          id: Value(id),
          name: Value(row['name'] as String? ?? ''),
          position: Value(row['position'] as int? ?? 0),
          createdAt: Value(_date(row['createdAt'])),
          lastUsedAt: Value(
              row['lastUsedAt'] == null ? null : _date(row['lastUsedAt'])),
          archived: Value(row['archived'] as bool? ?? false),
          hlc: Value(row['hlc'] as String?),
          nodeId: Value(row['nodeId'] as String?),
          isDeleted: Value(row['isDeleted'] as bool? ?? false),
        ),
        childrenKey: 'items',
        childTable: _db.savedMealItems,
        parentColumn: _db.savedMealItems.mealId,
        toChildCompanion: (parentId, childId, item) => SavedMealItemsCompanion(
          id: Value(childId),
          mealId: Value(parentId),
          position: Value(item['position'] as int? ?? 0),
          foodKind: Value(_enumIndex(
              FoodKindDb.values, item['foodKind'], FoodKindDb.quick)),
          usdaFdcId: Value(item['usdaFdcId'] as int?),
          customFoodId: Value(item['customFoodId'] as String?),
          label: Value(item['label'] as String? ?? ''),
          qty: Value(_d(item['qty']) ?? 1),
          unitLabel: Value(item['unitLabel'] as String? ?? 'serving'),
          grams: Value(_d(item['grams'])),
          kcal: Value(_d(item['kcal'])),
          proteinG: Value(_d(item['proteinG'])),
          carbG: Value(_d(item['carbG'])),
          fatG: Value(_d(item['fatG'])),
        ),
      );

  Future<int> _applyRecipes(Object? section) => _applySectionWithChildren(
        section,
        _db.recipes,
        (id, row) => RecipesCompanion(
          id: Value(id),
          title: Value(row['title'] as String? ?? ''),
          servings: Value(_d(row['servings'])),
          sourceUrl: Value(row['sourceUrl'] as String?),
          instructions: Value(row['instructions'] as String? ?? ''),
          declaredKcal: Value(_d(row['declaredKcal'])),
          declaredProteinG: Value(_d(row['declaredProteinG'])),
          declaredCarbG: Value(_d(row['declaredCarbG'])),
          declaredFatG: Value(_d(row['declaredFatG'])),
          createdAt: Value(_date(row['createdAt'])),
          archived: Value(row['archived'] as bool? ?? false),
          hlc: Value(row['hlc'] as String?),
          nodeId: Value(row['nodeId'] as String?),
          isDeleted: Value(row['isDeleted'] as bool? ?? false),
        ),
        childrenKey: 'ingredients',
        childTable: _db.recipeIngredients,
        parentColumn: _db.recipeIngredients.recipeId,
        toChildCompanion: (parentId, childId, item) =>
            RecipeIngredientsCompanion(
          id: Value(childId),
          recipeId: Value(parentId),
          position: Value(item['position'] as int? ?? 0),
          line: Value(item['line'] as String? ?? ''),
          foodKind: Value(item['foodKind'] == null
              ? null
              : _enumIndex(
                  FoodKindDb.values, item['foodKind'], FoodKindDb.quick)),
          usdaFdcId: Value(item['usdaFdcId'] as int?),
          customFoodId: Value(item['customFoodId'] as String?),
          grams: Value(_d(item['grams'])),
          kcal: Value(_d(item['kcal'])),
          proteinG: Value(_d(item['proteinG'])),
          carbG: Value(_d(item['carbG'])),
          fatG: Value(_d(item['fatG'])),
        ),
      );

  Future<int> _applyPlanEntries(Object? section) => _applySection(
        section,
        _db.planEntries,
        (id, row) => PlanEntriesCompanion(
          id: Value(id),
          day: Value(row['day'] as String? ?? ''),
          slot: Value(
              _enumIndex(PlanSlotDb.values, row['slot'], PlanSlotDb.other)),
          kind: Value(
              _enumIndex(PlanKindDb.values, row['kind'], PlanKindDb.note)),
          refId: Value(row['refId'] as String?),
          note: Value(row['note'] as String?),
          hlc: Value(row['hlc'] as String?),
          nodeId: Value(row['nodeId'] as String?),
          isDeleted: Value(row['isDeleted'] as bool? ?? false),
        ),
      );

  Future<int> _applyGroceryItems(Object? section) => _applySection(
        section,
        _db.groceryItems,
        (id, row) => GroceryItemsCompanion(
          id: Value(id),
          name: Value(row['name'] as String? ?? ''),
          aisle: Value(_enumIndex(
              GroceryAisleDb.values, row['aisle'], GroceryAisleDb.other)),
          checked: Value(row['checked'] as bool? ?? false),
          manual: Value(row['manual'] as bool? ?? false),
          sourceRecipeId: Value(row['sourceRecipeId'] as String?),
          createdAt: Value(_date(row['createdAt'])),
          hlc: Value(row['hlc'] as String?),
          nodeId: Value(row['nodeId'] as String?),
          isDeleted: Value(row['isDeleted'] as bool? ?? false),
        ),
      );

  // ── Tolerant decoding ────────────────────────────────────────────────────

  static Iterable<Map<String, dynamic>> _rows(Object? section) sync* {
    if (section is! List) return;
    for (final row in section) {
      if (row is Map<String, dynamic>) {
        yield row;
      } else if (row is Map) {
        yield Map<String, dynamic>.from(row);
      }
    }
  }

  static double? _d(Object? v) => switch (v) {
        num n => n.toDouble(),
        String s => double.tryParse(s),
        _ => null,
      };

  static DateTime _date(Object? v) =>
      v is String ? (DateTime.tryParse(v) ?? DateTime(2000)) : DateTime(2000);

  /// A foreign enum index (from a hypothetical newer peer that appended a
  /// value) degrades to [fallback] instead of crashing; the version gate
  /// should catch this first, but defence in depth is cheap.
  static T _enumIndex<T extends Enum>(List<T> values, Object? raw, T fallback) {
    final i = raw is int ? raw : int.tryParse(raw?.toString() ?? '');
    return i != null && i >= 0 && i < values.length ? values[i] : fallback;
  }
}
