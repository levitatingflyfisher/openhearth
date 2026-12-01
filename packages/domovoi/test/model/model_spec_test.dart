// Direct src import: the barrel exports the STOVE area, which is built by
// another owner and may not exist while CORE is under test.
import 'package:domovoi/src/model/model_spec.dart';
import 'package:test/test.dart';

void main() {
  group('ModelSpec', () {
    test('is const-constructible and carries every field', () {
      const spec = ModelSpec(
        id: 'gemma-4-e2b-it',
        displayName: 'Gemma 4 E2B',
        fileName: 'gemma4-e2b-it-int4.task',
        downloadUrl:
            'https://huggingface.co/litert-community/Gemma4-E2B-it/'
            'resolve/main/'
            'gemma4-e2b-it-int4.task',
        sizeBytes: 1550000000,
        modelType: 'gemmaIt',
        description: 'Small and quick.',
      );

      expect(spec.id, 'gemma-4-e2b-it');
      expect(spec.displayName, 'Gemma 4 E2B');
      expect(spec.fileName, 'gemma4-e2b-it-int4.task');
      expect(spec.downloadUrl, contains('huggingface.co/litert-community/'));
      expect(spec.sizeBytes, 1550000000);
      expect(spec.modelType, 'gemmaIt');
      expect(spec.description, 'Small and quick.');
    });

    test('requiresToken defaults to false (ungated is the default posture)',
        () {
      const spec = ModelSpec(
        id: 'x',
        displayName: 'X',
        fileName: 'x.task',
        downloadUrl: 'https://huggingface.co/litert-community/X/x.task',
        sizeBytes: 1,
        modelType: 'gemmaIt',
        description: 'd',
      );
      expect(spec.requiresToken, isFalse);
    });

    test('requiresToken can be set explicitly', () {
      const spec = ModelSpec(
        id: 'x',
        displayName: 'X',
        fileName: 'x.task',
        downloadUrl: 'https://huggingface.co/litert-community/X/x.task',
        sizeBytes: 1,
        modelType: 'gemmaIt',
        description: 'd',
        requiresToken: true,
      );
      expect(spec.requiresToken, isTrue);
    });
  });
}
