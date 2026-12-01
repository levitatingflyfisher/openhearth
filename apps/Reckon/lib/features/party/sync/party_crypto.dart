import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../domain/entities/ballot.dart';

/// On-device authenticated encryption for ReckonParty sync (AES-GCM-256).
///
/// The party key never leaves the device except inside a share link's URL
/// fragment (see `party_link.dart`), which is never sent to a server. The relay
/// therefore only ever holds ciphertext it cannot read.
class PartyCrypto {
  PartyCrypto(this._key);

  /// Build from a base64url key string (as carried in a join link).
  factory PartyCrypto.fromKeyString(String keyB64) =>
      PartyCrypto(SecretKey(base64Url.decode(_pad(keyB64))));

  final SecretKey _key;

  static final AesGcm _algo = AesGcm.with256bits();
  static final Hmac _hmac = Hmac.sha256();
  static const _nonceLen = 12;
  static const _macLen = 16;

  /// Generate a fresh random party key and its base64url string form.
  static Future<({PartyCrypto crypto, String keyString})> generate() async {
    final key = await _algo.newSecretKey();
    final bytes = await key.extractBytes();
    return (
      crypto: PartyCrypto(key),
      keyString: base64Url.encode(bytes).replaceAll('=', ''),
    );
  }

  /// Generate a 256-bit random capability token (base64url, unpadded) for
  /// relay host admin or per-ballot write authorization.
  static String generateToken() {
    final rng = Random.secure();
    final bytes = Uint8List.fromList(
      List<int>.generate(32, (_) => rng.nextInt(256)),
    );
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Explicit AEAD Associated Data binding a party ciphertext to its party id.
  static List<int> partyAad(String partyId) =>
      utf8.encode('reckon/v1|party|$partyId');

  /// Explicit AEAD Associated Data binding a ballot ciphertext to its party id
  /// and wire ballot slot id.
  static List<int> ballotAad(String partyId, String ballotId) =>
      utf8.encode('reckon/v1|ballot|$partyId|$ballotId');

  /// Deterministic wire ballot slot id for [ballot] in [partyId].
  ///
  /// For attributed group ballots, computes HMAC-SHA256(partyKey,
  /// `reckon/v1|ballot-slot|<partyId>|<memberId>`) so re-votes overwrite the
  /// voter's single slot atomically without leaking [memberId] to the relay.
  /// Anonymous ballots retain their random [Ballot.id].
  Future<String> wireBallotId({
    required String partyId,
    required Ballot ballot,
  }) async {
    final memberId = ballot.memberId;
    if (memberId == null) return ballot.id;
    return wireBallotIdForMember(partyId: partyId, memberId: memberId);
  }

  /// Compute the deterministic wire ballot slot id for [memberId] in [partyId].
  Future<String> wireBallotIdForMember({
    required String partyId,
    required String memberId,
  }) async {
    final mac = await _hmac.calculateMac(
      utf8.encode('reckon/v1|ballot-slot|$partyId|$memberId'),
      secretKey: _key,
    );
    return base64Url.encode(mac.bytes).replaceAll('=', '');
  }

  /// Encrypt a party JSON object bound to [partyId] via explicit AEAD AAD.
  Future<Uint8List> encryptParty(String partyId, Map<String, dynamic> data) =>
      encryptJson(data, aad: partyAad(partyId));

  /// Decrypt a party JSON object, verifying its AEAD AAD matches [partyId].
  Future<Map<String, dynamic>> decryptParty(String partyId, Uint8List blob) =>
      decryptJson(blob, aad: partyAad(partyId));

  /// Encrypt a ballot JSON object bound to ([partyId], [ballotId]) via AEAD AAD.
  Future<Uint8List> encryptBallot(
    String partyId,
    String ballotId,
    Map<String, dynamic> data,
  ) =>
      encryptJson(data, aad: ballotAad(partyId, ballotId));

  /// Decrypt a ballot JSON object, verifying its AEAD AAD matches
  /// ([partyId], [ballotId]).
  Future<Map<String, dynamic>> decryptBallot(
    String partyId,
    String ballotId,
    Uint8List blob,
  ) =>
      decryptJson(blob, aad: ballotAad(partyId, ballotId));

  /// Encrypt a JSON object into a self-contained blob (nonce + ciphertext + mac)
  /// with optional AEAD [aad].
  Future<Uint8List> encryptJson(
    Map<String, dynamic> data, {
    List<int> aad = const [],
  }) async {
    final clear = utf8.encode(jsonEncode(data));
    final box = await _algo.encrypt(clear, secretKey: _key, aad: aad);
    return Uint8List.fromList(box.concatenation());
  }

  /// Decrypt a blob produced by [encryptJson]. Throws if the key is wrong,
  /// [aad] mismatches, or the blob was tampered with.
  Future<Map<String, dynamic>> decryptJson(
    Uint8List blob, {
    List<int> aad = const [],
  }) async {
    final box = SecretBox.fromConcatenation(
      blob,
      nonceLength: _nonceLen,
      macLength: _macLen,
    );
    final clear = await _algo.decrypt(box, secretKey: _key, aad: aad);
    return jsonDecode(utf8.decode(clear)) as Map<String, dynamic>;
  }

  static String _pad(String b64) {
    final mod = b64.length % 4;
    return mod == 0 ? b64 : b64 + '=' * (4 - mod);
  }
}
