import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:uuid/uuid.dart';

import '../models/signature_model.dart';
import '../models/vault_document.dart';
import 'ocr_extractor.dart';
import 'vault_storage.dart';

/// Magic header for Folio encrypted AEAD blobs on local storage (`FLV1`).
const List<int> _kFolioBlobMagic = [0x46, 0x4C, 0x56, 0x31];
const int _kNonceLength = 12;
const int _kMacLength = 16;
const int _kBlobOverhead = 4 + _kNonceLength + _kMacLength; // 32 bytes

/// Thrown when an operation requires an unlocked Folio vault.
class VaultLockedException implements Exception {
  const VaultLockedException([this.message = 'Vault is locked']);
  final String message;

  @override
  String toString() => 'VaultLockedException: $message';
}

/// Thrown when stored encrypted bytes fail authentication or SHA-256 checks.
class VaultIntegrityException implements Exception {
  const VaultIntegrityException(this.message, {this.cause});
  final String message;
  final Object? cause;

  @override
  String toString() => 'VaultIntegrityException: $message';
}

/// Encrypted local household document vault powered by `sanctuary_auth_core`.
///
/// Uses a two-tier envelope key model:
/// - A random 32-byte Data Encryption Key (DEK) derives separate HKDF-SHA256
///   subkeys for catalog metadata, binary document blobs, and per-document OCR
///   sidecars.
/// - Whenever recovery words are configured or changed, only the 32-byte DEK
///   is wrapped under the recovery-word Key Encryption Key (KEK) into
///   `dek_wrap.flv1`, so existing encrypted documents remain readable across
///   key changes and restarts without re-encrypting the vault.
///
/// Heavy `ocrText` is stored in per-document encrypted sidecar files
/// (`ocr_<id>.flv1`) so `catalog.flv1` remains compact metadata-only and
/// non-OCR mutations never rewrite OCR text.
class VaultService {
  VaultService({
    required VaultStorageBackend storage,
    EnvelopeCipher? cipher,
    OcrExtractor? ocrExtractor,
    Clock? vaultClock,
    Uuid? uuid,
  })  : _storage = storage,
        _cipher = cipher ?? EnvelopeCipher(),
        _ocrExtractor = ocrExtractor ?? const LocalOcrExtractor(),
        _clock = vaultClock ?? const Clock(),
        _uuid = uuid ?? const Uuid();

  static const String appDomain = 'folio';
  static const String catalogStorageKey = 'catalog.flv1';
  static const String dekWrapStorageKey = 'dek_wrap.flv1';

  static const String _catalogAad = 'openhearth.folio.catalog.v1';
  static const String _dekWrapAad = 'openhearth.folio.dek-wrap.v1';
  static const String _blobDomain = 'openhearth.folio.blob-key.v1';
  static const String _catalogDomain = 'openhearth.folio.catalog-key.v1';
  static const String _ocrDomain = 'openhearth.folio.ocr-key.v1';
  static const String _dekWrapDomain = 'openhearth.folio.dek-wrap-key.v1';
  static const int _currentCatalogVersion = 2;

  final VaultStorageBackend _storage;
  final EnvelopeCipher _cipher;
  final OcrExtractor _ocrExtractor;
  final Clock _clock;
  final Uuid _uuid;

  Uint8List? _activeDek;
  Uint8List? _catalogKey;
  Uint8List? _blobKey;
  Uint8List? _ocrKey;

  final Map<String, VaultDocument> _documents = <String, VaultDocument>{};
  final Map<String, SavedSignature> _signatures = <String, SavedSignature>{};

  bool get isUnlocked =>
      _activeDek != null &&
      _catalogKey != null &&
      _blobKey != null &&
      _ocrKey != null;

  /// Active (non-deleted) documents sorted newest-updated first.
  List<VaultDocument> get activeDocuments {
    final list = _documents.values.where((d) => !d.isDeleted).toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return List.unmodifiable(list);
  }

  /// Soft-deleted documents awaiting restore or deliberate permanent purge.
  List<VaultDocument> get deletedDocuments {
    final list = _documents.values.where((d) => d.isDeleted).toList()
      ..sort((a, b) => b.deletedAt!.compareTo(a.deletedAt!));
    return List.unmodifiable(list);
  }

  /// All documents including soft-deleted items.
  List<VaultDocument> get allDocuments =>
      List.unmodifiable(_documents.values.toList());

  /// Reusable household signatures stored encrypted in the vault catalog.
  List<SavedSignature> get savedSignatures {
    final list = _signatures.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return List.unmodifiable(list);
  }

  VaultDocument? documentById(String id) => _documents[id];

  /// Computes lowercase hex SHA-256 hash of [bytes].
  static String sha256Hex(Uint8List bytes) => sha256.convert(bytes).toString();

  /// Storage key for a document's encrypted OCR sidecar file.
  static String ocrStorageKey(String documentId) => 'ocr_$documentId.flv1';

  /// Returns whether a KEK-wrapped DEK envelope exists in vault storage.
  Future<bool> hasWrappedDek() async =>
      (await _storage.read(dekWrapStorageKey)) != null;

  /// Returns whether an encrypted catalog file already exists in vault storage.
  Future<bool> hasCatalog() async =>
      (await _storage.read(catalogStorageKey)) != null;

