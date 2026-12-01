// W3-data: sync_service — RefreshFeed (§3.4 step 5) over the FakeRelay with
// real crypto end-to-end: bulletin fold by seq BEFORE presence decode,
// signed mailbox drain, rotation adoption before the next poll, snapshots
// that cannot exist without fetchedAt, widget mirroring, the wiped-store
// self-heal, and escrow fulfillment by the successor admin.
import 'dart:async';
import 'dart:typed_data';

import 'package:test/test.dart';

import 'package:porch_app/data/env.dart';
import 'package:porch_app/data/group_repo.dart';
import 'package:porch_app/data/presence_repo.dart';
import 'package:porch_app/data/relay_api.dart';
import 'package:porch_app/data/sync_service.dart';
import 'package:porch_app/domain/domain.dart';

import 'support/harness.dart';

void main() {
  late TestWorld world;
  late TestDevice alice;
  late TestDevice bob;
  late String uuid;

  /// Onboards [d] into Alice's group through the REAL invite handshake.
  Future<void> join(TestDevice d) async {
    final handle = await alice.invites.mint(uuid);
    final joined = await d.invites.redeem(handle.code);
    await alice.invites.fulfillPending(uuid);
    expect(await d.invites.completeJoin(joined), isNotNull);
  }

  setUp(() async {
    world = await TestWorld.create();
    alice = await TestDevice.onboard(world, name: 'Alice', seed: 1);
    bob = await TestDevice.onboard(world, name: 'Bob', seed: 2);
    uuid = (await alice.groups.createGroup('My Porch')).groupUuid;
    await join(bob);
  });

  test('two devices see each other; fetchedAt is stamped on every snapshot',
      () async {
    await alice.presence.publishAvailable(
        groupUuids: [uuid], tag: '🚶', expiresAt: world.clock.nowSec + 3600);
    await bob.presence.publishAvailable(
        groupUuids: [uuid], tag: '💻', expiresAt: world.clock.nowSec + 1800);

    world.advance(25);
    await bob.sync.refreshFeed();
    final bobSnap = (await bob.state()).presence[uuid]!;
    expect(bobSnap.fetchedAt, world.clock.nowSec);
    final aliceEntry = bobSnap.entries.singleWhere(
        (e) => bytesEqual(e.memberSignPk, alice.identity.sign.publicKey));
    expect(aliceEntry.tag, '🚶');

    await alice.sync.refreshFeed();
    final aliceSnap = (await alice.state()).presence[uuid]!;
    final bobEntry = aliceSnap.entries.singleWhere(
        (e) => bytesEqual(e.memberSignPk, bob.identity.sign.publicKey));
    expect(bobEntry.tag, '💻');
    expect(bobEntry.expiresAt, world.clock.nowSec - 25 + 1800);
  });

  test('ORDERING: roster ops fold before presence decode — a member who '
      'joined and published is visible in ONE refresh', () async {
    final carol = await TestDevice.onboard(world, name: 'Carol', seed: 3);
    await join(carol);
    await carol.presence.publishAvailable(
        groupUuids: [uuid], tag: '📖', expiresAt: world.clock.nowSec + 900);

    // Bob has never heard of Carol; one refresh must fold the JOIN (bulletin)
    // and THEN decode presence, or Carol's event would be dropped as foreign.
    world.relay.callLog.clear();
    await bob.sync.refreshFeed();
    final snap = (await bob.state()).presence[uuid]!;
    final carolEntry = snap.entries.singleWhere(
        (e) => bytesEqual(e.memberSignPk, carol.identity.sign.publicKey));
    expect(carolEntry.tag, '📖');

    final bulletinIdx = world.relay.callLog.indexOf('bulletinGet');
    final presenceIdx = world.relay.callLog.indexOf('presenceGet');
    expect(bulletinIdx, isNot(-1));
    expect(presenceIdx, greaterThan(bulletinIdx),
        reason: 'bulletin fold strictly precedes presence decode');
  });

  test('offline refresh keeps the LAST snapshot and its honest fetchedAt',
      () async {
    await alice.presence.publishAvailable(
        groupUuids: [uuid], expiresAt: world.clock.nowSec + 3600);
    await bob.sync.refreshFeed();
    final before = (await bob.state()).presence[uuid]!;

    world.advance(1200);
    world.relay.offline = true;
    await bob.sync.refreshFeed(); // must not throw, must not lie
    final after = (await bob.state()).presence[uuid]!;
    expect(after.fetchedAt, before.fetchedAt,
        reason: 'no fetch happened, so fetchedAt must not move');
    expect(after.isStaleAt(world.clock.nowSec), isTrue,
        reason: '20 min old → the staleness line must render');
  });

  group('rotation via sync', () {
    late TestDevice carol;

    setUp(() async {
      carol = await TestDevice.onboard(world, name: 'Carol', seed: 3);
      await join(carol);
      await bob.sync.refreshFeed(); // bob folds carol's JOIN
    });

    test('LEAVE: admin rotates on fold; the other member adopts via mailbox; '
        'everyone converges; departed member is locked out', () async {
      final oldChannel = deriveChannelId(world.sodium,
          (await alice.state()).groupByUuid(uuid)!.keyring().current.gk);

      await bob.groups.leaveGroup(uuid); // silent LEAVE + local wipe

      await alice.sync.refreshFeed(); // folds LEAVE → alice is rotator
      final aliceGroup = (await alice.state()).groupByUuid(uuid)!;
      expect(aliceGroup.epoch, 2);
      expect(aliceGroup.roster.isMember(bob.identity.sign.publicKey), isFalse);

      await carol.sync.refreshFeed(); // folds LEAVE + adopts via mailbox
      final carolGroup = (await carol.state()).groupByUuid(uuid)!;
      expect(carolGroup.epoch, 2);
      expect(
        deriveChannelId(world.sodium, carolGroup.keyring().current.gk),
        deriveChannelId(world.sodium, aliceGroup.keyring().current.gk),
      );

      // New channel differs from old — bob lost key AND address.
      final newChannel =
          deriveChannelId(world.sodium, aliceGroup.keyring().current.gk);
      expect(newChannel, isNot(oldChannel));

      // Presence now flows on the NEW channel and still round-trips.
      await alice.presence.publishAvailable(
          groupUuids: [uuid], tag: '🧹', expiresAt: world.clock.nowSec + 600);
      expect(world.relay.hasLivePresence(newChannel), isTrue);
      await carol.sync.refreshFeed();
      final snap = (await carol.state()).presence[uuid]!;
      expect(
          snap.entries.any(
              (e) => bytesEqual(e.memberSignPk, alice.identity.sign.publicKey)),
          isTrue);

      // Idempotence: refreshing again never re-rotates.
      await alice.sync.refreshFeed();
      expect((await alice.state()).groupByUuid(uuid)!.epoch, 2);

      // Silence is structural: nothing notification-shaped exists to assert
      // on; the only artifacts of the leave are the roster and the epoch.
    });

    test('REMOVE: admin rotates immediately; peers adopt on refresh',
        () async {
      await alice.groups
          .removeMember(uuid, memberPk: bob.identity.sign.publicKey);
      expect((await alice.state()).groupByUuid(uuid)!.epoch, 2);

      await carol.sync.refreshFeed();
      final carolGroup = (await carol.state()).groupByUuid(uuid)!;
      expect(carolGroup.epoch, 2);
      expect(carolGroup.roster.isMember(bob.identity.sign.publicKey), isFalse);
    });

    test('grace window: a straggler still on the old epoch is rendered',
        () async {
      await bob.groups.leaveGroup(uuid);
      await alice.sync.refreshFeed(); // alice rotates to epoch 2

      // Carol hasn't refreshed — she publishes under epoch 1 on the OLD
      // channel. Alice must still see her (decrypt-last-2, poll old channel).
      await carol.presence.publishAvailable(
          groupUuids: [uuid], tag: '🚗', expiresAt: world.clock.nowSec + 900);
      await alice.sync.refreshFeed();
      final snap = (await alice.state()).presence[uuid]!;
      final carolEntry = snap.entries.singleWhere(
          (e) => bytesEqual(e.memberSignPk, carol.identity.sign.publicKey));
      expect(carolEntry.tag, '🚗');
    });

    test('WIPED-STORE SELF-HEAL: a straggler who lost the rotation regains '
        'the epoch via REKEY_REQUEST → re-grant', () async {
      await bob.groups.leaveGroup(uuid);
      await alice.sync.refreshFeed(); // rotation posted: mailbox + dup

      world.relay.wipeAll(); // total relay loss: carol's bundle is GONE

      await carol.sync.refreshFeed();
      expect((await carol.state()).groupByUuid(uuid)!.epoch, 1,
          reason: 'stuck on the old epoch — nothing arrived');

      await carol.sync.requestSelfHeal(uuid); // REKEY on the old channel
      await alice.sync.refreshFeed(); // sees request on grace channel, re-grants
      await carol.sync.refreshFeed(); // drains the re-grant, adopts

      final carolGroup = (await carol.state()).groupByUuid(uuid)!;
      expect(carolGroup.epoch, 2);
      expect(
        deriveChannelId(world.sodium, carolGroup.keyring().current.gk),
        deriveChannelId(
            world.sodium,
            (await alice.state()).groupByUuid(uuid)!.keyring().current.gk),
      );
    });

    test('ESCROW: the successor admin fulfills an orphaned invite', () async {
      final dave = await TestDevice.onboard(world, name: 'Dave', seed: 4);
      final handle = await alice.invites.mint(uuid);
      final joined = await dave.invites.redeem(handle.code);

      await alice.groups.leaveGroup(uuid); // inviter AND admin walks away

      // Bob folds the LEAVE; he is the oldest remaining member → admin and
      // rotator. His sync also ingests the pinned escrow.
      await bob.sync.refreshFeed();
      final bobGroup = (await bob.state()).groupByUuid(uuid)!;
      expect(bobGroup.roster.isAdminPk(bob.identity.sign.publicKey), isTrue);
      expect(bobGroup.epoch, 2);
      expect(bobGroup.pendingInvites.any((i) => i.inviteId == handle.inviteId),
          isTrue, reason: 'escrow ingested as a fulfillable invite');

      // Bob fulfills what Alice minted.
      expect(await bob.invites.fulfillPending(uuid), 1);
      final daveGroup = (await dave.invites.completeJoin(joined))!;
      expect(daveGroup.epoch, 2, reason: 'granted the CURRENT epoch');
      expect(
        deriveChannelId(world.sodium, daveGroup.keyring().current.gk),
        deriveChannelId(world.sodium,
            (await bob.state()).groupByUuid(uuid)!.keyring().current.gk),
      );
    });
  });

  test('widget mirror: refresh writes the §5.3 snapshot (friends only)',
      () async {
    await alice.presence.publishAvailable(
        groupUuids: [uuid], tag: '🚶', expiresAt: world.clock.nowSec + 3600);
    await bob.presence.publishAvailable(
        groupUuids: [uuid], tag: '💻', expiresAt: world.clock.nowSec + 600);

    await bob.sync.refreshFeed();
    final written = bob.widgetMirror.writes.last;
    expect(written.availableCount, 1, reason: 'Alice only — self excluded');
    expect(written.top3.single.name, 'Alice');
    expect(written.top3.single.tag, '🚶');
    expect(written.fetchedAt, world.clock.nowSec);
  });

  group('PR-2 persisted self-heal and mailbox-only admin departure', () {
    late TestDevice carol;

    setUp(() async {
      carol = await TestDevice.onboard(world, name: 'Carol', seed: 3);
      await join(carol);
      await bob.sync.refreshFeed();
    });

    test('selfHealPending survives app restart (fresh SyncService) and '
        'answeredRekeys prevents duplicate re-grants after restart', () async {
      await bob.groups.leaveGroup(uuid);
      await alice.sync.refreshFeed(); // rotates to epoch 2

      world.relay.wipeAll(); // Carol loses rotation bundle
      await carol.sync.requestSelfHeal(uuid);
      expect((await carol.state()).groupByUuid(uuid)!.selfHealPending, isTrue);

      // Simulate app restart on both Alice and Carol with brand-new SyncService
      // instances backed by the same persisted StateStore.
      final aliceRestarted = SyncService(alice.env);
      final carolRestarted = SyncService(carol.env);

      await aliceRestarted.refreshFeed();
      expect(world.relay.mailboxDepth(carol.identity.mailboxId), 1);

      // Another restart + refresh on Alice must not answer the same request twice.
      final aliceRestartedAgain = SyncService(alice.env);
      await aliceRestartedAgain.refreshFeed();
      expect(world.relay.mailboxDepth(carol.identity.mailboxId), 1,
          reason: 'answeredRekeys persisted across restart');

      await carolRestarted.refreshFeed();
      final carolGroup = (await carol.state()).groupByUuid(uuid)!;
      expect(carolGroup.epoch, 2);
      expect(carolGroup.selfHealPending, isFalse);
    });

    test('mailbox-only admin-departure rotation validates without seeing '
        'admin LEAVE on bulletin', () async {
      // Alice (admin) leaves; Bob (oldest remaining) folds LEAVE and rotates
      // to epoch 2, delivering Carol's rotation bundle to Carol's mailbox.
      await alice.groups.leaveGroup(uuid);
      await bob.sync.refreshFeed();
      expect((await bob.state()).groupByUuid(uuid)!.epoch, 2);

      // Overflow epoch 1's bulletin ring of 8 with unrelated entries so Alice's
      // LEAVE and Bob's ROTATION dup are evicted before Carol refreshes.
      final oldGk =
          (await carol.state()).groupByUuid(uuid)!.keyring().current.gk;
      final oldChannel = deriveChannelId(world.sodium, oldGk);
      for (var i = 0; i < 10; i++) {
        await world.relay.bulletinPost(
            channelId: oldChannel, blob: Uint8List.fromList([i]));
      }

      // Carol still thinks Alice is admin locally, and receives Bob's bundle
      // ONLY via mailbox.
      await carol.sync.refreshFeed();
      final carolGroup = (await carol.state()).groupByUuid(uuid)!;
      expect(carolGroup.epoch, 2,
          reason: 'mailbox-only admin-departure rotation must be adopted');
      expect(carolGroup.roster.isAdminPk(bob.identity.sign.publicKey), isTrue);
      expect(carolGroup.roster.isMember(alice.identity.sign.publicKey), isFalse);
    });
  });

  group('PR-1 concurrent refresh and local mutations', () {
    test('local tapAvailable, createGroup, and updateProfile during an '
        'in-flight refresh are never lost', () async {
      final bulletinEntered = Completer<void>();
      final bulletinRelease = Completer<void>();
      final presenceEntered = Completer<void>();
      final presenceRelease = Completer<void>();

      final gatedRelay = _GatedRelay(
        world.relay,
        onBulletinGet: () async {
          if (!bulletinEntered.isCompleted) bulletinEntered.complete();
          await bulletinRelease.future;
        },
        onPresenceGet: () async {
          if (!presenceEntered.isCompleted) presenceEntered.complete();
          await presenceRelease.future;
        },
      );
      final gatedEnv = PorchEnv(
        sodium: world.sodium,
        relay: gatedRelay,
        stateStore: alice.store,
        identity: alice.identity,
        now: () => world.clock.nowSec,
        rotationJitter: () => 0,
      );
      final gatedSync = SyncService(gatedEnv);
      final gatedGroups = GroupRepo(alice.env);
      final gatedPresence = PresenceRepo(alice.env);

      // Start refreshFeed; it pauses mid-bulletinGet.
      final refreshFuture = gatedSync.refreshFeed();
      await bulletinEntered.future;

      // While refresh is paused on bulletinGet, create a group and update profile.
      final created = await gatedGroups.createGroup('Hiking');
      await gatedGroups.updateProfile(displayName: 'Alice New');

      bulletinRelease.complete();
      await presenceEntered.future;

      // While refresh is paused on presenceGet, tap Available concurrently.
      world.advance(5);
      final expiresAt = world.clock.nowSec + 3600;
      await gatedPresence.publishAvailable(
          groupUuids: [uuid], tag: '☕', expiresAt: expiresAt);

      presenceRelease.complete();
      await refreshFuture;

      final finalState = await alice.state();
      expect(finalState.groupByUuid(created.groupUuid), isNotNull,
          reason: 'group created mid-refresh must survive');
      expect(finalState.profile.displayName, 'Alice New',
          reason: 'profile update mid-refresh must survive');
      final myEntry = finalState.presence[uuid]!.entries.singleWhere(
          (e) => bytesEqual(e.memberSignPk, alice.identity.sign.publicKey));
      expect(myEntry.tag, '☕',
          reason: 'presence flip mid-presenceGet must not be clobbered');
      expect(myEntry.expiresAt, expiresAt);
    });

    test('local publishOff during an in-flight presenceGet is not overwritten '
        'by stale relay presence', () async {
      await alice.presence.publishAvailable(
          groupUuids: [uuid], tag: '🚶', expiresAt: world.clock.nowSec + 3600);

      final presenceEntered = Completer<void>();
      final presenceRelease = Completer<void>();
      final gatedRelay = _GatedRelay(
        world.relay,
        onPresenceGet: () async {
          if (!presenceEntered.isCompleted) presenceEntered.complete();
          await presenceRelease.future;
        },
      );
      final gatedSync = SyncService(PorchEnv(
        sodium: world.sodium,
        relay: gatedRelay,
        stateStore: alice.store,
        identity: alice.identity,
        now: () => world.clock.nowSec,
        rotationJitter: () => 0,
      ));

      final refreshFuture = gatedSync.refreshFeed();
      await presenceEntered.future;

      // User taps Off while refresh is waiting for presenceGet (which fetched
      // the pre-tap ON blob from the relay).
      world.advance(1);
      await alice.presence.publishOff(groupUuids: [uuid]);

      presenceRelease.complete();
      await refreshFuture;

      final finalSnap = (await alice.state()).presence[uuid]!;
      expect(
          finalSnap.entries.any(
              (e) => bytesEqual(e.memberSignPk, alice.identity.sign.publicKey)),
          isFalse,
          reason: 'concurrent publishOff must not be reverted by stale fetch');
    });
  });
}

