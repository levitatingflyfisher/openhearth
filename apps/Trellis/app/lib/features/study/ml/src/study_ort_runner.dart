/// Native `flutter_onnxruntime` session factory for Trellis study models.
/// Never imported directly; always resolved through the conditional export.
library;

import 'dart:typed_data';

import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import '../study_onnx_types.dart';

Future<StudyOnnxSession?> openDefaultStudyOnnxSession(String modelPath) async {
  try {
    final session = await OnnxRuntime().createSession(
      modelPath,
      options: OrtSessionOptions(
        intraOpNumThreads: 1,
        interOpNumThreads: 1,
      ),
    );
    return _OrtStudySession(session);
  } on MissingPluginException {
    return null;
  } on UnsupportedError {
    return null;
  } catch (_) {
    return null;
  }
}

class _OrtStudySession implements StudyOnnxSession {
  _OrtStudySession(this._session);
  final OrtSession _session;

  @override
  Future<Map<String, StudyTensor>> run(Map<String, StudyTensor> feeds) async {
    final uploaded = <String, OrtValue>{};
    try {
      for (final entry in feeds.entries) {
        final t = entry.value;
        uploaded[entry.key] = switch (t.type) {
          StudyTensorType.float32 =>
            await OrtValue.fromList(t.float32Data!, t.shape),
          StudyTensorType.int64 =>
            await OrtValue.fromList(t.int64Data!, t.shape),
        };
      }
      final rawOut = await _session.run(uploaded);
      try {
        final result = <String, StudyTensor>{};
        for (final entry in rawOut.entries) {
          final flat = await entry.value.asFlattenedList();
          if (entry.value.dataType == OrtDataType.int64 ||
              entry.value.dataType == OrtDataType.int32) {
            result[entry.key] = StudyTensor.int64(
              Int64List.fromList([for (final v in flat) (v as num).toInt()]),
              entry.value.shape,
            );
          } else {
            result[entry.key] = StudyTensor.float32(
              Float32List.fromList(
                [for (final v in flat) (v as num).toDouble()],
              ),
              entry.value.shape,
            );
          }
        }
        return result;
      } finally {
        for (final v in rawOut.values) {
          await v.dispose();
        }
      }
    } finally {
      for (final v in uploaded.values) {
        await v.dispose();
      }
    }
  }

  @override
  Future<void> close() => _session.close();
}
