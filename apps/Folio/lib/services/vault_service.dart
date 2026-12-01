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
/// Every document blob and the vault catalog itself are encrypted at rest with
/// ChaCha20-Poly1305 AEAD (`EnvelopeCipher`) under keys domain-separated via
/// HKDF-SHA256 (`KeyDerivation`, app domain `folio`). Every blob binds its
/// storage key into AEAD Additional Authenticated Data (AAD) so ciphertext
/// cannot be swapped across records without triggering authentication failure.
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
  static const String _catalogAad = 'openhearth.folio.catalog.v1';
  static const String _blobDomain = 'openhearth.folio.blob-key.v1';
  static const String _catalogDomain = 'openhearth.folio.catalog-key.v1';

  final VaultStorageBackend _storage;
  final EnvelopeCipher _cipher;
  final OcrExtractor _ocrExtractor;
  final Clock _clock;
  final Uuid _uuid;

  Uint8List? _catalogKey;
  Uint8List? _blobKey;

  final Map<String, VaultDocument> _documents = <String, VaultDocument>{};
  final Map<String, SavedSignature> _signatures = <String, SavedSignature>{};

  bool get isUnlocked => _catalogKey != null && _blobKey != null;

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

  /// Derives domain-separated Folio vault keys from a 12-word BIP39 phrase
  /// via `sanctuary_auth_core` and unlocks the vault.
  Future<void> unlockWithRecoveryWords(String phrase) async {
    final seed = await OpenHearthMnemonic.deriveSeed(phrase);
    final derived = await KeyDerivation.fromSeed(seed, appDomain: appDomain);
    await unlockWithMasterKey(derived.masterEncryptionKey);
  }

  /// Unlocks the vault using a 32-byte master key, deriving separate subkeys
  /// for catalog metadata vs. binary document blobs via HKDF-SHA256.
  Future<void> unlockWithMasterKey(Uint8List masterKey) async {
    if (masterKey.length != 32) {
      throw ArgumentError('Master key must be 32 bytes; got ${masterKey.length}');
    }
    final catKey = await KeyDerivation.deriveKey(
      masterKey,
      domain: _catalogDomain,
    );
    final blbKey = await KeyDerivation.deriveKey(
      masterKey,
      domain: _blobDomain,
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
      final map = jsonDecode(utf8.decode(plaintext));
      if (map is! Map<String, dynamic>) {
        throw const VaultIntegrityException('Catalog payload is not a JSON object');
      }
      final rawDocs = (map['documents'] as List?) ?? const [];
      for (final item in rawDocs) {
        if (item is Map<String, dynamic>) {
          final doc = VaultDocument.fromJson(item);
          loadedDocs[doc.id] = doc;
        }
      }
      final rawSigs = (map['signatures'] as List?) ?? const [];
      for (final item in rawSigs) {
        if (item is Map<String, dynamic>) {
          final sig = SavedSignature.fromJson(item);
          loadedSigs[sig.id] = sig;
        }
      }
    }

    _catalogKey = catKey;
    _blobKey = blbKey;
    _documents
      ..clear()
      ..addAll(loadedDocs);
    _signatures
      ..clear()
      ..addAll(loadedSigs);
  }

  /// Locks the vault and clears in-memory decrypted key material and catalog.
  void lock() {
    _zeroize(_catalogKey);
    _zeroize(_blobKey);
    _catalogKey = null;
    _blobKey = null;
    _documents.clear();
    _signatures.clear();
  }

  /// Encrypts [contentBytes] with ChaCha20-Poly1305 AEAD, computes SHA-256,
  /// optionally runs offline text extraction, and persists metadata.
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

    final resolvedOcr = ocrText ??
        await _ocrExtractor.extractText(
          contentBytes,
          mimeType: mimeType,
          fileName: fileName,
        );

    final blobKeyName = _blobStorageKey(id);
    final sealed = await _encryptBlob(
      contentBytes,
      key: _blobKey!,
      aad: _blobAad(id),
    );
    await _storage.write(blobKeyName, sealed);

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
      ocrText: resolvedOcr.trim(),
      expiresAt: expiresAt?.toUtc(),
      isPinnedVital: isPinnedVital,
      vitalNumber: vitalNumber.trim(),
      vitalSubtitle: vitalSubtitle.trim(),
    );

    _documents[doc.id] = doc;
    await _persistCatalog();
    return doc;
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
  Future<VaultDocument> updateDocument(VaultDocument updated) async {
    _requireUnlocked();
    if (!_documents.containsKey(updated.id)) {
      throw StateError('Document not found: ${updated.id}');
    }
    final stamped = updated.copyWith(updatedAt: _clock.now().toUtc());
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

  /// Permanently removes a document's encrypted blobs and metadata from storage.
  Future<void> purgeDocument(String documentId) async {
    _requireUnlocked();
    final existing = _documents.remove(documentId);
    if (existing == null) return;
    await _storage.delete(_blobStorageKey(documentId));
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

  /// Exports all vault metadata, signatures, and base64-encoded document bytes
  /// for wrapping inside `BackupEnvelope` by `FolioBackupSerializer`.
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
        final signedRaw = await _storage.read(_blobStorageKey(doc.signedBlobId!));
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

  /// Replaces all local vault records from a validated backup payload map,
  /// re-encrypting every blob under the active vault key.
  Future<void> restoreFromPlaintextPayload(Map<String, Object?> payload) async {
    _requireUnlocked();

    final rawDocs = payload['documents'];
    final rawSigs = payload['signatures'];
    final rawBlobs = payload['blobs'];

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

    final blobMap = rawBlobs is Map<String, dynamic>
        ? rawBlobs
        : const <String, dynamic>{};

    // Delete old blobs not present in the restored payload.
    final existingKeys = await _storage.listKeys();
    for (final key in existingKeys) {
      if (key != catalogStorageKey) {
        await _storage.delete(key);
      }
    }

    for (final entry in blobMap.entries) {
      final encoded = entry.value;
      if (encoded is! String) continue;
      final plainBytes = Uint8List.fromList(base64Decode(encoded));
      final sealed = await _encryptBlob(
        plainBytes,
        key: _blobKey!,
        aad: _blobAad(entry.key),
      );
      await _storage.write(_blobStorageKey(entry.key), sealed);
    }

    _documents
      ..clear()
      ..addAll(parsedDocs);
    _signatures
      ..clear()
      ..addAll(parsedSigs);
    await _persistCatalog();
  }

  Future<void> _persistCatalog() async {
    final jsonMap = <String, Object?>{
      'version': 1,
      'documents': [for (final doc in _documents.values) doc.toJson()],
      'signatures': [for (final sig in _signatures.values) sig.toJson()],
    };
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(jsonMap)));
    final sealed = await _encryptBlob(
      bytes,
      key: _catalogKey!,
      aad: _catalogAad,
    );
    await _storage.write(catalogStorageKey, sealed);
  }

  Future<Uint8List> _encryptBlob(
    Uint8List plaintext, {
    required Uint8List key,
    required String aad,
  }) async {
    final envelope = await _cipher.encrypt(
      plaintext,
      key,
      additionalData: Uint8List.fromList(utf8.encode(aad)),
    );
    final builder = BytesBuilder(copy: false)
      ..add(_kFolioBlobMagic)
      ..add(envelope.nonce)
      ..add(envelope.mac)
      ..add(envelope.ciphertext);
    return builder.takeBytes();
  }

  Future<Uint8List> _decryptBlob(
    Uint8List raw, {
    required Uint8List key,
    required String aad,
  }) async {
    final minLength = _kFolioBlobMagic.length + _kNonceLength + _kMacLength;
    if (raw.length < minLength) {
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

  static void _zeroize(Uint8List? buffer) {
    if (buffer == null) return;
    for (var i = 0; i < buffer.length; i++) {
      buffer[i] = 0;
    }
  }
}
