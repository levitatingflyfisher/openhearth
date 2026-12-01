import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'canonical_json.dart';
import 'hearth_key.dart';

/// Default Ente-aligned 4 MiB streaming AEAD chunk size.
const int kMediaChunkSize = 4 * 1024 * 1024;

/// Capability scopes for per-album cryptographic sharing.
enum AlbumScope {
  readOnlyFrame('read_only_frame'),
  voiceChain('voice_chain'),
  fullFamily('full_family');

  const AlbumScope(this.wireValue);
  final String wireValue;

  static AlbumScope fromWire(String value) => AlbumScope.values.firstWhere(
    (s) => s.wireValue == value,
    orElse: () => throw ArgumentError('Unknown album scope: $value'),
  );
}

/// Independent per-album capability key (e.g. Grandma's Picture Frame or
/// Async Voice/Audio Chain) isolated from Glean ledgers and Folio documents.
class AlbumCapabilityKey {
  AlbumCapabilityKey({
    required this.albumId,
    required this.scope,
    required this.label,
    required Uint8List albumKeyBytes,
    required this.writeToken,
  }) : albumKeyBytes = Uint8List.fromList(albumKeyBytes) {
    if (albumKeyBytes.length != 32) {
      throw ArgumentError('Album key must be exactly 32 bytes');
    }
  }

  final String albumId;
  final AlbumScope scope;
  final String label;
  final Uint8List albumKeyBytes;
  final String? writeToken;

  bool get readOnly => scope == AlbumScope.readOnlyFrame;

  static final _hmac = Hmac.sha256();
  static final _aesGcm = AesGcm.with256bits();
  static final _rng = Random.secure();

  static Future<AlbumCapabilityKey> create({
    required String albumId,
    required AlbumScope scope,
    required String label,
    Uint8List? albumKeyOverride,
  }) async {
    final keyBytes = albumKeyOverride ?? _randomBytes(32);
    String? writeToken;
    if (scope != AlbumScope.readOnlyFrame) {
      final mac = await _hmac.calculateMac(
        utf8.encode('courier-v2-album-write|$albumId|${scope.wireValue}'),
        secretKey: SecretKey(keyBytes),
      );
      writeToken = bytesToHex(mac.bytes);
    }
    return AlbumCapabilityKey(
      albumId: albumId,
      scope: scope,
      label: label,
      albumKeyBytes: keyBytes,
      writeToken: writeToken,
    );
  }

  String toCapabilityFragment() {
    final params = <String, String>{
      'v': '2',
      'cap': 'album',
      'aid': albumId,
      'sc': scope.wireValue,
      'ak': bytesToBase64UrlNoPad(albumKeyBytes),
      'lbl': label,
    };
    return '#${Uri(queryParameters: params).query}';
  }

  static AlbumCapabilityKey? parseCapabilityFragment(String hashStr) {
    final clean = hashStr.startsWith('#') ? hashStr.substring(1) : hashStr;
    final params = Uri.splitQueryString(clean);
    if (params['v'] != '2' || params['cap'] != 'album') return null;
    final ak = params['ak'];
    final aid = params['aid'];
    if (ak == null || ak.isEmpty || aid == null || aid.isEmpty) return null;
    final scope = AlbumScope.fromWire(params['sc'] ?? 'read_only_frame');
    return AlbumCapabilityKey(
      albumId: aid,
      scope: scope,
      label: params['lbl'] ?? '',
      albumKeyBytes: base64UrlDecodeNoPad(ak),
      writeToken: null,
    );
  }

  Future<WrappedFileKey> wrapFileKey({
    required String fileId,
    required Uint8List fileKeyBytes,
    Uint8List? nonceOverride,
  }) async {
    if (fileKeyBytes.length != 32) {
      throw ArgumentError('file_key must be exactly 32 bytes');
    }
    final nonce = nonceOverride ?? _randomBytes(12);
    final aad = utf8.encode(
      'courier-v2|album-wrap|$albumId|${scope.wireValue}|$fileId',
    );
    final box = await _aesGcm.encrypt(
      fileKeyBytes,
      secretKey: SecretKey(albumKeyBytes),
      nonce: nonce,
      aad: aad,
    );
    final ctAndTag = Uint8List(box.cipherText.length + box.mac.bytes.length);
    ctAndTag.setRange(0, box.cipherText.length, box.cipherText);
    ctAndTag.setRange(box.cipherText.length, ctAndTag.length, box.mac.bytes);
    return WrappedFileKey(
      albumId: albumId,
      scope: scope,
      fileId: fileId,
      nonceB64: base64Encode(nonce),
      wrappedKeyB64: base64Encode(ctAndTag),
    );
  }

