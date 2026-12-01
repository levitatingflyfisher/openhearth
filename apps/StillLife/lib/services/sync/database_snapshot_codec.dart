import 'package:crdt/crdt.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/utils/money.dart';
import '../database/database.dart';
import '../storage/photo_bytes.dart';

/// Result of applying a typed LWW sync changeset to [AppDatabase].
class SnapshotApplyResult {
  final int recordsApplied;
  final int heldBack;

  const SnapshotApplyResult({
    required this.recordsApplied,
    required this.heldBack,
  });
}

/// Typed, integer-cent serializer and applier for [AppDatabase] used by both
/// CRDT LAN sync and encrypted full-snapshot backups (`.ohbkz` / `.ohbk`).
///
/// Kept strictly separate from human-readable `JsonExportService` (which
/// converts cents to decimal dollars and omits media) and explicit file
/// `ImportService` (upsert-merge for user-picked JSON files).
class DatabaseSnapshotCodec {
  final AppDatabase _db;
  final Future<String?> Function()? _photoRootResolver;
  final DateTime Function() _clock;

  DatabaseSnapshotCodec(
    this._db, {
    Future<String?> Function()? photoRootResolver,
    DateTime Function()? clock,
  }) : _photoRootResolver = photoRootResolver,
       _clock = clock ?? DateTime.now;

  /// Maximum future skew tolerated on incoming sync row stamps.
  static const maxFutureSkew = Duration(minutes: 10);

  /// Computes lowercase hex SHA-256 of [bytes] for content-addressed media sync.
  static String sha256Hex(Uint8List bytes) => sha256.convert(bytes).toString();

  /// Parents before children: `receipts` precedes `items` so the canonical
  /// `items.receipt_id -> receipts.id` foreign key is always satisfied.
  static const List<String> parentsFirst = [
    'properties',
    'rooms',
    'storageContainers',
    'categories',
    'tags',
    'profiles',
    'receipts',
    'items',
    'loans',
    'itemTags',
    'photos',
    'priceHistory',
    'policies',
    'maintenanceLogs',
    'appraisals',
  ];

  static const _byId = {'id': 'id'};

  static const _lwwTables = <String, (String, Map<String, String>)>{
    'properties': ('properties', _byId),
    'rooms': ('rooms', _byId),
    'storageContainers': ('storage_containers', _byId),
    'categories': ('categories', _byId),
    'tags': ('tags', _byId),
    'profiles': ('profiles', _byId),
    'receipts': ('receipts', _byId),
    'items': ('items', _byId),
    'loans': ('loans', _byId),
    'itemTags': ('item_tags', {'itemId': 'item_id', 'tagId': 'tag_id'}),
    'photos': ('photos', _byId),
    'priceHistory': ('price_history_entries', _byId),
    'policies': ('policies', _byId),
    'maintenanceLogs': ('maintenance_logs', _byId),
    'appraisals': ('appraisals', _byId),
  };

  /// Reads a consistent point-in-time snapshot of all synced tables in ONE
  /// database transaction, preserving exact integer cents and CRDT stamps.
  ///
  /// When [includeMediaHashes] is true (CRDT LAN sync), live `photos` and
  /// `receipts` rows with binary BLOBs carry `mediaHash` (SHA-256 hex) and
  /// `mediaSize` so peers fetch exact media bytes before applying the rows.
  Future<Map<String, dynamic>> exportTypedData({
    bool includeMediaHashes = false,
  }) async {
    final rows = await _db.transaction(() async {
      return (
        properties: await _db.select(_db.properties).get(),
        rooms: await _db.select(_db.rooms).get(),
        containers: await _db.select(_db.storageContainers).get(),
        categories: await _db.select(_db.categories).get(),
        items: await _db.select(_db.items).get(),
        tags: await _db.select(_db.tags).get(),
        itemTags: await _db.select(_db.itemTags).get(),
        photos: await _db.select(_db.photos).get(),
        receipts: await _db.select(_db.receipts).get(),
        priceHistory: await _db.select(_db.priceHistoryEntries).get(),
        policies: await _db.select(_db.policies).get(),
        maintenanceLogs: await _db.select(_db.maintenanceLogs).get(),
        loans: await _db.select(_db.loans).get(),
        profiles: await _db.select(_db.profiles).get(),
        appraisals: await _db.select(_db.appraisals).get(),
      );
    });

    return {
      'properties': [for (final p in rows.properties) _propertyToMap(p)],
      'rooms': [for (final r in rows.rooms) _roomToMap(r)],
      'storageContainers': [
        for (final c in rows.containers) _containerToMap(c),
      ],
      'categories': [for (final c in rows.categories) _categoryToMap(c)],
      'tags': [for (final t in rows.tags) _tagToMap(t)],
      'profiles': [for (final p in rows.profiles) _profileToMap(p)],
      'receipts': [
        for (final r in rows.receipts)
          _receiptToMap(r, includeMediaHash: includeMediaHashes),
      ],
      'items': [for (final i in rows.items) _itemToMap(i)],
      'loans': [for (final l in rows.loans) _loanToMap(l)],
      'itemTags': [for (final it in rows.itemTags) _itemTagToMap(it)],
      'photos': [
        for (final ph in rows.photos)
          _photoToMap(ph, includeMediaHash: includeMediaHashes),
      ],
      'priceHistory': [
        for (final ph in rows.priceHistory) _priceHistoryToMap(ph),
      ],
      'policies': [for (final p in rows.policies) _policyToMap(p)],
      'maintenanceLogs': [
        for (final m in rows.maintenanceLogs) _maintenanceLogToMap(m),
      ],
      'appraisals': [for (final a in rows.appraisals) _appraisalToMap(a)],
    };
  }

  /// Looks up a local photo or receipt BLOB by its SHA-256 hex digest.
  Future<Uint8List?> findMediaByHash(String hash) async {
    final photoRows = await (_db.select(
      _db.photos,
    )..where((p) => p.bytes.isNotNull() & p.isDeleted.equals(false))).get();
    for (final p in photoRows) {
      final b = p.bytes;
      if (b != null && sha256Hex(b) == hash) return b;
    }
    final receiptRows = await (_db.select(
      _db.receipts,
    )..where((r) => r.photoBytes.isNotNull() & r.isDeleted.equals(false)))
        .get();
    for (final r in receiptRows) {
      final b = r.photoBytes;
      if (b != null && sha256Hex(b) == hash) return b;
    }
    return null;
  }

