import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'chunked_vault_cipher.dart';

/// Byte-range data source served by [VaultVideoStreamServer].
abstract class VaultByteRangeSource {
  int get totalSize;
  String get mimeType;

  /// Streams decrypted plaintext bytes covering `[start, endInclusive]` in
  /// bounded memory chunks.
  Stream<Uint8List> streamRange(int start, int endInclusive);

  /// Releases file handles and zeroizes any cached plaintext or key material.
  Future<void> close();
}

/// Seekable O(1)-RAM range source backed by a `KSL3` [ChunkedVaultBlobReader].
class ChunkedVaultByteRangeSource implements VaultByteRangeSource {
  ChunkedVaultByteRangeSource(this._reader);

  final ChunkedVaultBlobReader _reader;

  @override
  int get totalSize => _reader.totalSize;

  @override
  String get mimeType => _reader.mimeType;

  @override
  Stream<Uint8List> streamRange(int start, int endInclusive) =>
      _reader.streamRange(start, endInclusive);

  @override
  Future<void> close() => _reader.close();
}

/// Backward-compatible fallback range source for legacy single-blob
/// `KSL1`/`KSL2` videos. Streams slices in bounded chunks and zeroizes the
/// backing buffer on [close].
class LegacyMemoryVaultByteRangeSource implements VaultByteRangeSource {
  LegacyMemoryVaultByteRangeSource({
    required Uint8List plaintextBytes,
    required this.mimeType,
    this.sliceSize = 128 * 1024,
  }) : _bytes = Uint8List.fromList(plaintextBytes);

  final Uint8List _bytes;
  @override
  final String mimeType;
  final int sliceSize;
  bool _closed = false;

  @override
  int get totalSize => _bytes.length;

  @override
  Stream<Uint8List> streamRange(int start, int endInclusive) async* {
    if (_closed || _bytes.isEmpty || start > endInclusive) return;
    var cursor = start;
    while (cursor <= endInclusive && !_closed) {
      final end = (cursor + sliceSize - 1) > endInclusive
          ? endInclusive
          : (cursor + sliceSize - 1);
      yield Uint8List.fromList(
        Uint8List.sublistView(_bytes, cursor, end + 1),
      );
      cursor = end + 1;
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (var i = 0; i < _bytes.length; i++) {
      _bytes[i] = 0;
    }
  }
}

/// Parsed RFC 9110 single byte range `[start, end]` (inclusive).
class ParsedHttpByteRange {
  const ParsedHttpByteRange({required this.start, required this.end});

  final int start;
  final int end;

  int get length => end - start + 1;
}

/// Ephemeral, bearer-authenticated `127.0.0.1` loopback HTTP streaming server
/// supporting `HEAD`, `GET`, and `206 Partial Content` `Range` requests.
///
/// Serves decrypted vault video byte ranges on demand with zero plaintext
/// files written to disk and O(chunkSize) working memory. All tokens, active
/// streams, and underlying key material are revoked immediately when
/// [revokeAllAndStop] is called on vault lock or app backgrounding.
class VaultVideoStreamServer {
  HttpServer? _server;
  String? _sessionToken;
  int _epoch = 0;
  final Map<String, VaultByteRangeSource> _sources =
      <String, VaultByteRangeSource>{};
  final Set<HttpResponse> _activeResponses = <HttpResponse>{};

  bool get isRunning => _server != null && _sessionToken != null;
  int? get port => _server?.port;
  int get registeredSourceCount => _sources.length;

  /// Ensures the ephemeral `127.0.0.1` HTTP server is listening with a fresh
  /// cryptographic session token.
  Future<void> ensureStarted() async {
    if (_server != null && _sessionToken != null) return;
    final token = _generateRandomHexToken(32);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    _sessionToken = token;
    _epoch++;
    final boundEpoch = _epoch;
    unawaited(
      server.forEach((request) {
        if (boundEpoch != _epoch) {
          request.response.statusCode = HttpStatus.serviceUnavailable;
          unawaited(request.response.close());
          return;
        }
        unawaited(_handleRequest(request, boundEpoch));
      }),
    );
  }

  /// Registers [source] for [assetId] and returns its authenticated loopback
  /// streaming URL `http://127.0.0.1:<port>/v/<sessionToken>/<assetId>`.
  Future<Uri> registerSource(
    String assetId,
    VaultByteRangeSource source,
  ) async {
    await ensureStarted();
    final previous = _sources.remove(assetId);
    if (previous != null) {
      await previous.close();
    }
    _sources[assetId] = source;
    final encodedId = Uri.encodeComponent(assetId);
    return Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: _server!.port,
      path: '/v/$_sessionToken/$encodedId',
    );
  }

  /// Revokes and closes the stream source for a single [assetId].
  Future<void> unregisterAsset(String assetId) async {
    final removed = _sources.remove(assetId);
    if (removed != null) {
      await removed.close();
    }
  }

