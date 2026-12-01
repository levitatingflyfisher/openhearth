import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import 'package:peckish/core/storage/app_database.dart';
import 'package:peckish/features/diary/domain/diary_entry.dart';
import 'package:peckish/features/groceries/domain/grocery_item.dart';
import 'package:peckish/features/plan/data/plan_repository.dart';
import 'package:peckish/features/plan/domain/plan_entry.dart';
import 'package:peckish/features/plan/domain/week.dart';
import 'package:peckish/features/recipes/data/recipe_repository.dart';
import 'package:peckish/features/sync/data/sync_clock.dart';

/// The list that writes itself. Regeneration laws:
/// - manual items ALWAYS survive;
/// - checked or dismissed items survive and are never reset or duplicated;
/// - unchecked, undismissed generated items track the current plan cleanly
///   without re-stamping unchanged rows or clobbering shopping-trip state.
///
/// Household-shared: plan-derived fields (`name`, `aisle`, `sourceRecipeId`,
/// `isDeleted`) carry `hlc`/`nodeId`, while shopping-trip actions (`checked`,
/// `dismissed`) carry an independent causal stamp (`tripHlc`/`tripNodeId`).
/// Derived rows get deterministic ids from `(weekCycle, normalizedName)` so
/// two devices regenerating the same week converge without duplicating items
/// and without letting a peer's regeneration clobber store check-offs.
class GroceryRepository {
  GroceryRepository(
    this._db, {
    String Function()? idGenerator,
    GroceryAisle Function(String)? aisleClassifier,
  })  : _newId = idGenerator ?? const Uuid().v4,
        _classifyAisle = aisleClassifier ?? classifyAisle;

  final AppDatabase _db;
  final String Function() _newId;
  final GroceryAisle Function(String) _classifyAisle;

  SyncClock get _clock => SyncClock.of(_db);

  /// Deterministic id for a plan-derived grocery line. Keyed by `(cycle,
  /// normalizedName)` when [cycle] (the week's Monday stamp) is supplied so
  /// two devices regenerating the same week converge on the same row while
  /// future weeks start a fresh shopping trip.
  static String derivedId(String normalizedName, {String? cycle}) =>
      const Uuid().v5(
        Namespace.url.value,
        cycle == null || cycle.isEmpty
            ? 'peckish:grocery:$normalizedName'
            : 'peckish:grocery:$cycle:$normalizedName',
      );

  static String? _cycleForDays(List<String> days) {
    if (days.isEmpty) return null;
    final sorted = [...days]..sort();
    final parsed = DateTime.tryParse(sorted.first);
    if (parsed == null) return sorted.first;
    return DiaryEntry.dayOf(mondayOf(parsed));
  }

  Future<void> addManual(String name) async {
    final s = await _clock.stamp();
    await _db.into(_db.groceryItems).insert(GroceryItemsCompanion(
          id: Value(_newId()),
          name: Value(name),
          aisle: Value(GroceryAisleDb.values[_classifyAisle(name).index]),
          checked: const Value(false),
          manual: const Value(true),
          createdAt: Value(DateTime.now()),
          hlc: Value(s.hlc),
          nodeId: Value(s.nodeId),
        ));
  }

