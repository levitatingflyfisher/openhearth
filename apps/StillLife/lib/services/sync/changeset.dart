import 'dart:convert';

/// The payload exchanged between two Still Life nodes during a sync.
class SyncChangeset {
  /// Version of the payload semantics:
  /// - v1: legacy JSON-export shape (decimal dollar strings/doubles, no media hashes).
  /// - v2: typed integer-cent money fields, `deletedWithItemAt` cascade markers,
  ///       canonical `receipts -> items` ordering, and content-addressed
  ///       `mediaHash` / `mediaSize` descriptors on photo and receipt rows.
  ///
  /// Distinct from `SyncCodec.protocolVersion`, which covers only the crypto wire.
  /// Bumping this ensures older peers fail closed instead of misreading cents
  /// as dollars or creating hollow media rows.
  static const int currentPayloadSchemaVersion = 2;

  final String senderNodeId;
  final String senderHlc;
  final Map<String, dynamic> data;
  final int payloadSchemaVersion;

  const SyncChangeset({
    required this.senderNodeId,
    required this.senderHlc,
    required this.data,
    this.payloadSchemaVersion = currentPayloadSchemaVersion,
  });

  Map<String, dynamic> toJson() => {
    'senderNodeId': senderNodeId,
    'senderHlc': senderHlc,
    'data': data,
    'payloadSchemaVersion': payloadSchemaVersion,
  };

  factory SyncChangeset.fromJson(Map<String, dynamic> json) => SyncChangeset(
    senderNodeId: json['senderNodeId'] as String? ?? '',
    senderHlc: json['senderHlc'] as String? ?? '',
    data: json['data'] as Map<String, dynamic>? ?? {},
    payloadSchemaVersion: json['payloadSchemaVersion'] as int? ?? 1,
  );

  String toJsonString() => const JsonEncoder().convert(toJson());

  factory SyncChangeset.fromJsonString(String s) =>
      SyncChangeset.fromJson(json.decode(s) as Map<String, dynamic>);
}
