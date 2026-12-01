import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/photo_asset.dart';

/// Result of requesting read-only local photo access on Android.
enum MediaPermissionStatus {
  granted,
  denied,
  permanentlyDenied,
}

/// Outcome of scanning phone folders or a custom local/mounted path.
enum FolderScanStatus {
  ok,
  permissionDenied,
  notFound,
  empty,
}

/// A real local image discovered via the system picker or folder scan.
@immutable
class PickedDevicePhoto {
  const PickedDevicePhoto({
    required this.sourcePath,
    required this.fileName,
    this.fileBytes,
    this.capturedAt,
    this.mediaType = MediaType.photo,
    this.durationMs,
  });

  final String sourcePath;
  final String fileName;
  final Uint8List? fileBytes;
  final DateTime? capturedAt;
  final MediaType mediaType;
  final int? durationMs;
}

/// Structured output from scanning phone Camera/Pictures or a custom path.
@immutable
class FolderScanOutput {
  const FolderScanOutput({
    required this.status,
    required this.message,
    this.photos = const [],
    this.scannedFolders = const [],
  });

  final FolderScanStatus status;
  final String message;
  final List<PickedDevicePhoto> photos;
  final List<String> scannedFolders;
}

/// Summary returned to the UI after importing or scanning photos.
@immutable
class PhotoImportSummary {
  const PhotoImportSummary({
    required this.importedCount,
    required this.duplicateCount,
    required this.status,
    required this.message,
  });

  final int importedCount;
  final int duplicateCount;
  final FolderScanStatus status;
  final String message;
}

/// Abstract phone-first photo picker and local folder scanner (overridden in
/// tests so UI flows can be exercised deterministically without platform UI).
abstract class DevicePhotoImporter {
  Future<List<PickedDevicePhoto>> pickPhotosFromPhone();

  Future<FolderScanOutput> scanPhoneCameraAndPictures();

  Future<FolderScanOutput> scanCustomPath(String rawPath);
}

/// Production local photo importer backed by Android's native photo picker
/// (`file_picker`), read-only media permission channel, and `dart:io` directory
/// scanning for `/storage/emulated/0/DCIM` and `/storage/emulated/0/Pictures`.
class LocalDevicePhotoImporter implements DevicePhotoImporter {
  LocalDevicePhotoImporter({
    List<String>? defaultScanRoots,
    Future<MediaPermissionStatus> Function()? permissionRequester,
  })  : _defaultScanRoots = defaultScanRoots ?? androidDefaultPhotoRoots,
        _permissionRequester = permissionRequester;

  static const MethodChannel _channel =
      MethodChannel('com.openhearth.lucida/media_permissions');

  /// Standard Android shared photo and video directories.
  static const List<String> androidDefaultPhotoRoots = [
    '/storage/emulated/0/DCIM',
    '/storage/emulated/0/Pictures',
    '/storage/emulated/0/Movies',
  ];

  static const Set<String> supportedExtensions = {
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.heic',
    '.heif',
    '.dng',
    '.gif',
  };

  static const Set<String> supportedVideoExtensions = MediaType.videoExtensions;

  /// Only inline small files during scan so scanning hundreds or thousands of
  /// camera photos never buffers gigabytes of raw images into RAM at once.
  /// Larger files are streamed and hashed one-by-one during catalog ingest.
  static const int _maxEagerScanBytes = 256 * 1024;

  final List<String> _defaultScanRoots;
  final Future<MediaPermissionStatus> Function()? _permissionRequester;

  static bool isSupportedImagePath(String filePath) {
    final ext = p.extension(filePath).toLowerCase();
    return supportedExtensions.contains(ext);
  }

  static bool isSupportedVideoPath(String filePath) {
    final ext = p.extension(filePath).toLowerCase();
    return supportedVideoExtensions.contains(ext);
  }

  static bool isSupportedMediaPath(String filePath) {
    return isSupportedImagePath(filePath) || isSupportedVideoPath(filePath);
  }

  Future<MediaPermissionStatus> requestReadImagesPermission() async {
    if (_permissionRequester != null) {
      return _permissionRequester();
    }
    if (kIsWeb || !Platform.isAndroid) {
      return MediaPermissionStatus.granted;
    }
    try {
      final raw = await _channel.invokeMethod<String>(
        'requestReadImagesPermission',
      );
      switch (raw) {
        case 'granted':
          return MediaPermissionStatus.granted;
        case 'permanentlyDenied':
          return MediaPermissionStatus.permanentlyDenied;
        default:
          return MediaPermissionStatus.denied;
      }
    } on MissingPluginException {
      return MediaPermissionStatus.granted;
    } on PlatformException {
      return MediaPermissionStatus.denied;
    }
  }

