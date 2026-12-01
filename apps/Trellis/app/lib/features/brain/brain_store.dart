/// The Brain settings and their custody (proposal-2 §7 wiring): which tier
/// the user has explicitly pinned, where the BYOK key lives, and how a
/// [Brain] is constructed at use time.
///
/// Custody law: the API key is held ONLY by the [BrainSecretStore] —
/// flutter_secure_storage in production — never the database, never prefs,
/// never a field that outlives a call. Deleting it deletes it.
///
/// Degradation law: a device whose secure storage cannot be read behaves
/// as "no brain". Study works fully without one, so the brain must never
/// be the thing that takes a session down.
library;

import 'dart:convert';

import 'package:brain_wiring/brain_wiring.dart';
import 'package:domovoi/domovoi.dart' show StoveClient;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'dio_brain_http.dart';

/// The narrow seam over secret storage, so widget tests inject an
/// in-memory map and never touch the plugin channel.
abstract interface class BrainSecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Production custody: flutter_secure_storage (Keystore-backed on Android,
/// WebCrypto-backed in the PWA), namespaced under `oh_trellis_` so OpenHearth
/// PWAs sharing one browser origin never collide on localStorage keys.
class SecureBrainSecretStore implements BrainSecretStore {
  SecureBrainSecretStore({
    FlutterSecureStorage? storage,
    this.keyPrefix = 'oh_trellis_',
  }) : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  final String keyPrefix;

  static const Duration _readDeadline = Duration(seconds: 5);

  String _scoped(String key) =>
      key.startsWith(keyPrefix) ? key : '$keyPrefix$key';

  @override
  Future<String?> read(String key) async {
    final scoped = await _storage.read(key: _scoped(key)).timeout(_readDeadline);
    if (scoped != null) return scoped;
    // Read-only fallback for keys saved before namespace scoping landed.
    if (keyPrefix.isNotEmpty && !key.startsWith(keyPrefix)) {
      return _storage.read(key: key).timeout(_readDeadline);
    }
    return null;
  }

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: _scoped(key), value: value);

  @override
  Future<void> delete(String key) async {
    await _storage.delete(key: _scoped(key));
    if (keyPrefix.isNotEmpty && !key.startsWith(keyPrefix)) {
      await _storage.delete(key: key);
    }
  }
}

/// Edges only, never the middle: enough for "yes, that's my key", useless
/// to a shoulder or a screenshot.
String maskKey(String key) {
  if (key.length <= 12) return '••••••••';
  return '${key.substring(0, 7)}…${key.substring(key.length - 4)}';
}

/// What [BrainStore.brainForUse] hands back: a Brain ready to run, or a
/// calm one-line reason there is none.
sealed class BrainUse {
  const BrainUse();
}

/// No runnable Brain right now. [message] is displayable as-is — the
/// task's "explains instead of running" line.
class BrainNotConfigured extends BrainUse {
  const BrainNotConfigured(this.message);
  final String message;
}

/// A Brain constructed for THIS use. Cloud tiers must pass the one egress
/// consent chokepoint before [brain] is asked anything (ADR-0003 law 6);
/// [egressHost] is the honest name the consent dialog shows.
class BrainReady extends BrainUse {
  const BrainReady({
    required this.brain,
    required this.provenance,
    required this.requiresEgressConsent,
    this.egressHost = '',
  });

  final Brain brain;

  /// Stamped into whatever this Brain generates (tier + model id).
  final Provenance provenance;

  final bool requiresEgressConsent;

  /// Where bytes would go, for the consent sentence. Empty for local/LAN.
  final String egressHost;
}

/// Builds the BYOK Anthropic Brain from a key. Injectable so tests swap in
/// a FakeBrain script — no test ever constructs a real HTTP path.
typedef AnthropicBrainFactory = ({Brain brain, Provenance provenance})
    Function(String apiKey);

class BrainStore {
  BrainStore({
    required BrainSecretStore secrets,
    AnthropicBrainFactory? anthropicFactory,
  })  : _secrets = secrets,
        _anthropicFactory = anthropicFactory ?? _realAnthropic;

  /// The production wiring: real secure storage, real AnthropicBrain over
  /// dio. Construction is cheap; nothing is read until asked.
  factory BrainStore.production() =>
      BrainStore(secrets: SecureBrainSecretStore());

  /// Secret-store entry names. Public so tests can prove custody.
  static const String tierName = 'brain.tier';
  static const String anthropicKeyName = 'brain.anthropic_api_key';
  static const String anthropicModelName = 'brain.anthropic_model';
  static const String stoveHostName = 'brain.stove_host';
  static const String stovePortName = 'brain.stove_port';
  static const String stoveSecretName = 'brain.stove_secret';

  final BrainSecretStore _secrets;
  final AnthropicBrainFactory _anthropicFactory;

