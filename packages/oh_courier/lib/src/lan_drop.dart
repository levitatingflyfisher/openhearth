import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'hearth_key.dart';
import 'media_vault.dart';
import 'spake2_pake.dart';

class LanDropResult {
  const LanDropResult({
    required this.sasCode,
    required this.acceptedCount,
    required this.transport,
  });

  final String sasCode;
  final int acceptedCount;
  final String transport;
}

/// Direct LAN Drop server for two awake OpenHearth devices on the same local Wi-Fi.
/// Runs interactive RFC 9382 SPAKE2 key agreement on `/v2/lan/pair`, verifies key
/// confirmation, and receives E2EE AES-256-GCM envelopes on `/v2/lan/drop`.
class LanDropServer {
  LanDropServer({
    required this.pairingPhrase,
    required this.deviceId,
  });

  final String pairingPhrase;
  final String deviceId;

  HttpServer? _server;
  final Map<String, Spake2Outcome> _sessions = {};
  final List<EncryptedOp> receivedEnvelopes = [];

  int get port => _server?.port ?? 0;
  String get baseUrl => 'http://127.0.0.1:$port';

  Future<void> start({InternetAddress? address, int port = 0}) async {
    _server = await HttpServer.bind(
      address ?? InternetAddress.loopbackIPv4,
      port,
    );
    _server!.listen(_handleRequest);
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      if (req.method == 'POST' && req.uri.path == '/v2/lan/pair') {
        final body =
            jsonDecode(await utf8.decoder.bind(req).join())
                as Map<String, dynamic>;
        final sessionId = body['session_id'] as String;
        final idA = body['id_a'] as String;
        final idB = (body['id_b'] as String?) ?? deviceId;
        final pABytes = Uint8List.fromList(
          base64Decode(body['p_a_b64'] as String),
        );

        final responder = await Spake2Session.start(
          role: Spake2Role.responderB,
          phrase: pairingPhrase,
          sessionId: sessionId,
          idA: idA,
          idB: idB,
        );
        final outcome = await responder.finish(pABytes);
        _sessions[sessionId] = outcome;

        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'session_id': sessionId,
              'p_b_b64': base64Encode(responder.publicPointBytes),
              'confirm_b_b64': base64Encode(outcome.confirmB),
            }),
          );
        await req.response.close();
        return;
      }

      if (req.method == 'POST' && req.uri.path == '/v2/lan/drop') {
        final body =
            jsonDecode(await utf8.decoder.bind(req).join())
                as Map<String, dynamic>;
        final wrapped = Spake2WrappedPayload.fromJson(body);
        final outcome = _sessions[wrapped.sessionId];
        if (outcome == null) {
          req.response
            ..statusCode = HttpStatus.unauthorized
            ..write(jsonEncode({'error': 'unknown_session'}));
          await req.response.close();
          return;
        }
        final payload = await Spake2Session.unwrapPayload(
          sessionKeyBytes: outcome.sessionKeyBytes,
          wrapped: wrapped,
        );
        final confirmA = Uint8List.fromList(
          base64Decode(payload['confirm_a_b64'] as String),
        );
        if (!Spake2Session.verifyConfirmation(outcome.confirmA, confirmA)) {
          req.response
            ..statusCode = HttpStatus.forbidden
            ..write(jsonEncode({'error': 'spake2_confirmation_failed'}));
          await req.response.close();
          return;
        }
        final envs = (payload['envelopes'] as List<dynamic>)
            .map((e) => EncryptedOp.fromJson(e as Map<String, dynamic>))
            .toList();
        receivedEnvelopes.addAll(envs);

        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'accepted': envs.length}));
        await req.response.close();
        return;
      }

      req.response
        ..statusCode = HttpStatus.notFound
        ..write(jsonEncode({'error': 'not_found'}));
      await req.response.close();
    } catch (e) {
      req.response
        ..statusCode = HttpStatus.badRequest
        ..write(jsonEncode({'error': e.toString()}));
      await req.response.close();
    }
  }
}

