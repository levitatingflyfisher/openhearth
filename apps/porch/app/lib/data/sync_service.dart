// sync_service: RefreshFeed (§3.4 step 5), the one pipeline that moves
// relay bytes into honest local state. Strict order per group:
//
//   flush outbox -> bulletin fold by seq (grace channel first, then current)
//   -> signed mailbox drain -> rotation adoption -> rekey answers -> presence
//   decode on the (possibly new) channels -> PresenceSnapshot(fetchedAt: now)
//   -> save -> widget mirror.
//
// Concurrency safety: every state mutation runs inside a short, synchronous
// StateStore.updateIfPresent transaction, never held across relay HTTP calls.
//
// Offline honesty: a group whose reads fail keeps its previous snapshot and
// its previous fetchedAt so the staleness line renders instead of a lie.
import 'dart:typed_data';

import 'package:sodium/sodium.dart' show Sodium;

import '../domain/domain.dart';
import 'env.dart';
import 'group_repo.dart'
    show burnInviteSlots, performRotation, voidOutstandingInvites;
import 'outbox.dart';
import 'porch_state.dart';
import 'relay_api.dart';
import 'widget_cache.dart';

const _maxAnsweredRekeys = 64;

/// Queue a signed REKEY_REQUEST on [g]'s current channel and arm
/// [StoredGroup.selfHealPending] so the next re-grant from any current roster
/// member is accepted (persisted across app restarts).
void armSelfHeal(
  PorchState state,
  StoredGroup g, {
  required Sodium sodium,
  required PorchIdentity identity,
  required int now,
}) {
  final kr = g.keyring();
  final blob = buildRekeyRequestEnvelope(
    sodium,
    myBoxPk: identity.box.publicKey,
    issuedAt: now,
    epoch: kr.current.epoch,
    gk: kr.current.gk,
    senderSign: identity.sign,
  );
  Outbox.enqueueBulletin(state, sodium,
      gk: kr.current.gk,
      writerSignPk: identity.sign.publicKey,
      blob: blob,
      now: now);
  g.selfHealPending = true;
}

class SyncService {
  final PorchEnv _env;
  final WidgetCacheMirror _widgetMirror;

  int _lastDrainTs = 0;

  SyncService(this._env, {WidgetCacheMirror? widgetMirror})
      : _widgetMirror = widgetMirror ?? const NoopWidgetCacheMirror();

