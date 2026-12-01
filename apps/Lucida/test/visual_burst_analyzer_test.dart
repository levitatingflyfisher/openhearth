import 'dart:math' as math;
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucida/services/library_service.dart';
import 'package:lucida/services/library_storage.dart';
import 'package:lucida/services/memory_search_service.dart';
import 'package:lucida/services/visual_burst_analyzer.dart';

Uint8List _makeTexturedScene(int width, int height, {required int variant}) {
  final out = Uint8List(width * height * 3);
  final rng = math.Random(variant == 0 ? 100 : 513);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final p = (y * width + x) * 3;
      double r, g, b;
      if (variant == 0) {
        r = 65 + 45 * math.sin(x / 18.0) + (rng.nextDouble() - 0.5) * 12;
        g = 125 + 65 * math.cos(y / 22.0) + 25 * math.sin((x + y) / 9.0) + (rng.nextDouble() - 0.5) * 14;
        b = 55 + 35 * math.sin(y / 16.0) + (rng.nextDouble() - 0.5) * 12;
      } else {
        r = y < height ~/ 2 ? 225 - y * 0.9 : 55 + (y - height ~/ 2) * 0.4;
        g = y < height ~/ 2 ? 135 - y * 0.5 : 105 + (y - height ~/ 2) * 0.5;
        b = y < height ~/ 2 ? 85 + y * 0.7 : 175 + (y - height ~/ 2) * 0.3;
      }
      out[p] = r.clamp(0, 255).round();
      out[p + 1] = g.clamp(0, 255).round();
      out[p + 2] = b.clamp(0, 255).round();
    }
  }
  // Draw crisp foreground rectangles/stripes across the frame (realistic scene edges)
  for (var s = 0; s < 14; s++) {
    final x0 = 8 + rng.nextInt(width - 36);
    final y0 = 8 + rng.nextInt(height - 36);
    final bw = 12 + rng.nextInt(22);
    final bh = 12 + rng.nextInt(22);
    final cr = 25 + rng.nextInt(215);
    final cg = 25 + rng.nextInt(215);
    final cb = 25 + rng.nextInt(215);
    for (var y = y0; y < y0 + bh; y++) {
      for (var x = x0; x < x0 + bw; x++) {
        final onEdge = (x - x0 < 2) || (x0 + bw - 1 - x < 2) || (y - y0 < 2) || (y0 + bh - 1 - y < 2);
        if (onEdge || s.isEven) {
          final p = (y * width + x) * 3;
          out[p] = cr;
          out[p + 1] = cg;
          out[p + 2] = cb;
        }
      }
    }
  }
  return out;
}

Uint8List _shiftAndExpose(
  Uint8List src,
  int width,
  int height,
  int dx,
  int dy,
  double gain,
) {
  final out = Uint8List(src.length);
  for (var y = 0; y < height; y++) {
    final sy = (y - dy).clamp(0, height - 1);
    for (var x = 0; x < width; x++) {
      final sx = (x - dx).clamp(0, width - 1);
      final dp = (y * width + x) * 3;
      final sp = (sy * width + sx) * 3;
      out[dp] = (src[sp] * gain).clamp(0, 255).round();
      out[dp + 1] = (src[sp + 1] * gain).clamp(0, 255).round();
      out[dp + 2] = (src[sp + 2] * gain).clamp(0, 255).round();
    }
  }
  return out;
}

Uint8List _horizontalMotionBlur(Uint8List src, int width, int height, int radius) {
  final out = Uint8List(src.length);
  final span = radius * 2 + 1;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      var r = 0, g = 0, b = 0;
      for (var k = -radius; k <= radius; k++) {
        final sx = (x + k).clamp(0, width - 1);
        final sp = (y * width + sx) * 3;
        r += src[sp];
        g += src[sp + 1];
        b += src[sp + 2];
      }
      final dp = (y * width + x) * 3;
      out[dp] = (r / span).round();
      out[dp + 1] = (g / span).round();
      out[dp + 2] = (b / span).round();
    }
  }
  return out;
}

Uint8List _boxBlur2D(Uint8List src, int width, int height, int radius) {
  final out = Uint8List(src.length);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      var r = 0, g = 0, b = 0, count = 0;
      for (var dy = -radius; dy <= radius; dy++) {
        final sy = (y + dy).clamp(0, height - 1);
        for (var dx = -radius; dx <= radius; dx++) {
          final sx = (x + dx).clamp(0, width - 1);
          final sp = (sy * width + sx) * 3;
          r += src[sp];
          g += src[sp + 1];
          b += src[sp + 2];
          count += 1;
        }
      }
      final dp = (y * width + x) * 3;
      out[dp] = (r / count).round();
      out[dp + 1] = (g / count).round();
      out[dp + 2] = (b / count).round();
    }
  }
  return out;
}