  /// Wraps or re-wraps the active 32-byte vault DEK under [kek] and stores the
  /// authenticated envelope in `dek_wrap.flv1`.
  ///
  /// Existing documents and blobs are untouched and remain immediately readable.
  Future<void> wrapActiveDekWithKek(Uint8List kek) async {
    _requireUnlocked();
    if (kek.length != 32) {
      throw ArgumentError('KEK must be 32 bytes; got ${kek.length}');
    }
    final wrapKey = await KeyDerivation.deriveKey(
      kek,
      domain: _dekWrapDomain,
    );
    try {
      final wrapped = await _encryptBlob(
        _activeDek!,
        key: wrapKey,
        aad: _dekWrapAad,
      );
      await _storage.write(dekWrapStorageKey, wrapped);
    } finally {
      _zeroize(wrapKey);
    }
  }

  /// Unwraps the stored 32-byte vault DEK from `dek_wrap.flv1` using [kek].
  ///
  /// Throws [VaultIntegrityException] when the envelope is missing, tampered,
  /// or [kek] does not match.
  Future<Uint8List> unwrapDekWithKek(Uint8List kek) async {
    if (kek.length != 32) {
      throw ArgumentError('KEK must be 32 bytes; got ${kek.length}');
    }
    final raw = await _storage.read(dekWrapStorageKey);
    if (raw == null) {
      throw const VaultIntegrityException(
        'Wrapped DEK envelope is missing from vault storage',
      );
    }
    final wrapKey = await KeyDerivation.deriveKey(
      kek,
      domain: _dekWrapDomain,
    );
    try {
      final dek = await _decryptBlob(
        raw,
        key: wrapKey,
        aad: _dekWrapAad,
      );
      if (dek.length != 32) {
        throw VaultIntegrityException(
          'Unwrapped DEK has invalid length: ${dek.length}',
        );
      }
      return dek;
    } finally {
      _zeroize(wrapKey);
    }
  }

  /// Derives domain-separated Folio vault keys from a 12-word BIP39 phrase
  /// via `sanctuary_auth_core` and unlocks the vault.
  Future<void> unlockWithRecoveryWords(String phrase) async {
    final seed = await OpenHearthMnemonic.deriveSeed(phrase);
    final derived = await KeyDerivation.fromSeed(seed, appDomain: appDomain);
    await unlockWithMasterKey(derived.masterEncryptionKey);
  }

  /// Unlocks the vault using a 32-byte key (either a recovery KEK that unwraps
  /// `dek_wrap.flv1`, or a direct 32-byte vault DEK).
  Future<void> unlockWithMasterKey(Uint8List masterKey) async {
    if (masterKey.length != 32) {
      throw ArgumentError(
        'Master key must be 32 bytes; got ${masterKey.length}',
      );
    }
    if (await hasWrappedDek()) {
      try {
        final unwrappedDek = await unwrapDekWithKek(masterKey);
        await unlockWithDek(unwrappedDek);
        return;
      } on VaultIntegrityException {
        // When a caller already possesses the raw DEK while a KEK wrap exists,
        // allow unlocking only if catalog.flv1 authenticates directly under it.
        if (await hasCatalog()) {
          await unlockWithDek(masterKey);
          return;
        }
        rethrow;
      }
    }
    await unlockWithDek(masterKey);
  }