  Future<Uint8List> unwrapFileKey(WrappedFileKey record) async {
    if (record.albumId != albumId || record.scope != scope) {
      throw StateError('Album capability scope or album_id mismatch');
    }
    final nonce = base64Decode(record.nonceB64);
    final ctAndTag = base64Decode(record.wrappedKeyB64);
    if (ctAndTag.length < 16) {
      throw const FormatException('Wrapped file key too short');
    }
    final ct = ctAndTag.sublist(0, ctAndTag.length - 16);
    final mac = Mac(ctAndTag.sublist(ctAndTag.length - 16));
    final aad = utf8.encode(
      'courier-v2|album-wrap|$albumId|${scope.wireValue}|${record.fileId}',
    );
    final plain = await _aesGcm.decrypt(
      SecretBox(ct, nonce: nonce, mac: mac),
      secretKey: SecretKey(albumKeyBytes),
      aad: aad,
    );
    return Uint8List.fromList(plain);
  }

  static Uint8List _randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = _rng.nextInt(256);
    }
    return out;
  }
}

class WrappedFileKey {
  const WrappedFileKey({
    required this.albumId,
    required this.scope,
    required this.fileId,
    required this.nonceB64,
    required this.wrappedKeyB64,
  });

  final String albumId;
  final AlbumScope scope;
  final String fileId;
  final String nonceB64;
  final String wrappedKeyB64;

  Map<String, Object?> toJson() => {
    'album_id': albumId,
    'scope': scope.wireValue,
    'file_id': fileId,
    'nonce_b64': nonceB64,
    'wrapped_key_b64': wrappedKeyB64,
  };

  factory WrappedFileKey.fromJson(Map<String, dynamic> json) => WrappedFileKey(
    albumId: json['album_id'] as String,
    scope: AlbumScope.fromWire(json['scope'] as String),
    fileId: json['file_id'] as String,
    nonceB64: json['nonce_b64'] as String,
    wrappedKeyB64: json['wrapped_key_b64'] as String,
  );
}

class EncryptedThumbnail {
  const EncryptedThumbnail({
    required this.thumbDedupId,
    required this.plainBytes,
    required this.nonceB64,
    required this.ciphertextB64,
  });

  final String thumbDedupId;
  final int plainBytes;
  final String nonceB64;
  final String ciphertextB64;

  factory EncryptedThumbnail.fromJson(Map<String, dynamic> json) =>
      EncryptedThumbnail(
        thumbDedupId: json['thumb_dedup_id'] as String,
        plainBytes: (json['plain_bytes'] as num).toInt(),
        nonceB64: json['nonce_b64'] as String,
        ciphertextB64: json['ciphertext_b64'] as String,
      );
}

class EncryptedMediaChunk {
  const EncryptedMediaChunk({
    required this.index,
    required this.isFinal,
    required this.dedupId,
    required this.plainBytes,
    required this.ciphertext,
  });

  final int index;
  final bool isFinal;
  final String dedupId;
  final int plainBytes;
  final Uint8List ciphertext;
}

class MediaManifest {
  const MediaManifest({
    required this.fileId,
    required this.mimeType,
    required this.totalBytes,
    required this.chunkSize,
    required this.chunkCount,
    required this.baseNonceB64,
    required this.chunkDedupIds,
    required this.hasThumbnail,
    this.thumbDedupId,
  });

  final String fileId;
  final String mimeType;
  final int totalBytes;
  final int chunkSize;
  final int chunkCount;
  final String baseNonceB64;
  final List<String> chunkDedupIds;
  final bool hasThumbnail;
  final String? thumbDedupId;

