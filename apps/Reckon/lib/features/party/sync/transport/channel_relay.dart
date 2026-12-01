/// The relay protocol spoken over a [DuplexChannel] as request/response JSON
/// messages. This is the shared engine for every peer-to-peer transport (LAN,
/// Nearby, WebRTC): only the underlying channel differs. It mirrors the HTTP
/// relay's semantics exactly, so `PartySyncService` behaves identically whether
/// it talks to a cloud relay or a peer.
///
/// Message shape:
///   request : {"rid", "op": publish|get|ballot|close, "partyId",
///              "ballotId"?, "blob"? (base64)}
///   response: {"rid", "ok": bool, "error"?, "snapshot"? {party, closed,
///              ballots:{id:blob}}}
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../party_crypto.dart';
import '../party_relay.dart';
import 'duplex_channel.dart';

/// Client side: implements [PartyRelay] by sending requests to a peer that runs
/// a [ChannelRelayHost], and awaiting correlated responses.
class ChannelPartyRelay implements PartyRelay {
  ChannelPartyRelay(this._channel, {Uuid? uuid, Duration? timeout})
      : _uuid = uuid ?? const Uuid(),
        _timeout = timeout ?? const Duration(seconds: 15) {
    _sub = _channel.incoming.listen(
      _onMessage,
      onError: (_) => _markClosed(),
      onDone: _markClosed,
    );
  }

  final DuplexChannel _channel;
  final Uuid _uuid;
  final Duration _timeout;
  late final StreamSubscription<Uint8List> _sub;
  final _pending = <String, Completer<Map<String, dynamic>>>{};
  final _closedCompleter = Completer<void>();
  bool _closed = false;

  /// True once the underlying channel closes or [dispose] has been called.
  bool get isClosed => _closed;

  /// Completes when the underlying channel closes or [dispose] is called.
  Future<void> get onClosed => _closedCompleter.future;

  void _markClosed() {
    if (_closed) return;
    _closed = true;
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(StateError('channel closed'));
      }
    }
    _pending.clear();
    if (!_closedCompleter.isCompleted) {
      _closedCompleter.complete();
    }
  }

  void _onMessage(Uint8List bytes) {
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final rid = msg['rid'] as String?;
    if (rid == null) return;
    _pending.remove(rid)?.complete(msg);
  }

  Future<Map<String, dynamic>> _request(Map<String, dynamic> req) {
    if (_closed) {
      return Future.error(StateError('channel closed'));
    }
    final rid = _uuid.v4();
    req['rid'] = rid;
    final completer = Completer<Map<String, dynamic>>();
    _pending[rid] = completer;
    try {
      _channel.send(Uint8List.fromList(utf8.encode(jsonEncode(req))));
    } catch (e) {
      _pending.remove(rid);
      _markClosed();
      return Future.error(e);
    }
    return completer.future.timeout(_timeout, onTimeout: () {
      _pending.remove(rid);
      throw TimeoutException('Peer did not respond', _timeout);
    });
  }

  void _check(Map<String, dynamic> res) {
    if (res['ok'] != true) {
      throw StateError((res['error'] as String?) ?? 'peer error');
    }
  }

  @override
  Future<void> publishParty(
    String partyId,
    Uint8List blob, {
    String? adminToken,
  }) async {
    _check(await _request({
      'op': 'publish',
      'partyId': partyId,
      'blob': base64.encode(blob),
      if (adminToken != null && adminToken.isNotEmpty) 'adminToken': adminToken,
    }));
  }

  @override
  Future<RelaySnapshot?> fetchParty(String partyId) async {
    final res = await _request({'op': 'get', 'partyId': partyId});
    if (res['ok'] != true) return null;
    if (res['snapshot'] == null) return null;
    // The snapshot comes from the peer device, which is untrusted: decode +
    // shape-check under a guard so a corrupt or hostile snapshot surfaces as
    // the flow's normal failure mode (StateError, like every peer-reported
    // error from _check) instead of leaking a raw FormatException/TypeError.
    try {
      final snap = res['snapshot'] as Map<String, dynamic>;
      return RelaySnapshot(
        party: base64.decode(snap['party'] as String),
        closed: (snap['closed'] as bool?) ?? false,
        ballots: {
          for (final e in (snap['ballots'] as Map).entries)
            e.key as String: base64.decode(e.value as String),
        },
      );
    } catch (e) {
      throw StateError('Malformed peer snapshot for party $partyId: $e');
    }
  }

  @override
  Future<void> submitBallot(
    String partyId,
    String ballotId,
    Uint8List blob, {
    String? ballotToken,
  }) async {
    final token = (ballotToken != null && ballotToken.isNotEmpty)
        ? ballotToken
        : PartyCrypto.generateToken();
    _check(await _request({
      'op': 'ballot',
      'partyId': partyId,
      'ballotId': ballotId,
      'blob': base64.encode(blob),
      'ballotToken': token,
    }));
  }

  @override
  Future<void> close(String partyId, {String? adminToken}) async {
    _check(await _request({
      'op': 'close',
      'partyId': partyId,
      if (adminToken != null && adminToken.isNotEmpty) 'adminToken': adminToken,
    }));
  }

  Future<void> dispose() async {
    await _sub.cancel();
    _markClosed();
  }
}

