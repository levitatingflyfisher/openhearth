import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'party_crypto.dart';

/// A snapshot of a party as the relay holds it: opaque (encrypted) blobs only.
class RelaySnapshot {
  const RelaySnapshot({
    required this.party,
    required this.closed,
    required this.ballots,
  });
  final Uint8List party;
  final bool closed;
  final Map<String, Uint8List> ballots;
}

/// Client side of the ReckonParty relay protocol. Moves opaque, already-encrypted
/// bytes; it has no knowledge of decision content. Implemented by [HttpPartyRelay]
/// (real), [ChannelPartyRelay] (peer-to-peer), and [InMemoryPartyRelay] (tests).
abstract class PartyRelay {
  Future<void> publishParty(
    String partyId,
    Uint8List blob, {
    String? adminToken,
  });
  Future<RelaySnapshot?> fetchParty(String partyId);
  Future<void> submitBallot(
    String partyId,
    String ballotId,
    Uint8List blob, {
    String? ballotToken,
  });
  Future<void> close(String partyId, {String? adminToken});
}

/// Talks to a self-hosted relay over HTTP (see `relay/`).
class HttpPartyRelay implements PartyRelay {
  HttpPartyRelay({required String baseUrl, Dio? dio})
      : _base = baseUrl.endsWith('/')
            ? baseUrl.substring(0, baseUrl.length - 1)
            : baseUrl,
        _dio = dio ?? Dio();

  final String _base;
  final Dio _dio;

  /// Header carrying the host capability token for party create/update/close.
  static const adminTokenHeader = 'x-reckon-admin-token';

  /// Header carrying the per-slot voter capability token for ballot writes.
  static const ballotTokenHeader = 'x-reckon-ballot-token';

  /// Cap on a relay response body: the relay stores small encrypted blobs, so
  /// anything larger is a hostile or oversized response, not a real party.
  static const int _maxResponseBytes = 1024 * 1024; // 1 MB

  @override
  Future<void> publishParty(
    String partyId,
    Uint8List blob, {
    String? adminToken,
  }) async {
    final headers = <String, dynamic>{
      'content-type': 'application/octet-stream',
      if (adminToken != null && adminToken.isNotEmpty)
        adminTokenHeader: adminToken,
    };
    await _dio.put<void>(
      '$_base/parties/$partyId',
      data: Stream.value(blob),
      options: Options(responseType: ResponseType.bytes, headers: headers),
    );
  }

  @override
  Future<RelaySnapshot?> fetchParty(String partyId) async {
    try {
      // Stream the body under a hard cap. The join link controls the relay
      // host, so its response is untrusted: a hostile or oversized body (with a
      // missing or lying Content-Length) must not be buffered into memory.
      final res = await _dio.get<ResponseBody>(
        '$_base/parties/$partyId',
        options: Options(responseType: ResponseType.stream),
      );
      final bytes = <int>[];
      await for (final chunk in res.data!.stream) {
        bytes.addAll(chunk);
        if (bytes.length > _maxResponseBytes) {
          throw DioException(
            requestOptions: res.requestOptions,
            message: 'Relay response exceeds the $_maxResponseBytes-byte cap',
          );
        }
      }
      // The body is untrusted (see above): decode + shape-check under a
      // guard, so a corrupt or hostile response surfaces as the flow's
      // normal transport failure (DioException) instead of leaking a raw
      // FormatException/TypeError.
      try {
        final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
        return RelaySnapshot(
          party: base64.decode(json['party'] as String),
          closed: (json['closed'] as bool?) ?? false,
          ballots: {
            for (final e in (json['ballots'] as Map).entries)
              e.key as String: base64.decode(e.value as String),
          },
        );
      } catch (e) {
        throw DioException(
          requestOptions: res.requestOptions,
          type: DioExceptionType.badResponse,
          error: e,
          message: 'Malformed relay response for party $partyId',
        );
      }
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) return null;
      rethrow;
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
    await _dio.put<void>(
      '$_base/parties/$partyId/ballots/$ballotId',
      data: Stream.value(blob),
      options: Options(
        responseType: ResponseType.bytes,
        headers: {
          'content-type': 'application/octet-stream',
          ballotTokenHeader: token,
        },
      ),
    );
  }

  @override
  Future<void> close(String partyId, {String? adminToken}) async {
    final headers = <String, dynamic>{
      if (adminToken != null && adminToken.isNotEmpty)
        adminTokenHeader: adminToken,
    };
    await _dio.post<void>(
      '$_base/parties/$partyId/close',
      options: headers.isEmpty ? null : Options(headers: headers),
    );
  }
}

/// In-memory relay mirroring the server's semantics (including host admin
/// tokens and per-slot ballot write tokens), for tests.
class InMemoryPartyRelay implements PartyRelay {
  final Map<String, Uint8List> _parties = {};
  final Map<String, String> _adminTokens = {};
  final Map<String, bool> _closed = {};
  final Map<String, Map<String, Uint8List>> _ballots = {};
  final Map<String, Map<String, String>> _ballotTokens = {};

  @override
  Future<void> publishParty(
    String partyId,
    Uint8List blob, {
    String? adminToken,
  }) async {
    if (adminToken == null || adminToken.isEmpty) {
      throw StateError('missing admin token');
    }
    final existingAdmin = _adminTokens[partyId];
    if (existingAdmin != null && existingAdmin != adminToken) {
      throw StateError('forbidden: invalid admin token');
    }
    _parties[partyId] = blob;
    _adminTokens[partyId] = adminToken;
    _closed.putIfAbsent(partyId, () => false);
    _ballots.putIfAbsent(partyId, () => {});
    _ballotTokens.putIfAbsent(partyId, () => {});
  }

  @override
  Future<RelaySnapshot?> fetchParty(String partyId) async {
    final party = _parties[partyId];
    if (party == null) return null;
    return RelaySnapshot(
      party: party,
      closed: _closed[partyId] ?? false,
      ballots: Map.of(_ballots[partyId] ?? {}),
    );
  }

  @override
  Future<void> submitBallot(
    String partyId,
    String ballotId,
    Uint8List blob, {
    String? ballotToken,
  }) async {
    if (!_parties.containsKey(partyId)) {
      throw StateError('unknown party');
    }
    if (_closed[partyId] ?? false) throw StateError('party closed');
    final token = (ballotToken != null && ballotToken.isNotEmpty)
        ? ballotToken
        : PartyCrypto.generateToken();
    final tokens = _ballotTokens[partyId] ??= {};
    final existingToken = tokens[ballotId];
    if (existingToken != null && existingToken != token) {
      throw StateError('forbidden: ballot slot owned by another voter');
    }
    tokens[ballotId] = token;
    (_ballots[partyId] ??= {})[ballotId] = blob;
  }

  @override
  Future<void> close(String partyId, {String? adminToken}) async {
    if (!_parties.containsKey(partyId)) {
      throw StateError('unknown party');
    }
    final existingAdmin = _adminTokens[partyId];
    if (existingAdmin != null && existingAdmin != adminToken) {
      throw StateError('forbidden: invalid admin token');
    }
    _closed[partyId] = true;
  }

  /// Test helper: the raw stored bytes for a ballot (to assert it's ciphertext).
  Uint8List? rawBallot(String partyId, String ballotId) =>
      _ballots[partyId]?[ballotId];
}
