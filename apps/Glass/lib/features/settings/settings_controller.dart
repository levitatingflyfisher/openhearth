// lib/features/settings/settings_controller.dart
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:glass/core/providers/core_providers.dart';
import 'package:glass/core/providers/retry_policy.dart';
import 'package:glass/features/settings/data/settings_repository.dart';
import 'package:glass/features/settings/domain/settings.dart';
import 'package:glass/features/weather/domain/geo.dart';
import 'package:glass/features/weather/domain/units.dart';

part 'settings_controller.g.dart';

/// Pre-loaded settings seeded in `main()` before `runApp` so frame 1 paints
/// with the persisted theme without a flash while SQLite loads.
final initialSettingsProvider =
    Provider<GlassSettings>((ref) => GlassSettings.initial);

@riverpod
SettingsRepository settingsRepository(Ref ref) =>
    SettingsRepository(ref.watch(appDatabaseProvider));

/// Reactive household settings backed by Drift SQLite (`AppSettings`).
///
/// Uses `AsyncNotifier` so one-shot `.future` reads always resolve even when
/// no widget is currently watching, while a Drift `watch()` subscription keeps
/// state reactive to out-of-band SQLite updates such as backup restore.
@Riverpod(keepAlive: true, retry: noAutoRetry)
class Settings extends _$Settings {
  @override
  Future<GlassSettings> build() async {
    final repo = ref.watch(settingsRepositoryProvider);
    final initial = await repo.load();
    if (!ref.mounted) return initial;
    final sub = repo.watch().listen((next) {
      if (ref.mounted && state.value != next) {
        state = AsyncData(next);
      }
    });
    ref.onDispose(sub.cancel);
    return initial;
  }

  Future<void> setUnits(UnitSystem u) async {
    final repo = ref.read(settingsRepositoryProvider);
    await repo.setUnits(u);
    final next = await repo.load();
    if (ref.mounted && state.value != next) state = AsyncData(next);
  }

  Future<void> setPrecision(LocationPrecision p) async {
    final repo = ref.read(settingsRepositoryProvider);
    await repo.setPrecisionAndReRound(p);
    final next = await repo.load();
    if (ref.mounted && state.value != next) state = AsyncData(next);
  }

  Future<void> setTheme(OhThemeModePreference t) async {
    final repo = ref.read(settingsRepositoryProvider);
    await repo.setTheme(t);
    final next = await repo.load();
    if (ref.mounted && state.value != next) state = AsyncData(next);
  }

  Future<void> setLastPlaceId(String? placeId) async {
    final repo = ref.read(settingsRepositoryProvider);
    await repo.setLastPlaceId(placeId);
    final next = await repo.load();
    if (ref.mounted && state.value != next) state = AsyncData(next);
  }
}

/// Resolved settings for synchronous UI reads: returns the live SQLite value
/// once available, falling back to [initialSettingsProvider] on frame 0.
@riverpod
GlassSettings currentSettings(Ref ref) =>
    ref.watch(settingsProvider).value ?? ref.watch(initialSettingsProvider);
