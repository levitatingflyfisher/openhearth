import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/memory_mute.dart';
import '../models/memory_reel.dart';
import '../models/photo_asset.dart';
import '../services/dam_service.dart';
import '../services/device_photo_importer.dart';
import '../services/lucida_backup_serializer.dart';
import '../services/library_service.dart';
import '../services/library_storage.dart';
import '../services/locked_folder_service.dart';
import '../services/memory_search_service.dart';
import '../services/punctum_bridge.dart';
import '../services/video_thumbnail_cache.dart';

const String _kThemePrefKey = 'lucida.theme_mode.v1';
const String _kVideoVolumeModePrefKey = 'lucida.video_volume_mode.v1';
const String _kVideoLastMutedPrefKey = 'lucida.video_last_muted.v1';

/// Controls whether newly opened videos start muted, unmuted, or remember the
/// last mute/unmute selection across all videos (library and Private Vault).
enum VideoVolumeMode {
  rememberLast('remember_last', 'Remember'),
  alwaysMuted('always_muted', 'Muted'),
  alwaysOn('always_on', 'Sound on');

  const VideoVolumeMode(this.storageValue, this.label);
  final String storageValue;
  final String label;

  static VideoVolumeMode fromStorage(String? raw) {
    for (final value in values) {
      if (value.storageValue == raw) return value;
    }
    return VideoVolumeMode.rememberLast;
  }
}

/// Persisted video volume behavior and last user mute toggle.
@immutable
class VideoVolumePreference {
  const VideoVolumePreference({
    this.mode = VideoVolumeMode.rememberLast,
    this.lastMuted = true,
  });

  final VideoVolumeMode mode;
  final bool lastMuted;

  /// Whether a newly opened video should start muted.
  bool get initialMuted {
    switch (mode) {
      case VideoVolumeMode.rememberLast:
        return lastMuted;
      case VideoVolumeMode.alwaysMuted:
        return true;
      case VideoVolumeMode.alwaysOn:
        return false;
    }
  }

  String get summaryLabel {
    switch (mode) {
      case VideoVolumeMode.rememberLast:
        return lastMuted
            ? 'Sticky: stays muted or on from last video (currently muted)'
            : 'Sticky: stays muted or on from last video (currently sound on)';
      case VideoVolumeMode.alwaysMuted:
        return 'Every video starts muted';
      case VideoVolumeMode.alwaysOn:
        return 'Every video starts with sound on';
    }
  }

  VideoVolumePreference copyWith({
    VideoVolumeMode? mode,
    bool? lastMuted,
  }) {
    return VideoVolumePreference(
      mode: mode ?? this.mode,
      lastMuted: lastMuted ?? this.lastMuted,
    );
  }
}

/// Quick filter pills shown on the Library screen.
enum LibraryFilter {
  all('All'),
  favorites('Favorites'),
  picks('Picks'),
  stacks('Stacks'),
  people('People'),
  places('Places'),
  punctumDays('Punctum Days');

  const LibraryFilter(this.label);
  final String label;
}

/// Backing storage provider (override in tests with [InMemoryLucidaStorage]).
final lucidaStorageProvider = Provider<LucidaStorageBackend>(
  (_) => FileLucidaStorage(),
);

/// Phone-first photo picker & local folder scanner (override in tests).
final devicePhotoImporterProvider = Provider<DevicePhotoImporter>(
  (_) => LocalDevicePhotoImporter(),
);

/// Deterministic clock provider for throwbacks, dayKeys, and backup timestamps.
final lucidaClockProvider = Provider<Clock>((_) => const Clock());

/// Pluggable local semantic embedder provider (ready for SigLIP 2 ONNX).
final semanticEmbedderProvider = Provider<SemanticEmbedder>(
  (_) => const DeterministicLocalEmbedder(),
);

/// Core in-place photo library service.
final lucidaLibraryServiceProvider = Provider<LucidaLibraryService>((ref) {
  return LucidaLibraryService(
    storage: ref.watch(lucidaStorageProvider),
    embedder: ref.watch(semanticEmbedderProvider),
    libraryClock: ref.watch(lucidaClockProvider),
  );
});

/// AEAD-encrypted Locked Folder service backed by `sanctuary_auth_core`.
final lucidaLockedFolderServiceProvider = Provider<LockedFolderService>((ref) {
  return LockedFolderService(
    storage: ref.watch(lucidaStorageProvider),
    lockedClock: ref.watch(lucidaClockProvider),
  );
});

/// Shared OpenHearth `.ohbk` backup serializer for `sanctuary_backup_ui`.
final lucidaBackupSerializerProvider =
    Provider<LucidaBackupSerializer>((ref) {
  return LucidaBackupSerializer(
    ref.watch(lucidaLibraryServiceProvider),
    lockedFolder: ref.watch(lucidaLockedFolderServiceProvider),
    backupClock: ref.watch(lucidaClockProvider),
  );
});

/// Canonical OpenHearth backup configuration for Lucida.
final lucidaBackupConfig = SanctuaryBackupConfig(
  appId: 'lucida',
  aadContext: 'lucida-backup/v1',
  appDisplayName: 'Lucida',
  restoreReplaceConsequence:
      'All Lucida ratings, non-destructive edits, tags, smart albums, '
      'memory mutes, encrypted Locked Folder items, and Punctum day links on '
      'this device will be replaced with the backup. Original photo files on '
      'your folders remain untouched.',
  onAfterRestore: (ref) {
    ref.read(lucidaProvider.notifier).refreshFromService();
  },
);

/// Theme preference notifier persisted locally via [SharedPreferences].
class LucidaThemeModeNotifier extends Notifier<OhThemeModePreference> {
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
      // Keep default theme if preferences are unavailable.
    }
  }

  Future<void> setPreference(OhThemeModePreference preference) async {
    state = preference;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kThemePrefKey, preference.storageValue);
    } on Object {
      // Keep in-memory preference if storage write fails.
    }
  }
}

final lucidaThemeModeProvider =
    NotifierProvider<LucidaThemeModeNotifier, OhThemeModePreference>(
  LucidaThemeModeNotifier.new,
);

/// Sticky video volume preference notifier persisted locally via
/// [SharedPreferences].
class LucidaVideoVolumeNotifier extends Notifier<VideoVolumePreference> {
  bool _modeSetInSession = false;
  bool _mutedSetInSession = false;

