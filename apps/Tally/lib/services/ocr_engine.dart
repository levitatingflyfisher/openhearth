import 'dart:io';

/// Output from a local offline OCR or text-import engine.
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
/// (for example, no native ONNX bridge is linked or local weights are absent).
class OcrEngineUnavailableException implements Exception {
  const OcrEngineUnavailableException(this.message);

  final String message;

  @override
  String toString() => 'OcrEngineUnavailableException: $message';
}

/// Callback signature for a real native ONNX Runtime FFI DocTR runner when
/// linked into a build.
typedef NativeDocTrRunner = Future<OcrResult> Function(
  String imagePath, {
  required String detModelPath,
  required String recModelPath,
});

/// Pluggable local text-import / offline OCR interface.
///
/// Every implementation must run strictly offline on-device with zero network
/// calls and must report [isNativeOcrAvailable] honestly.
abstract interface class ReceiptOcrEngine {
  String get engineName;

  /// True only when a native on-device image OCR runtime and its model weights
  /// are actually linked and ready to run inference on image pixels.
  bool get isNativeOcrAvailable;

  /// True when this engine can handle its advertised input format right now.
  bool get isModelReady;

  /// Short user-facing summary of what this engine actually supports.
  String get capabilitySummary;

  Future<OcrResult> extractTextFromImage(String imagePath);
}

/// Local text-file reader for `.txt` / `.ocr` receipt captures.
///
/// Does not perform image OCR and reports [isNativeOcrAvailable] as `false`.
class LocalTextFileOcrEngine implements ReceiptOcrEngine {
  const LocalTextFileOcrEngine();

  @override
  String get engineName => 'Local text import (.txt/.ocr)';

  @override
  bool get isNativeOcrAvailable => false;

  @override
  bool get isModelReady => true;

  @override
  String get capabilitySummary =>
      'Text import only (.txt/.ocr). On-device image OCR is not linked in this build.';

  @override
  Future<OcrResult> extractTextFromImage(String imagePath) async {
    final sw = Stopwatch()..start();
    final lower = imagePath.toLowerCase();
    if (!lower.endsWith('.txt') && !lower.endsWith('.ocr')) {
      throw const OcrEngineUnavailableException(
        'On-device image OCR is not available in this build. '
        'Import a .txt or .ocr receipt text file, or paste receipt text directly.',
      );
    }
    final file = File(imagePath);
    if (!await file.exists()) {
      throw OcrEngineUnavailableException(
        'File not found at $imagePath. Pick an existing .txt or .ocr receipt file, or paste text directly.',
      );
    }
    final text = await file.readAsString();
    sw.stop();
    return OcrResult(
      rawText: text,
      confidence: text.trim().isEmpty ? 0.0 : 0.98,
      engineName: engineName,
      elapsed: sw.elapsed,
    );
  }
}

/// Explicit sidecar text importer for offline fixture pipelines that pair an
/// image path with a companion `$imagePath.txt` transcript.
///
/// Clearly separated from [DocTrOcrEngine] so sidecar text reading never
/// masquerades as neural ONNX inference. Always reports
/// [isNativeOcrAvailable] as `false`.
class SidecarTextImportEngine implements ReceiptOcrEngine {
  const SidecarTextImportEngine();

  @override
  String get engineName => 'Local sidecar text import (no image OCR)';

  @override
  bool get isNativeOcrAvailable => false;

  @override
  bool get isModelReady => true;

  @override
  String get capabilitySummary =>
      'Reads companion .txt sidecar transcripts only. No neural image OCR is executed.';

  @override
  Future<OcrResult> extractTextFromImage(String imagePath) async {
    final lower = imagePath.toLowerCase();
    if (lower.endsWith('.txt') || lower.endsWith('.ocr')) {
      return const LocalTextFileOcrEngine().extractTextFromImage(imagePath);
    }
    final sidecar = File('$imagePath.txt');
    if (!await sidecar.exists()) {
      throw OcrEngineUnavailableException(
        'No companion .txt sidecar file found for $imagePath, and on-device image OCR is not linked in this build.',
      );
    }
    final sw = Stopwatch()..start();
    final text = await sidecar.readAsString();
    sw.stop();
    return OcrResult(
      rawText: text,
      confidence: text.trim().isEmpty ? 0.0 : 0.94,
      engineName: engineName,
      elapsed: sw.elapsed,
      warnings: const [
        'Loaded from companion .txt sidecar file (not on-device image OCR).',
      ],
    );
  }
}

/// Local DocTR ONNX image OCR adapter.
///
/// Reports [isNativeOcrAvailable] and [isModelReady] as `true` ONLY when BOTH
/// local `.onnx` model files exist on disk AND a real [nativeRunner] bridge is
/// linked. Never probes `.txt` sidecar files or pretends text import is DocTR
/// inference, and never downloads weights over the network.
class DocTrOcrEngine implements ReceiptOcrEngine {
  const DocTrOcrEngine({
    this.detModelPath,
    this.recModelPath,
    this.nativeRunner,
  });

  final String? detModelPath;
  final String? recModelPath;
  final NativeDocTrRunner? nativeRunner;

  /// True when both local detection and recognition `.onnx` files exist on disk.
  bool get hasLocalModelFiles {
    final det = detModelPath;
    final rec = recModelPath;
    if (det == null || rec == null) return false;
    return File(det).existsSync() && File(rec).existsSync();
  }

  @override
  String get engineName => isNativeOcrAvailable
      ? 'DocTR ONNX (local)'
      : 'DocTR ONNX (unavailable: native bridge not linked)';

  @override
  bool get isNativeOcrAvailable => nativeRunner != null && hasLocalModelFiles;

  @override
  bool get isModelReady => isNativeOcrAvailable;

  @override
  String get capabilitySummary => isNativeOcrAvailable
      ? 'On-device DocTR ONNX image OCR is ready.'
      : nativeRunner == null
          ? 'On-device image OCR is not linked in this build (no native ONNX bridge).'
          : 'Local DocTR ONNX model weights are not installed on this device.';

  @override
  Future<OcrResult> extractTextFromImage(String imagePath) async {
    final runner = nativeRunner;
    if (runner == null) {
      throw const OcrEngineUnavailableException(
        'On-device image OCR is not linked in this build (no native ONNX runtime). '
        'Import a .txt or .ocr capture, or paste receipt text directly.',
      );
    }
    if (!hasLocalModelFiles) {
      throw const OcrEngineUnavailableException(
        'Local DocTR ONNX model files are not installed on this device. '
        'Import a .txt or .ocr capture, or paste receipt text directly.',
      );
    }
    final file = File(imagePath);
    if (!await file.exists()) {
      throw OcrEngineUnavailableException(
        'Receipt image not found at $imagePath.',
      );
    }
    return runner(
      imagePath,
      detModelPath: detModelPath!,
      recModelPath: recModelPath!,
    );
  }
}