void main() {
  group('VisualBurstAnalyzer (offline burst dedup & sharpness/blur)', () {
    const w = 128;
    const h = 128;

    test('distinguishes sharp shot, shifted duplicate, motion blur, defocus, and distinct scene', () {
      final sharp = _makeTexturedScene(w, h, variant: 0);
      final shifted = _shiftAndExpose(sharp, w, h, 2, -1, 1.07);
      final motion = _horizontalMotionBlur(sharp, w, h, 4);
      final defocus = _boxBlur2D(sharp, w, h, 3);
      final distinct = _makeTexturedScene(w, h, variant: 1);

      final fpSharp = VisualBurstAnalyzer.analyzeRgb(sharp, w, h);
      final fpShifted = VisualBurstAnalyzer.analyzeRgb(shifted, w, h);
      final fpMotion = VisualBurstAnalyzer.analyzeRgb(motion, w, h);
      final fpDefocus = VisualBurstAnalyzer.analyzeRgb(defocus, w, h);
      final fpDistinct = VisualBurstAnalyzer.analyzeRgb(distinct, w, h);

      expect(fpSharp.isBlurry, isFalse);
      expect(fpMotion.isBlurry, isTrue);
      expect(fpDefocus.isBlurry, isTrue);
      expect(fpSharp.sharpnessScore, greaterThan(fpMotion.sharpnessScore));
      expect(fpSharp.sharpnessScore, greaterThan(fpDefocus.sharpnessScore));

      expect(VisualBurstAnalyzer.isNearDuplicate(fpSharp, fpShifted), isTrue);
      expect(VisualBurstAnalyzer.isNearDuplicate(fpSharp, fpMotion), isTrue);
      expect(VisualBurstAnalyzer.isNearDuplicate(fpSharp, fpDefocus), isTrue);
      expect(VisualBurstAnalyzer.isNearDuplicate(fpSharp, fpDistinct), isFalse);
    });

    test('MemorySearchService.buildBurstStacks separates distinct rapid-fire shots and picks sharpest burst cover', () async {
      final storage = InMemoryLucidaStorage();
      final service = LucidaLibraryService(
        storage: storage,
        libraryClock: Clock.fixed(DateTime.utc(2026, 6, 15, 10, 0)),
      );
      final t0 = DateTime.utc(2026, 6, 10, 14, 0, 0);

      final sharpRgb = _makeTexturedScene(w, h, variant: 0);
      final motionRgb = _horizontalMotionBlur(sharpRgb, w, h, 4);
      final distinctRgb = _makeTexturedScene(w, h, variant: 1);

      final aBlur = (await service.ingestInPlace(
        sourcePath: '/nas/shoot/img1.jpg',
        fileBytes: Uint8List.fromList([1]),
        capturedAt: t0,
      ))
          .asset;
      final aSharp = (await service.ingestInPlace(
        sourcePath: '/nas/shoot/img2.jpg',
        fileBytes: Uint8List.fromList([2]),
        capturedAt: t0.add(const Duration(seconds: 2)),
      ))
          .asset;
      final aDistinct = (await service.ingestInPlace(
        sourcePath: '/nas/shoot/img3.jpg',
        fileBytes: Uint8List.fromList([3]),
        capturedAt: t0.add(const Duration(seconds: 4)),
      ))
          .asset;

      final fingerprints = {
        aBlur.id: VisualBurstAnalyzer.analyzeRgb(motionRgb, w, h),
        aSharp.id: VisualBurstAnalyzer.analyzeRgb(sharpRgb, w, h),
        aDistinct.id: VisualBurstAnalyzer.analyzeRgb(distinctRgb, w, h),
      };

      final stacks = MemorySearchService.buildBurstStacks(
        service.activeAssets,
        visualFingerprints: fingerprints,
      );

      // Should create 2 stacks (the 2-shot burst + the distinct scene), NOT 1!
      expect(stacks.length, 2);
      final burst = stacks.firstWhere((s) => s.isMultiShot);
      expect(burst.count, 2);
      expect(burst.bestShot.id, aSharp.id);
      final singleton = stacks.firstWhere((s) => !s.isMultiShot);
      expect(singleton.bestShot.id, aDistinct.id);
    });
  });
}