  /// Unlocks the vault directly with its 32-byte Data Encryption Key (DEK),
  /// deriving separate subkeys for catalog metadata, binary document blobs,
  /// and per-document OCR sidecars via HKDF-SHA256.
  ///
  /// Fails closed with [VaultIntegrityException] if `catalog.flv1` or any
  /// encrypted OCR sidecar fails AEAD authentication or JSON decoding.
  Future<void> unlockWithDek(Uint8List dek) async {
    if (dek.length != 32) {
      throw ArgumentError('Vault DEK must be 32 bytes; got ${dek.length}');
    }
    final catKey = await KeyDerivation.deriveKey(
      dek,
      domain: _catalogDomain,
    );
    final blbKey = await KeyDerivation.deriveKey(
      dek,
      domain: _blobDomain,
    );
    final ocrKey = await KeyDerivation.deriveKey(
      dek,
      domain: _ocrDomain,
    );

    final rawCatalog = await _storage.read(catalogStorageKey);
    final loadedDocs = <String, VaultDocument>{};
    final loadedSigs = <String, SavedSignature>{};

    if (rawCatalog != null) {
      final plaintext = await _decryptBlob(
        rawCatalog,
        key: catKey,
        aad: _catalogAad,
      );
      final Object? decoded;
      try {
        decoded = jsonDecode(utf8.decode(plaintext));
      } on Object catch (e) {
        throw VaultIntegrityException(
          'Catalog payload is corrupted and cannot be parsed as JSON',
          cause: e,
        );
      }
      if (decoded is! Map<String, dynamic>) {
        throw const VaultIntegrityException(
          'Catalog payload is not a JSON object',
        );
      }

      final rawDocs = decoded['documents'];
      final rawSigs = decoded['signatures'];
      if (rawDocs is! List || rawSigs is! List) {
        throw const VaultIntegrityException(
          'Catalog payload is missing documents or signatures lists',
        );
      }

      for (final item in rawDocs) {
        if (item is! Map<String, dynamic>) {
          throw const VaultIntegrityException(
            'Catalog contains a malformed document record',
          );
        }
        final VaultDocument baseDoc;
        try {
          baseDoc = VaultDocument.fromJson(item);
        } on Object catch (e) {
          throw VaultIntegrityException(
            'Catalog contains an invalid document record',
            cause: e,
          );
        }

        final hasSidecarFlag = (item['hasOcrSidecar'] as bool?) ?? false;
        final rawOcr = await _storage.read(ocrStorageKey(baseDoc.id));
        if (rawOcr != null) {
          final ocrBytes = await _decryptBlob(
            rawOcr,
            key: ocrKey,
            aad: _ocrAad(baseDoc.id),
          );
          final ocrText = utf8.decode(ocrBytes);
          loadedDocs[baseDoc.id] = baseDoc.copyWith(ocrText: ocrText);
        } else if (hasSidecarFlag) {
          throw VaultIntegrityException(
            'Encrypted OCR sidecar missing for document "${baseDoc.id}"',
          );
        } else {
          // Legacy v1 catalog compatibility: preserve inline ocrText when no sidecar exists yet.
          loadedDocs[baseDoc.id] = baseDoc;
        }
      }

      for (final item in rawSigs) {
        if (item is! Map<String, dynamic>) {
          throw const VaultIntegrityException(
            'Catalog contains a malformed signature record',
          );
        }
        try {
          final sig = SavedSignature.fromJson(item);
          loadedSigs[sig.id] = sig;
        } on Object catch (e) {
          throw VaultIntegrityException(
            'Catalog contains an invalid signature record',
            cause: e,
          );
        }
      }
    }

    _activeDek = Uint8List.fromList(dek);
    _catalogKey = catKey;
    _blobKey = blbKey;
    _ocrKey = ocrKey;
    _documents
      ..clear()
      ..addAll(loadedDocs);
    _signatures
      ..clear()
      ..addAll(loadedSigs);
  }

  /// Locks the vault and clears in-memory decrypted key material and catalog.
  void lock() {
    _zeroize(_activeDek);
    _zeroize(_catalogKey);
    _zeroize(_blobKey);
    _zeroize(_ocrKey);
    _activeDek = null;
    _catalogKey = null;
    _blobKey = null;
    _ocrKey = null;
    _documents.clear();
    _signatures.clear();
  }

  /// Encrypts [contentBytes] with ChaCha20-Poly1305 AEAD, computes SHA-256,
  /// runs offline text extraction when needed, stores heavy OCR text in an
  /// encrypted per-document sidecar, and persists compact catalog metadata.
  Future<VaultDocument> addDocument({
    required String title,
    required DocumentCategory category,
    required Uint8List contentBytes,
    required String fileName,
    String mimeType = 'application/pdf',
    List<String> tags = const [],
    String notes = '',
    String? ocrText,
    DateTime? expiresAt,
    bool isPinnedVital = false,
    String vitalNumber = '',
    String vitalSubtitle = '',
  }) async {
    _requireUnlocked();
    final now = _clock.now().toUtc();
    final id = _uuid.v4();
    final digest = sha256Hex(contentBytes);

    final resolvedOcr = (ocrText ??
            await _ocrExtractor.extractText(
              contentBytes,
              mimeType: mimeType,
              fileName: fileName,
            ))
        .trim();

    final blobKeyName = _blobStorageKey(id);
    final sealed = await _encryptBlob(
      contentBytes,
      key: _blobKey!,
      aad: _blobAad(id),
    );
    await _storage.write(blobKeyName, sealed);

    if (resolvedOcr.isNotEmpty) {
      await _writeOcrSidecar(id, resolvedOcr);
    }

    final doc = VaultDocument(
      id: id,
      title: title.trim(),
      category: category,
      fileName: fileName.trim().isEmpty ? '$id.bin' : fileName.trim(),
      mimeType: mimeType,
      byteLength: contentBytes.length,
      sha256Hex: digest,
      createdAt: now,
      updatedAt: now,
      tags: tags.map((t) => t.trim()).where((t) => t.isNotEmpty).toList(),
      notes: notes.trim(),
      ocrText: resolvedOcr,
      expiresAt: expiresAt?.toUtc(),
      isPinnedVital: isPinnedVital,
      vitalNumber: vitalNumber.trim(),
      vitalSubtitle: vitalSubtitle.trim(),
    );

    _documents[doc.id] = doc;
    await _persistCatalog();
    return doc;
  }

  /// Reads the decrypted OCR text for [documentId] from its encrypted sidecar
  /// (falling back to in-memory text for legacy unmigrated entries).
  Future<String> readDocumentOcrText(String documentId) async {
    _requireUnlocked();
    final doc = _documents[documentId];
    if (doc == null) {
      throw StateError('Document not found: $documentId');
    }
    final raw = await _storage.read(ocrStorageKey(documentId));
    if (raw == null) return doc.ocrText;
    final plain = await _decryptBlob(
      raw,
      key: _ocrKey!,
      aad: _ocrAad(documentId),
    );
    return utf8.decode(plain);
  }

