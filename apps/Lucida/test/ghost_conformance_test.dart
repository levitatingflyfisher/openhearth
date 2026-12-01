import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oh_fleet_conformance/oh_fleet_conformance.dart';

void main() {
  group('Ghost-tier AndroidManifest & decoupled architecture guards', () {
    test('declares ZERO INTERNET permission, only read-only local photo access, and excludes secure storage from cloud backup', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml');
      expect(manifest.existsSync(), isTrue);
      final xml = manifest.readAsStringSync();

      expect(xml, isNot(contains('android.permission.INTERNET')));
      expect(xml, isNot(contains('android.permission.ACCESS_NETWORK_STATE')));
      expect(xml, isNot(contains('android.permission.ACCESS_WIFI_STATE')));
      expect(xml, isNot(contains('android.permission.CHANGE_NETWORK_STATE')));
      expect(xml, contains('android.permission.READ_MEDIA_IMAGES'));
      expect(xml, contains('android.permission.READ_MEDIA_VIDEO'));
      expect(xml, contains('android.permission.READ_EXTERNAL_STORAGE'));
      expect(xml, contains('android:label="Lucida"'));
      expect(
        xml,
        contains('android:dataExtractionRules="@xml/data_extraction_rules"'),
      );
      expect(
        xml,
        contains('android:fullBackupContent="@xml/backup_rules"'),
      );
    });

    test('sets applicationId to com.openhearth.lucida in build.gradle.kts', () {
      final gradle = File('android/app/build.gradle.kts');
      expect(gradle.existsSync(), isTrue);
      final text = gradle.readAsStringSync();
      expect(text, contains('namespace = "com.openhearth.lucida"'));
      expect(text, contains('applicationId = "com.openhearth.lucida"'));
    });

    test('pubspec has zero Dart coupling to PunctumTemporis', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, isNot(contains('../PunctumTemporis')));
      expect(pubspec, isNot(contains('punctum_temporis:')));
      expect(
        Directory('lib')
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))
            .any((f) => f.readAsStringSync().contains('package:punctum')),
        isFalse,
      );
    });
  });

  // OpenHearth fleet conformance checks (style, backup, budgets, permissions,
  // icon buttons, raw errors, strict top-bar labels, snackbar persist, crypto pins).
  runFleetConformance(
    const FleetAppConfig(
      appId: 'lucida',
      styleTier: StyleTier.full,
      androidPermissions: {
        'android.permission.READ_MEDIA_IMAGES',
        'android.permission.READ_MEDIA_VIDEO',
        'android.permission.READ_EXTERNAL_STORAGE',
      },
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
