import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reckon/core/database/app_database.dart';
import 'package:reckon/features/party/data/group_repository_impl.dart';
import 'package:reckon/features/party/data/local_party_repository.dart';
import 'package:reckon/features/party/domain/entities/ballot.dart';
import 'package:reckon/features/party/domain/entities/party.dart';
import 'package:reckon/features/party/domain/entities/party_result.dart';
import 'package:reckon/features/party/sync/party_codec.dart';
import 'package:reckon/features/party/sync/party_crypto.dart';
import 'package:reckon/features/party/sync/party_key_store.dart';
import 'package:reckon/features/party/sync/party_link.dart';
import 'package:reckon/features/party/sync/party_relay.dart';
import 'package:reckon/features/party/sync/party_sync_service.dart';
import 'package:reckon/features/party/sync/transport/channel_relay.dart';
import 'package:reckon/features/party/sync/transport/duplex_channel.dart';

void main() {
  // These tests spin up two independent in-memory databases to model two
  // devices; each has its own executor, so drift's shared-instance warning is
  // a false positive here.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  // One shared relay simulates the network; two devices each have their own
  // local db + key store + sync service pointing at it.
  late InMemoryPartyRelay relay;

  PartySyncService deviceWith(LocalPartyRepository local,
          GroupRepositoryImpl groups) =>
      PartySyncService(
        local: local,
        keys: InMemoryPartyKeyStore(),
        relayFor: (_) async => relay,
        groups: groups,
      );

  setUp(() => relay = InMemoryPartyRelay());

  const options = [
    PartyOption(id: 'a', label: 'Tacos'),
    PartyOption(id: 'b', label: 'Sushi'),
  ];

  test('share → join replicates the party to another device', () async {
    final dbA = AppDatabase(NativeDatabase.memory());
    final hostRepo = LocalPartyRepository(dbA);
    final host = deviceWith(hostRepo, GroupRepositoryImpl(dbA));

    final party = await hostRepo.createParty(
        title: 'Dinner?', options: options, votingMethod: VotingMethod.approval);
    final link =
        await host.shareParty(party.id, relayBaseUrl: 'https://r.example');
    expect(PartyJoinLink.parse(link), isNotNull);

    final dbB = AppDatabase(NativeDatabase.memory());
    final guestRepo = LocalPartyRepository(dbB);
    final joined =
        await deviceWith(guestRepo, GroupRepositoryImpl(dbB)).joinParty(link);

    expect(joined.id, party.id);
    expect(joined.title, 'Dinner?');
    expect((await guestRepo.getParty(party.id))!.options, options);

    await dbA.close();
    await dbB.close();
  });

  test('a guest ballot pushed to the relay reaches the host tally', () async {
    final dbA = AppDatabase(NativeDatabase.memory());
    final hostRepo = LocalPartyRepository(dbA);
    final host = deviceWith(hostRepo, GroupRepositoryImpl(dbA));
    final party = await hostRepo.createParty(
        title: 'Dinner?', options: options, votingMethod: VotingMethod.approval);
    final link =
        await host.shareParty(party.id, relayBaseUrl: 'https://r.example');

    // Host votes locally + pushes.
    final hostBallot =
        Ballot.approval(id: 'h1', party: party, approvedOptionIds: const ['a']);
    await hostRepo.submitBallot(party.id, hostBallot);
    await host.pushBallot(party.id, hostBallot);

    // Guest joins and votes.
    final dbB = AppDatabase(NativeDatabase.memory());
    final guestRepo = LocalPartyRepository(dbB);
    final guest = deviceWith(guestRepo, GroupRepositoryImpl(dbB));
    await guest.joinParty(link);
    final guestBallot =
        Ballot.approval(id: 'g1', party: party, approvedOptionIds: const ['a', 'b']);
    await guestRepo.submitBallot(party.id, guestBallot);
    await guest.pushBallot(party.id, guestBallot);

    // Host pulls and tallies both ballots.
    await host.pull(party.id);
    final result = await hostRepo.computeResult(party.id) as ApprovalResult;
    expect(result.ballotCount, 2);
    expect(result.tallies.firstWhere((t) => t.optionId == 'a').approvals, 2);

    await dbA.close();
    await dbB.close();
  });

  test('the relay only ever holds ciphertext (zero-knowledge)', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LocalPartyRepository(db);
    final svc = deviceWith(repo, GroupRepositoryImpl(db));
    final party = await repo.createParty(
        title: 'Secret plan', options: options, votingMethod: VotingMethod.approval);
    await svc.shareParty(party.id, relayBaseUrl: 'https://r.example');

    final ballot =
        Ballot.approval(id: 'b1', party: party, approvedOptionIds: const ['a']);
    await svc.pushBallot(party.id, ballot);

    final raw = relay.rawBallot(party.id, 'b1')!;
    // Nothing identifiable in the bytes the relay stores.
    expect(String.fromCharCodes(raw).contains('Tacos'), isFalse);
    final snap = await relay.fetchParty(party.id);
    expect(String.fromCharCodes(snap!.party).contains('Secret plan'), isFalse);

    await db.close();
  });

  test('pull is idempotent — no duplicate ballots', () async {
    final dbA = AppDatabase(NativeDatabase.memory());
    final hostRepo = LocalPartyRepository(dbA);
    final host = deviceWith(hostRepo, GroupRepositoryImpl(dbA));
    final party = await hostRepo.createParty(
        title: 'Q', options: options, votingMethod: VotingMethod.approval);
    final link =
        await host.shareParty(party.id, relayBaseUrl: 'https://r.example');

    final dbB = AppDatabase(NativeDatabase.memory());
    final guestRepo = LocalPartyRepository(dbB);
    final guest = deviceWith(guestRepo, GroupRepositoryImpl(dbB));
    await guest.joinParty(link);
    await guest.pushBallot(
        party.id,
        Ballot.approval(id: 'g1', party: party, approvedOptionIds: const ['b']));

    await host.pull(party.id);
    await host.pull(party.id); // twice
    final result = await hostRepo.computeResult(party.id) as ApprovalResult;
    expect(result.ballotCount, 1);

    await dbA.close();
    await dbB.close();
  });

  test('sharing a grouped decision lets a joiner rebuild the group', () async {
    final dbA = AppDatabase(NativeDatabase.memory());
    final hostRepo = LocalPartyRepository(dbA);
    final hostGroups = GroupRepositoryImpl(dbA);
    await hostGroups.createGroup(name: 'The household', id: 'g1');
    final host = deviceWith(hostRepo, hostGroups);

    final party = await hostRepo.createParty(
      title: 'Where do we live?',
      options: options,
      votingMethod: VotingMethod.approval,
      groupId: 'g1',
      considered: true,
    );
    final link =
        await host.shareParty(party.id, relayBaseUrl: 'https://r.example');

    final dbB = AppDatabase(NativeDatabase.memory());
    final guestRepo = LocalPartyRepository(dbB);
    final guestGroups = GroupRepositoryImpl(dbB);
    final joined = await deviceWith(guestRepo, guestGroups).joinParty(link);

    expect(joined.groupId, 'g1');
    expect(joined.considered, isTrue,
        reason: 'guests must seal their tallies too');
    final group = await guestGroups.getGroup('g1');
    expect(group, isNotNull,
        reason: 'joining a shared decision adopts its group locally');
    expect(group!.name, 'The household');

    await dbA.close();
    await dbB.close();
  });

  test('attributed ballots carry roster names from device to device',
      () async {
    final dbA = AppDatabase(NativeDatabase.memory());
    final hostRepo = LocalPartyRepository(dbA);
    final hostGroups = GroupRepositoryImpl(dbA);
    await hostGroups.createGroup(name: 'The household', id: 'g1');
    final host = deviceWith(hostRepo, hostGroups);
    final party = await hostRepo.createParty(
      title: 'Where do we live?',
      options: options,
      votingMethod: VotingMethod.approval,
      groupId: 'g1',
    );
    final link =
        await host.shareParty(party.id, relayBaseUrl: 'https://r.example');

    // Ada joins, names herself in her local roster, and votes attributed.
    final dbB = AppDatabase(NativeDatabase.memory());
    final guestRepo = LocalPartyRepository(dbB);
    final guestGroups = GroupRepositoryImpl(dbB);
    final guest = deviceWith(guestRepo, guestGroups);
    await guest.joinParty(link);
    await guestGroups.addMember(
        groupId: 'g1', memberId: 'm-ada', displayName: 'Ada');
    final ballot = Ballot.approval(
        id: 'g1-v1', party: party, approvedOptionIds: const ['b'],
        memberId: 'm-ada');
    await guestRepo.submitBallot(party.id, ballot);
    await guest.pushBallot(party.id, ballot);

    // The host pulls: the ballot arrives attributed AND the host's roster
    // learns who Ada is.
    await host.pull(party.id);
    final ballots = await hostRepo.getBallots(party.id);
    expect(ballots.single.memberId, 'm-ada');
    final roster = await hostGroups.membersOf('g1');
    expect(roster.map((m) => m.displayName), contains('Ada'));

    await dbA.close();
    await dbB.close();
  });

  test('the relay sees no group name, member id, or display name', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LocalPartyRepository(db);
    final groups = GroupRepositoryImpl(db);
    await groups.createGroup(name: 'The household', id: 'g-zk');
    await groups.addMember(
        groupId: 'g-zk', memberId: 'm-zk-ada', displayName: 'Ada');
    final svc = deviceWith(repo, groups);

    final party = await repo.createParty(
      title: 'Secret plan',
      options: options,
      votingMethod: VotingMethod.approval,
      groupId: 'g-zk',
    );
    await svc.shareParty(party.id, relayBaseUrl: 'https://r.example');
    await svc.pushBallot(
      party.id,
      Ballot.approval(
          id: 'zk-1', party: party, approvedOptionIds: const ['a'],
          memberId: 'm-zk-ada'),
    );

    // Z-property, extended to group data: stored bytes AND wire ballot slot
    // keys are zero-knowledge (group names and member ids never appear).
    final snap = await relay.fetchParty(party.id);
    final partyBytes = String.fromCharCodes(snap!.party);
    expect(partyBytes.contains('household'), isFalse);
    expect(partyBytes.contains('g-zk'), isFalse);
    expect(snap.ballots, hasLength(1));
    final wireEntry = snap.ballots.entries.single;
    expect(wireEntry.key.contains('m-zk-ada'), isFalse);
    final ballotBytes = String.fromCharCodes(wireEntry.value);
    expect(ballotBytes.contains('Ada'), isFalse);
    expect(ballotBytes.contains('m-zk-ada'), isFalse);

    await db.close();
  });

  test('RK-1: attributed re-votes overwrite a single HMAC slot and merge '
      'deterministically regardless of map order', () async {
    final dbHost = AppDatabase(NativeDatabase.memory());
    final hostRepo = LocalPartyRepository(dbHost);
    final hostGroups = GroupRepositoryImpl(dbHost);
    await hostGroups.createGroup(name: 'Household', id: 'g1');
    final host = deviceWith(hostRepo, hostGroups);
    final party = await hostRepo.createParty(
      title: 'Dinner?',
      options: options,
      votingMethod: VotingMethod.approval,
      groupId: 'g1',
    );
    final link =
        await host.shareParty(party.id, relayBaseUrl: 'https://r.example');

    final dbVoter = AppDatabase(NativeDatabase.memory());
    final voterRepo = LocalPartyRepository(dbVoter);
    final voterGroups = GroupRepositoryImpl(dbVoter);
    final voter = deviceWith(voterRepo, voterGroups);
    await voter.joinParty(link);

    final id = Ballot.attributedId(party.id, 'm-ada');
    final vote1 = Ballot.approval(
      id: id,
      party: party,
      approvedOptionIds: const ['a'],
      memberId: 'm-ada',
      revision: 1,
    );
    final vote2 = Ballot.approval(
      id: id,
      party: party,
      approvedOptionIds: const ['b'],
      memberId: 'm-ada',
      revision: 2,
    );

    await voterRepo.submitBallot(party.id, vote1);
    await voter.pushBallot(party.id, vote1);
    await voterRepo.submitBallot(party.id, vote2);
    await voter.pushBallot(party.id, vote2);

    // Relay holds only ONE deterministic slot for Ada (rev 2 overwrote rev 1).
    final snap = (await relay.fetchParty(party.id))!;
    expect(snap.ballots, hasLength(1));

    // Simulate two legacy/conflicting blobs for the same member arriving in
    // opposite iteration orders across two peers: both peers must converge to
    // the exact same winner (higher revision).
    final crypto = PartyCrypto.fromKeyString(PartyJoinLink.parse(link)!.keyString);
    final bRev1 = await crypto.encryptBallot(
      party.id,
      'slot-1',
      PartyCodec.ballotToJson(vote1),
    );
    final bRev2 = await crypto.encryptBallot(
      party.id,
      'slot-2',
      PartyCodec.ballotToJson(vote2),
    );

    final dbPeer1 = AppDatabase(NativeDatabase.memory());
    final repoPeer1 = LocalPartyRepository(dbPeer1);
    await GroupRepositoryImpl(dbPeer1).createGroup(name: 'Household', id: 'g1');
    await repoPeer1.importParty(party);
    final syncPeer1 = deviceWith(repoPeer1, GroupRepositoryImpl(dbPeer1));
    await syncPeer1.mergeSnapshotBallots(
      party,
      {'slot-1': bRev1, 'slot-2': bRev2},
      crypto,
    );

    final dbPeer2 = AppDatabase(NativeDatabase.memory());
    final repoPeer2 = LocalPartyRepository(dbPeer2);
    await GroupRepositoryImpl(dbPeer2).createGroup(name: 'Household', id: 'g1');
    await repoPeer2.importParty(party);
    final syncPeer2 = deviceWith(repoPeer2, GroupRepositoryImpl(dbPeer2));
    await syncPeer2.mergeSnapshotBallots(
      party,
      {'slot-2': bRev2, 'slot-1': bRev1},
      crypto,
    );

    expect((await repoPeer1.getBallots(party.id)).single.approvals, {'b'});
    expect((await repoPeer2.getBallots(party.id)).single.approvals, {'b'});

    await dbHost.close();
    await dbVoter.close();
    await dbPeer1.close();
    await dbPeer2.close();
  });

  test('RK-2: cross-slot transplanted ballot blob is rejected by AAD on pull',
      () async {
    final dbHost = AppDatabase(NativeDatabase.memory());
    final hostRepo = LocalPartyRepository(dbHost);
    final host = deviceWith(hostRepo, GroupRepositoryImpl(dbHost));
    final party = await hostRepo.createParty(
      title: 'Dinner?',
      options: options,
      votingMethod: VotingMethod.approval,
    );
    final link =
        await host.shareParty(party.id, relayBaseUrl: 'https://r.example');

    final dbGuest = AppDatabase(NativeDatabase.memory());
    final guestRepo = LocalPartyRepository(dbGuest);
    final guest = deviceWith(guestRepo, GroupRepositoryImpl(dbGuest));
    await guest.joinParty(link);
    final b1 = Ballot.approval(
      id: 'b1',
      party: party,
      approvedOptionIds: const ['a'],
    );
    await guest.pushBallot(party.id, b1);

    // Adversarial relay copies b1's ciphertext into a second slot b2.
    final raw = relay.rawBallot(party.id, 'b1')!;
    await relay.submitBallot(party.id, 'b2', raw, ballotToken: 'evil-tok');

    await host.pull(party.id);
    // Only b1 passes AAD authentication; transplanted b2 is rejected.
    final ballots = await hostRepo.getBallots(party.id);
    expect(ballots, hasLength(1));
    expect(ballots.single.id, 'b1');

    // Guest cannot close the host's party (no adminToken).
    await expectLater(guest.closeSynced(party.id), throwsStateError);
    await host.closeSynced(party.id);
    expect((await relay.fetchParty(party.id))!.closed, isTrue);

    await dbHost.close();
    await dbGuest.close();
  });

  test('RK-4: shareParty uploads ballots already cast locally before sharing',
      () async {
    final dbHost = AppDatabase(NativeDatabase.memory());
    final hostRepo = LocalPartyRepository(dbHost);
    final host = deviceWith(hostRepo, GroupRepositoryImpl(dbHost));
    final party = await hostRepo.createParty(
      title: 'Dinner?',
      options: options,
      votingMethod: VotingMethod.approval,
    );
    // Cast a local ballot BEFORE calling shareParty.
    await hostRepo.submitBallot(
      party.id,
      Ballot.approval(
        id: 'pre-share-1',
        party: party,
        approvedOptionIds: const ['a'],
      ),
    );

    final link =
        await host.shareParty(party.id, relayBaseUrl: 'https://r.example');

    final dbGuest = AppDatabase(NativeDatabase.memory());
    final guestRepo = LocalPartyRepository(dbGuest);
    final guest = deviceWith(guestRepo, GroupRepositoryImpl(dbGuest));
    await guest.joinParty(link);

    final result = await guestRepo.computeResult(party.id) as ApprovalResult;
    expect(result.ballotCount, 1);
    expect(result.tallies.firstWhere((t) => t.optionId == 'a').approvals, 1);

    await dbHost.close();
    await dbGuest.close();
  });

  test('RK-4: _relays evicts failed resolver futures and closed channels',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LocalPartyRepository(db);
    var attempts = 0;
    final store = PartyBlobStore();
    final pairs = <({DuplexChannel a, DuplexChannel b})>[];
    final hosts = <ChannelRelayHost>[];

    final svc = PartySyncService(
      local: repo,
      keys: InMemoryPartyKeyStore(),
      groups: GroupRepositoryImpl(db),
      relayFor: (url) async {
        attempts++;
        if (attempts == 1) {
          throw StateError('transient network error');
        }
        final pair = inMemoryChannelPair();
        pairs.add(pair);
        hosts.add(ChannelRelayHost(pair.a, store: store));
        return ChannelPartyRelay(pair.b);
      },
    );

    final party = await repo.createParty(
      title: 'Retry?',
      options: options,
      votingMethod: VotingMethod.approval,
    );

    // Attempt 1 fails; failed future must be evicted so attempt 2 succeeds.
    await expectLater(
      svc.shareParty(party.id, relayBaseUrl: 'lan://retry'),
      throwsStateError,
    );
    expect(attempts, 1);

    await svc.shareParty(party.id, relayBaseUrl: 'lan://retry');
    expect(attempts, 2);

    // Closing the channel evicts the cached relay so the next pull reconnects.
    await pairs.first.b.close();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await svc.pull(party.id);
    expect(attempts, 3);

    await svc.dispose();
    for (final h in hosts) {
      await h.dispose();
    }
    await db.close();
  });
}
