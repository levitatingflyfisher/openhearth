import 'dart:typed_data';

import 'changeset.dart';
import 'crdt_manager.dart';
import 'database_snapshot_codec.dart';

/// Result of applying a remote changeset.
class MergeResult {
  final int recordsApplied;
  final String? error;

  /// Rows held back for a later sync: stamped too far ahead, waiting for a
  /// parent that has not arrived, or missing referenced media bytes.
  final int heldBack;

  const MergeResult({
    required this.recordsApplied,
    this.error,
    this.heldBack = 0,
  });

  bool get isSuccess => error == null;
}

/// Applies remote changesets directly to the local database using typed LWW
/// semantics (Last Write Wins, determined by HLC ordering), without
/// round-tripping through human JSON export/import.
class MergeEngine {
  final DatabaseSnapshotCodec _snapshotCodec;
  final CrdtManager _crdtManager;

  MergeEngine({
    required DatabaseSnapshotCodec snapshotCodec,
    required CrdtManager crdtManager,
  }) : _snapshotCodec = snapshotCodec,
       _crdtManager = crdtManager;

  /// Applies [remote] changeset to the local DB and merges the remote HLC.
  Future<MergeResult> apply(
    SyncChangeset remote, {
    Map<String, Uint8List> mediaBlobs = const {},
  }) async {
    // Fail closed on a payload from a newer app version: its semantics may
    // have changed (row shapes, units), and misreading them would corrupt
    // local data silently. Nothing is written before this check.
    if (remote.payloadSchemaVersion >
        SyncChangeset.currentPayloadSchemaVersion) {
      return MergeResult(
        recordsApplied: 0,
        error:
            'The other device runs a newer version of Still Life '
            '(sync payload v${remote.payloadSchemaVersion}, this app '
            'understands v${SyncChangeset.currentPayloadSchemaVersion}). '
            'Update this app, then sync again.',
      );
    }
    try {
      final result = await _snapshotCodec.applyLwwChangeset(
        remote.data,
        mediaBlobs: mediaBlobs,
      );
      await _crdtManager.mergeHlc(remote.senderHlc);
      return MergeResult(
        recordsApplied: result.recordsApplied,
        heldBack: result.heldBack,
      );
    } catch (e) {
      return MergeResult(recordsApplied: 0, error: e.toString());
    }
  }
}
