import 'crdt_manager.dart';
import 'database_snapshot_codec.dart';
import 'replay_challenge_store.dart';
import 'sync_codec.dart';

/// Web stub: a browser cannot bind an HTTP server, so LAN sync is
/// native-only. API-compatible with the io implementation.
class LanSyncServer {
  final int _port;

  LanSyncServer({
    required CrdtManager crdtManager,
    required DatabaseSnapshotCodec snapshotCodec,
    SyncCodec? codec,
    ReplayChallengeStore? challenges,
    int port = 8420,
  }) : _port = port;

  bool get isRunning => false;

  int get port => _port;

  Future<void> start() async =>
      throw UnsupportedError('LAN sync is not available on web.');

  Future<void> stop() async {}
}
