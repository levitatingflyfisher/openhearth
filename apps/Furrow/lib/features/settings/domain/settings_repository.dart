import 'package:furrow/features/settings/domain/user_prefs.dart';
import 'package:openhearth_design/openhearth_design.dart';

abstract interface class SettingsRepository {
  Future<UserPrefs> getUserPrefs();
  Stream<UserPrefs> watchUserPrefs();
  Future<void> setThemeMode(OhThemeModePreference mode);
  Future<void> setTimeFormat(TimeFormat format);

  /// Whether onboarding has been completed (`'onboarded' == 'true'`).
  Future<bool> isOnboarded();

  /// Records that onboarding is done so the router lets the user into `/today`.
  Future<void> markOnboarded();
}
