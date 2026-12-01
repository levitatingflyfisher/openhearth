import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// What a device needs to keep talking to a synced party: which relay hosts it,
/// the symmetric key to decrypt its blobs, an optional host capability token
/// ([adminToken], present only on the hosting device), and per-slot ballot
/// write tokens ([ballotTokens]) so this device can revise its own ballots
/// without letting other participants overwrite them.
class PartySyncInfo {
  const PartySyncInfo({
    required this.baseUrl,
    required this.keyString,
    this.adminToken,
    this.ballotTokens = const {},
  });

  final String baseUrl;
  final String keyString;
  final String? adminToken;
  final Map<String, String> ballotTokens;

  PartySyncInfo copyWith({
    String? baseUrl,
    String? keyString,
    String? adminToken,
    Map<String, String>? ballotTokens,
  }) =>
      PartySyncInfo(
        baseUrl: baseUrl ?? this.baseUrl,
        keyString: keyString ?? this.keyString,
        adminToken: adminToken ?? this.adminToken,
        ballotTokens: ballotTokens ?? this.ballotTokens,
      );

  Map<String, dynamic> toJson() => {
        'baseUrl': baseUrl,
        'keyString': keyString,
        if (adminToken != null) 'adminToken': adminToken,
        if (ballotTokens.isNotEmpty) 'ballotTokens': ballotTokens,
      };

  static PartySyncInfo fromJson(Map<String, dynamic> j) => PartySyncInfo(
        baseUrl: j['baseUrl'] as String,
        keyString: j['keyString'] as String,
        adminToken: j['adminToken'] as String?,
        ballotTokens: Map<String, String>.unmodifiable(
          ((j['ballotTokens'] as Map?) ?? const {}).cast<String, String>(),
        ),
      );
}

/// Per-party relay + key persistence. The key is secret and lives on device
/// (and in share links), never on the relay.
///
/// Persistent groups get their own namespace (`putGroup`/`getGroup`): a
/// long-lived entry per group, held apart from the per-decision party keys.
abstract class PartyKeyStore {
  Future<void> put(String partyId, PartySyncInfo info);
  Future<PartySyncInfo?> get(String partyId);

  /// Store the long-lived sync entry for a persistent group.
  Future<void> putGroup(String groupId, PartySyncInfo info);

  /// The group's long-lived sync entry, or null when this device has none.
  Future<PartySyncInfo?> getGroup(String groupId);

  /// All stored per-party sync entries, keyed by partyId (used by backup).
  Future<Map<String, PartySyncInfo>> listAllParties();

  /// All stored per-group sync entries, keyed by groupId (used by backup).
  Future<Map<String, PartySyncInfo>> listAllGroups();

  /// Replace all party and group sync entries atomically (used by backup
  /// restore). Must not touch unrelated secure-storage entries.
  Future<void> replaceAll({
    required Map<String, PartySyncInfo> parties,
    required Map<String, PartySyncInfo> groups,
  });
}

/// Secure-storage backed store (production). Keys sit in the platform keystore.
class SecurePartyKeyStore implements PartyKeyStore {
  SecurePartyKeyStore([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _storage;

  static const _partyPrefix = 'reckon.party_key.';
  static const _groupPrefix = 'reckon.group_key.';

  String _k(String partyId) => '$_partyPrefix$partyId';
  String _g(String groupId) => '$_groupPrefix$groupId';

  @override
  Future<void> put(String partyId, PartySyncInfo info) =>
      _storage.write(key: _k(partyId), value: jsonEncode(info.toJson()));

  @override
  Future<PartySyncInfo?> get(String partyId) => _read(_k(partyId));

  @override
  Future<void> putGroup(String groupId, PartySyncInfo info) =>
      _storage.write(key: _g(groupId), value: jsonEncode(info.toJson()));

  @override
  Future<PartySyncInfo?> getGroup(String groupId) => _read(_g(groupId));

  @override
  Future<Map<String, PartySyncInfo>> listAllParties() =>
      _listByPrefix(_partyPrefix);

  @override
  Future<Map<String, PartySyncInfo>> listAllGroups() =>
      _listByPrefix(_groupPrefix);

  @override
  Future<void> replaceAll({
    required Map<String, PartySyncInfo> parties,
    required Map<String, PartySyncInfo> groups,
  }) async {
    final all = await _storage.readAll();
    final keepKeys = <String>{
      for (final id in parties.keys) _k(id),
      for (final id in groups.keys) _g(id),
    };
    for (final k in all.keys.toList()) {
      final isManaged =
          k.startsWith(_partyPrefix) || k.startsWith(_groupPrefix);
      if (isManaged && !keepKeys.contains(k)) {
        await _storage.delete(key: k);
      }
    }
    for (final e in parties.entries) {
      await put(e.key, e.value);
    }
    for (final e in groups.entries) {
      await putGroup(e.key, e.value);
    }
  }

  Future<Map<String, PartySyncInfo>> _listByPrefix(String prefix) async {
    final all = await _storage.readAll();
    final result = <String, PartySyncInfo>{};
    for (final e in all.entries) {
      if (!e.key.startsWith(prefix)) continue;
      final id = e.key.substring(prefix.length);
      try {
        result[id] = PartySyncInfo.fromJson(
          jsonDecode(e.value) as Map<String, dynamic>,
        );
      } catch (_) {
        // Ignore malformed entries rather than aborting backup.
      }
    }
    return result;
  }

  Future<PartySyncInfo?> _read(String key) async {
    final raw = await _storage.read(key: key);
    if (raw == null) return null;
    return PartySyncInfo.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }
}

/// In-memory store for tests.
class InMemoryPartyKeyStore implements PartyKeyStore {
  final Map<String, PartySyncInfo> _parties = {};
  final Map<String, PartySyncInfo> _groups = {};

  @override
  Future<void> put(String partyId, PartySyncInfo info) async =>
      _parties[partyId] = info;

  @override
  Future<PartySyncInfo?> get(String partyId) async => _parties[partyId];

  @override
  Future<void> putGroup(String groupId, PartySyncInfo info) async =>
      _groups[groupId] = info;

  @override
  Future<PartySyncInfo?> getGroup(String groupId) async => _groups[groupId];

  @override
  Future<Map<String, PartySyncInfo>> listAllParties() async =>
      Map.of(_parties);

  @override
  Future<Map<String, PartySyncInfo>> listAllGroups() async => Map.of(_groups);

  @override
  Future<void> replaceAll({
    required Map<String, PartySyncInfo> parties,
    required Map<String, PartySyncInfo> groups,
  }) async {
    _parties
      ..clear()
      ..addAll(parties);
    _groups
      ..clear()
      ..addAll(groups);
  }
}