  /// Returns a map of `sha256Hex -> Uint8List` for all live media BLOBs in DB.
  Future<Map<String, Uint8List>> collectLocalMediaByHash() async {
    final out = <String, Uint8List>{};
    final photoRows = await (_db.select(
      _db.photos,
    )..where((p) => p.bytes.isNotNull() & p.isDeleted.equals(false))).get();
    for (final p in photoRows) {
      final b = p.bytes;
      if (b != null && b.isNotEmpty) {
        out[sha256Hex(b)] = b;
      }
    }
    final receiptRows = await (_db.select(
      _db.receipts,
    )..where((r) => r.photoBytes.isNotNull() & r.isDeleted.equals(false)))
        .get();
    for (final r in receiptRows) {
      final b = r.photoBytes;
      if (b != null && b.isNotEmpty) {
        out[sha256Hex(b)] = b;
      }
    }
    return out;
  }

  /// Extracts every `mediaHash` referenced by live photo or receipt rows in [data].
  static Set<String> referencedMediaHashes(Map<String, dynamic> data) {
    final hashes = <String>{};
    for (final tableKey in const ['photos', 'receipts']) {
      final rows = data[tableKey];
      if (rows is! List) continue;
      for (final row in rows) {
        if (row is! Map) continue;
        if (row['isDeleted'] == true) continue;
        final hash = row['mediaHash'];
        if (hash is String && hash.isNotEmpty) {
          hashes.add(hash);
        }
      }
    }
    return hashes;
  }

  static bool _hasNonEmptyLegacyMediaPath(Map<String, dynamic> data) {
    bool check(String key, String field) {
      final rows = data[key];
      if (rows is! List) return false;
      for (final row in rows) {
        if (row is Map) {
          final v = row[field];
          if (v is String && v.isNotEmpty) return true;
        }
      }
      return false;
    }

    return check('rooms', 'photoPath') ||
        check('photos', 'filePath') ||
        check('receipts', 'photoPath');
  }

  /// Applies [data] to [_db] using per-row HLC last-writer-wins semantics
  /// inside ONE transaction, without re-encoding or round-tripping through JSON.
  ///
  /// Live photo/receipt rows declaring `mediaHash` are paired with verified
  /// bytes from [mediaBlobs] (or already-present local media). If declared
  /// media bytes are missing, the row is held back instead of creating a
  /// hollow ghost record.
  Future<SnapshotApplyResult> applyLwwChangeset(
    Map<String, dynamic> data, {
    Map<String, Uint8List> mediaBlobs = const {},
  }) async {
    final photoRoot =
        _hasNonEmptyLegacyMediaPath(data) ? await _resolvePhotoRoot() : null;
    final localMediaByHash = await collectLocalMediaByHash();
    var recordsApplied = 0;
    var heldBack = 0;

    await _db.transaction(() async {
      final (filtered, lwwHeldBack) = await _lwwFilter(data);
      heldBack += lwwHeldBack;

      final existingPhotoIdsWithBytes = <String>{
        for (final r in await (_db.select(
          _db.photos,
        )..where((p) => p.bytes.isNotNull())).get())
          r.id,
      };

      final built = _buildCompanions(
        filtered,
        photoRoot: photoRoot,
        mediaBlobs: mediaBlobs,
        localMediaByHash: localMediaByHash,
        existingPhotoIdsWithBytes: existingPhotoIdsWithBytes,
        holdBackHollowMedia: true,
      );
      heldBack += built.mediaHeldBack;
      recordsApplied = built.totalCount;

      await _writeCompanionsBatch(built);
    });

    return SnapshotApplyResult(
      recordsApplied: recordsApplied,
      heldBack: heldBack,
    );
  }