  /// Decrypts and verifies the SHA-256 content hash of a stored document blob.
  Future<Uint8List> readDocumentBytes(String documentId) async {
    _requireUnlocked();
    final doc = _documents[documentId];
    if (doc == null) {
      throw StateError('Document not found: $documentId');
    }
    final sealed = await _storage.read(_blobStorageKey(documentId));
    if (sealed == null) {
      throw VaultIntegrityException(
        'Encrypted blob missing for document "$documentId"',
      );
    }
    final plaintext = await _decryptBlob(
      sealed,
      key: _blobKey!,
      aad: _blobAad(documentId),
    );
    final actualHash = sha256Hex(plaintext);
    if (actualHash != doc.sha256Hex) {
      throw VaultIntegrityException(
        'SHA-256 mismatch for document "$documentId": expected ${doc.sha256Hex}, got $actualHash',
      );
    }
    return plaintext;
  }

  /// Stores an encrypted signed PDF revision linked to [documentId], preserving
  /// the untouched original document alongside the full signed revision history.
  Future<VaultDocument> attachSignedPdf({
    required String documentId,
    required Uint8List signedPdfBytes,
    required String signerName,
    required DateTime signedAt,
    required String signedPdfSha256Hex,
    String auditHashHex = '',
    String stampSummary = 'Certified signature page',
    int pageCount = 1,
    bool isWatermarked = false,
  }) async {
    _requireUnlocked();
    final existing = _documents[documentId];
    if (existing == null) {
      throw StateError('Document not found: $documentId');
    }

    final nextRevNumber = existing.signedRevisions.isEmpty
        ? 1
        : existing.signedRevisions
                .map((r) => r.revisionNumber)
                .reduce((a, b) => a > b ? a : b) +
            1;
    final revId = _uuid.v4();
    final revBlobId = 'rev_${documentId}_r$nextRevNumber';

    final sealed = await _encryptBlob(
      signedPdfBytes,
      key: _blobKey!,
      aad: _blobAad(revBlobId),
    );
    await _storage.write(_blobStorageKey(revBlobId), sealed);

    final revision = SignedRevision(
      id: revId,
      revisionNumber: nextRevNumber,
      blobId: revBlobId,
      signerName: signerName.trim(),
      signedAt: signedAt.toUtc(),
      pdfSha256Hex: signedPdfSha256Hex,
      originalDocumentSha256Hex: existing.sha256Hex,
      auditHashHex: auditHashHex,
      stampSummary: stampSummary,
      pageCount: pageCount,
      isWatermarked: isWatermarked,
    );

    final updatedRevisions = <SignedRevision>[
      ...existing.signedRevisions,
      revision,
    ];

    final updated = existing.copyWith(
      signedAt: signedAt.toUtc(),
      signerName: signerName.trim(),
      signedPdfSha256Hex: signedPdfSha256Hex,
      signedBlobId: revBlobId,
      signedRevisions: updatedRevisions,
      updatedAt: _clock.now().toUtc(),
    );
    _documents[documentId] = updated;
    await _persistCatalog();
    return updated;
  }

  /// Decrypts the latest signed PDF artifact attached to [documentId], verifying integrity.
  Future<Uint8List?> readSignedPdfBytes(String documentId) async {
    _requireUnlocked();
    final doc = _documents[documentId];
    if (doc == null || doc.signedBlobId == null) return null;
    final sealed = await _storage.read(_blobStorageKey(doc.signedBlobId!));
    if (sealed == null) return null;
    final plaintext = await _decryptBlob(
      sealed,
      key: _blobKey!,
      aad: _blobAad(doc.signedBlobId!),
    );
    if (doc.signedPdfSha256Hex != null &&
        sha256Hex(plaintext) != doc.signedPdfSha256Hex) {
      throw VaultIntegrityException(
        'Signed PDF SHA-256 mismatch for document "$documentId"',
      );
    }
    return plaintext;
  }

  /// Decrypts a specific signed revision by [revisionId], verifying its SHA-256 hash.
  Future<Uint8List?> readSignedRevisionBytes(
    String documentId,
    String revisionId,
  ) async {
    _requireUnlocked();
    final doc = _documents[documentId];
    if (doc == null) return null;
    SignedRevision? target;
    for (final rev in doc.signedRevisions) {
      if (rev.id == revisionId) {
        target = rev;
        break;
      }
    }
    if (target == null) return null;
    final sealed = await _storage.read(_blobStorageKey(target.blobId));
    if (sealed == null) return null;
    final plaintext = await _decryptBlob(
      sealed,
      key: _blobKey!,
      aad: _blobAad(target.blobId),
    );
    if (target.pdfSha256Hex.isNotEmpty &&
        sha256Hex(plaintext) != target.pdfSha256Hex) {
      throw VaultIntegrityException(
        'Revision SHA-256 mismatch for document "$documentId" rev ${target.revisionNumber}',
      );
    }
    return plaintext;
  }

