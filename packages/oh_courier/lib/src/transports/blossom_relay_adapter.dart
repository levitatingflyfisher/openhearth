import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import '../canonical_json.dart';
import '../range_reconciler.dart';
import 'courier_transport.dart';

/// BUD-02 Blossom blob descriptor returned by `PUT /upload` and `GET /list/<pubkey>`.
class BlossomBlobDescriptor {
  const BlossomBlobDescriptor({
    required this.url,
    required this.sha256,
    required this.size,
    required this.type,
    required this.uploaded,
  });

  final String url;
  final String sha256;
  final int size;
  final String type;
  final int uploaded;

  Map<String, Object?> toJson() => {
    'url': url,
    'sha256': sha256,
    'size': size,
    'type': type,
    'uploaded': uploaded,
  };

  factory BlossomBlobDescriptor.fromJson(Map<String, dynamic> json) =>
      BlossomBlobDescriptor(
        url: json['url'] as String? ?? '',
        sha256: json['sha256'] as String,
        size: (json['size'] as num).toInt(),
        type: json['type'] as String? ?? 'application/octet-stream',
        uploaded: (json['uploaded'] as num?)?.toInt() ?? 0,
      );
}

/// Lightweight in-process BUD-01/BUD-02 Blossom server with Negentropy range
/// listing support for deterministic local integration tests and home LAN mirrors.
class BlossomTestServer {
  HttpServer? _server;
  static final _sha256 = Sha256();

  // sha256 -> raw encrypted bytes
  final Map<String, Uint8List> _blobs = {};
  // namespace (pubkey) -> {key -> sha256}
  final Map<String, Map<String, String>> _namespaceKeys = {};
  // sha256 -> descriptor
  final Map<String, BlossomBlobDescriptor> _descriptors = {};

  int get port => _server?.port ?? 0;
  String get baseUrl => 'http://127.0.0.1:$port';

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
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      final path = req.uri.path;

      // BUD-02 PUT /upload
      if (req.method == 'PUT' && path == '/upload') {
        final builder = BytesBuilder(copy: false);
        await for (final chunk in req) {
          builder.add(chunk);
        }
        final bytes = builder.toBytes();
        final sha = bytesToHex((await _sha256.hash(bytes)).bytes);
        final declared = req.headers.value('x-sha-256');
        if (declared != null && declared.isNotEmpty && declared != sha) {
          req.response
            ..statusCode = HttpStatus.badRequest
            ..write(jsonEncode({'error': 'sha256_mismatch'}));
          await req.response.close();
          return;
        }
        final ns = req.headers.value('x-courier-namespace') ?? 'default';
        final key = req.headers.value('x-courier-key') ?? sha;
        final contentType =
            req.headers.value(HttpHeaders.contentTypeHeader) ??
            'application/octet-stream';

        final existed = _blobs.containsKey(sha);
        _blobs[sha] = bytes;
        _namespaceKeys.putIfAbsent(ns, () => {})[key] = sha;
        final desc = BlossomBlobDescriptor(
          url: '$baseUrl/$sha',
          sha256: sha,
          size: bytes.length,
          type: contentType,
          uploaded: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        );
        _descriptors[sha] = desc;

        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..headers.set('x-blossom-dedup', existed ? '1' : '0')
          ..write(jsonEncode(desc.toJson()));
        await req.response.close();
        return;
      }

      // BUD-02 GET /list/<namespace>
      if (req.method == 'GET' && path.startsWith('/list/')) {
        final ns = Uri.decodeComponent(path.substring('/list/'.length));
        final map = _namespaceKeys[ns] ?? const <String, String>{};
        final list = map.entries.map((e) {
          final desc = _descriptors[e.value];
          return {
            ...(desc?.toJson() ?? {'sha256': e.value, 'size': 0}),
            'key': e.key,
          };
        }).toList();
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(list));
        await req.response.close();
        return;
      }

      // Negentropy range framing POST /negentropy/<namespace>
      if (req.method == 'POST' && path.startsWith('/negentropy/')) {
        final ns = Uri.decodeComponent(path.substring('/negentropy/'.length));
        final body =
            jsonDecode(await utf8.decoder.bind(req).join())
                as Map<String, dynamic>;
        final lower = body['lower'] as String? ?? '';
        final upper = body['upper'] as String? ?? '~';
        final map = _namespaceKeys[ns] ?? const <String, String>{};
        final keys =
            map.keys
                .where(
                  (k) => k.compareTo(lower) >= 0 && k.compareTo(upper) <= 0,
                )
                .toList()
              ..sort();
        final xorHex = await RangeReconciler.xorFingerprint(keys);
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'keys': keys,
              'count': keys.length,
              'xor_hex': xorHex,
            }),
          );
        await req.response.close();
        return;
      }

      // BUD-01 GET /<sha256> or GET /key/<namespace>/<key>
      if (req.method == 'GET' && path.startsWith('/key/')) {
        final rest = path.substring('/key/'.length);
        final slash = rest.indexOf('/');
        if (slash > 0) {
          final ns = Uri.decodeComponent(rest.substring(0, slash));
          final key = Uri.decodeComponent(rest.substring(slash + 1));
          final sha = _namespaceKeys[ns]?[key];
          final blob = sha != null ? _blobs[sha] : null;
          if (blob != null) {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.binary
              ..headers.set('x-sha-256', sha!)
              ..add(blob);
            await req.response.close();
            return;
          }
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      if (req.method == 'GET' && path.length == 65 && path.startsWith('/')) {
        final sha = path.substring(1);
        final blob = _blobs[sha];
        if (blob == null) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.binary
          ..headers.set('x-sha-256', sha)
          ..add(blob);
        await req.response.close();
        return;
      }

      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    } catch (e) {
      req.response
        ..statusCode = HttpStatus.badRequest
        ..write(jsonEncode({'error': e.toString()}));
      await req.response.close();
    }
  }
}