  @override
  VideoVolumePreference build() {
    _modeSetInSession = false;
    _mutedSetInSession = false;
    unawaited(_loadSaved());
    return const VideoVolumePreference();
  }

  Future<void> _loadSaved() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedMode = prefs.getString(_kVideoVolumeModePrefKey);
      final savedMuted = prefs.getBool(_kVideoLastMutedPrefKey);
      state = state.copyWith(
        mode: (!_modeSetInSession && savedMode != null)
            ? VideoVolumeMode.fromStorage(savedMode)
            : null,
        lastMuted:
            (!_mutedSetInSession && savedMuted != null) ? savedMuted : null,
      );
    } on Object {
      // Keep default preference if SharedPreferences is unavailable.
    }
  }

  Future<void> setMode(VideoVolumeMode mode) async {
    _modeSetInSession = true;
    state = state.copyWith(mode: mode);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kVideoVolumeModePrefKey, mode.storageValue);
    } on Object {
      // Keep in-memory state if storage write fails.
    }
  }

  Future<void> recordUserMuteChoice(bool muted) async {
    _mutedSetInSession = true;
    if (state.lastMuted != muted) {
      state = state.copyWith(lastMuted: muted);
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kVideoLastMutedPrefKey, muted);
    } on Object {
      // Keep in-memory state if storage write fails.
    }
  }
}

final lucidaVideoVolumeProvider =
    NotifierProvider<LucidaVideoVolumeNotifier, VideoVolumePreference>(
  LucidaVideoVolumeNotifier.new,
);

/// Immutable UI snapshot for Lucida Photo Vault.
@immutable
class LucidaState {
  const LucidaState({
    this.isInitialized = false,
    this.assets = const [],
    this.archivedAssets = const [],
    this.deletedAssets = const [],
    this.memoryMutes = const MemoryMuteConfig(),
    this.lockedFolderConfigured = false,
    this.lockedFolderUnlocked = false,
    this.lockedFolderCount = 0,
    this.lockedEntries = const [],
    this.lockedFolders = const [],
    this.lockedDecryptedBytes = const {},
    this.lockedReels = const [],
    this.openReels = const [],
    this.dismissedOpenReelIds = const {},
    this.dismissedLockedReelIds = const {},
    this.smartAlbums = const [],
    this.smartAlbumCounts = const {},
    this.burstStacks = const [],
    this.stackByCoverId = const {},
    this.filteredLibraryAssets = const [],
    this.timelineSections = const [],
    this.openAssetsById = const {},
    this.lockedEntriesById = const {},
    this.throwbacks = const [],
    this.peopleClusters = const [],
    this.placeClusters = const [],
    this.duplicateGroups = const [],
    this.indexedFolders = const [],
    this.importedPunctumDays = const {},
    this.zoomLevel = TimelineZoomLevel.months,
    this.activeFilter = LibraryFilter.all,
    this.collapseBurstStacks = true,
    this.expandedStackIds = const {},
    this.batchMode = false,
    this.selectedIds = const {},
    this.searchQuery = '',
    this.includeArchivedInSearch = false,
    this.searchHits = const [],
    this.localMlEnabled = true,
    this.punctumBridgeEnabled = true,
    this.storageMode = LibraryStorageMode.indexInPlace,
    this.thumbnailPreviewMode = ThumbnailPreviewMode.sharpKeyFrames,
    this.samplePhotoCount = 0,
    this.hasSamplePhotos = false,
    this.mlQueueStatus = const MlIndexQueueStatus(
      enabled: true,
      embeddingModel: 'SigLIP-2-base-offline',
      faceModel: 'YuNet-SFace-offline',
      ocrModel: 'DocTR-Tesseract5-offline',
      indexedCount: 0,
      pendingCount: 0,
    ),
    this.lastIntegrityAudit,
    this.error,
  });

  final bool isInitialized;
  final List<PhotoAsset> assets;
  final List<PhotoAsset> archivedAssets;
  final List<PhotoAsset> deletedAssets;
  final MemoryMuteConfig memoryMutes;
  final bool lockedFolderConfigured;
  final bool lockedFolderUnlocked;
  final int lockedFolderCount;
  final List<LockedFolderEntry> lockedEntries;
  final List<String> lockedFolders;
  final Map<String, Uint8List> lockedDecryptedBytes;
  final List<MemoryReel> lockedReels;
  final List<MemoryReel> openReels;
  final Set<String> dismissedOpenReelIds;
  final Set<String> dismissedLockedReelIds;
  final List<SmartAlbum> smartAlbums;
  final Map<String, int> smartAlbumCounts;
  final List<BurstStack> burstStacks;
  final Map<String, BurstStack> stackByCoverId;
  final List<PhotoAsset> filteredLibraryAssets;
  final List<TimelineSection> timelineSections;
  final Map<String, PhotoAsset> openAssetsById;
  final Map<String, LockedFolderEntry> lockedEntriesById;
  final List<ThrowbackMemory> throwbacks;
  final List<PersonCluster> peopleClusters;
  final List<OfflinePlaceCluster> placeClusters;
  final List<DuplicateGroup> duplicateGroups;
  final List<String> indexedFolders;
  final Set<String> importedPunctumDays;
  final TimelineZoomLevel zoomLevel;
  final LibraryFilter activeFilter;
  final bool collapseBurstStacks;
  final Set<String> expandedStackIds;
  final bool batchMode;
  final Set<String> selectedIds;
  final String searchQuery;
  final bool includeArchivedInSearch;
  final List<MemorySearchHit> searchHits;
  final bool localMlEnabled;
  final bool punctumBridgeEnabled;
  final LibraryStorageMode storageMode;
  final ThumbnailPreviewMode thumbnailPreviewMode;
  final int samplePhotoCount;
  final bool hasSamplePhotos;
  final MlIndexQueueStatus mlQueueStatus;
  final IntegrityAuditReport? lastIntegrityAudit;
  final Object? error;

  bool get blurPreviewThumbnails =>
      thumbnailPreviewMode == ThumbnailPreviewMode.blurredPreviews;

  /// Finds an open photo (main Library or Archived shelf) by [id] in O(1).
  /// Never returns deleted or Locked Folder items.
  PhotoAsset? findOpenAsset(String id) => openAssetsById[id];

