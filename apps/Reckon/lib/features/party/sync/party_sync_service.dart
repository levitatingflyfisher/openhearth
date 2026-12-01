import 'dart:typed_data';

import '../data/local_party_repository.dart';
import '../domain/entities/ballot.dart';
import '../domain/entities/party.dart';
import '../domain/repositories/group_repository.dart';
import 'party_codec.dart';
import 'party_crypto.dart';
import 'party_key_store.dart';
import 'party_link.dart';
import 'party_relay.dart';
import 'party_relay_resolver.dart';
import 'transport/channel_relay.dart';

/// Optional remote-participation layer over the local-first party store.
///
/// It encrypts every party/ballot on-device (AES-GCM with explicit AAD) before
/// handing ciphertext to a content-agnostic relay, and decrypts what it pulls
/// back. The relay never sees plaintext; the key travels only inside the share
/// link's URL fragment. The local Drift store remains the source of truth for
/// tallying.
///
/// Persistent groups ride the same machinery: a grouped party's blob carries
/// its group manifest ({id, name}) so joiners adopt the group locally, and
/// attributed ballots carry member id + display name + monotonic revision so
/// rosters and tallies converge deterministically across devices.
class PartySyncService {
  PartySyncService({
    required LocalPartyRepository local,
    required PartyKeyStore keys,
    required PartyRelayResolver relayFor,
    required GroupRepository groups,
  })  : _local = local,
        _keys = keys,
        _relayFor = relayFor,
        _groups = groups;

  final LocalPartyRepository _local;
  final PartyKeyStore _keys;
  final PartyRelayResolver _relayFor;
  final GroupRepository _groups;

  /// One relay per base URL, reused across calls (important for stateful
  /// transports such as a LAN socket). Entries are evicted immediately when
  /// connection creation fails or when a [ChannelPartyRelay] closes.
  final _relays = <String, Future<PartyRelay>>{};

  Future<PartyRelay> _relay(String baseUrl) {
    final existing = _relays[baseUrl];
    if (existing != null) return existing;

    late final Future<PartyRelay> created;
    created = _relayFor(baseUrl).then((relay) {
      if (relay is ChannelPartyRelay) {
        if (relay.isClosed) {
          _evictRelay(baseUrl, created);
        } else {
          relay.onClosed.then((_) => _evictRelay(baseUrl, created));
        }
      }
      return relay;
    }, onError: (Object error, StackTrace stackTrace) {
      _evictRelay(baseUrl, created);
      Error.throwWithStackTrace(error, stackTrace);
    });
    _relays[baseUrl] = created;
    return created;
  }

  void _evictRelay(String baseUrl, Future<PartyRelay> expected) {
    if (identical(_relays[baseUrl], expected)) {
      _relays.remove(baseUrl);
    }
  }

  /// Whether [partyId] has been shared/joined (i.e. has a key on this device).
  Future<bool> isSynced(String partyId) async =>
      (await _keys.get(partyId)) != null;

  /// Publish a locally-created party to [relayBaseUrl] and return a join link.
  /// Encrypts the party and all ballots already cast locally with a fresh key
  /// and host capability token.
  Future<String> shareParty(
    String partyId, {
    required String relayBaseUrl,
  }) async {
    final relay = await _relay(relayBaseUrl);
    return sharePartyToRelay(
      partyId,
      relay: relay,
      relayBaseUrl: relayBaseUrl,
    );
  }

