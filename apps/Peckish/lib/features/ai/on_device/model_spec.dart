/// The on-device model catalog: pure Dart, no flutter_gemma import (the
/// Reckon rule: the spec layer must compile everywhere, including web).
///
/// Trust laws, enforced by test/features/ai/on_device/model_spec_test.dart:
/// litert-community only, ungated only, ZIP `.task` bundles only (this
/// MediaPipe build cannot load raw "TFL3" flatbuffers), strictly non-Chinese
/// open defaults (Google Gemma 4 E2B / E4B), and the default is the lighter
/// option for meal parsing.
class PeckishModelSpec {
  const PeckishModelSpec({
    required this.id,
    required this.displayName,
    required this.fileName,
    required this.downloadUrl,
    required this.sizeBytes,
    required this.modelType,
    required this.description,
    this.requiresToken = false,
  });

  final String id;
  final String displayName;
  final String fileName;
  final String downloadUrl;

  /// Approximate: progress bars only. NEVER used to judge whether a file
  /// on disk is complete (the Reckon scar: size-guessing deleted real
  /// models); completion is the atomic .part -> final rename.
  final int sizeBytes;

  /// Mapped onto the plugin's ModelType by name in the io builder.
  final String modelType;
  final String description;
  final bool requiresToken;

  static const gemma4E2b = PeckishModelSpec(
    id: 'gemma-4-e2b-it',
    displayName: 'Gemma 4 E2B',
    fileName: 'gemma4-e2b-it-int4.task',
    downloadUrl:
        'https://huggingface.co/litert-community/Gemma4-E2B-it/'
        'resolve/main/'
        'gemma4-e2b-it-int4.task',
    sizeBytes: 1550000000, // ~1.5 GB
    modelType: 'gemmaIt',
    description: 'Small and quick: right-sized for parsing what you ate. '
        '~1.5 GB, Apache-2.0, runs fully offline.',
  );

  static const gemma4E4b = PeckishModelSpec(
    id: 'gemma-4-e4b-it',
    displayName: 'Gemma 4 E4B',
    fileName: 'gemma4-e4b-it-int4.task',
    downloadUrl:
        'https://huggingface.co/litert-community/Gemma4-E4B-it/'
        'resolve/main/'
        'gemma4-e4b-it-int4.task',
    sizeBytes: 2800000000, // ~2.8 GB
    modelType: 'gemmaIt',
    description: 'Steadier on rambling descriptions and complex recipes. '
        '~2.8 GB, Apache-2.0, runs fully offline on phones with room to spare.',
  );

  /// Default first: the order the UI shows.
  static const availableModels = [gemma4E2b, gemma4E4b];

  /// Null and unknown ids both land on the default: a deleted or renamed
  /// model must degrade to something real, never crash a settings screen.
  static PeckishModelSpec byId(String? id) => availableModels
      .firstWhere((m) => m.id == id, orElse: () => availableModels.first);
}
