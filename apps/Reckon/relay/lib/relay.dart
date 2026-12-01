import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'ballot_page.dart';

/// Header carrying the host capability token for party create/update/close.
const adminTokenHeader = 'x-reckon-admin-token';

/// Header carrying the per-slot voter capability token for ballot writes.
const ballotTokenHeader = 'x-reckon-ballot-token';

/// Outcome of a mutating [BlobStore] operation.
enum BlobStoreStatus {
  ok,
  notFound,
  unauthorized,
  forbidden,
  closed,
  quotaExceeded,
}

/// Storage boundary for the relay. The relay only ever moves **opaque bytes**:
/// a party blob and a set of ballot blobs, keyed by ids the client chooses.
/// Implementations must not interpret blob contents.
abstract class BlobStore {
  Future<bool> exists(String partyId);
  Future<BlobStoreStatus> putParty(
    String partyId,
    Uint8List blob, {
    required String adminToken,
  });
  Future<PartyBlobs?> getParty(String partyId);
  Future<BlobStoreStatus> putBallot(
    String partyId,
    String ballotId,
    Uint8List blob, {
    required String ballotToken,
  });
  Future<BlobStoreStatus> close(String partyId, {required String adminToken});
}

/// What a relay knows about one party: an opaque party blob, whether it's been
/// closed, and the opaque ballot blobs submitted so far (keyed by ballot id).
class PartyBlobs {
  PartyBlobs({required this.party, required this.closed, required this.ballots});
  final Uint8List party;
  final bool closed;
  final Map<String, Uint8List> ballots;
}

class _Entry {
  _Entry({
    required this.party,
    required this.adminToken,
    required this.updatedAt,
    this.closed = false,
  });

  Uint8List party;
  final String adminToken;
  DateTime updatedAt;
  bool closed;
  final Map<String, Uint8List> ballots = {};
  final Map<String, String> ballotTokens = {};

  int get byteSize {
    var total = party.length;
    for (final b in ballots.values) {
      total += b.length;
    }
    return total;
  }

  Map<String, dynamic> toJson() => {
        'party': base64.encode(party),
        'adminToken': adminToken,
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'closed': closed,
        'ballots': {
          for (final e in ballots.entries) e.key: base64.encode(e.value),
        },
        'ballotTokens': ballotTokens,
      };

  static _Entry fromJson(Map<String, dynamic> j) {
    final entry = _Entry(
      party: base64.decode(j['party'] as String),
      adminToken: j['adminToken'] as String,
      updatedAt: DateTime.parse(j['updatedAt'] as String).toUtc(),
      closed: (j['closed'] as bool?) ?? false,
    );
    final rawBallots = (j['ballots'] as Map?) ?? const {};
    for (final e in rawBallots.entries) {
      entry.ballots[e.key as String] = base64.decode(e.value as String);
    }
    final rawTokens = (j['ballotTokens'] as Map?) ?? const {};
    for (final e in rawTokens.entries) {
      entry.ballotTokens[e.key as String] = e.value as String;
    }
    return entry;
  }
}

/// TTL-evicting, quota-bounded process-memory store.
///
/// Enforces per-party expiration ([partyTtl]), maximum live parties
/// ([maxParties]), maximum ballots per party ([maxBallotsPerParty]), and a
/// global payload byte cap ([maxTotalBytes]).
class InMemoryBlobStore implements BlobStore {
  InMemoryBlobStore({
    DateTime Function()? clock,
    this.partyTtl = const Duration(days: 7),
    this.maxParties = 1000,
    this.maxBallotsPerParty = 500,
    this.maxTotalBytes = 64 * 1024 * 1024,
  }) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Duration partyTtl;
  final int maxParties;
  final int maxBallotsPerParty;
  final int maxTotalBytes;

  final Map<String, _Entry> _parties = {};
  int _totalBytes = 0;

  /// Number of currently live (non-expired) parties.
  int get partyCount {
    _evictExpired();
    return _parties.length;
  }

  /// Total opaque blob bytes currently held across all live parties.
  int get totalBytes {
    _evictExpired();
    return _totalBytes;
  }

