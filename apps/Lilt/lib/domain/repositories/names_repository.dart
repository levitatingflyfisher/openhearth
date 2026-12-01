import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:lilt/services/database/daos/names_dao.dart';
import 'package:lilt/services/database/database.dart'
    show CustomNameRow, CustomNamesCompanion;
import '../models/name.dart';

/// Unifies two distinct name sources:
/// 1. The read-only bundled catalog (`assets/data/names.json`), loaded into
///    memory on startup so app updates propagate automatically and backup
///    restores never overwrite or suppress bundled names.
/// 2. User-authored custom names persisted in the SQLite `CustomNames` table.
class NamesRepository {
  final NamesDao _dao;
  final Future<String> Function() _loadAsset;

  List<Name> _bundledList;
  Map<String, Name> _bundledById;
  bool _catalogLoaded;

  NamesRepository(
    this._dao, {
    Future<String> Function()? loadAsset,
    List<Name>? initialCatalog,
  })  : _loadAsset = loadAsset ?? _defaultLoadAsset,
        _bundledList = initialCatalog == null
            ? const []
            : List<Name>.unmodifiable(initialCatalog),
        _bundledById = initialCatalog == null
            ? const {}
            : Map<String, Name>.unmodifiable(
                {for (final n in initialCatalog) n.id: n},
              ),
        _catalogLoaded = initialCatalog != null;

  static Future<String> _defaultLoadAsset() =>
      rootBundle.loadString('assets/data/names.json');

  /// Returns true once the bundled catalog has been loaded into memory.
  /// Independent of whether [CustomNames] in SQLite already has rows.
  Future<bool> isLoaded() async => _catalogLoaded;

  /// Loads the bundled catalog from `assets/data/names.json` into memory.
  /// Idempotent and independent of SQLite contents.
  Future<void> ensureLoaded() async {
    if (_catalogLoaded) return;
    final jsonStr = await _loadAsset();
    final data = jsonDecode(jsonStr) as Map<String, dynamic>;
    final list = (data['names'] as List).cast<Map<String, dynamic>>();
    final parsed = <Name>[
      for (final n in list)
        Name(
          id: n['id'] as String,
          display: n['display'] as String,
          gender: Name.genderFromCode(n['gender'] as String),
          variants:
              ((n['variants'] as List?) ?? const <dynamic>[]).cast<String>(),
          isCustom: false,
        ),
    ];
    _bundledList = List<Name>.unmodifiable(parsed);
    _bundledById = Map<String, Name>.unmodifiable(
      {for (final n in parsed) n.id: n},
    );
    _catalogLoaded = true;
  }

  /// Synchronous lookup in the in-memory bundled catalog.
  Name? getBundledById(String id) => _bundledById[id];

  /// Converts a persisted [CustomNameRow] into a domain [Name].
  static Name fromCustomRow(CustomNameRow row) => Name(
        id: row.id,
        display: row.display,
        gender: Name.genderFromCode(row.gender),
        variants: (jsonDecode(row.variants) as List).cast<String>(),
        isCustom: true,
      );

  Future<List<Name>> getAll() async {
    final customRows = await _dao.getAllCustomNames();
    return _merge(_bundledList, customRows.map(fromCustomRow));
  }

  /// Returns names filtered by [gender]. If null, returns all genders.
  Future<List<Name>> getForFilter({NameGender? gender}) async {
    final bundled = gender == null
        ? _bundledList
        : _bundledList.where((n) => n.gender == gender);
    final customRows = gender == null
        ? await _dao.getAllCustomNames()
        : await _dao.getCustomNamesByGender(Name.genderToCode(gender));
    return _merge(bundled, customRows.map(fromCustomRow));
  }

  Future<List<Name>> getByIds(List<String> ids) async {
    if (ids.isEmpty) return const [];
    final found = <String, Name>{};
    final missingFromCatalog = <String>[];
    for (final id in ids) {
      final bundled = _bundledById[id];
      if (bundled != null) {
        found[id] = bundled;
      } else {
        missingFromCatalog.add(id);
      }
    }
    if (missingFromCatalog.isNotEmpty) {
      final customRows = await _dao.getCustomNamesByIds(missingFromCatalog);
      for (final row in customRows) {
        found[row.id] = fromCustomRow(row);
      }
    }
    return [
      for (final id in ids.toSet())
        if (found.containsKey(id)) found[id]!,
    ];
  }

  Future<void> addCustomName(Name name) => _dao.insertCustomName(
        CustomNamesCompanion.insert(
          id: name.id,
          display: name.display,
          gender: Name.genderToCode(name.gender),
          variants: jsonEncode(name.variants),
        ),
      );

  List<Name> _merge(Iterable<Name> bundled, Iterable<Name> custom) {
    final byId = <String, Name>{
      for (final n in bundled) n.id: n,
    };
    for (final n in custom) {
      byId[n.id] = n;
    }
    return byId.values.toList();
  }
}
