import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:domovoi/domovoi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/domovoi_host_bridge.dart';
import '../services/model_vault_storage.dart';
import '../services/model_zoo_catalog.dart';

/// Shared non-Chinese local model entry served across all OpenHearth apps.
class SharedLocalModel {
  const SharedLocalModel({
    required this.id,
    required this.name,
    required this.vendor,
    required this.originBadge,
    required this.license,
    required this.role,
    required this.sizeLabel,
    required this.ramFootprint,
    required this.benchmarkSummary,
    required this.sha256Prefix,
    required this.status,
    required this.downloadUrl,
    required this.sharedBy,
    required this.installed,
    this.sha256,
  });

  factory SharedLocalModel.fromZooEntry(
    ModelZooEntry entry, {
    required bool installed,
  }) {
    return SharedLocalModel(
      id: entry.id,
      name: entry.name,
      vendor: entry.vendor,
      originBadge: entry.originBadge,
      license: entry.license,
      role: entry.role,
      sizeLabel: entry.sizeLabel,
      ramFootprint: entry.ramFootprint,
      benchmarkSummary: entry.benchmarkSummary,
      sha256Prefix: entry.sha256Prefix,
      status: entry.status,
      downloadUrl: entry.downloadUrl,
      sharedBy: entry.sharedBy,
      installed: installed,
      sha256: entry.sha256,
    );
  }

  final String id;
  final String name;
  final String vendor;
  final String originBadge;
  final String license;
  final String role;
  final String sizeLabel;
  final String ramFootprint;
  final String benchmarkSummary;
  final String sha256Prefix;
  final String status;
  final String downloadUrl;
  final List<String> sharedBy;
  final bool installed;
  final String? sha256;

  SharedLocalModel copyWith({bool? installed}) => SharedLocalModel(
        id: id,
        name: name,
        vendor: vendor,
        originBadge: originBadge,
        license: license,
        role: role,
        sizeLabel: sizeLabel,
        ramFootprint: ramFootprint,
        benchmarkSummary: benchmarkSummary,
        sha256Prefix: sha256Prefix,
        status: status,
        downloadUrl: downloadUrl,
        sharedBy: sharedBy,
        installed: installed ?? this.installed,
        sha256: sha256,
      );
}

/// Official BYOK provider entry for Path A Key Vault.
class CloudProviderSpec {
  const CloudProviderSpec({
    required this.id,
    required this.name,
    required this.badge,
    required this.hint,
  });

  final String id;
  final String name;
  final String badge;
  final String hint;
}

const List<CloudProviderSpec> kOfficialCloudProviders = [
  CloudProviderSpec(
    id: 'google_ai_studio',
    name: 'Google AI Studio',
    badge: 'Free tier',
    hint: 'AIza...',
  ),
  CloudProviderSpec(
    id: 'anthropic',
    name: 'Anthropic',
    badge: 'Official API',
    hint: 'sk-ant-...',
  ),
  CloudProviderSpec(
    id: 'openai',
    name: 'OpenAI',
    badge: 'Official API',
    hint: 'sk-...',
  ),
];

/// Verifies a Home Stove endpoint with a real encrypted challenge/response
/// handshake via [StoveClient]. Throws [AskException] on network failure or
/// household phrase mismatch.
typedef StovePairingVerifier = Future<void> Function({
  required String host,
  required int port,
  required Uint8List seed,
});

Future<void> defaultStovePairingVerifier({
  required String host,
  required int port,
  required Uint8List seed,
}) async {
  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 10),
    ),
  );
  try {
    final client = StoveClient(
      host: host,
      port: port,
      secret: () async => seed,
      dio: dio,
    );
    await client.complete('ping');
  } finally {
    dio.close();
  }
}

/// Immutable state for the Domovoi companion app.
class DomovoiState {
  const DomovoiState({
    required this.cloudAssistEnabled,
    required this.residentMb,
    required this.idleUnloadSeconds,
    required this.models,
    required this.savedProviders,
    required this.stoveHost,
    required this.stovePort,
    required this.stovePaired,
    required this.familyNames,
    required this.storeAliases,
    this.statusBanner,
  });