  void _evictExpired() {
    final now = _clock().toUtc();
    final expiredIds = <String>[];
    for (final e in _parties.entries) {
      if (now.difference(e.value.updatedAt) >= partyTtl) {
        expiredIds.add(e.key);
      }
    }
    for (final id in expiredIds) {
      final removed = _parties.remove(id);
      if (removed != null) {
        _totalBytes -= removed.byteSize;
      }
    }
    if (_totalBytes < 0) _totalBytes = 0;
  }

  @override
  Future<bool> exists(String partyId) async {
    _evictExpired();
    return _parties.containsKey(partyId);
  }

  @override
  Future<BlobStoreStatus> putParty(
    String partyId,
    Uint8List blob, {
    required String adminToken,
  }) async {
    _evictExpired();
    if (adminToken.isEmpty) return BlobStoreStatus.unauthorized;
    final now = _clock().toUtc();
    final existing = _parties[partyId];
    if (existing == null) {
      if (_parties.length >= maxParties) {
        return BlobStoreStatus.quotaExceeded;
      }
      if (_totalBytes + blob.length > maxTotalBytes) {
        return BlobStoreStatus.quotaExceeded;
      }
      _parties[partyId] = _Entry(
        party: Uint8List.fromList(blob),
        adminToken: adminToken,
        updatedAt: now,
      );
      _totalBytes += blob.length;
      return BlobStoreStatus.ok;
    }

    if (!_constantTimeEquals(existing.adminToken, adminToken)) {
      return BlobStoreStatus.forbidden;
    }
    final nextTotal = _totalBytes - existing.party.length + blob.length;
    if (nextTotal > maxTotalBytes) {
      return BlobStoreStatus.quotaExceeded;
    }
    existing.party = Uint8List.fromList(blob);
    existing.updatedAt = now;
    _totalBytes = nextTotal;
    return BlobStoreStatus.ok;
  }

  @override
  Future<PartyBlobs?> getParty(String partyId) async {
    _evictExpired();
    final e = _parties[partyId];
    if (e == null) return null;
    return PartyBlobs(
      party: e.party,
      closed: e.closed,
      ballots: Map.of(e.ballots),
    );
  }

  @override
  Future<BlobStoreStatus> putBallot(
    String partyId,
    String ballotId,
    Uint8List blob, {
    required String ballotToken,
  }) async {
    _evictExpired();
    if (ballotToken.isEmpty) return BlobStoreStatus.unauthorized;
    final e = _parties[partyId];
    if (e == null) return BlobStoreStatus.notFound;
    if (e.closed) return BlobStoreStatus.closed;

    final existingToken = e.ballotTokens[ballotId];
    if (existingToken != null &&
        !_constantTimeEquals(existingToken, ballotToken)) {
      return BlobStoreStatus.forbidden;
    }
    final existingBlob = e.ballots[ballotId];
    if (existingBlob == null && e.ballots.length >= maxBallotsPerParty) {
      return BlobStoreStatus.quotaExceeded;
    }
    final nextTotal = _totalBytes - (existingBlob?.length ?? 0) + blob.length;
    if (nextTotal > maxTotalBytes) {
      return BlobStoreStatus.quotaExceeded;
    }

    e.ballots[ballotId] = Uint8List.fromList(blob);
    e.ballotTokens[ballotId] = ballotToken;
    e.updatedAt = _clock().toUtc();
    _totalBytes = nextTotal;
    return BlobStoreStatus.ok;
  }

  @override
  Future<BlobStoreStatus> close(
    String partyId, {
    required String adminToken,
  }) async {
    _evictExpired();
    if (adminToken.isEmpty) return BlobStoreStatus.unauthorized;
    final e = _parties[partyId];
    if (e == null) return BlobStoreStatus.notFound;
    if (!_constantTimeEquals(e.adminToken, adminToken)) {
      return BlobStoreStatus.forbidden;
    }
    e.closed = true;
    e.updatedAt = _clock().toUtc();
    return BlobStoreStatus.ok;
  }

  Map<String, dynamic> _serializeSnapshot() {
    _evictExpired();
    return {
      'version': 1,
      'parties': {
        for (final e in _parties.entries) e.key: e.value.toJson(),
      },
    };
  }

