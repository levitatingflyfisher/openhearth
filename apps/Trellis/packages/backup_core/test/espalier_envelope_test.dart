import 'dart:convert';
import 'dart:typed_data';

import 'package:backup_core/backup_core.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';
import 'package:test/test.dart';

/// Standard BIP39 test vectors — real phrases, real derivation, no mocks.
const phrase =
    'abandon abandon abandon abandon abandon abandon abandon abandon '
    'abandon abandon abandon about';
const otherPhrase =
    'legal winner thank year wave sausage worth useful legal winner '
    'thank yellow';

RowTables sampleTables() => {
      'profiles': [
        {'id': 'p1', 'name': 'Reader'},
      ],
      'works': [
        {'id': 'p1::walden.epub::4242', 'profileId': 'p1', 'kind': 'book'},
      ],
      'cards': [
        {
          'courseId': 'course-1',
          'itemId': 'item-1',
          'ease': 2.5,
          'intervalDays': 6,
          'dueEpochDay': 20670,
          'reps': 2,
          'lapses': 0,
        },
      ],
    };

void main() {
  group('constants', () {
    test('appDomain is canonical trellis and v2 AAD derives from it', () {
      expect(espalierAppDomain, 'trellis');
      expect(trellisBackupV2AadContext, 'trellis-backup/v2');
      expect(legacyEspalierAppDomain, 'espalier');
      expect(legacyEspalierAadContext, 'espalier-backup/v1');
    });
  });

  group('RowPayload', () {
    test('encode -> decode round-trips every canonical v2 table', () {
      final created = DateTime.utc(2026, 8, 6, 12);
      final bytes = RowPayload.encode(sampleTables(), createdAt: created);
      final decoded = RowPayload.decode(bytes);

      expect(decoded.schemaVersion, RowPayload.schemaVersion);
      expect(decoded.createdAt, created);
      // Every canonical v2 table is present; omitted ones decode as empty.
      expect(decoded.tables.keys.toSet(), trellisBackupTables.toSet());
      expect(decoded.tables['profiles'], [
        {'id': 'p1', 'name': 'Reader'},
      ]);
      expect(decoded.tables['cards']!.single['ease'], 2.5);
      expect(decoded.tables['revlog'], isEmpty);
      expect(decoded.tables['playerPositions'], isEmpty);
      expect(decoded.tables['knowledgeCaptures'], isEmpty);
      expect(decoded.tables['listeningBuckets'], isEmpty);
      expect(decoded.tables['householdPin'], isEmpty);
    });

    test('decode accepts legacy v1 espalier envelope read-only', () {
      final legacy = utf8.encode(jsonEncode({
        'app': legacyEspalierAppDomain,
        'schemaVersion': 1,
        'createdAt': '2026-01-01T00:00:00.000Z',
        'payload': {
          'profiles': [
            {'id': 1, 'name': 'Legacy'}
          ],
        },
      }));
      final decoded = RowPayload.decode(Uint8List.fromList(legacy));
      expect(decoded.schemaVersion, 1);
      expect(decoded.tables['profiles']!.single['name'], 'Legacy');
      expect(decoded.tables['knowledgeCaptures'], isEmpty);
    });

    test('encoded JSON is the fleet envelope shape stamped with the app id',
        () {
      final bytes =
          RowPayload.encode(sampleTables(), createdAt: DateTime.utc(2026));
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      expect(json['app'], espalierAppDomain);
      expect(json['schemaVersion'], RowPayload.schemaVersion);
      expect(json['createdAt'], '2026-01-01T00:00:00.000Z');
      expect(json['payload'], isA<Map<String, dynamic>>());
    });

    test('consents NEVER travel: encode refuses a consents table', () {
      final tables = sampleTables()
        ..['consents'] = [
          {'key': 'proxy', 'grantedAt': 1}
        ];
      expect(
        () => RowPayload.encode(tables, createdAt: DateTime.utc(2026)),
        throwsArgumentError,
      );
    });

    test('consents NEVER travel: the encoded bytes contain no consents key',
        () {
      final bytes =
          RowPayload.encode(sampleTables(), createdAt: DateTime.utc(2026));
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final payload = json['payload'] as Map<String, dynamic>;
      expect(payload.containsKey('consents'), isFalse);
    });

    test('consents NEVER travel: decode fails closed on a consents table',
        () {
      // A hand-crafted envelope smuggling consents in — decode must refuse,
      // not quietly drop, so a tampered/foreign file never half-imports.
      final crafted = utf8.encode(jsonEncode({
        'app': espalierAppDomain,
        'schemaVersion': RowPayload.schemaVersion,
        'createdAt': '2026-01-01T00:00:00.000Z',
        'payload': {
          'profiles': <Object?>[],
          'consents': [
            {'key': 'proxy'}
          ],
        },
      }));
      expect(
        () => RowPayload.decode(Uint8List.fromList(crafted)),
        throwsFormatException,
      );
    });

    test('encode refuses unknown tables (no silent schema drift)', () {
      final tables = sampleTables()..['mystery'] = [];
      expect(
        () => RowPayload.encode(tables, createdAt: DateTime.utc(2026)),
        throwsArgumentError,
      );
    });

    test('decode rejects a payload for another app or donor v1 trellis', () {
      final crafted = utf8.encode(jsonEncode({
        'app': 'trellis',
        'schemaVersion': 1,
        'payload': {'profiles': <Object?>[]},
      }));
      expect(
        () => RowPayload.decode(Uint8List.fromList(crafted)),
        throwsFormatException,
      );
      final other = utf8.encode(jsonEncode({
        'app': 'other-app',
        'schemaVersion': 2,
        'payload': {'profiles': <Object?>[]},
      }));
      expect(
        () => RowPayload.decode(Uint8List.fromList(other)),
        throwsFormatException,
      );
    });

    test('decode rejects a future schemaVersion', () {
      final crafted = utf8.encode(jsonEncode({
        'app': espalierAppDomain,
        'schemaVersion': RowPayload.schemaVersion + 1,
        'payload': {'profiles': <Object?>[]},
      }));
      expect(
        () => RowPayload.decode(Uint8List.fromList(crafted)),
        throwsFormatException,
      );
    });

    test('decode rejects non-JSON bytes', () {
      expect(
        () => RowPayload.decode(Uint8List.fromList([0, 1, 2, 3])),
        throwsFormatException,
      );
    });
  });

  group('EspalierBackup (real sanctuary crypto)', () {
    test('encrypt -> decrypt round-trips to byte-identical payload',
        () async {
      final payload =
          RowPayload.encode(sampleTables(), createdAt: DateTime.utc(2026));
      final blob = await EspalierBackup.encrypt(payload, phrase: phrase);

      // It really is an OHBK blob, and really is ciphertext.
      expect(blob.sublist(0, 4), [0x4F, 0x48, 0x42, 0x4B]); // "OHBK"
      expect(blob.length, greaterThan(payload.length));

      final roundTripped = await EspalierBackup.decrypt(blob, phrase: phrase);
      expect(roundTripped, orderedEquals(payload));
    });

    test('wrong phrase fails closed', () async {
      final payload =
          RowPayload.encode(sampleTables(), createdAt: DateTime.utc(2026));
      final blob = await EspalierBackup.encrypt(payload, phrase: phrase);
      expect(
        () => EspalierBackup.decrypt(blob, phrase: otherPhrase),
        throwsA(isA<CryptoException>()),
      );
    });

    test('a tampered ciphertext byte fails closed', () async {
      final payload =
          RowPayload.encode(sampleTables(), createdAt: DateTime.utc(2026));
      final blob = await EspalierBackup.encrypt(payload, phrase: phrase);
      final tampered = Uint8List.fromList(blob);
      tampered[tampered.length - 1] ^= 0x01;
      expect(
        () => EspalierBackup.decrypt(tampered, phrase: phrase),
        throwsA(isA<CryptoException>()),
      );
    });

    test('a blob bound to a different AAD context fails closed even under '
        'the correct key', () async {
      // Same phrase, same appDomain-derived key — only the AAD context
      // differs. AEAD must reject the substitution.
      final seed = await OpenHearthMnemonic.deriveSeed(phrase);
      final keys =
          await KeyDerivation.fromSeed(seed, appDomain: espalierAppDomain);
      final foreign = await GhostBackup.export(
        RowPayload.encode(sampleTables(), createdAt: DateTime.utc(2026)),
        keys.masterEncryptionKey,
        EnvelopeCipher(),
        context: 'espalier-sync/v1',
      );
      expect(
        () => EspalierBackup.decrypt(foreign, phrase: phrase),
        throwsA(isA<CryptoException>()),
      );
    });

    test('decrypts legacy v1 espalier blob via read-only fallback', () async {
      final seed = await OpenHearthMnemonic.deriveSeed(phrase);
      final legacyKeys = await KeyDerivation.fromSeed(
        seed,
        appDomain: legacyEspalierAppDomain,
      );
      final legacyPayload = Uint8List.fromList(utf8.encode(jsonEncode({
        'app': legacyEspalierAppDomain,
        'schemaVersion': 1,
        'createdAt': '2026-01-01T00:00:00.000Z',
        'payload': {'profiles': <Object?>[]},
      })));
      final legacyBlob = await GhostBackup.export(
        legacyPayload,
        legacyKeys.masterEncryptionKey,
        EnvelopeCipher(),
        context: legacyEspalierAadContext,
      );
      final roundTripped =
          await TrellisBackup.decrypt(legacyBlob, phrase: phrase);
      expect(roundTripped, orderedEquals(legacyPayload));
    });

    test('a donor-app blob (trellis domain + context) fails closed under '
        'our decrypt', () async {
      final seed = await OpenHearthMnemonic.deriveSeed(phrase);
      final donorKeys =
          await KeyDerivation.fromSeed(seed, appDomain: trellisAppDomain);
      final donorBlob = await GhostBackup.export(
        Uint8List.fromList(utf8.encode('{"app":"trellis"}')),
        donorKeys.masterEncryptionKey,
        EnvelopeCipher(),
        context: trellisAadContext,
      );
      expect(
        () => EspalierBackup.decrypt(donorBlob, phrase: phrase),
        throwsA(isA<CryptoException>()),
      );
    });
  });

  group('the phrase this app issues (fleet generator, not a second copy)', () {
    test('newPhrase mints a valid 12-word phrase that locks and opens',
        () async {
      final minted = EspalierBackup.newPhrase();
      expect(minted.split(' '), hasLength(12));
      expect(EspalierBackup.isValidPhrase(minted), isTrue);
      expect(EspalierBackup.newPhrase(), isNot(minted),
          reason: 'fresh entropy every time');
      final payload = Uint8List.fromList(utf8.encode('hello'));
      final blob = await EspalierBackup.encrypt(payload, phrase: minted);
      expect(await EspalierBackup.decrypt(blob, phrase: minted), payload);
    });

    test('isValidPhrase rejects a bad checksum or a non-word', () {
      expect(EspalierBackup.isValidPhrase(phrase), isTrue);
      expect(
          EspalierBackup.isValidPhrase(
              phrase.replaceFirst('about', 'abandon')),
          isFalse);
      expect(EspalierBackup.isValidPhrase('not a real phrase'), isFalse);
    });
  });
}