  @override
  Future<List<PickedDevicePhoto>> pickPhotosFromPhone() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.media,
      allowMultiple: true,
      withData: false,
    );
    if (picked == null || picked.files.isEmpty) {
      return const [];
    }

    final results = <PickedDevicePhoto>[];
    for (final file in picked.files) {
      final path = file.path;
      Uint8List? bytes = file.bytes;
      DateTime? capturedAt;
      if (path != null && path.isNotEmpty) {
        final diskFile = File(path);
        if (await diskFile.exists()) {
          try {
            capturedAt = (await diskFile.lastModified()).toUtc();
            final size = await diskFile.length();
            if (bytes == null && size <= _maxEagerScanBytes) {
              bytes = await diskFile.readAsBytes();
            }
          } on FileSystemException {
            // Fall back to picker metadata if direct stat/read is restricted.
          }
        }
      }
      final fallbackName = file.name.isNotEmpty ? file.name : 'photo.jpg';
      final resolvedPath =
          (path != null && path.isNotEmpty) ? path : '/picked/$fallbackName';
      results.add(
        PickedDevicePhoto(
          sourcePath: resolvedPath,
          fileName: fallbackName,
          fileBytes: bytes,
          capturedAt: capturedAt,
          mediaType: MediaType.fromPath(resolvedPath),
        ),
      );
    }
    return results;
  }

  @override
  Future<FolderScanOutput> scanPhoneCameraAndPictures() async {
    final permission = await requestReadImagesPermission();
    if (permission != MediaPermissionStatus.granted) {
      final detail = permission == MediaPermissionStatus.permanentlyDenied
          ? 'Photo folder access is currently blocked in Android Settings. '
              'Open App Settings to allow Photos access, or tap Pick Photos '
              'from Phone right now with no extra permission.'
          : 'Photo folder access was not granted. Allow Photos access to scan '
              'Camera and Pictures, or tap Pick Photos from Phone right now '
              'with no extra permission.';
      return FolderScanOutput(
        status: FolderScanStatus.permissionDenied,
        message: detail,
      );
    }

    final photos = <PickedDevicePhoto>[];
    final existingRoots = <String>[];
    for (final rootPath in _defaultScanRoots) {
      final dir = Directory(rootPath);
      if (!await dir.exists()) continue;
      existingRoots.add(rootPath);
      await _collectPhotosFromDirectory(dir, photos);
    }

    if (photos.isEmpty) {
      return FolderScanOutput(
        status: FolderScanStatus.empty,
        message: existingRoots.isEmpty
            ? 'Camera (DCIM) and Pictures folders were not found on this '
                'device. Tap Pick Photos from Phone to choose photos directly.'
            : 'No photos were found in Camera (DCIM) or Pictures yet. Tap Pick '
                'Photos from Phone to choose from another folder.',
        scannedFolders: existingRoots,
      );
    }

    return FolderScanOutput(
      status: FolderScanStatus.ok,
      message: 'Found ${photos.length} '
          '${photos.length == 1 ? 'photo' : 'photos'} in Camera & Pictures.',
      photos: photos,
      scannedFolders: existingRoots,
    );
  }

  @override
  Future<FolderScanOutput> scanCustomPath(String rawPath) async {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) {
      return const FolderScanOutput(
        status: FolderScanStatus.notFound,
        message:
            'Enter a folder or image path first, or use Pick Photos from Phone above.',
      );
    }

    final asFile = File(trimmed);
    if (asFile.existsSync()) {
      if (!isSupportedMediaPath(trimmed)) {
        return FolderScanOutput(
          status: FolderScanStatus.empty,
          message:
              'The file at "$trimmed" is not a supported photo or video format.',
        );
      }
      try {
        final size = await asFile.length();
        final bytes =
            size <= _maxEagerScanBytes ? await asFile.readAsBytes() : null;
        final stat = (await asFile.lastModified()).toUtc();
        return FolderScanOutput(
          status: FolderScanStatus.ok,
          message: 'Found 1 media file at "$trimmed".',
          photos: [
            PickedDevicePhoto(
              sourcePath: asFile.path,
              fileName: p.basename(asFile.path),
              fileBytes: bytes,
              capturedAt: stat,
              mediaType: MediaType.fromPath(asFile.path),
            ),
          ],
          scannedFolders: [p.dirname(asFile.path)],
        );
      } on FileSystemException {
        return FolderScanOutput(
          status: FolderScanStatus.permissionDenied,
          message:
              'Lucida could not read "$trimmed". Check folder permissions or use Pick Photos from Phone above.',
        );
      }
    }

    final asDir = Directory(trimmed);
    if (!asDir.existsSync()) {
      return FolderScanOutput(
        status: FolderScanStatus.notFound,
        message:
            'Folder or file not found at "$trimmed". Check that the path exists on this device or that the drive is mounted, or use Pick Photos from Phone above.',
      );
    }

    final photos = <PickedDevicePhoto>[];
    try {
      await _collectPhotosFromDirectory(asDir, photos);
    } on FileSystemException {
      return FolderScanOutput(
        status: FolderScanStatus.permissionDenied,
        message:
            'Lucida does not have permission to read "$trimmed". Try Pick Photos from Phone above instead.',
      );
    }

    if (photos.isEmpty) {
      return FolderScanOutput(
        status: FolderScanStatus.empty,
        message:
            'The folder "$trimmed" exists, but no supported photos were found inside it.',
        scannedFolders: [asDir.path],
      );
    }

    return FolderScanOutput(
      status: FolderScanStatus.ok,
      message:
          'Found ${photos.length} ${photos.length == 1 ? 'photo' : 'photos'} in "$trimmed".',
      photos: photos,
      scannedFolders: [asDir.path],
    );
  }

  Future<void> _collectPhotosFromDirectory(
    Directory dir,
    List<PickedDevicePhoto> out,
  ) async {
    try {
      await for (final entity in dir.list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (name.startsWith('.')) continue;
        if (entity is Directory) {
          await _collectPhotosFromDirectory(entity, out);
        } else if (entity is File && isSupportedMediaPath(entity.path)) {
          try {
            final size = await entity.length();
            final bytes =
                size <= _maxEagerScanBytes ? await entity.readAsBytes() : null;
            final modified = (await entity.lastModified()).toUtc();
            out.add(
              PickedDevicePhoto(
                sourcePath: entity.path,
                fileName: name,
                fileBytes: bytes,
                capturedAt: modified,
                mediaType: MediaType.fromPath(entity.path),
              ),
            );
          } on FileSystemException {
            // Skip unreadable individual files while continuing the scan.
          }
        }
      }
    } on FileSystemException {
      // Skip restricted subdirectories without crashing the whole scan.
    }
  }
}
