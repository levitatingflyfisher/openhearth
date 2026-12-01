import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import '../canonical_json.dart';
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

/// Lightweight in-process strict BUD-01/BUD-02 Blossom server for integration
/// tests. Implements only standard Blossom endpoints (`PUT /upload`,
/// `GET /<sha256>`, `GET /list/<pubkey>`), with zero proprietary Courier
/// headers or custom range routes.
class BlossomTestServer {
  HttpServer? _server;
  static final _sha256 = Sha256();

  final Map<String, Uint8List> _blobs = {};
  final Map<String, BlossomBlobDescriptor> _descriptors = {};
  final Map<String, Set<String>> _pubkeyBlobs = {};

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
        final contentType =
            req.headers.value(HttpHeaders.contentTypeHeader) ??
            'application/octet-stream';
        final authHeader = req.headers.value(HttpHeaders.authorizationHeader);
        final pubkey = _extractPubkeyFromAuth(authHeader) ?? 'anonymous';

        final existed = _blobs.containsKey(sha);
        _blobs[sha] = bytes;
        _pubkeyBlobs.putIfAbsent(pubkey, () => <String>{}).add(sha);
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

      // BUD-02 GET /list/<pubkey>
      if (req.method == 'GET' && path.startsWith('/list/')) {
        final pubkey = Uri.decodeComponent(path.substring('/list/'.length));
        final hashes = _pubkeyBlobs[pubkey] ?? const <String>{};
        final list = hashes
            .map((sha) => _descriptors[sha]?.toJson())
            .whereType<Map<String, Object?>>()
            .toList();
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(list));
        await req.response.close();
        return;
      }

      // BUD-01 GET /<sha256>
      if (req.method == 'GET' &&
          path.length == 65 &&
          path.startsWith('/') &&
          RegExp(r'^/[0-9a-f]{64}$').hasMatch(path)) {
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

  static String? _extractPubkeyFromAuth(String? authHeader) {
    if (authHeader == null || !authHeader.startsWith('Nostr ')) return null;
    final token = authHeader.substring('Nostr '.length).trim();
    if (token.isEmpty) return null;
    try {
      final padded = token + '=' * ((4 - token.length % 4) % 4);
      final decoded = jsonDecode(utf8.decode(base64Url.decode(padded)));
      if (decoded is Map<String, dynamic> && decoded['pubkey'] is String) {
        return decoded['pubkey'] as String;
      }
    } catch (_) {
      // Non-JSON test auth token falls back to raw token tag.
    }
    return token;
  }
}

/// Strict BUD-01/BUD-02 Blossom [ContentBlobStore] client.
///
/// Speaks only standard content-addressed Blossom HTTP (`PUT /upload`,
/// `GET /<sha256>`, `GET /list/<pubkey>`) and verifies SHA-256 integrity on
/// every upload response and download.
class BlossomRelayAdapter implements ContentBlobStore {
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
  static final _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

  @override
  String get id => 'blossom-bud01';

  @override
  String get displayName => 'Blossom Content Store ($baseUrl)';

  @override
  Future<ContentBlobPutResult> putBlob(
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
  }) async {
    final digest = bytesToHex((await _sha256.hash(bytes)).bytes);
    final headers = <String, String>{
      'Content-Type': contentType,
      'X-SHA-256': digest,
    };
    final auth = authHeaderBuilder?.call('upload', digest);
    if (auth != null && auth.isNotEmpty) {
      headers['Authorization'] = auth;
    }

    final resp = await _client.put(
      Uri.parse('$baseUrl/upload'),
      headers: headers,
      body: bytes,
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

    return ContentBlobPutResult(
      sha256Hex: digest,
      bytesWritten: bytes.length,
      dedupHit: resp.headers['x-blossom-dedup'] == '1',
      url: desc.url.isNotEmpty ? desc.url : '$baseUrl/$digest',
      storeId: id,
    );
  }

  @override
  Future<Uint8List?> getBlob(String sha256Hex) async {
    final normalized = sha256Hex.toLowerCase();
    if (!_sha256Pattern.hasMatch(normalized)) {
      throw ArgumentError.value(
        sha256Hex,
        'sha256Hex',
        'Blossom BUD-01 lookup requires a 64-character lowercase SHA-256 hex digest',
      );
    }
    final resp = await _client.get(Uri.parse('$baseUrl/$normalized'));
    if (resp.statusCode == 404) return null;
    if (resp.statusCode != 200) {
      throw StateError('Blossom GET /$normalized failed: HTTP ${resp.statusCode}');
    }
    final bytes = Uint8List.fromList(resp.bodyBytes);
    final actualSha = bytesToHex((await _sha256.hash(bytes)).bytes);
    if (actualSha != normalized) {
      throw StateError(
        'Blossom content-addressed integrity check failed: $actualSha != $normalized',
      );
    }
    return bytes;
  }

  /// Queries BUD-02 `GET /list/<pubkey>` for descriptors published by [pubkeyHex].
  Future<List<BlossomBlobDescriptor>> listBlobs(String pubkeyHex) async {
    final headers = <String, String>{};
    final auth = authHeaderBuilder?.call('list', pubkeyHex);
    if (auth != null && auth.isNotEmpty) {
      headers['Authorization'] = auth;
    }
    final resp = await _client.get(
      Uri.parse('$baseUrl/list/${Uri.encodeComponent(pubkeyHex)}'),
      headers: headers,
    );
    if (resp.statusCode != 200) {
      throw StateError('Blossom GET /list failed: HTTP ${resp.statusCode}');
    }
    final items = (jsonDecode(resp.body) as List<dynamic>)
        .cast<Map<String, dynamic>>();
    return items.map(BlossomBlobDescriptor.fromJson).toList();
  }

  @override
  Future<void> close() async {
    if (_ownsClient) {
      _client.close();
    }
  }
}
