import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oh_fleet_conformance/oh_fleet_conformance.dart';

void main() {
  // Ghost-tier manifest guard: Folio must never request INTERNET or any network permission.
  group('Ghost-tier AndroidManifest guard', () {
    test('declares ZERO INTERNET permission and excludes secure storage from cloud backup', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml');
      expect(manifest.existsSync(), isTrue);
      final xml = manifest.readAsStringSync();

      expect(xml, isNot(contains('android.permission.INTERNET')));
      expect(xml, isNot(contains('android.permission.ACCESS_NETWORK_STATE')));
      expect(xml, isNot(contains('<uses-permission')));
      expect(xml, contains('android:label="Folio"'));
      expect(xml, contains('android:dataExtractionRules="@xml/data_extraction_rules"'));
      expect(xml, contains('android:fullBackupContent="@xml/backup_rules"'));
    });

    test('sets applicationId to com.openhearth.folio in build.gradle.kts', () {
      final gradle = File('android/app/build.gradle.kts');
      expect(gradle.existsSync(), isTrue);
      final text = gradle.readAsStringSync();
      expect(text, contains('namespace = "com.openhearth.folio"'));
      expect(text, contains('applicationId = "com.openhearth.folio"'));
    });
  });

  // OpenHearth fleet conformance checks (style, backup, budgets, permissions,
  // icon buttons, raw errors, strict top-bar labels, snackbar persist, crypto pins).
  runFleetConformance(
    const FleetAppConfig(
      appId: 'folio',
      styleTier: StyleTier.full,
      androidPermissions: {},
      checks: {
        FleetCheck.c1Style,
        FleetCheck.c2Backup,
        FleetCheck.c3Budgets,
        FleetCheck.c4Permissions,
        FleetCheck.c8IconButtons,
        FleetCheck.c10RawErrors,
        FleetCheck.c11StrictBarLabels,
        FleetCheck.c14SnackBarPersist,
        FleetCheck.c15CryptoPins,
      },
    ),
  );
}
