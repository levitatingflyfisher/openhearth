import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hatch/core/engine/engine_service.dart';
import 'package:hatch/core/storage/app_database.dart';
import 'package:mastery_core/mastery_core.dart';

void main() {
  late AppDatabase db;
  late int profileId;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    profileId = await db
        .into(db.profiles)
        .insert(
          ProfilesCompanion.insert(glyphSeed: 7, createdAt: DateTime(2026, 8)),
        );
  });

  tearDown(() => db.close());

  AnswerEvent probeEvent(RoundEventSpec spec, DateTime at) => AnswerEvent(
    fact: spec.fact,
    direction: spec.direction,
    kind: spec.kind,
    rung: spec.rung,
    correct: true,
    latencyMs: 900,
    production: true,
    at: at,
  );

  test('load with no snapshot creates a fresh engine that assembles', () async {
    final service = EngineService(db, profileId);
    await service.load();
    final round = service.assembleRound(RoundIntent.piecing);
    expect(round.events, isNotEmpty);
  });

  test(
    'a snapshot that cannot be read is quarantined in quarantined_snapshots '
    'and replaced cleanly',
    () async {
      const bad = '{"version": 1, "pack": "truncated';
      await db
          .into(db.engineSnapshots)
          .insert(
            EngineSnapshotsCompanion.insert(
              profileId: Value(profileId),
              json: bad,
              updatedAt: DateTime(2026, 8),
            ),
          );
      final at = DateTime(2026, 11, 10, 9);
      await withClock(Clock.fixed(at), () async {
        final service = EngineService(db, profileId);
        await service.load();
        final round = service.assembleRound(RoundIntent.piecing);
        expect(round.events, isNotEmpty);
        await service.record(probeEvent(round.events.first, at));
      });

      final quarantined = await db.select(db.quarantinedSnapshots).get();
      expect(quarantined, hasLength(1));
      expect(quarantined.single.profileId, profileId);
      expect(quarantined.single.kind, 'engine');
      expect(quarantined.single.payload, bad);
      expect(quarantined.single.quarantinedAt, at);
      expect(await db.select(db.settings).get(), isEmpty);

      final snap = await db.select(db.engineSnapshots).getSingle();
      expect(snap.json, isNot(bad));
    },
  );

  test(
    'corrupt snapshot rebuilds mastery progress and vignette completions '
    'from the append-only ledger',
    () async {
      var now = DateTime(2026, 8, 7, 9);
      late Map<String, Object?> expectedSnapshot;

      await withClock(Clock(() => now), () async {
        final service = EngineService(db, profileId);
        await service.load();

        // Complete the due x2 vignette first, then record several answers
        // across distinct days to build real mastery state.
        final due = service.engine.nextVignette();
        expect(due, isNotNull);
        expect(due!.family, Family.x2);
        await service.completeVignette(due.family);

        for (var day = 0; day < 3; day++) {
          now = DateTime(2026, 8, 7 + day, 9);
          final round = service.assembleRound(RoundIntent.piecing);
          for (var i = 0; i < 4 && i < round.events.length; i++) {
            now = now.add(const Duration(seconds: 5));
            await service.record(probeEvent(round.events[i], now));
          }
        }

        expectedSnapshot = service.engine.snapshot();
        expect(service.engine.familyStatus(Family.x2), FamilyStatus.open);
        expect(service.engine.stats(now: now).startedCount, greaterThan(0));
        service.dispose();

        // Corrupt the cached snapshot while the ledger remains intact.
        await (db.update(
          db.engineSnapshots,
        )..where((t) => t.profileId.equals(profileId))).write(
          const EngineSnapshotsCompanion(json: Value('{"corrupt')),
        );

        final recovered = EngineService(db, profileId);
        await recovered.load();

        // Quarantine recorded the corrupt snapshot text.
        final quarantined = await db.select(db.quarantinedSnapshots).get();
        expect(quarantined, hasLength(1));
        expect(quarantined.single.payload, '{"corrupt');

        // Rebuilt engine matches prior mastery state and vignette completion.
        expect(recovered.engine.familyStatus(Family.x2), FamilyStatus.open);
        expect(
          recovered.engine.stats(now: now).startedCount,
          (expectedSnapshot['facts'] as Map<String, Object?>).values
              .where((v) => (v as Map<String, Object?>)['started'] == true)
              .length,
        );
        expect(
          recovered.engine.snapshot()['facts'],
          expectedSnapshot['facts'],
        );
        expect(
          recovered.engine.snapshot()['vignetteCompleted'],
          expectedSnapshot['vignetteCompleted'],
        );
        expect(
          recovered.engine.snapshot()['familyStatuses'],
          expectedSnapshot['familyStatuses'],
        );
        recovered.dispose();
      });
    },
  );

  test(
    'missing snapshot with populated ledger rebuilds state and refreshes cache',
    () async {
      final at = DateTime(2026, 8, 7, 9);
      await withClock(Clock.fixed(at), () async {
        final service = EngineService(db, profileId);
        await service.load();
        await service.completeVignette(Family.x2);
        final round = service.assembleRound(RoundIntent.piecing);
        await service.record(probeEvent(round.events.first, at));
        final expectedFacts = service.engine.snapshot()['facts'];
        service.dispose();

        // Delete cached snapshot only; ledger remains intact.
        await db.delete(db.engineSnapshots).go();

        final rebuilt = EngineService(db, profileId);
        await rebuilt.load();
        expect(rebuilt.engine.familyStatus(Family.x2), FamilyStatus.open);
        expect(rebuilt.engine.snapshot()['facts'], expectedFacts);
        expect(await db.select(db.engineSnapshots).get(), hasLength(1));
        rebuilt.dispose();
      });
    },
  );

  test('record persists the event row and the snapshot atomically', () async {
    final at = DateTime(2026, 8, 7, 9);
    final service = EngineService(db, profileId);
    await service.load();
    final round = service.assembleRound(RoundIntent.piecing);
    await service.record(probeEvent(round.events.first, at));

    final events = await db.select(db.answerEvents).get();
    expect(events, hasLength(1));
    expect(events.single.profileId, profileId);
    expect(events.single.production, isTrue);

    final snap = await db.select(db.engineSnapshots).getSingle();
    expect(snap.profileId, profileId);
    expect(snap.json, isNotEmpty);
  });

  test('a reloaded service resumes from the persisted snapshot', () async {
    final at = DateTime(2026, 8, 7, 9);
    await withClock(Clock.fixed(at), () async {
      final service = EngineService(db, profileId);
      await service.load();
      final round = service.assembleRound(RoundIntent.piecing);
      for (final spec in round.events.take(4)) {
        await service.record(probeEvent(spec, at));
      }
      final statsBefore = service.engine.stats(now: at);

      final resumed = EngineService(db, profileId);
      await resumed.load();
      final statsAfter = resumed.engine.stats(now: at);
      expect(statsAfter.toString(), statsBefore.toString());
    });
  });

  test('record notifies listeners so the album repaints live', () async {
    final service = EngineService(db, profileId);
    await service.load();
    var notified = 0;
    service.addListener(() => notified++);
    final round = service.assembleRound(RoundIntent.piecing);
    await service.record(probeEvent(round.events.first, DateTime(2026, 8, 7)));
    expect(notified, 1);
  });

  test(
    'completeVignette persists a vignette_completions ledger row and snapshot',
    () async {
      final at = DateTime(2026, 8, 7, 9);
      await withClock(Clock.fixed(at), () async {
        final service = EngineService(db, profileId);
        await service.load();
        final vignette = service.engine.nextVignette();
        expect(vignette, isNotNull);
        await service.completeVignette(vignette!.family);

        final completions = await db.select(db.vignetteCompletions).get();
        expect(completions, hasLength(1));
        expect(completions.single.profileId, profileId);
        expect(completions.single.family, vignette.family.name);
        expect(completions.single.afterAnswerEventId, 0);

        final snap = await db.select(db.engineSnapshots).getSingleOrNull();
        expect(snap, isNotNull);
      });
    },
  );

  test(
    'profiles do not share engines: separate snapshots per profile',
    () async {
      final other = await db
          .into(db.profiles)
          .insert(
            ProfilesCompanion.insert(
              glyphSeed: 9,
              createdAt: DateTime(2026, 8),
            ),
          );
      final a = EngineService(db, profileId);
      final b = EngineService(db, other);
      await a.load();
      await b.load();
      final round = a.assembleRound(RoundIntent.piecing);
      await a.record(probeEvent(round.events.first, DateTime(2026, 8, 7)));

      final snaps = await db.select(db.engineSnapshots).get();
      expect(snaps.map((s) => s.profileId), [profileId]);
    },
  );

  test(
    'a retired engine refuses to record, writes nothing, and leaves in-memory '
    'engine unmutated',
    () async {
      final at = DateTime(2026, 8, 7, 9);
      await withClock(Clock.fixed(at), () async {
        final service = EngineService(db, profileId);
        await service.load();
        final round = service.assembleRound(RoundIntent.piecing);
        await service.record(probeEvent(round.events.first, at));
        final snapshotBefore = jsonEncode(service.engine.snapshot());
        final storedBefore = await db.select(db.engineSnapshots).getSingle();
        final ledgerBefore = await db.select(db.answerEvents).get();

        service.dispose();

        await expectLater(
          service.record(probeEvent(round.events[1], at)),
          throwsStateError,
        );
        final vignette = service.engine.nextVignette();
        if (vignette != null) {
          await expectLater(
            service.completeVignette(vignette.family),
            throwsStateError,
          );
        }
        expect(jsonEncode(service.engine.snapshot()), snapshotBefore);
        final storedAfter = await db.select(db.engineSnapshots).getSingle();
        expect(storedAfter.json, storedBefore.json);
        expect(await db.select(db.answerEvents).get(), ledgerBefore);
      });
    },
  );

  test(
    'an answer still being saved when the engine is retired is rolled back '
    'whole without mutating in-memory state',
    () async {
      final at = DateTime(2026, 8, 7, 9);
      await withClock(Clock.fixed(at), () async {
        final service = EngineService(db, profileId);
        await service.load();
        final before = jsonEncode(service.engine.snapshot());
        final round = service.assembleRound(RoundIntent.piecing);

        final saving = service.record(probeEvent(round.events.first, at));
        service.dispose();

        await expectLater(saving, throwsStateError);
        expect(jsonEncode(service.engine.snapshot()), before);
        expect(await db.select(db.engineSnapshots).get(), isEmpty);
        expect(await db.select(db.answerEvents).get(), isEmpty);
      });
    },
  );

  test(
    'a failed SQLite write never leaves a mutated in-memory MasteryEngine',
    () async {
      final at = DateTime(2026, 8, 7, 9);
      await withClock(Clock.fixed(at), () async {
        final service = EngineService(db, profileId);
        await service.load();
        final beforeRecord = jsonEncode(service.engine.snapshot());
        final round = service.assembleRound(RoundIntent.piecing);

        // Delete the profile row behind the service so the FK constraint
        // aborts the SQLite transaction.
        await (db.delete(
          db.profiles,
        )..where((t) => t.id.equals(profileId))).go();

        await expectLater(
          service.record(probeEvent(round.events.first, at)),
          throwsA(anything),
        );
        expect(jsonEncode(service.engine.snapshot()), beforeRecord);
        expect(await db.select(db.answerEvents).get(), isEmpty);
        expect(await db.select(db.engineSnapshots).get(), isEmpty);

        await expectLater(
          service.completeVignette(Family.x2),
          throwsA(anything),
        );
        expect(jsonEncode(service.engine.snapshot()), beforeRecord);
        expect(await db.select(db.vignetteCompletions).get(), isEmpty);
        service.dispose();
      });
    },
  );
}
