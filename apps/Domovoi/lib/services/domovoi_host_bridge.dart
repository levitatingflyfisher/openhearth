import 'package:flutter/services.dart';

/// Host platform bridge connecting Flutter UI to `MainActivity.kt` Android
/// Keystore vault, `:airlock` Master Switch flag, and `ACTION_SEND` Share Sheet.
abstract class DomovoiHostBridge {
  Future<bool> getAirlockEnabled();
  Future<void> setAirlockEnabled(bool enabled);
  Future<void> saveProviderKey(String providerId, String apiKey);
  Future<bool> hasProviderKey(String providerId);
  Future<void> deleteProviderKey(String providerId);
  Future<void> launchShareSheet(String scrubbedPacket);
  Future<VaultMemoryMetrics> getVaultMetrics();
  Future<void> unloadIdleModels();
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
  Future<void> unloadIdleModels() async {
    try {
      await _channel.invokeMethod<bool>('unloadIdleModels');
    } on MissingPluginException {
      // No-op on non-Android host.
    }
  }
}

/// In-memory bridge for deterministic unit and widget tests.
class MemoryDomovoiHostBridge implements DomovoiHostBridge {
  bool airlockEnabled = false;
  int residentMb = 0;
  final Map<String, String> keys = <String, String>{};
  final List<String> sharedPackets = <String>[];
  int unloadCalls = 0;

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
  Future<void> deleteProviderKey(String providerId) async {
    keys.remove(providerId);
  }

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
  Future<void> unloadIdleModels() async {
    unloadCalls += 1;
    residentMb = 0;
  }
}
