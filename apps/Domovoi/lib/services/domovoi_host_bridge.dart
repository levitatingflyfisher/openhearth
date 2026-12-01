import 'package:domovoi/domovoi.dart';
import 'package:flutter/services.dart';

/// Persisted Home Stove pairing configuration retrieved from the host store.
class StoveHostConfig {
  const StoveHostConfig({
    required this.host,
    required this.port,
    required this.paired,
  });

  final String host;
  final int port;
  final bool paired;
}

/// Live `:inference` memory posture reported to the Shared Model Vault screen.
class VaultMemoryMetrics {
  const VaultMemoryMetrics({
    required this.residentMb,
    required this.idleUnloadSeconds,
    required this.lastTrimLevel,
  });

  final int residentMb;
  final int idleUnloadSeconds;
  final int lastTrimLevel;
}

/// Authoritative snapshot of cross-process host state loaded from Android's
/// `DomovoiStateProvider` and disk-verified `filesDir/models/`.
class DomovoiHostSnapshot {
  const DomovoiHostSnapshot({
    this.airlockEnabled = false,
    this.residentMb = 0,
    this.idleUnloadSeconds = 60,
    this.lastTrimLevel = 0,
    this.savedProviders = const <String>{},
    this.stoveHost = '',
    this.stovePort = kStovePort,
    this.stovePaired = false,
    this.installedModelIds = const <String>{},
  });

  final bool airlockEnabled;
  final int residentMb;
  final int idleUnloadSeconds;
  final int lastTrimLevel;
  final Set<String> savedProviders;
  final String stoveHost;
  final int stovePort;
  final bool stovePaired;
  final Set<String> installedModelIds;
}

/// Host platform bridge connecting Flutter UI to `MainActivity.kt` Android
/// Keystore vault, SQLite `DomovoiStateProvider`, `:inference` Binder unload,
/// `filesDir/models/` path, and `ACTION_SEND` Share Sheet.
abstract class DomovoiHostBridge {
  Future<bool> getAirlockEnabled();
  Future<void> setAirlockEnabled(bool enabled);
  Future<void> saveProviderKey(String providerId, String apiKey);
  Future<bool> hasProviderKey(String providerId);
  Future<Set<String>> getSavedProviders();
  Future<void> deleteProviderKey(String providerId);
  Future<void> saveStoveConfig({
    required String host,
    required int port,
    required String derivedKeyBase64,
  });
  Future<StoveHostConfig> getStoveConfig();
  Future<void> clearStoveConfig();
  Future<String?> getModelsDirectory();
  Future<void> launchShareSheet(String scrubbedPacket);
  Future<VaultMemoryMetrics> getVaultMetrics();
  Future<bool> unloadIdleModels();
  Future<DomovoiHostSnapshot> loadSnapshot({
    Set<String> installedModelIds = const <String>{},
  });
}