  static ({Brain brain, Provenance provenance}) _realAnthropic(
    String apiKey, {
    String? model,
  }) {
    final brain = AnthropicBrain(
      http: DioBrainHttpClient(),
      apiKey: apiKey,
      model: model ?? AnthropicBrain.defaultModel,
    );
    return (brain: brain, provenance: brain.provenance);
  }

  Future<String> anthropicModel() async {
    final saved = (await _readSafe(anthropicModelName))?.trim();
    return (saved != null && saved.isNotEmpty)
        ? saved
        : AnthropicBrain.defaultModel;
  }

  Future<void> saveAnthropicModel(String model) =>
      _secrets.write(anthropicModelName, model.trim());

  Future<void> saveStoveConfig({
    required String host,
    int port = 4663,
    required String secret,
  }) async {
    await _secrets.write(stoveHostName, host.trim());
    await _secrets.write(stovePortName, '$port');
    await _secrets.write(stoveSecretName, secret.trim());
  }

  /// Reads that must never take the app down: an unreadable secret store
  /// (no plugin, locked keystore) is "nothing stored".
  Future<String?> _readSafe(String key) async {
    try {
      return await _secrets.read(key);
    } catch (_) {
      return null;
    }
  }

  /// The persisted tier choice. Only [pinTier] ever changes it.
  Future<TierSelection> selection() async {
    final raw = await _readSafe(tierName);
    final tier = raw == null ? null : BrainTier.values.asNameMap()[raw];
    if (tier == null) return const TierSelection.initial();
    return const TierSelection.initial().pin(tier);
  }

  /// The user's hand pins a tier (including [BrainTier.none]).
  Future<void> pinTier(BrainTier tier) => _secrets.write(tierName, tier.name);

  Future<bool> hasAnthropicKey() async =>
      (await _readSafe(anthropicKeyName)) != null;

  /// The masked display form, or null when no key is stored.
  Future<String?> maskedAnthropicKey() async {
    final key = await _readSafe(anthropicKeyName);
    return key == null ? null : maskKey(key);
  }

  Future<void> saveAnthropicKey(String key) =>
      _secrets.write(anthropicKeyName, key.trim());

  Future<void> deleteAnthropicKey() => _secrets.delete(anthropicKeyName);

  /// Constructs the Brain for the pinned tier AT USE TIME, or explains why
  /// none is available.
  Future<BrainUse> brainForUse() async {
    final sel = await selection();
    if (!sel.brainEnabled) {
      return const BrainNotConfigured(
          'Study works fully without a brain. To distill courses and ask '
          'for critiques, choose one under Thinking, in the Courses tab.');
    }
    switch (sel.tier) {
      case BrainTier.none:
        return const BrainNotConfigured(
            'Study works fully without a brain.');
      case BrainTier.byokAnthropic:
        final key = await _readSafe(anthropicKeyName);
        if (key == null || key.isEmpty) {
          return const BrainNotConfigured(
              'Your Anthropic brain needs its API key. Add it under '
              'Thinking, in the Courses tab.');
        }
        final customModel = (await _readSafe(anthropicModelName))?.trim();
        final built = customModel != null &&
                customModel.isNotEmpty &&
                identical(_anthropicFactory, _realAnthropic)
            ? _realAnthropic(key, model: customModel)
            : _anthropicFactory(key);
        return BrainReady(
          brain: built.brain,
          provenance: built.provenance,
          requiresEgressConsent: true,
          egressHost: 'api.anthropic.com',
        );
      case BrainTier.byokOpenAiCompatible:
        return const BrainNotConfigured(
            'An OpenAI-compatible endpoint is not wired in this build yet. '
            'Pick another brain under Thinking, in the Courses tab.');
      case BrainTier.stove:
        final host = (await _readSafe(stoveHostName))?.trim();
        final secret = await _readSafe(stoveSecretName);
        if (host != null &&
            host.isNotEmpty &&
            secret != null &&
            secret.isNotEmpty) {
          final port = int.tryParse(await _readSafe(stovePortName) ?? '') ?? 4663;
          return BrainReady(
            brain: StoveClient(
              host: host,
              port: port,
              secret: () async => utf8.encode(secret),
            ),
            provenance: const Provenance(
              brainTier: BrainTier.stove,
              modelId: 'domovoi-stove',
            ),
            requiresEgressConsent: false,
          );
        }
        return BrainReady(
          brain: UnavailableTierBrain(sel.tier),
          provenance:
              Provenance(brainTier: sel.tier, modelId: 'not-installed'),
          requiresEgressConsent: false,
        );
      case BrainTier.localStub:
        return BrainReady(
          brain: UnavailableTierBrain(sel.tier),
          provenance:
              Provenance(brainTier: sel.tier, modelId: 'not-installed'),
          requiresEgressConsent: false,
        );
    }
  }
}
