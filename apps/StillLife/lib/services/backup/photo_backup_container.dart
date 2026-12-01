import 'package:archive/archive.dart';
import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import '../database/database.dart';
import '../storage/photo_bytes.dart';
import '../sync/crdt_manager.dart';
import 'still_life_backup_serializer.dart';

/// Rough size of a full photos-included backup, for the "Include photos"
/// confirmation.
class BlobBackupEstimate {
  final int photoCount;
  final int receiptCount;

  /// Sum of the plaintext BLOB lengths (pre-encryption, pre-zip).
  final int totalBytes;

  const BlobBackupEstimate({
    required this.photoCount,
    required this.receiptCount,
    required this.totalBytes,
  });

  int get blobCount => photoCount + receiptCount;
}

/// Result of exporting a `.ohbkz` container.
class ContainerExportResult {
  final Uint8List bytes;
  final String filename;

  /// Entry keys (`photo:<id>` / `receipt:<id>`) skipped because a single BLOB
  /// exceeded the 10 MB OHBK ceiling. Surfaced to the user, never silent.
  final List<String> skipped;

  const ContainerExportResult({
    required this.bytes,
    required this.filename,
    required this.skipped,
  });
}

/// Result of importing a backup (bare `.ohbk` or `.ohbkz` container).
class ContainerImportResult {
  final bool wasContainer;
  final int photosRestored;
  final int receiptsRestored;

  const ContainerImportResult({
    required this.wasContainer,
    required this.photosRestored,
    required this.receiptsRestored,
  });
}

/// Canonical full-snapshot `.ohbkz` backup container.
///
/// A `.ohbkz` is a ZIP holding:
/// ```
///   metadata.ohbk           # typed integer-cent inventory snapshot (stilllife-backup/v1)
///   photos/<photoId>.ohbk   # each full-size photo BLOB (stilllife-photo/v1|photo|<id>)
///   receipts/<receiptId>.ohbk
/// ```
/// Every entry is an individual OHBK blob (<= 10 MB). Restoring a `.ohbkz`
/// performs a true point-in-time wipe-and-replace transaction: every user
/// table is cleared and replaced with the backup's records and media BLOBs in
/// one atomic SQLite transaction. Any corrupt or tampered entry rolls back the
/// entire transaction so prior data stays untouched.
class PhotoBackupContainer {
  final AppDatabase _db;
  final BackupRepository _metadataRepo;
  final EnvelopeCipher _cipher;
  final CrdtManager? _crdtManager;
  final Future<String?> Function()? _photoRootResolver;

  /// Base AEAD context for individual photo/receipt BLOB entries, distinct
  /// from the metadata context so a photo blob can never be opened as metadata.
  static const String photoContext = 'stilllife-photo/v1';

  /// Per-entry AEAD context binding the entry kind + id into the AAD, e.g.
  /// `stilllife-photo/v1|photo|<id>` / `stilllife-photo/v1|receipt|<id>`.
  static String _entryContext(String kind, String id) =>
      '$photoContext|$kind|$id';

  static const String metadataEntry = 'metadata.ohbk';
  static const String photoDir = 'photos/';
  static const String receiptDir = 'receipts/';

  /// Per-entry plaintext ceiling matching GhostBackup's 10 MB blob cap.
  static const int maxBlobBytes = 10 * 1024 * 1024 - 34;

  /// Zip-bomb guards enforced before any entry is decompressed.
  static const int defaultMaxEntries = 50000;
  static const int defaultMaxTotalUncompressedBytes =
      2 * 1024 * 1024 * 1024; // 2 GB

  static const int defaultMaxEntryDeclaredBytes = 12 * 1024 * 1024;

  final int maxEntries;
  final int maxTotalUncompressedBytes;
  final int maxEntryDeclaredBytes;

  PhotoBackupContainer({
    required AppDatabase db,
    required BackupRepository metadataRepo,
    EnvelopeCipher? cipher,
    CrdtManager? crdtManager,
    Future<String?> Function()? photoRootResolver,
    this.maxEntries = defaultMaxEntries,
    this.maxTotalUncompressedBytes = defaultMaxTotalUncompressedBytes,
    this.maxEntryDeclaredBytes = defaultMaxEntryDeclaredBytes,
  }) : _db = db,
       _metadataRepo = metadataRepo,
       _cipher = cipher ?? EnvelopeCipher(),
       _crdtManager = crdtManager,
       _photoRootResolver = photoRootResolver;

