import 'package:domovoi/domovoi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/domovoi_host_bridge.dart';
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

final modelZooEntriesProvider = Provider<List<ModelZooEntry>>(
  (ref) => ModelZooCatalog.bundledDefaults,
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
  static const _kCloudAssist = 'domovoi_airlock_enabled';
  static const _kStoveHost = 'domovoi_stove_host';
  static const _kStovePaired = 'domovoi_stove_paired';
  static const _kFamilyNames = 'domovoi_family_names';
  static const _kStoreAliases = 'domovoi_store_aliases';
  static const _kInstalledModels = 'domovoi_installed_models';
  static const _kSavedProviders = 'domovoi_saved_providers';

  @override
  DomovoiState build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final zooEntries = ref.watch(modelZooEntriesProvider);
    final cloudAssistEnabled = prefs.getBool(_kCloudAssist) ?? false;
    final stoveHost = prefs.getString(_kStoveHost) ?? '192.168.1.50';
    final stovePaired = prefs.getBool(_kStovePaired) ?? false;
    final familyNames = prefs.getStringList(_kFamilyNames) ??
        const ['Elena Vance', 'Elena', 'Marcus Vance', 'Marcus', 'Toby'];
    final storeAliases = prefs.getStringList(_kStoreAliases) ??
        const ['Cornerstone Market #402', 'Valley Pediatrics Clinic'];
    final installedIds = prefs.getStringList(_kInstalledModels);
    final savedProviders =
        (prefs.getStringList(_kSavedProviders) ?? const <String>[]).toSet();

    final models = zooEntries
        .map(
          (entry) => SharedLocalModel.fromZooEntry(
            entry,
            installed: installedIds == null
                ? entry.defaultInstalled
                : installedIds.contains(entry.id),
          ),
        )
        .toList(growable: false);

    return DomovoiState(
      cloudAssistEnabled: cloudAssistEnabled,
      residentMb: 0,
      idleUnloadSeconds: 60,
      models: models,
      savedProviders: savedProviders,
      stoveHost: stoveHost,
      stovePort: kStovePort,
      stovePaired: stovePaired,
      familyNames: familyNames,
      storeAliases: storeAliases,
    );
  }

  /// Toggles Cloud Assist ON or OFF (default OFF = On-Device Only).
  Future<void> setCloudAssistEnabled(bool enabled) async {
    final prefs = ref.read(sharedPreferencesProvider);
    final bridge = ref.read(domovoiHostBridgeProvider);
    await prefs.setBool(_kCloudAssist, enabled);
    await bridge.setAirlockEnabled(enabled);
    state = state.copyWith(
      cloudAssistEnabled: enabled,
      statusBanner: enabled
          ? 'Cloud Assist enabled. Review outbound text before sending.'
          : 'On-Device Only active. Nothing leaves this device.',
    );
  }

  Future<void> toggleModelInstalled(String modelId) async {
    final updated = state.models
        .map((m) => m.id == modelId ? m.copyWith(installed: !m.installed) : m)
        .toList(growable: false);
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setStringList(
      _kInstalledModels,
      updated.where((m) => m.installed).map((m) => m.id).toList(),
    );
    state = state.copyWith(models: updated);
  }

  Future<void> unloadIdleModels() async {
    final bridge = ref.read(domovoiHostBridgeProvider);
    await bridge.unloadIdleModels();
    state = state.copyWith(
      residentMb: 0,
      statusBanner: 'Unloaded idle models. 0 MB resident.',
    );
  }

  Future<void> saveProviderKey(String providerId, String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) return;
    final bridge = ref.read(domovoiHostBridgeProvider);
    final prefs = ref.read(sharedPreferencesProvider);
    await bridge.saveProviderKey(providerId, trimmed);
    final updated = {...state.savedProviders, providerId};
    await prefs.setStringList(_kSavedProviders, updated.toList());
    state = state.copyWith(
      savedProviders: updated,
      statusBanner: 'Key sealed in Android Keystore.',
    );
  }

  Future<void> removeProviderKey(String providerId) async {
    final bridge = ref.read(domovoiHostBridgeProvider);
    final prefs = ref.read(sharedPreferencesProvider);
    await bridge.deleteProviderKey(providerId);
    final updated = {...state.savedProviders}..remove(providerId);
    await prefs.setStringList(_kSavedProviders, updated.toList());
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

  /// Parses a Home Stove QR payload (`stove://host:4663`) or manual host + phrase.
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
    }
    if (host.isEmpty) {
      return 'Enter your Home Stove LAN IP or QR code.';
    }
    final cleanPhrase = phrase.trim();
    if (cleanPhrase.isNotEmpty) {
      try {
        await DomovoiKeys.seedFromPhrase(cleanPhrase);
      } catch (_) {
        return 'Household phrase must be a valid 12-word or 24-word BIP39 phrase.';
      }
    }
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setString(_kStoveHost, host);
    await prefs.setBool(_kStovePaired, true);
    state = state.copyWith(
      stoveHost: host,
      stovePort: port,
      stovePaired: true,
      statusBanner: 'Paired with Home Stove at $host:$port.',
    );
    return null;
  }

  Future<void> unpairStove() async {
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setBool(_kStovePaired, false);
    state = state.copyWith(
      stovePaired: false,
      statusBanner: 'Unpaired Home Stove.',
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
