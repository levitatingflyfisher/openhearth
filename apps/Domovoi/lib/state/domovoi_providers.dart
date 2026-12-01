import 'package:domovoi/domovoi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/domovoi_host_bridge.dart';

/// Shared non-Chinese local model entry served across all OpenHearth apps.
class SharedLocalModel {
  const SharedLocalModel({
    required this.id,
    required this.name,
    required this.vendor,
    required this.role,
    required this.sizeLabel,
    required this.sharedBy,
    required this.installed,
  });

  final String id;
  final String name;
  final String vendor;
  final String role;
  final String sizeLabel;
  final List<String> sharedBy;
  final bool installed;

  SharedLocalModel copyWith({bool? installed}) => SharedLocalModel(
        id: id,
        name: name,
        vendor: vendor,
        role: role,
        sizeLabel: sizeLabel,
        sharedBy: sharedBy,
        installed: installed ?? this.installed,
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
    required this.airlockEnabled,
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

  /// Master Switch: `false` = Local Only (default, 0 bytes out),
  /// `true` = Smart Assist (`:airlock` relay armed).
  final bool airlockEnabled;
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

  FamilyDataAirlock get airlock => FamilyDataAirlock(
        familyNames: familyNames,
        storeAliases: storeAliases,
      );

  DomovoiState copyWith({
    bool? airlockEnabled,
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
      airlockEnabled: airlockEnabled ?? this.airlockEnabled,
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
  static const _kAirlock = 'domovoi_airlock_enabled';
  static const _kStoveHost = 'domovoi_stove_host';
  static const _kStovePaired = 'domovoi_stove_paired';
  static const _kFamilyNames = 'domovoi_family_names';
  static const _kStoreAliases = 'domovoi_store_aliases';
  static const _kInstalledModels = 'domovoi_installed_models';
  static const _kSavedProviders = 'domovoi_saved_providers';

  static const List<SharedLocalModel> _defaultModels = [
    SharedLocalModel(
      id: DomovoiModelIds.gemma4E2b,
      name: 'Gemma 4 E2B',
      vendor: 'Google',
      role: 'Text & meals',
      sizeLabel: '1.5 GB INT4',
      sharedBy: ['Peckish', 'Trellis', 'Tally'],
      installed: true,
    ),
    SharedLocalModel(
      id: DomovoiModelIds.moonshineV2Small,
      name: 'Moonshine-v2 Small',
      vendor: 'Useful Sensors',
      role: 'Voice STT',
      sizeLabel: '120 MB INT8',
      sharedBy: ['Peckish', 'Lullaby', 'Trellis'],
      installed: true,
    ),
    SharedLocalModel(
      id: DomovoiModelIds.piperLessacMed,
      name: 'Piper VITS',
      vendor: 'Open Voice',
      role: 'Voice TTS',
      sizeLabel: '65 MB ONNX',
      sharedBy: ['Trellis', 'Lullaby'],
      installed: true,
    ),
    SharedLocalModel(
      id: DomovoiModelIds.doctrOcrInt8,
      name: 'DocTR',
      vendor: 'Mindee',
      role: 'Receipt & doc OCR',
      sizeLabel: '45 MB INT8',
      sharedBy: ['Tally', 'Folio', 'Lucida'],
      installed: true,
    ),
  ];

  @override
  DomovoiState build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final airlockEnabled = prefs.getBool(_kAirlock) ?? false;
    final stoveHost = prefs.getString(_kStoveHost) ?? '192.168.1.50';
    final stovePaired = prefs.getBool(_kStovePaired) ?? false;
    final familyNames = prefs.getStringList(_kFamilyNames) ??
        const ['Elena Vance', 'Elena', 'Marcus Vance', 'Marcus', 'Toby'];
    final storeAliases = prefs.getStringList(_kStoreAliases) ??
        const ['Cornerstone Market #402', 'Valley Pediatrics Clinic'];
    final installedIds = prefs.getStringList(_kInstalledModels);
    final savedProviders =
        (prefs.getStringList(_kSavedProviders) ?? const <String>[]).toSet();

    final models = _defaultModels
        .map(
          (m) => installedIds == null
              ? m
              : m.copyWith(installed: installedIds.contains(m.id)),
        )
        .toList(growable: false);

    return DomovoiState(
      airlockEnabled: airlockEnabled,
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

  /// Physically toggles `:airlock` relay ON or OFF (default OFF = 0 bytes out).
  Future<void> setAirlockEnabled(bool enabled) async {
    final prefs = ref.read(sharedPreferencesProvider);
    final bridge = ref.read(domovoiHostBridgeProvider);
    await prefs.setBool(_kAirlock, enabled);
    await bridge.setAirlockEnabled(enabled);
    state = state.copyWith(
      airlockEnabled: enabled,
      statusBanner: enabled
          ? 'Smart Assist armed. PII scrubs on-device first.'
          : 'Local Only active. Zero bytes leave your phone.',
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

  Future<void> launchShareSheetBridge({
    required String appName,
    required String taskInstruction,
    required ScrubResult scrubResult,
  }) async {
    final bridge = ref.read(domovoiHostBridgeProvider);
    final packet = buildShareSheetPacket(
      appName: appName,
      taskInstruction: taskInstruction,
      scrubResult: scrubResult,
    );
    await bridge.launchShareSheet(packet);
    state = state.copyWith(
      statusBanner: 'Scrubbed packet sent to Share Sheet.',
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
