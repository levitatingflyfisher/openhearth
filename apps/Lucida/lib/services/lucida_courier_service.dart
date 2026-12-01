import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:oh_courier/oh_courier.dart';

import '../models/photo_asset.dart';

/// Recipient handoff mode for OpenHearth Courier inside Lucida.
enum LucidaCourierRecipientMode {
  /// Spouse or household Courier sync. Defaults to keeping full EXIF/GPS so
  /// original dates, camera details, and locations survive family handoff.
  familyCourierSync,

  /// External share outside the household. Defaults to stripping GPS and EXIF.
  externalShare,
}

/// Encrypted offline OpenHearth Courier handoff package produced by Lucida
/// with ZERO network sockets and ZERO `android.permission.INTERNET`.
class LucidaCourierPackage {
  const LucidaCourierPackage({
    required this.albumCapability,
    required this.capabilityFragment,
    required this.manifest,
    required this.wrappedFileKey,
    required this.exifPolicy,
    required this.exifReport,
    required this.chunkCount,
    required this.encryptedBytesTotal,
    required this.envelopeJson,
  });

  final AlbumCapabilityKey albumCapability;
  final String capabilityFragment;
  final MediaManifest manifest;
  final WrappedFileKey wrappedFileKey;
  final ExifSharePolicy exifPolicy;
  final ExifProcessedImage exifReport;
  final int chunkCount;
  final int encryptedBytesTotal;
  final String envelopeJson;
}

/// Ghost-tier offline OpenHearth Courier photo handoff & album capability service.
///
/// Encrypts photo bytes locally using [MediaVault] (Ente-style 4 MiB AEAD chunks
/// + isolated per-album [AlbumCapabilityKey]) after applying the user's 1-tap
/// [ExifSharePolicy] (`keepFullExif` for Family Courier sync vs `stripGpsAndExif`
/// for external shares). Packages can be exported as `.ohbk` JSON, dropped into
/// an offline [FolderBridgeTransport] (Syncthing / USB / Stove rclone mount),
/// or passed via Android/iOS OS Share Sheet with zero network permissions.
class LucidaCourierService {
  const LucidaCourierService._();

  /// Returns the default 1-tap EXIF policy for [mode]:
  /// - [LucidaCourierRecipientMode.familyCourierSync] -> [ExifSharePolicy.keepFullExif]
  /// - [LucidaCourierRecipientMode.externalShare] -> [ExifSharePolicy.stripGpsAndExif]
  static ExifSharePolicy defaultPolicyForMode(
    LucidaCourierRecipientMode mode,
  ) =>
      ExifSharePolicy.defaultForRecipient(
        isFamilyCourier: mode == LucidaCourierRecipientMode.familyCourierSync,
      );