  /// Performs a true point-in-time wipe-and-replace restore inside ONE
  /// transaction. Every user table is cleared in reverse-FK order before
  /// inserting the backup's rows verbatim with their original HLCs, tombstones,
  /// and exact integer cents.
  ///
  /// When [preserveMatchingMediaBlobs] is true (bare metadata-only `.ohbk`
  /// restore), existing local photo/receipt BLOB bytes are re-attached ONLY
  /// to matching IDs that exist in the restored snapshot; items and media added
  /// after the backup are wiped. When false (`.ohbkz` full-snapshot restore),
  /// no stale local BLOBs carry over because the container carries all media.
  Future<void> wipeAndReplaceSnapshot(
    Map<String, dynamic> data, {
    bool preserveMatchingMediaBlobs = false,
    String? restoredHlc,
  }) async {
    final photoRoot =
        _hasNonEmptyLegacyMediaPath(data) ? await _resolvePhotoRoot() : null;

    await _db.transaction(() async {
      final preservedPhotos = <String, ({Uint8List bytes, Uint8List? thumb})>{};
      final preservedReceipts = <String, Uint8List>{};

      if (preserveMatchingMediaBlobs) {
        final targetPhotoIds = <String>{
          for (final ph in (data['photos'] as List<dynamic>?) ?? const [])
            if (ph is Map && ph['id'] is String) ph['id'] as String,
        };
        if (targetPhotoIds.isNotEmpty) {
          final existingPhotos = await (_db.select(
            _db.photos,
          )..where((p) => p.bytes.isNotNull())).get();
          for (final p in existingPhotos) {
            if (targetPhotoIds.contains(p.id) && p.bytes != null) {
              preservedPhotos[p.id] = (bytes: p.bytes!, thumb: p.thumbBytes);
            }
          }
        }

        final targetReceiptIds = <String>{
          for (final r in (data['receipts'] as List<dynamic>?) ?? const [])
            if (r is Map && r['id'] is String) r['id'] as String,
        };
        if (targetReceiptIds.isNotEmpty) {
          final existingReceipts = await (_db.select(
            _db.receipts,
          )..where((r) => r.photoBytes.isNotNull())).get();
          for (final r in existingReceipts) {
            if (targetReceiptIds.contains(r.id) && r.photoBytes != null) {
              preservedReceipts[r.id] = r.photoBytes!;
            }
          }
        }
      }

      // Wipe all user tables in strict reverse-FK order.
      await _db.delete(_db.appraisals).go();
      await _db.delete(_db.maintenanceLogs).go();
      await _db.delete(_db.policies).go();
      await _db.delete(_db.priceHistoryEntries).go();
      await _db.delete(_db.photos).go();
      await _db.delete(_db.itemTags).go();
      await _db.delete(_db.loans).go();
      await _db.delete(_db.items).go();
      await _db.delete(_db.receipts).go();
      await _db.delete(_db.profiles).go();
      await _db.delete(_db.tags).go();
      await _db.delete(_db.categories).go();
      await _db.delete(_db.storageContainers).go();
      await _db.delete(_db.rooms).go();
      await _db.delete(_db.properties).go();
      await _db.delete(_db.videoAnalyses).go();
      await _db.delete(_db.itemDrafts).go();

      final built = _buildCompanions(
        data,
        photoRoot: photoRoot,
        preservedPhotos: preservedPhotos,
        preservedReceipts: preservedReceipts,
        holdBackHollowMedia: false,
      );
      await _writeCompanionsBatch(built);

      // Rebuild FTS5 external-content index so search matches the restored DB.
      final hasFts = await _db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE name = 'items_fts'",
          )
          .get();
      if (hasFts.isNotEmpty) {
        await _db.customStatement(
          "INSERT INTO items_fts(items_fts) VALUES('rebuild')",
        );
      }

      // Advance the persisted sync HLC watermark so future writes never
      // regress behind restored rows or the previous clock.
      await _advancePersistedHlcFloor(restoredHlc: restoredHlc);
    });
  }

  Future<void> _advancePersistedHlcFloor({String? restoredHlc}) async {
    final existingNodeId = await _db.getSyncMetadata('sync_node_id') ?? '';
    final existingRaw = await _db.getSyncMetadata('sync_hlc');
    Hlc? highest = _parseStamp(existingRaw);
    final restoredParsed = _parseStamp(restoredHlc);
    if (restoredParsed != null &&
        (highest == null || restoredParsed.compareTo(highest) > 0)) {
      highest = restoredParsed;
    }
    final maxRow = await _db.maxStoredRowHlc();
    if (maxRow != null && (highest == null || maxRow.compareTo(highest) > 0)) {
      highest = maxRow;
    }
    if (highest != null) {
      final targetNode =
          existingNodeId.isNotEmpty ? existingNodeId : highest.nodeId;
      final floor = Hlc(highest.dateTime, highest.counter, targetNode);
      await _db.setSyncMetadata('sync_hlc', floor.toString());
    }
  }

  static Hlc? _parseStamp(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    try {
      return Hlc.parse(raw);
    } catch (_) {
      return null;
    }
  }

  Future<String?> _resolvePhotoRoot() async {
    final override = _photoRootResolver;
    if (override != null) return override();
    try {
      final dir = await getApplicationDocumentsDirectory();
      return p.normalize(dir.path);
    } catch (_) {
      return null;
    }
  }

  bool _isPathSafe(String? rawPath, String? photoRoot) {
    if (rawPath == null || rawPath.isEmpty) return true;
    if (photoRoot == null) return true;
    final normalized = p.normalize(rawPath);
    for (final sub in const ['photos', 'thumbnails', 'receipts']) {
      if (p.isWithin(p.join(photoRoot, sub), normalized)) return true;
    }
    return false;
  }

  Future<(Map<String, dynamic>, int)> _lwwFilter(
    Map<String, dynamic> content,
  ) async {
    final out = Map<String, dynamic>.from(content);
    var heldBack = 0;
    final cutoff = _clock().toUtc().add(maxFutureSkew);

    for (final entry in _lwwTables.entries) {
      final rows = content[entry.key];
      if (rows is! List || rows.isEmpty) continue;
      final (table, keys) = entry.value;

      final sqlCols = keys.values.toList();
      final selectCols = [...sqlCols, 'hlc'].join(', ');
      final localRows = await _db
          .customSelect('SELECT $selectCols FROM $table')
          .get();
      final localHlcs = <String, String?>{};
      for (final r in localRows) {
        final compositeKey = sqlCols.length == 1
            ? r.read<String>(sqlCols.first)
            : sqlCols.map((c) => r.read<String>(c)).join('\u0000');
        localHlcs[compositeKey] = r.readNullable<String>('hlc');
      }

      final kept = <dynamic>[];
      for (final row in rows) {
        if (row is! Map) {
          kept.add(row);
          continue;
        }
        final keyParts = <String>[];
        for (final k in keys.entries) {
          final v = row[k.key];
          if (v is String) keyParts.add(v);
        }
        final hlc = row['hlc'] as String? ?? '';
        if (keyParts.length != keys.length) {
          kept.add(row);
          continue;
        }
        final stamp = _parseStamp(hlc);
        if (stamp != null && stamp.dateTime.isAfter(cutoff)) {
          heldBack++;
          continue;
        }
        final compositeKey =
            keyParts.length == 1 ? keyParts.first : keyParts.join('\u0000');
        final bool shouldWrite;
        if (!localHlcs.containsKey(compositeKey)) {
          shouldWrite = true;
        } else if (stamp == null) {
          shouldWrite = false;
        } else {
          final localHlc = localHlcs[compositeKey];
          if (_parseStamp(localHlc) == null) {
            shouldWrite = true;
          } else {
            shouldWrite = hlc.compareTo(localHlc!) > 0;
          }
        }
        if (shouldWrite) {
          localHlcs[compositeKey] = hlc;
          kept.add(row);
        }
      }
      out[entry.key] = kept;
    }

    heldBack += await _holdBackOrphans(out);
    return (out, heldBack);
  }

  Future<int> _holdBackOrphans(Map<String, dynamic> out) async {
    var dropped = 0;
    assert(parentsFirst.toSet().containsAll(_lwwTables.keys));
    final arriving = <String, Set<String>>{};
    final localParentCache = <String, Set<String>>{};

    Future<Set<String>> existingParents(String parent, String col) async {
      final cacheKey = '$parent.$col';
      final cached = localParentCache[cacheKey];
      if (cached != null) return cached;
      final rows = await _db
          .customSelect('SELECT $col FROM $parent WHERE $col IS NOT NULL')
          .get();
      final ids = <String>{for (final r in rows) r.read<String>(col)};
      localParentCache[cacheKey] = ids;
      return ids;
    }

    for (final jsonKey in parentsFirst) {
      final (table, _) = _lwwTables[jsonKey]!;
      final rows = out[jsonKey];
      if (rows is! List || rows.isEmpty) continue;
      final refs = await _db
          .customSelect('PRAGMA foreign_key_list($table)')
          .get();
      final refSpecs = <(String parent, String jsonField, String toCol)>[
        for (final ref in refs)
          (
            ref.read<String>('table'),
            _camel(ref.read<String>('from')),
            ref.readNullable<String>('to') ?? 'id',
          ),
      ];
      final kept = <dynamic>[];
      for (final row in rows) {
        if (row is! Map) {
          kept.add(row);
          continue;
        }
        var parentsPresent = true;
        for (final (parent, jsonField, toCol) in refSpecs) {
          final value = row[jsonField];
          if (value is! String) continue;
          if (arriving[parent]?.contains(value) ?? false) continue;
          final localSet = await existingParents(parent, toCol);
          if (!localSet.contains(value)) {
            parentsPresent = false;
            break;
          }
        }
        if (!parentsPresent) {
          dropped++;
          continue;
        }
        kept.add(row);
        final id = row['id'];
        if (id is String) (arriving[table] ??= {}).add(id);
      }
      out[jsonKey] = kept;
    }
    return dropped;
  }

  static String _camel(String snake) {
    final parts = snake.split('_');
    return parts.first +
        parts.skip(1).map((w) => w[0].toUpperCase() + w.substring(1)).join();
  }

  static int? _readIntCentsOrNull(
    Map<String, dynamic> map,
    String centsKey,
    String legacyDollarKey,
  ) {
    if (map.containsKey(centsKey)) {
      return (map[centsKey] as num?)?.toInt();
    }
    return centsFromDollarsOrNull((map[legacyDollarKey] as num?)?.toDouble());
  }

  static int _readIntCents(
    Map<String, dynamic> map,
    String centsKey,
    String legacyDollarKey,
  ) {
    if (map.containsKey(centsKey) && map[centsKey] != null) {
      return (map[centsKey] as num).toInt();
    }
    return centsFromDollars((map[legacyDollarKey] as num).toDouble());
  }

  Uint8List? _resolveVerifiedBlob(
    String hash,
    Map<String, Uint8List> mediaBlobs,
    Map<String, Uint8List> localMediaByHash,
  ) {
    final incoming = mediaBlobs[hash];
    if (incoming != null && sha256Hex(incoming) == hash) {
      return incoming;
    }
    return localMediaByHash[hash];
  }

  _BuiltCompanions _buildCompanions(
    Map<String, dynamic> content, {
    required String? photoRoot,
    Map<String, Uint8List> mediaBlobs = const {},
    Map<String, Uint8List> localMediaByHash = const {},
    Set<String> existingPhotoIdsWithBytes = const {},
    Map<String, ({Uint8List bytes, Uint8List? thumb})> preservedPhotos =
        const {},
    Map<String, Uint8List> preservedReceipts = const {},
    required bool holdBackHollowMedia,
  }) {
    var mediaHeldBack = 0;

    final propertyCompanions = [
      for (final p in (content['properties'] as List<dynamic>?) ?? const [])
        () {
          final map = p as Map<String, dynamic>;
          return PropertiesCompanion.insert(
            id: map['id'] as String,
            name: map['name'] as String,
            address: Value(map['address'] as String?),
            type: Value(map['type'] as String? ?? 'Home'),
            createdAt: DateTime.parse(map['createdAt'] as String),
            modifiedAt: DateTime.parse(map['modifiedAt'] as String),
            nodeId: Value(map['nodeId'] as String? ?? ''),
            hlc: Value(map['hlc'] as String? ?? ''),
            isDeleted: Value(map['isDeleted'] as bool? ?? false),
          );
        }(),
    ];

    final roomCompanions = [
      for (final r in (content['rooms'] as List<dynamic>?) ?? const [])
        () {
          final map = r as Map<String, dynamic>;
          final rawRoomPhoto = map['photoPath'] as String?;
          final roomPhoto =
              _isPathSafe(rawRoomPhoto, photoRoot) ? rawRoomPhoto : null;
          return RoomsCompanion.insert(
            id: map['id'] as String,
            propertyId: map['propertyId'] as String,
            parentId: Value(map['parentId'] as String?),
            name: map['name'] as String,
            floor: Value(map['floor'] as String?),
            sortOrder: Value(map['sortOrder'] as int? ?? 0),
            photoPath: Value(roomPhoto),
            createdAt: DateTime.parse(map['createdAt'] as String),
            modifiedAt: DateTime.parse(map['modifiedAt'] as String),
            nodeId: Value(map['nodeId'] as String? ?? ''),
            hlc: Value(map['hlc'] as String? ?? ''),
            isDeleted: Value(map['isDeleted'] as bool? ?? false),
          );
        }(),
    ];

    final containerCompanions = [
      for (final c
          in (content['storageContainers'] as List<dynamic>?) ?? const [])
        () {
          final map = c as Map<String, dynamic>;
          return StorageContainersCompanion.insert(
            id: map['id'] as String,
            roomId: map['roomId'] as String,
            name: map['name'] as String,
            type: Value(map['type'] as String?),
            createdAt: DateTime.parse(map['createdAt'] as String),
            modifiedAt: DateTime.parse(map['modifiedAt'] as String),
            nodeId: Value(map['nodeId'] as String? ?? ''),
            hlc: Value(map['hlc'] as String? ?? ''),
            isDeleted: Value(map['isDeleted'] as bool? ?? false),
          );
        }(),
    ];

    final categoryCompanions = [
      for (final c in (content['categories'] as List<dynamic>?) ?? const [])
        () {
          final map = c as Map<String, dynamic>;
          return CategoriesCompanion.insert(
            id: map['id'] as String,
            name: map['name'] as String,
            parentId: Value(map['parentId'] as String?),
            iconCodePoint: Value(map['iconCodePoint'] as int?),
            createdAt: DateTime.parse(map['createdAt'] as String),
            modifiedAt: DateTime.parse(map['modifiedAt'] as String),
            nodeId: Value(map['nodeId'] as String? ?? ''),
            hlc: Value(map['hlc'] as String? ?? ''),
            isDeleted: Value(map['isDeleted'] as bool? ?? false),
          );
        }(),
    ];

    final tagCompanions = [
      for (final t in (content['tags'] as List<dynamic>?) ?? const [])
        () {
          final map = t as Map<String, dynamic>;
          return TagsCompanion.insert(
            id: map['id'] as String,
            name: map['name'] as String,
            color: Value(map['color'] as int?),
            createdAt: DateTime.parse(map['createdAt'] as String),
            modifiedAt: DateTime.parse(map['modifiedAt'] as String),
            nodeId: Value(map['nodeId'] as String? ?? ''),
            hlc: Value(map['hlc'] as String? ?? ''),
            isDeleted: Value(map['isDeleted'] as bool? ?? false),
          );
        }(),
    ];

    final profileCompanions = [
      for (final p in (content['profiles'] as List<dynamic>?) ?? const [])
        () {
          final map = p as Map<String, dynamic>;
          return ProfilesCompanion(
            id: Value(map['id'] as String),
            name: Value(map['name'] as String),
            colorHex: Value(map['colorHex'] as String? ?? '#6750A4'),
            avatarEmoji: Value(
              map['avatarEmoji'] as String? ?? '👤', // not-rendered: avatar id drawn as icon
            ),
            isDefault: Value(map['isDefault'] as bool? ?? false),
            createdAt: Value(DateTime.parse(map['createdAt'] as String)),
            modifiedAt: Value(DateTime.parse(map['modifiedAt'] as String)),
            nodeId: Value(map['nodeId'] as String? ?? ''),
            hlc: Value(map['hlc'] as String? ?? ''),
            isDeleted: Value(map['isDeleted'] as bool? ?? false),
          );
        }(),
    ];

    final heldReceiptIds = <String>{};
    final receiptCompanions = <ReceiptsCompanion>[];
    for (final r in (content['receipts'] as List<dynamic>?) ?? const []) {
      final map = r as Map<String, dynamic>;
      final rawPath = map['photoPath'] as String?;
      if (!_isPathSafe(rawPath, photoRoot)) {
        if (kDebugMode) {
          debugPrint(
            '[DatabaseSnapshotCodec] Skipping receipt with unsafe photoPath: $rawPath',
          );
        }
        continue;
      }
      final id = map['id'] as String;
      final isDeleted = map['isDeleted'] as bool? ?? false;
      final mediaHash = map['mediaHash'] as String?;

      Value<Uint8List?> photoBytesValue = const Value.absent();
      if (isDeleted) {
        photoBytesValue = const Value(null);
      } else if (mediaHash != null && mediaHash.isNotEmpty) {
        final resolved = _resolveVerifiedBlob(
          mediaHash,
          mediaBlobs,
          localMediaByHash,
        );
        if (resolved == null && holdBackHollowMedia) {
          mediaHeldBack++;
          heldReceiptIds.add(id);
          continue;
        }
        if (resolved != null) {
          photoBytesValue = Value(resolved);
        }
      } else if (preservedReceipts.containsKey(id)) {
        photoBytesValue = Value(preservedReceipts[id]);
      }

      receiptCompanions.add(
        ReceiptsCompanion.insert(
          id: id,
          itemId: Value(map['itemId'] as String?),
          photoPath: map['photoPath'] as String,
          photoBytes: photoBytesValue,
          storeName: Value(map['storeName'] as String?),
          purchaseDate: Value(
            map['purchaseDate'] != null
                ? DateTime.parse(map['purchaseDate'] as String)
                : null,
          ),
          totalAmountCents: Value(
            _readIntCentsOrNull(map, 'totalAmountCents', 'totalAmount'),
          ),
          ocrText: Value(map['ocrText'] as String?),
          createdAt: DateTime.parse(map['createdAt'] as String),
          nodeId: Value(map['nodeId'] as String? ?? ''),
          hlc: Value(map['hlc'] as String? ?? ''),
          isDeleted: Value(isDeleted),
        ),
      );
    }

    final heldItemIds = <String>{};
    final itemCompanions = <ItemsCompanion>[];
    for (final i in (content['items'] as List<dynamic>?) ?? const []) {
      final map = i as Map<String, dynamic>;
      final receiptId = map['receiptId'] as String?;
      if (receiptId != null && heldReceiptIds.contains(receiptId)) {
        mediaHeldBack++;
        heldItemIds.add(map['id'] as String);
        continue;
      }
      itemCompanions.add(
        ItemsCompanion.insert(
          id: map['id'] as String,
          name: map['name'] as String,
          description: Value(map['description'] as String? ?? ''),
          categoryId: map['categoryId'] as String,
          roomId: map['roomId'] as String,
          containerId: Value(map['containerId'] as String?),
          purchaseDate: Value(
            map['purchaseDate'] != null
                ? DateTime.parse(map['purchaseDate'] as String)
                : null,
          ),
          purchasePriceCents: Value(
            _readIntCentsOrNull(map, 'purchasePriceCents', 'purchasePrice'),
          ),
          currentValueCents: Value(
            _readIntCentsOrNull(map, 'currentValueCents', 'currentValue'),
          ),
          replacementCostCents: Value(
            _readIntCentsOrNull(map, 'replacementCostCents', 'replacementCost'),
          ),
          condition: Value(map['condition'] as String?),
          serialNumber: Value(map['serialNumber'] as String?),
          brand: Value(map['brand'] as String?),
          model: Value(map['model'] as String?),
          asin: Value(map['asin'] as String?),
          receiptId: Value(receiptId),
          warrantyExpiration: Value(
            map['warrantyExpiration'] != null
                ? DateTime.parse(map['warrantyExpiration'] as String)
                : null,
          ),
          barcode: Value(map['barcode'] as String?),
          storeUrl: Value(map['storeUrl'] as String?),
          notes: Value(map['notes'] as String?),
          isInsured: Value(map['isInsured'] as bool? ?? false),
          createdAt: DateTime.parse(map['createdAt'] as String),
          modifiedAt: DateTime.parse(map['modifiedAt'] as String),
          nodeId: Value(map['nodeId'] as String? ?? ''),
          hlc: Value(map['hlc'] as String? ?? ''),
          quantity: Value((map['quantity'] as num?)?.toDouble()),
          quantityUnit: Value(map['quantityUnit'] as String?),
          lowStockThreshold: Value(
            (map['lowStockThreshold'] as num?)?.toDouble(),
          ),
          creatorProfileId: Value(map['creatorProfileId'] as String?),
          ownerProfileId: Value(map['ownerProfileId'] as String?),
          isDeleted: Value(map['isDeleted'] as bool? ?? false),
        ),
      );
    }

    final loanCompanions = [
      for (final l in (content['loans'] as List<dynamic>?) ?? const [])
        if (!heldItemIds.contains((l as Map<String, dynamic>)['itemId']))
          LoansCompanion.insert(
            id: l['id'] as String,
            itemId: l['itemId'] as String,
            borrowerName: l['borrowerName'] as String,
            expectedReturnDate: Value(
              l['expectedReturnDate'] != null
                  ? DateTime.parse(l['expectedReturnDate'] as String)
                  : null,
            ),
            notes: Value(l['notes'] as String?),
            returnedAt: Value(
              l['returnedAt'] != null
                  ? DateTime.parse(l['returnedAt'] as String)
                  : null,
            ),
            createdAt: DateTime.parse(l['createdAt'] as String),
            modifiedAt: DateTime.parse(l['modifiedAt'] as String),
            nodeId: Value(l['nodeId'] as String? ?? ''),
            hlc: Value(l['hlc'] as String? ?? ''),
            isDeleted: Value(l['isDeleted'] as bool? ?? false),
          ),
    ];

    final itemTagCompanions = [
      for (final it in (content['itemTags'] as List<dynamic>?) ?? const [])
        if (!heldItemIds.contains((it as Map<String, dynamic>)['itemId']))
          ItemTagsCompanion.insert(
            itemId: it['itemId'] as String,
            tagId: it['tagId'] as String,
            createdAt: DateTime.parse(it['createdAt'] as String),
            nodeId: Value(it['nodeId'] as String? ?? ''),
            hlc: Value(it['hlc'] as String? ?? ''),
            isDeleted: Value(it['isDeleted'] as bool? ?? false),
            deletedWithItemAt: Value(
              it['deletedWithItemAt'] is String
                  ? DateTime.parse(it['deletedWithItemAt'] as String)
                  : null,
            ),
          ),
    ];

    final photoCompanions = <PhotosCompanion>[];
    for (final ph in (content['photos'] as List<dynamic>?) ?? const []) {
      final map = ph as Map<String, dynamic>;
      if (heldItemIds.contains(map['itemId'])) {
        mediaHeldBack++;
        continue;
      }
      final rawPath = map['filePath'] as String?;
      if (!_isPathSafe(rawPath, photoRoot)) {
        if (kDebugMode) {
          debugPrint(
            '[DatabaseSnapshotCodec] Skipping photo with unsafe filePath: $rawPath',
          );
        }
        continue;
      }
      final id = map['id'] as String;
      final isDeleted = map['isDeleted'] as bool? ?? false;
      final mediaHash = map['mediaHash'] as String?;

      Value<Uint8List?> bytesValue = const Value.absent();
      Value<Uint8List?> thumbValue = const Value.absent();

      if (isDeleted) {
        bytesValue = const Value(null);
        thumbValue = const Value(null);
      } else if (mediaHash != null && mediaHash.isNotEmpty) {
        final resolved = _resolveVerifiedBlob(
          mediaHash,
          mediaBlobs,
          localMediaByHash,
        );
        if (resolved == null && holdBackHollowMedia) {
          mediaHeldBack++;
          continue;
        }
        if (resolved != null) {
          bytesValue = Value(resolved);
          thumbValue = Value(buildThumbnailBytes(resolved));
        }
      } else if (preservedPhotos.containsKey(id)) {
        final preserved = preservedPhotos[id]!;
        bytesValue = Value(preserved.bytes);
        thumbValue = Value(preserved.thumb);
      } else if (holdBackHollowMedia &&
          (rawPath == null || rawPath.isEmpty) &&
          !existingPhotoIdsWithBytes.contains(id)) {
        // Never create a hollow ghost photo row with empty filePath and null bytes.
        mediaHeldBack++;
        continue;
      }

      photoCompanions.add(
        PhotosCompanion.insert(
          id: id,
          itemId: map['itemId'] as String,
          filePath: map['filePath'] as String,
          bytes: bytesValue,
          thumbBytes: thumbValue,
          isPrimary: Value(map['isPrimary'] as bool? ?? false),
          source: Value(map['source'] as String? ?? 'camera'),
          capturedAt: DateTime.parse(map['capturedAt'] as String),
          createdAt: DateTime.parse(map['createdAt'] as String),
          modifiedAt: DateTime.parse(map['modifiedAt'] as String),
          nodeId: Value(map['nodeId'] as String? ?? ''),
          hlc: Value(map['hlc'] as String? ?? ''),
          isDeleted: Value(isDeleted),
          deletedWithItemAt: Value(
            map['deletedWithItemAt'] is String
                ? DateTime.parse(map['deletedWithItemAt'] as String)
                : null,
          ),
        ),
      );
    }

    final priceHistoryCompanions = [
      for (final ph in (content['priceHistory'] as List<dynamic>?) ?? const [])
        if (!heldItemIds.contains((ph as Map<String, dynamic>)['itemId']))
          PriceHistoryEntriesCompanion.insert(
            id: ph['id'] as String,
            itemId: ph['itemId'] as String,
            priceCents: _readIntCents(ph, 'priceCents', 'price'),
            source: ph['source'] as String? ?? 'manual',
            recordedAt: DateTime.parse(ph['recordedAt'] as String),
            nodeId: Value(ph['nodeId'] as String? ?? ''),
            hlc: Value(ph['hlc'] as String? ?? ''),
            isDeleted: Value(ph['isDeleted'] as bool? ?? false),
          ),
    ];

    final policyCompanions = [
      for (final p in (content['policies'] as List<dynamic>?) ?? const [])
        () {
          final map = p as Map<String, dynamic>;
          return PoliciesCompanion.insert(
            id: map['id'] as String,
            propertyId: map['propertyId'] as String,
            provider: map['provider'] as String,
            policyNumber: Value(map['policyNumber'] as String?),
            coverageAmountCents: Value(
              _readIntCentsOrNull(map, 'coverageAmountCents', 'coverageAmount'),
            ),
            deductibleCents: Value(
              _readIntCentsOrNull(map, 'deductibleCents', 'deductible'),
            ),
            premiumCents: Value(
              _readIntCentsOrNull(map, 'premiumCents', 'premium'),
            ),
            expiryDate: Value(
              map['expiryDate'] != null
                  ? DateTime.parse(map['expiryDate'] as String)
                  : null,
            ),
            createdAt: DateTime.parse(map['createdAt'] as String),
            modifiedAt: DateTime.parse(map['modifiedAt'] as String),
            nodeId: Value(map['nodeId'] as String? ?? ''),
            hlc: Value(map['hlc'] as String? ?? ''),
            isDeleted: Value(map['isDeleted'] as bool? ?? false),
          );
        }(),
    ];

    final maintenanceLogCompanions = [
      for (final ml
          in (content['maintenanceLogs'] as List<dynamic>?) ?? const [])
        if (!heldItemIds.contains((ml as Map<String, dynamic>)['itemId']))
          MaintenanceLogsCompanion.insert(
            id: ml['id'] as String,
            itemId: Value(ml['itemId'] as String?),
            propertyId: Value(ml['propertyId'] as String?),
            title: ml['title'] as String,
            description: Value(ml['description'] as String?),
            costCents: Value(_readIntCentsOrNull(ml, 'costCents', 'cost')),
            performedAt: DateTime.parse(ml['performedAt'] as String),
            nextDueAt: Value(
              ml['nextDueAt'] != null
                  ? DateTime.parse(ml['nextDueAt'] as String)
                  : null,
            ),
            servicedBy: Value(ml['servicedBy'] as String?),
            createdAt: DateTime.parse(ml['createdAt'] as String),
            modifiedAt: DateTime.parse(ml['modifiedAt'] as String),
            nodeId: Value(ml['nodeId'] as String? ?? ''),
            hlc: Value(ml['hlc'] as String? ?? ''),
            isDeleted: Value(ml['isDeleted'] as bool? ?? false),
          ),
    ];

    final appraisalCompanions = [
      for (final a in (content['appraisals'] as List<dynamic>?) ?? const [])
        if (!heldItemIds.contains((a as Map<String, dynamic>)['itemId']))
          AppraisalsCompanion.insert(
            id: a['id'] as String,
            itemId: a['itemId'] as String,
            mode: a['mode'] as String,
            valueCents: _readIntCents(a, 'valueCents', 'value'),
            currency: Value(a['currency'] as String? ?? 'USD'),
            confidence: Value((a['confidence'] as num?)?.toDouble() ?? 0.5),
            sourceUrls: Value(a['sourceUrls'] as String? ?? '[]'),
            itemModelKey: a['itemModelKey'] as String,
            countryCode: Value(a['countryCode'] as String? ?? 'US'),
            queriedAt: a['queriedAt'] as int,
            expiresAt: a['expiresAt'] as int,
            nodeId: Value(a['nodeId'] as String? ?? ''),
            hlc: Value(a['hlc'] as String? ?? ''),
            isDeleted: Value(a['isDeleted'] as bool? ?? false),
            deletedWithItemAt: Value(
              a['deletedWithItemAt'] is String
                  ? DateTime.parse(a['deletedWithItemAt'] as String)
                  : null,
            ),
          ),
    ];

    return _BuiltCompanions(
      properties: propertyCompanions,
      rooms: roomCompanions,
      containers: containerCompanions,
      categories: categoryCompanions,
      tags: tagCompanions,
      profiles: profileCompanions,
      receipts: receiptCompanions,
      items: itemCompanions,
      loans: loanCompanions,
      itemTags: itemTagCompanions,
      photos: photoCompanions,
      priceHistory: priceHistoryCompanions,
      policies: policyCompanions,
      maintenanceLogs: maintenanceLogCompanions,
      appraisals: appraisalCompanions,
      mediaHeldBack: mediaHeldBack,
    );
  }

  Future<void> _writeCompanionsBatch(_BuiltCompanions built) async {
    await _db.batch((b) {
      if (built.properties.isNotEmpty) {
        b.insertAllOnConflictUpdate(_db.properties, built.properties);
      }
      if (built.rooms.isNotEmpty) {
        b.insertAllOnConflictUpdate(_db.rooms, built.rooms);
      }
      if (built.containers.isNotEmpty) {
        b.insertAllOnConflictUpdate(_db.storageContainers, built.containers);
      }
      if (built.categories.isNotEmpty) {
        b.insertAllOnConflictUpdate(_db.categories, built.categories);
      }
      if (built.tags.isNotEmpty) {
        b.insertAllOnConflictUpdate(_db.tags, built.tags);
      }
      if (built.profiles.isNotEmpty) {
        b.insertAllOnConflictUpdate(_db.profiles, built.profiles);
      }
      if (built.receipts.isNotEmpty) {
        b.insertAllOnConflictUpdate(_db.receipts, built.receipts);
      }
      if (built.items.isNotEmpty) {
        b.insertAllOnConflictUpdate(_db.items, built.items);
      }
      if (built.loans.isNotEmpty) {
        b.insertAllOnConflictUpdate(_db.loans, built.loans);
      }
      if (built.itemTags.isNotEmpty) {
        b.insertAllOnConflictUpdate(_db.itemTags, built.itemTags);
      }
      if (built.photos.isNotEmpty) {
        b.insertAllOnConflictUpdate(_db.photos, built.photos);
      }
      if (built.priceHistory.isNotEmpty) {
        b.insertAllOnConflictUpdate(
          _db.priceHistoryEntries,
          built.priceHistory,
        );
      }
      if (built.policies.isNotEmpty) {
        b.insertAllOnConflictUpdate(_db.policies, built.policies);
      }
      if (built.maintenanceLogs.isNotEmpty) {
        b.insertAllOnConflictUpdate(
          _db.maintenanceLogs,
          built.maintenanceLogs,
        );
      }
      if (built.appraisals.isNotEmpty) {
        b.insertAllOnConflictUpdate(_db.appraisals, built.appraisals);
      }
    });
  }

  Map<String, dynamic> _propertyToMap(Property p) => {
    'id': p.id,
    'name': p.name,
    'address': p.address,
    'type': p.type,
    'createdAt': p.createdAt.toIso8601String(),
    'modifiedAt': p.modifiedAt.toIso8601String(),
    'nodeId': p.nodeId,
    'hlc': p.hlc,
    'isDeleted': p.isDeleted,
  };

  Map<String, dynamic> _roomToMap(Room r) => {
    'id': r.id,
    'propertyId': r.propertyId,
    'parentId': r.parentId,
    'name': r.name,
    'floor': r.floor,
    'sortOrder': r.sortOrder,
    'photoPath': r.photoPath,
    'createdAt': r.createdAt.toIso8601String(),
    'modifiedAt': r.modifiedAt.toIso8601String(),
    'nodeId': r.nodeId,
    'hlc': r.hlc,
    'isDeleted': r.isDeleted,
  };

  Map<String, dynamic> _containerToMap(StorageContainer c) => {
    'id': c.id,
    'roomId': c.roomId,
    'name': c.name,
    'type': c.type,
    'createdAt': c.createdAt.toIso8601String(),
    'modifiedAt': c.modifiedAt.toIso8601String(),
    'nodeId': c.nodeId,
    'hlc': c.hlc,
    'isDeleted': c.isDeleted,
  };

  Map<String, dynamic> _categoryToMap(Category c) => {
    'id': c.id,
    'name': c.name,
    'parentId': c.parentId,
    'iconCodePoint': c.iconCodePoint,
    'createdAt': c.createdAt.toIso8601String(),
    'modifiedAt': c.modifiedAt.toIso8601String(),
    'nodeId': c.nodeId,
    'hlc': c.hlc,
    'isDeleted': c.isDeleted,
  };

  Map<String, dynamic> _itemToMap(Item i) => {
    'id': i.id,
    'name': i.name,
    'description': i.description,
    'categoryId': i.categoryId,
    'roomId': i.roomId,
    'containerId': i.containerId,
    'purchaseDate': i.purchaseDate?.toIso8601String(),
    'purchasePriceCents': i.purchasePriceCents,
    'currentValueCents': i.currentValueCents,
    'replacementCostCents': i.replacementCostCents,
    'condition': i.condition,
    'serialNumber': i.serialNumber,
    'warrantyExpiration': i.warrantyExpiration?.toIso8601String(),
    'brand': i.brand,
    'model': i.model,
    'asin': i.asin,
    'receiptId': i.receiptId,
    'barcode': i.barcode,
    'storeUrl': i.storeUrl,
    'notes': i.notes,
    'isInsured': i.isInsured,
    'createdAt': i.createdAt.toIso8601String(),
    'modifiedAt': i.modifiedAt.toIso8601String(),
    'nodeId': i.nodeId,
    'hlc': i.hlc,
    'quantity': i.quantity,
    'quantityUnit': i.quantityUnit,
    'lowStockThreshold': i.lowStockThreshold,
    'creatorProfileId': i.creatorProfileId,
    'ownerProfileId': i.ownerProfileId,
    'isDeleted': i.isDeleted,
  };

  Map<String, dynamic> _tagToMap(Tag t) => {
    'id': t.id,
    'name': t.name,
    'color': t.color,
    'createdAt': t.createdAt.toIso8601String(),
    'modifiedAt': t.modifiedAt.toIso8601String(),
    'nodeId': t.nodeId,
    'hlc': t.hlc,
    'isDeleted': t.isDeleted,
  };

  Map<String, dynamic> _itemTagToMap(ItemTag it) => {
    'itemId': it.itemId,
    'tagId': it.tagId,
    'createdAt': it.createdAt.toIso8601String(),
    'nodeId': it.nodeId,
    'hlc': it.hlc,
    'isDeleted': it.isDeleted,
    'deletedWithItemAt': it.deletedWithItemAt?.toIso8601String(),
  };

  Map<String, dynamic> _photoToMap(Photo p, {required bool includeMediaHash}) {
    final bytes = p.bytes;
    final hasBlob = includeMediaHash && !p.isDeleted && bytes != null && bytes.isNotEmpty;
    return {
      'id': p.id,
      'itemId': p.itemId,
      'filePath': p.filePath,
      'isPrimary': p.isPrimary,
      'source': p.source,
      'capturedAt': p.capturedAt.toIso8601String(),
      'createdAt': p.createdAt.toIso8601String(),
      'modifiedAt': p.modifiedAt.toIso8601String(),
      'nodeId': p.nodeId,
      'hlc': p.hlc,
      'isDeleted': p.isDeleted,
      'deletedWithItemAt': p.deletedWithItemAt?.toIso8601String(),
      if (hasBlob) 'mediaHash': sha256Hex(bytes),
      if (hasBlob) 'mediaSize': bytes.length,
    };
  }

  Map<String, dynamic> _receiptToMap(
    Receipt r, {
    required bool includeMediaHash,
  }) {
    final bytes = r.photoBytes;
    final hasBlob = includeMediaHash && !r.isDeleted && bytes != null && bytes.isNotEmpty;
    return {
      'id': r.id,
      'itemId': r.itemId,
      'photoPath': r.photoPath,
      'storeName': r.storeName,
      'purchaseDate': r.purchaseDate?.toIso8601String(),
      'totalAmountCents': r.totalAmountCents,
      'ocrText': r.ocrText,
      'createdAt': r.createdAt.toIso8601String(),
      'nodeId': r.nodeId,
      'hlc': r.hlc,
      'isDeleted': r.isDeleted,
      if (hasBlob) 'mediaHash': sha256Hex(bytes),
      if (hasBlob) 'mediaSize': bytes.length,
    };
  }

  Map<String, dynamic> _priceHistoryToMap(PriceHistoryEntry p) => {
    'id': p.id,
    'itemId': p.itemId,
    'priceCents': p.priceCents,
    'source': p.source,
    'recordedAt': p.recordedAt.toIso8601String(),
    'nodeId': p.nodeId,
    'hlc': p.hlc,
    'isDeleted': p.isDeleted,
  };

  Map<String, dynamic> _policyToMap(Policy p) => {
    'id': p.id,
    'propertyId': p.propertyId,
    'provider': p.provider,
    'policyNumber': p.policyNumber,
    'coverageAmountCents': p.coverageAmountCents,
    'deductibleCents': p.deductibleCents,
    'premiumCents': p.premiumCents,
    'expiryDate': p.expiryDate?.toIso8601String(),
    'createdAt': p.createdAt.toIso8601String(),
    'modifiedAt': p.modifiedAt.toIso8601String(),
    'nodeId': p.nodeId,
    'hlc': p.hlc,
    'isDeleted': p.isDeleted,
  };

  Map<String, dynamic> _maintenanceLogToMap(MaintenanceLog m) => {
    'id': m.id,
    'itemId': m.itemId,
    'propertyId': m.propertyId,
    'title': m.title,
    'description': m.description,
    'costCents': m.costCents,
    'performedAt': m.performedAt.toIso8601String(),
    'nextDueAt': m.nextDueAt?.toIso8601String(),
    'servicedBy': m.servicedBy,
    'createdAt': m.createdAt.toIso8601String(),
    'modifiedAt': m.modifiedAt.toIso8601String(),
    'nodeId': m.nodeId,
    'hlc': m.hlc,
    'isDeleted': m.isDeleted,
  };

  Map<String, dynamic> _loanToMap(Loan l) => {
    'id': l.id,
    'itemId': l.itemId,
    'borrowerName': l.borrowerName,
    'expectedReturnDate': l.expectedReturnDate?.toIso8601String(),
    'notes': l.notes,
    'returnedAt': l.returnedAt?.toIso8601String(),
    'createdAt': l.createdAt.toIso8601String(),
    'modifiedAt': l.modifiedAt.toIso8601String(),
    'nodeId': l.nodeId,
    'hlc': l.hlc,
    'isDeleted': l.isDeleted,
  };

  Map<String, dynamic> _profileToMap(Profile p) => {
    'id': p.id,
    'name': p.name,
    'colorHex': p.colorHex,
    'avatarEmoji': p.avatarEmoji,
    'isDefault': p.isDefault,
    'createdAt': p.createdAt.toIso8601String(),
    'modifiedAt': p.modifiedAt.toIso8601String(),
    'nodeId': p.nodeId,
    'hlc': p.hlc,
    'isDeleted': p.isDeleted,
  };

  Map<String, dynamic> _appraisalToMap(Appraisal a) => {
    'id': a.id,
    'itemId': a.itemId,
    'mode': a.mode,
    'valueCents': a.valueCents,
    'currency': a.currency,
    'confidence': a.confidence,
    'sourceUrls': a.sourceUrls,
    'itemModelKey': a.itemModelKey,
    'countryCode': a.countryCode,
    'queriedAt': a.queriedAt,
    'expiresAt': a.expiresAt,
    'nodeId': a.nodeId,
    'hlc': a.hlc,
    'isDeleted': a.isDeleted,
    'deletedWithItemAt': a.deletedWithItemAt?.toIso8601String(),
  };
}

