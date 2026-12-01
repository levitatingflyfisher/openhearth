/// Native dart:io implementation of [LocalMediaProxy].
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:comms_core/comms_core.dart';

import '../app_version.dart';
import 'guarded_http_client.dart';

bool _isLocalTarget(InternetAddress a) => isLocalNetworkIpAddress(a.rawAddress);

class LocalMediaProxy {
  LocalMediaProxy({
    HostResolver? resolve,
    AddressPolicy? allowTarget,
    Duration upstreamTimeout = const Duration(seconds: 20),
  })  : _resolve = resolve ?? InternetAddress.lookup,
        _allowTarget = allowTarget ?? _isLocalTarget,
        _upstreamTimeout = upstreamTimeout;

  final HostResolver _resolve;
  final AddressPolicy _allowTarget;
  final Duration _upstreamTimeout;

  HttpServer? _server;
  HttpClient? _client;
  final _routes = <String, Uri>{};
  final _random = Random.secure();
  bool _closed = false;

  static const int _maxRoutes = 16;
  static const int _maxRedirects = 3;

  static const _forwardRequestHeaders = <String>[
    HttpHeaders.rangeHeader,
    HttpHeaders.ifRangeHeader,
    HttpHeaders.ifNoneMatchHeader,
    HttpHeaders.ifModifiedSinceHeader,
  ];

  static const _forwardResponseHeaders = <String>[
    HttpHeaders.contentTypeHeader,
    HttpHeaders.contentLengthHeader,
    HttpHeaders.contentRangeHeader,
    HttpHeaders.acceptRangesHeader,
    HttpHeaders.etagHeader,
    HttpHeaders.lastModifiedHeader,
  ];

  /// Rewrites a cleartext `http://` local-network media URL to a loopback
  /// `http://127.0.0.1:<port>/stream/<token>` URL served by this proxy.
  ///
  /// Non-HTTP URLs (`https://`, `file://`), already-loopback URLs
  /// (`localhost`, `127.0.0.1`), public internet URLs, and link-local /
  /// metadata addresses are returned unchanged.
  Future<String> rewriteUrl(String url) async {
    if (_closed) return url;
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'http' || uri.host.isEmpty) return url;
    final host = _normalizeHost(uri.host);
    if (host == 'localhost' || host == '127.0.0.1' || host == '::1') {
      return url;
    }
    if (!await _shouldProxy(uri, host)) return url;
    final server = await _ensureStarted();
    final token = _registerRoute(uri);
    return 'http://127.0.0.1:${server.port}/stream/$token';
  }

  Future<bool> _shouldProxy(Uri uri, String host) async {
    if (isLocalNetworkHost(host)) return true;
    // Never proxy IP literals outside local-network ranges (public, loopback,
    // link-local/metadata) or reserved internal suffixes.
    if (InternetAddress.tryParse(host) != null) return false;
    if (host.endsWith('.localhost') || host.endsWith('.internal')) return false;
    // Private LAN or mesh DNS names may resolve to RFC 1918, RFC 6598, or
    // IPv6 ULA even without a `.local` suffix.
    try {
      final addrs =
          await _resolve(host).timeout(const Duration(seconds: 2));
      return addrs.isNotEmpty && addrs.every(_allowTarget);
    } catch (_) {
      return false;
    }
  }

  Future<HttpServer> _ensureStarted() async {
    final existing = _server;
    if (existing != null) return existing;
    final client = guardedHttpClient(resolve: _resolve, allow: _allowTarget)
      ..autoUncompress = false
      ..userAgent = trellisUserAgent;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (_closed) {
      client.close(force: true);
      await server.close(force: true);
      throw StateError('LocalMediaProxy was closed while starting.');
    }
    _client = client;
    _server = server;
    server.listen(
      (req) => unawaited(_handleRequest(req)),
      onError: (_) {},
    );
    return server;
  }

  String _registerRoute(Uri target) {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    final token = [
      for (final b in bytes) b.toRadixString(16).padLeft(2, '0'),
    ].join();
    _routes[token] = target;
    while (_routes.length > _maxRoutes) {
      _routes.remove(_routes.keys.first);
    }
    return token;
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      if (req.method != 'GET' && req.method != 'HEAD') {
        req.response.statusCode = HttpStatus.methodNotAllowed;
        await req.response.close();
        return;
      }
      final segs = req.uri.pathSegments;
      if (segs.length != 2 || segs[0] != 'stream') {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final target = _routes[segs[1]];
      final client = _client;
      if (target == null || client == null) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      var current = target;
      HttpClientResponse? upstream;
      for (var hop = 0; hop <= _maxRedirects; hop++) {
        final upReq = await client
            .openUrl(req.method, current)
            .timeout(_upstreamTimeout);
        upReq.followRedirects = false;
        for (final h in _forwardRequestHeaders) {
          final v = req.headers.value(h);
          if (v != null && v.isNotEmpty) upReq.headers.set(h, v);
        }
        final res = await upReq.close().timeout(_upstreamTimeout);
        if (_isRedirect(res.statusCode)) {
          final loc = res.headers.value(HttpHeaders.locationHeader);
          await res.drain<void>();
          if (loc == null || loc.isEmpty) {
            req.response.statusCode = HttpStatus.badGateway;
            await req.response.close();
            return;
          }
          final next = current.resolve(loc);
          if (next.scheme != 'http' && next.scheme != 'https') {
            req.response.statusCode = HttpStatus.forbidden;
            await req.response.close();
            return;
          }
          current = next;
          continue;
        }
        upstream = res;
        break;
      }

      if (upstream == null) {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
        return;
      }

      req.response.statusCode = upstream.statusCode;
      for (final h in _forwardResponseHeaders) {
        final v = upstream.headers.value(h);
        if (v != null && v.isNotEmpty) {
          req.response.headers.set(h, v);
        }
      }
      if (req.method == 'HEAD') {
        await upstream.drain<void>();
        await req.response.close();
        return;
      }
      await upstream.pipe(req.response);
    } catch (_) {
      try {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      } catch (_) {}
    }
  }

  static bool _isRedirect(int status) =>
      status == 301 ||
      status == 302 ||
      status == 303 ||
      status == 307 ||
      status == 308;

  static String _normalizeHost(String host) {
    var h = host.trim().toLowerCase();
    while (h.endsWith('.')) {
      h = h.substring(0, h.length - 1);
    }
    return h;
  }

  Future<void> close() async {
    _closed = true;
    _routes.clear();
    _client?.close(force: true);
    _client = null;
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }
}