  /// Adds selected ingredient [lines] (for example from the Recipe Card
  /// Scanner) directly to the grocery list, classified by [_classifyAisle]
  /// (wired to `PeckishFoodNet` in production). Marks items as manual so they
  /// survive weekly-plan regenerations, skips duplicates already on the list,
  /// and returns the inserted item ids so the caller can wire Undo.
  Future<List<String>> addRecipeIngredients(
    Iterable<String> lines, {
    String? sourceRecipeId,
  }) async {
    final s = await _clock.stamp();
    final inserted = <String>[];
    await _db.transaction(() async {
      final existing = await (_db.select(_db.groceryItems)
            ..where((g) => g.isDeleted.equals(false) & g.dismissed.equals(false)))
          .get();
      final seen = <String>{
        for (final row in existing) _normalize(row.name),
      };
      for (final raw in lines) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty) continue;
        final norm = _normalize(trimmed);
        if (norm.isEmpty || !seen.add(norm)) continue;
        final id = _newId();
        await _db.into(_db.groceryItems).insert(GroceryItemsCompanion(
              id: Value(id),
              name: Value(trimmed),
              aisle:
                  Value(GroceryAisleDb.values[_classifyAisle(trimmed).index]),
              checked: const Value(false),
              manual: const Value(true),
              sourceRecipeId: Value(sourceRecipeId),
              createdAt: Value(DateTime.now()),
              hlc: Value(s.hlc),
              nodeId: Value(s.nodeId),
            ));
        inserted.add(id);
      }
    });
    return inserted;
  }

  /// Removes a batch of grocery items by id (used by Undo after a batch
  /// ingredient add): manual rows tombstone, derived rows mark dismissed under
  /// `tripHlc` so plan regeneration never resurrects them.
  Future<void> removeIds(Iterable<String> ids) async {
    final list = ids.toList();
    if (list.isEmpty) return;
    final s = await _clock.stamp();
    await _db.transaction(() async {
      final rows = await (_db.select(_db.groceryItems)
            ..where((g) => g.id.isIn(list)))
          .get();
      final manualIds = [for (final r in rows) if (r.manual) r.id];
      final derivedIds = [for (final r in rows) if (!r.manual) r.id];
      if (manualIds.isNotEmpty) {
        await (_db.update(_db.groceryItems)
              ..where((g) => g.id.isIn(manualIds)))
            .write(GroceryItemsCompanion(
          isDeleted: const Value(true),
          hlc: Value(s.hlc),
          nodeId: Value(s.nodeId),
        ));
      }
      if (derivedIds.isNotEmpty) {
        await (_db.update(_db.groceryItems)
              ..where((g) => g.id.isIn(derivedIds)))
            .write(GroceryItemsCompanion(
          dismissed: const Value(true),
          tripHlc: Value(s.hlc),
          tripNodeId: Value(s.nodeId),
        ));
      }
    });
  }

  /// Re-insert a whole item (used by legacy v1 restore): every domain field
  /// survives as exported, and checked state receives a trip stamp so it
  /// travels across sync cleanly.
  Future<void> upsert(GroceryItem item) async {
    final s = await _clock.stamp();
    await _db.into(_db.groceryItems).insertOnConflictUpdate(
          GroceryItemsCompanion(
            id: Value(item.id),
            name: Value(item.name),
            aisle: Value(GroceryAisleDb.values[item.aisle.index]),
            checked: Value(item.checked),
            dismissed: const Value(false),
            tripHlc: Value(item.checked ? s.hlc : null),
            tripNodeId: Value(item.checked ? s.nodeId : null),
            manual: Value(item.manual),
            sourceRecipeId: Value(item.sourceRecipeId),
            createdAt: Value(item.createdAt),
            hlc: Value(s.hlc),
            nodeId: Value(s.nodeId),
            isDeleted: const Value(false),
          ),
        );
  }

  Future<void> setChecked(String id, {required bool checked}) async {
    final s = await _clock.stamp();
    await (_db.update(_db.groceryItems)..where((g) => g.id.equals(id)))
        .write(GroceryItemsCompanion(
      checked: Value(checked),
      tripHlc: Value(s.hlc),
      tripNodeId: Value(s.nodeId),
    ));
  }

  Future<void> remove(String id) async {
    final s = await _clock.stamp();
    await _db.transaction(() async {
      final row = await (_db.select(_db.groceryItems)
            ..where((g) => g.id.equals(id)))
          .getSingleOrNull();
      if (row == null) return;
      if (row.manual) {
        await (_db.update(_db.groceryItems)..where((g) => g.id.equals(id)))
            .write(GroceryItemsCompanion(
          isDeleted: const Value(true),
          hlc: Value(s.hlc),
          nodeId: Value(s.nodeId),
        ));
      } else {
        await (_db.update(_db.groceryItems)..where((g) => g.id.equals(id)))
            .write(GroceryItemsCompanion(
          dismissed: const Value(true),
          tripHlc: Value(s.hlc),
          tripNodeId: Value(s.nodeId),
        ));
      }
    });
  }

  /// Sweep the bought things off the list. Returns the ids it cleared so the
  /// Undo can hand exactly those back. Manual items tombstone; derived items
  /// mark dismissed under `tripHlc` so plan regeneration never resurrects them.
  Future<List<String>> clearChecked() async {
    final s = await _clock.stamp();
    return _db.transaction(() async {
      final rows = await (_db.select(_db.groceryItems)
            ..where((g) =>
                g.checked.equals(true) &
                g.isDeleted.equals(false) &
                g.dismissed.equals(false)))
          .get();
      if (rows.isEmpty) return const <String>[];
      final manualIds = [for (final r in rows) if (r.manual) r.id];
      final derivedIds = [for (final r in rows) if (!r.manual) r.id];
      if (manualIds.isNotEmpty) {
        await (_db.update(_db.groceryItems)
              ..where((g) => g.id.isIn(manualIds)))
            .write(GroceryItemsCompanion(
          isDeleted: const Value(true),
          hlc: Value(s.hlc),
          nodeId: Value(s.nodeId),
        ));
      }
      if (derivedIds.isNotEmpty) {
        await (_db.update(_db.groceryItems)
              ..where((g) => g.id.isIn(derivedIds)))
            .write(GroceryItemsCompanion(
          dismissed: const Value(true),
          tripHlc: Value(s.hlc),
          tripNodeId: Value(s.nodeId),
        ));
      }
      return [for (final r in rows) r.id];
    });
  }

  /// Undo for [remove] and [clearChecked]: lifts tombstones and dismissals,
  /// stamped fresh so the restore wins the household's LWW merge over the
  /// removal it undoes. Rows come back exactly as they were (checked ones
  /// still checked).
  Future<void> restore(Iterable<String> ids) async {
    final list = ids.toList();
    if (list.isEmpty) return;
    final s = await _clock.stamp();
    await _db.transaction(() async {
      final rows = await (_db.select(_db.groceryItems)
            ..where((g) => g.id.isIn(list)))
          .get();
      final manualIds = [for (final r in rows) if (r.manual) r.id];
      final derivedIds = [for (final r in rows) if (!r.manual) r.id];
      if (manualIds.isNotEmpty) {
        await (_db.update(_db.groceryItems)
              ..where((g) => g.id.isIn(manualIds)))
            .write(GroceryItemsCompanion(
          isDeleted: const Value(false),
          hlc: Value(s.hlc),
          nodeId: Value(s.nodeId),
        ));
      }
      if (derivedIds.isNotEmpty) {
        await (_db.update(_db.groceryItems)
              ..where((g) => g.id.isIn(derivedIds)))
            .write(GroceryItemsCompanion(
          isDeleted: const Value(false),
          dismissed: const Value(false),
          hlc: Value(s.hlc),
          nodeId: Value(s.nodeId),
          tripHlc: Value(s.hlc),
          tripNodeId: Value(s.nodeId),
        ));
      }
    });
  }

  Future<List<GroceryItem>> getAll() async {
    final rows = await (_db.select(_db.groceryItems)
          ..where((g) => g.isDeleted.equals(false) & g.dismissed.equals(false))
          ..orderBy([
            (g) => OrderingTerm.asc(g.aisle),
            (g) => OrderingTerm.asc(g.name),
          ]))
        .get();
    return rows.map(_toDomain).toList();
  }

  Stream<List<GroceryItem>> watchAll() =>
      (_db.select(_db.groceryItems)).watch().asyncMap((_) => getAll());

  /// Rebuild the generated portion of the list from the recipes planned on
  /// [days]. Identical ingredient lines across recipes aggregate into one
  /// line with a count ("2x 1 onion"). Derived rows keep their deterministic
  /// id per week cycle across regens and devices; checked or dismissed items
  /// are never reset or re-stamped, unchanged rows incur zero writes, and
  /// unchecked rows that fall out of the plan tombstone so the shrink syncs.
  Future<void> regenerateFromPlan(List<String> days) async {
    final plan = await PlanRepository(_db).entriesForDays(days);
    final recipes = RecipeRepository(_db);
    final cycle = _cycleForDays(days);

    // Collect ingredient lines from every planned recipe.
    final counts = <String, int>{};
    final display = <String, String>{};
    final source = <String, String>{};
    for (final entry in plan.where((e) => e.kind == PlanKind.recipe)) {
      final recipe =
          entry.refId == null ? null : await recipes.byId(entry.refId!);
      if (recipe == null) continue;
      for (final line in recipe.ingredients) {
        final norm = _normalize(line.text);
        if (norm.isEmpty) continue;
        counts[norm] = (counts[norm] ?? 0) + 1;
        display.putIfAbsent(norm, () => line.text.trim());
        source.putIfAbsent(norm, () => recipe.id);
      }
    }

    ({String hlc, String nodeId})? stamp;
    Future<({String hlc, String nodeId})> nextStamp() async =>
        stamp ??= await _clock.stamp();

    await _db.transaction(() async {
      final existing = await (_db.select(_db.groceryItems)).get();
      final existingById = {for (final r in existing) r.id: r};

      // Live survivors suppress duplicates by normalized name.
      final liveCheckedNorms = {
        for (final r in existing)
          if (!r.isDeleted && !r.dismissed && r.checked) _normalize(r.name),
      };
      final liveManualNorms = {
        for (final r in existing)
          if (!r.isDeleted && !r.dismissed && r.manual) _normalize(r.name),
      };

      final wantedIds = <String>{};
      for (final entry in counts.entries) {
        final norm = entry.key;
        final id = derivedId(norm, cycle: cycle);
        wantedIds.add(id);
        if (liveCheckedNorms.contains(norm) || liveManualNorms.contains(norm)) {
          continue;
        }
        final existingRow = existingById[id];
        if (existingRow != null &&
            (existingRow.checked || existingRow.dismissed)) {
          // Never re-stamp or reset an item the shopper already checked off
          // or dismissed.
          continue;
        }
        final name = entry.value > 1
            ? '${entry.value}× ${display[norm]}'
            : display[norm]!;
        final aisle = GroceryAisleDb.values[_classifyAisle(display[norm]!).index];
        final src = source[norm];

        if (existingRow != null) {
          if (!existingRow.isDeleted &&
              existingRow.name == name &&
              existingRow.aisle == aisle &&
              existingRow.sourceRecipeId == src) {
            // Unchanged derived row: zero writes, zero HLC churn.
            continue;
          }
          final s = await nextStamp();
          await (_db.update(_db.groceryItems)
                ..where((g) => g.id.equals(id)))
              .write(GroceryItemsCompanion(
            name: Value(name),
            aisle: Value(aisle),
            sourceRecipeId: Value(src),
            isDeleted: const Value(false),
            hlc: Value(s.hlc),
            nodeId: Value(s.nodeId),
          ));
        } else {
          final s = await nextStamp();
          await _db.into(_db.groceryItems).insert(
                GroceryItemsCompanion(
                  id: Value(id),
                  name: Value(name),
                  aisle: Value(aisle),
                  checked: const Value(false),
                  dismissed: const Value(false),
                  tripHlc: const Value(null),
                  tripNodeId: const Value(null),
                  manual: const Value(false),
                  sourceRecipeId: Value(src),
                  createdAt: Value(DateTime.now()),
                  hlc: Value(s.hlc),
                  nodeId: Value(s.nodeId),
                  isDeleted: const Value(false),
                ),
              );
        }
      }

      // Derived rows no longer wanted by the plan:
      // - unchecked live rows tombstone (the plan shrank and the shrink syncs);
      // - already-dismissed rows from a prior plan/week tombstone too so
      //   bounded tombstone compaction can eventually reclaim them;
      // - live checked rows survive (never swept by a regen).
      for (final r in existing) {
        if (!r.manual &&
            !r.isDeleted &&
            !wantedIds.contains(r.id) &&
            (!r.checked || r.dismissed)) {
          final s = await nextStamp();
          await (_db.update(_db.groceryItems)..where((g) => g.id.equals(r.id)))
              .write(GroceryItemsCompanion(
            isDeleted: const Value(true),
            hlc: Value(s.hlc),
            nodeId: Value(s.nodeId),
          ));
        }
      }
    });
  }

  /// Normalization for dedupe: lowercase, collapse whitespace, strip a
  /// leading "N× " count so regenerated lines match checked survivors.
  static String _normalize(String s) => s
      .toLowerCase()
      .replaceFirst(RegExp(r'^\d+×\s*'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static GroceryItem _toDomain(GroceryItemRow r) => GroceryItem(
        id: r.id,
        name: r.name,
        aisle: GroceryAisle.values[r.aisle.index],
        checked: r.checked,
        manual: r.manual,
        sourceRecipeId: r.sourceRecipeId,
        createdAt: r.createdAt,
      );
}