/// In-memory store of opaque party/ballot blobs and the relay protocol logic
/// over them. It never decrypts anything (same zero-knowledge stance as the
/// HTTP relay) and enforces host [adminToken] + per-slot [ballotToken] checks.
/// A single store can be shared by many [ChannelRelayHost]s (one per connected
/// peer) so every LAN/Nearby peer sees the same ballots.
class PartyBlobStore {
  final _parties = <String, Uint8List>{};
  final _adminTokens = <String, String>{};
  final _closed = <String, bool>{};
  final _ballots = <String, Map<String, Uint8List>>{};
  final _ballotTokens = <String, Map<String, String>>{};

  /// Seed a party this device already holds locally (the host is the creator).
  /// [partyBlob] and [ballotBlobs] are opaque ciphertext.
  void seed(
    String partyId,
    Uint8List partyBlob, {
    Map<String, Uint8List> ballotBlobs = const {},
    String? adminToken,
    Map<String, String> ballotTokens = const {},
  }) {
    _parties[partyId] = partyBlob;
    if (adminToken != null && adminToken.isNotEmpty) {
      _adminTokens[partyId] = adminToken;
    } else {
      _adminTokens.putIfAbsent(partyId, PartyCrypto.generateToken);
    }
    _closed.putIfAbsent(partyId, () => false);
    _ballots[partyId] = {...?_ballots[partyId], ...ballotBlobs};
    final slotTokens = _ballotTokens[partyId] ??= {};
    for (final id in ballotBlobs.keys) {
      slotTokens[id] = ballotTokens[id] ?? PartyCrypto.generateToken();
    }
  }

  /// The opaque party blob stored for [partyId], if any.
  Uint8List? partyBlobOf(String partyId) => _parties[partyId];

  /// The opaque ballot blobs peers have submitted for [partyId] (the LAN host
  /// decrypts these into its local store to tally).
  Map<String, Uint8List> ballotsOf(String partyId) =>
      Map.unmodifiable(_ballots[partyId] ?? const {});

  /// Whether [partyId] has been closed on this store.
  bool isClosed(String partyId) => _closed[partyId] ?? false;

  /// Build a [RelaySnapshot] directly from this store, or null if unknown.
  RelaySnapshot? snapshotOf(String partyId) {
    final party = _parties[partyId];
    if (party == null) return null;
    return RelaySnapshot(
      party: party,
      closed: _closed[partyId] ?? false,
      ballots: Map.of(_ballots[partyId] ?? const {}),
    );
  }

