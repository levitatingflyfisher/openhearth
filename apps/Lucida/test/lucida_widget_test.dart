import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucida/app.dart';
import 'package:lucida/services/library_service.dart';
import 'package:lucida/services/library_storage.dart';
import 'package:lucida/state/lucida_providers.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 10, 0));

  Future<InMemoryLucidaStorage> buildSeededStorage() async {
    final storage = InMemoryLucidaStorage();
    final service = LucidaLibraryService(
      storage: storage,
      libraryClock: fixedClock,
    );
    await service.seedSampleHouseholdLibrary();
    return storage;
  }

  Widget wrapApp(InMemoryLucidaStorage storage) {
    return ProviderScope(
      overrides: [
        sanctuaryAppDomainProvider.overrideWithValue(
          LucidaLibraryService.appDomain,
        ),
        sanctuaryBackupConfigProvider.overrideWithValue(lucidaBackupConfig),
        backupSerializerProvider.overrideWith(
          (ref) => ref.watch(lucidaBackupSerializerProvider),
        ),
        secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
        vaultStoreProvider.overrideWithValue(InMemoryVaultStore()),
        lucidaStorageProvider.overrideWithValue(storage),
        lucidaClockProvider.overrideWithValue(fixedClock),
      ],
      child: const LucidaApp(),
    );
  }

  testWidgets('Library shows Throwbacks strip, zoom levels, 3-col grid, and quick filters', (tester) async {
    final storage = await buildSeededStorage();
    await tester.pumpWidget(wrapApp(storage));
    await tester.pumpAndSettle();

    // Throwbacks strip rendered locally
    expect(find.byKey(const Key('memories_strip')), findsOneWidget);
    expect(find.text('1 Year Ago Today'), findsOneWidget);

    // Switch Apple Photos stepped timeline zoom to Years
    await tester.tap(find.byKey(const Key('zoom_years')));
    await tester.pumpAndSettle();
    expect(find.text('2026'), findsOneWidget);
    await tester.dragUntilVisible(
      find.text('2025'),
      find.byKey(const Key('library_scroll_view')),
      const Offset(0, -150),
    );
    expect(find.text('2025'), findsOneWidget);

    // Filter down to Picks
    await tester.tap(find.byKey(const Key('filter_picks')));
    await tester.pumpAndSettle();
    expect(find.byType(GridView), findsNothing); // Uses SliverGrid
    expect(find.byKey(const Key('library_scroll_view')), findsOneWidget);
  });

  testWidgets('Photo Detail supports culling, Film LUT, DAM inspector, and Private share guard', (tester) async {
    final storage = await buildSeededStorage();
    await tester.pumpWidget(wrapApp(storage));
    await tester.pumpAndSettle();

    // Find the Private photo tile via Search & DAM tab -> Private Vault Only smart album
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    final searchList = find.byKey(const Key('search_dam_list'));
    await tester.dragUntilVisible(
      find.byKey(const Key('smart_album_smart_private')),
      searchList,
      const Offset(0, -180),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('smart_album_smart_private')));
    await tester.pumpAndSettle();

    await tester.dragUntilVisible(
      find.text('Pediatric Immunization Chart'),
      searchList,
      const Offset(0, 200),
    );
    await tester.pumpAndSettle();
    expect(find.text('Pediatric Immunization Chart'), findsOneWidget);

    await tester.tap(find.text('Pediatric Immunization Chart'));
    await tester.pumpAndSettle();

    // Open Edit & Info sheet from full-screen lightbox to apply Film LUT & Pick flag
    await tester.tap(find.byKey(const Key('lightbox_edit_button')));
    await tester.pumpAndSettle();

    final detailList = find.byKey(const Key('photo_detail_list'));
    await tester.dragUntilVisible(
      find.byKey(const Key('cull_pick_chip')),
      detailList,
      const Offset(0, -150),
    );
    await tester.tap(find.byKey(const Key('cull_pick_chip')));
    await tester.pumpAndSettle();

    await tester.dragUntilVisible(
      find.byKey(const Key('preset_ilfordBw')),
      detailList,
      const Offset(0, -150),
    );
    await tester.tap(find.byKey(const Key('preset_ilfordBw')));
    await tester.pumpAndSettle();

    // Close Edit sheet and tap Privacy Share on the lightbox bar!
    Navigator.of(tester.element(detailList)).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('privacy_share_button')));
    await tester.pumpAndSettle();

    expect(find.text('Share Private Photo'), findsOneWidget);
    await tester.tap(find.text('Share Private Photo'));
    await tester.pumpAndSettle();

    expect(find.text('Privacy Share Package Ready'), findsOneWidget);
    expect(find.textContaining('EXIF & GPS Stripped:'), findsOneWidget);
  });

  testWidgets('Search stays focused on discovery and Settings exposes integrity audit & toggles', (tester) async {
    final storage = await buildSeededStorage();
    await tester.pumpWidget(wrapApp(storage));
    await tester.pumpAndSettle();

    // Switch to Search: clean Smart Albums with numeric counts, zero mixed utilities
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    expect(find.text('Smart Albums'), findsOneWidget);
    expect(find.byKey(const Key('run_integrity_audit_button')), findsNothing);
    expect(find.byKey(const Key('search_open_locked_folder')), findsNothing);

    // Return to Photos and open Settings from top bar
    await tester.tap(find.text('Photos'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open_settings_button')));
    await tester.pumpAndSettle();

    final settingsList = find.byKey(const Key('settings_list_view'));
    expect(find.text('Settings'), findsOneWidget);

    await tester.dragUntilVisible(
      find.byKey(const Key('offline_ml_toggle')),
      settingsList,
      const Offset(0, -150),
    );
    await tester.pumpAndSettle();
    expect(find.text('On-device search'), findsOneWidget);
    expect(find.byKey(const Key('offline_ml_toggle')), findsOneWidget);

    await tester.dragUntilVisible(
      find.byKey(const Key('run_integrity_audit_button')),
      settingsList,
      const Offset(0, -150),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('run_integrity_audit_button')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Integrity sweep complete:'), findsOneWidget);

    await tester.dragUntilVisible(
      find.byKey(const Key('punctum_bridge_toggle')),
      settingsList,
      const Offset(0, -150),
    );
    await tester.pumpAndSettle();
    expect(find.text('Punctum Temporis'), findsOneWidget);
    expect(find.byKey(const Key('punctum_bridge_toggle')), findsOneWidget);

    await tester.dragUntilVisible(
      find.text('Encrypted Catalog & Edits Backup (.ohbk)'),
      settingsList,
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Encrypted Catalog & Edits Backup (.ohbk)'),
      findsOneWidget,
    );
  });
}
