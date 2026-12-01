import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:reckonparty_relay/relay.dart';
import 'package:shelf/shelf_io.dart' as io;
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late String base;

  const adminHeaders = {adminTokenHeader: 'host-admin-token-0001'};
  const voter1Headers = {ballotTokenHeader: 'voter-ballot-token-0001'};
  const voter2Headers = {ballotTokenHeader: 'voter-ballot-token-0002'};

  setUp(() async {
    server =
        await io.serve(createRelayHandler(InMemoryBlobStore()), 'localhost', 0);
    base = 'http://localhost:${server.port}';
  });

  tearDown(() async => server.close(force: true));

  Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

  test('healthz responds ok', () async {
    final r = await http.get(Uri.parse('$base/healthz'));
    expect(r.statusCode, 200);
  });

  test('GET unknown party is 404', () async {
    final r = await http.get(Uri.parse('$base/parties/nope'));
    expect(r.statusCode, 404);
  });

  test('publish then fetch round-trips the opaque party blob', () async {
    final put = await http.put(
      Uri.parse('$base/parties/p1'),
      headers: adminHeaders,
      body: bytes('CIPHERTEXT'),
    );
    expect(put.statusCode, 200);

    final get = await http.get(Uri.parse('$base/parties/p1'));
    expect(get.statusCode, 200);
    final json = jsonDecode(get.body) as Map<String, dynamic>;
    expect(utf8.decode(base64.decode(json['party'] as String)), 'CIPHERTEXT');
    expect(json['closed'], false);
    expect(json['ballots'], isEmpty);
  });

  test('PUT /parties/<id> requires admin token and rejects wrong token',
      () async {
    final noToken = await http.put(
      Uri.parse('$base/parties/p1'),
      body: bytes('P'),
    );
    expect(noToken.statusCode, 401);

    final create = await http.put(
      Uri.parse('$base/parties/p1'),
      headers: adminHeaders,
      body: bytes('P1'),
    );
    expect(create.statusCode, 200);

    final hijacked = await http.put(
      Uri.parse('$base/parties/p1'),
      headers: const {adminTokenHeader: 'wrong-admin-token-9999'},
      body: bytes('P_EVIL'),
    );
    expect(hijacked.statusCode, 403);

    final updated = await http.put(
      Uri.parse('$base/parties/p1'),
      headers: adminHeaders,
      body: bytes('P2'),
    );
    expect(updated.statusCode, 200);
  });

  test('ballots append, are keyed by id, and round-trip', () async {
    await http.put(
      Uri.parse('$base/parties/p1'),
      headers: adminHeaders,
      body: bytes('P'),
    );
    await http.put(
      Uri.parse('$base/parties/p1/ballots/b1'),
      headers: voter1Headers,
      body: bytes('V1'),
    );
    await http.put(
      Uri.parse('$base/parties/p1/ballots/b2'),
      headers: voter2Headers,
      body: bytes('V2'),
    );

    final json =
        jsonDecode((await http.get(Uri.parse('$base/parties/p1'))).body)
            as Map<String, dynamic>;
    final ballots = (json['ballots'] as Map).cast<String, dynamic>();
    expect(ballots.keys, containsAll(['b1', 'b2']));
    expect(utf8.decode(base64.decode(ballots['b1'] as String)), 'V1');
  });

  test('ballot to an unknown party is 404', () async {
    final r = await http.put(
      Uri.parse('$base/parties/ghost/ballots/b1'),
      headers: voter1Headers,
      body: bytes('V'),
    );
    expect(r.statusCode, 404);
  });

  test('ballot writes enforce per-slot token authorization', () async {
    await http.put(
      Uri.parse('$base/parties/p1'),
      headers: adminHeaders,
      body: bytes('P'),
    );
    final noToken = await http.put(
      Uri.parse('$base/parties/p1/ballots/b1'),
      body: bytes('first'),
    );
    expect(noToken.statusCode, 401);

    final first = await http.put(
      Uri.parse('$base/parties/p1/ballots/b1'),
      headers: voter1Headers,
      body: bytes('first'),
    );
    expect(first.statusCode, 200);

    // Another voter cannot overwrite b1.
    final hijack = await http.put(
      Uri.parse('$base/parties/p1/ballots/b1'),
      headers: voter2Headers,
      body: bytes('hijacked'),
    );
    expect(hijack.statusCode, 403);

    // Original voter can revise b1 using the same ballot token.
    final revise = await http.put(
      Uri.parse('$base/parties/p1/ballots/b1'),
      headers: voter1Headers,
      body: bytes('second'),
    );
    expect(revise.statusCode, 200);

    final json =
        jsonDecode((await http.get(Uri.parse('$base/parties/p1'))).body)
            as Map<String, dynamic>;
    final ballots = (json['ballots'] as Map).cast<String, dynamic>();
    expect(ballots.length, 1);
    expect(utf8.decode(base64.decode(ballots['b1'] as String)), 'second');
  });

  test('closing a party requires host admin token and rejects further ballots',
      () async {
    await http.put(
      Uri.parse('$base/parties/p1'),
      headers: adminHeaders,
      body: bytes('P'),
    );

    final unauthClose = await http.post(Uri.parse('$base/parties/p1/close'));
    expect(unauthClose.statusCode, 401);

    final badClose = await http.post(
      Uri.parse('$base/parties/p1/close'),
      headers: const {adminTokenHeader: 'wrong-admin-token'},
    );
    expect(badClose.statusCode, 403);

    final close = await http.post(
      Uri.parse('$base/parties/p1/close'),
      headers: adminHeaders,
    );
    expect(close.statusCode, 200);

    final r = await http.put(
      Uri.parse('$base/parties/p1/ballots/late'),
      headers: voter1Headers,
      body: bytes('V'),
    );
    expect(r.statusCode, 409);

    final json =
        jsonDecode((await http.get(Uri.parse('$base/parties/p1'))).body)
            as Map<String, dynamic>;
    expect(json['closed'], true);
  });

  test('oversized blob is rejected with 413', () async {
    final big = Uint8List(256 * 1024 + 1);
    final r = await http.put(
      Uri.parse('$base/parties/p1'),
      headers: adminHeaders,
      body: big,
    );
    expect(r.statusCode, 413);
  });

  test('TTL eviction and quota bounds prevent unbounded memory growth',
      () async {
    var now = DateTime.utc(2026, 1, 1, 0, 0, 0);
    final bounded = InMemoryBlobStore(
      clock: () => now,
      partyTtl: const Duration(hours: 24),
      maxParties: 2,
      maxBallotsPerParty: 2,
      maxTotalBytes: 30,
    );
    final boundedServer =
        await io.serve(createRelayHandler(bounded), 'localhost', 0);
    addTearDown(() => boundedServer.close(force: true));
    final bBase = 'http://localhost:${boundedServer.port}';

    expect(
      (await http.put(Uri.parse('$bBase/parties/p1'),
              headers: adminHeaders, body: bytes('12345')))
          .statusCode,
      200,
    );
    expect(
      (await http.put(Uri.parse('$bBase/parties/p2'),
              headers: adminHeaders, body: bytes('12345')))
          .statusCode,
      200,
    );
    // Third party exceeds maxParties=2.
    expect(
      (await http.put(Uri.parse('$bBase/parties/p3'),
              headers: adminHeaders, body: bytes('12345')))
          .statusCode,
      507,
    );
    // Max ballots per party enforced.
    expect(
      (await http.put(Uri.parse('$bBase/parties/p1/ballots/b1'),
              headers: voter1Headers, body: bytes('123')))
          .statusCode,
      200,
    );
    expect(
      (await http.put(Uri.parse('$bBase/parties/p1/ballots/b2'),
              headers: voter2Headers, body: bytes('123')))
          .statusCode,
      200,
    );
    expect(
      (await http.put(Uri.parse('$bBase/parties/p1/ballots/b3'),
              headers: const {ballotTokenHeader: 'v3-tok'}, body: bytes('123')))
          .statusCode,
      507,
    );

    // Advance past TTL: expired parties are evicted and quota frees up.
    now = now.add(const Duration(hours: 25));
    expect((await http.get(Uri.parse('$bBase/parties/p1'))).statusCode, 404);
    expect(bounded.partyCount, 0);
    expect(bounded.totalBytes, 0);
    expect(
      (await http.put(Uri.parse('$bBase/parties/p3'),
              headers: adminHeaders, body: bytes('12345')))
          .statusCode,
      200,
    );
  });

  test('FileBlobStore persists parties, ballots, and tokens across restarts',
      () async {
    final tmpDir = await Directory.systemTemp.createTemp('reckon_relay_test_');
    addTearDown(() => tmpDir.delete(recursive: true));
    final file = File('${tmpDir.path}/store.json');

    final store1 = await FileBlobStore.open(file);
    expect(
      await store1.putParty('p1', bytes('PARTY'), adminToken: 'admin-1'),
      BlobStoreStatus.ok,
    );
    expect(
      await store1.putBallot('p1', 'b1', bytes('BALLOT'),
          ballotToken: 'voter-1'),
      BlobStoreStatus.ok,
    );

    // Reopen from disk in a new store instance.
    final store2 = await FileBlobStore.open(file);
    final loaded = await store2.getParty('p1');
    expect(loaded, isNotNull);
    expect(utf8.decode(loaded!.party), 'PARTY');
    expect(utf8.decode(loaded.ballots['b1']!), 'BALLOT');
    // Auth tokens survived persistence too.
    expect(
      await store2.putBallot('p1', 'b1', bytes('EVIL'), ballotToken: 'voter-2'),
      BlobStoreStatus.forbidden,
    );
    expect(
      await store2.close('p1', adminToken: 'wrong'),
      BlobStoreStatus.forbidden,
    );
    expect(
      await store2.close('p1', adminToken: 'admin-1'),
      BlobStoreStatus.ok,
    );
  });

  test('GET /v/{id} serves the web ballot page as HTML with AAD and token',
      () async {
    final r = await http.get(Uri.parse('$base/v/any-party-id'));
    expect(r.statusCode, 200);
    expect(r.headers['content-type'], contains('text/html'));
    expect(r.body, contains('<title>ReckonParty'));
    expect(r.body, contains('AES-GCM'));
    expect(r.body, contains('additionalData'));
    expect(r.body, contains('x-reckon-ballot-token'));
    expect(r.body, contains('/parties/'));
  });
}
