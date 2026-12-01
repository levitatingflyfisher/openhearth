import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import '../canonical_json.dart';
import 'courier_transport.dart';

/// Device announcement metadata compatible with LocalSend Protocol v2.1.
class LocalSendDeviceInfo {
  const LocalSendDeviceInfo({
    required this.alias,
    required this.fingerprint,
    required this.port,
    this.version = '2.1',
    this.deviceModel = 'OpenHearth Courier',
    this.deviceType = 'mobile',
    this.protocol = 'http',
    this.download = false,
  });

  final String alias;
  final String version;
  final String deviceModel;
  final String deviceType;
  final String fingerprint;
  final int port;
  final String protocol;
  final bool download;

  Map<String, Object?> toJson() => {
    'alias': alias,
    'version': version,
    'deviceModel': deviceModel,
    'deviceType': deviceType,
    'fingerprint': fingerprint,
    'port': port,
    'protocol': protocol,
    'download': download,
  };

  factory LocalSendDeviceInfo.fromJson(Map<String, dynamic> json) =>
      LocalSendDeviceInfo(
        alias: json['alias'] as String? ?? 'OpenHearth Peer',
        version: json['version'] as String? ?? '2.1',
        deviceModel: json['deviceModel'] as String? ?? 'Unknown',
        deviceType: json['deviceType'] as String? ?? 'mobile',
        fingerprint: json['fingerprint'] as String? ?? '',
        port: (json['port'] as num?)?.toInt() ?? 53317,
        protocol: json['protocol'] as String? ?? 'http',
        download: json['download'] as bool? ?? false,
      );
}

/// One file received by [LocalSendV2Receiver] over standard LocalSend v2.1.
class LocalSendReceivedFile {
  LocalSendReceivedFile({
    required this.fileId,
    required this.fileName,
    required this.fileType,
    required this.sha256Hex,
    required Uint8List bytes,
    required this.receivedAtMs,
  }) : bytes = Uint8List.fromList(bytes);

  final String fileId;
  final String fileName;
  final String fileType;
  final String sha256Hex;
  final Uint8List bytes;
  final int receivedAtMs;
}

/// Strict LocalSend Protocol v2.1 LAN HTTP receiver implementing only the
/// real LocalSend interactive push endpoints (`/api/localsend/v2/info`,
/// `/api/localsend/v2/prepare-upload`, and `/api/localsend/v2/upload`).
class LocalSendV2Receiver {
  LocalSendV2Receiver({required this.deviceInfo});

  final LocalSendDeviceInfo deviceInfo;
  HttpServer? _server;
  int _sessionSeq = 0;

  // sessionId -> {fileId -> (token, fileName, fileType, sha256)}
  final Map<
    String,
    Map<String, ({String token, String fileName, String fileType, String sha256})>
  >
  _pendingSessions = {};

  final Map<String, LocalSendReceivedFile> _receivedFiles = {};
  final StreamController<LocalSendReceivedFile> _incoming =
      StreamController<LocalSendReceivedFile>.broadcast();

  static final _sha256 = Sha256();

  int get port => _server?.port ?? 0;
  String get baseUrl => 'http://127.0.0.1:$port';

  Stream<LocalSendReceivedFile> get incomingFiles => _incoming.stream;

  LocalSendReceivedFile? getReceivedFile(String fileId) =>
      _receivedFiles[fileId];

  Future<void> start({InternetAddress? address, int port = 0}) async {
    _server = await HttpServer.bind(
      address ?? InternetAddress.loopbackIPv4,
      port,
    );
    _server!.listen(_handle);
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
    await _incoming.close();
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      final path = req.uri.path;
      if (req.method == 'GET' && path == '/api/localsend/v2/info') {
        final info = LocalSendDeviceInfo(
          alias: deviceInfo.alias,
          version: deviceInfo.version,
          deviceModel: deviceInfo.deviceModel,
          deviceType: deviceInfo.deviceType,
          fingerprint: deviceInfo.fingerprint,
          port: port,
          protocol: deviceInfo.protocol,
          download: deviceInfo.download,
        );
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(info.toJson()));
        await req.response.close();
        return;
      }

