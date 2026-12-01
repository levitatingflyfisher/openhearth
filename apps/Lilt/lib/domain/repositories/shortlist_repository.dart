import 'package:uuid/uuid.dart';
import 'package:drift/drift.dart';
import 'package:lilt/services/database/daos/shortlist_dao.dart';
import 'package:lilt/services/database/database.dart'
    show ShortlistEntriesCompanion;
import '../models/name.dart';
import '../models/shortlist_entry.dart';
import 'names_repository.dart';

class ShortlistRepository {
  final ShortlistDao _dao;
  final NamesRepository _namesRepo;
  final _uuid = const Uuid();

  ShortlistRepository(this._dao, this._namesRepo);

  ShortlistEntry _hydrate(ShortlistWithCustomName row) {
    final nameId = row.entry.nameId;
    final resolved = _namesRepo.getBundledById(nameId) ??
        (row.customName == null
            ? null
            : NamesRepository.fromCustomRow(row.customName!)) ??
        Name.fallbackFromId(nameId);
    return ShortlistEntry(
      id: row.entry.id,
      name: resolved,
      note: row.entry.note,
      addedAt: row.entry.addedAt,
    );
  }

  Future<List<ShortlistEntry>> getAll() async {
    final rows = await _dao.getAllWithCustomNames();
    return rows.map(_hydrate).toList();
  }

  /// Reactive stream of shortlisted names, resolving against the in-memory
  /// bundled catalog, SQLite custom names, or a graceful fallback if a catalog
  /// ID was retired.
  Stream<List<ShortlistEntry>> watchAll() => _dao
      .watchAllWithCustomNames()
      .map((rows) => rows.map(_hydrate).toList());

  Future<bool> isInShortlist(String nameId) => _dao.isInShortlist(nameId);

  Future<void> add(String nameId, {String? note}) async {
    // Idempotent: a repeated add (e.g. a double-tap on "Add to Shortlist") must
    // not create a duplicate row.
    if (await _dao.isInShortlist(nameId)) return;
    await _dao.add(
      ShortlistEntriesCompanion.insert(
        id: _uuid.v4(),
        nameId: nameId,
        note: Value(note),
        addedAt: DateTime.now(),
      ),
    );
  }

  Future<void> updateNote(String id, String? note) =>
      _dao.updateNote(id, note);

  Future<void> remove(String id) => _dao.remove(id);

  /// Puts back an entry that [remove] took out, with its id, note and date,
  /// so an Undo leaves no trace of the removal.
  Future<void> restore(ShortlistEntry entry) async {
    if (await _dao.isInShortlist(entry.name.id)) return;
    await _dao.add(ShortlistEntriesCompanion.insert(
      id: entry.id,
      nameId: entry.name.id,
      note: Value(entry.note),
      addedAt: entry.addedAt,
    ));
  }
}