/// Direct LAN Drop client for pairing & dropping encrypted ops to a live peer on Wi-Fi.
class LanDropClient {
  LanDropClient({required String baseUrl, http.Client? client})
    : baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), ''),
      _client = client ?? http.Client();

  final String baseUrl;
  final http.Client _client;

  Future<LanDropResult> livePairAndDrop({
    required String phrase,
    required String sessionId,
    required String deviceId,
    required String peerId,
    required List<EncryptedOp> envelopes,
  }) async {
    final initiator = await Spake2Session.start(
      role: Spake2Role.initiatorA,
      phrase: phrase,
      sessionId: sessionId,
      idA: deviceId,
      idB: peerId,
    );

    final pairResp = await _client.post(
      Uri.parse('$baseUrl/v2/lan/pair'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'session_id': sessionId,
        'id_a': deviceId,
        'id_b': peerId,
        'p_a_b64': base64Encode(initiator.publicPointBytes),
      }),
    );
    if (pairResp.statusCode != 200) {
      throw StateError('Direct LAN pair failed: HTTP ${pairResp.statusCode}');
    }
    final pairJson = jsonDecode(pairResp.body) as Map<String, dynamic>;
    final outcome = await initiator.finish(
      Uint8List.fromList(base64Decode(pairJson['p_b_b64'] as String)),
    );
    final peerConfirmB = Uint8List.fromList(
      base64Decode(pairJson['confirm_b_b64'] as String),
    );
    if (!Spake2Session.verifyConfirmation(outcome.confirmB, peerConfirmB)) {
      throw StateError(
        'SPAKE2 key confirmation mismatch (wrong phrase or active MITM)',
      );
    }

    final wrapped = await Spake2Session.wrapPayload(
      sessionKeyBytes: outcome.sessionKeyBytes,
      sessionId: sessionId,
      payload: {
        'confirm_a_b64': base64Encode(outcome.confirmA),
        'envelopes': envelopes.map((e) => e.toJson()).toList(),
      },
    );
    final dropResp = await _client.post(
      Uri.parse('$baseUrl/v2/lan/drop'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(wrapped.toJson()),
    );
    if (dropResp.statusCode != 200) {
      throw StateError('Direct LAN drop failed: HTTP ${dropResp.statusCode}');
    }
    final dropJson = jsonDecode(dropResp.body) as Map<String, dynamic>;
    return LanDropResult(
      sasCode: outcome.sasCode,
      acceptedCount: (dropJson['accepted'] as num).toInt(),
      transport: 'direct-lan-spake2',
    );
  }
}

/// Parses incoming payloads delivered by Android Quick Share or Apple AirDrop
/// via OS share intents (`ACTION_SEND` / iOS Share Sheet) into OpenHearth Courier.
class QuickShareAirDropHandoff {
  static ({
    String kind,
    AlbumCapabilityKey? albumCapability,
    HearthKey? familyKey,
    int? epoch,
    String? relayUrl,
  })?
  parseIncomingShareText(String sharedText) {
    final trimmed = sharedText.trim();
    final hashIdx = trimmed.indexOf('#');
    final fragment = hashIdx >= 0 ? trimmed.substring(hashIdx) : trimmed;

    final albumCap = AlbumCapabilityKey.parseCapabilityFragment(fragment);
    if (albumCap != null) {
      return (
        kind: 'album_capability',
        albumCapability: albumCap,
        familyKey: null,
        epoch: null,
        relayUrl: null,
      );
    }

    final qr = HearthKey.parseQrFragment(fragment);
    if (qr != null) {
      return (
        kind: 'family_pairing',
        albumCapability: null,
        familyKey: qr.key,
        epoch: qr.epoch,
        relayUrl: qr.relayUrl,
      );
    }
    return null;
  }
}
