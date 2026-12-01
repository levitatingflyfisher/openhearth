import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'changeset.dart';
import 'crdt_manager.dart';
import 'database_snapshot_codec.dart';
import 'merge_engine.dart';
import 'sync_codec.dart';

/// Header carrying the single-use replay challenge on `/sync/import`.
const _challengeHeader = 'x-sync-challenge';

/// Copy shown when a peer is too old to encrypt (fail closed: never sync in
/// the clear).
const kOutdatedSyncPeerMessage =
    'Update StillLife on your other device to sync securely.';

/// Status info returned by a remote node's cleartext `/sync/status` probe.
class SyncStatus {
  final String nodeId;
  final String hlc;

  /// Wire-protocol version. Absent (an old plaintext peer) is read as `1`.
  final int proto;

  /// The single-use replay challenge to echo on the next push. Null for a peer
  /// that does not speak the encrypted protocol.
  final String? challenge;

  const SyncStatus({
    required this.nodeId,
    required this.hlc,
    this.proto = 1,
    this.challenge,
  });

  factory SyncStatus.fromJson(Map<String, dynamic> json) => SyncStatus(
    nodeId: json['nodeId'] as String? ?? '',
    hlc: json['hlc'] as String? ?? '',
    proto: json['proto'] as int? ?? 1,
    challenge: json['challenge'] as String?,
  );

  /// Whether this peer speaks the encrypted sync protocol this build requires.
  bool get supportsEncryptedSync =>
      proto >= SyncCodec.protocolVersion && challenge != null;
}

/// Base exception for typed LAN sync failures across protocol, pull-merge, and
/// push stages.
abstract class SyncException implements Exception {
  String get message;
  @override
  String toString() => message;
}

/// Thrown when a peer cannot speak the encrypted sync protocol.
class SyncProtocolException extends SyncException {
  @override
  final String message;
  SyncProtocolException([this.message = kOutdatedSyncPeerMessage]);
}

/// Thrown when merging a peer's changeset fails (for example due to a newer
/// `payloadSchemaVersion` or database error). Aborts sync before pushing.
class SyncMergeException extends SyncException {
  @override
  final String message;
  SyncMergeException(this.message);
}

/// Thrown when the peer rejects our pushed changeset (for example HTTP 422
/// or a non-null `PushResult.error`).
class SyncPushException extends SyncException {
  @override
  final String message;
  SyncPushException(this.message);
}

/// Result of pushing a changeset to a remote node.
class PushResult {
  final int recordsApplied;
  final String? error;

  const PushResult({required this.recordsApplied, this.error});

  bool get isSuccess => error == null;

  factory PushResult.fromJson(Map<String, dynamic> json) => PushResult(
    recordsApplied: json['recordsApplied'] as int? ?? 0,
    error: json['error'] as String?,
  );
}

/// HTTP client for communicating with remote LAN sync servers.
///
/// The wire is encrypted: export/import/media bodies are binary AEAD frames
/// ([SyncCodec]) sealed under the HKDF key derived from the shared sync secret.
/// Changesets carry typed integer-cent rows ([DatabaseSnapshotCodec]) and
/// content-addressed SHA-256 media descriptors; missing photo/receipt BLOBs
/// transfer over `/sync/media/<sha256>`.
class LanSyncClient {
  final CrdtManager _crdtManager;
  final DatabaseSnapshotCodec _snapshotCodec;
  final SyncCodec _codec;
  final Dio _dio;