/// Android MethodChannel implementation backed by `MainActivity.kt`.
class MethodChannelDomovoiHostBridge implements DomovoiHostBridge {
  MethodChannelDomovoiHostBridge({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'com.openhearth.domovoi/host';
  final MethodChannel _channel;

  @override
  Future<bool> getAirlockEnabled() async {
    try {
      return await _channel.invokeMethod<bool>('getAirlockEnabled') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> setAirlockEnabled(bool enabled) async {
    try {
      await _channel.invokeMethod<bool>(
        'setAirlockEnabled',
        <String, Object?>{'enabled': enabled},
      );
    } on MissingPluginException {
      // No-op on non-Android host.
    }
  }

  @override
  Future<void> saveProviderKey(String providerId, String apiKey) async {
    try {
      await _channel.invokeMethod<bool>(
        'saveProviderKey',
        <String, Object?>{'provider': providerId, 'apiKey': apiKey},
      );
    } on MissingPluginException {
      // No-op in headless test environments.
    }
  }

  @override
  Future<bool> hasProviderKey(String providerId) async {
    try {
      return await _channel.invokeMethod<bool>(
            'hasProviderKey',
            <String, Object?>{'provider': providerId},
          ) ??
          false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<Set<String>> getSavedProviders() async {
    try {
      final list = await _channel.invokeListMethod<String>('getSavedProviders');
      return (list ?? const <String>[]).toSet();
    } on MissingPluginException {
      return const <String>{};
    } on PlatformException {
      return const <String>{};
    }
  }

  @override
  Future<void> deleteProviderKey(String providerId) async {
    try {
      await _channel.invokeMethod<bool>(
        'deleteProviderKey',
        <String, Object?>{'provider': providerId},
      );
    } on MissingPluginException {
      // No-op in headless test environments.
    }
  }

  @override
  Future<void> saveStoveConfig({
    required String host,
    required int port,
    required String derivedKeyBase64,
  }) async {
    try {
      await _channel.invokeMethod<bool>(
        'saveStoveConfig',
        <String, Object?>{
          'host': host,
          'port': port,
          'derivedKeyBase64': derivedKeyBase64,
        },
      );
    } on MissingPluginException {
      // No-op on non-Android host.
    }
  }

  @override
  Future<StoveHostConfig> getStoveConfig() async {
    try {
      final map =
          await _channel.invokeMapMethod<String, Object?>('getStoveConfig');
      return StoveHostConfig(
        host: (map?['host'] as String?) ?? '',
        port: (map?['port'] as int?) ?? kStovePort,
        paired: (map?['paired'] as bool?) ?? false,
      );
    } on MissingPluginException {
      return const StoveHostConfig(host: '', port: kStovePort, paired: false);
    } on PlatformException {
      return const StoveHostConfig(host: '', port: kStovePort, paired: false);
    }
  }

  @override
  Future<void> clearStoveConfig() async {
    try {
      await _channel.invokeMethod<bool>('clearStoveConfig');
    } on MissingPluginException {
      // No-op on non-Android host.
    }
  }

  @override
  Future<String?> getModelsDirectory() async {
    try {
      return await _channel.invokeMethod<String>('getModelsDirectory');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> launchShareSheet(String scrubbedPacket) async {
    try {
      await _channel.invokeMethod<bool>(
        'launchShareSheet',
        <String, Object?>{'packet': scrubbedPacket},
      );
    } on MissingPluginException {
      // No-op on non-Android host.
    }
  }

  @override
  Future<VaultMemoryMetrics> getVaultMetrics() async {
    try {
      final map =
          await _channel.invokeMapMethod<String, Object?>('getVaultMetrics');
      return VaultMemoryMetrics(
        residentMb: (map?['residentMb'] as int?) ?? 0,
        idleUnloadSeconds: (map?['idleUnloadSeconds'] as int?) ?? 60,
        lastTrimLevel: (map?['lastTrimLevel'] as int?) ?? 0,
      );
    } on MissingPluginException {
      return const VaultMemoryMetrics(
        residentMb: 0,
        idleUnloadSeconds: 60,
        lastTrimLevel: 0,
      );
    }
  }

  @override
  Future<bool> unloadIdleModels() async {
    try {
      return await _channel.invokeMethod<bool>('unloadIdleModels') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<DomovoiHostSnapshot> loadSnapshot({
    Set<String> installedModelIds = const <String>{},
  }) async {
    try {
      final map =
          await _channel.invokeMapMethod<String, Object?>('getVaultMetrics');
      if (map == null) {
        return DomovoiHostSnapshot(installedModelIds: installedModelIds);
      }
      final rawProviders =
          (map['savedProviders'] as List<Object?>? ?? const <Object?>[])
              .map((e) => e.toString())
              .toSet();
      return DomovoiHostSnapshot(
        airlockEnabled: (map['airlockEnabled'] as bool?) ?? false,
        residentMb: (map['residentMb'] as int?) ?? 0,
        idleUnloadSeconds: (map['idleUnloadSeconds'] as int?) ?? 60,
        lastTrimLevel: (map['lastTrimLevel'] as int?) ?? 0,
        savedProviders: rawProviders,
        stoveHost: (map['stoveHost'] as String?) ?? '',
        stovePort: (map['stovePort'] as int?) ?? kStovePort,
        stovePaired: (map['stovePaired'] as bool?) ?? false,
        installedModelIds: installedModelIds,
      );
    } on MissingPluginException {
      return DomovoiHostSnapshot(installedModelIds: installedModelIds);
    } on PlatformException {
      return DomovoiHostSnapshot(installedModelIds: installedModelIds);
    }
  }
}

/// In-memory bridge for deterministic unit and widget tests.
class MemoryDomovoiHostBridge implements DomovoiHostBridge {
  MemoryDomovoiHostBridge({
    this.modelsDirectoryPath,
    this.airlockEnabled = false,
    this.residentMb = 0,
  });

  bool airlockEnabled;
  int residentMb;
  String? modelsDirectoryPath;
  final Map<String, String> keys = <String, String>{};
  final List<String> sharedPackets = <String>[];
  String stoveHost = '';
  int stovePort = kStovePort;
  String? stoveDerivedKeyBase64;
  int unloadCalls = 0;

  bool get stovePaired =>
      stoveHost.isNotEmpty &&
      stoveDerivedKeyBase64 != null &&
      stoveDerivedKeyBase64!.isNotEmpty;

  @override
  Future<bool> getAirlockEnabled() async => airlockEnabled;

  @override
  Future<void> setAirlockEnabled(bool enabled) async {
    airlockEnabled = enabled;
  }

  @override
  Future<void> saveProviderKey(String providerId, String apiKey) async {
    keys[providerId] = apiKey;
  }

  @override
  Future<bool> hasProviderKey(String providerId) async =>
      keys.containsKey(providerId);

  @override
  Future<Set<String>> getSavedProviders() async => keys.keys.toSet();

  @override
  Future<void> deleteProviderKey(String providerId) async {
    keys.remove(providerId);
  }

  @override
  Future<void> saveStoveConfig({
    required String host,
    required int port,
    required String derivedKeyBase64,
  }) async {
    stoveHost = host;
    stovePort = port;
    stoveDerivedKeyBase64 = derivedKeyBase64;
  }

  @override
  Future<StoveHostConfig> getStoveConfig() async => StoveHostConfig(
        host: stoveHost,
        port: stovePort,
        paired: stovePaired,
      );

  @override
  Future<void> clearStoveConfig() async {
    stoveHost = '';
    stovePort = kStovePort;
    stoveDerivedKeyBase64 = null;
  }

  @override
  Future<String?> getModelsDirectory() async => modelsDirectoryPath;

  @override
  Future<void> launchShareSheet(String scrubbedPacket) async {
    sharedPackets.add(scrubbedPacket);
  }

  @override
  Future<VaultMemoryMetrics> getVaultMetrics() async => VaultMemoryMetrics(
        residentMb: residentMb,
        idleUnloadSeconds: 60,
        lastTrimLevel: 0,
      );

  @override
  Future<bool> unloadIdleModels() async {
    unloadCalls += 1;
    residentMb = 0;
    return true;
  }

  @override
  Future<DomovoiHostSnapshot> loadSnapshot({
    Set<String> installedModelIds = const <String>{},
  }) async {
    return DomovoiHostSnapshot(
      airlockEnabled: airlockEnabled,
      residentMb: residentMb,
      idleUnloadSeconds: 60,
      lastTrimLevel: 0,
      savedProviders: keys.keys.toSet(),
      stoveHost: stoveHost,
      stovePort: stovePort,
      stovePaired: stovePaired,
      installedModelIds: installedModelIds,
    );
  }
}