  Future<void> refreshFeed() async {
    final initial = await _env.stateStore.load();
    if (initial == null) return; // nothing to sync before onboarding
    final now = _env.now();

    // 0. Flush queued writes first so reads below see our own events.
    await Outbox.drainStore(_env.stateStore, _env.relay, now: now);

    // Snapshot immutable bulletin poll targets from fresh post-drain state.
    final preBulletin = await _env.stateStore.load();
    if (preBulletin == null) return;
    final bulletinPlan = <({
      String groupUuid,
      List<({String chId, bool fetchAll, int cursor})> channels,
    })>[];
    for (final g in preBulletin.groups) {
      final kr = g.keyring().prune(now);
      final currentChId = deriveChannelId(_env.sodium, kr.current.gk);
      bulletinPlan.add((
        groupUuid: g.groupUuid,
        channels: [
          if (kr.decryptable.length > 1)
            (
              chId: deriveChannelId(_env.sodium, kr.decryptable.last.gk),
              fetchAll: true,
              cursor: 0,
            ),
          (
            chId: currentChId,
            fetchAll: false,
            cursor: g.lastBulletinSeq[currentChId] ?? 0,
          ),
        ],
      ));
    }

    // 1. Network I/O (no state transaction held): fetch bulletins.
    final fetchedBulletins =
        <String, List<({String chId, List<BulletinEntry> entries})>>{};
    final readFailed = <String>{};
    for (final item in bulletinPlan) {
      for (final ch in item.channels) {
        final List<BulletinEntry> entries;
        try {
          entries = await _env.relay
              .bulletinGet(ch.chId, afterSeq: ch.fetchAll ? 0 : ch.cursor);
        } on RelayError {
          readFailed.add(item.groupUuid);
          continue;
        }
        entries.sort((a, b) => a.seq - b.seq);
        (fetchedBulletins[item.groupUuid] ??= [])
            .add((chId: ch.chId, entries: entries));
      }
    }

    // 2. Network I/O (no state transaction held): one signed mailbox drain.
    //    ts is strictly monotonic: Ed25519 is deterministic, so a same-second
    //    re-drain would trip the relay's replay cache.
    var ts = now;
    if (ts <= _lastDrainTs) ts = _lastDrainTs + 1;
    _lastDrainTs = ts;
    List<Uint8List> mail = const [];
    try {
      mail = await _env.relay.mailboxDrain(
        mailboxId: _env.identity.mailboxId,
        auth: buildDrainAuth(_env.sodium,
            sign: _env.identity.sign,
            mailboxId: _env.identity.mailboxId,
            ts: ts),
      );
    } on RelayError {
      // Offline or refused: grants stay queued server-side for next drain.
    }
    final mailboxBundles = <RotationBundle>[];
    for (final blob in mail) {
      final bundle = openRotationBundle(_env.sodium,
          myBox: _env.identity.box, sealed: blob);
      if (bundle != null) {
        mailboxBundles.add(bundle);
      }
    }

    // 3. Serialized local transition: fold bulletins, adopt rotations, answer
    //    valid rekey requests, and snapshot post-rotation presence channels.
    final phase3 = await _env.stateStore.updateIfPresent((state) {
      final rotationCandidates = <String, List<RotationCandidate>>{};
      for (final bundle in mailboxBundles) {
        (rotationCandidates[bundle.groupUuid] ??= [])
            .add(RotationCandidate(bundle: bundle));
      }
      final rekeyRequests = <String, List<(RekeyRequest, String)>>{};
      final inviteIdsToBurn = <String>[];

      for (final g in state.groups) {
        _pruneKeyring(g, now);
        var kr = g.keyring();
        for (final batch in fetchedBulletins[g.groupUuid] ??
            const <({String chId, List<BulletinEntry> entries})>[]) {
          final cursorAtStart = g.lastBulletinSeq[batch.chId] ?? 0;
          for (final entry in batch.entries) {
            if (entry.seq > (g.lastBulletinSeq[batch.chId] ?? 0)) {
              g.lastBulletinSeq[batch.chId] = entry.seq;
            }
            final env =
                openEnvelope(_env.sodium, wire: entry.blob, keyring: kr);
            if (env == null) continue; // vandal bytes vanish silently
            switch (env.type) {
              case 'ROTATION':
                final bundle = rotationFromDupEnvelope(_env.sodium,
                    env: env,
                    myBox: _env.identity.box,
                    mySignPk: _env.identity.sign.publicKey);
                if (bundle != null) {
                  (rotationCandidates[bundle.groupUuid] ??= []).add(
                      RotationCandidate(bundle: bundle, seq: entry.seq));
                }
              case 'ESCROW':
                _ingestEscrow(g, env);
              case 'REKEY_REQUEST':
                final req = rekeyRequestFromEnvelope(env, roster: g.roster);
                if (req != null) {
                  (rekeyRequests[g.groupUuid] ??= [])
                      .add((req, _hashOf(entry.blob)));
                }
              default:
                if (entry.seq > cursorAtStart) {
                  kr = _foldRosterOp(
                      state, g, env, entry.seq, kr, inviteIdsToBurn);
                }
            }
          }
        }
      }

      // Adopt rotations: validate, then elect the deterministic winner.
      for (final g in state.groups) {
        final candidates = [
          for (final c
              in rotationCandidates[g.groupUuid] ?? <RotationCandidate>[])
            if (c.bundle.epoch > g.epoch &&
                validateRotation(c.bundle,
                    localRoster: g.roster,
                    currentEpoch: g.epoch,
                    selfHeal: g.selfHealPending))
              c,
        ];
        final winner = electRotationWinner(_env.sodium, candidates);
        if (winner == null) continue;
        g.keys = StoredEpochKey.listFromKeyring(g.keyring().adopt(
            epoch: winner.bundle.epoch, gk: winner.bundle.gk, nowSec: now));
        g.roster = winner.bundle.roster;
        g.selfHealPending = false;
      }

      // Answer valid rekey requests with a re-grant of the CURRENT epoch,
      // sealed to the roster-verified box key (§3.6 step 6).
      for (final g in state.groups) {
        for (final (req, hash) in rekeyRequests[g.groupUuid] ??
            const <(RekeyRequest, String)>[]) {
          if (g.answeredRekeys.contains(hash)) continue;
          if (bytesEqual(req.requesterSignPk, _env.identity.sign.publicKey)) {
            continue; // my own request
          }
          final kr = g.keyring();
          final regrant = buildRegrant(
            _env.sodium,
            request: req,
            groupUuid: g.groupUuid,
            currentEpoch: kr.current.epoch,
            currentGk: kr.current.gk,
            roster: g.roster,
            responderSign: _env.identity.sign,
            issuedAt: now,
          );
          Outbox.enqueue(state,
              op: OutboxOp.mailbox,
              payload: {
                'mailboxId':
                    deriveMailboxId(_env.sodium, req.requesterSignPk),
                'blob': b64(regrant),
              },
              now: now);
          g.answeredRekeys.add(hash);
          if (g.answeredRekeys.length > _maxAnsweredRekeys) {
            g.answeredRekeys.removeRange(
                0, g.answeredRekeys.length - _maxAnsweredRekeys);
          }
        }
      }

      final presencePlan = <({
        String groupUuid,
        List<String> channelIds,
        PresenceEntry? preFetchMyEntry,
      })>[];
      for (final g in state.groups) {
        if (readFailed.contains(g.groupUuid)) continue;
        final kr = g.keyring();
        presencePlan.add((
          groupUuid: g.groupUuid,
          channelIds: [
            for (final ek in kr.decryptable)
              deriveChannelId(_env.sodium, ek.gk),
          ],
          preFetchMyEntry: _myEntryOf(state.presence[g.groupUuid]),
        ));
      }
      return (inviteIdsToBurn: inviteIdsToBurn, presencePlan: presencePlan);
    });
    if (phase3 == null) return;

    // 4. Network I/O (no state transaction held): burn voided invites and
    //    fetch presence on the (possibly new) current channel + grace.
    await burnInviteSlots(_env, phase3.inviteIdsToBurn);

    final fetchedPresence =
        <String, ({List<Uint8List> blobs, PresenceEntry? preFetchMyEntry})>{};
    for (final item in phase3.presencePlan) {
      final blobs = <Uint8List>[];
      var ok = true;
      for (final chId in item.channelIds) {
        try {
          final slots = await _env.relay.presenceGet(chId);
          blobs.addAll([for (final s in slots) s.blob]);
        } on RelayError {
          ok = false;
          break;
        }
      }
      if (ok) {
        fetchedPresence[item.groupUuid] = (
          blobs: blobs,
          preFetchMyEntry: item.preFetchMyEntry,
        );
      }
    }

    // 5. Serialized local transition: apply folded presence snapshots without
    //    clobbering any concurrent local presence flip.
    if (fetchedPresence.isNotEmpty) {
      await _env.stateStore.updateIfPresent((state) {
        final myPk = _env.identity.sign.publicKey;
        for (final g in state.groups) {
          final fetched = fetchedPresence[g.groupUuid];
          if (fetched == null) continue;
          final folded = foldPresenceFeed(
            _env.sodium,
            blobs: fetched.blobs,
            keyring: g.keyring(),
            roster: g.roster,
            now: now,
            fetchedAt: now,
          );
          final currentMy = _myEntryOf(state.presence[g.groupUuid]);
          state.presence[g.groupUuid] =
              _sameEntry(fetched.preFetchMyEntry, currentMy)
                  ? folded
                  : _withMyEntry(folded, currentMy, myPk);
        }
      });
    }

    // 6. Send what this refresh produced (rotations, re-grants), then mirror
    //    the widget cache from fresh persisted state.
    await Outbox.drainStore(_env.stateStore, _env.relay, now: now);
    final latest = await _env.stateStore.load();
    if (latest != null) {
      await _widgetMirror.write(buildWidgetCacheSnapshot(latest,
          myPk: _env.identity.sign.publicKey, fallbackFetchedAt: now));
    }
  }