  LanSyncClient({
    required CrdtManager crdtManager,
    required DatabaseSnapshotCodec snapshotCodec,
    SyncCodec? codec,
    Dio? dio,
  }) : _crdtManager = crdtManager,
       _snapshotCodec = snapshotCodec,
       _codec = codec ?? SyncCodec(),
       _dio =
           dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 5)));

  String _baseUrl(String host, int port) => 'http://$host:$port';

  Future<Uint8List> _key() async =>
      SyncCodec.deriveKey(await _crdtManager.getSyncSecret());

  static Map<String, dynamic> _asMap(dynamic data) => data is String
      ? json.decode(data) as Map<String, dynamic>
      : data as Map<String, dynamic>;

  /// Fetches status from a remote node (cleartext capability probe).
  Future<SyncStatus> getStatus(String host, int port) async {
    final response = await _dio.get<dynamic>(
      '${_baseUrl(host, port)}/sync/status',
    );
    return SyncStatus.fromJson(_asMap(response.data));
  }

  /// Fetches the full export changeset from a remote node, decrypting the
  /// binary frame. Throws on key mismatch or corrupt frame (fail closed).
  Future<SyncChangeset> fetchExport(String host, int port) async {
    final response = await _dio.get<List<int>>(
      '${_baseUrl(host, port)}/sync/export',
      options: Options(responseType: ResponseType.bytes),
    );
    final frame = Uint8List.fromList(response.data ?? const <int>[]);
    final plaintext = await _codec.open(
      frame,
      await _key(),
      endpointTag: SyncCodec.endpointExport,
    );
    return SyncChangeset.fromJsonString(utf8.decode(plaintext));
  }

  /// Fetches and verifies a single content-addressed encrypted media blob by
  /// its lowercase SHA-256 hex digest. Returns null if the peer reports 404.
  Future<Uint8List?> fetchMedia(String host, int port, String hash) async {
    final response = await _dio.get<List<int>>(
      '${_baseUrl(host, port)}/sync/media/$hash',
      options: Options(
        responseType: ResponseType.bytes,
        validateStatus: (s) => s != null && ((s >= 200 && s < 300) || s == 404),
      ),
    );
    if (response.statusCode == 404) return null;
    final frame = Uint8List.fromList(response.data ?? const <int>[]);
    final plaintext = await _codec.open(
      frame,
      await _key(),
      endpointTag: SyncCodec.endpointMedia,
      challenge: Uint8List.fromList(utf8.encode(hash)),
    );
    if (DatabaseSnapshotCodec.sha256Hex(plaintext) != hash) {
      throw SyncMergeException('Downloaded media failed SHA-256 verification.');
    }
    return plaintext;
  }

  /// Uploads a content-addressed encrypted media blob to the peer if the peer
  /// does not already hold it (`HEAD /sync/media/<hash>`).
  Future<void> pushMedia(
    String host,
    int port,
    String hash,
    Uint8List bytes,
  ) async {
    final headResp = await _dio.head<dynamic>(
      '${_baseUrl(host, port)}/sync/media/$hash',
      options: Options(
        validateStatus: (s) => s != null && ((s >= 200 && s < 300) || s == 404),
      ),
    );
    if (headResp.statusCode == 200) return;

    final frame = await _codec.seal(
      bytes,
      await _key(),
      endpointTag: SyncCodec.endpointMedia,
      challenge: Uint8List.fromList(utf8.encode(hash)),
    );
    final putResp = await _dio.put<dynamic>(
      '${_baseUrl(host, port)}/sync/media/$hash',
      data: Stream<List<int>>.fromIterable([frame]),
      options: Options(
        contentType: 'application/octet-stream',
        responseType: ResponseType.json,
        validateStatus: (s) => s != null && s < 500,
        headers: {Headers.contentLengthHeader: frame.length},
      ),
    );
    if (putResp.statusCode != 200) {
      final errMsg = putResp.data is Map
          ? (putResp.data as Map)['error'] as String?
          : null;
      throw SyncPushException(
        errMsg ?? 'Peer rejected media upload (HTTP ${putResp.statusCode}).',
      );
    }
  }

  /// Pushes our local export to a remote node as an encrypted frame, binding
  /// the single-use [challenge] the peer issued via `/sync/status`.
  Future<PushResult> pushExport(
    String host,
    int port,
    SyncChangeset cs, {
    required String challenge,
  }) async {
    final frame = await _codec.seal(
      Uint8List.fromList(utf8.encode(cs.toJsonString())),
      await _key(),
      endpointTag: SyncCodec.endpointImport,
      challenge: base64.decode(challenge),
    );
    final response = await _dio.post<dynamic>(
      '${_baseUrl(host, port)}/sync/import',
      // Stream the raw bytes so dio never string-encodes the frame.
      data: Stream<List<int>>.fromIterable([frame]),
      options: Options(
        contentType: 'application/octet-stream',
        responseType: ResponseType.json,
        validateStatus: (s) => s != null && ((s >= 200 && s < 300) || s == 422),
        headers: {
          _challengeHeader: challenge,
          Headers.contentLengthHeader: frame.length,
        },
      ),
    );
    final result = PushResult.fromJson(_asMap(response.data));
    if (response.statusCode == 422 && result.error == null) {
      return PushResult(
        recordsApplied: result.recordsApplied,
        error: 'Peer rejected changeset (HTTP 422).',
      );
    }
    return result;
  }

  /// Full bidirectional sync with a peer:
  /// 1. Negotiate over `/sync/status` (fail closed if peer cannot encrypt).
  /// 2. Fetch their changeset and any missing media blobs, then merge locally.
  ///    If the pull-merge fails, abort immediately with [SyncMergeException]
  ///    without pushing.
  /// 3. Build our typed integer-cent changeset, upload any media blobs the
  ///    peer lacks, and push to `/sync/import`. If the peer returns an error,
  ///    throw [SyncPushException].
  ///
  /// Returns how many of the peer's rows this device held back for a later sync.
  Future<int> syncWith(String host, int port) async {
    final status = await getStatus(host, port);
    if (!status.supportsEncryptedSync) {
      throw SyncProtocolException();
    }

    final mergeEngine = MergeEngine(
      snapshotCodec: _snapshotCodec,
      crdtManager: _crdtManager,
    );

    // Step 1: Pull changeset and any missing content-addressed media blobs.
    final remote = await fetchExport(host, port);
    final pulledMedia = <String, Uint8List>{};
    if (remote.payloadSchemaVersion <=
        SyncChangeset.currentPayloadSchemaVersion) {
      final wantedHashes = DatabaseSnapshotCodec.referencedMediaHashes(
        remote.data,
      );
      if (wantedHashes.isNotEmpty) {
        final localMedia = await _snapshotCodec.collectLocalMediaByHash();
        for (final hash in wantedHashes) {
          if (localMedia.containsKey(hash)) continue;
          final blob = await fetchMedia(host, port, hash);
          if (blob != null) {
            pulledMedia[hash] = blob;
          }
        }
      }
    }

    final merged = await mergeEngine.apply(remote, mediaBlobs: pulledMedia);
    if (!merged.isSuccess) {
      throw SyncMergeException(
        merged.error ?? 'Failed to apply remote changes.',
      );
    }

    // Step 2: Push local typed changeset and missing media blobs to remote.
    final nodeId = await _crdtManager.getNodeId();
    final hlc = await _crdtManager.nextHlc();
    final localData = await _snapshotCodec.exportTypedData(
      includeMediaHashes: true,
    );
    final outgoingHashes = DatabaseSnapshotCodec.referencedMediaHashes(
      localData,
    );
    if (outgoingHashes.isNotEmpty) {
      final localMedia = await _snapshotCodec.collectLocalMediaByHash();
      for (final hash in outgoingHashes) {
        final blob = localMedia[hash];
        if (blob != null) {
          await pushMedia(host, port, hash, blob);
        }
      }
    }

    final cs = SyncChangeset(
      senderNodeId: nodeId,
      senderHlc: hlc.toString(),
      data: localData,
    );
    final pushed = await pushExport(
      host,
      port,
      cs,
      challenge: status.challenge!,
    );
    if (!pushed.isSuccess) {
      throw SyncPushException(
        pushed.error ?? 'Peer rejected pushed changes.',
      );
    }
    return merged.heldBack;
  }
}