  /// Prepares an E2EE OpenHearth Courier photo handoff package for [asset].
  ///
  /// When [sourceBytes] are provided (or [asset.sourcePath] points to a readable
  /// local file), applies [ExifPolicyProcessor.apply] directly to the image bytes
  /// before AES-256-GCM encryption. When [dropDirectory] is supplied, writes the
  /// encrypted object atomically through [FolderBridgeTransport] (offline only).
  static Future<LucidaCourierPackage> preparePhotoHandoff({
    required PhotoAsset asset,
    required LucidaCourierRecipientMode mode,
    ExifSharePolicy? exifPolicyOverride,
    Uint8List? sourceBytes,
    HearthKey? familyKey,
    Directory? dropDirectory,
  }) async {
    final policy = exifPolicyOverride ?? defaultPolicyForMode(mode);
    final rawBytes = await _resolveAssetBytes(asset, sourceBytes: sourceBytes);
    final exifReport = ExifPolicyProcessor.apply(rawBytes, policy);

    final activeFamilyKey = familyKey ?? HearthKey.generate();
    final scope = mode == LucidaCourierRecipientMode.familyCourierSync
        ? AlbumScope.fullFamily
        : AlbumScope.readOnlyFrame;
    final albumId = 'lucida-${asset.id}';
    final albumCap = await AlbumCapabilityKey.create(
      albumId: albumId,
      scope: scope,
      label: asset.displayTitle,
    );

    final encrypted = await MediaVault.encryptAsset(
      familyKey: activeFamilyKey,
      fileId: asset.id,
      mimeType: asset.isVideo ? 'video/mp4' : 'image/jpeg',
      mediaBytes: exifReport.bytes,
    );
    final wrappedKey = await albumCap.wrapFileKey(
      fileId: asset.id,
      fileKeyBytes: encrypted.fileKeyBytes,
    );

    final exportedExif = policy == ExifSharePolicy.stripGpsAndExif
        ? asset.exif.strippedForShare()
        : asset.exif;

    final totalCipherBytes = encrypted.chunks.fold<int>(
      0,
      (sum, c) => sum + c.ciphertext.length,
    );

    final envelope = <String, Object?>{
      'format': 'ohbk-courier-photo-v2',
      'generator': 'OpenHearth Lucida Courier',
      'recipient_mode': mode.name,
      'exif_policy': policy.wireValue,
      'exif_stripped_segments': exifReport.strippedSegmentCount,
      'exif_bytes_removed': exifReport.bytesRemoved,
      'album_id': albumId,
      'album_scope': scope.wireValue,
      'capability_fragment': albumCap.toCapabilityFragment(),
      'wrapped_file_key': wrappedKey.toJson(),
      'media_manifest': encrypted.manifest.toJson(),
      'metadata_summary': {
        'asset_id': asset.id,
        'title': asset.displayTitle,
        'day_key': asset.dayKey,
        'camera': exportedExif.cameraSummary,
        'has_gps': exportedExif.hasGps,
      },
      'encrypted_chunks_b64': [
        for (final c in encrypted.chunks) base64Encode(c.ciphertext),
      ],
    };
    final envelopeJson = const JsonEncoder.withIndent('  ').convert(envelope);

    if (dropDirectory != null) {
      final bridge = FolderBridgeTransport(
        rootDirectory: dropDirectory,
        label: 'Lucida Offline Courier Bridge',
      );
      try {
        await bridge.put(
          albumId,
          CourierObject(
            key: asset.id,
            bytes: Uint8List.fromList(utf8.encode(envelopeJson)),
            contentType: 'application/vnd.openhearth.ohbk+json',
            createdAtMs: DateTime.now().millisecondsSinceEpoch,
            metadata: {
              'exif_policy': policy.wireValue,
              'album_scope': scope.wireValue,
            },
          ),
        );
      } finally {
        await bridge.close();
      }
    }

    return LucidaCourierPackage(
      albumCapability: albumCap,
      capabilityFragment: albumCap.toCapabilityFragment(),
      manifest: encrypted.manifest,
      wrappedFileKey: wrappedKey,
      exifPolicy: policy,
      exifReport: exifReport,
      chunkCount: encrypted.chunks.length,
      encryptedBytesTotal: totalCipherBytes,
      envelopeJson: envelopeJson,
    );
  }

  /// Creates an isolated read-only album capability fragment (`#v=2&cap=album...`)
  /// suitable for sharing a Grandma Picture Frame album offline via Quick Share,
  /// AirDrop, or QR code without exposing Glean ledgers or Folio documents.
  static Future<AlbumCapabilityKey> createReadOnlyAlbumCapability({
    required String albumId,
    required String label,
  }) =>
      AlbumCapabilityKey.create(
        albumId: albumId,
        scope: AlbumScope.readOnlyFrame,
        label: label,
      );

  static Future<Uint8List> _resolveAssetBytes(
    PhotoAsset asset, {
    Uint8List? sourceBytes,
  }) async {
    if (sourceBytes != null && sourceBytes.isNotEmpty) {
      return sourceBytes;
    }
    if (asset.sourcePath.isNotEmpty) {
      final file = File(asset.sourcePath);
      if (file.existsSync()) {
        return Uint8List.fromList(file.readAsBytesSync());
      }
    }
    // Fallback deterministic metadata payload for seeded example assets
    // without a backing file on disk.
    return Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'asset_id': asset.id,
          'title': asset.displayTitle,
          'day_key': asset.dayKey,
          'file_name': asset.fileName,
        }),
      ),
    );
  }
}
