/// Drives hosting a party on the local network from the creator's device:
/// binds a [LanPartyHost], delegates party/ballot publishing and snapshot
/// merging to [PartySyncService] over a local [PartyBlobStoreRelay], and
/// returns the `lan://` join link. Mobile/desktop only (`dart:io`).
library;

import 'dart:io';
import 'dart:typed_data';

import '../../data/local_party_repository.dart';
import '../../domain/repositories/group_repository.dart';
import '../party_key_store.dart';
import '../party_sync_service.dart';
import 'channel_relay.dart';
import 'lan_party_host.dart';

/// What the UI needs to invite others: the link (also rendered as a QR) and the
/// address peers connect to.
class HostedLanParty {
  const HostedLanParty(
      {required this.joinLink, required this.address, required this.port});
  final String joinLink;
  final String address;
  final int port;
}

class LanHostController {
  LanHostController(this._local, this._keys, this._groups);

  final LocalPartyRepository _local;
  final PartyKeyStore _keys;
  final GroupRepository _groups;

  LanPartyHost? _host;
  PartyBlobStoreRelay? _storeRelay;
  PartySyncService? _sync;
  String? _partyId;

  /// The blob already folded in for each wire ballot id. The host store hands
  /// back the same object until a peer re-submits that id, so an identity match
  /// means there is nothing new to decrypt or write.
  final _merged = <String, Uint8List>{};

  bool get isHosting => _host != null;
  int get peerCount => _host?.peerCount ?? 0;

  /// Start hosting [partyId] on the LAN. Delegates encryption, pre-share ballot
  /// seeding, and key persistence to [PartySyncService] over the host's
  /// in-process [PartyBlobStoreRelay].
  Future<HostedLanParty> start(String partyId) async {
    if (_host != null) throw StateError('Already hosting a party');
    final party = await _local.getParty(partyId);
    if (party == null) throw StateError('No local party “$partyId” to host');

    final store = PartyBlobStore();
    final storeRelay = PartyBlobStoreRelay(store);
    final sync = PartySyncService(
      local: _local,
      keys: _keys,
      relayFor: (_) async => storeRelay,
      groups: _groups,
    );

    final address = await _lanAddress();
    final host = await LanPartyHost.startWithStore(store: store);
    final baseUrl = 'lan://$address:${host.port}';

    try {
      final joinLink = await sync.sharePartyToRelay(
        partyId,
        relay: storeRelay,
        relayBaseUrl: baseUrl,
      );
      _host = host;
      _storeRelay = storeRelay;
      _sync = sync;
      _partyId = partyId;
      return HostedLanParty(
        joinLink: joinLink,
        address: address,
        port: host.port,
      );
    } catch (_) {
      await host.stop();
      await sync.dispose();
      rethrow;
    }
  }

  /// Decrypt ballots peers submitted and merge them into the local store via
  /// [PartySyncService]. Ballots already merged are skipped, so a poll with no
  /// new votes does no decrypting and no database writes. Returns how many
  /// ballots were merged.
  Future<int> syncToLocal() async {
    final relay = _storeRelay;
    final sync = _sync;
    final id = _partyId;
    if (relay == null || sync == null || id == null) return 0;
    return sync.pullFromRelay(id, relay: relay, seenBlobs: _merged);
  }

  Future<void> stop() async {
    await _host?.stop();
    await _sync?.dispose();
    _host = null;
    _storeRelay = null;
    _sync = null;
    _partyId = null;
    _merged.clear();
  }

  /// First non-loopback IPv4 address, so LAN peers can reach the host. Falls
  /// back to loopback (useful in tests / single-device).
  static Future<String> _lanAddress() async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    for (final iface in interfaces) {
      for (final addr in iface.addresses) {
        if (!addr.isLoopback) return addr.address;
      }
    }
    return InternetAddress.loopbackIPv4.address;
  }
}