  /// Immediately invalidates the session token, closes all registered sources,
  /// aborts any in-flight responses, and shuts down the loopback server.
  Future<void> revokeAllAndStop() async {
    _epoch++;
    _sessionToken = null;
    final server = _server;
    _server = null;

    final sources = _sources.values.toList();
    _sources.clear();
    for (final src in sources) {
      try {
        await src.close();
      } on Object {
        // Ignore teardown errors.
      }
    }

    final responses = _activeResponses.toList();
    _activeResponses.clear();
    for (final res in responses) {
      try {
        final socket = await res.detachSocket(writeHeaders: false);
        socket.destroy();
      } on Object {
        try {
          await res.close();
        } on Object {
          // Already closed.
        }
      }
    }

    if (server != null) {
      try {
        await server.close(force: true);
      } on Object {
        // Ignore shutdown errors.
      }
    }
  }

  /// Parses an HTTP `Range: bytes=...` header value against [totalSize].
  /// Returns `null` when the header is syntactically invalid or unsatisfiable.
  static ParsedHttpByteRange? parseByteRange(String rangeHeader, int totalSize) {
    if (totalSize <= 0) return null;
    final trimmed = rangeHeader.trim();
    if (!trimmed.toLowerCase().startsWith('bytes=')) return null;
    final spec = trimmed.substring(6).trim();
    // Single-range requests only (video players always send a single range).
    if (spec.isEmpty || spec.contains(',')) return null;
    final dashIdx = spec.indexOf('-');
    if (dashIdx < 0) return null;

    final startPart = spec.substring(0, dashIdx).trim();
    final endPart = spec.substring(dashIdx + 1).trim();

    if (startPart.isEmpty) {
      // Suffix byte-range: bytes=-N
      final suffix = int.tryParse(endPart);
      if (suffix == null || suffix <= 0) return null;
      final start = suffix >= totalSize ? 0 : totalSize - suffix;
      return ParsedHttpByteRange(start: start, end: totalSize - 1);
    }

    final start = int.tryParse(startPart);
    if (start == null || start < 0 || start >= totalSize) return null;

    if (endPart.isEmpty) {
      return ParsedHttpByteRange(start: start, end: totalSize - 1);
    }

    final parsedEnd = int.tryParse(endPart);
    if (parsedEnd == null || parsedEnd < start) return null;
    final clampedEnd =
        parsedEnd >= totalSize ? totalSize - 1 : parsedEnd;
    return ParsedHttpByteRange(start: start, end: clampedEnd);
  }

  Future<void> _handleRequest(HttpRequest request, int boundEpoch) async {
    final response = request.response;
    _activeResponses.add(response);
    try {
      final remote = request.connectionInfo?.remoteAddress;
      if (remote != null && !remote.isLoopback) {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }

      final method = request.method.toUpperCase();
      if (method != 'GET' && method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        response.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
        await response.close();
        return;
      }

      final segments = request.uri.pathSegments;
      final activeToken = _sessionToken;
      if (boundEpoch != _epoch ||
          activeToken == null ||
          segments.length != 3 ||
          segments[0] != 'v') {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }

      if (!_constantTimeEquals(segments[1], activeToken)) {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }

      final assetId = Uri.decodeComponent(segments[2]);
      final source = _sources[assetId];
      if (source == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final totalSize = source.totalSize;
      response.headers.set(HttpHeaders.contentTypeHeader, source.mimeType);
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      response.headers.set(
        HttpHeaders.cacheControlHeader,
        'no-store, no-cache, must-revalidate',
      );
      response.headers.set(HttpHeaders.pragmaHeader, 'no-cache');

      final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      int start = 0;
      int end = totalSize > 0 ? totalSize - 1 : -1;

      if (rangeHeader != null && rangeHeader.trim().isNotEmpty) {
        final parsed = parseByteRange(rangeHeader, totalSize);
        if (parsed == null) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes */$totalSize',
          );
          response.headers.contentLength = 0;
          await response.close();
          return;
        }
        start = parsed.start;
        end = parsed.end;
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$totalSize',
        );
        response.headers.contentLength = parsed.length;
      } else {
        response.statusCode = HttpStatus.ok;
        response.headers.contentLength = totalSize;
      }

      if (method == 'HEAD' || totalSize == 0 || end < start) {
        await response.close();
        return;
      }

      await for (final chunk in source.streamRange(start, end)) {
        if (boundEpoch != _epoch) break;
        response.add(chunk);
        await response.flush();
      }
      await response.close();
    } on SocketException {
      // Client cancelled mid-range (normal during video scrubbing/seeking).
    } on HttpException {
      // Client disconnected mid-stream.
    } on StateError {
      // Source closed while streaming due to lock/revocation.
    } on Object {
      try {
        response.statusCode = HttpStatus.internalServerError;
        await response.close();
      } on Object {
        // Response headers already committed or socket closed.
      }
    } finally {
      _activeResponses.remove(response);
    }
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  static String _generateRandomHexToken(int numBytes) {
    final rng = Random.secure();
    final buf = StringBuffer();
    for (var i = 0; i < numBytes; i++) {
      buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }
}
