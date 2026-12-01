import 'dart:typed_data';

/// An opaque encrypted object stored or transferred through a [CourierTransport].
///
/// Transport plugins only see ciphertext [bytes], content hashes, and opaque
/// sort keys. Plaintext household records never cross the transport boundary.
class CourierObject {
  CourierObject({
    required this.key,
    required Uint8List bytes,
    String? sortKey,
    this.sha256Hex,
    this.contentType = 'application/octet-stream',
    this.createdAtMs = 0,
    Map<String, String> metadata = const {},
  }) : bytes = Uint8List.fromList(bytes),
       sortKey = sortKey ?? key,
       metadata = Map.unmodifiable(metadata);

  final String key;
  final String sortKey;
  final Uint8List bytes;
  final String? sha256Hex;
  final String contentType;
  final int createdAtMs;
  final Map<String, String> metadata;
}

/// Summary returned by [CourierTransport.put].
class CourierPutResult {
  const CourierPutResult({
    required this.key,
    required this.sha256Hex,
    required this.bytesWritten,
    required this.dedupHit,
    required this.transportId,
  });

  final String key;
  final String sha256Hex;
  final int bytesWritten;
  final bool dedupHit;
  final String transportId;
}

/// Negentropy-friendly lexicographic range listing returned by
/// [CourierTransport.listRange].
class CourierRangeListing {
  const CourierRangeListing({
    required this.lower,
    required this.upper,
    required this.keys,
    required this.xorFingerprintHex,
    this.truncated = false,
  });

  final String lower;
  final String upper;
  final List<String> keys;
  final String xorFingerprintHex;
  final bool truncated;

  int get count => keys.length;
}

/// Event emitted by [CourierTransport.watch] when encrypted objects arrive.
enum CourierWatchEventKind { put, syncHint }

class CourierWatchEvent {
  const CourierWatchEvent({
    required this.kind,
    required this.namespace,
    required this.key,
    required this.timestampMs,
    this.sha256Hex,
  });

  final CourierWatchEventKind kind;
  final String namespace;
  final String key;
  final int timestampMs;
  final String? sha256Hex;
}

/// Minimal universal 4-method transport plugin interface for OpenHearth Courier.
///
/// Every transport plugin (Blind Mailbox, LocalSend v2 LAN, Blossom BUD-01/02
/// Relay, or Folder Bridge for S3/WebDAV/USB/Syncthing/Stove rclone mounts)
/// implements only four verbs over opaque ciphertext objects:
///
/// 1. [put]       Store an encrypted object in [namespace].
/// 2. [get]       Fetch an encrypted object by [key] from [namespace].
/// 3. [listRange] Enumerate sorted keys and compute a Negentropy XOR fingerprint
///                over `[lower, upper]`.
/// 4. [watch]     Observe incoming encrypted object notifications in [namespace].
abstract class CourierTransport {
  String get id;
  String get displayName;

  /// True when this transport operates without outbound internet sockets
  /// (for example [FolderBridgeTransport] on local storage or USB/Syncthing).
  bool get supportsOfflineGhostMode => false;

  Future<CourierPutResult> put(String namespace, CourierObject object);

  Future<CourierObject?> get(String namespace, String key);

  Future<CourierRangeListing> listRange(
    String namespace, {
    String lower = '',
    String upper = '~',
    int? limit,
  });

  Stream<CourierWatchEvent> watch(String namespace);

  Future<void> close() async {}
}