  Map<String, Object?> toJson() => {
    'v': 2,
    'file_id': fileId,
    'mime_type': mimeType,
    'total_bytes': totalBytes,
    'chunk_size': chunkSize,
    'chunk_count': chunkCount,
    'base_nonce_b64': baseNonceB64,
    'chunk_dedup_ids': chunkDedupIds,
    'has_thumbnail': hasThumbnail,
    'thumb_dedup_id': thumbDedupId,
  };

  factory MediaManifest.fromJson(Map<String, dynamic> json) => MediaManifest(
    fileId: json['file_id'] as String,
    mimeType: json['mime_type'] as String,
    totalBytes: (json['total_bytes'] as num).toInt(),
    chunkSize: (json['chunk_size'] as num).toInt(),
    chunkCount: (json['chunk_count'] as num).toInt(),
    baseNonceB64: json['base_nonce_b64'] as String,
    chunkDedupIds: (json['chunk_dedup_ids'] as List<dynamic>).cast<String>(),
    hasThumbnail: json['has_thumbnail'] as bool? ?? false,
    thumbDedupId: json['thumb_dedup_id'] as String?,
  );
}

class EncryptedMediaAsset {
  const EncryptedMediaAsset({
    required this.fileKeyBytes,
    required this.manifest,
    required this.chunks,
    this.encryptedThumbnail,
  });

  final Uint8List fileKeyBytes;
  final MediaManifest manifest;
  final List<EncryptedMediaChunk> chunks;
  final EncryptedThumbnail? encryptedThumbnail;
}

class SeekDecryptionResult {
  const SeekDecryptionResult({
    required this.bytes,
    required this.decryptedChunkIndices,
  });

  final Uint8List bytes;
  final List<int> decryptedChunkIndices;
}

class UploadSummary {
  const UploadSummary({
    required this.complete,
    required this.uploadedChunks,
    required this.dedupHits,
    required this.totalChunks,
  });

  final bool complete;
  final int uploadedChunks;
  final int dedupHits;
  final int totalChunks;
}

/// Implements Ente's 4 E2EE Media Patterns with byte-for-byte JS WebCrypto parity.
class MediaVault {
  static final _hmac = Hmac.sha256();
  static final _aesGcm = AesGcm.with256bits();
  static final _rng = Random.secure();

  static Uint8List deriveChunkNonce(Uint8List baseNonce, int chunkIndex) {
    if (baseNonce.length != 12) {
      throw ArgumentError('Base nonce must be 12 bytes');
    }
    final out = Uint8List.fromList(baseNonce);
    final bd = ByteData.sublistView(out);
    final hi = (chunkIndex >> 32) & 0xffffffff;
    final lo = chunkIndex & 0xffffffff;
    bd.setUint32(4, bd.getUint32(4, Endian.big) ^ hi, Endian.big);
    bd.setUint32(8, bd.getUint32(8, Endian.big) ^ lo, Endian.big);
    return out;
  }

  static List<int> makeChunkAad(String fileId, int chunkIndex, bool isFinal) =>
      utf8.encode(
        'courier-v2|media|$fileId|chunk|$chunkIndex|final=${isFinal ? 1 : 0}',
      );

  static List<int> makeThumbAad(String fileId) =>
      utf8.encode('courier-v2|thumb|$fileId');

  static Future<String> computeFamilyDedupId(
    Uint8List familyBlobDedupKeyBytes,
    Uint8List plaintextChunk,
  ) async {
    final mac = await _hmac.calculateMac(
      plaintextChunk,
      secretKey: SecretKey(familyBlobDedupKeyBytes),
    );
    return bytesToHex(mac.bytes);
  }