  /// Finds a decrypted Locked Folder entry by [id] in O(1). Always returns
  /// null when the Locked Folder is locked.
  LockedFolderEntry? findLockedEntry(String id) {
    if (!lockedFolderUnlocked) return null;
    return lockedEntriesById[id];
  }

  static List<PhotoAsset> computeFilteredLibraryAssets({
    required List<PhotoAsset> assets,
    required List<BurstStack> burstStacks,
    required LibraryFilter activeFilter,
    required bool collapseBurstStacks,
    required Set<String> expandedStackIds,
    required Set<String> importedPunctumDays,
  }) {
    List<PhotoAsset> base;
    switch (activeFilter) {
      case LibraryFilter.all:
        base = assets;
      case LibraryFilter.favorites:
        base = assets.where((a) => a.isFavorite).toList();
      case LibraryFilter.picks:
        base = assets.where((a) => a.cullFlag == CullFlag.pick).toList();
      case LibraryFilter.stacks:
        final multiIds = {
          for (final s in burstStacks)
            if (s.isMultiShot)
              for (final m in s.members) m.id,
        };
        base = assets.where((a) => multiIds.contains(a.id)).toList();
      case LibraryFilter.people:
        base = assets.where((a) => a.people.isNotEmpty).toList();
      case LibraryFilter.places:
        base = assets
            .where((a) => a.exif.placeLabel.isNotEmpty || a.exif.hasGps)
            .toList();
      case LibraryFilter.punctumDays:
        base = assets
            .where(
              (a) =>
                  a.punctumHighlight ||
                  importedPunctumDays.contains(a.dayKey),
            )
            .toList();
    }

    if (!collapseBurstStacks) return base;

    final hiddenMembers = <String>{};
    for (final stack in burstStacks) {
      if (!stack.isMultiShot) continue;
      if (expandedStackIds.contains(stack.stackId)) continue;
      for (final member in stack.members) {
        if (member.id != stack.bestShot.id) {
          hiddenMembers.add(member.id);
        }
      }
    }
    if (hiddenMembers.isEmpty) return base;
    return base.where((a) => !hiddenMembers.contains(a.id)).toList();
  }

