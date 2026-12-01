import 'package:furrow/core/storage/app_database.dart';
import 'package:furrow/features/habits/domain/franklin_virtues.dart';
import 'package:furrow/shared/extensions/datetime_ext.dart';

/// Per-week focus-virtue overrides stored in the dedicated
/// [VirtueFocusOverrides] table, keyed by the week's local Monday (`yyyy-MM-dd`).
class FocusOverrideStore {
  FocusOverrideStore(this._db);

  final AppDatabase _db;

  String _weekKey(DateTime weekMonday) => weekMonday.startOfWeek.toDateDay();

  Future<String?> overrideFor(DateTime weekMonday) async {
    final row = await (_db.select(_db.virtueFocusOverrides)
          ..where((r) => r.weekMonday.equals(_weekKey(weekMonday))))
        .getSingleOrNull();
    return row?.virtueKey;
  }

  Future<void> setOverride(DateTime weekMonday, String virtueKey) =>
      _db.into(_db.virtueFocusOverrides).insertOnConflictUpdate(
            VirtueFocusOverridesCompanion.insert(
              weekMonday: _weekKey(weekMonday),
              virtueKey: virtueKey,
            ),
          );

  Future<void> clearOverride(DateTime weekMonday) async {
    await (_db.delete(_db.virtueFocusOverrides)
          ..where((r) => r.weekMonday.equals(_weekKey(weekMonday))))
        .go();
  }
}

/// The focus virtue for the week holding [today]: the household's override
/// when set, else the rotation anchored on the year's first Monday week.
Future<Virtue> focusVirtueOn(AppDatabase db, DateTime today) async {
  final overrideKey = await FocusOverrideStore(db).overrideFor(today.startOfWeek);
  final anchor = DateTime(today.year, 1, 1).startOfWeek;
  return focusVirtueForWeek(
      anchorMonday: anchor, now: today, overrideKey: overrideKey);
}
