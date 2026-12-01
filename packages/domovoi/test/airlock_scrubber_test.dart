import 'package:domovoi/domovoi.dart';
import 'package:test/test.dart';

const _familyDict = [
  'Elena Vance',
  'Elena',
  'Marcus Vance',
  'Marcus',
  'Toby Vance',
  'Toby',
  'Grandma Clara',
  'Clara',
];

const _storeDict = [
  'Cornerstone Market #402',
  'Valley Pediatrics Clinic',
];

void main() {
  late FamilyDataAirlock airlock;

  setUp(() {
    airlock = FamilyDataAirlock(
      familyNames: _familyDict,
      storeAliases: _storeDict,
    );
  });

  ScrubResult assertZeroLeaks(
    String text,
    List<String> forbidden, {
    ClearanceZone zone = ClearanceZone.standard,
    Map<String, String>? exif,
  }) {
    final res = airlock.scrub(
      text,
      zone: zone,
      exif: exif,
      providerLabel: 'Gemini Flash',
    );
    for (final secret in forbidden) {
      expect(
        res.scrubbedText.toLowerCase(),
        isNot(contains(secret.toLowerCase())),
        reason: "PII leak: '$secret' survived in:\n${res.scrubbedText}",
      );
      for (final entry in res.scrubbedExif.entries) {
        expect(
          '${entry.key}:${entry.value}'.toLowerCase(),
          isNot(contains(secret.toLowerCase())),
          reason:
              "EXIF PII leak: '$secret' survived in EXIF ${res.scrubbedExif}",
        );
      }
    }
    return res;
  }

  group('Receipts (Tally)', () {
    test('01 grocery receipt full PAN and store alias', () {
      const txt =
          'Cornerstone Market #402\nMilk \$4.29\nEggs \$5.50\nVISA 4532 0151 1283 0366\nTotal \$9.79';
      final res = assertZeroLeaks(
        txt,
        ['4532 0151 1283 0366', '0366', 'Cornerstone Market #402'],
        zone: ClearanceZone.receipts,
      );
      expect(res.scrubbedText, contains('\$4.29'));
      expect(res.scrubbedText, contains('[STORE_1]'));
      expect(res.scrubbedText, contains('[CARD_1]'));
    });

    test('02 receipt masked last-4 and street address', () {
      const txt =
          'Receipt from 742 Evergreen Terrace, Springfield, IL 62704\nCard ending in 8821\nBananas \$2.10';
      final res = assertZeroLeaks(
        txt,
        ['742 Evergreen Terrace', '8821', '62704'],
        zone: ClearanceZone.receipts,
      );
      expect(res.scrubbedText, contains('Bananas \$2.10'));
    });

    test('03 receipt starred card and phone number', () {
      const txt =
          'Call support 555-867-5309\nPaid **** **** **** 1234\nApples \$3.40';
      assertZeroLeaks(
        txt,
        ['555-867-5309', '1234'],
        zone: ClearanceZone.receipts,
      );
    });

    test('04 receipt Amex 15-digit Luhn card', () {
      const txt = 'AMEX 3782-822463-10005 Auth 9912\nCoffee beans \$14.00';
      assertZeroLeaks(
        txt,
        ['3782-822463-10005', '10005'],
        zone: ClearanceZone.receipts,
      );
    });

    test('05 receipt keeps non-card 13-digit UPC barcode', () {
      const txt = 'UPC 0012345678902 Organic Oats \$6.99';
      final res = airlock.scrub(txt, zone: ClearanceZone.receipts);
      expect(res.scrubbedText, contains('0012345678902'));
      expect(res.hits, isEmpty);
    });
  });

  group('Medical and Pediatric Records', () {
    test('06 medical bill SSN, DOB, and MRN', () {
      const txt =
          'Patient: Toby Vance\nDOB: 04/12/2021\nSSN: 123-45-6789\nMRN: HOSP-992831\nClinic: Valley Pediatrics Clinic\nCopay \$35.00';
      final res = assertZeroLeaks(
        txt,
        [
          'Toby Vance',
          'Toby',
          '04/12/2021',
          '123-45-6789',
          'HOSP-992831',
          'Valley Pediatrics Clinic',
        ],
      );
      expect(res.scrubbedText, contains('Copay \$35.00'));
    });

    test('07 medical unformatted labeled SSN and policy number', () {
      const txt =
          'Insurance form: Social Security Number: 234567890 Policy #: POL-7741209';
      assertZeroLeaks(txt, ['234567890', 'POL-7741209']);
    });

    test('08 medical prescription Rx and pharmacy phone', () {
      const txt =
          'Rx #RX8849201 for Elena Vance. Pharmacy phone (801) 555-0192. Take 5ml twice daily.';
      final res = assertZeroLeaks(
        txt,
        ['RX8849201', 'Elena Vance', '(801) 555-0192'],
      );
      expect(res.scrubbedText, contains('Take 5ml twice daily'));
    });

    test('09 medical birth date with month name', () {
      const txt =
          'Pediatric growth chart for Toby. Born March 14, 2022. Weight 31 lbs.';
      final res = assertZeroLeaks(txt, ['Toby', 'March 14, 2022']);
      expect(res.scrubbedText, contains('Weight 31 lbs'));
    });

    test('10 medical email and member ID', () {
      const txt =
          'Send lab summary to elena.vance+health@example.org Member ID: MBR9920112';
      assertZeroLeaks(
        txt,
        ['elena.vance+health@example.org', 'MBR9920112'],
      );
    });
  });

  group('Family Journals, Lullaby, and Peckish Notes', () {
    test('11 family journal multiple names and safe local rehydration', () {
      const txt =
          'Elena took Toby to the park while Marcus cooked dinner for Grandma Clara.';
      final res = assertZeroLeaks(
        txt,
        ['Elena', 'Toby', 'Marcus', 'Grandma Clara', 'Clara'],
      );
      const cloudReply =
          'Great routine! [PERSON_1] and [PERSON_2] got fresh air while [PERSON_3] prepared dinner for [PERSON_4].';
      final restored = airlock.rehydrate(cloudReply, res.rehydrationMap);
      expect(restored, contains('Elena'));
      expect(restored, contains('Toby'));
      expect(restored, contains('Marcus'));
      expect(restored, contains('Grandma Clara'));
    });

    test('12 journal home address with apartment and zip', () {
      const txt =
          'Babysitter directions: 1480 N Oak Ridge Blvd Apt 4B, Provo, UT 84604. Ring twice.';
      final res = assertZeroLeaks(
        txt,
        ['1480 N Oak Ridge Blvd', 'Apt 4B', '84604'],
      );
      expect(res.scrubbedText, contains('Ring twice'));
    });

    test('13 bank routing, checking, and IBAN', () {
      const txt =
          'Wire setup: Routing #021000021 Checking: 987654321012 EU IBAN DE89370400440532013000';
      assertZeroLeaks(
        txt,
        ['021000021', '987654321012', 'DE89370400440532013000'],
      );
    });

    test('14 international phone and email', () {
      const txt =
          'Uncle visited from London, reach him at +44 20 7946 0958 or uncle.bob@family-mail.co.uk';
      assertZeroLeaks(
        txt,
        ['+44 20 7946 0958', 'uncle.bob@family-mail.co.uk'],
      );
    });

    test('15 zero-width obfuscated SSN and family name', () {
      const txt = 'Tax note for E\u200blena: 345\u200b-67-\u200b8901';
      assertZeroLeaks(txt, ['345-67-8901', 'Elena', 'E\u200blena']);
    });
  });

  group('Photo Metadata, EXIF, and GPS', () {
    test('16 EXIF GPS and serial numbers stripped while camera model kept', () {
      const exif = {
        'Make': 'Google',
        'Model': 'Pixel 9',
        'GPSLatitude': '40.233845',
        'GPSLongitude': '-111.658531',
        'BodySerialNumber': 'SN-448192044',
        'CameraOwnerName': 'Marcus Vance',
        'DateTimeOriginal': '2026:07:04 19:22:10',
      };
      final res = assertZeroLeaks(
        'Sunset picnic photo with Marcus',
        ['40.233845', '-111.658531', 'SN-448192044', 'Marcus'],
        exif: exif,
      );
      expect(res.scrubbedExif['Make'], 'Google');
      expect(res.scrubbedExif['Model'], 'Pixel 9');
      expect(res.scrubbedExif, isNot(contains('GPSLatitude')));
      expect(res.scrubbedExif, isNot(contains('BodySerialNumber')));
    });

    test('17 inline decimal GPS coords in caption', () {
      const txt =
          'Hidden swimming hole GPS: 40.296898, -111.694647 super clear water';
      final res = assertZeroLeaks(txt, ['40.296898', '-111.694647']);
      expect(res.scrubbedText, contains('super clear water'));
    });

    test('18 inline DMS GPS coords', () {
      const txt =
          'Cabin trailhead at 40°14\'02.4"N 111°39\'30.7"W near pine ridge';
      final res = assertZeroLeaks(
        txt,
        ['40°14\'02.4"N', '111°39\'30.7"W'],
      );
      expect(res.scrubbedText, contains('near pine ridge'));
    });

    test('19 EXIF UserComment smuggling GPS', () {
      const exif = {
        'UserComment': 'Taken at 37.774929, -122.419416',
        'Orientation': '1',
      };
      final res = assertZeroLeaks(
        'Bridge photo',
        ['37.774929', '-122.419416'],
        exif: exif,
      );
      expect(res.scrubbedExif['UserComment'], '[GPS_STRIPPED]');
      expect(res.scrubbedExif['Orientation'], '1');
    });

    test('20 case-insensitive name and possessive with address', () {
      const txt =
          "TOBY's backpack was left at elena's desk near 221B Baker St.";
      assertZeroLeaks(txt, ['TOBY', 'elena', '221B Baker St']);
    });
  });

  group('Hard-Wired Never-Leave Zones (clearanceZone >= 100)', () {
    test('21 Lucida Locked Folder throws NeverLeaveZoneException', () {
      expect(
        () => airlock.scrub(
          'Private photo caption',
          zone: ClearanceZone.lucidaLockedFolder,
        ),
        throwsA(isA<NeverLeaveZoneException>()),
      );
    });

    test('22 Folio Encrypted Vault throws NeverLeaveZoneException', () {
      expect(
        () => airlock.scrub(
          'Passport scan PDF text',
          zone: ClearanceZone.folioEncryptedVault,
        ),
        throwsA(isA<NeverLeaveZoneException>()),
      );
    });

    test('23 Bulwark Secrets throws NeverLeaveZoneException', () {
      expect(
        () => airlock.scrub(
          '24-word recovery seed phrase',
          zone: ClearanceZone.bulwarkSecrets,
        ),
        throwsA(isA<NeverLeaveZoneException>()),
      );
    });

    test('24 raw Binder clearanceZone >= 100 fails closed unconditionally', () {
      for (final code in [100, 101, 102, 150, 999]) {
        expect(
          () => FamilyDataAirlock.assertRoutableCode(code),
          throwsA(
            isA<NeverLeaveZoneException>()
                .having((e) => e.wireCode, 'wireCode', code),
          ),
        );
      }
      expect(() => FamilyDataAirlock.assertRoutableCode(0), returnsNormally);
      expect(() => FamilyDataAirlock.assertRoutableCode(3), returnsNormally);
    });
  });

  group('Rehydration Policy, Share-Sheet Bridge, and Latency Roofline', () {
    test('25 rehydrate restores PERSON and STORE while keeping CARD, SSN, MED_ID masked', () {
      const txt =
          'Elena paid with 4532 0151 1283 0366, SSN 123-45-6789, MRN: HOSP-992831 at Cornerstone Market #402';
      final res = assertZeroLeaks(
        txt,
        ['Elena', '4532', '123-45-6789', 'HOSP-992831', 'Cornerstone Market #402'],
      );
      const cloudReply =
          '[PERSON_1] shopped at [STORE_1]. Ref [CARD_1] / [SSN_1] / [MED_ID_1].';
      final restored = airlock.rehydrate(cloudReply, res.rehydrationMap);
      expect(restored, contains('Elena'));
      expect(restored, contains('Cornerstone Market #402'));
      expect(restored, contains('[CARD_1]'));
      expect(restored, contains('[SSN_1]'));
      expect(restored, contains('[MED_ID_1]'));
      expect(restored, isNot(contains('4532')));
      expect(restored, isNot(contains('123-45-6789')));
      expect(restored, isNot(contains('HOSP-992831')));
    });

    test('26 Share-Sheet Bridge packet strips PII and parses structured return', () {
      const sample =
          'Cornerstone Market #402\n1480 N Oak Ridge Blvd, Provo, UT 84604\n'
          'Cashier: Marcus | Phone 801-555-0144 | VISA **** **** **** 4421\n'
          'Whole Milk \$4.29\nSourdough Loaf \$5.49\nTotal \$9.78';
      final scrub = airlock.scrub(
        sample,
        zone: ClearanceZone.receipts,
        providerLabel: 'Claude App',
      );
      final packet = buildShareSheetPacket(
        appName: 'Tally',
        taskInstruction: 'Categorize line items into groceries/household JSON.',
        scrubResult: scrub,
      );
      expect(packet, contains('---OH-JSON---'));
      expect(packet, isNot(contains('4421')));
      expect(packet, isNot(contains('Marcus')));
      expect(packet, isNot(contains('801-555-0144')));

      const pastedReply = '''
Sure! Here is the structured categorization:
---OH-JSON---
{"store":"[STORE_1]","cashier":"[PERSON_1]","card":"[CARD_1]","total":9.78}
---END-OH-JSON---
''';
      final restored = airlock.extractAndRehydrateShareReply(
        pastedReply,
        scrub.rehydrationMap,
      );
      expect(restored, isNotNull);
      expect(restored, contains('Cornerstone Market #402'));
      expect(restored, contains('Marcus'));
      expect(restored, contains('[CARD_1]'));
      expect(restored, isNot(contains('4421')));
    });

    test('27 sub-millisecond deterministic latency roofline (< 1.0 ms mean)', () {
      const sample =
          'Cornerstone Market #402\n1480 N Oak Ridge Blvd, Provo, UT 84604\n'
          'Cashier: Marcus | Phone 801-555-0144 | VISA **** **** **** 4421\n'
          'Whole Milk \$4.29\nSourdough Loaf \$5.49\nTotal \$9.78';
      // Warm up JIT once before measuring 50 runs.
      airlock.scrub(sample, zone: ClearanceZone.receipts);
      final timings = <double>[];
      for (var i = 0; i < 50; i++) {
        final res = airlock.scrub(
          sample,
          zone: ClearanceZone.receipts,
          providerLabel: 'Claude App',
        );
        timings.add(res.elapsedMs);
      }
      final meanMs = timings.reduce((a, b) => a + b) / timings.length;
      expect(
        meanMs,
        lessThan(1.0),
        reason: 'Mean latency ${meanMs.toStringAsFixed(3)} ms exceeded 1.0 ms',
      );
    });

    test('28 repeated token deduplication reuses same placeholder deterministically', () {
      const txt = 'Elena called Elena about Elena at Cornerstone Market #402.';
      final res = airlock.scrub(txt);
      expect(
        RegExp(r'\[PERSON_1\]').allMatches(res.scrubbedText).length,
        equals(3),
      );
      expect(res.scrubbedText, isNot(contains('[PERSON_2]')));
      expect(res.scrubbedText, contains('[STORE_1]'));
    });
  });
}