  LucidaState copyWith({
    bool? isInitialized,
    List<PhotoAsset>? assets,
    List<PhotoAsset>? archivedAssets,
    List<PhotoAsset>? deletedAssets,
    MemoryMuteConfig? memoryMutes,
    bool? lockedFolderConfigured,
    bool? lockedFolderUnlocked,
    int? lockedFolderCount,
    List<LockedFolderEntry>? lockedEntries,
    List<String>? lockedFolders,
    Map<String, Uint8List>? lockedDecryptedBytes,
    List<MemoryReel>? lockedReels,
    List<MemoryReel>? openReels,
    Set<String>? dismissedOpenReelIds,
    Set<String>? dismissedLockedReelIds,
    List<SmartAlbum>? smartAlbums,
    Map<String, int>? smartAlbumCounts,
    List<BurstStack>? burstStacks,
    Map<String, BurstStack>? stackByCoverId,
    List<PhotoAsset>? filteredLibraryAssets,
    List<TimelineSection>? timelineSections,
    Map<String, PhotoAsset>? openAssetsById,
    Map<String, LockedFolderEntry>? lockedEntriesById,
    List<ThrowbackMemory>? throwbacks,
    List<PersonCluster>? peopleClusters,
    List<OfflinePlaceCluster>? placeClusters,
    List<DuplicateGroup>? duplicateGroups,
    List<String>? indexedFolders,
    Set<String>? importedPunctumDays,
    TimelineZoomLevel? zoomLevel,
    LibraryFilter? activeFilter,
    bool? collapseBurstStacks,
    Set<String>? expandedStackIds,
    bool? batchMode,
    Set<String>? selectedIds,
    String? searchQuery,
    bool? includeArchivedInSearch,
    List<MemorySearchHit>? searchHits,
    bool? localMlEnabled,
    bool? punctumBridgeEnabled,
    LibraryStorageMode? storageMode,
    ThumbnailPreviewMode? thumbnailPreviewMode,
    int? samplePhotoCount,
    bool? hasSamplePhotos,
    MlIndexQueueStatus? mlQueueStatus,
    IntegrityAuditReport? lastIntegrityAudit,
    Object? error,
    bool clearError = false,
  }) {
    return LucidaState(
      isInitialized: isInitialized ?? this.isInitialized,
      assets: assets ?? this.assets,
      archivedAssets: archivedAssets ?? this.archivedAssets,
      deletedAssets: deletedAssets ?? this.deletedAssets,
      memoryMutes: memoryMutes ?? this.memoryMutes,
      lockedFolderConfigured:
          lockedFolderConfigured ?? this.lockedFolderConfigured,
      lockedFolderUnlocked: lockedFolderUnlocked ?? this.lockedFolderUnlocked,
      lockedFolderCount: lockedFolderCount ?? this.lockedFolderCount,
      lockedEntries: lockedEntries ?? this.lockedEntries,
      lockedFolders: lockedFolders ?? this.lockedFolders,
      lockedDecryptedBytes: lockedDecryptedBytes ?? this.lockedDecryptedBytes,
      lockedReels: lockedReels ?? this.lockedReels,
      openReels: openReels ?? this.openReels,
      dismissedOpenReelIds: dismissedOpenReelIds ?? this.dismissedOpenReelIds,
      dismissedLockedReelIds:
          dismissedLockedReelIds ?? this.dismissedLockedReelIds,
      smartAlbums: smartAlbums ?? this.smartAlbums,
      smartAlbumCounts: smartAlbumCounts ?? this.smartAlbumCounts,
      burstStacks: burstStacks ?? this.burstStacks,
      stackByCoverId: stackByCoverId ?? this.stackByCoverId,
      filteredLibraryAssets:
          filteredLibraryAssets ?? this.filteredLibraryAssets,
      timelineSections: timelineSections ?? this.timelineSections,
      openAssetsById: openAssetsById ?? this.openAssetsById,
      lockedEntriesById: lockedEntriesById ?? this.lockedEntriesById,
      throwbacks: throwbacks ?? this.throwbacks,
      peopleClusters: peopleClusters ?? this.peopleClusters,
      placeClusters: placeClusters ?? this.placeClusters,
      duplicateGroups: duplicateGroups ?? this.duplicateGroups,
      indexedFolders: indexedFolders ?? this.indexedFolders,
      importedPunctumDays: importedPunctumDays ?? this.importedPunctumDays,
      zoomLevel: zoomLevel ?? this.zoomLevel,
      activeFilter: activeFilter ?? this.activeFilter,
      collapseBurstStacks: collapseBurstStacks ?? this.collapseBurstStacks,
      expandedStackIds: expandedStackIds ?? this.expandedStackIds,
      batchMode: batchMode ?? this.batchMode,
      selectedIds: selectedIds ?? this.selectedIds,
      searchQuery: searchQuery ?? this.searchQuery,
      includeArchivedInSearch:
          includeArchivedInSearch ?? this.includeArchivedInSearch,
      searchHits: searchHits ?? this.searchHits,
      localMlEnabled: localMlEnabled ?? this.localMlEnabled,
      punctumBridgeEnabled: punctumBridgeEnabled ?? this.punctumBridgeEnabled,
      storageMode: storageMode ?? this.storageMode,
      thumbnailPreviewMode: thumbnailPreviewMode ?? this.thumbnailPreviewMode,
      samplePhotoCount: samplePhotoCount ?? this.samplePhotoCount,
      hasSamplePhotos: hasSamplePhotos ?? this.hasSamplePhotos,
      mlQueueStatus: mlQueueStatus ?? this.mlQueueStatus,
      lastIntegrityAudit: lastIntegrityAudit ?? this.lastIntegrityAudit,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// Primary state controller for OpenHearth Lucida Photo Vault.
class LucidaNotifier extends Notifier<LucidaState> {
  Future<void>? _initFuture;

  @override
  LucidaState build() {
    Future.microtask(initialize);
    return const LucidaState();
  }

  Future<void> initialize() {
    if (state.isInitialized && state.error == null) {
      return Future<void>.value();
    }
    final existing = _initFuture;
    if (existing != null) return existing;
    final future = _runInitialize();
    _initFuture = future;
    return future;
  }

  Future<void> _runInitialize() async {
    try {
      await ref.read(lucidaLibraryServiceProvider).load();
      await ref.read(lucidaLockedFolderServiceProvider).loadStatus();
      _sync(isInitialized: true, clearError: true);
    } catch (e) {
      state = state.copyWith(isInitialized: true, error: e);
    } finally {
      _initFuture = null;
    }
  }

  /// Called on `AppLifecycleState.paused`, `hidden`, or `detached`.
  ///
  /// Cancels in-flight decrypt and video thumbnail queues, zeroizes unlocked
  /// Private Vault keys/bytes, and clears image caches in O(1) without any
  /// blocking I/O so returning to the app never freezes.
  void handleAppBackgrounded() {
    VideoThumbnailCache.instance.cancelAllPending();
    final lockedSvc = ref.read(lucidaLockedFolderServiceProvider);
    if (lockedSvc.isUnlocked ||
        lockedSvc.pendingDecryptCount > 0 ||
        lockedSvc.activeDecryptCount > 0) {
      lockedSvc.lock();
      _syncLockedFolderOnly(clearError: true);
    } else {
      lockedSvc.cancelPendingDecrypts();
    }
  }

  /// Called on `AppLifecycleState.resumed`.
  ///
  /// Never runs blocking synchronous I/O or full disk scans; simply ensures
  /// startup initialization completed cleanly if interrupted before finishing.
  void handleAppResumed() {
    final lockedSvc = ref.read(lucidaLockedFolderServiceProvider);
    if (state.lockedFolderUnlocked != lockedSvc.isUnlocked ||
        state.lockedFolderConfigured != lockedSvc.isConfigured) {
      _syncLockedFolderOnly(clearError: true);
    }
    if (!state.isInitialized || state.error != null) {
      unawaited(initialize());
    }
  }

  void refreshFromService() {
    _sync(isInitialized: true, clearError: true);
  }

  Future<void> loadSampleHouseholdLibrary() async {
    await ref.read(lucidaLibraryServiceProvider).seedSampleHouseholdLibrary();
    _sync(clearError: true);
  }

  Future<int> removeSamplePhotos() async {
    final removedCount =
        await ref.read(lucidaLibraryServiceProvider).removeSamplePhotos();
    _sync(clearError: true);
    return removedCount;
  }

  Future<void> setStorageMode(LibraryStorageMode mode) async {
    await ref.read(lucidaLibraryServiceProvider).setStorageMode(mode);
    state = state.copyWith(storageMode: mode, clearError: true);
  }

  Future<void> setThumbnailPreviewMode(ThumbnailPreviewMode mode) async {
    await ref.read(lucidaLibraryServiceProvider).setThumbnailPreviewMode(mode);
    state = state.copyWith(thumbnailPreviewMode: mode, clearError: true);
  }

  Future<PhotoAsset> revertAssetToRevision(
    String assetId,
    int revisionNumber,
  ) async {
    final reverted = await ref
        .read(lucidaLibraryServiceProvider)
        .revertAssetToRevision(assetId, revisionNumber);
    _sync(clearError: true);
    return reverted;
  }

  Future<PhotoImportSummary> _ingestPickedList(
    List<PickedDevicePhoto> photos, {
    required FolderScanStatus status,
    required String emptyMessage,
  }) async {
    if (photos.isEmpty) {
      return PhotoImportSummary(
        importedCount: 0,
        duplicateCount: 0,
        status: status,
        message: emptyMessage,
      );
    }

    final svc = ref.read(lucidaLibraryServiceProvider);
    var imported = 0;
    var duplicates = 0;
    for (final photo in photos) {
      final res = await svc.ingestInPlace(
        sourcePath: photo.sourcePath,
        fileBytes: photo.fileBytes,
        capturedAt: photo.capturedAt,
        title: photo.fileName,
        mediaType: photo.mediaType,
        durationMs: photo.durationMs,
        skipIfDuplicate: true,
        persist: false,
      );
      if (res.isExactDuplicate) {
        duplicates++;
      } else {
        imported++;
      }
    }
    if (imported > 0) {
      await svc.persistNow();
    }
    _sync(clearError: true);

    final modeWord = svc.storageMode == LibraryStorageMode.managedVersioned
        ? 'organized into YYYY/MM/ vault'
        : 'indexed in place';
    String msg;
    if (imported > 0 && duplicates > 0) {
      msg = 'Added $imported ${imported == 1 ? 'photo' : 'photos'} '
          '($modeWord); skipped $duplicates already in library.';
    } else if (imported > 0) {
      msg = 'Added $imported ${imported == 1 ? 'photo' : 'photos'} ($modeWord).';
    } else {
      msg = 'All $duplicates ${duplicates == 1 ? 'photo is' : 'photos are'} '
          'already in your library.';
    }
    return PhotoImportSummary(
      importedCount: imported,
      duplicateCount: duplicates,
      status: FolderScanStatus.ok,
      message: msg,
    );
  }

  Future<PhotoImportSummary> pickAndImportPhotos() async {
    final importer = ref.read(devicePhotoImporterProvider);
    final picked = await importer.pickPhotosFromPhone();
    return _ingestPickedList(
      picked,
      status: FolderScanStatus.empty,
      emptyMessage: 'No photos selected.',
    );
  }

  Future<PhotoImportSummary> scanPhoneCameraAndPictures() async {
    final importer = ref.read(devicePhotoImporterProvider);
    final scan = await importer.scanPhoneCameraAndPictures();
    if (scan.status != FolderScanStatus.ok) {
      return PhotoImportSummary(
        importedCount: 0,
        duplicateCount: 0,
        status: scan.status,
        message: scan.message,
      );
    }
    return _ingestPickedList(
      scan.photos,
      status: scan.status,
      emptyMessage: scan.message,
    );
  }

  Future<PhotoImportSummary> importFromCustomPath(String rawPath) async {
    final importer = ref.read(devicePhotoImporterProvider);
    final scan = await importer.scanCustomPath(rawPath);
    if (scan.status != FolderScanStatus.ok) {
      return PhotoImportSummary(
        importedCount: 0,
        duplicateCount: 0,
        status: scan.status,
        message: scan.message,
      );
    }
    return _ingestPickedList(
      scan.photos,
      status: scan.status,
      emptyMessage: scan.message,
    );
  }

  Future<IngestResult> ingestPhoto({
    required String sourcePath,
    Uint8List? fileBytes,
    DateTime? capturedAt,
    String title = '',
    String caption = '',
    List<String> people = const [],
    List<String> tags = const [],
    PhotoExifMetadata exif = const PhotoExifMetadata(),
    PhotoClearance clearance = PhotoClearance.household,
  }) async {
    final result =
        await ref.read(lucidaLibraryServiceProvider).ingestInPlace(
              sourcePath: sourcePath,
              fileBytes: fileBytes,
              capturedAt: capturedAt,
              title: title,
              caption: caption,
              people: people,
              tags: tags,
              exif: exif,
              clearance: clearance,
            );
    _sync(clearError: true);
    return result;
  }

  void setZoomLevel(TimelineZoomLevel zoom) {
    final sections = MemorySearchService.groupTimeline(
      state.filteredLibraryAssets,
      zoom,
    );
    state = state.copyWith(zoomLevel: zoom, timelineSections: sections);
  }

  void setFilter(LibraryFilter filter) {
    final filtered = LucidaState.computeFilteredLibraryAssets(
      assets: state.assets,
      burstStacks: state.burstStacks,
      activeFilter: filter,
      collapseBurstStacks: state.collapseBurstStacks,
      expandedStackIds: state.expandedStackIds,
      importedPunctumDays: state.importedPunctumDays,
    );
    final sections = MemorySearchService.groupTimeline(
      filtered,
      state.zoomLevel,
    );
    state = state.copyWith(
      activeFilter: filter,
      filteredLibraryAssets: filtered,
      timelineSections: sections,
    );
  }

  void toggleCollapseStacks() {
    final nextCollapse = !state.collapseBurstStacks;
    final filtered = LucidaState.computeFilteredLibraryAssets(
      assets: state.assets,
      burstStacks: state.burstStacks,
      activeFilter: state.activeFilter,
      collapseBurstStacks: nextCollapse,
      expandedStackIds: state.expandedStackIds,
      importedPunctumDays: state.importedPunctumDays,
    );
    final sections = MemorySearchService.groupTimeline(
      filtered,
      state.zoomLevel,
    );
    state = state.copyWith(
      collapseBurstStacks: nextCollapse,
      filteredLibraryAssets: filtered,
      timelineSections: sections,
    );
  }

  void toggleStackExpanded(String stackId) {
    final next = Set<String>.from(state.expandedStackIds);
    if (next.contains(stackId)) {
      next.remove(stackId);
    } else {
      next.add(stackId);
    }
    final filtered = LucidaState.computeFilteredLibraryAssets(
      assets: state.assets,
      burstStacks: state.burstStacks,
      activeFilter: state.activeFilter,
      collapseBurstStacks: state.collapseBurstStacks,
      expandedStackIds: next,
      importedPunctumDays: state.importedPunctumDays,
    );
    final sections = MemorySearchService.groupTimeline(
      filtered,
      state.zoomLevel,
    );
    state = state.copyWith(
      expandedStackIds: next,
      filteredLibraryAssets: filtered,
      timelineSections: sections,
    );
  }

  void toggleBatchMode([bool? enabled]) {
    final next = enabled ?? !state.batchMode;
    state = state.copyWith(
      batchMode: next,
      selectedIds: next ? state.selectedIds : const {},
    );
  }

  void toggleSelection(String assetId) {
    final next = Set<String>.from(state.selectedIds);
    if (next.contains(assetId)) {
      next.remove(assetId);
    } else {
      next.add(assetId);
    }
    state = state.copyWith(batchMode: true, selectedIds: next);
  }

  void clearSelection() {
    state = state.copyWith(batchMode: false, selectedIds: const {});
  }

  Future<void> updateAsset(PhotoAsset updated) async {
    await ref.read(lucidaLibraryServiceProvider).updateAsset(updated);
    _sync(clearError: true);
  }

  Future<void> applyBatchEdit(DamBatchEdit edit) async {
    if (state.selectedIds.isEmpty) return;
    await ref
        .read(lucidaLibraryServiceProvider)
        .applyBatchEdit(state.selectedIds, edit);
    _sync(clearError: true);
  }

  // ---------------------------------------------------------------------------
  // System 1: Archive (Out of Sight, Non-Destructive Shelf)
  // ---------------------------------------------------------------------------

  Future<PhotoAsset?> archiveAsset(String assetId) async {
    final archived =
        await ref.read(lucidaLibraryServiceProvider).archiveAsset(assetId);
    final nextSelected = Set<String>.from(state.selectedIds)..remove(assetId);
    state = state.copyWith(selectedIds: nextSelected);
    _sync(clearError: true);
    return archived;
  }

  Future<List<PhotoAsset>> archiveSelected() async {
    final ids = state.selectedIds.toList();
    if (ids.isEmpty) return const [];
    final archived =
        await ref.read(lucidaLibraryServiceProvider).archiveAssets(ids);
    state = state.copyWith(batchMode: false, selectedIds: const {});
    _sync(clearError: true);
    return archived;
  }

  Future<PhotoAsset?> unarchiveAsset(String assetId) async {
    final restored =
        await ref.read(lucidaLibraryServiceProvider).unarchiveAsset(assetId);
    _sync(clearError: true);
    return restored;
  }

  Future<void> unarchiveAssets(Iterable<String> assetIds) async {
    await ref.read(lucidaLibraryServiceProvider).unarchiveAssets(assetIds);
    _sync(clearError: true);
  }

  // ---------------------------------------------------------------------------
  // System 2: Memory Mutes (Suppress from Throwbacks Only)
  // ---------------------------------------------------------------------------

  Future<void> setPersonMutedInMemories(String personName, bool muted) async {
    await ref
        .read(lucidaLibraryServiceProvider)
        .setPersonMutedInMemories(personName, muted);
    _sync(clearError: true);
  }

  Future<MutedDateRange> addMutedDateRange({
    required String label,
    required String startDay,
    required String endDay,
    bool muteAnniversaries = true,
  }) async {
    final range =
        await ref.read(lucidaLibraryServiceProvider).addMutedDateRange(
              label: label,
              startDay: startDay,
              endDay: endDay,
              muteAnniversaries: muteAnniversaries,
            );
    _sync(clearError: true);
    return range;
  }

  Future<void> removeMutedDateRange(String rangeId) async {
    await ref
        .read(lucidaLibraryServiceProvider)
        .removeMutedDateRange(rangeId);
    _sync(clearError: true);
  }

  Future<void> setAssetMutedInMemories(String assetId, bool muted) async {
    await ref
        .read(lucidaLibraryServiceProvider)
        .setAssetMutedInMemories(assetId, muted);
    _sync(clearError: true);
  }

  // ---------------------------------------------------------------------------
  // System 3: Locked Folder (ChaCha20-Poly1305 AEAD + PIN/Passphrase)
  // ---------------------------------------------------------------------------

  Future<void> setupLockedFolderPassphrase(String passphrase) async {
    await ref
        .read(lucidaLockedFolderServiceProvider)
        .setupPassphrase(passphrase);
    _syncLockedFolderOnly(clearError: true);
  }

  Future<bool> unlockLockedFolder(String passphrase) async {
    final ok =
        await ref.read(lucidaLockedFolderServiceProvider).unlock(passphrase);
    _syncLockedFolderOnly(clearError: true);
    return ok;
  }

  void lockLockedFolder() {
    ref.read(lucidaLockedFolderServiceProvider).lock();
    _syncLockedFolderOnly(clearError: true);
  }

  /// Refreshes ONLY Locked Folder state without recomputing open-library
  /// stacks, throwbacks, clusters, or search indices.
  void refreshLockedFolderState() {
    _syncLockedFolderOnly(clearError: true);
  }

  /// Encrypts [assetId] into the AEAD Locked Folder and removes it completely
  /// from the open catalog so zero title/caption/tags/people/EXIF leak.
  Future<LockedFolderEntry?> moveAssetToLockedFolder(String assetId) async {
    final lib = ref.read(lucidaLibraryServiceProvider);
    final lockedSvc = ref.read(lucidaLockedFolderServiceProvider);
    final asset = lib.getAsset(assetId);
    if (asset == null) return null;

    final entry = await lockedSvc.lockAsset(asset, removeOpenBytes: true);
    await lib.removeAssetForLockedFolder(assetId);
    final nextSelected = Set<String>.from(state.selectedIds)..remove(assetId);
    state = state.copyWith(selectedIds: nextSelected);
    _sync(clearError: true);
    return entry;
  }

  Future<List<LockedFolderEntry>> moveSelectedToLockedFolder() async {
    final ids = state.selectedIds.toList();
    final lib = ref.read(lucidaLibraryServiceProvider);
    final lockedSvc = ref.read(lucidaLockedFolderServiceProvider);
    final targets = <PhotoAsset>[
      for (final id in ids)
        if (lib.getAsset(id) != null) lib.getAsset(id)!,
    ];
    if (targets.isEmpty) return const [];
    final moved = await lockedSvc.lockAssets(targets, removeOpenBytes: true);
    await lib.removeAssetsForLockedFolder(targets.map((a) => a.id));
    state = state.copyWith(batchMode: false, selectedIds: const {});
    _sync(clearError: true);
    return moved;
  }

  /// Decrypts [assetId] from the AEAD Locked Folder, verifies integrity,
  /// restores it into the open Library, and shreds the `.lclock` blob.
  Future<PhotoAsset> restoreFromLockedFolder(String assetId) async {
    final lib = ref.read(lucidaLibraryServiceProvider);
    final lockedSvc = ref.read(lucidaLockedFolderServiceProvider);
    final restored = await lockedSvc.unlockAndRestoreAsset(
      assetId,
      restoreOpenBytes: true,
    );
    final openAsset = await lib.restoreAssetFromLockedFolder(
      restored.asset,
      bytes: restored.bytes,
    );
    _sync(clearError: true);
    return openAsset;
  }

  Future<FolioVitalHandoff> buildFolioVitalExport(String assetId) {
    return ref
        .read(lucidaLockedFolderServiceProvider)
        .buildFolioVitalExport(assetId);
  }

  Future<LockedFolderEntry> updateLockedAsset(PhotoAsset updated) async {
    final entry = await ref
        .read(lucidaLockedFolderServiceProvider)
        .updateLockedAsset(updated);
    _syncLockedFolderOnly(clearError: true);
    return entry;
  }

  Future<String> createLockedFolder(String name) async {
    final clean = await ref
        .read(lucidaLockedFolderServiceProvider)
        .createLockedFolder(name);
    _syncLockedFolderOnly(clearError: true);
    return clean;
  }

  Future<LockedFolderEntry> moveLockedAssetToFolder(
    String assetId,
    String folderName,
  ) async {
    final entry = await ref
        .read(lucidaLockedFolderServiceProvider)
        .moveLockedAssetToFolder(assetId, folderName);
    _syncLockedFolderOnly(clearError: true);
    return entry;
  }

  Future<LockedFolderEntry> revertLockedAssetToRevision(
    String assetId,
    int revisionNumber,
  ) async {
    final entry = await ref
        .read(lucidaLockedFolderServiceProvider)
        .revertLockedAssetToRevision(assetId, revisionNumber);
    _syncLockedFolderOnly(clearError: true);
    return entry;
  }

  Future<({LockedFolderEntry entry, Uint8List? bytes})?> deleteLockedAsset(
    String assetId,
  ) async {
    final removed = await ref
        .read(lucidaLockedFolderServiceProvider)
        .deleteLockedAsset(assetId);
    _syncLockedFolderOnly(clearError: true);
    return removed;
  }

  Future<LockedFolderEntry> restoreDeletedLockedAsset(
    PhotoAsset asset,
    Uint8List? bytes,
  ) async {
    final entry = await ref
        .read(lucidaLockedFolderServiceProvider)
        .restoreDeletedLockedAsset(asset, bytes);
    _syncLockedFolderOnly(clearError: true);
    return entry;
  }

  Future<MemoryReel> addLockedReel({
    required String title,
    required List<String> assetIds,
  }) async {
    final reel = await ref
        .read(lucidaLockedFolderServiceProvider)
        .addLockedReel(title: title, assetIds: assetIds);
    _syncLockedFolderOnly(clearError: true);
    return reel;
  }

  Future<void> deleteLockedReel(String reelId) async {
    await ref
        .read(lucidaLockedFolderServiceProvider)
        .deleteLockedReel(reelId);
    _syncLockedFolderOnly(clearError: true);
  }

  Future<void> restoreDismissedLockedReels() async {
    await ref
        .read(lucidaLockedFolderServiceProvider)
        .restoreDismissedLockedReels();
    _syncLockedFolderOnly(clearError: true);
  }

  Future<MemoryReel> addOpenReel({
    required String title,
    required List<String> assetIds,
  }) async {
    final reel = await ref
        .read(lucidaLibraryServiceProvider)
        .addOpenReel(title: title, assetIds: assetIds);
    _sync(clearError: true);
    return reel;
  }

  Future<void> deleteOpenReel(String reelId) async {
    await ref.read(lucidaLibraryServiceProvider).deleteOpenReel(reelId);
    _sync(clearError: true);
  }

  Future<void> restoreDismissedOpenReels() async {
    await ref.read(lucidaLibraryServiceProvider).restoreDismissedOpenReels();
    _sync(clearError: true);
  }

  // ---------------------------------------------------------------------------
  // Soft Delete, Search, Smart Albums, Integrity, Punctum Bridge
  // ---------------------------------------------------------------------------

  Future<PhotoAsset?> softDeleteAsset(String assetId) async {
    final deleted =
        await ref.read(lucidaLibraryServiceProvider).softDeleteAsset(assetId);
    final nextSelected = Set<String>.from(state.selectedIds)..remove(assetId);
    state = state.copyWith(selectedIds: nextSelected);
    _sync(clearError: true);
    return deleted;
  }

  Future<List<PhotoAsset>> softDeleteSelected() async {
    final ids = state.selectedIds.toList();
    final svc = ref.read(lucidaLibraryServiceProvider);
    final removed = await svc.softDeleteAssets(ids);
    state = state.copyWith(batchMode: false, selectedIds: const {});
    _sync(clearError: true);
    return removed;
  }

  Future<void> restoreAssets(Iterable<String> assetIds) async {
    final svc = ref.read(lucidaLibraryServiceProvider);
    await svc.restoreAssets(assetIds);
    _sync(clearError: true);
  }

  Future<void> purgeAssetFromIndex(String assetId) async {
    await ref
        .read(lucidaLibraryServiceProvider)
        .purgeAssetFromIndex(assetId);
    _sync(clearError: true);
  }

  void setSearchQuery(String query) {
    final svc = ref.read(lucidaLibraryServiceProvider);
    final hits = MemorySearchService.search(
      assets: svc.allNonDeletedAssets,
      query: query,
      embedder: ref.read(semanticEmbedderProvider),
      includeArchived: state.includeArchivedInSearch,
    );
    state = state.copyWith(searchQuery: query, searchHits: hits);
  }

  void setIncludeArchivedInSearch(bool includeArchived) {
    final svc = ref.read(lucidaLibraryServiceProvider);
    final hits = MemorySearchService.search(
      assets: svc.allNonDeletedAssets,
      query: state.searchQuery,
      embedder: ref.read(semanticEmbedderProvider),
      includeArchived: includeArchived,
    );
    state = state.copyWith(
      includeArchivedInSearch: includeArchived,
      searchHits: hits,
    );
  }

  Future<SmartAlbum> addSmartAlbum({
    required String name,
    required String queryExpression,
  }) async {
    final album = await ref.read(lucidaLibraryServiceProvider).addSmartAlbum(
          name: name,
          queryExpression: queryExpression,
        );
    _sync(clearError: true);
    return album;
  }

  Future<void> deleteSmartAlbum(String albumId) async {
    await ref.read(lucidaLibraryServiceProvider).deleteSmartAlbum(albumId);
    _sync(clearError: true);
  }

  Future<IntegrityAuditReport> runIntegrityAudit() async {
    final report =
        await ref.read(lucidaLibraryServiceProvider).verifyIntegrity();
    _sync(clearError: true);
    return report;
  }

  Future<int> runLocalMlPass() async {
    final count =
        await ref.read(lucidaLibraryServiceProvider).runLocalMlIndexPass();
    _sync(clearError: true);
    return count;
  }

  Future<void> setLocalMlEnabled(bool enabled) async {
    await ref.read(lucidaLibraryServiceProvider).setLocalMlEnabled(enabled);
    _sync(clearError: true);
  }

  Future<void> setPunctumBridgeEnabled(bool enabled) async {
    await ref
        .read(lucidaLibraryServiceProvider)
        .setPunctumBridgeEnabled(enabled);
    _sync(clearError: true);
  }

  /// Exports a decoupled `lucida_punctum_handoff.v1.json` string.
  String exportPunctumHandoffJson({bool includeGps = false}) {
    return PunctumBridge.exportHandoffJson(
      state.assets,
      exportedAt: ref.read(lucidaClockProvider).now().toUtc(),
      includeGps: includeGps,
    );
  }

  /// Imports a PunctumTemporis snapshot (`metadata.json` or handoff bundle)
  /// into Lucida's optional calendar badge index.
  Future<List<PunctumImportedDay>> importPunctumSnapshotJson(
    String jsonText,
  ) async {
    final days = PunctumBridge.importSnapshotJson(jsonText);
    await ref
        .read(lucidaLibraryServiceProvider)
        .addImportedPunctumDays(days.map((d) => d.dayKey));
    _sync(clearError: true);
    return days;
  }

  MonthPunctumCoverage currentMonthPunctumCoverage() {
    final now = ref.read(lucidaClockProvider).now().toUtc();
    return PunctumBridge.monthCoverage(
      assets: state.assets,
      importedPunctumDays: state.importedPunctumDays,
      year: now.year,
      month: now.month,
    );
  }

  void _syncLockedFolderOnly({bool clearError = false}) {
    final lockedSvc = ref.read(lucidaLockedFolderServiceProvider);
    final entries = lockedSvc.lockedEntries;
    final entriesById = <String, LockedFolderEntry>{
      for (final e in entries) e.asset.id: e,
    };
    state = state.copyWith(
      lockedFolderConfigured: lockedSvc.isConfigured,
      lockedFolderUnlocked: lockedSvc.isUnlocked,
      lockedFolderCount: lockedSvc.lockedItemCount,
      lockedEntries: entries,
      lockedFolders: lockedSvc.lockedFolders,
      lockedEntriesById: Map<String, LockedFolderEntry>.unmodifiable(entriesById),
      lockedDecryptedBytes: lockedSvc.decryptedBytesSnapshot,
      lockedReels: lockedSvc.lockedReels,
      dismissedLockedReelIds: lockedSvc.dismissedLockedReelIds,
      clearError: clearError,
    );
  }

  void _sync({bool? isInitialized, bool clearError = false}) {
    final svc = ref.read(lucidaLibraryServiceProvider);
    final lockedSvc = ref.read(lucidaLockedFolderServiceProvider);
    final active = svc.activeAssets;
    final archived = svc.archivedAssets;
    final now = ref.read(lucidaClockProvider).now().toUtc();
    final stacks = MemorySearchService.buildBurstStacks(active);
    final stackByCover = <String, BurstStack>{
      for (final s in stacks)
        if (s.isMultiShot) s.bestShot.id: s,
    };
    final importedPunctum = svc.importedPunctumDays;
    final filtered = LucidaState.computeFilteredLibraryAssets(
      assets: active,
      burstStacks: stacks,
      activeFilter: state.activeFilter,
      collapseBurstStacks: state.collapseBurstStacks,
      expandedStackIds: state.expandedStackIds,
      importedPunctumDays: importedPunctum,
    );
    final sections = MemorySearchService.groupTimeline(
      filtered,
      state.zoomLevel,
    );
    final openById = <String, PhotoAsset>{
      for (final a in active) a.id: a,
      for (final a in archived) a.id: a,
    };
    final lockedEntries = lockedSvc.lockedEntries;
    final lockedById = <String, LockedFolderEntry>{
      for (final e in lockedEntries) e.asset.id: e,
    };
    final smartAlbums = svc.smartAlbums;
    final albumCounts = <String, int>{
      for (final album in smartAlbums)
        album.id: DamService.filterByQuery(active, album.queryExpression).length,
    };
    final throwbacks = MemorySearchService.buildMemories(
      active,
      now,
      muteConfig: svc.memoryMutes,
    )
        .where((m) => !svc.dismissedOpenReelIds.contains('throwback_${m.id}'))
        .toList();
    final people = MemorySearchService.buildPeopleClusters(active);
    final places = MemorySearchService.buildPlaceClusters(active);
    final dupes = svc.findDuplicates();
    final hits = state.searchQuery.trim().isEmpty
        ? const <MemorySearchHit>[]
        : MemorySearchService.search(
            assets: svc.allNonDeletedAssets,
            query: state.searchQuery,
            embedder: ref.read(semanticEmbedderProvider),
            includeArchived: state.includeArchivedInSearch,
          );

    state = state.copyWith(
      isInitialized: isInitialized ?? state.isInitialized,
      assets: active,
      archivedAssets: archived,
      deletedAssets: svc.deletedAssets,
      memoryMutes: svc.memoryMutes,
      lockedFolderConfigured: lockedSvc.isConfigured,
      lockedFolderUnlocked: lockedSvc.isUnlocked,
      lockedFolderCount: lockedSvc.lockedItemCount,
      lockedEntries: lockedEntries,
      lockedFolders: lockedSvc.lockedFolders,
      lockedEntriesById: Map<String, LockedFolderEntry>.unmodifiable(lockedById),
      lockedDecryptedBytes: lockedSvc.decryptedBytesSnapshot,
      lockedReels: lockedSvc.lockedReels,
      openReels: svc.openReels,
      dismissedOpenReelIds: svc.dismissedOpenReelIds,
      dismissedLockedReelIds: lockedSvc.dismissedLockedReelIds,
      smartAlbums: smartAlbums,
      smartAlbumCounts: Map<String, int>.unmodifiable(albumCounts),
      burstStacks: stacks,
      stackByCoverId: Map<String, BurstStack>.unmodifiable(stackByCover),
      filteredLibraryAssets: filtered,
      timelineSections: sections,
      openAssetsById: Map<String, PhotoAsset>.unmodifiable(openById),
      throwbacks: throwbacks,
      peopleClusters: people,
      placeClusters: places,
      duplicateGroups: dupes,
      indexedFolders: svc.indexedFolders,
      importedPunctumDays: importedPunctum,
      searchHits: hits,
      localMlEnabled: svc.localMlEnabled,
      punctumBridgeEnabled: svc.punctumBridgeEnabled,
      storageMode: svc.storageMode,
      thumbnailPreviewMode: svc.thumbnailPreviewMode,
      samplePhotoCount: svc.samplePhotoCount,
      hasSamplePhotos: svc.hasSamplePhotos,
      mlQueueStatus: svc.mlQueueStatus,
      lastIntegrityAudit: svc.lastAudit,
      clearError: clearError,
    );
  }
}

final lucidaProvider = NotifierProvider<LucidaNotifier, LucidaState>(
  LucidaNotifier.new,
);
