import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucida/models/photo_asset.dart';
import 'package:lucida/screens/archived_screen.dart';
import 'package:lucida/screens/library_screen.dart';
import 'package:lucida/screens/locked_folder_screen.dart';
import 'package:lucida/screens/locked_photo_detail_screen.dart';
import 'package:lucida/screens/memories_screen.dart';
import 'package:lucida/screens/memory_mutes_screen.dart';
import 'package:lucida/screens/photo_detail_screen.dart';
import 'package:lucida/screens/search_dam_screen.dart';
import 'package:lucida/screens/settings_screen.dart';
import 'package:lucida/services/library_service.dart';
import 'package:lucida/services/library_storage.dart';
import 'package:lucida/services/locked_folder_service.dart';
import 'package:lucida/state/lucida_providers.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:sanctuary_backup_ui/testing.dart';

/// WCAG SC 1.4.10 Reflow width: 320 CSS px.
const Size _kNarrow = Size(320, 640);

/// WCAG SC 1.4.4 Resize Text maximum: 200%.
const double _kMaxScale = 2.0;

/// Approximates Android 14+ non-linear text scaling curve alongside linear 2.0x.
class _NonLinearTextScaler extends TextScaler {
  const _NonLinearTextScaler(this.factor);

  final double factor;

  @override
  double scale(double fontSize) {
    final taper = (fontSize / 30.0).clamp(0.0, 1.0);
    final effective = factor - (factor - 1.0) * 0.3 * taper;
    return fontSize * effective;
  }

  @override
  double get textScaleFactor => factor;
}

void main() {
  final fixedClock = Clock.fixed(DateTime.utc(2026, 6, 15, 10, 0));

  final curves = <String, TextScaler>{
    'linear': const TextScaler.linear(_kMaxScale),
    'android14-nonlinear': const _NonLinearTextScaler(_kMaxScale),
  };

  Future<({InMemoryLucidaStorage storage, PhotoAsset sample})> seed() async {
    final storage = InMemoryLucidaStorage();
    final service = LucidaLibraryService(
      storage: storage,
      libraryClock: fixedClock,
    );
    await service.seedSampleHouseholdLibrary();
    return (storage: storage, sample: service.activeAssets.first);
  }

  Future<void> pumpAtScale(
    WidgetTester tester, {
    required Widget screen,
    required InMemoryLucidaStorage storage,
    required TextScaler scaler,
  }) async {
    tester.view.physicalSize = _kNarrow;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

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
        child: MaterialApp(
          theme: OhTheme.light(),
          darkTheme: OhTheme.hearthDark(),
          home: MediaQuery(
            data: MediaQueryData(size: _kNarrow, textScaler: scaler),
            child: screen,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final curve in curves.entries) {
    testWidgets('Empty LibraryScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final storage = InMemoryLucidaStorage();
      await pumpAtScale(
        tester,
        screen: const LibraryScreen(),
        storage: storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('LibraryScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seed();
      await pumpAtScale(
        tester,
        screen: const LibraryScreen(),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('PhotoDetailScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seed();
      await pumpAtScale(
        tester,
        screen: PhotoDetailScreen(assetId: seeded.sample.id),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('MemoriesScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seed();
      await pumpAtScale(
        tester,
        screen: const MemoriesScreen(),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('LockedPhotoDetailScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seed();
      final lockedSvc = LockedFolderService(
        storage: seeded.storage,
        lockedClock: fixedClock,
      );
      await lockedSvc.setupPassphrase('4321');
      await lockedSvc.lockAsset(seeded.sample, removeOpenBytes: false);

      tester.view.physicalSize = _kNarrow;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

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
            lucidaStorageProvider.overrideWithValue(seeded.storage),
            lucidaLockedFolderServiceProvider.overrideWithValue(lockedSvc),
            lucidaClockProvider.overrideWithValue(fixedClock),
          ],
          child: MaterialApp(
            theme: OhTheme.light(),
            darkTheme: OhTheme.hearthDark(),
            home: MediaQuery(
              data: MediaQueryData(size: _kNarrow, textScaler: curve.value),
              child: LockedPhotoDetailScreen(assetId: seeded.sample.id),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('SearchDamScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seed();
      await pumpAtScale(
        tester,
        screen: const SearchDamScreen(),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('SettingsScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seed();
      await pumpAtScale(
        tester,
        screen: const SettingsScreen(),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('ArchivedScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seed();
      final svc = LucidaLibraryService(
        storage: seeded.storage,
        libraryClock: fixedClock,
      );
      await svc.load();
      await svc.archiveAsset(seeded.sample.id);
      await pumpAtScale(
        tester,
        screen: const ArchivedScreen(),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('MemoryMutesScreen survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seed();
      final svc = LucidaLibraryService(
        storage: seeded.storage,
        libraryClock: fixedClock,
      );
      await svc.load();
      await svc.setPersonMutedInMemories('Leo', true);
      await svc.addMutedDateRange(
        label: 'Muted Week',
        startDay: '2024-11-10',
        endDay: '2024-11-17',
      );
      await svc.setAssetMutedInMemories(seeded.sample.id, true);
      await pumpAtScale(
        tester,
        screen: const MemoryMutesScreen(),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('LockedFolderScreen (locked gate) survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seed();
      await pumpAtScale(
        tester,
        screen: const LockedFolderScreen(),
        storage: seeded.storage,
        scaler: curve.value,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('LockedFolderScreen (unlocked list) survives 320dp at 2x (${curve.key})', (tester) async {
      final seeded = await seed();
      final lockedSvc = LockedFolderService(
        storage: seeded.storage,
        lockedClock: fixedClock,
      );
      await lockedSvc.setupPassphrase('4321');
      await lockedSvc.lockAsset(seeded.sample, removeOpenBytes: false);
      lockedSvc.lock();

      await pumpAtScale(
        tester,
        screen: const LockedFolderScreen(),
        storage: seeded.storage,
        scaler: curve.value,
      );
      await tester.dragUntilVisible(
        find.byKey(const Key('locked_unlock_pin_field')),
        find.byKey(const Key('locked_gate_list_view')),
        const Offset(0, -150),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('locked_unlock_pin_field')),
        '4321',
      );
      await tester.dragUntilVisible(
        find.byKey(const Key('locked_unlock_submit_button')),
        find.byKey(const Key('locked_gate_list_view')),
        const Offset(0, -150),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('locked_unlock_submit_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('locked_unlocked_list_view')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
