import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../crypto/crypto_service.dart';
import 'secure_key_store.dart';

/// Production provider for [SecureKeyStore].
///
/// On web (`kIsWeb`), automatically namespaces keys by
/// [sanctuaryAppDomainProvider] when set so apps sharing one origin never
/// collide on `oh_mnemonic_v1` in `localStorage`. On native platforms each app
/// has an OS-isolated keychain so the standard unprefixed slot is preserved.
///
/// Override in tests with a mock or in-memory store.
final secureKeyStoreProvider = Provider<SecureKeyStore>((ref) {
  final appDomain = ref.watch(sanctuaryAppDomainProvider);
  if (kIsWeb && appDomain != null && appDomain.isNotEmpty) {
    return FlutterSecureKeyStore(null, appDomain);
  }
  return FlutterSecureKeyStore();
});
