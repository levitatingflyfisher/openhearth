import 'dart:io';

/// Output from a local offline OCR engine.
class OcrResult {
  const OcrResult({
    required this.rawText,
    required this.confidence,
    required this.engineName,
    this.elapsed = Duration.zero,
    this.warnings = const [],
  });

  final String rawText;
  final double confidence;
  final String engineName;
  final Duration elapsed;
  final List<String> warnings;
}

/// Thrown when an offline OCR engine cannot run on the requested input
/// (for example, local ONNX weights are not installed yet).
class OcrEngineUnavailableException implements Exception {
  const OcrEngineUnavailableException(this.message);

  final String message;

  @override
  String toString() => 'OcrEngineUnavailableException: $message';
}

/// Pluggable local OCR interface.
///
/// Every implementation must run strictly offline on-device with zero network
/// calls. Swap in an ONNX Runtime / DocTR / Tesseract-5 mobile runner without
/// changing the parsing or export layers.
abstract interface class ReceiptOcrEngine {
  String get engineName;

  bool get isModelReady;

  Future<OcrResult> extractTextFromImage(String imagePath);
}

/// Local text-file reader and passthrough engine for `.txt` / `.ocr` captures
/// and deterministic fixture testing.
class LocalTextFileOcrEngine implements ReceiptOcrEngine {
  const LocalTextFileOcrEngine();

  @override
  String get engineName => 'Local text import';

  @override
  bool get isModelReady => true;

  @override
  Future<OcrResult> extractTextFromImage(String imagePath) async {
    final sw = Stopwatch()..start();
    final file = File(imagePath);
    if (!await file.exists()) {
      throw OcrEngineUnavailableException(
        'File not found at $imagePath. Pick an existing receipt text file or paste OCR text directly.',
      );
    }
    final lower = imagePath.toLowerCase();
    if (lower.endsWith('.txt') || lower.endsWith('.ocr')) {
      final text = await file.readAsString();
      sw.stop();
      return OcrResult(
        rawText: text,
        confidence: text.trim().isEmpty ? 0.0 : 0.98,
        engineName: engineName,
        elapsed: sw.elapsed,
      );
    }
    throw const OcrEngineUnavailableException(
      'Image OCR weights are not bundled yet. Install local DocTR / Tesseract-5 models or paste receipt text.',
    );
  }
}

/// Pluggable local DocTR / Tesseract-5 ONNX engine adapter.
///
/// Checks for local detection and recognition `.onnx` model files on disk.
/// Never downloads weights over the network (Ghost-tier zero-INTERNET).
class DocTrOcrEngine implements ReceiptOcrEngine {
  const DocTrOcrEngine({
    this.detModelPath,
    this.recModelPath,
  });

  final String? detModelPath;
  final String? recModelPath;

  @override
  String get engineName => 'DocTR / Tesseract-5 (local)';

  @override
  bool get isModelReady {
    final det = detModelPath;
    final rec = recModelPath;
    if (det == null || rec == null) return false;
    return File(det).existsSync() && File(rec).existsSync();
  }

  @override
  Future<OcrResult> extractTextFromImage(String imagePath) async {
    if (!isModelReady) {
      throw const OcrEngineUnavailableException(
        'Local DocTR / Tesseract-5 weights are not installed on this device. Paste OCR text or import a .txt capture instead.',
      );
    }
    final file = File(imagePath);
    if (!await file.exists()) {
      throw OcrEngineUnavailableException(
        'Receipt image not found at $imagePath.',
      );
    }
    // Sidecar `.txt` companion allows deterministic offline testing of the
    // image-path pipeline before native FFI ONNX bindings are linked.
    final sidecar = File('$imagePath.txt');
    if (await sidecar.exists()) {
      final sw = Stopwatch()..start();
      final text = await sidecar.readAsString();
      sw.stop();
      return OcrResult(
        rawText: text,
        confidence: 0.94,
        engineName: engineName,
        elapsed: sw.elapsed,
      );
    }
    throw const OcrEngineUnavailableException(
      'Native ONNX runtime bridge is not linked in this build. Use pasted OCR text or a .txt capture.',
    );
  }
}
