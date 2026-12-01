import 'package:drift/drift.dart';
import '../database.dart';

part 'names_dao.g.dart';

/// Persists user-authored custom names only. The bundled catalog lives in
/// assets/data/names.json and is loaded read-only in memory by NamesRepository.
@DriftAccessor(tables: [CustomNames])
class NamesDao extends DatabaseAccessor<AppDatabase> with _$NamesDaoMixin {
  NamesDao(super.db);

  Future<int> countCustomNames() async {
    final countExpr = customNames.id.count();
    final query = selectOnly(customNames)..addColumns([countExpr]);
    return (await query.map((r) => r.read(countExpr)!).getSingle());
  }

  Future<List<CustomNameRow>> getAllCustomNames() => select(customNames).get();

  Stream<List<CustomNameRow>> watchAllCustomNames() =>
      select(customNames).watch();

  Future<List<CustomNameRow>> getCustomNamesByGender(String gender) =>
      (select(customNames)..where((t) => t.gender.equals(gender))).get();

  Future<List<CustomNameRow>> getCustomNamesByIds(List<String> ids) {
    if (ids.isEmpty) return Future.value(const []);
    return (select(customNames)..where((t) => t.id.isIn(ids))).get();
  }

  Future<void> insertCustomName(CustomNamesCompanion name) =>
      into(customNames).insert(name, mode: InsertMode.insertOrReplace);
}