  static Future<EncryptedMediaAsset> encryptAsset({
    required HearthKey familyKey,
    required String fileId,
    required String mimeType,
    required Uint8List mediaBytes,
    Uint8List? thumbnailBytes,
    int chunkSize = kMediaChunkSize,
    Uint8List? fileKeyOverride,
    Uint8List? baseNonceOverride,
    Uint8List? thumbNonceOverride,
  }) async {
    final epochKeys = await familyKey.deriveEpoch(1);
    final fileKeyBytes = fileKeyOverride ?? _randomBytes(32);
    final baseNonce = baseNonceOverride ?? _randomBytes(12);
    final secretKey = SecretKey(fileKeyBytes);

    EncryptedThumbnail? encThumb;
    if (thumbnailBytes != null && thumbnailBytes.isNotEmpty) {
      final thumbNonce = thumbNonceOverride ?? _randomBytes(12);
      final thumbDedupId = await computeFamilyDedupId(
        epochKeys.blobDedupKeyBytes,
        thumbnailBytes,
      );
      final box = await _aesGcm.encrypt(
        thumbnailBytes,
        secretKey: secretKey,
        nonce: thumbNonce,
        aad: makeThumbAad(fileId),
      );
      final ctAndTag = Uint8List(box.cipherText.length + box.mac.bytes.length);
      ctAndTag.setRange(0, box.cipherText.length, box.cipherText);
      ctAndTag.setRange(box.cipherText.length, ctAndTag.length, box.mac.bytes);
      encThumb = EncryptedThumbnail(
        thumbDedupId: thumbDedupId,
        plainBytes: thumbnailBytes.length,
        nonceB64: base64Encode(thumbNonce),
        ciphertextB64: base64Encode(ctAndTag),
      );
    }

    final chunkCount = mediaBytes.isEmpty
        ? 1
        : (mediaBytes.length + chunkSize - 1) ~/ chunkSize;
    final chunks = <EncryptedMediaChunk>[];
    for (var i = 0; i < chunkCount; i++) {
      final start = i * chunkSize;
      final end = min(mediaBytes.length, start + chunkSize);
      final slice = Uint8List.sublistView(mediaBytes, start, end);
      final isFinal = i == chunkCount - 1;
      final dedupId = await computeFamilyDedupId(
        epochKeys.blobDedupKeyBytes,
        slice,
      );
      final nonce = deriveChunkNonce(baseNonce, i);
      final box = await _aesGcm.encrypt(
        slice,
        secretKey: secretKey,
        nonce: nonce,
        aad: makeChunkAad(fileId, i, isFinal),
      );
      final ctAndTag = Uint8List(box.cipherText.length + box.mac.bytes.length);
      ctAndTag.setRange(0, box.cipherText.length, box.cipherText);
      ctAndTag.setRange(box.cipherText.length, ctAndTag.length, box.mac.bytes);
      chunks.add(
        EncryptedMediaChunk(
          index: i,
          isFinal: isFinal,
          dedupId: dedupId,
          plainBytes: slice.length,
          ciphertext: ctAndTag,
        ),
      );
    }

    final manifest = MediaManifest(
      fileId: fileId,
      mimeType: mimeType,
      totalBytes: mediaBytes.length,
      chunkSize: chunkSize,
      chunkCount: chunkCount,
      baseNonceB64: base64Encode(baseNonce),
      chunkDedupIds: chunks.map((c) => c.dedupId).toList(),
      hasThumbnail: encThumb != null,
      thumbDedupId: encThumb?.thumbDedupId,
    );

    return EncryptedMediaAsset(
      fileKeyBytes: fileKeyBytes,
      manifest: manifest,
      chunks: chunks,
      encryptedThumbnail: encThumb,
    );
  }

  static Future<Uint8List> decryptThumbnail({
    required Uint8List fileKeyBytes,
    required String fileId,
    required EncryptedThumbnail thumbnail,
  }) async {
    final nonce = base64Decode(thumbnail.nonceB64);
    final ctAndTag = base64Decode(thumbnail.ciphertextB64);
    if (ctAndTag.length < 16) {
      throw const FormatException('Encrypted thumbnail too short');
    }
    final ct = ctAndTag.sublist(0, ctAndTag.length - 16);
    final mac = Mac(ctAndTag.sublist(ctAndTag.length - 16));
    final plain = await _aesGcm.decrypt(
      SecretBox(ct, nonce: nonce, mac: mac),
      secretKey: SecretKey(fileKeyBytes),
      aad: makeThumbAad(fileId),
    );
    return Uint8List.fromList(plain);
  }

