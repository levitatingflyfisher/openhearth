import 'package:crdt/crdt.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:still_life/services/database/database.dart';
import 'package:still_life/services/sync/crdt_manager.dart';

import '../../../test_setup.dart';

class _MockStorage extends Mock implements FlutterSecureStorage {}

void main() {
  ensureSqlite3();

  late _MockStorage storage;
  late AppDatabase db;
  late CrdtManager manager;

  setUp(() {
    storage = _MockStorage();
    db = AppDatabase.memory();
    manager = CrdtManager(storage, db: db);
  });

  tearDown(() => db.close());

  group('CrdtManager.getNodeId (SQLite sync_metadata)', () {
    test('generates and stores a UUID in SQLite without touching keystore', () async {
      final id = await manager.getNodeId();

      expect(id, isNotEmpty);
      expect(id.length, 36);
      expect(await db.getSyncMetadata('sync_node_id'), id);
      verifyNever(() => storage.read(key: any(named: 'key')));
      verifyNever(() => storage.write(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ));
    });

    test('returns cached nodeId on subsequent calls', () async {
      final id1 = await manager.getNodeId();
      final id2 = await manager.getNodeId();
      expect(id1, id2);
    });

    test('restores nodeId from SQLite sync_metadata', () async {
      const storedId = 'test-node-uuid-1234';
      await db.setSyncMetadata('sync_node_id', storedId);

      final fresh = CrdtManager(storage, db: db);
      final id = await fresh.getNodeId();
      expect(id, storedId);
    });
  });

  group('CrdtManager.nextHlc (SQLite sync_metadata + DB floor)', () {
    test('returns monotonically increasing HLC strings persisted to SQLite', () async {
      final hlc1 = await manager.nextHlc();
      final hlc2 = await manager.nextHlc();

      expect(hlc1.toString(), isNotEmpty);
      expect(hlc2.toString(), isNotEmpty);
      expect(hlc2.compareTo(hlc1), greaterThan(0));
      expect(await db.getSyncMetadata('sync_hlc'), hlc2.toString());
      verifyNever(() => storage.write(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ));
    });

    test('initializes HLC floor from max stored row HLC on open (no regression)', () async {
      final futureTime = DateTime.now().toUtc().add(const Duration(minutes: 5));
      final existingStamp = Hlc(futureTime, 7, 'older-node').toString();
      await db.into(db.categories).insert(
        CategoriesCompanion.insert(
          id: 'c1',
          name: 'Tools',
          createdAt: DateTime(2026),
          modifiedAt: DateTime(2026),
          hlc: Value(existingStamp),
        ),
      );

      // Even with empty sync_metadata, nextHlc must exceed every stored row HLC.
      final fresh = CrdtManager(storage, db: db);
      final next = await fresh.nextHlc();
      expect(next.toString().compareTo(existingStamp), greaterThan(0));
    });

    test('a corrupt stored clock recovers cleanly from row floor', () async {
      await db.setSyncMetadata('sync_node_id', 'node-abc');
      await db.setSyncMetadata('sync_hlc', 'not-an-hlc');

      final fresh = CrdtManager(storage, db: db);
      await expectLater(fresh.nextHlc(), completes);
    });
  });

  group('CrdtManager.mergeHlc', () {
    test('returns current HLC when remote string is empty', () async {
      await manager.nextHlc();
      final result = await manager.mergeHlc('');
      expect(result.toString(), isNotEmpty);
    });

    test('handles invalid remote HLC gracefully', () async {
      await manager.nextHlc();
      await expectLater(manager.mergeHlc('not-a-valid-hlc'), completes);
    });
  });

  group('CrdtManager.setSyncSecret (FlutterSecureStorage)', () {
    test('rejects secrets shorter than 16 characters', () async {
      when(
        () => storage.write(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenAnswer((_) async {});

      await expectLater(
        manager.setSyncSecret('too-short'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        manager.setSyncSecret(''),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        manager.setSyncSecret('a' * 15),
        throwsA(isA<ArgumentError>()),
      );
      verifyNever(
        () => storage.write(
          key: 'sync_secret',
          value: any(named: 'value'),
        ),
      );
    });

    test('accepts secrets of exactly 16 characters', () async {
      when(
        () => storage.write(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenAnswer((_) async {});

      final ok = 'a' * 16;
      await manager.setSyncSecret(ok);
      verify(() => storage.write(key: 'sync_secret', value: ok)).called(1);
    });

    test('accepts longer secrets and persists them', () async {
      when(
        () => storage.write(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenAnswer((_) async {});

      const secret = 'correct-horse-battery-staple-a-very-long-secret';
      await manager.setSyncSecret(secret);
      verify(() => storage.write(key: 'sync_secret', value: secret)).called(1);
    });
  });

  group('CrdtManager under concurrent callers', () {
    test('never hands out the same HLC twice', () async {
      final stamps = await Future.wait([
        for (var i = 0; i < 20; i++) manager.nextHlc(),
      ]);

      final rendered = stamps.map((h) => h.toString()).toList();
      expect(
        rendered.toSet().length,
        rendered.length,
        reason:
            'duplicate stamps make merge order arbitrary: '
            '${rendered.length - rendered.toSet().length} collision(s)',
      );
    });

    test('concurrent stamps are strictly increasing', () async {
      final stamps = await Future.wait([
        for (var i = 0; i < 20; i++) manager.nextHlc(),
      ]);

      final rendered = stamps.map((h) => h.toString()).toList();
      final sorted = [...rendered]..sort();
      expect(rendered, sorted);
    });

    test('concurrent first calls agree on one node identity', () async {
      final ids = await Future.wait([
        for (var i = 0; i < 8; i++) manager.getNodeId(),
      ]);
      expect(ids.toSet().length, 1);
    });

    test('pairing with a new secret replaces the one already read', () async {
      when(() => storage.read(key: any(named: 'key')))
          .thenAnswer((_) async => 'original-secret-value');
      when(() => storage.write(
        key: any(named: 'key'),
        value: any(named: 'value'),
      )).thenAnswer((_) async {});

      expect(await manager.getSyncSecret(), 'original-secret-value');
      await manager.setSyncSecret('a-brand-new-shared-secret');
      expect(await manager.getSyncSecret(), 'a-brand-new-shared-secret');
    });
  });
}
