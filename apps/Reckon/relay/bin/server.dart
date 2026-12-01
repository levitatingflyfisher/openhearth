import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as io;

import 'package:reckonparty_relay/relay.dart';

/// Entry point for the ReckonParty sync relay.
///
/// Run locally:    dart run bin/server.dart
/// Configure:      PORT (default 8080), HOST (default 0.0.0.0),
///                 STORE_PATH (default data/relay_store.json),
///                 PARTY_TTL_HOURS (default 168),
///                 MAX_PARTIES (default 1000),
///                 MAX_BALLOTS_PER_PARTY (default 500),
///                 MAX_TOTAL_BYTES (default 67108864)
///
/// The relay is content-agnostic: it stores and returns opaque, client-encrypted
/// blobs and never interprets decision content. See README.md.
Future<void> main() async {
  final env = Platform.environment;
  final port = int.tryParse(env['PORT'] ?? '') ?? 8080;
  final host = env['HOST'] ?? '0.0.0.0';
  final storePath = env['STORE_PATH'] ?? 'data/relay_store.json';
  final ttlHours = int.tryParse(env['PARTY_TTL_HOURS'] ?? '') ?? 168;
  final maxParties = int.tryParse(env['MAX_PARTIES'] ?? '') ?? 1000;
  final maxBallotsPerParty =
      int.tryParse(env['MAX_BALLOTS_PER_PARTY'] ?? '') ?? 500;
  final maxTotalBytes =
      int.tryParse(env['MAX_TOTAL_BYTES'] ?? '') ?? 64 * 1024 * 1024;

  final store = await FileBlobStore.open(
    File(storePath),
    partyTtl: Duration(hours: ttlHours),
    maxParties: maxParties,
    maxBallotsPerParty: maxBallotsPerParty,
    maxTotalBytes: maxTotalBytes,
  );

  final handler = const Pipeline()
      .addMiddleware(logRequests())
      .addHandler(createRelayHandler(store));

  final server = await io.serve(handler, host, port);
  stdout.writeln('ReckonParty relay listening on http://${server.address.host}:'
      '${server.port} (store: $storePath)');
}