  /// Toggles a 0-based [pageIndex] bookmark on [documentId] and persists it.
  Future<VaultDocument> togglePageBookmark(
    String documentId,
    int pageIndex,
  ) async {
    _requireUnlocked();
    final existing = _documents[documentId];
    if (existing == null) {
      throw StateError('Document not found: $documentId');
    }
    final next = Set<int>.from(existing.bookmarkedPages);
    if (!next.add(pageIndex)) {
      next.remove(pageIndex);
    }
    final sorted = next.toList()..sort();
    final updated = existing.copyWith(
      bookmarkedPages: sorted,
      updatedAt: _clock.now().toUtc(),
    );
    _documents[documentId] = updated;
    await _persistCatalog();
    return updated;
  }

  /// Updates Vital Wallet Card pinning and sensitive card metadata for [documentId].
  Future<VaultDocument> updateVitalCard({
    required String documentId,
    required bool isPinnedVital,
    String? vitalNumber,
    String? vitalSubtitle,
  }) async {
    _requireUnlocked();
    final existing = _documents[documentId];
    if (existing == null) {
      throw StateError('Document not found: $documentId');
    }
    final updated = existing.copyWith(
      isPinnedVital: isPinnedVital,
      vitalNumber: vitalNumber?.trim() ?? existing.vitalNumber,
      vitalSubtitle: vitalSubtitle?.trim() ?? existing.vitalSubtitle,
      updatedAt: _clock.now().toUtc(),
    );
    _documents[documentId] = updated;
    await _persistCatalog();
    return updated;
  }

  /// Updates editable metadata (title, category, notes, tags, OCR text, expiry).
  ///
  /// Only writes or deletes `ocr_<id>.flv1` when [updated.ocrText] changed.
  Future<VaultDocument> updateDocument(VaultDocument updated) async {
    _requireUnlocked();
    final existing = _documents[updated.id];
    if (existing == null) {
      throw StateError('Document not found: ${updated.id}');
    }
    final normalizedOcr = updated.ocrText.trim();
    if (normalizedOcr != existing.ocrText) {
      await _writeOcrSidecar(updated.id, normalizedOcr);
    }
    final stamped = updated.copyWith(
      ocrText: normalizedOcr,
      updatedAt: _clock.now().toUtc(),
    );
    _documents[stamped.id] = stamped;
    await _persistCatalog();
    return stamped;
  }

  /// Marks a document as soft-deleted so the UI can offer non-expiring Undo.
  Future<VaultDocument> softDeleteDocument(String documentId) async {
    _requireUnlocked();
    final existing = _documents[documentId];
    if (existing == null) {
      throw StateError('Document not found: $documentId');
    }
    final now = _clock.now().toUtc();
    final deleted = existing.copyWith(deletedAt: now, updatedAt: now);
    _documents[documentId] = deleted;
    await _persistCatalog();
    return deleted;
  }

  /// Restores a previously soft-deleted document.
  Future<VaultDocument> restoreDocument(String documentId) async {
    _requireUnlocked();
    final existing = _documents[documentId];
    if (existing == null) {
      throw StateError('Document not found: $documentId');
    }
    final restored = existing.copyWith(
      clearDeletedAt: true,
      updatedAt: _clock.now().toUtc(),
    );
    _documents[documentId] = restored;
    await _persistCatalog();
    return restored;
  }

  /// Permanently removes a document's encrypted blobs, OCR sidecar, and metadata.
  Future<void> purgeDocument(String documentId) async {
    _requireUnlocked();
    final existing = _documents.remove(documentId);
    if (existing == null) return;
    await _storage.delete(_blobStorageKey(documentId));
    await _storage.delete(ocrStorageKey(documentId));
    final deletedBlobIds = <String>{};
    if (existing.signedBlobId != null) {
      deletedBlobIds.add(existing.signedBlobId!);
      await _storage.delete(_blobStorageKey(existing.signedBlobId!));
    }
    for (final rev in existing.signedRevisions) {
      if (deletedBlobIds.add(rev.blobId)) {
        await _storage.delete(_blobStorageKey(rev.blobId));
      }
    }
    await _persistCatalog();
  }

  /// Saves a reusable handwritten signature encrypted in the vault catalog.
  Future<SavedSignature> saveSignature({
    required String label,
    required String signerName,
    required List<SignatureStroke> strokes,
    String inkHex = '#1F2937',
  }) async {
    _requireUnlocked();
    if (strokes.isEmpty || strokes.every((s) => s.isEmpty)) {
      throw ArgumentError('Signature must contain at least one ink stroke');
    }
    final signature = SavedSignature(
      id: _uuid.v4(),
      label: label.trim().isEmpty ? signerName.trim() : label.trim(),
      signerName: signerName.trim(),
      strokes: strokes,
      createdAt: _clock.now().toUtc(),
      inkHex: inkHex,
    );
    _signatures[signature.id] = signature;
    await _persistCatalog();
    return signature;
  }

  /// Deletes a saved household signature from the encrypted catalog.
  Future<void> deleteSignature(String signatureId) async {
    _requireUnlocked();
    if (_signatures.remove(signatureId) != null) {
      await _persistCatalog();
    }
  }