  static bool isZipContainer(List<int> bytes) =>
      bytes.length >= 4 &&
      bytes[0] == 0x50 &&
      bytes[1] == 0x4B &&
      bytes[2] == 0x03 &&
      bytes[3] == 0x04; // "PK\x03\x04"

  static bool isOhbk(List<int> bytes) =>
      bytes.length >= 4 &&
      bytes[0] == 0x4F &&
      bytes[1] == 0x48 &&
      bytes[2] == 0x42 &&
      bytes[3] == 0x4B; // "OHBK"

  /// Estimates the size and count of a photos-included backup without loading
  /// any BLOB into memory.
  Future<BlobBackupEstimate> estimate() async {
    final row = await _db
        .customSelect(
          'SELECT '
          "(SELECT COUNT(*) FROM photos WHERE bytes IS NOT NULL AND is_deleted = 0) AS pc, "
          "(SELECT COALESCE(SUM(LENGTH(bytes)),0) FROM photos WHERE bytes IS NOT NULL AND is_deleted = 0) AS pb, "
          "(SELECT COUNT(*) FROM receipts WHERE photo_bytes IS NOT NULL AND is_deleted = 0) AS rc, "
          "(SELECT COALESCE(SUM(LENGTH(photo_bytes)),0) FROM receipts WHERE photo_bytes IS NOT NULL AND is_deleted = 0) AS rb",
        )
        .getSingle();
    final pc = row.read<int>('pc');
    final pb = row.read<int>('pb');
    final rc = row.read<int>('rc');
    final rb = row.read<int>('rb');
    return BlobBackupEstimate(
      photoCount: pc,
      receiptCount: rc,
      totalBytes: pb + rb,
    );
  }

  /// Builds a `.ohbkz` container encrypted under [key].
  Future<ContainerExportResult> exportContainer(Uint8List key) async {
    final archive = Archive();
    final skipped = <String>[];

    // Read metadata and every live photo/receipt BLOB inside ONE transaction
    // so concurrent sync writes cannot tear the snapshot.
    final Uint8List metadata;
    final List<Photo> photos;
    final List<Receipt> receipts;
    (metadata, photos, receipts) = await _db.transaction(() async {
      final m = await _metadataRepo.export(key);
      final ph = await (_db.select(_db.photos)
            ..where((p) => p.bytes.isNotNull() & p.isDeleted.equals(false)))
          .get();
      final rc = await (_db.select(_db.receipts)
            ..where((r) => r.photoBytes.isNotNull() & r.isDeleted.equals(false)))
          .get();
      return (m, ph, rc);
    });
    archive.addFile(ArchiveFile.bytes(metadataEntry, metadata));

    for (final p in photos) {
      final blob = p.bytes;
      if (blob == null) continue;
      if (blob.length > maxBlobBytes) {
        skipped.add('photo:${p.id}');
        continue;
      }
      final sealed = await GhostBackup.export(
        blob,
        key,
        _cipher,
        context: _entryContext('photo', p.id),
      );
      archive.addFile(ArchiveFile.bytes('$photoDir${p.id}.ohbk', sealed));
    }

    for (final r in receipts) {
      final blob = r.photoBytes;
      if (blob == null) continue;
      if (blob.length > maxBlobBytes) {
        skipped.add('receipt:${r.id}');
        continue;
      }
      final sealed = await GhostBackup.export(
        blob,
        key,
        _cipher,
        context: _entryContext('receipt', r.id),
      );
      archive.addFile(ArchiveFile.bytes('$receiptDir${r.id}.ohbk', sealed));
    }

    final zip = ZipEncoder().encodeBytes(archive);
    final date = _today();
    return ContainerExportResult(
      bytes: zip,
      filename: 'stilllife-backup-$date.ohbkz',
      skipped: skipped,
    );
  }