  static Future<Uint8List> decryptChunk({
    required Uint8List fileKeyBytes,
    required String fileId,
    required Uint8List baseNonce,
    required int chunkIndex,
    required bool isFinal,
    required Uint8List ciphertext,
  }) async {
    if (ciphertext.length < 16) {
      throw const FormatException('Encrypted chunk too short');
    }
    final ct = ciphertext.sublist(0, ciphertext.length - 16);
    final mac = Mac(ciphertext.sublist(ciphertext.length - 16));
    final plain = await _aesGcm.decrypt(
      SecretBox(ct, nonce: deriveChunkNonce(baseNonce, chunkIndex), mac: mac),
      secretKey: SecretKey(fileKeyBytes),
      aad: makeChunkAad(fileId, chunkIndex, isFinal),
    );
    return Uint8List.fromList(plain);
  }

  /// Random-access streaming byte-range decryptor:
  /// Seeking inside a 4K video fetches and decrypts ONLY the 4 MiB chunks
  /// covering `[offset, offset + length)`.
  static Future<SeekDecryptionResult> decryptByteRange({
    required Uint8List fileKeyBytes,
    required MediaManifest manifest,
    required Future<Uint8List> Function(int chunkIndex) fetchChunkByIndex,
    required int offset,
    required int length,
  }) async {
    if (offset < 0 || length < 0 || offset + length > manifest.totalBytes) {
      throw RangeError('Requested byte range out of bounds');
    }
    if (length == 0) {
      return SeekDecryptionResult(
        bytes: Uint8List(0),
        decryptedChunkIndices: const [],
      );
    }
    final baseNonce = Uint8List.fromList(base64Decode(manifest.baseNonceB64));
    final firstChunk = offset ~/ manifest.chunkSize;
    final lastChunk = (offset + length - 1) ~/ manifest.chunkSize;
    final out = BytesBuilder(copy: false);
    final indices = <int>[];

    for (var i = firstChunk; i <= lastChunk; i++) {
      final ct = await fetchChunkByIndex(i);
      final plainChunk = await decryptChunk(
        fileKeyBytes: fileKeyBytes,
        fileId: manifest.fileId,
        baseNonce: baseNonce,
        chunkIndex: i,
        isFinal: i == manifest.chunkCount - 1,
        ciphertext: ct,
      );
      indices.add(i);
      final chunkStart = i * manifest.chunkSize;
      final sliceStart = max(0, offset - chunkStart);
      final sliceEnd = min(plainChunk.length, offset + length - chunkStart);
      out.add(Uint8List.sublistView(plainChunk, sliceStart, sliceEnd));
    }

    return SeekDecryptionResult(
      bytes: out.toBytes(),
      decryptedChunkIndices: indices,
    );
  }

  static Uint8List _randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = _rng.nextInt(256);
    }
    return out;
  }
}

/// Resumable chunked upload session with per-family keyed convergent dedup.
class ResumableChunkUploader {
  ResumableChunkUploader({required this.manifest, required this.chunks});

  final MediaManifest manifest;
  final List<EncryptedMediaChunk> chunks;
  final Set<int> completedIndices = <int>{};
  int dedupHits = 0;
  int uploadedChunks = 0;

  Future<UploadSummary> resumeUpload({
    required Future<bool> Function(String dedupId) hasChunkOnRemote,
    required Future<void> Function(EncryptedMediaChunk chunk) uploadChunk,
  }) async {
    for (final chunk in chunks) {
      if (completedIndices.contains(chunk.index)) continue;
      if (await hasChunkOnRemote(chunk.dedupId)) {
        completedIndices.add(chunk.index);
        dedupHits++;
        continue;
      }
      await uploadChunk(chunk);
      completedIndices.add(chunk.index);
      uploadedChunks++;
    }
    return UploadSummary(
      complete: completedIndices.length == chunks.length,
      uploadedChunks: uploadedChunks,
      dedupHits: dedupHits,
      totalChunks: chunks.length,
    );
  }
}