  /// Post a REKEY_REQUEST on the group's current channel (§3.6 step 6) and
  /// arm the persisted self-heal gate so the next re-grant of a newer epoch
  /// is trusted from any roster member.
  Future<void> requestSelfHeal(String groupUuid) async {
    final now = _env.now();
    final armed = await _env.stateStore.updateIfPresent((state) {
      final g = state.groupByUuid(groupUuid);
      if (g == null) throw StateError('unknown group $groupUuid');
      armSelfHeal(state, g,
          sodium: _env.sodium, identity: _env.identity, now: now);
      return true;
    });
    if (armed == null) return;
    await Outbox.drainStore(_env.stateStore, _env.relay, now: now);
  }

  /// Fold one roster envelope synchronously; when an ACCEPTED departure elects
  /// this device, rotate immediately (§3.6 step 2). Any open invites voided by
  /// a REMOVE are appended to [inviteIdsToBurn] for best-effort relay burn
  /// outside the state transaction.
  GroupKeyring _foldRosterOp(
    PorchState state,
    StoredGroup g,
    OpenedEnvelope env,
    int seq,
    GroupKeyring kr,
    List<String> inviteIdsToBurn,
  ) {
    final op = rosterOpFromEnvelope(env, seq: seq);
    if (op == null) return kr;
    final departedPk = departureOf(op);
    final preRoster = g.roster;
    final wasMember =
        departedPk == null ? false : preRoster.isMember(departedPk);
    g.roster = foldRoster(preRoster, [op]).roster;
    if (departedPk == null || !wasMember) return kr;
    if (g.roster.isMember(departedPk)) return kr; // fold rejected it
    if (op is RemoveOp) {
      // Hostile departure: void outstanding invites atomically and collect
      // their ids for best-effort relay slot burning after the transaction.
      inviteIdsToBurn.addAll(voidOutstandingInvites(g));
    }
    final rotator = electRotator(preRoster, departedPk: departedPk);
    final me = _env.identity.sign.publicKey;
    if (rotator != null &&
        bytesEqual(rotator, me) &&
        !bytesEqual(departedPk, me)) {
      performRotation(_env, state, g);
      return g.keyring();
    }
    return kr;
  }