  /// Unified publish path shared by both cloud/peer sharing and local LAN
  /// hosting: generates key + host [adminToken], publishes the AAD-bound party
  /// blob, uploads all already-cast local ballots, persists [PartySyncInfo],
  /// and returns the shareable join link.
  Future<String> sharePartyToRelay(
    String partyId, {
    required PartyRelay relay,
    required String relayBaseUrl,
  }) async {
    final party = await _local.getParty(partyId);
    if (party == null) throw StateError('No local party “$partyId” to share');

    final gen = await PartyCrypto.generate();
    final adminToken = PartyCrypto.generateToken();
    final partyBlob = await gen.crypto.encryptParty(
      partyId,
      PartyCodec.partyToJson(party, group: await _manifestFor(party)),
    );
    await relay.publishParty(partyId, partyBlob, adminToken: adminToken);

    final ballotTokens = <String, String>{};
    for (final ballot in await _local.getBallots(partyId)) {
      final wireId =
          await gen.crypto.wireBallotId(partyId: partyId, ballot: ballot);
      final ballotToken =
          ballotTokens.putIfAbsent(wireId, PartyCrypto.generateToken);
      final blob = await gen.crypto.encryptBallot(
        partyId,
        wireId,
        PartyCodec.ballotToJson(
          ballot,
          memberDisplayName: await _displayNameFor(partyId, ballot.memberId),
        ),
      );
      await relay.submitBallot(
        partyId,
        wireId,
        blob,
        ballotToken: ballotToken,
      );
    }

    final info = PartySyncInfo(
      baseUrl: relayBaseUrl,
      keyString: gen.keyString,
      adminToken: adminToken,
      ballotTokens: ballotTokens,
    );
    await _keys.put(partyId, info);

    return PartyJoinLink(
      relayBaseUrl: relayBaseUrl,
      partyId: partyId,
      keyString: gen.keyString,
    ).toUrl();
  }

  /// Join a party from a share link: fetch + decrypt it, store it locally, and
  /// pull any ballots already cast. Returns the joined party.
  Future<Party> joinParty(String url) async {
    final link = PartyJoinLink.parse(url);
    if (link == null) throw ArgumentError('Not a ReckonParty join link');

    final relay = await _relay(link.relayBaseUrl);
    final snap = await relay.fetchParty(link.partyId);
    if (snap == null) throw StateError('Party not found on relay');

    final crypto = PartyCrypto.fromKeyString(link.keyString);
    final json = await crypto.decryptParty(link.partyId, snap.party);
    final party = PartyCodec.partyFromJson(json);
    if (party.id != link.partyId) {
      throw StateError('Party payload id does not match link party id');
    }

    // A grouped decision brings its group along: adopt it locally (idempotent,
    // original id) BEFORE the party import because parties.group_id is a real
    // foreign key.
    final manifest = PartyCodec.groupManifestOf(json);
    if (manifest != null) {
      await _groups.createGroup(name: manifest.name, id: manifest.id);
    }

    await _local.importParty(party);
    await _keys.put(
      link.partyId,
      PartySyncInfo(baseUrl: link.relayBaseUrl, keyString: link.keyString),
    );
    await mergeSnapshotBallots(party, snap.ballots, crypto);
    if (snap.closed && !party.closed) await _local.closeParty(link.partyId);
    return party;
  }

  /// Push one ballot to the relay (encrypted with explicit AAD and bound to a
  /// per-slot write token). No-op for a non-synced party.
  Future<void> pushBallot(String partyId, Ballot ballot) async {
    final info = await _keys.get(partyId);
    if (info == null) return;
    final crypto = PartyCrypto.fromKeyString(info.keyString);
    final wireId = await crypto.wireBallotId(partyId: partyId, ballot: ballot);

    var ballotToken = info.ballotTokens[wireId];
    if (ballotToken == null) {
      ballotToken = PartyCrypto.generateToken();
      final updatedTokens = Map<String, String>.from(info.ballotTokens)
        ..[wireId] = ballotToken;
      await _keys.put(partyId, info.copyWith(ballotTokens: updatedTokens));
    }

    final relay = await _relay(info.baseUrl);
    final blob = await crypto.encryptBallot(
      partyId,
      wireId,
      PartyCodec.ballotToJson(
        ballot,
        memberDisplayName: await _displayNameFor(partyId, ballot.memberId),
      ),
    );
    await relay.submitBallot(
      partyId,
      wireId,
      blob,
      ballotToken: ballotToken,
    );
  }

  /// Pull remote ballots into the local store (idempotent and deterministic)
  /// and mirror a remote close. No-op for a non-synced party.
  Future<void> pull(String partyId) async {
    final info = await _keys.get(partyId);
    if (info == null) return;
    final relay = await _relay(info.baseUrl);
    await pullFromRelay(partyId, relay: relay, keyString: info.keyString);
  }

