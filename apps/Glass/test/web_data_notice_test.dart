import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glass/core/providers/core_providers.dart';
import 'package:glass/core/router/app_router.dart';
import 'package:glass/core/storage/app_database.dart';
import 'package:glass/features/sanctuary_backup/backup_config.dart';
import 'package:glass/main.dart';
import 'package:go_router/go_router.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

/// On the web the household's places and settings live in the browser, and
/// clearing the browser's website data erases them. The family opens the app
/// in a phone browser, so the real [GlassApp] must say so above every screen
/// on the web, and say nothing off it.
void main() {
  tearDown(() => debugOhWebDataNoticeOnWeb = null);

  Future<AppDatabase> pumpApp(WidgetTester tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.pumpWidget(ProviderScope(
      overrides: [
        appRouterProvider.overrideWith(
          (ref) => GoRouter(routes: [
            GoRoute(path: '/', builder: (_, _) => const SizedBox()),
          ]),
        ),
        appDatabaseProvider.overrideWithValue(db),
        sanctuaryAppDomainProvider.overrideWithValue('weatherglass'),
        sanctuaryBackupConfigProvider.overrideWithValue(glassBackupConfig),
        backupSerializerProvider.overrideWithValue(FakeBackupSerializer()),
        secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
        vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
      ],
      child: const GlassApp(),
    ));
    await tester.pump();
    return db;
  }

  Future<void> disposeApp(WidgetTester tester, AppDatabase db) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(db.close);
  }

  testWidgets('on the web the app shows the data notice once',
      (tester) async {
    debugOhWebDataNoticeOnWeb = true;
    final db = await pumpApp(tester);
    expect(find.text(ohWebDataNotice), findsOneWidget);
    await disposeApp(tester, db);
  });

  testWidgets('off the web the app shows no data notice', (tester) async {
    debugOhWebDataNoticeOnWeb = false;
    final db = await pumpApp(tester);
    expect(find.text(ohWebDataNotice), findsNothing);
    await disposeApp(tester, db);
  });
}