  /// Returns active documents that are expired or expiring within [withinDays],
  /// ordered most urgent first.
  List<ExpirationAlert> upcomingExpirations({
    DateTime? now,
    int withinDays = 60,
  }) {
    final reference = (now ?? _clock.now()).toUtc();
    final alerts = <ExpirationAlert>[];
    for (final doc in _documents.values) {
      if (doc.isDeleted) continue;
      final alert = doc.expirationAlert(reference, warningWindowDays: withinDays);
      if (alert != null &&
          (alert.urgency == ExpirationUrgency.expired ||
              alert.urgency == ExpirationUrgency.expiringSoon)) {
        alerts.add(alert);
      }
    }
    alerts.sort((a, b) => a.daysRemaining.compareTo(b.daysRemaining));
    return alerts;
  }

  /// Streams all vault metadata, signatures, and raw binary document/revision
  /// blobs as a framed `OHVA` v1 archive via [VaultArchiveCodec] with zero
  /// base64 inflation and bounded peak memory (decrypting one blob at a time).
  Stream<Uint8List> exportVaultArchiveStream({
    required String appId,
    required int schemaVersion,
    required DateTime createdAt,
  }) async* {
    _requireUnlocked();
    final blobKey = _blobKey!;
    final docsSnapshot = _documents.values.toList(growable: false);
    final sigsSnapshot = _signatures.values.toList(growable: false);

    final blobIds = <String>{};
    for (final doc in docsSnapshot) {
      blobIds.add(doc.id);
      if (doc.signedBlobId != null) {
        blobIds.add(doc.signedBlobId!);
      }
      for (final rev in doc.signedRevisions) {
        blobIds.add(rev.blobId);
      }
    }
    final sortedBlobIds = blobIds.toList()..sort();

    final entries = <VaultArchiveEntry>[];
    for (final blobId in sortedBlobIds) {
      final raw = await _storage.read(_blobStorageKey(blobId));
      if (raw == null) {
        throw VaultIntegrityException(
          'Encrypted blob missing during backup export: "$blobId"',
        );
      }
      if (raw.length < _kBlobOverhead) {
        throw VaultIntegrityException(
          'Encrypted blob truncated during backup export: "$blobId"',
        );
      }
      final plaintextLength = raw.length - _kBlobOverhead;
      entries.add(
        VaultArchiveEntry(
          name: blobId,
          byteLength: plaintextLength,
          openRead: () async* {
            final sealed = await _storage.read(_blobStorageKey(blobId));
            if (sealed == null) {
              throw VaultIntegrityException(
                'Encrypted blob vanished during backup export: "$blobId"',
              );
            }
            final plain = await _decryptBlob(
              sealed,
              key: blobKey,
              aad: _blobAad(blobId),
            );
            yield plain;
          },
        ),
      );
    }

    final manifest = <String, Object?>{
      'app': appId,
      'schemaVersion': schemaVersion,
      'createdAt': createdAt.toUtc().toIso8601String(),
      'documents': [for (final d in docsSnapshot) d.toJson()],
      'signatures': [for (final s in sigsSnapshot) s.toJson()],
    };

    yield* VaultArchiveCodec.encodeStream(
      manifest: manifest,
      entries: entries,
    );
  }

  /// Atomically restores the vault from an `OHVA` v1 binary archive stream.
  ///
  /// Every blob is streamed, SHA-256 verified, encrypted, and staged into an
  /// isolated sibling directory before swapping into the live vault. Any error
  /// mid-restore discards the staging directory and leaves the live vault intact.
  Future<void> restoreFromArchiveStream(
    Stream<List<int>> archiveStream, {
    void Function(Map<String, dynamic> manifest)? validateManifest,
  }) async {
    _requireUnlocked();
    final existingDekWrap = await _storage.read(dekWrapStorageKey);

    late Map<String, VaultDocument> parsedDocs;
    late Map<String, SavedSignature> parsedSigs;

    await _storage.replaceAllAtomically((staging) async {
      if (existingDekWrap != null) {
        await staging.write(dekWrapStorageKey, existingDekWrap);
      }

      final receivedBlobHashes = <String, String>{};
      final manifest = await VaultArchiveCodec.decodeStream(
        archiveStream,
        onEntry: (name, byteLength, dataStream) async {
          final builder = BytesBuilder(copy: false);
          await for (final chunk in dataStream) {
            builder.add(chunk);
          }
          final plainBytes = builder.takeBytes();
          if (plainBytes.length != byteLength) {
            throw BackupFormatException(
              'Entry "$name" truncated: expected $byteLength bytes, got ${plainBytes.length}',
            );
          }
          receivedBlobHashes[name] = sha256Hex(plainBytes);
          final sealed = await _encryptBlob(
            plainBytes,
            key: _blobKey!,
            aad: _blobAad(name),
          );
          await staging.write(_blobStorageKey(name), sealed);
        },
      );

      validateManifest?.call(manifest);

      final parsed = _parseDocumentsAndSignatures(manifest);
      parsedDocs = parsed.documents;
      parsedSigs = parsed.signatures;

      // Verify every referenced document and revision blob was present and intact.
      for (final doc in parsedDocs.values) {
        final actualDocHash = receivedBlobHashes[doc.id];
        if (actualDocHash == null) {
          throw VaultIntegrityException(
            'Backup archive is missing blob for document "${doc.id}"',
          );
        }
        if (doc.sha256Hex.isNotEmpty && actualDocHash != doc.sha256Hex) {
          throw VaultIntegrityException(
            'Backup blob SHA-256 mismatch for document "${doc.id}"',
          );
        }
        if (doc.signedBlobId != null &&
            !receivedBlobHashes.containsKey(doc.signedBlobId!)) {
          throw VaultIntegrityException(
            'Backup archive is missing signed blob "${doc.signedBlobId}"',
          );
        }
        for (final rev in doc.signedRevisions) {
          final actualRevHash = receivedBlobHashes[rev.blobId];
          if (actualRevHash == null) {
            throw VaultIntegrityException(
              'Backup archive is missing revision blob "${rev.blobId}"',
            );
          }
          if (rev.pdfSha256Hex.isNotEmpty && actualRevHash != rev.pdfSha256Hex) {
            throw VaultIntegrityException(
              'Backup revision SHA-256 mismatch for "${rev.blobId}"',
            );
          }
        }
      }

      for (final doc in parsedDocs.values) {
        if (doc.ocrText.isNotEmpty) {
          await _writeOcrSidecar(doc.id, doc.ocrText, targetStorage: staging);
        }
      }

      await _persistCatalog(
        targetStorage: staging,
        documentsOverride: parsedDocs,
        signaturesOverride: parsedSigs,
      );
    });

    _documents
      ..clear()
      ..addAll(parsedDocs);
    _signatures
      ..clear()
      ..addAll(parsedSigs);
  }