/// Universal 4-method [CourierTransport] adapter for Blossom (BUD-01/BUD-02)
/// content-addressed encrypted blob HTTP servers with Negentropy range framing.
class BlossomRelayAdapter implements CourierTransport {
  BlossomRelayAdapter({
    required String baseUrl,
    this.authHeaderBuilder,
    http.Client? client,
  }) : baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), ''),
       _client = client ?? http.Client(),
       _ownsClient = client == null;

  final String baseUrl;

  /// Optional BUD-01 `Authorization: Nostr <base64-event>` header builder.
  final String Function(String action, String sha256Hex)? authHeaderBuilder;

  final http.Client _client;
  final bool _ownsClient;

  static final _sha256 = Sha256();
  final Map<String, Map<String, String>> _localKeyToSha = {};
  final StreamController<CourierWatchEvent> _events =
      StreamController<CourierWatchEvent>.broadcast();

  @override
  String get id => 'blossom-bud01';

  @override
  String get displayName => 'Blossom Relay ($baseUrl)';

  @override
  bool get supportsOfflineGhostMode => false;

  @override
  Future<CourierPutResult> put(String namespace, CourierObject object) async {
    final digest = bytesToHex((await _sha256.hash(object.bytes)).bytes);
    final headers = <String, String>{
      'Content-Type': object.contentType,
      'X-SHA-256': digest,
      'X-Courier-Namespace': namespace,
      'X-Courier-Key': object.key,
    };
    final auth = authHeaderBuilder?.call('upload', digest);
    if (auth != null && auth.isNotEmpty) {
      headers['Authorization'] = auth;
    }

    final resp = await _client.put(
      Uri.parse('$baseUrl/upload'),
      headers: headers,
      body: object.bytes,
    );
    if (resp.statusCode != 200 && resp.statusCode != 201) {
      throw StateError('Blossom PUT /upload failed: HTTP ${resp.statusCode}');
    }
    final desc = BlossomBlobDescriptor.fromJson(
      jsonDecode(resp.body) as Map<String, dynamic>,
    );
    if (desc.sha256 != digest) {
      throw StateError(
        'Blossom server returned mismatched SHA-256 (${desc.sha256} != $digest)',
      );
    }

    _localKeyToSha.putIfAbsent(namespace, () => {})[object.key] = digest;
    final dedupHit = resp.headers['x-blossom-dedup'] == '1';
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
      dedupHit: dedupHit,
      transportId: id,
    );
  }

  @override
  Future<CourierObject?> get(String namespace, String key) async {
    // Support both direct SHA-256 BUD-01 lookup (`GET /<sha256>`) and
    // namespace/key lookup (`GET /key/<namespace>/<key>`).
    final mappedSha = _localKeyToSha[namespace]?[key];
    final isShaKey = RegExp(r'^[0-9a-f]{64}$').hasMatch(key);
    final targetSha = mappedSha ?? (isShaKey ? key : null);

    final uri = targetSha != null
        ? Uri.parse('$baseUrl/$targetSha')
        : Uri.parse(
            '$baseUrl/key/${Uri.encodeComponent(namespace)}/${Uri.encodeComponent(key)}',
          );
    final resp = await _client.get(uri);
    if (resp.statusCode == 404) return null;
    if (resp.statusCode != 200) {
      throw StateError('Blossom GET failed: HTTP ${resp.statusCode}');
    }
    final bytes = Uint8List.fromList(resp.bodyBytes);
    final actualSha = bytesToHex((await _sha256.hash(bytes)).bytes);
    if (targetSha != null && actualSha != targetSha) {
      throw StateError(
        'Blossom content-addressed integrity check failed: $actualSha != $targetSha',
      );
    }
    return CourierObject(key: key, bytes: bytes, sha256Hex: actualSha);
  }

  @override
  Future<CourierRangeListing> listRange(
    String namespace, {
    String lower = '',
    String upper = '~',
    int? limit,
  }) async {
    // Prefer Negentropy range framing when the Blossom relay supports it,
    // falling back to BUD-02 `GET /list/<namespace>`.
    final negResp = await _client.post(
      Uri.parse('$baseUrl/negentropy/${Uri.encodeComponent(namespace)}'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'lower': lower, 'upper': upper}),
    );

    List<String> keys;
    if (negResp.statusCode == 200) {
      final data = jsonDecode(negResp.body) as Map<String, dynamic>;
      keys = (data['keys'] as List<dynamic>).cast<String>();
    } else {
      final listResp = await _client.get(
        Uri.parse('$baseUrl/list/${Uri.encodeComponent(namespace)}'),
      );
      if (listResp.statusCode != 200) {
        throw StateError(
          'Blossom listRange failed: HTTP ${listResp.statusCode}',
        );
      }
      final items = (jsonDecode(listResp.body) as List<dynamic>)
          .cast<Map<String, dynamic>>();
      keys = items
          .map((item) => (item['key'] as String?) ?? (item['sha256'] as String))
          .where((k) => k.compareTo(lower) >= 0 && k.compareTo(upper) <= 0)
          .toList();
    }

    keys.sort();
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