  /// Apply one decoded request and produce the response body (without `rid`).
  Map<String, dynamic> handle(Map<String, dynamic> msg) {
    final op = msg['op'] as String;
    final partyId = msg['partyId'] as String?;
    if (partyId == null) return {'ok': false, 'error': 'missing partyId'};

    switch (op) {
      case 'publish':
        final adminToken = msg['adminToken'] as String?;
        if (adminToken == null || adminToken.isEmpty) {
          return {'ok': false, 'error': 'missing adminToken'};
        }
        final existingAdmin = _adminTokens[partyId];
        if (existingAdmin != null && existingAdmin != adminToken) {
          return {'ok': false, 'error': 'forbidden: invalid adminToken'};
        }
        _parties[partyId] = base64.decode(msg['blob'] as String);
        _adminTokens[partyId] = adminToken;
        _closed.putIfAbsent(partyId, () => false);
        _ballots.putIfAbsent(partyId, () => {});
        _ballotTokens.putIfAbsent(partyId, () => {});
        return {'ok': true};

      case 'get':
        final party = _parties[partyId];
        if (party == null) return {'ok': false, 'error': 'unknown party'};
        return {
          'ok': true,
          'snapshot': {
            'party': base64.encode(party),
            'closed': _closed[partyId] ?? false,
            'ballots': {
              for (final e in (_ballots[partyId] ?? {}).entries)
                e.key: base64.encode(e.value),
            },
          },
        };

      case 'ballot':
        if (!_parties.containsKey(partyId)) {
          return {'ok': false, 'error': 'unknown party'};
        }
        if (_closed[partyId] ?? false) {
          return {'ok': false, 'error': 'party closed'};
        }
        final ballotId = msg['ballotId'] as String?;
        if (ballotId == null) return {'ok': false, 'error': 'missing ballotId'};
        final ballotToken = msg['ballotToken'] as String?;
        if (ballotToken == null || ballotToken.isEmpty) {
          return {'ok': false, 'error': 'missing ballotToken'};
        }
        final tokens = _ballotTokens[partyId] ??= {};
        final existingToken = tokens[ballotId];
        if (existingToken != null && existingToken != ballotToken) {
          return {'ok': false, 'error': 'forbidden: invalid ballotToken'};
        }
        tokens[ballotId] = ballotToken;
        (_ballots[partyId] ??= {})[ballotId] =
            base64.decode(msg['blob'] as String);
        return {'ok': true};

      case 'close':
        if (!_parties.containsKey(partyId)) {
          return {'ok': false, 'error': 'unknown party'};
        }
        final adminToken = msg['adminToken'] as String?;
        final existingAdmin = _adminTokens[partyId];
        if (existingAdmin == null || adminToken != existingAdmin) {
          return {'ok': false, 'error': 'forbidden: invalid adminToken'};
        }
        _closed[partyId] = true;
        return {'ok': true};

      default:
        return {'ok': false, 'error': 'unknown op'};
    }
  }
}

/// Direct in-process [PartyRelay] adapter over a local [PartyBlobStore].
/// Allows [LanHostController] to drive the exact same [PartySyncService]
/// publish/ballot/merge pipeline without duplicating orchestration logic.
class PartyBlobStoreRelay implements PartyRelay {
  PartyBlobStoreRelay(this.store);

  final PartyBlobStore store;

  void _check(Map<String, dynamic> res) {
    if (res['ok'] != true) {
      throw StateError((res['error'] as String?) ?? 'store error');
    }
  }

  @override
  Future<void> publishParty(
    String partyId,
    Uint8List blob, {
    String? adminToken,
  }) async {
    _check(store.handle({
      'op': 'publish',
      'partyId': partyId,
      'blob': base64.encode(blob),
      if (adminToken != null && adminToken.isNotEmpty) 'adminToken': adminToken,
    }));
  }

  @override
  Future<RelaySnapshot?> fetchParty(String partyId) async =>
      store.snapshotOf(partyId);

  @override
  Future<void> submitBallot(
    String partyId,
    String ballotId,
    Uint8List blob, {
    String? ballotToken,
  }) async {
    final token = (ballotToken != null && ballotToken.isNotEmpty)
        ? ballotToken
        : PartyCrypto.generateToken();
    _check(store.handle({
      'op': 'ballot',
      'partyId': partyId,
      'ballotId': ballotId,
      'blob': base64.encode(blob),
      'ballotToken': token,
    }));
  }

  @override
  Future<void> close(String partyId, {String? adminToken}) async {
    _check(store.handle({
      'op': 'close',
      'partyId': partyId,
      if (adminToken != null && adminToken.isNotEmpty) 'adminToken': adminToken,
    }));
  }
}

/// Host side: answers a single peer's requests over one [DuplexChannel],
/// backed by a [PartyBlobStore]. Pass a shared store to serve many peers
/// consistently (e.g. a LAN host with several guests).
class ChannelRelayHost {
  ChannelRelayHost(this._channel, {PartyBlobStore? store})
      : store = store ?? PartyBlobStore() {
    _sub = _channel.incoming.listen(_onMessage);
  }

  final DuplexChannel _channel;
  final PartyBlobStore store;
  late final StreamSubscription<Uint8List> _sub;

  void _onMessage(Uint8List bytes) {
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final rid = msg['rid'];
    if (rid is! String || msg['op'] is! String) return;
    final reply = store.handle(msg)..['rid'] = rid;
    _channel.send(Uint8List.fromList(utf8.encode(jsonEncode(reply))));
  }

  /// Convenience: seed the underlying store. See [PartyBlobStore.seed].
  void seed(
    String partyId,
    Uint8List partyBlob, {
    Map<String, Uint8List> ballotBlobs = const {},
    String? adminToken,
    Map<String, String> ballotTokens = const {},
  }) =>
      store.seed(
        partyId,
        partyBlob,
        ballotBlobs: ballotBlobs,
        adminToken: adminToken,
        ballotTokens: ballotTokens,
      );

  Future<void> dispose() => _sub.cancel();
}
