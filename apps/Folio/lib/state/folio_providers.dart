import 'dart:convert';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/signature_model.dart';
import '../models/vault_document.dart';
import '../services/folio_backup_serializer.dart';
import '../services/ocr_extractor.dart';
import '../services/pdf_parser.dart';
import '../services/pdf_signer.dart';
import '../services/search_index.dart';
import '../services/vault_key_store.dart';
import '../services/vault_service.dart';
import '../services/vault_storage.dart';

const String _kThemePrefKey = 'folio.theme_mode.v1';
const String _kLegacySharedPrefsKey = 'folio.local_vault_key.v1';

/// Backing storage provider. Override in tests with [InMemoryVaultStorage].
final vaultStorageProvider = Provider<VaultStorageBackend>(
  (_) => FileVaultStorage(),
);

/// Platform secure key store for the persistent 32-byte vault DEK.
/// Override in tests with [InMemoryVaultKeyStore].
final vaultKeyStoreProvider = Provider<VaultKeyStore>((ref) {
  final appDomain =
      ref.watch(sanctuaryAppDomainProvider) ?? VaultService.appDomain;
  return FlutterVaultKeyStore(appId: appDomain);
});

/// Clock provider for deterministic expiry alerts and timestamps in tests.
final folioClockProvider = Provider<Clock>((_) => const Clock());

/// Offline text extractor (local PDF/plain-text extraction plus optional native
/// OCR delegate when linked).
final ocrExtractorProvider = Provider<OcrExtractor>(
  (_) => const LocalOcrExtractor(),
);

/// Pure-Dart PDF 1.4 signer provider.
final pdfSignerProvider = Provider<PureDartPdfSigner>(
  (_) => const PureDartPdfSigner(),
);

/// Pure-Dart multi-page PDF 1.4+ parser provider.
final pdfParserProvider = Provider<PureDartPdfParser>(
  (_) => const PureDartPdfParser(),
);

/// Encrypted local vault service instance.
final vaultServiceProvider = Provider<VaultService>((ref) {
  return VaultService(
    storage: ref.watch(vaultStorageProvider),
    ocrExtractor: ref.watch(ocrExtractorProvider),
    vaultClock: ref.watch(folioClockProvider),
  );
});

/// Optional override for the 32-byte local vault key in tests.
final initialVaultMasterKeyProvider = Provider<Uint8List?>((_) => null);

/// Shared OpenHearth backup serializer for `sanctuary_backup_ui`.
final folioBackupSerializerProvider = Provider<FolioBackupSerializer>((ref) {
  return FolioBackupSerializer(
    ref.watch(vaultServiceProvider),
    backupClock: ref.watch(folioClockProvider),
  );
});

/// Canonical OpenHearth backup configuration for Folio.
final folioBackupConfig = SanctuaryBackupConfig(
  appId: 'folio',
  aadContext: 'folio-backup/v1',
  appDisplayName: 'Folio',
  restoreReplaceConsequence:
      'All documents, signatures, notes, and signed PDFs currently in this '
      'vault will be replaced with the contents of the backup.',
  onAfterRestore: (ref) {
    ref.read(folioVaultProvider.notifier).refreshFromVault();
  },
);

/// Theme preference notifier persisted locally via [SharedPreferences].
class FolioThemeModeNotifier extends Notifier<OhThemeModePreference> {
  @override
  OhThemeModePreference build() {
    _loadSaved();
    return OhThemeModePreference.defaultValue;
  }

  Future<void> _loadSaved() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_kThemePrefKey);
      if (saved != null) {
        state = OhThemeModePreference.fromStorage(saved);
      }
    } on Object {
      // Fall back to default system theme when storage is unavailable.
    }
  }

  Future<void> setPreference(OhThemeModePreference preference) async {
    state = preference;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kThemePrefKey, preference.storageValue);
    } on Object {
      // Keep in-memory choice even if disk preference write fails.
    }
  }
}

final folioThemeModeProvider =
    NotifierProvider<FolioThemeModeNotifier, OhThemeModePreference>(
  FolioThemeModeNotifier.new,
);

/// Immutable UI snapshot of the Folio vault state.
@immutable
class FolioVaultState {
  const FolioVaultState({
    this.isInitialized = false,
    this.isUnlocked = false,
    this.documents = const [],
    this.deletedDocuments = const [],
    this.savedSignatures = const [],
    this.expirationAlerts = const [],
    this.expirationRadar = const ExpirationRadarSummary(
      expired: [],
      within30Days: [],
      within60Days: [],
      within90Days: [],
    ),
    this.searchResults = const [],
    this.searchQuery = '',
    this.selectedCategory,
    this.onlyExpiring = false,
    this.error,
  });