      if (req.method == 'POST' && path == '/api/localsend/v2/prepare-upload') {
        final body =
            jsonDecode(await utf8.decoder.bind(req).join())
                as Map<String, dynamic>;
        final files = (body['files'] as Map<String, dynamic>?) ?? const {};
        final sessionId = 'ls2-sess-${++_sessionSeq}';
        final tokens = <String, String>{};
        final sessionMap =
            <
              String,
              ({String token, String fileName, String fileType, String sha256})
            >{};

        for (final entry in files.entries) {
          final fileId = entry.key;
          final meta = entry.value as Map<String, dynamic>;
          final fileName = meta['fileName'] as String? ?? fileId;
          final fileType =
              meta['fileType'] as String? ?? 'application/octet-stream';
          final sha = meta['sha256'] as String? ?? '';
          final token = 'tok-$sessionId-$fileId';
          tokens[fileId] = token;
          sessionMap[fileId] = (
            token: token,
            fileName: fileName,
            fileType: fileType,
            sha256: sha,
          );
        }
        _pendingSessions[sessionId] = sessionMap;

        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'sessionId': sessionId, 'files': tokens}));
        await req.response.close();
        return;
      }

      if (req.method == 'POST' && path == '/api/localsend/v2/upload') {
        final sessionId = req.uri.queryParameters['sessionId'];
        final fileId = req.uri.queryParameters['fileId'];
        final token = req.uri.queryParameters['token'];
        final pending = _pendingSessions[sessionId]?[fileId];
        if (pending == null || pending.token != token || fileId == null) {
          req.response
            ..statusCode = HttpStatus.forbidden
            ..write(jsonEncode({'error': 'invalid_localsend_token'}));
          await req.response.close();
          return;
        }

        final builder = BytesBuilder(copy: false);
        await for (final chunk in req) {
          builder.add(chunk);
        }
        final bytes = builder.toBytes();
        final actualSha = bytesToHex((await _sha256.hash(bytes)).bytes);
        if (pending.sha256.isNotEmpty && pending.sha256 != actualSha) {
          req.response
            ..statusCode = HttpStatus.badRequest
            ..write(jsonEncode({'error': 'sha256_mismatch'}));
          await req.response.close();
          return;
        }

        final received = LocalSendReceivedFile(
          fileId: fileId,
          fileName: pending.fileName,
          fileType: pending.fileType,
          sha256Hex: actualSha,
          bytes: bytes,
          receivedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        _receivedFiles[fileId] = received;
        if (!_incoming.isClosed) {
          _incoming.add(received);
        }

        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'ok': true, 'sha256': actualSha}));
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

/// Strict LocalSend Protocol v2.1 [PeerTransferTransport] client for one-shot
/// interactive bundle pushes over local Wi-Fi (`/api/localsend/v2/info`,
/// `/prepare-upload`, `/upload`).
class LocalSendV2Adapter implements PeerTransferTransport {
  LocalSendV2Adapter({
    required String peerBaseUrl,
    required this.localDeviceInfo,
    http.Client? client,
  }) : peerBaseUrl = peerBaseUrl.replaceAll(RegExp(r'/+$'), ''),
       _client = client ?? http.Client(),
       _ownsClient = client == null;

  final String peerBaseUrl;
  final LocalSendDeviceInfo localDeviceInfo;
  final http.Client _client;
  final bool _ownsClient;

  static final _sha256 = Sha256();

  @override
  String get id => 'localsend-v2';

  @override
  String get displayName => 'LocalSend v2 LAN ($peerBaseUrl)';

  /// Queries `/api/localsend/v2/info` to verify a LocalSend v2 peer on LAN.
  Future<LocalSendDeviceInfo> discoverPeerInfo() async {
    final resp = await _client.get(
      Uri.parse('$peerBaseUrl/api/localsend/v2/info'),
    );
    if (resp.statusCode != 200) {
      throw StateError('LocalSend v2 info failed: HTTP ${resp.statusCode}');
    }
    return LocalSendDeviceInfo.fromJson(
      jsonDecode(resp.body) as Map<String, dynamic>,
    );
  }

  @override
  Future<PeerTransferResult> pushBundle({
    required String fileId,
    required String fileName,
    required Uint8List bytes,
    String fileType = 'application/octet-stream',
  }) async {
    if (fileName.contains('/') || fileName.contains('\\')) {
      throw ArgumentError.value(
        fileName,
        'fileName',
        'LocalSend v2 fileName must be a plain filename without path separators',
      );
    }
    final digest = bytesToHex((await _sha256.hash(bytes)).bytes);

    final prepareResp = await _client.post(
      Uri.parse('$peerBaseUrl/api/localsend/v2/prepare-upload'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'info': localDeviceInfo.toJson(),
        'files': {
          fileId: {
            'id': fileId,
            'fileName': fileName,
            'size': bytes.length,
            'fileType': fileType,
            'sha256': digest,
          },
        },
      }),
    );
    if (prepareResp.statusCode != 200) {
      throw StateError(
        'LocalSend v2 prepare-upload failed: HTTP ${prepareResp.statusCode}',
      );
    }
    final prepJson = jsonDecode(prepareResp.body) as Map<String, dynamic>;
    final sessionId = prepJson['sessionId'] as String;
    final fileTokens = prepJson['files'] as Map<String, dynamic>;
    final token = fileTokens[fileId] as String?;
    if (token == null || token.isEmpty) {
      throw StateError('LocalSend v2 peer did not issue upload token');
    }

    final uploadUri = Uri.parse('$peerBaseUrl/api/localsend/v2/upload').replace(
      queryParameters: {
        'sessionId': sessionId,
        'fileId': fileId,
        'token': token,
      },
    );
    final uploadResp = await _client.post(
      uploadUri,
      headers: {'Content-Type': 'application/octet-stream'},
      body: bytes,
    );
    if (uploadResp.statusCode != 200) {
      throw StateError(
        'LocalSend v2 upload failed: HTTP ${uploadResp.statusCode}',
      );
    }

    return PeerTransferResult(
      fileId: fileId,
      fileName: fileName,
      sha256Hex: digest,
      bytesSent: bytes.length,
      transportId: id,
    );
  }

  @override
  Future<void> close() async {
    if (_ownsClient) {
      _client.close();
    }
  }
}