class _GatedRelay implements RelayApi {
  final RelayApi inner;
  final Future<void> Function()? onBulletinGet;
  final Future<void> Function()? onPresenceGet;
  _GatedRelay(this.inner, {this.onBulletinGet, this.onPresenceGet});

  @override
  Future<int> createInvite({required String inviteId, required int ttlHours}) =>
      inner.createInvite(inviteId: inviteId, ttlHours: ttlHours);

  @override
  Future<void> joinInvite({required String inviteId, required Uint8List blob}) =>
      inner.joinInvite(inviteId: inviteId, blob: blob);

  @override
  Future<Uint8List> fetchJoin({required String inviteId, required String proof}) =>
      inner.fetchJoin(inviteId: inviteId, proof: proof);

  @override
  Future<void> putGrant(
          {required String inviteId,
          required String proof,
          required Uint8List blob}) =>
      inner.putGrant(inviteId: inviteId, proof: proof, blob: blob);

  @override
  Future<Uint8List> takeGrant({required String inviteId, required String proof}) =>
      inner.takeGrant(inviteId: inviteId, proof: proof);

  @override
  Future<void> mailboxPost({required String mailboxId, required Uint8List blob}) =>
      inner.mailboxPost(mailboxId: mailboxId, blob: blob);

  @override
  Future<List<Uint8List>> mailboxDrain(
          {required String mailboxId, required DrainAuth auth}) =>
      inner.mailboxDrain(mailboxId: mailboxId, auth: auth);