  /// Legacy JSON payload exporter kept for read/write diagnostics only;
  /// canonical backup export uses [exportVaultArchiveStream].
  Future<Map<String, Object?>> exportPlaintextPayload() async {
    _requireUnlocked();
    final blobs = <String, String>{};
    for (final doc in _documents.values) {
      final raw = await _storage.read(_blobStorageKey(doc.id));
      if (raw != null) {
        final plain = await _decryptBlob(
          raw,
          key: _blobKey!,
          aad: _blobAad(doc.id),
        );
        blobs[doc.id] = base64Encode(plain);
      }
      if (doc.signedBlobId != null && !blobs.containsKey(doc.signedBlobId!)) {
        final signedRaw =
            await _storage.read(_blobStorageKey(doc.signedBlobId!));
        if (signedRaw != null) {
          final signedPlain = await _decryptBlob(
            signedRaw,
            key: _blobKey!,
            aad: _blobAad(doc.signedBlobId!),
          );
          blobs[doc.signedBlobId!] = base64Encode(signedPlain);
        }
      }
      for (final rev in doc.signedRevisions) {
        if (blobs.containsKey(rev.blobId)) continue;
        final revRaw = await _storage.read(_blobStorageKey(rev.blobId));
        if (revRaw != null) {
          final revPlain = await _decryptBlob(
            revRaw,
            key: _blobKey!,
            aad: _blobAad(rev.blobId),
          );
          blobs[rev.blobId] = base64Encode(revPlain);
        }
      }
    }

    return <String, Object?>{
      'documents': [for (final d in _documents.values) d.toJson()],
      'signatures': [for (final s in _signatures.values) s.toJson()],
      'blobs': blobs,
    };
  }

  /// Atomically replaces all local vault records from a legacy JSON backup
  /// payload map, staging all blobs and OCR sidecars before swapping live.
  Future<void> restoreFromPlaintextPayload(Map<String, Object?> payload) async {
    _requireUnlocked();
    final parsed = _parseDocumentsAndSignatures(payload);
    final rawBlobs = payload['blobs'];
    final blobMap = rawBlobs is Map<String, dynamic>
        ? rawBlobs
        : const <String, dynamic>{};

    final existingDekWrap = await _storage.read(dekWrapStorageKey);

    await _storage.replaceAllAtomically((staging) async {
      if (existingDekWrap != null) {
        await staging.write(dekWrapStorageKey, existingDekWrap);
      }

      final decodedHashes = <String, String>{};
      for (final entry in blobMap.entries) {
        final encoded = entry.value;
        if (encoded is! String) {
          throw const FormatException('Invalid blob entry in backup payload');
        }
        final plainBytes = Uint8List.fromList(base64Decode(encoded));
        decodedHashes[entry.key] = sha256Hex(plainBytes);
        final sealed = await _encryptBlob(
          plainBytes,
          key: _blobKey!,
          aad: _blobAad(entry.key),
        );
        await staging.write(_blobStorageKey(entry.key), sealed);
      }

      for (final doc in parsed.documents.values) {
        final actualHash = decodedHashes[doc.id];
        if (actualHash != null &&
            doc.sha256Hex.isNotEmpty &&
            actualHash != doc.sha256Hex) {
          throw VaultIntegrityException(
            'Legacy backup blob SHA-256 mismatch for document "${doc.id}"',
          );
        }
        if (doc.ocrText.isNotEmpty) {
          await _writeOcrSidecar(doc.id, doc.ocrText, targetStorage: staging);
        }
      }

      await _persistCatalog(
        targetStorage: staging,
        documentsOverride: parsed.documents,
        signaturesOverride: parsed.signatures,
      );
    });

    _documents
      ..clear()
      ..addAll(parsed.documents);
    _signatures
      ..clear()
      ..addAll(parsed.signatures);
  }