  PresenceEntry? _myEntryOf(PresenceSnapshot? snap) {
    if (snap == null) return null;
    final myPk = _env.identity.sign.publicKey;
    for (final e in snap.entries) {
      if (bytesEqual(e.memberSignPk, myPk)) return e;
    }
    return null;
  }

  static bool _sameEntry(PresenceEntry? a, PresenceEntry? b) {
    if (a == null || b == null) return a == b;
    return a.issuedAt == b.issuedAt &&
        a.expiresAt == b.expiresAt &&
        a.tag == b.tag &&
        bytesEqual(a.memberSignPk, b.memberSignPk);
  }

  static PresenceSnapshot _withMyEntry(
      PresenceSnapshot folded, PresenceEntry? myEntry, Uint8List myPk) {
    final entries = <PresenceEntry>[
      for (final e in folded.entries)
        if (!bytesEqual(e.memberSignPk, myPk)) e,
      ?myEntry,
    ];
    entries.sort((a, b) {
      final d = b.issuedAt - a.issuedAt;
      if (d != 0) return d;
      return b64(a.memberSignPk).compareTo(b64(b.memberSignPk));
    });
    return PresenceSnapshot(entries: entries, fetchedAt: folded.fetchedAt);
  }

  /// Escrow ingestion (§3.5 step 2 / PRD gate 4): a pinned ESCROW from a
  /// (then-)member makes the invite fulfillable by whoever remains. Any
  /// already-known inviteId (open, granted or voided) blocks re-ingest.
  void _ingestEscrow(StoredGroup g, OpenedEnvelope env) {
    if (!g.roster.isMember(env.senderSignPk)) return;
    final escrow = escrowFromEnvelope(_env.sodium, env);
    if (escrow == null) return;
    if (g.pendingInvites.any((i) => i.inviteId == escrow.inviteId)) return;
    g.pendingInvites.add(PendingInvite(
      inviteId: escrow.inviteId,
      t: escrow.token.t,
      expiresAt: escrow.expiresAt,
      status: InviteStatus.open,
    ));
  }

  void _pruneKeyring(StoredGroup g, int now) {
    final kr = g.keyring();
    final pruned = kr.prune(now);
    if (pruned.keys.length != kr.keys.length) {
      g.keys = StoredEpochKey.listFromKeyring(pruned);
      // Bulletin cursors for channels we can no longer decrypt are dead
      // weight; keep only cursors for keys we still hold.
      final live = {
        for (final ek in pruned.keys) deriveChannelId(_env.sodium, ek.gk),
      };
      g.lastBulletinSeq.removeWhere((chId, _) => !live.contains(chId));
    }
  }

  String _hashOf(Uint8List blob) =>
      b64(_env.sodium.crypto.genericHash(message: blob, outLen: 16));
}
