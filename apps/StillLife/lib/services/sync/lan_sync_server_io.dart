import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

import 'changeset.dart';
import 'crdt_manager.dart';
import 'database_snapshot_codec.dart';
import 'merge_engine.dart';
import 'replay_challenge_store.dart';
import 'sync_codec.dart';

const _syncPort = 8420;

/// Header carrying the single-use replay challenge on `/sync/import`.
const _challengeHeader = 'x-sync-challenge';

final _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');

/// Embedded HTTP server exposing Still Life sync endpoints on the LAN.
///
/// The wire is encrypted end to end: `/sync/export`, `/sync/import`, and
/// `/sync/media/<sha256>` bodies are binary AEAD frames ([SyncCodec]) sealed
/// under a key HKDF-derived from the shared sync secret. `/sync/status` stays
/// a minimal cleartext probe that negotiates the protocol version and issues
/// a single-use replay challenge. There is no plaintext-body path.
///
/// Changesets use typed integer-cent rows ([DatabaseSnapshotCodec]) with
/// content-addressed SHA-256 media descriptors; binary photo/receipt BLOBs
/// travel over `/sync/media/<sha256>` so peers never create hollow ghost rows.
class LanSyncServer {
  final CrdtManager _crdtManager;
  final DatabaseSnapshotCodec _snapshotCodec;
  final SyncCodec _codec;
  final ReplayChallengeStore _challenges;
  final int _port;

  HttpServer? _server;
  MergeEngine? _mergeEngine;

  // Bounded content-addressed staging buffer for media blobs uploaded just
  // before `/sync/import`. Keyed by lowercase SHA-256 hex digest.
  final LinkedHashMap<String, Uint8List> _stagedMedia =
      LinkedHashMap<String, Uint8List>();
  int _stagedMediaBytes = 0;

  static const int _maxStagedMediaEntries = 64;
  static const int _maxStagedMediaTotalBytes = 64 * 1024 * 1024;
  static const int _maxMediaBlobBytes = 10 * 1024 * 1024;
  static const int _maxMediaFrameBytes =
      _maxMediaBlobBytes + SyncCodec.frameOverhead;

  LanSyncServer({
    required CrdtManager crdtManager,
    required DatabaseSnapshotCodec snapshotCodec,
    SyncCodec? codec,
    ReplayChallengeStore? challenges,
    int port = _syncPort,
  }) : _crdtManager = crdtManager,
       _snapshotCodec = snapshotCodec,
       _codec = codec ?? SyncCodec(),
       _challenges = challenges ?? ReplayChallengeStore(),
       _port = port;

  bool get isRunning => _server != null;

  /// The port this server binds, exposed so a caller can discover the actual
  /// port when bound to an ephemeral one.
  int get port => _server?.port ?? _port;

  /// Middleware that logs request method + path in debug builds only.
  /// Never logs headers or request bodies.
  Middleware _redactedLogger() {
    return (Handler inner) {
      return (Request req) async {
        if (kDebugMode) {
          debugPrint('[LanSyncServer] ${req.method} ${req.requestedUri.path}');
        }
        return inner(req);
      };
    };
  }

  /// Starts listening on 0.0.0.0:[_port].
  Future<void> start() async {
    if (_server != null) return;

    _mergeEngine = MergeEngine(
      snapshotCodec: _snapshotCodec,
      crdtManager: _crdtManager,
    );

    final router = Router()
      ..get('/sync/status', _handleStatus)
      ..get('/sync/export', _handleExport)
      ..post('/sync/import', _handleImport)
      ..head('/sync/media/<hash>', _handleMediaHead)
      ..get('/sync/media/<hash>', _handleMediaGet)
      ..put('/sync/media/<hash>', _handleMediaPut);

    final handler = const Pipeline()
        .addMiddleware(_redactedLogger())
        .addHandler(router.call);

    _server = await shelf_io.serve(handler, InternetAddress.anyIPv4, _port);
  }

