/// Web stub for Trellis study ONNX sessions: returns `null` so every study ML
/// engine runs its deterministic pure-Dart fallback cleanly on the browser.
library;

import '../study_onnx_types.dart';

Future<StudyOnnxSession?> openDefaultStudyOnnxSession(
  String modelPath,
) async =>
    null;
