import 'dart:convert';
import 'dart:io';

import 'package:comms_core/comms_core.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trellis/db/database.dart';
import 'package:trellis/features/feeds/feeds_repository.dart';
import 'package:trellis/net/guarded_http_client.dart';
import 'package:trellis/net/io_fetcher.dart';
import 'package:trellis/net/local_media_proxy_io.dart';

const _sampleFeedXml = '''
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0">
  <channel>
    <title>Local Network Show</title>
    <link>http://homebox.local:8090/</link>
    <description>Household audio feed.</description>
    <item>
      <title>Episode 1</title>
      <guid>local-ep-1</guid>
      <pubDate>Sun, 29 Nov 2026 08:00:00 GMT</pubDate>
      <enclosure url="http://homebox.local:8090/ep1.mp3" length="12345" type="audio/mpeg" />
    </item>
  </channel>
</rss>
''';

class _RecordingFetcher implements HttpFetcher {
  final List<Uri> requested = <Uri>[];

  @override
  Future<FetchResponse> get(
    Uri url, {
    Map<String, String>? headers,
    Duration? timeout,
  }) async {
    requested.add(url);
    return FetchResponse(
      statusCode: 200,
      headers: const {'content-type': 'application/rss+xml; charset=utf-8'},
      body: Stream<List<int>>.value(utf8.encode(_sampleFeedXml)),
    );
  }
}

