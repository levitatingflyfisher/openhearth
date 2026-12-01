import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucida/app.dart';
import 'package:lucida/screens/archived_screen.dart';
import 'package:lucida/screens/locked_folder_screen.dart';
import 'package:lucida/screens/memory_mutes_screen.dart';
import 'package:lucida/services/library_service.dart';
import 'package:lucida/services/library_storage.dart';
import 'package:lucida/services/locked_folder_service.dart';
import 'package:lucida/state/lucida_providers.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 10, 0));

  Future<({InMemoryLucidaStorage storage, LucidaLibraryService lib})>
      buildSeeded() async {
    final storage = InMemoryLucidaStorage();
    final lib = LucidaLibraryService(
      storage: storage,
      libraryClock: fixedClock,
    );
    await lib.seedSampleHouseholdLibrary();
    return (storage: storage, lib: lib);
  }

  Widget wrapScope({
    required InMemoryLucidaStorage storage,
    required Widget child,
  }) {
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
      child: MaterialApp(
        theme: OhTheme.light(),
        darkTheme: OhTheme.hearthDark(),
        home: child,
      ),
    );
  }

  testWidgets('ArchivedScreen lists archived photos and restores with OhUndoBar', (tester) async {
    final seeded = await buildSeeded();
    final target = seeded.lib.activeAssets.first;
    await seeded.lib.archiveAsset(target.id);

    await tester.pumpWidget(
      wrapScope(storage: seeded.storage, child: const ArchivedScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Archived'), findsOneWidget);
    expect(find.text(target.displayTitle), findsOneWidget);

    // Restore to Library -> shows non-expiring OhUndoBar!
    await tester.tap(find.byKey(Key('unarchive_${target.id}')));
    await tester.pumpAndSettle();

    expect(find.text('No Archived Photos'), findsOneWidget);
    expect(find.textContaining('Restored "${target.displayTitle}"'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);

    // Tap Undo -> moves it right back to Archived!
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text(target.displayTitle), findsOneWidget);
  });

  testWidgets('MemoryMutesScreen toggles muted people, adds muted date ranges, and unmutes photos', (tester) async {
    final seeded = await buildSeeded();
    final target = seeded.lib.activeAssets.first;
    await seeded.lib.setAssetMutedInMemories(target.id, true);

    await tester.pumpWidget(
      wrapScope(storage: seeded.storage, child: const MemoryMutesScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Memory Mutes'), findsOneWidget);
    expect(find.byKey(const Key('mute_person_chip_Leo')), findsOneWidget);

    // Toggle Leo mute chip
    await tester.tap(find.byKey(const Key('mute_person_chip_Leo')));
    await tester.pumpAndSettle();
    expect(find.text('Muted People (1)'), findsOneWidget);

    // Add a muted date range with anniversaries enabled
    await tester.tap(find.byKey(const Key('add_muted_date_bar_button')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('mute_range_label_field')),
      'Hard November Week',
    );
    await tester.tap(find.byKey(const Key('mute_range_save_button')));
    await tester.pumpAndSettle();

    expect(find.text('Hard November Week'), findsOneWidget);
    expect(find.textContaining('Anniversaries muted'), findsOneWidget);

    // Scroll down to unmute the individually muted photo
    final list = find.byKey(const Key('memory_mutes_list_view'));
    await tester.dragUntilVisible(
      find.byKey(Key('unmute_photo_${target.id}')),
      list,
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('unmute_photo_${target.id}')));
    await tester.pumpAndSettle();

    expect(find.text('Muted Photos (0)'), findsOneWidget);
  });

  testWidgets('LockedFolderScreen setup, wrong PIN rejection, unlock, Folio handoff, Lock Now, and auto-lock on exit', (tester) async {
    final seeded = await buildSeeded();
    final storage = seeded.storage;
    final lib = seeded.lib;

    // Seed a Locked Folder item using a known PIN
    final lockedSvc = LockedFolderService(
      storage: storage,
      lockedClock: fixedClock,
    );
    await lockedSvc.setupPassphrase('2468');
    final bytes = Uint8List.fromList(utf8.encode('PASSPORT_BYTES_TEST'));
    storage.putVirtualFile('/nas/private/passport.jpg', bytes);
    final passport = (await lib.ingestInPlace(
      sourcePath: '/nas/private/passport.jpg',
      title: 'Family Passport Scan',
    ))
        .asset;
    await lockedSvc.lockAsset(passport, removeOpenBytes: true);
    await lib.removeAssetForLockedFolder(passport.id);
    lockedSvc.lock();

    // Launch full LucidaApp and navigate Vault -> Locked Folder so we can test pop auto-lock!
    await tester.pumpWidget(
      ProviderScope(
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
      ),
    );
    await tester.pumpAndSettle();

    // Verify passport does NOT appear in Library!
    expect(find.text('Family Passport Scan'), findsNothing);

    // Open Settings -> discreet Private Vault entry (no prominent Vault tab)
    await tester.tap(find.byKey(const Key('open_settings_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_open_locked_folder')));
    await tester.pumpAndSettle();

    expect(find.text('Private Vault'), findsWidgets);

    // Enter wrong PIN -> rejected cleanly
    await tester.enterText(
      find.byKey(const Key('locked_unlock_pin_field')),
      '0000',
    );
    await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('locked_unlock_error')), findsOneWidget);

    // Enter right PIN -> unlocks and shows visual photo tile
    await tester.enterText(
      find.byKey(const Key('locked_unlock_pin_field')),
      '2468',
    );
    await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(Key('locked_photo_tap_${passport.id}')), findsOneWidget);

    // Tap photo tile to open full-screen LockedPhotoDetailScreen & Folio Handoff sheet
    await tester.tap(find.byKey(Key('locked_photo_tap_${passport.id}')));
    await tester.pumpAndSettle();
    expect(find.text('Family Passport Scan'), findsWidgets);

    await tester.tap(find.byKey(const Key('locked_detail_folio_handoff_button')));
    await tester.pumpAndSettle();
    expect(find.text('OpenHearth Folio Handoff'), findsOneWidget);
    expect(find.textContaining('Suggested Category: identity'), findsOneWidget);
    Navigator.of(tester.element(find.text('OpenHearth Folio Handoff'))).pop();
    await tester.pumpAndSettle();

    // Return to Vault grid, then back to Settings -> MUST auto-lock immediately!
    await tester.tap(find.byKey(const Key('locked_lightbox_back_button')));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Re-open Private Vault -> MUST show the Locked Gate again!
    await tester.tap(find.byKey(const Key('settings_open_locked_folder')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('locked_unlock_pin_field')), findsOneWidget);
    expect(find.byKey(Key('locked_photo_tap_${passport.id}')), findsNothing);

    // Unlock again, open detail, and unlock photo back to Library!
    await tester.enterText(
      find.byKey(const Key('locked_unlock_pin_field')),
      '2468',
    );
    await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('locked_photo_tap_${passport.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('locked_detail_unlock_button')));
    await tester.pumpAndSettle();

    expect(find.text('Vault is empty'), findsOneWidget);
  });

  testWidgets('LockedFolderScreen first-time PIN setup validates and unlocks cleanly', (tester) async {
    final seeded = await buildSeeded();
    await tester.pumpWidget(
      wrapScope(storage: seeded.storage, child: const LockedFolderScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Set Vault PIN'), findsOneWidget);

    // Too short PIN shows validation error
    await tester.enterText(find.byKey(const Key('locked_setup_pin_field')), '12');
    await tester.enterText(
      find.byKey(const Key('locked_setup_confirm_field')),
      '12',
    );
    await tester.tap(find.byKey(const Key('locked_setup_submit_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('locked_unlock_error')), findsOneWidget);

    // Valid matching PIN unlocks!
    await tester.enterText(
      find.byKey(const Key('locked_setup_pin_field')),
      '5678',
    );
    await tester.enterText(
      find.byKey(const Key('locked_setup_confirm_field')),
      '5678',
    );
    await tester.tap(find.byKey(const Key('locked_setup_submit_button')));
    await tester.pumpAndSettle();

    expect(find.text('Vault is empty'), findsOneWidget);

    // Lock button locks immediately
    await tester.tap(find.byKey(const Key('locked_lock_now_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('locked_unlock_pin_field')), findsOneWidget);
  });
}