class _BuiltCompanions {
  final List<PropertiesCompanion> properties;
  final List<RoomsCompanion> rooms;
  final List<StorageContainersCompanion> containers;
  final List<CategoriesCompanion> categories;
  final List<TagsCompanion> tags;
  final List<ProfilesCompanion> profiles;
  final List<ReceiptsCompanion> receipts;
  final List<ItemsCompanion> items;
  final List<LoansCompanion> loans;
  final List<ItemTagsCompanion> itemTags;
  final List<PhotosCompanion> photos;
  final List<PriceHistoryEntriesCompanion> priceHistory;
  final List<PoliciesCompanion> policies;
  final List<MaintenanceLogsCompanion> maintenanceLogs;
  final List<AppraisalsCompanion> appraisals;
  final int mediaHeldBack;

  const _BuiltCompanions({
    required this.properties,
    required this.rooms,
    required this.containers,
    required this.categories,
    required this.tags,
    required this.profiles,
    required this.receipts,
    required this.items,
    required this.loans,
    required this.itemTags,
    required this.photos,
    required this.priceHistory,
    required this.policies,
    required this.maintenanceLogs,
    required this.appraisals,
    required this.mediaHeldBack,
  });

  int get totalCount =>
      properties.length +
      rooms.length +
      containers.length +
      categories.length +
      tags.length +
      profiles.length +
      receipts.length +
      items.length +
      loans.length +
      itemTags.length +
      photos.length +
      priceHistory.length +
      policies.length +
      maintenanceLogs.length +
      appraisals.length;
}