  /// Master Switch: `false` = On-Device Only (default, nothing leaves),
  /// `true` = Cloud Assist (opt-in provider relay enabled).
  final bool cloudAssistEnabled;
  final int residentMb;
  final int idleUnloadSeconds;
  final List<SharedLocalModel> models;
  final Set<String> savedProviders;
  final String stoveHost;
  final int stovePort;
  final bool stovePaired;
  final List<String> familyNames;
  final List<String> storeAliases;
  final String? statusBanner;

  FamilyDataAirlock get redactor => FamilyDataAirlock(
        familyNames: familyNames,
        storeAliases: storeAliases,
      );

  DomovoiState copyWith({
    bool? cloudAssistEnabled,
    int? residentMb,
    int? idleUnloadSeconds,
    List<SharedLocalModel>? models,
    Set<String>? savedProviders,
    String? stoveHost,
    int? stovePort,
    bool? stovePaired,
    List<String>? familyNames,
    List<String>? storeAliases,
    String? statusBanner,
    bool clearBanner = false,
  }) {
    return DomovoiState(
      cloudAssistEnabled: cloudAssistEnabled ?? this.cloudAssistEnabled,
      residentMb: residentMb ?? this.residentMb,
      idleUnloadSeconds: idleUnloadSeconds ?? this.idleUnloadSeconds,
      models: models ?? this.models,
      savedProviders: savedProviders ?? this.savedProviders,
      stoveHost: stoveHost ?? this.stoveHost,
      stovePort: stovePort ?? this.stovePort,
      stovePaired: stovePaired ?? this.stovePaired,
      familyNames: familyNames ?? this.familyNames,
      storeAliases: storeAliases ?? this.storeAliases,
      statusBanner: clearBanner ? null : (statusBanner ?? this.statusBanner),
    );
  }
}

final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('Override sharedPreferencesProvider'),
);

final domovoiHostBridgeProvider = Provider<DomovoiHostBridge>(
  (ref) => MethodChannelDomovoiHostBridge(),
);

final domovoiHostSnapshotProvider = Provider<DomovoiHostSnapshot>(
  (ref) => const DomovoiHostSnapshot(),
);

/// Loaded in `main.dart` from `assets/model_zoo_manifest.json` (synced from
/// `model-zoo/manifest.json`). Defaults to empty to prevent hardcoded drift.
final modelZooEntriesProvider = Provider<List<ModelZooEntry>>(
  (ref) => const <ModelZooEntry>[],
);

final modelVaultStorageProvider = Provider<ModelVaultStorage>(
  (ref) {
    final bridge = ref.watch(domovoiHostBridgeProvider);
    return ModelVaultStorage(
      resolveModelsDir: () async {
        final path = await bridge.getModelsDirectory();
        if (path == null || path.isEmpty) return null;
        return Directory(path);
      },
    );
  },
);

final stovePairingVerifierProvider = Provider<StovePairingVerifier>(
  (ref) => defaultStovePairingVerifier,
);

final themeModePreferenceProvider =
    NotifierProvider<ThemeModeNotifier, OhThemeModePreference>(
  ThemeModeNotifier.new,
);

class ThemeModeNotifier extends Notifier<OhThemeModePreference> {
  static const _prefKey = 'domovoi_theme_mode';

  @override
  OhThemeModePreference build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final raw = prefs.getString(_prefKey);
    return OhThemeModePreference.values.firstWhere(
      (v) => v.name == raw,
      orElse: () => OhThemeModePreference.system,
    );
  }

  Future<void> setMode(OhThemeModePreference mode) async {
    state = mode;
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setString(_prefKey, mode.name);
  }
}

final domovoiControllerProvider =
    NotifierProvider<DomovoiController, DomovoiState>(
  DomovoiController.new,
);