  static ({
    Map<String, VaultDocument> documents,
    Map<String, SavedSignature> signatures,
  }) _parseDocumentsAndSignatures(Map<String, Object?> map) {
    final rawDocs = map['documents'];
    final rawSigs = map['signatures'];
    if (rawDocs is! List || rawSigs is! List) {
      throw const FormatException(
        'Backup payload is missing documents or signatures lists',
      );
    }

    final parsedDocs = <String, VaultDocument>{};
    for (final item in rawDocs) {
      if (item is! Map<String, dynamic>) {
        throw const FormatException('Invalid document entry in backup payload');
      }
      final doc = VaultDocument.fromJson(item);
      parsedDocs[doc.id] = doc;
    }

    final parsedSigs = <String, SavedSignature>{};
    for (final item in rawSigs) {
      if (item is! Map<String, dynamic>) {
        throw const FormatException('Invalid signature entry in backup payload');
      }
      final sig = SavedSignature.fromJson(item);
      parsedSigs[sig.id] = sig;
    }

    return (documents: parsedDocs, signatures: parsedSigs);
  }

  Future<void> _writeOcrSidecar(
    String documentId,
    String ocrText, {
    VaultStorageBackend? targetStorage,
  }) async {
    final storage = targetStorage ?? _storage;
    final key = ocrStorageKey(documentId);
    if (ocrText.isEmpty) {
      await storage.delete(key);
      return;
    }
    final sealed = await _encryptBlob(
      Uint8List.fromList(utf8.encode(ocrText)),
      key: _ocrKey!,
      aad: _ocrAad(documentId),
    );
    await storage.write(key, sealed);
  }

  Future<void> _persistCatalog({
    VaultStorageBackend? targetStorage,
    Map<String, VaultDocument>? documentsOverride,
    Map<String, SavedSignature>? signaturesOverride,
  }) async {
    final docs = documentsOverride ?? _documents;
    final sigs = signaturesOverride ?? _signatures;
    final jsonMap = <String, Object?>{
      'version': _currentCatalogVersion,
      'documents': [
        for (final doc in docs.values) _catalogMetadataJson(doc),
      ],
      'signatures': [for (final sig in sigs.values) sig.toJson()],
    };
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(jsonMap)));
    final sealed = await _encryptBlob(
      bytes,
      key: _catalogKey!,
      aad: _catalogAad,
    );
    await (targetStorage ?? _storage).write(catalogStorageKey, sealed);
  }

  static Map<String, Object?> _catalogMetadataJson(VaultDocument doc) {
    final map = doc.toJson();
    final hasOcr = doc.ocrText.isNotEmpty;
    map['ocrText'] = '';
    map['hasOcrSidecar'] = hasOcr;
    return map;
  }

  Future<Uint8List> _encryptBlob(
    Uint8List plaintext, {
    required Uint8List key,
    required String aad,
  }) async {
    final keySnapshot = Uint8List.fromList(key);
    try {
      final envelope = await _cipher.encrypt(
        plaintext,
        keySnapshot,
        additionalData: Uint8List.fromList(utf8.encode(aad)),
      );
      final builder = BytesBuilder(copy: false)
        ..add(_kFolioBlobMagic)
        ..add(envelope.nonce)
        ..add(envelope.mac)
        ..add(envelope.ciphertext);
      return builder.takeBytes();
    } finally {
      _zeroize(keySnapshot);
    }
  }

  Future<Uint8List> _decryptBlob(
    Uint8List raw, {
    required Uint8List key,
    required String aad,
  }) async {
    if (raw.length < _kBlobOverhead) {
      throw const VaultIntegrityException('Encrypted blob is truncated');
    }
    for (var i = 0; i < _kFolioBlobMagic.length; i++) {
      if (raw[i] != _kFolioBlobMagic[i]) {
        throw const VaultIntegrityException('Invalid Folio blob header magic');
      }
    }
    final nonceStart = _kFolioBlobMagic.length;
    final macStart = nonceStart + _kNonceLength;
    final cipherStart = macStart + _kMacLength;

    final envelope = CipherEnvelope(
      nonce: Uint8List.sublistView(raw, nonceStart, macStart),
      mac: Uint8List.sublistView(raw, macStart, cipherStart),
      ciphertext: Uint8List.sublistView(raw, cipherStart),
    );
    try {
      return await _cipher.decrypt(
        envelope,
        key,
        additionalData: Uint8List.fromList(utf8.encode(aad)),
      );
    } on CryptoException catch (e) {
      throw VaultIntegrityException(
        'AEAD authentication failed: wrong key or tampered vault blob',
        cause: e,
      );
    }
  }

  void _requireUnlocked() {
    if (!isUnlocked) {
      throw const VaultLockedException();
    }
  }

  static String _blobStorageKey(String id) => 'blob_$id.flv1';
  static String _blobAad(String id) => 'openhearth.folio.blob.v1:$id';
  static String _ocrAad(String id) => 'openhearth.folio.ocr.v1:$id';

  static void _zeroize(Uint8List? buffer) {
    if (buffer == null) return;
    for (var i = 0; i < buffer.length; i++) {
      buffer[i] = 0;
    }
  }
}
