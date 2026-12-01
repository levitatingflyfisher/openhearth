import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:furrow/core/providers/core_providers.dart';
import 'package:furrow/core/router/app_router.dart';
import 'package:furrow/core/storage/app_database.dart';
import 'package:furrow/features/habits/data/focus_override_store.dart';
import 'package:furrow/features/habits/data/habit_marks_dao.dart';
import 'package:furrow/features/habits/data/habits_dao.dart';
import 'package:furrow/features/habits/data/habits_repository.dart';
import 'package:furrow/features/onboarding/presentation/onboarding_screen.dart';
import 'package:furrow/features/settings/data/local_settings_repository.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

/// The router sends a device with an empty UserPrefs table to onboarding.
/// Onboarding used to leave a row behind by writing a weekStart preference
/// that nothing read (furrow:mind-in-mind-15); with that preference gone,
/// finishing onboarding must write an explicit marker, or every new user
/// would loop back into it.
void main() {
  testWidgets('finishing onboarding leaves the onboarded marker',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final router = GoRouter(
      initialLocation: '/onboarding',
      routes: [
        GoRoute(
            path: '/onboarding', builder: (_, _) => const OnboardingScreen()),
        GoRoute(path: '/today', builder: (_, _) => const Text('TODAY')),
      ],
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
      child: MaterialApp.router(routerConfig: router),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Begin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('A blank field'));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();

    final rows = (await tester.runAsync(() => db.select(db.userPrefs).get()))!;
    expect({for (final r in rows) r.key: r.value}, {'onboarded': 'true'});
    expect(find.text('TODAY'), findsOneWidget);
    await db.close();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
      'router gates /today on explicit onboarded key, not non-empty userPrefs',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final settings = LocalSettingsRepository(db);
    final repo = HabitsRepository(HabitsDao(db), HabitMarksDao(db));

    // Pre-onboarding writes to theme_mode, virtue focus overrides, and virtue
    // seeding must NOT bypass /onboarding.
    await tester.runAsync(() async {
      await settings.setThemeMode(OhThemeModePreference.dark);
      await FocusOverrideStore(db).setOverride(DateTime(2026, 7, 27), 'order');
      await repo.seedFranklinVirtues(focusKey: 'temperance');
    });

    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
        cryptoServiceProvider.overrideWithValue(FakeCryptoService()),
        sanctuaryAppDomainProvider.overrideWithValue('furrow'),
        sanctuaryBackupConfigProvider.overrideWithValue(
          const SanctuaryBackupConfig(
            appId: 'furrow',
            aadContext: 'furrow-backup/v1',
            appDisplayName: 'Furrow',
          ),
        ),
        backupReminderStoreProvider
            .overrideWithValue(InMemoryBackupReminderStore()),
      ],
    );

    final router = container.read(appRouterProvider);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
      ),
    ));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }

    expect(find.byType(OnboardingScreen), findsOneWidget,
        reason: 'writing theme_mode before onboarding must not bypass it');

    // Marking onboarded explicitly opens /today.
    await tester.runAsync(() => settings.markOnboarded());
    router.go('/today');
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }

    expect(find.byType(OnboardingScreen), findsNothing);

    await db.close();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });
}