class DomovoiController extends Notifier<DomovoiState> {
  static const _kFamilyNames = 'domovoi_family_names';
  static const _kStoreAliases = 'domovoi_store_aliases';

  @override
  DomovoiState build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final zooEntries = ref.watch(modelZooEntriesProvider);
    final snapshot = ref.watch(domovoiHostSnapshotProvider);

    final familyNames = prefs.getStringList(_kFamilyNames) ??
        const ['Elena Vance', 'Elena', 'Marcus Vance', 'Marcus', 'Toby'];
    final storeAliases = prefs.getStringList(_kStoreAliases) ??
        const ['Cornerstone Market #402', 'Valley Pediatrics Clinic'];

    // Honest disk-backed model status: a model is installed ONLY if verified
    // weights exist on disk in filesDir/models/ (never faked via prefs).
    final models = zooEntries
        .map(
          (entry) => SharedLocalModel.fromZooEntry(
            entry,
            installed: snapshot.installedModelIds.contains(entry.id),
          ),
        )
        .toList(growable: false);

    return DomovoiState(
      cloudAssistEnabled: snapshot.airlockEnabled,
      residentMb: snapshot.residentMb,
      idleUnloadSeconds: snapshot.idleUnloadSeconds,
      models: models,
      savedProviders: snapshot.savedProviders,
      stoveHost: snapshot.stoveHost,
      stovePort: snapshot.stovePort,
      stovePaired: snapshot.stovePaired,
      familyNames: familyNames,
      storeAliases: storeAliases,
    );
  }

  /// Refreshes authoritative state from `DomovoiHostBridge` (SQLite
  /// `DomovoiStateProvider`) and real `filesDir/models/` disk inspection.
  Future<void> refreshFromHost() async {
    final bridge = ref.read(domovoiHostBridgeProvider);
    final storage = ref.read(modelVaultStorageProvider);
    final zooEntries = ref.read(modelZooEntriesProvider);

    final installedIds = await storage.scanInstalledModelIds(zooEntries);
    final snapshot = await bridge.loadSnapshot(installedModelIds: installedIds);

    final models = zooEntries
        .map(
          (entry) => SharedLocalModel.fromZooEntry(
            entry,
            installed: installedIds.contains(entry.id),
          ),
        )
        .toList(growable: false);

    state = state.copyWith(
      cloudAssistEnabled: snapshot.airlockEnabled,
      residentMb: snapshot.residentMb,
      idleUnloadSeconds: snapshot.idleUnloadSeconds,
      models: models,
      savedProviders: snapshot.savedProviders,
      stoveHost: snapshot.stoveHost,
      stovePort: snapshot.stovePort,
      stovePaired: snapshot.stovePaired,
    );
  }

  /// Toggles Cloud Assist ON or OFF in the authoritative cross-process store.
  Future<void> setCloudAssistEnabled(bool enabled) async {
    final bridge = ref.read(domovoiHostBridgeProvider);
    await bridge.setAirlockEnabled(enabled);
    final confirmed = await bridge.getAirlockEnabled();
    state = state.copyWith(
      cloudAssistEnabled: confirmed,
      statusBanner: confirmed
          ? 'Cloud Assist enabled. Review outbound text before sending.'
          : 'On-Device Only active. Nothing leaves this device.',
    );
  }

  /// Downloads and SHA-256-verifies weights into `filesDir/models/` (when not
  /// installed) or removes the real weight files from disk (when installed).
  Future<String?> toggleModelInstalled(String modelId) async {
    final zooEntries = ref.read(modelZooEntriesProvider);
    final storage = ref.read(modelVaultStorageProvider);
    final bridge = ref.read(domovoiHostBridgeProvider);

    final entryIndex = zooEntries.indexWhere((e) => e.id == modelId);
    if (entryIndex == -1) return 'Unknown model ID: $modelId';
    final entry = zooEntries[entryIndex];
    final currentlyInstalled = await storage.isModelVerifiedOnDisk(entry);

    if (currentlyInstalled) {
      await storage.removeModel(entry);
      await bridge.unloadIdleModels();
      final installedIds = await storage.scanInstalledModelIds(zooEntries);
      state = state.copyWith(
        models: zooEntries
            .map(
              (e) => SharedLocalModel.fromZooEntry(
                e,
                installed: installedIds.contains(e.id),
              ),
            )
            .toList(growable: false),
        statusBanner: 'Removed ${entry.name} from on-device vault.',
      );
      return null;
    }

    try {
      final outcome = await storage.installModel(entry);
      final installedIds = await storage.scanInstalledModelIds(zooEntries);
      final verified = installedIds.contains(entry.id);
      state = state.copyWith(
        models: zooEntries
            .map(
              (e) => SharedLocalModel.fromZooEntry(
                e,
                installed: installedIds.contains(e.id),
              ),
            )
            .toList(growable: false),
        statusBanner: outcome == TransferOutcome.cancelled
            ? 'Download paused for ${entry.name}.'
            : (verified
                ? 'Installed and verified ${entry.name}.'
                : '${entry.name} failed on-disk verification.'),
      );
      return verified ? null : '${entry.name} failed on-disk verification.';
    } catch (e) {
      final installedIds = await storage.scanInstalledModelIds(zooEntries);
      final message = e is ModelVaultException
          ? e.message
          : 'Could not download ${entry.name}: $e';
      state = state.copyWith(
        models: zooEntries
            .map(
              (m) => SharedLocalModel.fromZooEntry(
                m,
                installed: installedIds.contains(m.id),
              ),
            )
            .toList(growable: false),
        statusBanner: message,
      );
      return message;
    }
  }

  /// Signals `DomovoiLocalService` over Android Binder to unload idle models
  /// and refreshes the reported resident memory from the host store.
  Future<void> unloadIdleModels() async {
    final bridge = ref.read(domovoiHostBridgeProvider);
    await bridge.unloadIdleModels();
    final metrics = await bridge.getVaultMetrics();
    state = state.copyWith(
      residentMb: metrics.residentMb,
      idleUnloadSeconds: metrics.idleUnloadSeconds,
      statusBanner:
          'Unloaded idle models. ${metrics.residentMb} MB resident.',
    );
  }

  Future<void> saveProviderKey(String providerId, String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) return;
    final bridge = ref.read(domovoiHostBridgeProvider);
    await bridge.saveProviderKey(providerId, trimmed);
    final updated = await bridge.getSavedProviders();
    state = state.copyWith(
      savedProviders: updated,
      statusBanner: 'Key sealed in Android Keystore.',
    );
  }

  Future<void> removeProviderKey(String providerId) async {
    final bridge = ref.read(domovoiHostBridgeProvider);
    await bridge.deleteProviderKey(providerId);
    final updated = await bridge.getSavedProviders();
    state = state.copyWith(
      savedProviders: updated,
      statusBanner: 'Key removed from Keystore.',
    );
  }

  /// Sends user-reviewed outbound text to the Android Share Sheet.
  Future<void> launchShareSheetBridge({
    required String appName,
    required String taskInstruction,
    required String reviewedOutboundText,
  }) async {
    final bridge = ref.read(domovoiHostBridgeProvider);
    final packet = 'OpenHearth $appName Assist (reviewed on-device).\n'
        'Task: $taskInstruction\n'
        'Keep placeholder tokens like [PERSON_1] or [STORE_1] unchanged.\n'
        'Return your final structured answer between ---OH-JSON--- and ---END-OH-JSON---.\n\n'
        'Payload:\n$reviewedOutboundText\n';
    await bridge.launchShareSheet(packet);
    state = state.copyWith(
      statusBanner: 'Reviewed outbound text sent to Share Sheet.',
    );
  }

  /// Parses a Home Stove QR payload (`stove://host:4663`) or host + BIP39
  /// household phrase, derives the HKDF Stove key, verifies live encrypted
  /// handshake with the Stove, and seals the derived key in Android Keystore.
  Future<String?> pairStove({
    required String hostOrUri,
    required String phrase,
  }) async {
    var host = hostOrUri.trim();
    var port = kStovePort;
    if (host.startsWith('stove://')) {
      final uri = Uri.tryParse(host);
      if (uri == null || uri.host.isEmpty) {
        return 'Enter a valid Stove QR or LAN address.';
      }
      host = uri.host;
      if (uri.hasPort) port = uri.port;
    } else if (host.contains(':')) {
      final uri = Uri.tryParse('stove://$host');
      if (uri == null || uri.host.isEmpty) {
        return 'Enter a valid Stove host and port.';
      }
      host = uri.host;
      if (uri.hasPort) port = uri.port;
    }
    if (host.isEmpty || port < 1 || port > 65535) {
      return 'Enter your Home Stove LAN address or QR code.';
    }

    final cleanPhrase = phrase.trim();
    if (cleanPhrase.isEmpty) {
      return 'Enter your 12-word or 24-word household phrase to derive the Stove key.';
    }

    late final Uint8List seed;
    late final Uint8List derivedKey;
    try {
      seed = await DomovoiKeys.seedFromPhrase(cleanPhrase);
      derivedKey = await DomovoiKeys.stoveKey(seed);
    } catch (_) {
      return 'Household phrase must be a valid 12-word or 24-word BIP39 phrase.';
    }

    final verifier = ref.read(stovePairingVerifierProvider);
    try {
      await verifier(host: host, port: port, seed: seed);
    } on AskException catch (e) {
      return e.message;
    } catch (e) {
      return 'Could not verify Home Stove at $host:$port: $e';
    } finally {
      seed.fillRange(0, seed.length, 0);
    }

    final bridge = ref.read(domovoiHostBridgeProvider);
    try {
      await bridge.saveStoveConfig(
        host: host,
        port: port,
        derivedKeyBase64: base64Encode(derivedKey),
      );
    } finally {
      derivedKey.fillRange(0, derivedKey.length, 0);
    }

    final saved = await bridge.getStoveConfig();
    state = state.copyWith(
      stoveHost: saved.host.isNotEmpty ? saved.host : host,
      stovePort: saved.port,
      stovePaired: saved.paired,
      statusBanner: saved.paired
          ? 'Paired and verified Home Stove at $host:$port.'
          : 'Could not save Home Stove pairing in Android Keystore.',
    );
    return saved.paired
        ? null
        : 'Could not save Home Stove pairing in Android Keystore.';
  }

  Future<void> unpairStove() async {
    final bridge = ref.read(domovoiHostBridgeProvider);
    await bridge.clearStoveConfig();
    state = state.copyWith(
      stoveHost: '',
      stovePort: kStovePort,
      stovePaired: false,
      statusBanner: 'Unpaired Home Stove and cleared key.',
    );
  }

  Future<void> addFamilyName(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || state.familyNames.contains(trimmed)) return;
    final updated = [...state.familyNames, trimmed];
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setStringList(_kFamilyNames, updated);
    state = state.copyWith(familyNames: updated);
  }

  Future<void> removeFamilyName(String name) async {
    final updated = state.familyNames.where((n) => n != name).toList();
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setStringList(_kFamilyNames, updated);
    state = state.copyWith(familyNames: updated);
  }

  Future<void> addStoreAlias(String store) async {
    final trimmed = store.trim();
    if (trimmed.isEmpty || state.storeAliases.contains(trimmed)) return;
    final updated = [...state.storeAliases, trimmed];
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setStringList(_kStoreAliases, updated);
    state = state.copyWith(storeAliases: updated);
  }

  Future<void> removeStoreAlias(String store) async {
    final updated = state.storeAliases.where((s) => s != store).toList();
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setStringList(_kStoreAliases, updated);
    state = state.copyWith(storeAliases: updated);
  }
}
