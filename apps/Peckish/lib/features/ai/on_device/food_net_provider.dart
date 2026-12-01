import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:peckish/core/providers/retry_policy.dart';
import 'package:peckish/features/ai/on_device/food_net.dart';

/// Bundled compact INT8 ONNX model trained on Peckish's CC0 USDA food spine.
const foodNetAssetPath = 'assets/models/peckish_food_net_int8.onnx';

/// Loads [PeckishFoodNet] from the bundled ONNX asset once per session.
///
/// Returns null if the asset bundle cannot provide the model (for example in
/// isolated unit tests without bundled assets), allowing callers to fall back
/// cleanly to deterministic keyword rules.
final foodNetProvider = FutureProvider<PeckishFoodNet?>(
  (ref) async {
    try {
      final data = await rootBundle.load(foodNetAssetPath);
      final bytes = Uint8List.sublistView(
        data.buffer.asUint8List(),
        data.offsetInBytes,
        data.offsetInBytes + data.lengthInBytes,
      );
      return PeckishFoodNet.fromOnnxBytes(bytes);
    } on Exception {
      return null;
    } on Error {
      return null;
    }
  },
  retry: noAutoRetry,
);