  /// Restores a backup: a bare `.ohbk` (metadata snapshot) or a `.ohbkz`
  /// full-snapshot container.
  ///
  /// For `.ohbkz`: enforces bomb guards, decrypts metadata, then inside ONE
  /// database transaction wipes all user tables in reverse-FK order, restores
  /// metadata rows verbatim, and decrypts and attaches every photo/receipt
  /// BLOB. Any failure rolls back the entire transaction atomically.
  Future<ContainerImportResult> importContainer(
    Uint8List data,
    Uint8List key,
  ) async {
    if (isOhbk(data)) {
      await _metadataRepo.restore(data, key);
      return const ContainerImportResult(
        wasContainer: false,
        photosRestored: 0,
        receiptsRestored: 0,
      );
    }
    if (!isZipContainer(data)) {
      throw BackupFormatException('Not a Still Life backup file.');
    }

    final archive = ZipDecoder().decodeBytes(data);

    // Bomb guards: declared sizes only, before any entry is decompressed.
    if (archive.files.length > maxEntries) {
      throw BackupFormatException(
        'Backup has too many entries (${archive.files.length}).',
      );
    }
    var totalDeclared = 0;
    for (final f in archive.files) {
      if (f.size < 0 || f.size > maxEntryDeclaredBytes) {
        throw BackupFormatException(
          'Backup entry ${f.name} declares an implausible size (${f.size}).',
        );
      }
      totalDeclared += f.size;
      if (totalDeclared > maxTotalUncompressedBytes) {
        throw BackupFormatException('Backup is too large to restore safely.');
      }
    }

    final metaFile =
        archive.files.firstWhereOrNull((f) => f.name == metadataEntry);
    if (metaFile == null) {
      throw BackupFormatException('Backup is missing $metadataEntry.');
    }

    final metaPlaintext = await _metadataRepo.open(
      Uint8List.fromList(metaFile.content),
      key,
    );

    var photosRestored = 0;
    var receiptsRestored = 0;
    String? restoredHlc;

    await _db.transaction(() async {
      restoredHlc = await StillLifeBackupSerializer.restorePayloadInTransaction(
        _db,
        metaPlaintext,
        preserveMatchingMediaBlobs: false,
        photoRootResolver: _photoRootResolver,
      );

      for (final f in archive.files) {
        if (f.name == metadataEntry) continue;
        if (f.name.startsWith(photoDir)) {
          final id = _idFromEntry(f.name, photoDir);
          if (id == null) continue;
          final plaintext = await GhostBackup.import(
            Uint8List.fromList(f.content),
            key,
            _cipher,
            context: _entryContext('photo', id),
          );
          final n = await (_db.update(_db.photos)
                ..where((p) => p.id.equals(id)))
              .write(
                PhotosCompanion(
                  bytes: Value(plaintext),
                  thumbBytes: Value(buildThumbnailBytes(plaintext)),
                ),
              );
          photosRestored += n;
        } else if (f.name.startsWith(receiptDir)) {
          final id = _idFromEntry(f.name, receiptDir);
          if (id == null) continue;
          final plaintext = await GhostBackup.import(
            Uint8List.fromList(f.content),
            key,
            _cipher,
            context: _entryContext('receipt', id),
          );
          final n = await (_db.update(_db.receipts)
                ..where((r) => r.id.equals(id)))
              .write(ReceiptsCompanion(photoBytes: Value(plaintext)));
          receiptsRestored += n;
        }
      }
    });

    await _crdtManager?.syncFloorFromDatabase(restoredHlc: restoredHlc);

    return ContainerImportResult(
      wasContainer: true,
      photosRestored: photosRestored,
      receiptsRestored: receiptsRestored,
    );
  }

  /// Decrypt-authenticates every entry of a backup without writing anything.
  Future<void> verifyContainer(Uint8List data, Uint8List key) async {
    if (isOhbk(data)) {
      await _metadataRepo.open(data, key);
      return;
    }
    if (!isZipContainer(data)) {
      throw BackupFormatException('Not a Still Life backup file.');
    }

    final archive = ZipDecoder().decodeBytes(data);
    final metaFile =
        archive.files.firstWhereOrNull((f) => f.name == metadataEntry);
    if (metaFile == null) {
      throw BackupFormatException('Backup is missing $metadataEntry.');
    }
    await _metadataRepo.open(Uint8List.fromList(metaFile.content), key);

    for (final f in archive.files) {
      if (f.name == metadataEntry) continue;
      final String kind;
      final String? id;
      if (f.name.startsWith(photoDir)) {
        kind = 'photo';
        id = _idFromEntry(f.name, photoDir);
      } else if (f.name.startsWith(receiptDir)) {
        kind = 'receipt';
        id = _idFromEntry(f.name, receiptDir);
      } else {
        continue;
      }
      if (id == null) continue;
      await GhostBackup.import(
        Uint8List.fromList(f.content),
        key,
        _cipher,
        context: _entryContext(kind, id),
      );
    }
  }

  static String? _idFromEntry(String name, String dir) {
    final rest = name.substring(dir.length);
    if (rest.contains('/') || !rest.endsWith('.ohbk')) return null;
    final id = rest.substring(0, rest.length - '.ohbk'.length);
    return id.isEmpty ? null : id;
  }

  static String _today() {
    final now = DateTime.now();
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '${now.year}-$m-$d';
  }
}