void main() {
  setUpAll(() => HttpOverrides.global = null);

  group('LocalMediaProxy', () {
    late HttpServer upstream;
    late int port;
    final payload = utf8.encode('0123456789abcdefghij');

    setUp(() async {
      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = upstream.port;
      upstream.listen((req) async {
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/mpeg');
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (range != null && range.startsWith('bytes=')) {
          final parts = range.substring(6).split('-');
          final start = int.parse(parts[0]);
          final end = parts.length > 1 && parts[1].isNotEmpty
              ? int.parse(parts[1])
              : payload.length - 1;
          final slice = payload.sublist(start, end + 1);
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${payload.length}',
          );
          req.response.headers.contentLength = slice.length;
          if (req.method != 'HEAD') {
            req.response.add(slice);
          }
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentLength = payload.length;
        if (req.method != 'HEAD') {
          req.response.add(payload);
        }
        await req.response.close();
      });
    });

    tearDown(() async {
      await upstream.close(force: true);
    });

    test('leaves HTTPS, loopback, public HTTP, and metadata URLs untouched',
        () async {
      final proxy = LocalMediaProxy(
        resolve: (host) async => [InternetAddress('93.184.216.34')],
      );
      addTearDown(proxy.close);

      for (final unchanged in const [
        'https://podcasts.example.org/ep1.mp3',
        'https://192.168.1.50:8090/ep1.mp3',
        'http://localhost:8090/ep1.mp3',
        'http://127.0.0.1:8090/ep1.mp3',
        'http://podcasts.example.org/ep1.mp3',
        'http://169.254.169.254/latest/meta-data',
      ]) {
        expect(await proxy.rewriteUrl(unchanged), unchanged, reason: unchanged);
      }
    });

    test('proxies cleartext local-network GET, Range 206, and HEAD via 127.0.0.1',
        () async {
      final proxy = LocalMediaProxy(
        resolve: (host) async => [InternetAddress.loopbackIPv4],
        allowTarget: (a) => a.isLoopback || isLocalNetworkIpAddress(a.rawAddress),
      );
      addTearDown(proxy.close);

      final rewritten =
          await proxy.rewriteUrl('http://homebox.local:$port/ep1.mp3');
      final uri = Uri.parse(rewritten);
      expect(uri.scheme, 'http');
      expect(uri.host, '127.0.0.1');
      expect(uri.path, startsWith('/stream/'));

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      // Full GET
      final getReq = await client.getUrl(uri);
      final getRes = await getReq.close();
      expect(getRes.statusCode, HttpStatus.ok);
      expect(getRes.headers.value(HttpHeaders.contentTypeHeader), 'audio/mpeg');
      expect(getRes.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
      final fullBody = await utf8.decoder.bind(getRes).join();
      expect(fullBody, '0123456789abcdefghij');

      // Range GET (seeking)
      final rangeReq = await client.getUrl(uri);
      rangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=4-9');
      final rangeRes = await rangeReq.close();
      expect(rangeRes.statusCode, HttpStatus.partialContent);
      expect(
        rangeRes.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 4-9/20',
      );
      final sliceBody = await utf8.decoder.bind(rangeRes).join();
      expect(sliceBody, '456789');

      // HEAD
      final headReq = await client.headUrl(uri);
      final headRes = await headReq.close();
      expect(headRes.statusCode, HttpStatus.ok);
      expect(headRes.headers.contentLength, payload.length);
      expect(await headRes.toList(), isEmpty);

      // Unknown token -> 404
      final missingReq =
          await client.getUrl(uri.replace(path: '/stream/does-not-exist'));
      final missingRes = await missingReq.close();
      expect(missingRes.statusCode, HttpStatus.notFound);
      await missingRes.drain<void>();

      // POST -> 405
      final postReq = await client.postUrl(uri);
      final postRes = await postReq.close();
      expect(postRes.statusCode, HttpStatus.methodNotAllowed);
      await postRes.drain<void>();
    });

    test('rewrites RFC 1918, RFC 6598, and private-DNS hosts to loopback',
        () async {
      final proxy = LocalMediaProxy(
        resolve: (host) async => [InternetAddress('100.64.10.20')],
      );
      addTearDown(proxy.close);

      for (final localUrl in const [
        'http://192.168.1.50:8090/ep1.mp3',
        'http://10.0.0.5:8090/ep1.mp3',
        'http://172.16.0.9:8090/ep1.mp3',
        'http://100.64.10.20:8090/ep1.mp3',
        'http://media.local:8090/ep1.mp3',
        'http://podcasts.home.internal-dns.example:8090/ep1.mp3',
      ]) {
        final rewritten = await proxy.rewriteUrl(localUrl);
        final u = Uri.parse(rewritten);
        expect(u.host, '127.0.0.1', reason: localUrl);
        expect(u.path, startsWith('/stream/'), reason: localUrl);
      }
    });
  });

  group('Local-network podcast subscriptions and SSRF boundaries', () {
    test('FeedsRepository subscribes to RFC 1918, RFC 6598, and .local feeds '
        'while keeping loopback and metadata blocked', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final profileId = await db.profilesDao.create('Ada');

      for (final localFeed in const [
        'http://192.168.1.50:8090/feed.xml',
        'http://10.0.0.5:8090/feed.xml',
        'http://100.64.10.20:8090/feed.xml',
        'http://homebox.local:8090/feed.xml',
      ]) {
        final fetcher = _RecordingFetcher();
        final repo = FeedsRepository(db: db, fetcher: fetcher);
        final res =
            await repo.subscribe(profileId: profileId, rawUrl: localFeed);
        expect(res, isA<SubscribeSuccess>(), reason: localFeed);
        expect(fetcher.requested.first.toString(), localFeed);
      }

      final blockedFetcher = _RecordingFetcher();
      final repo = FeedsRepository(db: db, fetcher: blockedFetcher);
      for (final blocked in const [
        'http://127.0.0.1:8090/feed.xml',
        'http://localhost:8090/feed.xml',
        'http://169.254.169.254/latest/meta-data/',
        'http://metadata.google.internal/feed.xml',
      ]) {
        final res = await repo.subscribe(profileId: profileId, rawUrl: blocked);
        expect(res, isA<SubscribeFailure>(), reason: blocked);
      }
      expect(blockedFetcher.requested, isEmpty);
    });

    test('isPublicOrLocalNetworkAddress allows LAN ranges and blocks loopback/metadata',
        () {
      expect(isPublicOrLocalNetworkAddress(InternetAddress('192.168.1.50')), isTrue);
      expect(isPublicOrLocalNetworkAddress(InternetAddress('10.0.0.5')), isTrue);
      expect(isPublicOrLocalNetworkAddress(InternetAddress('172.16.0.1')), isTrue);
      expect(isPublicOrLocalNetworkAddress(InternetAddress('100.64.10.20')), isTrue);
      expect(isPublicOrLocalNetworkAddress(InternetAddress('93.184.216.34')), isTrue);

      expect(isPublicOrLocalNetworkAddress(InternetAddress('127.0.0.1')), isFalse);
      expect(isPublicOrLocalNetworkAddress(InternetAddress('169.254.169.254')), isFalse);
      expect(isPublicOrLocalNetworkAddress(InternetAddress('0.0.0.0')), isFalse);
    });

    test('IoHttpFetcher(allowLocalNetwork: true) still blocks public-to-private redirects',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response.statusCode = HttpStatus.found;
        req.response.headers
            .set(HttpHeaders.locationHeader, 'http://192.168.1.50/admin');
        await req.response.close();
      });

      final fetcher = IoHttpFetcher(
        allowLocalNetwork: true,
        allowAddress: (a) => a.isLoopback || isPublicOrLocalNetworkAddress(a),
        resolve: (host) async => [InternetAddress.loopbackIPv4],
      );
      addTearDown(fetcher.close);

      await expectLater(
        fetcher.get(Uri.parse('http://public.example:${server.port}/start')),
        throwsA(isA<UnsafeUrlException>()),
      );
    });
  });
}
