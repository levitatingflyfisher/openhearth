import '../../services/sync/crdt_manager.dart';

/// Hands every local write its sync stamp (nodeId + HLC) atomically inside the
/// database transaction.
///
/// Yellow paper §3: an incoming row replaces the local one only when its HLC
/// is strictly greater, and an unstamped incoming row only fills a hole.
/// Because [CrdtManager] stores non-secret `sync_node_id` and `sync_hlc`
/// inside SQLite (`sync_metadata`), clock advancement shares the exact same
/// failure domain and transaction boundary as the row write itself. There is
/// no silent unstamped `op(null)` fallback when a clock is configured.
class SyncStamp {
  const SyncStamp([this._crdt]);

  /// No stamping (tests and tools that intentionally run without a clock).
  static const none = SyncStamp();

  final CrdtManager? _crdt;

  Future<T> write<T>(Future<T> Function(CrdtManager? crdt) op) async {
    final crdt = _crdt;
    if (crdt == null) return op(null);
    final db = crdt.database;
    if (db != null) {
      return db.transaction(() => op(crdt));
    }
    return op(crdt);
  }
}
