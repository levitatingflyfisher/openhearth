import 'dart:typed_data';

/// An opaque encrypted object stored or transferred through a
/// [MailboxRelayTransport].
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

/// Summary returned by [MailboxRelayTransport.put].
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
/// [MailboxRelayTransport.listRange].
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

/// Event emitted by [MailboxRelayTransport.watch] when encrypted objects arrive.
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

/// Stateful, range-reconcilable encrypted KV mailbox contract for Courier
/// blind relays ([BlindMailboxCourierTransport]) and offline folder bridges
/// ([FolderBridgeTransport]).
///
/// Content-addressed blob stores (Blossom) and one-shot peer transfers
/// (LocalSend v2) intentionally do NOT implement this interface; see
/// [ContentBlobStore] and [PeerTransferTransport].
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

/// Canonical alias emphasizing the stateful mailbox capability contract.
typedef MailboxRelayTransport = CourierTransport;

/// Result of uploading an immutable content-addressed blob to a
/// [ContentBlobStore].
class ContentBlobPutResult {
  const ContentBlobPutResult({
    required this.sha256Hex,
    required this.bytesWritten,
    required this.dedupHit,
    required this.url,
    required this.storeId,
  });

  final String sha256Hex;
  final int bytesWritten;
  final bool dedupHit;
  final String url;
  final String storeId;
}

/// Capability contract for immutable content-addressed blob storage such as
/// standard BUD-01/BUD-02 Blossom HTTP servers.
abstract class ContentBlobStore {
  String get id;
  String get displayName;

  /// Uploads raw encrypted [bytes], returning its verified SHA-256 descriptor.
  Future<ContentBlobPutResult> putBlob(
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
  });

  /// Downloads and SHA-256-verifies a blob by its lowercase hex [sha256Hex].
  Future<Uint8List?> getBlob(String sha256Hex);

  Future<void> close() async {}
}

/// Result of pushing a single bundle to a peer over [PeerTransferTransport].
class PeerTransferResult {
  const PeerTransferResult({
    required this.fileId,
    required this.fileName,
    required this.sha256Hex,
    required this.bytesSent,
    required this.transportId,
  });

  final String fileId;
  final String fileName;
  final String sha256Hex;
  final int bytesSent;
  final String transportId;
}

/// Capability contract for one-shot interactive peer file push protocols such
/// as LocalSend v2.1 over local Wi-Fi.
abstract class PeerTransferTransport {
  String get id;
  String get displayName;

  /// Pushes one self-contained encrypted bundle to the remote peer.
  Future<PeerTransferResult> pushBundle({
    required String fileId,
    required String fileName,
    required Uint8List bytes,
    String fileType = 'application/octet-stream',
  });

  Future<void> close() async {}
}
