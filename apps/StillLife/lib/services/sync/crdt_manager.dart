import 'package:crdt/crdt.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import '../database/database.dart';

const _nodeIdKey = 'sync_node_id';
const _hlcKey = 'sync_hlc';
const _syncSecretKey = 'sync_secret';

/// Manages the node identity, Hybrid Logical Clock, and sync secret for CRDT sync.
///
/// Only the shared pairing secret (`sync_secret`) lives in [FlutterSecureStorage].
/// Non-secret causal-ordering state (`sync_node_id`, `sync_hlc`) lives inside
/// [AppDatabase.syncMetadata] so clock advancement shares the exact same
/// failure domain and SQLite transaction boundary as row mutations.
class CrdtManager {
  final FlutterSecureStorage _storage;
  final AppDatabase _db;

  Hlc _hlc = Hlc.zero('');
  bool _floorInitialized = false;

  CrdtManager(this._storage, {required AppDatabase db}) : _db = db;

  /// The backing database that owns non-secret sync metadata (`sync_node_id`,
  /// `sync_hlc`). Exposed so [SyncStamp] can advance the clock inside the same
  /// SQLite transaction as a row write.
  AppDatabase? get database => _db;

  /// The in-flight or finished mint, memoized as a Future so concurrent first
  /// callers always observe one identical identity or secret.
  Future<String>? _nodeIdOnce;
  Future<String>? _syncSecretOnce;

  /// Returns the persistent node UUID for this device.
  /// Stored in local SQLite metadata (`sync_metadata`), never in the OS keystore.
  Future<String> getNodeId() => _nodeIdOnce ??= _readOrMintNodeId();

  Future<String> _readOrMintNodeId() async {
    final stored = await _db.getSyncMetadata(_nodeIdKey);
    if (stored != null && stored.isNotEmpty) return stored;
    final minted = const Uuid().v4();
    await _db.setSyncMetadata(_nodeIdKey, minted);
    return minted;
  }

  /// Returns the shared sync secret for this device (used to authenticate LAN sync).
  /// Generated on first call and stored in secure storage.
  Future<String> getSyncSecret() =>
      _syncSecretOnce ??= _readOrMintSecret(_syncSecretKey);

  Future<String> _readOrMintSecret(String key) async {
    final stored = await _storage.read(key: key);
    if (stored != null && stored.isNotEmpty) return stored;
    final minted = const Uuid().v4();
    await _storage.write(key: key, value: minted);
    return minted;
  }

  /// Minimum acceptable sync secret length, in characters.
  static const int minSyncSecretLength = 16;

  /// Replaces the sync secret (e.g. user copies code from another device).
  ///
  /// Throws [ArgumentError] if [secret] is shorter than
  /// [minSyncSecretLength] characters.
  Future<void> setSyncSecret(String secret) async {
    if (secret.length < minSyncSecretLength) {
      throw ArgumentError.value(
        secret,
        'secret',
        'Sync code must be at least $minSyncSecretLength characters.',
      );
    }
    _syncSecretOnce = Future.value(secret);
    await _storage.write(key: _syncSecretKey, value: secret);
  }

  /// The current in-memory HLC value without advancing it.
  Hlc get currentHlc => _hlc;

  /// Serializes clock mutations so concurrent callers receive strictly
  /// increasing, unique stamps.
  Future<void> _queue = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() op) {
    final result = _queue.then((_) => op());
    _queue = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  /// Ensures [_hlc] is initialized to at least the max of:
  /// - the persisted `sync_hlc` in `sync_metadata`, and
  /// - the highest valid HLC across all CRDT-stamped rows in [_db].
  Future<void> _ensureFloor(String nodeId) async {
    if (_floorInitialized && _hlc.nodeId == nodeId) return;
    final storedRaw = await _db.getSyncMetadata(_hlcKey);
    var floor = _parseWithNode(storedRaw, nodeId);

    final maxRow = await _db.maxStoredRowHlc();
    if (maxRow != null) {
      floor = _advanceFloor(floor, maxRow, nodeId);
    }
    if (_hlc.nodeId.isNotEmpty) {
      floor = _advanceFloor(floor, _hlc, nodeId);
    }

    _hlc = floor;
    _floorInitialized = true;
  }

  /// Advances [base] so its logical timestamp and counter are at least as high
  /// as [candidate], keeping [nodeId] as the local node identifier.
  static Hlc _advanceFloor(Hlc base, Hlc candidate, String nodeId) {
    if (candidate.dateTime.isAfter(base.dateTime)) {
      return Hlc(candidate.dateTime, candidate.counter, nodeId);
    }
    if (candidate.dateTime.isAtSameMomentAs(base.dateTime) &&
        candidate.counter > base.counter) {
      return Hlc(base.dateTime, candidate.counter, nodeId);
    }
    return Hlc(base.dateTime, base.counter, nodeId);
  }

  /// Re-computes the HLC floor from the database (for example after a full
  /// point-in-time backup restore) and persists it to `sync_metadata`.
  Future<Hlc> syncFloorFromDatabase({String? restoredHlc}) =>
      _serialized(() async {
        final nodeId = await getNodeId();
        _floorInitialized = false;
        await _ensureFloor(nodeId);
        if (restoredHlc != null && restoredHlc.isNotEmpty) {
          try {
            final parsed = Hlc.parse(restoredHlc);
            _hlc = _advanceFloor(_hlc, parsed, nodeId);
          } catch (_) {
            // Ignore malformed external floor.
          }
        }
        await _db.setSyncMetadata(_hlcKey, _hlc.toString());
        return _hlc;
      });

  /// Returns the next monotonically-increasing HLC timestamp, persisting it
  /// into SQLite (`sync_metadata`). When called inside an active
  /// `db.transaction`, this write commits atomically with the caller's rows.
  Future<Hlc> nextHlc() => _serialized(() async {
    final nodeId = await getNodeId();
    await _ensureFloor(nodeId);
    final now = DateTime.now().toUtc();
    // If local wall time lags behind our persisted floor (for example after
    // NTP step-back or restoring a snapshot from a peer slightly ahead), pin
    // wallTime to the floor so Hlc.increment advances the logical counter
    // monotonically instead of throwing ClockDriftException.
    final effectiveWall = now.isBefore(_hlc.dateTime) ? _hlc.dateTime : now;
    _hlc = _hlc.increment(wallTime: effectiveWall);
    await _db.setSyncMetadata(_hlcKey, _hlc.toString());
    return _hlc;
  });

  /// A corrupt stored clock recovers cleanly from the row floor / zero instead
  /// of throwing and wedging local writes.
  static Hlc _parseWithNode(String? stored, String nodeId) {
    if (stored == null || stored.isEmpty) return Hlc.zero(nodeId);
    try {
      final parsed = Hlc.parse(stored);
      return Hlc(parsed.dateTime, parsed.counter, nodeId);
    } catch (_) {
      return Hlc.zero(nodeId);
    }
  }

  /// Merges a remote HLC into the local clock (LWW: takes the max) and persists
  /// to SQLite (`sync_metadata`).
  Future<Hlc> mergeHlc(String remoteHlcStr) {
    if (remoteHlcStr.isEmpty) return Future.value(_hlc);
    return _serialized(() async {
      final nodeId = await getNodeId();
      await _ensureFloor(nodeId);
      try {
        final remote = Hlc.parse(remoteHlcStr);
        _hlc = _hlc.merge(remote);
        await _db.setSyncMetadata(_hlcKey, _hlc.toString());
        return _hlc;
      } catch (_) {
        // A bad remote stamp never breaks local time.
        return _hlc;
      }
    });
  }
}