  final bool isInitialized;
  final bool isUnlocked;
  final List<VaultDocument> documents;
  final List<VaultDocument> deletedDocuments;
  final List<SavedSignature> savedSignatures;
  final List<ExpirationAlert> expirationAlerts;
  final ExpirationRadarSummary expirationRadar;
  final List<SearchHit> searchResults;
  final String searchQuery;
  final DocumentCategory? selectedCategory;
  final bool onlyExpiring;
  final Object? error;

  List<VaultDocument> get pinnedVitalDocuments =>
      documents.where((d) => d.isPinnedVital).toList();

  List<SearchHit> get visibleHits {
    if (!onlyExpiring) return searchResults;
    final expiringIds = {for (final a in expirationAlerts) a.document.id};
    return searchResults
        .where((hit) => expiringIds.contains(hit.document.id))
        .toList();
  }

  FolioVaultState copyWith({
    bool? isInitialized,
    bool? isUnlocked,
    List<VaultDocument>? documents,
    List<VaultDocument>? deletedDocuments,
    List<SavedSignature>? savedSignatures,
    List<ExpirationAlert>? expirationAlerts,
    ExpirationRadarSummary? expirationRadar,
    List<SearchHit>? searchResults,
    String? searchQuery,
    DocumentCategory? selectedCategory,
    bool clearSelectedCategory = false,
    bool? onlyExpiring,
    Object? error,
    bool clearError = false,
  }) {
    return FolioVaultState(
      isInitialized: isInitialized ?? this.isInitialized,
      isUnlocked: isUnlocked ?? this.isUnlocked,
      documents: documents ?? this.documents,
      deletedDocuments: deletedDocuments ?? this.deletedDocuments,
      savedSignatures: savedSignatures ?? this.savedSignatures,
      expirationAlerts: expirationAlerts ?? this.expirationAlerts,
      expirationRadar: expirationRadar ?? this.expirationRadar,
      searchResults: searchResults ?? this.searchResults,
      searchQuery: searchQuery ?? this.searchQuery,
      selectedCategory: clearSelectedCategory
          ? null
          : (selectedCategory ?? this.selectedCategory),
      onlyExpiring: onlyExpiring ?? this.onlyExpiring,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// Manages encrypted vault unlock/lock, document CRUD, offline BM25 search,
/// saved signatures, and Pure-Dart PDF signing.
class FolioVaultNotifier extends Notifier<FolioVaultState> {
  final VaultSearchIndex _searchIndex = VaultSearchIndex();
  Uint8List? _lastDek;
  Future<void>? _pendingInitialize;

  @override
  FolioVaultState build() {
    ref.listen<AsyncValue<AuthState>>(authNotifierProvider, (prev, next) {
      final nextKek =
          next.hasValue ? next.requireValue.masterEncryptionKey : null;
      final prevKek = (prev != null && prev.hasValue)
          ? prev.requireValue.masterEncryptionKey
          : null;
      if (nextKek != null && !_bytesEqual(prevKek, nextKek)) {
        Future.microtask(
          () => _wrapActiveDekIfUnlocked(Uint8List.fromList(nextKek)),
        );
      }
    });
    Future.microtask(initialize);
    return const FolioVaultState();
  }

  /// Unlocks the vault on app launch using the two-tier envelope key model
  /// (persistent 32-byte DEK in platform secure storage, wrapped under the
  /// recovery-phrase KEK in `dek_wrap.flv1` whenever recovery words exist).
  ///
  /// Concurrent calls coalesce onto the same in-flight future so callers
  /// invoking `initialize()` right after reading the provider never race.
  Future<void> initialize() {
    if (state.isInitialized && state.isUnlocked) return Future<void>.value();
    final pending = _pendingInitialize;
    if (pending != null) return pending;
    final run = _runInitialize();
    _pendingInitialize = run;
    return run.whenComplete(() {
      if (identical(_pendingInitialize, run)) {
        _pendingInitialize = null;
      }
    });
  }

  Future<void> _runInitialize() async {
    try {
      await _resolveAndUnlockVault();
      _syncState(isInitialized: true, clearError: true);
    } catch (e) {
      state = state.copyWith(
        isInitialized: true,
        isUnlocked: false,
        error: e,
      );
    }
  }

  /// Explicitly wraps or re-wraps the active vault DEK under the current
  /// recovery-phrase KEK when recovery words are configured.
  Future<void> syncRecoveryKeyWrap() async {
    final kek = await _readRecoveryKek();
    if (kek != null) {
      await _wrapActiveDekIfUnlocked(kek);
    }
  }

  /// Locks the vault and wipes in-memory decrypted catalog and keys.
  void lockVault() {
    ref.read(vaultServiceProvider).lock();
    _searchIndex.rebuild(const []);
    state = state.copyWith(
      isUnlocked: false,
      documents: const [],
      deletedDocuments: const [],
      savedSignatures: const [],
      expirationAlerts: const [],
      expirationRadar: const ExpirationRadarSummary(
        expired: [],
        within30Days: [],
        within60Days: [],
        within90Days: [],
      ),
      searchResults: const [],
    );
  }

  /// Re-unlocks the vault with the device DEK or an optional BIP39 phrase.
  Future<bool> unlockVault({String? recoveryPhrase}) async {
    try {
      final vault = ref.read(vaultServiceProvider);
      if (recoveryPhrase != null && recoveryPhrase.trim().isNotEmpty) {
        await vault.unlockWithRecoveryWords(recoveryPhrase.trim());
      } else if (_lastDek != null) {
        await vault.unlockWithMasterKey(_lastDek!);
      } else {
        await _resolveAndUnlockVault();
      }
      _syncState(isInitialized: true, clearError: true);
      return true;
    } catch (e) {
      state = state.copyWith(error: e, isUnlocked: false);
      return false;
    }
  }

  /// Refreshes in-memory index and UI snapshot from the unlocked [VaultService].
  void refreshFromVault() {
    _syncState(isInitialized: true, clearError: true);
  }

  /// Updates the live offline search query.
  void setSearchQuery(String query) {
    final hits = _searchIndex.search(
      query,
      category: state.selectedCategory,
    );
    state = state.copyWith(searchQuery: query, searchResults: hits);
  }

  /// Selects or clears a vital document category filter.
  void selectCategory(DocumentCategory? category) {
    final hits = _searchIndex.search(state.searchQuery, category: category);
    state = state.copyWith(
      selectedCategory: category,
      clearSelectedCategory: category == null,
      onlyExpiring: false,
      searchResults: hits,
    );
  }

  /// Toggles filtering down to expired / expiring-soon documents.
  void toggleExpiringFilter() {
    state = state.copyWith(
      onlyExpiring: !state.onlyExpiring,
      clearSelectedCategory: true,
    );
    final hits = _searchIndex.search(state.searchQuery);
    state = state.copyWith(searchResults: hits);
  }

  /// Encrypts and adds a new household document to the vault.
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
    final doc = await ref.read(vaultServiceProvider).addDocument(
          title: title,
          category: category,
          contentBytes: contentBytes,
          fileName: fileName,
          mimeType: mimeType,
          tags: tags,
          notes: notes,
          ocrText: ocrText,
          expiresAt: expiresAt,
          isPinnedVital: isPinnedVital,
          vitalNumber: vitalNumber,
          vitalSubtitle: vitalSubtitle,
        );
    _syncState(clearError: true);
    return doc;
  }

  /// Compiles multiple staged scan pages into a valid multi-page `%PDF-1.4`
  /// and saves it encrypted inside the vault.
  Future<VaultDocument> assembleAndSaveScan({
    required String title,
    required DocumentCategory category,
    required List<ScannedPageInput> pages,
    List<String> tags = const [],
    String notes = '',
    DateTime? expiresAt,
    bool isPinnedVital = false,
    String vitalNumber = '',
    String vitalSubtitle = '',
  }) async {
    final signer = ref.read(pdfSignerProvider);
    final pdfBytes = signer.assembleMultiPagePdf(
      documentTitle: title,
      pages: pages,
    );
    final combinedOcr = [
      for (final p in pages)
        [
          if (p.title.trim().isNotEmpty) p.title.trim(),
          if (p.bodyText.trim().isNotEmpty) p.bodyText.trim(),
        ].join('\n'),
    ].where((chunk) => chunk.isNotEmpty).join('\n\n');

    final slug = title
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final fileName = '${slug.isEmpty ? 'folio_scan' : slug}.pdf';

    return addDocument(
      title: title,
      category: category,
      contentBytes: pdfBytes,
      fileName: fileName,
      mimeType: 'application/pdf',
      tags: tags,
      notes: notes,
      ocrText: combinedOcr,
      expiresAt: expiresAt,
      isPinnedVital: isPinnedVital,
      vitalNumber: vitalNumber,
      vitalSubtitle: vitalSubtitle,
    );
  }

  /// Toggles a 0-based page bookmark on [documentId].
  Future<VaultDocument> togglePageBookmark(
    String documentId,
    int pageIndex,
  ) async {
    final saved = await ref
        .read(vaultServiceProvider)
        .togglePageBookmark(documentId, pageIndex);
    _syncState(clearError: true);
    return saved;
  }

  /// Updates Vital Wallet Card pinning and sensitive number metadata.
  Future<VaultDocument> updateVitalCard({
    required String documentId,
    required bool isPinnedVital,
    String? vitalNumber,
    String? vitalSubtitle,
  }) async {
    final saved = await ref.read(vaultServiceProvider).updateVitalCard(
          documentId: documentId,
          isPinnedVital: isPinnedVital,
          vitalNumber: vitalNumber,
          vitalSubtitle: vitalSubtitle,
        );
    _syncState(clearError: true);
    return saved;
  }

  /// Updates metadata on an existing document.
  Future<VaultDocument> updateDocument(VaultDocument updated) async {
    final saved = await ref.read(vaultServiceProvider).updateDocument(updated);
    _syncState(clearError: true);
    return saved;
  }

  /// Soft-deletes a document so the UI can offer non-expiring Undo.
  Future<VaultDocument> softDeleteDocument(String documentId) async {
    final deleted =
        await ref.read(vaultServiceProvider).softDeleteDocument(documentId);
    _syncState(clearError: true);
    return deleted;
  }

  /// Restores a soft-deleted document back into the active vault.
  Future<VaultDocument> restoreDocument(String documentId) async {
    final restored =
        await ref.read(vaultServiceProvider).restoreDocument(documentId);
    _syncState(clearError: true);
    return restored;
  }

  /// Permanently removes a document and its encrypted blobs from storage.
  Future<void> purgeDocument(String documentId) async {
    await ref.read(vaultServiceProvider).purgeDocument(documentId);
    _syncState(clearError: true);
  }

  /// Saves a reusable handwritten signature encrypted in the vault.
  Future<SavedSignature> saveSignature({
    required String label,
    required String signerName,
    required List<SignatureStroke> strokes,
    String inkHex = '#1F2937',
  }) async {
    final sig = await ref.read(vaultServiceProvider).saveSignature(
          label: label,
          signerName: signerName,
          strokes: strokes,
          inkHex: inkHex,
        );
    _syncState(clearError: true);
    return sig;
  }

  /// Deletes a saved signature from the vault.
  Future<void> deleteSignature(String signatureId) async {
    await ref.read(vaultServiceProvider).deleteSignature(signatureId);
    _syncState(clearError: true);
  }

  /// Signs [document] using [PureDartPdfSigner], stores the encrypted signed
  /// PDF in the vault, and returns the updated document + [SignedPdfResult].
  Future<({VaultDocument document, SignedPdfResult result})> signDocument({
    required VaultDocument document,
    required String signerName,
    required List<SignatureStroke> strokes,
    String inkHex = '#1F2937',
  }) async {
    final vault = ref.read(vaultServiceProvider);
    final signer = ref.read(pdfSignerProvider);
    final now = ref.read(folioClockProvider).now().toUtc();
    final originalBytes = await vault.readDocumentBytes(document.id);

    final excerpt = document.ocrText.isNotEmpty
        ? document.ocrText
        : document.notes;

    final result = signer.signDocument(
      documentTitle: document.title,
      documentId: document.id,
      categoryLabel: document.category.label,
      originalBytes: originalBytes,
      signerName: signerName,
      strokes: strokes,
      signedAt: now,
      bodyExcerpt: excerpt,
      inkHex: inkHex,
    );

    final updated = await vault.attachSignedPdf(
      documentId: document.id,
      signedPdfBytes: result.pdfBytes,
      signerName: result.signerName,
      signedAt: now,
      signedPdfSha256Hex: result.pdfSha256Hex,
      auditHashHex: result.auditHashHex,
      stampSummary: 'Certified signature (${result.strokeCount} strokes)',
      pageCount: result.pageCount,
    );
    _syncState(clearError: true);
    return (document: updated, result: result);
  }

  /// Flattens interactively placed stamps from the PDF Reader into a new linked
  /// multi-page signed PDF revision encrypted inside the vault.
  Future<({VaultDocument document, SignedPdfResult result})> stampDocumentPages({
    required VaultDocument document,
    required List<ParsedPdfPage> pages,
    required List<PdfPlacedStamp> stamps,
    required String signerName,
    String? watermarkText,
    bool stripMetadata = false,
  }) async {
    final vault = ref.read(vaultServiceProvider);
    final signer = ref.read(pdfSignerProvider);
    final now = ref.read(folioClockProvider).now().toUtc();
    final originalBytes = await vault.readDocumentBytes(document.id);

    final result = signer.stampMultiPageDocument(
      documentTitle: document.title,
      documentId: document.id,
      categoryLabel: document.category.label,
      originalBytes: originalBytes,
      pages: pages,
      stamps: stamps,
      signerName: signerName,
      signedAt: now,
      watermarkText: watermarkText,
      stripMetadata: stripMetadata,
    );

    final touchedPages =
        (stamps.map((s) => s.pageIndex + 1).toSet().toList()..sort()).join(', ');
    final summary =
        '${stamps.length} ${stamps.length == 1 ? 'stamp' : 'stamps'} on page${touchedPages.contains(',') ? 's' : ''} $touchedPages';

    final updated = await vault.attachSignedPdf(
      documentId: document.id,
      signedPdfBytes: result.pdfBytes,
      signerName: result.signerName,
      signedAt: now,
      signedPdfSha256Hex: result.pdfSha256Hex,
      auditHashHex: result.auditHashHex,
      stampSummary: summary,
      pageCount: result.pageCount,
      isWatermarked: result.isWatermarked,
    );
    _syncState(clearError: true);
    return (document: updated, result: result);
  }

  /// Generates a diagonal-watermarked verification PDF copy with metadata
  /// stripped for safe sharing with schools, clinics, or landlords.
  Future<Uint8List> buildWatermarkedCopy(
    VaultDocument document, {
    bool useSignedRevision = false,
    String? customWatermarkText,
    bool stripMetadata = true,
  }) async {
    final vault = ref.read(vaultServiceProvider);
    final parser = ref.read(pdfParserProvider);
    final signer = ref.read(pdfSignerProvider);
    final now = ref.read(folioClockProvider).now().toUtc();

    Uint8List? bytes;
    if (useSignedRevision && document.isSigned) {
      bytes = await vault.readSignedPdfBytes(document.id);
    }
    bytes ??= await vault.readDocumentBytes(document.id);

    final parsed = parser.parse(
      bytes,
      fallbackTitle: document.title,
      fallbackText:
          document.ocrText.isNotEmpty ? document.ocrText : document.notes,
    );

    return signer.exportWatermarkedCopy(
      documentTitle: document.title,
      pages: parsed.pages,
      exportedAt: now,
      originalBytes: bytes,
      customWatermarkText: customWatermarkText,
      stripMetadata: stripMetadata,
    );
  }

  /// Decrypts the original bytes of a document.
  Future<Uint8List> readDocumentBytes(String documentId) {
    return ref.read(vaultServiceProvider).readDocumentBytes(documentId);
  }

  /// Decrypts the signed PDF bytes attached to a document, if any.
  Future<Uint8List?> readSignedPdfBytes(String documentId) {
    return ref.read(vaultServiceProvider).readSignedPdfBytes(documentId);
  }

  /// Decrypts a specific signed revision PDF attached to a document.
  Future<Uint8List?> readSignedRevisionBytes(
    String documentId,
    String revisionId,
  ) {
    return ref
        .read(vaultServiceProvider)
        .readSignedRevisionBytes(documentId, revisionId);
  }

  void _syncState({bool? isInitialized, bool clearError = false}) {
    final vault = ref.read(vaultServiceProvider);
    final active = vault.activeDocuments;
    final now = ref.read(folioClockProvider).now().toUtc();
    _searchIndex.rebuild(active);
    final hits = _searchIndex.search(
      state.searchQuery,
      category: state.selectedCategory,
    );
    final alerts = vault.upcomingExpirations(now: now);
    final radar = ExpirationRadarSummary.fromDocuments(active, now);

    state = state.copyWith(
      isInitialized: isInitialized ?? state.isInitialized,
      isUnlocked: vault.isUnlocked,
      documents: active,
      deletedDocuments: vault.deletedDocuments,
      savedSignatures: vault.savedSignatures,
      expirationAlerts: alerts,
      expirationRadar: radar,
      searchResults: hits,
      clearError: clearError,
    );
  }

  Future<void> _resolveAndUnlockVault() async {
    final vault = ref.read(vaultServiceProvider);
    final override = ref.read(initialVaultMasterKeyProvider);
    if (override != null) {
      final copy = Uint8List.fromList(override);
      _lastDek = copy;
      await vault.unlockWithMasterKey(copy);
      return;
    }

    final keyStore = ref.read(vaultKeyStoreProvider);
    await _migrateLegacySharedPrefsKey(keyStore);

    final kek = await _readRecoveryKek();
    final storedDek = await keyStore.readVaultDek();

    if (storedDek != null) {
      await vault.unlockWithDek(storedDek);
      _lastDek = storedDek;
      if (kek != null) {
        await _ensureDekWrappedUnderKek(vault, storedDek, kek);
      }
      return;
    }

    if (kek != null) {
      if (await vault.hasWrappedDek()) {
        final unwrappedDek = await vault.unwrapDekWithKek(kek);
        await keyStore.writeVaultDek(unwrappedDek);
        await vault.unlockWithDek(unwrappedDek);
        _lastDek = unwrappedDek;
        return;
      }
      if (await vault.hasCatalog()) {
        // Legacy pre-envelope vault encrypted directly under the recovery KEK.
        await vault.unlockWithDek(kek);
        await keyStore.writeVaultDek(kek);
        await vault.wrapActiveDekWithKek(kek);
        _lastDek = Uint8List.fromList(kek);
        return;
      }
      final freshDek = _generateRandomKey();
      await keyStore.writeVaultDek(freshDek);
      await vault.unlockWithDek(freshDek);
      await vault.wrapActiveDekWithKek(kek);
      _lastDek = freshDek;
      return;
    }

    final freshDek = _generateRandomKey();
    await keyStore.writeVaultDek(freshDek);
    await vault.unlockWithDek(freshDek);
    _lastDek = freshDek;
  }

  /// One-shot migration for legacy builds that stored a plaintext base64 key in
  /// `SharedPreferences` under `'folio.local_vault_key.v1'`. Copies any valid
  /// 32-byte key into [VaultKeyStore] and immediately deletes the plaintext
  /// entry from `SharedPreferences`.
  Future<void> _migrateLegacySharedPrefsKey(VaultKeyStore keyStore) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final legacyEncoded = prefs.getString(_kLegacySharedPrefsKey);
      if (legacyEncoded == null) return;

      Uint8List? legacyKey;
      try {
        final decoded = base64Decode(legacyEncoded);
        if (decoded.length == 32) {
          legacyKey = Uint8List.fromList(decoded);
        }
      } on FormatException {
        legacyKey = null;
      }

      if (legacyKey != null && await keyStore.readVaultDek() == null) {
        await keyStore.writeVaultDek(legacyKey);
      }
      await prefs.remove(_kLegacySharedPrefsKey);
    } on Object {
      // SharedPreferences unavailable in isolated environments; never write a key there.
    }
  }