  /// Stops the server and clears staged media.
  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    _stagedMedia.clear();
    _stagedMediaBytes = 0;
  }

  Future<Uint8List> _key() async =>
      SyncCodec.deriveKey(await _crdtManager.getSyncSecret());

  Future<Response> _handleStatus(Request request) async {
    final nodeId = await _crdtManager.getNodeId();
    // Read-only status probe uses currentHlc with no side effects.
    final hlcStr = _crdtManager.currentHlc.toString();
    final challenge = _challenges.issue();

    return Response.ok(
      const JsonEncoder().convert({
        'nodeId': nodeId,
        'hlc': hlcStr,
        'proto': SyncCodec.protocolVersion,
        'challenge': challenge,
      }),
      headers: {'content-type': 'application/json'},
    );
  }

  /// `/sync/export`: returns the typed integer-cent local snapshot as an
  /// encrypted binary frame, including content-addressed media hashes.
  Future<Response> _handleExport(Request request) async {
    final nodeId = await _crdtManager.getNodeId();
    final hlc = await _crdtManager.nextHlc();
    final data = await _snapshotCodec.exportTypedData(includeMediaHashes: true);

    final changeset = SyncChangeset(
      senderNodeId: nodeId,
      senderHlc: hlc.toString(),
      data: data,
    );

    final frame = await _codec.seal(
      Uint8List.fromList(utf8.encode(changeset.toJsonString())),
      await _key(),
      endpointTag: SyncCodec.endpointExport,
    );

    return Response.ok(
      frame,
      headers: {'content-type': 'application/octet-stream'},
    );
  }

  Future<Response> _handleMediaHead(Request request, String hash) async {
    if (!_sha256HexPattern.hasMatch(hash)) {
      return Response(400);
    }
    if (_stagedMedia.containsKey(hash)) {
      return Response.ok(null);
    }
    final local = await _snapshotCodec.findMediaByHash(hash);
    return local != null ? Response.ok(null) : Response.notFound(null);
  }

  Future<Response> _handleMediaGet(Request request, String hash) async {
    if (!_sha256HexPattern.hasMatch(hash)) {
      return Response(
        400,
        body: const JsonEncoder().convert({'error': 'Invalid media hash.'}),
        headers: {'content-type': 'application/json'},
      );
    }
    final blob =
        _stagedMedia[hash] ?? await _snapshotCodec.findMediaByHash(hash);
    if (blob == null) {
      return Response.notFound(
        const JsonEncoder().convert({'error': 'Media not found.'}),
        headers: {'content-type': 'application/json'},
      );
    }
    final frame = await _codec.seal(
      blob,
      await _key(),
      endpointTag: SyncCodec.endpointMedia,
      challenge: Uint8List.fromList(utf8.encode(hash)),
    );
    return Response.ok(
      frame,
      headers: {'content-type': 'application/octet-stream'},
    );
  }

  Future<Response> _handleMediaPut(Request request, String hash) async {
    if (!_sha256HexPattern.hasMatch(hash)) {
      return Response(
        400,
        body: const JsonEncoder().convert({'error': 'Invalid media hash.'}),
        headers: {'content-type': 'application/json'},
      );
    }
    final declaredLen = request.contentLength;
    if (declaredLen != null && declaredLen > _maxMediaFrameBytes) {
      return _tooLarge();
    }

    final builder = BytesBuilder(copy: false);
    await for (final chunk in request.read()) {
      builder.add(chunk);
      if (builder.length > _maxMediaFrameBytes) {
        return _tooLarge();
      }
    }
    final frame = builder.takeBytes();

    final Uint8List plaintext;
    try {
      plaintext = await _codec.open(
        frame,
        await _key(),
        endpointTag: SyncCodec.endpointMedia,
        challenge: Uint8List.fromList(utf8.encode(hash)),
      );
    } on SanctuaryAuthException catch (e) {
      return Response(
        400,
        body: const JsonEncoder().convert({'error': e.message}),
        headers: {'content-type': 'application/json'},
      );
    }

    if (plaintext.length > _maxMediaBlobBytes) {
      return _tooLarge();
    }
    if (DatabaseSnapshotCodec.sha256Hex(plaintext) != hash) {
      return Response(
        400,
        body: const JsonEncoder().convert({'error': 'Media digest mismatch.'}),
        headers: {'content-type': 'application/json'},
      );
    }

    _stageMediaBlob(hash, plaintext);
    return Response.ok(
      const JsonEncoder().convert({'stored': true}),
      headers: {'content-type': 'application/json'},
    );
  }

  void _stageMediaBlob(String hash, Uint8List bytes) {
    final existing = _stagedMedia.remove(hash);
    if (existing != null) {
      _stagedMediaBytes -= existing.length;
    }
    while (_stagedMedia.isNotEmpty &&
        (_stagedMedia.length >= _maxStagedMediaEntries ||
            _stagedMediaBytes + bytes.length > _maxStagedMediaTotalBytes)) {
      final oldestKey = _stagedMedia.keys.first;
      final removed = _stagedMedia.remove(oldestKey);
      if (removed != null) _stagedMediaBytes -= removed.length;
    }
    _stagedMedia[hash] = bytes;
    _stagedMediaBytes += bytes.length;
  }

  // 20 MB, measured against the DECRYPTED changeset. The pre-read gate adds
  // the fixed AEAD overhead so a legitimately-20 MB plaintext is not rejected.
  static const _maxPlaintextBytes = 20 * 1024 * 1024;
  static const _maxFrameBytes = _maxPlaintextBytes + SyncCodec.frameOverhead;

  Future<Response> _handleImport(Request request) async {
    final declaredLen = request.contentLength;
    if (declaredLen != null && declaredLen > _maxFrameBytes) {
      return _tooLarge();
    }

    final builder = BytesBuilder(copy: false);
    await for (final chunk in request.read()) {
      builder.add(chunk);
      if (builder.length > _maxFrameBytes) {
        return _tooLarge();
      }
    }
    final frame = builder.takeBytes();

    final token = request.headers[_challengeHeader];
    final challenge = token == null ? null : _challenges.consume(token);
    if (challenge == null) {
      return Response(
        401,
        body: const JsonEncoder().convert({
          'error': 'Missing or already-used sync challenge.',
        }),
        headers: {'content-type': 'application/json'},
      );
    }

    final Uint8List plaintext;
    try {
      plaintext = await _codec.open(
        frame,
        await _key(),
        endpointTag: SyncCodec.endpointImport,
        challenge: challenge,
      );
    } on SanctuaryAuthException catch (e) {
      return Response(
        400,
        body: const JsonEncoder().convert({'error': e.message}),
        headers: {'content-type': 'application/json'},
      );
    }

    if (plaintext.length > _maxPlaintextBytes) {
      return _tooLarge();
    }

    try {
      final changeset = SyncChangeset.fromJsonString(utf8.decode(plaintext));
      final stagedSnapshot = Map<String, Uint8List>.from(_stagedMedia);
      final result = await _mergeEngine!.apply(
        changeset,
        mediaBlobs: stagedSnapshot,
      );

      if (result.isSuccess) {
        final referenced = DatabaseSnapshotCodec.referencedMediaHashes(
          changeset.data,
        );
        for (final hash in referenced) {
          final removed = _stagedMedia.remove(hash);
          if (removed != null) _stagedMediaBytes -= removed.length;
        }
      }

      final status = result.isSuccess ? 200 : 422;
      return Response(
        status,
        body: const JsonEncoder().convert({
          'recordsApplied': result.recordsApplied,
          if (result.error != null) 'error': result.error,
        }),
        headers: {'content-type': 'application/json'},
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[LanSyncServer] import merge failed: $e');
      }
      return Response.internalServerError(
        body: const JsonEncoder().convert({'error': 'Merge failed.'}),
        headers: {'content-type': 'application/json'},
      );
    }
  }

  Response _tooLarge() => Response(
    413,
    body: const JsonEncoder().convert({'error': 'Payload too large'}),
    headers: {'content-type': 'application/json'},
  );
}
