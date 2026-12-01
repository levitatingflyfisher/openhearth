import 'dart:convert';

import 'package:crdt/crdt.dart';
import 'package:drift/drift.dart';
import 'package:peckish/core/storage/app_database.dart';
import 'package:peckish/features/sync/data/sync_clock.dart';

/// Result of a bounded tombstone compaction pass on [SyncEngine].
class TombstoneCompactionResult {
  const TombstoneCompactionResult({
    required this.cutoff,
    required this.prunedByTable,
  });

  /// Tombstones with HLC timestamps strictly earlier than this UTC instant
  /// were eligible for pruning.
  final DateTime cutoff;

  /// Number of physically deleted tombstone rows per SQLite table name.
  final Map<String, int> prunedByTable;

  int get totalPruned =>
      prunedByTable.values.fold(0, (sum, count) => sum + count);
}

/// The payload exchanged between two Peckish households during a sync.
///
/// `data` carries the household-shared sections (custom foods, saved meals +
/// items, recipes + ingredients, plan entries, grocery items) as raw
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

  /// Default retention window before tombstones become eligible for physical
  /// deletion via [compactTombstones]. Thirty days covers typical offline
  /// household sync intervals while keeping sync snapshots bounded over years
  /// of use. Devices offline longer than the retention window should restore
  /// from an encrypted backup or re-pair cleanly.
  static const Duration defaultTombstoneRetention = Duration(days: 30);

  /// Default per-run cap on deleted rows during [compactTombstones] so a large
  /// historical backlog never stalls SQLite or the UI.
  static const int defaultCompactionBatchLimit = 500;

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
              'barcode': r.barcode,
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
                    ..._meta(i.hlc, i.nodeId, i.isDeleted),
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
                    ..._meta(i.hlc, i.nodeId, i.isDeleted),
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
              'dismissed': r.dismissed,
              'tripHlc': r.tripHlc,
              'tripNodeId': r.tripNodeId,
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
      await run(_db.savedMealItems);
      await run(_db.recipes);
      await run(_db.recipeIngredients);
      await run(_db.planEntries);
      await run(_db.groceryItems);
    });
    return stamped;
  }

  /// Physically prunes expired tombstones (`is_deleted = 1`) whose HLC
  /// timestamp is strictly older than `(now ?? DateTime.now()) - retention`,
  /// up to [maxRows] total rows across all synced tables.
  ///
  /// Live rows, unstamped rows, malformed HLCs, and tombstones within the
  /// retention window are never pruned. Child tables are compacted before
  /// parent tables, and a tombstoned parent is skipped if any child row still
  /// references it so SQLite foreign-key constraints are always respected.
  Future<TombstoneCompactionResult> compactTombstones({
    DateTime? now,
    Duration retention = defaultTombstoneRetention,
    int maxRows = defaultCompactionBatchLimit,
  }) async {
    if (retention.isNegative) {
      throw ArgumentError.value(
          retention, 'retention', 'Retention duration must be non-negative');
    }
    if (maxRows < 0) {
      throw ArgumentError.value(
          maxRows, 'maxRows', 'Batch limit must be non-negative');
    }
    final cutoff = (now ?? DateTime.now()).toUtc().subtract(retention);
    final prunedByTable = <String, int>{};
    var remaining = maxRows;

    Future<void> pruneTable(
      TableInfo table, {
      TableInfo? referencingChildTable,
      String? childForeignKeyColumn,
    }) async {
      if (remaining <= 0) {
        prunedByTable[table.actualTableName] = 0;
        return;
      }
      final candidates = await _db
          .customSelect(
            'SELECT id, hlc FROM ${table.actualTableName} '
            'WHERE is_deleted = 1 AND hlc IS NOT NULL',
          )
          .get();
      if (candidates.isEmpty) {
        prunedByTable[table.actualTableName] = 0;
        return;
      }

      Set<String> protectedParentIds = const {};
      if (referencingChildTable != null && childForeignKeyColumn != null) {
        final refs = await _db
            .customSelect(
              'SELECT DISTINCT $childForeignKeyColumn AS pid '
              'FROM ${referencingChildTable.actualTableName}',
            )
            .get();
        protectedParentIds = {
          for (final r in refs) ?r.readNullable<String>('pid'),
        };
      }

      final toDelete = <String>[];
      for (final row in candidates) {
        if (toDelete.length >= remaining) break;
        final id = row.read<String>('id');
        if (protectedParentIds.contains(id)) continue;
        final rawHlc = row.readNullable<String>('hlc');
        if (rawHlc == null || rawHlc.isEmpty) continue;
        final Hlc parsed;
        try {
          parsed = Hlc.parse(rawHlc);
        } catch (_) {
          continue;
        }
        if (parsed.dateTime.isBefore(cutoff)) {
          toDelete.add(id);
        }
      }

      if (toDelete.isEmpty) {
        prunedByTable[table.actualTableName] = 0;
        return;
      }

      await _db.batch((b) {
        for (var i = 0; i < toDelete.length; i += _sqlInChunkSize) {
          final end = (i + _sqlInChunkSize < toDelete.length)
              ? i + _sqlInChunkSize
              : toDelete.length;
          final chunk = toDelete.sublist(i, end);
          final placeholders = List.filled(chunk.length, '?').join(', ');
          b.customStatement(
            'DELETE FROM ${table.actualTableName} WHERE id IN ($placeholders)',
            chunk,
          );
        }
      });
      _db.markTablesUpdated({table});
      prunedByTable[table.actualTableName] = toDelete.length;
      remaining -= toDelete.length;
    }

    await _db.transaction(() async {
      await pruneTable(_db.savedMealItems);
      await pruneTable(
        _db.savedMeals,
        referencingChildTable: _db.savedMealItems,
        childForeignKeyColumn: 'meal_id',
      );
      await pruneTable(_db.recipeIngredients);
      await pruneTable(
        _db.recipes,
        referencingChildTable: _db.recipeIngredients,
        childForeignKeyColumn: 'recipe_id',
      );
      await pruneTable(_db.customFoods);
      await pruneTable(_db.planEntries);
      await pruneTable(_db.groceryItems);
    });

    return TombstoneCompactionResult(
      cutoff: cutoff,
      prunedByTable: prunedByTable,
    );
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

  /// Batched section applier for parent + child CRDT tables
  /// (`savedMeals` + `savedMealItems`, `recipes` + `recipeIngredients`).
  ///
  /// Parents and children merge independently by per-row HLC so a concurrent
  /// parent edit (rename, instructions) and child edit (add/edit/remove an
  /// ingredient or item) on two devices both survive. Falls back to wholesale
  /// child replacement only when receiving a legacy peer payload whose child
  /// rows carry no per-child sync metadata.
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
      Map<String, dynamic> item, {
      String? fallbackHlc,
      String? fallbackNodeId,
    }) toChildCompanion,
  }) async {
    final remoteRows = _rows(section).toList();
    if (remoteRows.isEmpty) return 0;

    final localParentHlcs = await _prefetchHlcs(table);
    final localChildHlcs = await _prefetchHlcs(childTable);
    final parentsToUpsert = <Insertable<R>>[];
    final childrenToUpsert = <Insertable<CR>>[];
    final legacyWholesaleParentIds = <String>[];
    var applied = 0;

    for (final row in remoteRows) {
      final id = row['id'] as String?;
      if (id == null) continue;
      final remoteParentHlc = row['hlc'] as String?;
      final remoteParentNodeId = row['nodeId'] as String?;
      final localParentExists = localParentHlcs.containsKey(id);
      final parentWins = _wins(
        remoteParentHlc,
        localParentExists ? localParentHlcs[id] : null,
        localParentExists,
      );
      if (parentWins) {
        localParentHlcs[id] = remoteParentHlc;
        parentsToUpsert.add(toCompanion(id, row));
        applied++;
      }

      if (!localParentExists && !parentWins) {
        continue;
      }

      final remoteChildren = _rows(row[childrenKey]).toList();
      final hasChildSyncMeta = remoteChildren.any(
        (c) => c.containsKey('hlc') || c.containsKey('isDeleted'),
      );

      if (hasChildSyncMeta) {
        for (final item in remoteChildren) {
          final childId = item['id'] as String?;
          if (childId == null) continue;
          final remoteChildHlc = item['hlc'] as String?;
          final localChildExists = localChildHlcs.containsKey(childId);
          if (!_wins(
            remoteChildHlc,
            localChildExists ? localChildHlcs[childId] : null,
            localChildExists,
          )) {
            continue;
          }
          localChildHlcs[childId] = remoteChildHlc;
          childrenToUpsert.add(
            toChildCompanion(
              id,
              childId,
              item,
              fallbackHlc: remoteParentHlc,
              fallbackNodeId: remoteParentNodeId,
            ),
          );
          applied++;
        }
      } else if (parentWins && remoteChildren.isNotEmpty) {
        // Legacy peer without per-child HLC columns: replace children under
        // the winning parent.
        legacyWholesaleParentIds.add(id);
        for (var idx = 0; idx < remoteChildren.length; idx++) {
          final item = remoteChildren[idx];
          final childId = item['id'] as String? ?? '${id}_${idx}_i';
          localChildHlcs[childId] = remoteParentHlc;
          childrenToUpsert.add(
            toChildCompanion(
              id,
              childId,
              item,
              fallbackHlc: remoteParentHlc,
              fallbackNodeId: remoteParentNodeId,
            ),
          );
        }
      }
    }

    if (parentsToUpsert.isEmpty &&
        childrenToUpsert.isEmpty &&
        legacyWholesaleParentIds.isEmpty) {
      return 0;
    }

    await _db.batch((b) {
      if (parentsToUpsert.isNotEmpty) {
        b.insertAllOnConflictUpdate(table, parentsToUpsert);
      }
      for (var i = 0; i < legacyWholesaleParentIds.length; i += _sqlInChunkSize) {
        final end = (i + _sqlInChunkSize < legacyWholesaleParentIds.length)
            ? i + _sqlInChunkSize
            : legacyWholesaleParentIds.length;
        final chunk = legacyWholesaleParentIds.sublist(i, end);
        b.deleteWhere(childTable, (_) => parentColumn.isIn(chunk));
      }
      if (childrenToUpsert.isNotEmpty) {
        b.insertAllOnConflictUpdate(childTable, childrenToUpsert);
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
          barcode: Value(row['barcode'] as String?),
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
        toChildCompanion: (
          parentId,
          childId,
          item, {
          String? fallbackHlc,
          String? fallbackNodeId,
        }) =>
            SavedMealItemsCompanion(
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
          hlc: Value(item.containsKey('hlc')
              ? item['hlc'] as String?
              : fallbackHlc),
          nodeId: Value(item.containsKey('nodeId')
              ? item['nodeId'] as String?
              : fallbackNodeId),
          isDeleted: Value(item['isDeleted'] as bool? ?? false),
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
        toChildCompanion: (
          parentId,
          childId,
          item, {
          String? fallbackHlc,
          String? fallbackNodeId,
        }) =>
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
          hlc: Value(item.containsKey('hlc')
              ? item['hlc'] as String?
              : fallbackHlc),
          nodeId: Value(item.containsKey('nodeId')
              ? item['nodeId'] as String?
              : fallbackNodeId),
          isDeleted: Value(item['isDeleted'] as bool? ?? false),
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

  /// Applies grocery rows with independent LWW domains:
  /// - plan/item fields (`name`, `aisle`, `manual`, `sourceRecipeId`,
  ///   `createdAt`, `isDeleted`, `hlc`, `nodeId`) merge by `hlc`;
  /// - shopping-trip fields (`checked`, `dismissed`, `tripHlc`, `tripNodeId`)
  ///   merge independently by `tripHlc`, so a peer regenerating the plan never
  ///   un-checks or resurrects an item checked off or dismissed at the store.
  Future<int> _applyGroceryItems(Object? section) async {
    final remoteRows = _rows(section).toList();
    if (remoteRows.isEmpty) return 0;

    final existingRows = await _db.select(_db.groceryItems).get();
    final localById = <String, GroceryItemRow>{
      for (final r in existingRows) r.id: r,
    };
    final toUpsert = <GroceryItemsCompanion>[];

    for (final row in remoteRows) {
      final id = row['id'] as String?;
      if (id == null) continue;

      final remoteName = row['name'] as String? ?? '';
      final remoteAisle = _enumIndex(
          GroceryAisleDb.values, row['aisle'], GroceryAisleDb.other);
      final remoteManual = row['manual'] as bool? ?? false;
      final remoteSourceRecipeId = row['sourceRecipeId'] as String?;
      final remoteCreatedAt = _date(row['createdAt']);
      final remoteHlc = row['hlc'] as String?;
      final remoteNodeId = row['nodeId'] as String?;
      final remoteIsDeleted = row['isDeleted'] as bool? ?? false;

      final hasTripFields =
          row.containsKey('tripHlc') || row.containsKey('dismissed');
      final remoteChecked = row['checked'] as bool? ?? false;
      final remoteDismissed = row['dismissed'] as bool? ?? false;
      final remoteTripHlc = row['tripHlc'] as String?;
      final remoteTripNodeId = row['tripNodeId'] as String?;

      final local = localById[id];
      if (local == null) {
        final merged = GroceryItemRow(
          id: id,
          name: remoteName,
          aisle: remoteAisle,
          checked: remoteChecked,
          dismissed: remoteDismissed,
          tripHlc: remoteTripHlc,
          tripNodeId: remoteTripNodeId,
          manual: remoteManual,
          sourceRecipeId: remoteSourceRecipeId,
          createdAt: remoteCreatedAt,
          hlc: remoteHlc,
          nodeId: remoteNodeId,
          isDeleted: remoteIsDeleted,
        );
        localById[id] = merged;
        toUpsert.add(_groceryCompanion(merged));
        continue;
      }

      final planWins = _wins(remoteHlc, local.hlc, true);
      final bool tripWins;
      if (hasTripFields) {
        if (remoteTripHlc != null && remoteTripHlc.isNotEmpty) {
          final localHasTrip =
              local.tripHlc != null && local.tripHlc!.isNotEmpty;
          tripWins = _wins(remoteTripHlc, local.tripHlc, localHasTrip);
        } else {
          tripWins = false;
        }
      } else {
        // Legacy v5 peer without tripHlc/dismissed fields.
        final localHasTrip = local.tripHlc != null && local.tripHlc!.isNotEmpty;
        tripWins =
            localHasTrip ? _wins(remoteHlc, local.tripHlc, true) : planWins;
      }

      if (!planWins && !tripWins) continue;

      final merged = GroceryItemRow(
        id: id,
        name: planWins ? remoteName : local.name,
        aisle: planWins ? remoteAisle : local.aisle,
        checked: tripWins ? remoteChecked : local.checked,
        dismissed: tripWins
            ? (hasTripFields ? remoteDismissed : local.dismissed)
            : local.dismissed,
        tripHlc: tripWins
            ? (hasTripFields ? remoteTripHlc : remoteHlc)
            : local.tripHlc,
        tripNodeId: tripWins
            ? (hasTripFields ? remoteTripNodeId : remoteNodeId)
            : local.tripNodeId,
        manual: planWins ? remoteManual : local.manual,
        sourceRecipeId:
            planWins ? remoteSourceRecipeId : local.sourceRecipeId,
        createdAt: planWins ? remoteCreatedAt : local.createdAt,
        hlc: planWins ? remoteHlc : local.hlc,
        nodeId: planWins ? remoteNodeId : local.nodeId,
        isDeleted: planWins ? remoteIsDeleted : local.isDeleted,
      );
      localById[id] = merged;
      toUpsert.add(_groceryCompanion(merged));
    }

    if (toUpsert.isNotEmpty) {
      await _db.batch((b) {
        b.insertAllOnConflictUpdate(_db.groceryItems, toUpsert);
      });
    }
    return toUpsert.length;
  }

  static GroceryItemsCompanion _groceryCompanion(GroceryItemRow r) =>
      GroceryItemsCompanion(
        id: Value(r.id),
        name: Value(r.name),
        aisle: Value(r.aisle),
        checked: Value(r.checked),
        dismissed: Value(r.dismissed),
        tripHlc: Value(r.tripHlc),
        tripNodeId: Value(r.tripNodeId),
        manual: Value(r.manual),
        sourceRecipeId: Value(r.sourceRecipeId),
        createdAt: Value(r.createdAt),
        hlc: Value(r.hlc),
        nodeId: Value(r.nodeId),
        isDeleted: Value(r.isDeleted),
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