  Future<Uint8List?> _readRecoveryKek() async {
    try {
      final authState = await ref.read(authNotifierProvider.future);
      final key = authState.masterEncryptionKey;
      if (key != null && key.length == 32) {
        return Uint8List.fromList(key);
      }
    } on Object {
      // Auth store unavailable or not configured yet.
    }
    return null;
  }

  Future<void> _wrapActiveDekIfUnlocked(Uint8List kek) async {
    final vault = ref.read(vaultServiceProvider);
    if (!vault.isUnlocked) return;
    await vault.wrapActiveDekWithKek(kek);
  }

  Future<void> _ensureDekWrappedUnderKek(
    VaultService vault,
    Uint8List activeDek,
    Uint8List kek,
  ) async {
    if (await vault.hasWrappedDek()) {
      try {
        final existing = await vault.unwrapDekWithKek(kek);
        if (_bytesEqual(existing, activeDek)) {
          return;
        }
      } on VaultIntegrityException {
        // KEK changed or wrap needs refresh; re-wrap active DEK below.
      }
    }
    await vault.wrapActiveDekWithKek(kek);
  }

  static bool _bytesEqual(Uint8List? a, Uint8List? b) {
    if (a == null || b == null || a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static Uint8List _generateRandomKey() {
    final rng = Random.secure();
    return Uint8List.fromList(List<int>.generate(32, (_) => rng.nextInt(256)));
  }
}

final folioVaultProvider =
    NotifierProvider<FolioVaultNotifier, FolioVaultState>(
  FolioVaultNotifier.new,
);
