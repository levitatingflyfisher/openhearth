// lib/core/providers/core_providers.dart
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:glass/core/providers/retry_policy.dart';
import 'package:glass/core/storage/app_database.dart';
import 'package:glass/features/settings/settings_controller.dart';
import 'package:glass/features/weather/data/locations_repository.dart';
import 'package:glass/features/weather/data/models.dart';
import 'package:glass/features/weather/data/open_meteo_client.dart';
import 'package:glass/features/weather/data/weather_repository.dart';
import 'package:glass/features/weather/domain/geo.dart';

part 'core_providers.g.dart';

/// The wall clock, injectable so "Updated 12 minutes ago" is testable.
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// App-scoped Undo controller for place removals on LocationsScreen.
///
/// Hoisted out of widget state so `afterGlassRestore` can cancel any pending
/// Undo offer when a destructive backup restore replaces the database.
@Riverpod(keepAlive: true)
OhUndoController locationsUndoController(Ref ref) {
  final controller = OhUndoController();
  ref.onDispose(controller.dispose);
  return controller;
}

/// Set by the Places overview to ask Home to jump to a city (then Home clears
/// it). Lets the list double as a switcher without coupling the two screens.
/// Kept alive like the StateProvider it replaces: Places sets the request
/// with no listener of its own, and it must wait there for Home.
@Riverpod(keepAlive: true)
class SelectedCityId extends _$SelectedCityId {
  @override
  String? build() => null;

  /// Ask Home to turn to the place [id].
  void request(String id) => state = id;

  /// Home has turned there (or the place is gone); drop the request.
  void clear() => state = null;
}

// keepAlive: these own a closeable resource (the DB handle / the HTTP client).
// As autoDispose providers they were torn down and closed the instant a
// `ref.read` with no live listener returned, which aborted any in-flight
// request. As app-singletons they live for the session; onDispose fires only
// at teardown.
@Riverpod(keepAlive: true)
AppDatabase appDatabase(Ref ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
}

@Riverpod(keepAlive: true)
OpenMeteo openMeteo(Ref ref) {
  final client = OpenMeteo();
  ref.onDispose(client.close);
  return client;
}

@riverpod
LocationsRepository locationsRepository(Ref ref) =>
    LocationsRepository(ref.watch(appDatabaseProvider));

@riverpod
WeatherRepository weatherRepository(Ref ref) => WeatherRepository(
      ref.watch(appDatabaseProvider),
      ref.watch(openMeteoProvider),
    );

/// All saved places, in display order: the Home page-view and the Places list.
/// A failed read shows its error and Try again; see [noAutoRetry].
@Riverpod(retry: noAutoRetry)
Stream<List<SavedLocation>> savedLocations(Ref ref) =>
    ref.watch(locationsRepositoryProvider).watchAll();

/// The forecast for one saved location (cache-aware).
///
/// Call `ref.read(forecastProvider(locationId).notifier).forceRefresh()` to
/// trigger a single cache-bypassing fetch attempt. A failed fetch is never
/// retried on its own; see [noAutoRetry].
@Riverpod(retry: noAutoRetry, name: 'forecastProvider')
class ForecastNotifier extends _$ForecastNotifier {
  @override
  Future<Forecast> build(String locationId) async {
    // Watch the saved-locations stream (not a one-shot byId) so a coordinate
    // change to this place (e.g. re-resolving "My location" into a new rounded
    // cell while Home stays mounted behind the add-sheet) recomputes the
    // forecast instead of leaving the previous location's weather on screen.
    final locations = await ref.watch(savedLocationsProvider.future);
    // Watch settings from SQLite so lowering precision re-rounds and refetches
    // every forecast, and no request goes out before SQLite supplies precision.
    final settings = await ref.watch(settingsProvider.future);
    final repo = ref.watch(weatherRepositoryProvider);
    return _loadForecast(
      locations: locations,
      locationId: locationId,
      precision: settings.precision,
      repo: repo,
      force: false,
    );
  }

  /// Performs a single cache-bypassing fetch attempt for this location without
  /// invalidating the provider (so a failure never causes a second fetch).
  Future<void> forceRefresh() async {
    final next = await AsyncValue.guard(() async {
      final locations = await ref.read(savedLocationsProvider.future);
      final settings = await ref.read(settingsProvider.future);
      final repo = ref.read(weatherRepositoryProvider);
      return _loadForecast(
        locations: locations,
        locationId: locationId,
        precision: settings.precision,
        repo: repo,
        force: true,
      );
    });
    if (!ref.mounted) return;
    state = next;
  }

  Future<Forecast> _loadForecast({
    required List<SavedLocation> locations,
    required String locationId,
    required LocationPrecision precision,
    required WeatherRepository repo,
    required bool force,
  }) {
    SavedLocation? loc;
    for (final l in locations) {
      if (l.id == locationId) {
        loc = l;
        break;
      }
    }
    if (loc == null) throw WeatherException('That place is no longer saved.');
    return repo.getForecast(loc, precision: precision, force: force);
  }
}