  @override
  Future<void> presencePost(
          {required String channelId,
          required PresenceSlotId slotId,
          required Uint8List blob,
          required int ttlSec}) =>
      inner.presencePost(
          channelId: channelId, slotId: slotId, blob: blob, ttlSec: ttlSec);

  @override
  Future<List<PresenceSlot>> presenceGet(String channelId) async {
    // Capture the pre-tap relay snapshot first, then pause before returning
    // to simulate an in-flight HTTP response crossing a concurrent local tap.
    final result = await inner.presenceGet(channelId);
    if (onPresenceGet != null) await onPresenceGet!();
    return result;
  }

  @override
  Future<int> bulletinPost(
          {required String channelId,
          required Uint8List blob,
          bool pinned = false,
          int ttlSec = 0,
          BulletinWriterId? writerId}) =>
      inner.bulletinPost(
          channelId: channelId,
          blob: blob,
          pinned: pinned,
          ttlSec: ttlSec,
          writerId: writerId);

  @override
  Future<List<BulletinEntry>> bulletinGet(String channelId,
      {int afterSeq = 0}) async {
    final result = await inner.bulletinGet(channelId, afterSeq: afterSeq);
    if (onBulletinGet != null) await onBulletinGet!();
    return result;
  }

  @override
  Future<bool> healthz() => inner.healthz();
}