  /// Pull and merge ballots + close state from an explicit [relay].
  /// Returns how many new/updated ballots were folded in.
  Future<int> pullFromRelay(
    String partyId, {
    required PartyRelay relay,
    String? keyString,
    Map<String, Uint8List>? seenBlobs,
  }) async {
    final resolvedKey = keyString ?? (await _keys.get(partyId))?.keyString;
    if (resolvedKey == null) return 0;
    final snap = await relay.fetchParty(partyId);
    if (snap == null) return 0;
    final party = await _local.getParty(partyId);
    if (party == null) return 0;

    final crypto = PartyCrypto.fromKeyString(resolvedKey);
    final merged = await mergeSnapshotBallots(
      party,
      snap.ballots,
      crypto,
      seenBlobs: seenBlobs,
    );
    if (snap.closed && !party.closed) await _local.closeParty(partyId);
    return merged;
  }

  /// Close the party both locally and on the relay (using the host's
  /// [PartySyncInfo.adminToken]).
  Future<void> closeSynced(String partyId) async {
    final info = await _keys.get(partyId);
    if (info != null) {
      final relay = await _relay(info.baseUrl);
      await relay.close(partyId, adminToken: info.adminToken);
    }
    await _local.closeParty(partyId);
  }

  /// Release any transport connections opened by this service (e.g. LAN
  /// sockets). The local store is unaffected.
  Future<void> dispose() async {
    final pendingList = List<Future<PartyRelay>>.of(_relays.values);
    _relays.clear();
    for (final pending in pendingList) {
      try {
        final relay = await pending;
        if (relay is ChannelPartyRelay) await relay.dispose();
      } catch (_) {
        // Ignore already-failed relay futures during disposal.
      }
    }
  }

  /// Decrypt, validate, and deterministically merge all ballot blobs in
  /// [ballots] into the local store.
  ///
  /// When [seenBlobs] is provided, entries whose exact [Uint8List] reference
  /// was already processed are skipped without re-decrypting or touching the
  /// database. Returns the count of newly merged ballots.
  Future<int> mergeSnapshotBallots(
    Party party,
    Map<String, Uint8List> ballots,
    PartyCrypto crypto, {
    Map<String, Uint8List>? seenBlobs,
  }) async {
    var count = 0;
    for (final entry in ballots.entries) {
      final wireId = entry.key;
      final blob = entry.value;
      if (seenBlobs != null && identical(seenBlobs[wireId], blob)) continue;

      Map<String, dynamic> json;
      Ballot ballot;
      try {
        json = await crypto.decryptBallot(party.id, wireId, blob);
        ballot = PartyCodec.ballotFromJson(json, party);
      } catch (_) {
        // Skip anything that won't decrypt/validate rather than poisoning the
        // tally. Remember it in seenBlobs so repeat polls skip it.
        if (seenBlobs != null) seenBlobs[wireId] = blob;
        continue;
      }

      try {
        // Attributed ballots double as roster gossip (idempotent).
        final member = PartyCodec.memberOf(json);
        final groupId = party.groupId;
        if (member != null && member.displayName != null && groupId != null) {
          await _groups.addMember(
            groupId: groupId,
            memberId: member.id,
            displayName: member.displayName!,
          );
        }
        await _local.submitBallot(party.id, ballot);
        if (seenBlobs != null) seenBlobs[wireId] = blob;
        count++;
      } catch (_) {
        // A failed local write is not remembered in seenBlobs so the next poll
        // retries and a vote is not lost to a passing database error.
      }
    }
    return count;
  }

  /// The {id, name} manifest for a grouped party, or null when the party is
  /// ungrouped (or its group is unknown locally).
  Future<({String id, String name})?> _manifestFor(Party party) async {
    final groupId = party.groupId;
    if (groupId == null) return null;
    final group = await _groups.getGroup(groupId);
    if (group == null) return null;
    return (id: group.id, name: group.name);
  }

  /// This device's roster name for [memberId] in the party's group, if any.
  Future<String?> _displayNameFor(String partyId, String? memberId) async {
    if (memberId == null) return null;
    final groupId = (await _local.getParty(partyId))?.groupId;
    if (groupId == null) return null;
    for (final m in await _groups.membersOf(groupId)) {
      if (m.memberId == memberId) return m.displayName;
    }
    return null;
  }
}
