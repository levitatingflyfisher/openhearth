import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';

class _MockStorage extends Mock implements FlutterSecureStorage {}

void main() {
  group('FlutterSecureKeyStore appId scoping', () {
    test('namespaces all storage keys when appId is provided', () async {
      final storage = _MockStorage();
      final written = <String, String>{};
      when(() => storage.write(key: any(named: 'key'), value: any(named: 'value')))
          .thenAnswer((inv) async {
        written[inv.namedArguments[#key] as String] =
            inv.namedArguments[#value] as String;
      });
      when(() => storage.read(key: any(named: 'key'))).thenAnswer(
        (inv) async => written[inv.namedArguments[#key] as String],
      );
      when(() => storage.delete(key: any(named: 'key'))).thenAnswer((inv) async {
        written.remove(inv.namedArguments[#key] as String);
      });

      final folio = FlutterSecureKeyStore(storage, 'folio');
      final lucida = FlutterSecureKeyStore(storage, 'lucida');

      await folio.writeMnemonic('folio phrase');
      await lucida.writeMnemonic('lucida phrase');
      await folio.writeSeedAcknowledged();
      await folio.writeDeviceId('dev-folio');

      expect(written.containsKey('oh_folio_mnemonic_v1'), isTrue);
      expect(written.containsKey('oh_lucida_mnemonic_v1'), isTrue);
      expect(written.containsKey('oh_mnemonic_v1'), isFalse);

      expect(await folio.readMnemonic(), 'folio phrase');
      expect(await lucida.readMnemonic(), 'lucida phrase');
      expect(await folio.readSeedAcknowledged(), isTrue);
      expect(await lucida.readSeedAcknowledged(), isFalse);

      await folio.clearAuth();
      expect(await folio.readMnemonic(), isNull);
      expect(await folio.readDeviceId(), 'dev-folio');
      expect(await lucida.readMnemonic(), 'lucida phrase');
    });

    test('rejects invalid appId characters', () {
      expect(
        () => FlutterSecureKeyStore(_MockStorage(), 'bad/id'),
        throwsArgumentError,
      );
    });
  });
}
