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

    expect(find.text('Archived (Out of Sight)'), findsOneWidget);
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

    // Go to Vault tab and scroll to Locked Folder
    await tester.tap(find.text('Vault'));
    await tester.pumpAndSettle();
    final settingsList = find.byKey(const Key('settings_list_view'));
    await tester.dragUntilVisible(
      find.byKey(const Key('settings_open_locked_folder')),
      settingsList,
      const Offset(0, -180),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_open_locked_folder')));
    await tester.pumpAndSettle();

    expect(find.text('Locked Folder Is Sealed'), findsOneWidget);

    // Enter wrong PIN -> rejected cleanly
    await tester.enterText(
      find.byKey(const Key('locked_unlock_pin_field')),
      '0000',
    );
    await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('locked_unlock_error')), findsOneWidget);

    // Enter right PIN -> unlocks and shows locked item
    await tester.enterText(
      find.byKey(const Key('locked_unlock_pin_field')),
      '2468',
    );
    await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
    await tester.pumpAndSettle();

    expect(find.text('Family Passport Scan'), findsOneWidget);

    // Open Folio Handoff sheet
    await tester.tap(find.byKey(Key('locked_folio_handoff_${passport.id}')));
    await tester.pumpAndSettle();
    expect(find.text('OpenHearth Folio Handoff'), findsOneWidget);
    expect(find.textContaining('Suggested Category: identity'), findsOneWidget);
    Navigator.of(tester.element(find.text('OpenHearth Folio Handoff'))).pop();
    await tester.pumpAndSettle();

    // Pop back to Vault Settings -> MUST auto-lock immediately!
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Re-open Locked Folder -> MUST show the Locked Gate again!
    await tester.dragUntilVisible(
      find.byKey(const Key('settings_open_locked_folder')),
      settingsList,
      const Offset(0, -180),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_open_locked_folder')));
    await tester.pumpAndSettle();
    expect(find.text('Locked Folder Is Sealed'), findsOneWidget);
    expect(find.text('Family Passport Scan'), findsNothing);

    // Unlock again and restore to Library!
    await tester.enterText(
      find.byKey(const Key('locked_unlock_pin_field')),
      '2468',
    );
    await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('locked_restore_${passport.id}')));
    await tester.pumpAndSettle();

    expect(find.text('Locked Folder Is Empty'), findsOneWidget);
  });

  testWidgets('LockedFolderScreen first-time PIN setup validates and unlocks cleanly', (tester) async {
    final seeded = await buildSeeded();
    await tester.pumpWidget(
      wrapScope(storage: seeded.storage, child: const LockedFolderScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Set Up Your Locked Folder'), findsOneWidget);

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

    expect(find.text('Locked Folder Is Empty'), findsOneWidget);

    // Lock Now button locks immediately
    await tester.tap(find.byKey(const Key('locked_lock_now_button')));
    await tester.pumpAndSettle();
    expect(find.text('Locked Folder Is Sealed'), findsOneWidget);
  });
}
