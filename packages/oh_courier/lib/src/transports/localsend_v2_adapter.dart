import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import '../canonical_json.dart';
import '../range_reconciler.dart';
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
    this.download = true,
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

/// LocalSend v2 compatible LAN HTTP receiver for OpenHearth Courier encrypted
/// payloads (`/api/localsend/v2/info`, `/prepare-upload`, `/upload`, plus
/// Courier download/range endpoints on the same local Wi-Fi port).
class LocalSendV2Receiver {
  LocalSendV2Receiver({required this.deviceInfo});

  final LocalSendDeviceInfo deviceInfo;
  HttpServer? _server;
  int _sessionSeq = 0;

  // sessionId -> {fileId -> (token, namespace, key, sha256)}
  final Map<
    String,
    Map<String, ({String token, String namespace, String key, String sha256})>
  >
  _pendingSessions = {};

  // namespace -> {key -> CourierObject}
  final Map<String, Map<String, CourierObject>> _store = {};
  final StreamController<CourierWatchEvent> _events =
      StreamController<CourierWatchEvent>.broadcast();

  static final _sha256 = Sha256();

  int get port => _server?.port ?? 0;
  String get baseUrl => 'http://127.0.0.1:$port';

  Stream<CourierWatchEvent> get incomingEvents => _events.stream;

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
    await _events.close();
  }

  CourierObject? getStored(String namespace, String key) =>
      _store[namespace]?[key];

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
              ({String token, String namespace, String key, String sha256})
            >{};

        for (final entry in files.entries) {
          final fileId = entry.key;
          final meta = entry.value as Map<String, dynamic>;
          final fileName = meta['fileName'] as String? ?? fileId;
          final sha = meta['sha256'] as String? ?? '';
          final parts = _parseScopedFileName(fileName, fileId);
          final token = 'tok-$sessionId-$fileId';
          tokens[fileId] = token;
          sessionMap[fileId] = (
            token: token,
            namespace: parts.namespace,
            key: parts.key,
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
        if (pending == null || pending.token != token) {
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

        final obj = CourierObject(
          key: pending.key,
          bytes: bytes,
          sha256Hex: actualSha,
          createdAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        _store.putIfAbsent(pending.namespace, () => {})[pending.key] = obj;
        if (!_events.isClosed) {
          _events.add(
            CourierWatchEvent(
              kind: CourierWatchEventKind.put,
              namespace: pending.namespace,
              key: pending.key,
              timestampMs: obj.createdAtMs,
              sha256Hex: actualSha,
            ),
          );
        }

        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'ok': true, 'sha256': actualSha}));
        await req.response.close();
        return;
      }

      if (req.method == 'GET' && path == '/api/localsend/v2/prepare-download') {
        final ns = req.uri.queryParameters['namespace'] ?? 'default';
        final lower = req.uri.queryParameters['lower'] ?? '';
        final upper = req.uri.queryParameters['upper'] ?? '~';
        final bucket = _store[ns] ?? const <String, CourierObject>{};
        final files = <String, Object?>{};
        for (final obj in bucket.values) {
          if (obj.key.compareTo(lower) >= 0 && obj.key.compareTo(upper) <= 0) {
            files[obj.key] = {
              'id': obj.key,
              'fileName': '$ns/${obj.key}.ohbin',
              'size': obj.bytes.length,
              'fileType': obj.contentType,
              'sha256': obj.sha256Hex,
            };
          }
        }
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'info': deviceInfo.toJson(), 'files': files}));
        await req.response.close();
        return;
      }

      if (req.method == 'GET' && path == '/api/localsend/v2/download') {
        final ns = req.uri.queryParameters['namespace'] ?? 'default';
        final fileId = req.uri.queryParameters['fileId'] ?? '';
        final obj = _store[ns]?[fileId];
        if (obj == null) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.binary
          ..headers.set('x-sha-256', obj.sha256Hex ?? '')
          ..add(obj.bytes);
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

  static ({String namespace, String key}) _parseScopedFileName(
    String fileName,
    String fallbackId,
  ) {
    final slash = fileName.indexOf('/');
    if (slash > 0) {
      final ns = fileName.substring(0, slash);
      var key = fileName.substring(slash + 1);
      if (key.endsWith('.ohbin')) {
        key = key.substring(0, key.length - '.ohbin'.length);
      }
      return (namespace: ns, key: key);
    }
    return (namespace: 'default', key: fallbackId);
  }
}