  void _restoreSnapshot(Map<String, dynamic> snapshot) {
    _parties.clear();
    _totalBytes = 0;
    final rawParties = (snapshot['parties'] as Map?) ?? const {};
    for (final e in rawParties.entries) {
      final entry = _Entry.fromJson(e.value as Map<String, dynamic>);
      _parties[e.key as String] = entry;
      _totalBytes += entry.byteSize;
    }
    _evictExpired();
  }
}

/// Durable, TTL-evicting, quota-bounded [BlobStore] backed by an atomically
/// replaced JSON snapshot file on disk.
class FileBlobStore implements BlobStore {
  FileBlobStore._(this._file, this._inner);

  final File _file;
  final InMemoryBlobStore _inner;
  Future<void> _writeChain = Future<void>.value();
  int _tmpSeq = 0;

  /// Open (and hydrate if present) a [FileBlobStore] at [file].
  static Future<FileBlobStore> open(
    File file, {
    DateTime Function()? clock,
    Duration partyTtl = const Duration(days: 7),
    int maxParties = 1000,
    int maxBallotsPerParty = 500,
    int maxTotalBytes = 64 * 1024 * 1024,
  }) async {
    final inner = InMemoryBlobStore(
      clock: clock,
      partyTtl: partyTtl,
      maxParties: maxParties,
      maxBallotsPerParty: maxBallotsPerParty,
      maxTotalBytes: maxTotalBytes,
    );
    if (await file.exists()) {
      final raw = await file.readAsString();
      if (raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        inner._restoreSnapshot(decoded);
      }
    }
    return FileBlobStore._(file, inner);
  }

  int get partyCount => _inner.partyCount;
  int get totalBytes => _inner.totalBytes;

  Future<void> _persist() {
    final payload = jsonEncode(_inner._serializeSnapshot());
    final next = _writeChain.then((_) async {
      await _file.parent.create(recursive: true);
      final tmp = File('${_file.path}.${pid}_${++_tmpSeq}.tmp');
      await tmp.writeAsString(payload, flush: true);
      await tmp.rename(_file.path);
    });
    _writeChain = next.catchError((_) {});
    return next;
  }

  @override
  Future<bool> exists(String partyId) => _inner.exists(partyId);

  @override
  Future<PartyBlobs?> getParty(String partyId) => _inner.getParty(partyId);

  @override
  Future<BlobStoreStatus> putParty(
    String partyId,
    Uint8List blob, {
    required String adminToken,
  }) async {
    final status =
        await _inner.putParty(partyId, blob, adminToken: adminToken);
    if (status == BlobStoreStatus.ok) await _persist();
    return status;
  }

  @override
  Future<BlobStoreStatus> putBallot(
    String partyId,
    String ballotId,
    Uint8List blob, {
    required String ballotToken,
  }) async {
    final status = await _inner.putBallot(
      partyId,
      ballotId,
      blob,
      ballotToken: ballotToken,
    );
    if (status == BlobStoreStatus.ok) await _persist();
    return status;
  }

  @override
  Future<BlobStoreStatus> close(
    String partyId, {
    required String adminToken,
  }) async {
    final status = await _inner.close(partyId, adminToken: adminToken);
    if (status == BlobStoreStatus.ok) await _persist();
    return status;
  }
}

bool _constantTimeEquals(String a, String b) {
  final ab = utf8.encode(a);
  final bb = utf8.encode(b);
  var diff = ab.length ^ bb.length;
  final len = ab.length < bb.length ? ab.length : bb.length;
  for (var i = 0; i < len; i++) {
    diff |= ab[i] ^ bb[i];
  }
  return diff == 0;
}

/// Maximum accepted blob size (256 KB). A ballot/party blob is tiny; this just
/// caps abuse.
const _maxBlobBytes = 256 * 1024;

