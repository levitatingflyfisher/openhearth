@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:peckish/core/storage/app_database.dart';
import 'package:peckish/features/food/data/custom_food_repository.dart';
import 'package:peckish/features/food/domain/custom_food.dart';
import 'package:peckish/features/food/domain/macro_set.dart';
import 'package:peckish/features/groceries/data/grocery_repository.dart';
import 'package:peckish/features/sync/data/lan_sync_client.dart';
import 'package:peckish/features/sync/data/lan_sync_server.dart';
import 'package:peckish/features/sync/data/sync_clock.dart';
import 'package:peckish/features/sync/data/sync_codec.dart';
import 'package:peckish/features/sync/data/sync_engine.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart'
    show CryptoException;

// The whole stack, over a real loopback socket: a server bound to an ephemeral
// loopback port, a client doing the pull-then-push dance, two real databases
// converging through encrypted frames. Plus the security refusals: a wrong
// secret opens nothing, a replayed import challenge mutates nothing, an export
// request without a valid client challenge is rejected, and a replayed export
// response frame bound to a prior nonce fails AEAD verification.
void main() {
  setUpAll(() => HttpOverrides.global = null);

  late AppDatabase serverDb;
  late AppDatabase clientDb;
  late LanSyncServer server;

  const householdSecret = 'a-household-secret-longer-than-16';

  setUp(() async {
    serverDb = AppDatabase(NativeDatabase.memory());
    clientDb = AppDatabase(NativeDatabase.memory());
    server = LanSyncServer(
      engine: SyncEngine(serverDb),
      clock: SyncClock.of(serverDb),
      secret: () async => householdSecret,
      port: 0,
    );
    await server.start();
  });

  tearDown(() async {
    await server.stop();
    await serverDb.close();
    await clientDb.close();
  });

  CustomFood food(String id, String name) => CustomFood(
        id: id,
        name: name,
        servingLabel: '1 serving',
        perServing: const MacroSet(kcal: 100),
        createdAt: DateTime(2026),
      );

  test('two devices converge over the real encrypted wire', () async {
    await CustomFoodRepository(serverDb).create(food('cf-s', 'On the phone'));
    await CustomFoodRepository(clientDb).create(food('cf-c', 'On the tablet'));
    await GroceryRepository(clientDb).addManual('Milk');

    final client = LanSyncClient(
      engine: SyncEngine(clientDb),
      secret: () async => householdSecret,
    );
    final result = await client.syncWith('127.0.0.1', server.port);
    expect(result.pulled, greaterThan(0));
    expect(result.pushed, greaterThan(0));

    final onServer =
        (await CustomFoodRepository(serverDb).getAll()).map((f) => f.name);
    final onClient =
        (await CustomFoodRepository(clientDb).getAll()).map((f) => f.name);
    expect(onServer, containsAll(['On the phone', 'On the tablet']));
    expect(onClient, containsAll(['On the phone', 'On the tablet']));
    expect((await GroceryRepository(serverDb).getAll()).map((g) => g.name),
        contains('Milk'));
  });

  test('the wrong secret opens nothing: unpaired devices cannot sync',
      () async {
    await CustomFoodRepository(serverDb).create(food('cf-s', 'Secret soup'));
    final stranger = LanSyncClient(
      engine: SyncEngine(clientDb),
      secret: () async => 'a-different-secret-entirely!',
    );
    await expectLater(stranger.syncWith('127.0.0.1', server.port),
        throwsA(isA<CryptoException>()));
    expect(await CustomFoodRepository(clientDb).getAll(), isEmpty);
  });

  test('a replayed import challenge is refused before it can mutate anything',
      () async {
    final client = LanSyncClient(
      engine: SyncEngine(clientDb),
      secret: () async => householdSecret,
    );
    final status = await client.getStatus('127.0.0.1', server.port);
    final changeset = await SyncEngine(clientDb).buildChangeset();

    final first = await client.pushChangeset(
        '127.0.0.1', server.port, changeset,
        challenge: status.challenge!);
    expect(first.error, isNull);

    // Same challenge again: 401, no merge.
    final replay = await client.pushChangeset(
        '127.0.0.1', server.port, changeset,
        challenge: status.challenge!);
    expect(replay.error, isNotNull);
  });

  test(
      'PK-4: GET /sync/export without a valid 16-byte challenge is refused '
      'with 400 and does not advance the server clock', () async {
    await CustomFoodRepository(serverDb).create(food('cf-s', 'Soup'));
    final hlcBefore = await SyncClock.of(serverDb).currentHlc();

    final httpClient = http.Client();
    addTearDown(httpClient.close);

    final missing = await httpClient
        .get(Uri.parse('http://127.0.0.1:${server.port}/sync/export'));
    expect(missing.statusCode, 400);

    final shortChallenge = await httpClient.get(
      Uri.parse('http://127.0.0.1:${server.port}/sync/export'),
      headers: {kChallengeHeader: base64.encode(Uint8List(8))},
    );
    expect(shortChallenge.statusCode, 400);

    final invalidBase64 = await httpClient.get(
      Uri.parse('http://127.0.0.1:${server.port}/sync/export'),
      headers: {kChallengeHeader: '!!!not-base64!!!'},
    );
    expect(invalidBase64.statusCode, 400);

    expect(await SyncClock.of(serverDb).currentHlc(), hlcBefore,
        reason: 'rejected export requests must not advance server HLC');
  });

  test('PK-4: GET /sync/status does not advance the server HLC', () async {
    await CustomFoodRepository(serverDb).create(food('cf-s', 'Soup'));
    final hlcBefore = await SyncClock.of(serverDb).currentHlc();

    final client = LanSyncClient(
      engine: SyncEngine(clientDb),
      secret: () async => householdSecret,
    );
    final status = await client.getStatus('127.0.0.1', server.port);
    expect(status.proto, SyncCodec.protocolVersion);
    expect(status.supportsEncryptedSync, isTrue);
    expect(await SyncClock.of(serverDb).currentHlc(), hlcBefore);
  });

  test(
      'PK-4: a captured GET /sync/export response cannot be replayed against a '
      'fresh client challenge', () async {
    await CustomFoodRepository(serverDb).create(food('cf-s', 'Captured soup'));

    // Capture a legitimate encrypted export response bound to nonceA.
    final nonceA = Uint8List.fromList(List.filled(16, 0xAA));
    final realHttp = http.Client();
    addTearDown(realHttp.close);
    final capturedRes = await realHttp.get(
      Uri.parse('http://127.0.0.1:${server.port}/sync/export'),
      headers: {kChallengeHeader: base64.encode(nonceA)},
    );
    expect(capturedRes.statusCode, 200);
    final capturedBytes = capturedRes.bodyBytes;

    // A MITM replays capturedBytes when the client pulls with a fresh nonceB.
    final replayHttp = MockClient((request) async {
      expect(request.url.path, '/sync/export');
      expect(request.headers[kChallengeHeader], isNotNull);
      expect(request.headers[kChallengeHeader], isNot(base64.encode(nonceA)));
      return http.Response.bytes(capturedBytes, 200);
    });

    final victimClient = LanSyncClient(
      engine: SyncEngine(clientDb),
      secret: () async => householdSecret,
      httpClient: replayHttp,
    );
    final nonceB = Uint8List.fromList(List.filled(16, 0xBB));
    await expectLater(
      victimClient.fetchExport('127.0.0.1', server.port, challenge: nonceB),
      throwsA(isA<CryptoException>()),
    );
    expect(await CustomFoodRepository(clientDb).getAll(), isEmpty,
        reason: 'replayed export frame must fail AEAD before touching the DB');
  });
}