/// Universal 4-method [CourierTransport] adapter speaking LocalSend Protocol v2
/// over local Wi-Fi (`/api/localsend/v2/info`, `/prepare-upload`, `/upload`,
/// `/prepare-download`, `/download`).
class LocalSendV2Adapter implements CourierTransport {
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
  final StreamController<CourierWatchEvent> _events =
      StreamController<CourierWatchEvent>.broadcast();

  @override
  String get id => 'localsend-v2';

  @override
  String get displayName => 'LocalSend v2 LAN ($peerBaseUrl)';

  @override
  bool get supportsOfflineGhostMode => false;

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
  Future<CourierPutResult> put(String namespace, CourierObject object) async {
    final digest =
        object.sha256Hex ?? bytesToHex((await _sha256.hash(object.bytes)).bytes);

    final prepareResp = await _client.post(
      Uri.parse('$peerBaseUrl/api/localsend/v2/prepare-upload'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'info': localDeviceInfo.toJson(),
        'files': {
          object.key: {
            'id': object.key,
            'fileName': '$namespace/${object.key}.ohbin',
            'size': object.bytes.length,
            'fileType': object.contentType,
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
    final token = fileTokens[object.key] as String?;
    if (token == null || token.isEmpty) {
      throw StateError('LocalSend v2 peer did not issue upload token');
    }

    final uploadUri = Uri.parse('$peerBaseUrl/api/localsend/v2/upload').replace(
      queryParameters: {
        'sessionId': sessionId,
        'fileId': object.key,
        'token': token,
      },
    );
    final uploadResp = await _client.post(
      uploadUri,
      headers: {'Content-Type': 'application/octet-stream'},
      body: object.bytes,
    );
    if (uploadResp.statusCode != 200) {
      throw StateError(
        'LocalSend v2 upload failed: HTTP ${uploadResp.statusCode}',
      );
    }

    if (!_events.isClosed) {
      _events.add(
        CourierWatchEvent(
          kind: CourierWatchEventKind.put,
          namespace: namespace,
          key: object.key,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
          sha256Hex: digest,
        ),
      );
    }
    return CourierPutResult(
      key: object.key,
      sha256Hex: digest,
      bytesWritten: object.bytes.length,
      dedupHit: false,
      transportId: id,
    );
  }

  @override
  Future<CourierObject?> get(String namespace, String key) async {
    final uri = Uri.parse(
      '$peerBaseUrl/api/localsend/v2/download',
    ).replace(queryParameters: {'namespace': namespace, 'fileId': key});
    final resp = await _client.get(uri);
    if (resp.statusCode == 404) return null;
    if (resp.statusCode != 200) {
      throw StateError('LocalSend v2 download failed: HTTP ${resp.statusCode}');
    }
    final bytes = Uint8List.fromList(resp.bodyBytes);
    final digest = bytesToHex((await _sha256.hash(bytes)).bytes);
    return CourierObject(key: key, bytes: bytes, sha256Hex: digest);
  }

  @override
  Future<CourierRangeListing> listRange(
    String namespace, {
    String lower = '',
    String upper = '~',
    int? limit,
  }) async {
    final uri = Uri.parse('$peerBaseUrl/api/localsend/v2/prepare-download')
        .replace(
          queryParameters: {
            'namespace': namespace,
            'lower': lower,
            'upper': upper,
          },
        );
    final resp = await _client.get(uri);
    if (resp.statusCode != 200) {
      throw StateError(
        'LocalSend v2 prepare-download failed: HTTP ${resp.statusCode}',
      );
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final files = (data['files'] as Map<String, dynamic>?) ?? const {};
    final keys = files.keys.toList()..sort();
    var truncated = false;
    var slice = keys;
    if (limit != null && keys.length > limit) {
      slice = keys.sublist(0, limit);
      truncated = true;
    }
    final xorHex = await RangeReconciler.xorFingerprint(slice);
    return CourierRangeListing(
      lower: lower,
      upper: upper,
      keys: slice,
      xorFingerprintHex: xorHex,
      truncated: truncated,
    );
  }

  @override
  Stream<CourierWatchEvent> watch(String namespace) =>
      _events.stream.where((e) => e.namespace == namespace);

  @override
  Future<void> close() async {
    await _events.close();
    if (_ownsClient) {
      _client.close();
    }
  }
}
