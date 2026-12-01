/// Non-Chinese default OpenHearth model identifiers served by Domovoi.
abstract final class DomovoiModelIds {
  /// Google Gemma 4 E2B INT4 (default on-phone LLM).
  static const String gemma4E2b = 'gemma4-e2b-it-int4';

  /// Google Gemma 4 E4B INT4 (larger on-phone LLM option).
  static const String gemma4E4b = 'gemma4-e4b-it-int4';

  /// Useful Sensors Moonshine-v2 Small INT8 (offline STT).
  static const String moonshineV2Small = 'moonshine-v2-small-int8';

  /// Piper VITS Lessac Medium ONNX (offline TTS).
  static const String piperLessacMed = 'piper-lessac-medium-onnx';

  /// Google SigLIP-2 Base Patch16 INT8 (offline vision/text embeddings).
  static const String siglip2Base = 'siglip2-base-patch16-int8';

  /// Mindee DocTR MobileNetV3 INT8 (offline OCR paired with Tesseract-5).
  static const String doctrOcrInt8 = 'doctr-crnn-mobilenet-v3-int8';
}
