import 'dart:typed_data';

/// Result returned by a local [RecipeCardOcrExtractor].
class RecipeCardOcrResult {
  const RecipeCardOcrResult({
    required this.text,
    required this.engineName,
    this.confidence,
    this.notice,
  });

  /// Extracted plain text ready for `RecipeCardParser.parse`.
  final String text;

  /// Human-readable engine label (for example `DocTR / Tesseract-5` or `Manual entry`).
  final String engineName;

  /// Optional mean line recognition confidence in [0.0, 1.0].
  final double? confidence;

  /// Optional plain-English status message when OCR could not run or was partial.
  final String? notice;

  bool get hasText => text.trim().isNotEmpty;
}

/// Pluggable local-only OCR extractor for paper and handwritten recipe cards.
///
/// Implementations must run strictly on-device with zero network calls.
abstract interface class RecipeCardOcrExtractor {
  String get engineName;

  /// Whether a local OCR model is loaded and ready to read images directly.
  bool get isAvailable;

  /// Extracts text from the local image at [imagePath].
  Future<RecipeCardOcrResult> extractText(String imagePath);
}

/// Default offline extractor used when no local DocTR / Tesseract-5 weights are
/// installed yet. Keeps the selected photo attached for reference and guides
/// the user to paste, dictate, or type the card text below.
class ManualFallbackOcrExtractor implements RecipeCardOcrExtractor {
  const ManualFallbackOcrExtractor();

  @override
  String get engineName => 'Manual card text';

  @override
  bool get isAvailable => false;

  @override
  Future<RecipeCardOcrResult> extractText(String imagePath) async =>
      const RecipeCardOcrResult(
        text: '',
        engineName: 'Manual card text',
        notice: 'Photo attached. On-device OCR is not installed yet, so paste '
            'or type the card text below to parse it.',
      );
}

/// Pluggable adapter designed to wrap a local DocTR / Tesseract-5 inference runner
/// without changing the scanner UI or parser.
class DocTrOnnxOcrAdapter implements RecipeCardOcrExtractor {
  const DocTrOnnxOcrAdapter({
    required Future<Uint8List> Function(String imagePath) readImageBytes,
    required Future<String> Function(Uint8List imageBytes) runOnnxOcr,
    this.engineName = 'DocTR / Tesseract-5',
  })  : _readImageBytes = readImageBytes,
        _runOnnxOcr = runOnnxOcr;

  final Future<Uint8List> Function(String imagePath) _readImageBytes;
  final Future<String> Function(Uint8List imageBytes) _runOnnxOcr;

  @override
  final String engineName;

  @override
  bool get isAvailable => true;

  @override
  Future<RecipeCardOcrResult> extractText(String imagePath) async {
    final bytes = await _readImageBytes(imagePath);
    final extracted = (await _runOnnxOcr(bytes)).trim();
    if (extracted.isEmpty) {
      return RecipeCardOcrResult(
        text: '',
        engineName: engineName,
        notice: 'No text was read from that photo. Try a clearer angle, or '
            'paste the card text below.',
      );
    }
    return RecipeCardOcrResult(
      text: extracted,
      engineName: engineName,
    );
  }
}
