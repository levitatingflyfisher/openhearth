import 'package:drift/drift.dart';
import '../database.dart';

part 'shortlist_dao.g.dart';

/// A shortlist entry paired with its optional custom-name row (null when the
/// entry refers to a bundled catalog name or a retired catalog ID).
class ShortlistWithCustomName {
  final ShortlistEntryRow entry;
  final CustomNameRow? customName;

  const ShortlistWithCustomName({
    required this.entry,
    this.customName,
  });
}

@DriftAccessor(tables: [ShortlistEntries, CustomNames])
class ShortlistDao extends DatabaseAccessor<AppDatabase>
    with _$ShortlistDaoMixin {
  ShortlistDao(super.db);

  JoinedSelectStatement<HasResultSet, dynamic> _joinedAll() =>
      select(shortlistEntries).join([
        leftOuterJoin(
          customNames,
          customNames.id.equalsExp(shortlistEntries.nameId),
        ),
      ])
        ..orderBy([OrderingTerm.desc(shortlistEntries.addedAt)]);

  ShortlistWithCustomName _mapJoined(TypedResult r) => ShortlistWithCustomName(
        entry: r.readTable(shortlistEntries),
        customName: r.readTableOrNull(customNames),
      );

  Future<List<ShortlistEntryRow>> getAll() =>
      (select(shortlistEntries)
            ..orderBy([(t) => OrderingTerm.desc(t.addedAt)]))
          .get();

  /// Reactive stream joining [ShortlistEntries] with [CustomNames] so updates
  /// to either table (including backup restore) propagate automatically.
  Stream<List<ShortlistWithCustomName>> watchAllWithCustomNames() =>
      _joinedAll().watch().map((rows) => rows.map(_mapJoined).toList());

  Future<List<ShortlistWithCustomName>> getAllWithCustomNames() async {
    final rows = await _joinedAll().get();
    return rows.map(_mapJoined).toList();
  }

  Future<bool> isInShortlist(String nameId) async {
    // Existence check, not getSingleOrNull(): a double-tap can leave more than
    // one row for a name, and getSingleOrNull throws on >1 row.
    final rows = await (select(shortlistEntries)
          ..where((t) => t.nameId.equals(nameId))
          ..limit(1))
        .get();
    return rows.isNotEmpty;
  }

  Future<void> add(ShortlistEntriesCompanion entry) =>
      into(shortlistEntries).insert(entry);

  Future<void> updateNote(String id, String? note) =>
      (update(shortlistEntries)..where((t) => t.id.equals(id)))
          .write(ShortlistEntriesCompanion(note: Value(note)));

  Future<void> remove(String id) =>
      (delete(shortlistEntries)..where((t) => t.id.equals(id))).go();
}
