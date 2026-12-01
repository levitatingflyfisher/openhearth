import 'package:flutter_test/flutter_test.dart';
import 'package:peckish/features/ai/on_device/model_spec.dart';

// The catalog is a TRUST boundary, and these are its laws (the Reckon
// lessons, kept as tests so they cannot regress):
//  * every artifact comes from the litert-community org;
//  * everything is ungated (no HuggingFace token required);
//  * no litert-lm URLs (MediaPipe loads ZIP .task bundles only);
//  * strictly non-Chinese open defaults (Google Gemma 4 E2B / E4B);
//  * the lighter option leads as the default.
void main() {
  test('every model comes from the trusted org, ungated and non-Chinese', () {
    expect(PeckishModelSpec.availableModels, isNotEmpty);
    for (final spec in PeckishModelSpec.availableModels) {
      expect(spec.downloadUrl,
          startsWith('https://huggingface.co/litert-community/'));
      expect(spec.downloadUrl.toLowerCase(), isNot(contains('litert-lm')),
          reason: 'TFL3 flatbuffers cannot be loaded by this MediaPipe');
      expect(spec.downloadUrl.toLowerCase(), isNot(contains('qwen')));
      expect(spec.id.toLowerCase(), isNot(contains('qwen')));
      expect(spec.requiresToken, isFalse);
      expect(spec.sizeBytes, greaterThan(100 * 1024 * 1024));
    }
  });

  test('the default is Gemma 4 E2B, right-sized for a meal parser', () {
    final d = PeckishModelSpec.byId(null);
    expect(d.id, 'gemma-4-e2b-it');
    expect(d.sizeBytes, lessThan(2000 * 1024 * 1024));
    expect(PeckishModelSpec.availableModels.first, d,
        reason: 'the list leads with the default');
  });

  test('an unknown id falls back to the default, never crashes', () {
    expect(PeckishModelSpec.byId('gpt-99').id, 'gemma-4-e2b-it');
  });

  test('model types are strings the builder maps by name', () {
    for (final spec in PeckishModelSpec.availableModels) {
      expect(spec.modelType, 'gemmaIt',
          reason: 'the catalog uses non-Chinese Gemma 4 LiteRT bundles');
    }
  });
}
