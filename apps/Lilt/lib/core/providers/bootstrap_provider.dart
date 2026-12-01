import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'repository_providers.dart';
import 'retry_policy.dart';

/// Async provider that resolves once the read-only bundled name catalog is
/// loaded into memory. Await this in the app shell before showing screens.
final bootstrapProvider = FutureProvider<void>((ref) async {
  final repo = ref.read(namesRepositoryProvider);
  await repo.ensureLoaded();
}, retry: noAutoRetry);