/// Builds the relay's HTTP handler over [store].
///
/// Protocol (all blobs are opaque, client-encrypted bytes):
///   * `GET  /healthz`                        - liveness.
///   * `GET  /v/{id}`                         - no-account web ballot page.
///   * `PUT  /parties/{id}`                   - publish/replace the party blob
///                                              (requires `x-reckon-admin-token`).
///   * `GET  /parties/{id}`                   - `{party, closed, ballots:{id:blob}}`
///                                              (blobs base64); 404 if unknown.
///   * `PUT  /parties/{id}/ballots/{ballotId}`- append/replace a ballot blob
///                                              (requires `x-reckon-ballot-token`;
///                                              404 unknown, 403 slot owned by
///                                              another voter, 409 closed).
///   * `POST /parties/{id}/close`             - close voting
///                                              (requires `x-reckon-admin-token`).
Handler createRelayHandler(BlobStore store) {
  final router = Router();

  router.get('/healthz', (Request _) => Response.ok('ok'));

  // No-account web ballot page. The party id is in the path and the decryption
  // key in the URL fragment (never sent here); all crypto runs in the browser.
  router.get('/v/<id>', (Request _, String id) {
    return Response.ok(ballotPageHtml,
        headers: {'content-type': 'text/html; charset=utf-8'});
  });

  router.put('/parties/<id>', (Request req, String id) async {
    final adminToken = req.headers[adminTokenHeader]?.trim() ?? '';
    if (adminToken.isEmpty) {
      return Response(401,
          body: '{"error":"missing admin token"}', headers: _json);
    }
    final body = await _readBounded(req);
    if (body == null) return _tooLarge();
    final status = await store.putParty(id, body, adminToken: adminToken);
    return _statusResponse(status);
  });

  router.get('/parties/<id>', (Request _, String id) async {
    final blobs = await store.getParty(id);
    if (blobs == null) {
      return Response.notFound('{"error":"unknown party"}', headers: _json);
    }
    final payload = {
      'party': base64.encode(blobs.party),
      'closed': blobs.closed,
      'ballots': {
        for (final e in blobs.ballots.entries) e.key: base64.encode(e.value),
      },
    };
    return Response.ok(jsonEncode(payload), headers: _json);
  });

  router.put('/parties/<id>/ballots/<ballotId>',
      (Request req, String id, String ballotId) async {
    final ballotToken = req.headers[ballotTokenHeader]?.trim() ?? '';
    if (ballotToken.isEmpty) {
      return Response(401,
          body: '{"error":"missing ballot token"}', headers: _json);
    }
    final body = await _readBounded(req);
    if (body == null) return _tooLarge();
    final status = await store.putBallot(
      id,
      ballotId,
      body,
      ballotToken: ballotToken,
    );
    return _statusResponse(status);
  });

  router.post('/parties/<id>/close', (Request req, String id) async {
    final adminToken = req.headers[adminTokenHeader]?.trim() ?? '';
    if (adminToken.isEmpty) {
      return Response(401,
          body: '{"error":"missing admin token"}', headers: _json);
    }
    final status = await store.close(id, adminToken: adminToken);
    return _statusResponse(status);
  });

  return router.call;
}

Response _statusResponse(BlobStoreStatus status) {
  switch (status) {
    case BlobStoreStatus.ok:
      return Response.ok('{"ok":true}', headers: _json);
    case BlobStoreStatus.notFound:
      return Response.notFound('{"error":"unknown party"}', headers: _json);
    case BlobStoreStatus.unauthorized:
      return Response(401, body: '{"error":"unauthorized"}', headers: _json);
    case BlobStoreStatus.forbidden:
      return Response(403, body: '{"error":"forbidden"}', headers: _json);
    case BlobStoreStatus.closed:
      return Response(409, body: '{"error":"party closed"}', headers: _json);
    case BlobStoreStatus.quotaExceeded:
      return Response(507, body: '{"error":"quota exceeded"}', headers: _json);
  }
}

const _json = {'content-type': 'application/json'};

Response _tooLarge() =>
    Response(413, body: '{"error":"blob too large"}', headers: _json);

/// Reads a request body, returning null if it exceeds [_maxBlobBytes].
Future<Uint8List?> _readBounded(Request req) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in req.read()) {
    builder.add(chunk);
    if (builder.length > _maxBlobBytes) return null;
  }
  return builder.takeBytes();
}
