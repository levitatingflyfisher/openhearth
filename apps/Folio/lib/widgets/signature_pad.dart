import 'package:flutter/material.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/signature_model.dart';

/// Supported fountain-pen ink colors for handwritten PDF signing.
enum SignatureInkColor {
  charcoal(label: 'Charcoal', hex: '#1F2937', color: Color(0xFF1F2937)),
  navy(label: 'Navy', hex: '#1E3A5F', color: Color(0xFF1E3A5F)),
  hearth(label: 'Hearth', hex: '#9E4D2C', color: OhColors.hearth500);

  const SignatureInkColor({
    required this.label,
    required this.hex,
    required this.color,
  });

  final String label;
  final String hex;
  final Color color;

  static SignatureInkColor fromHex(String hex) {
    final normalized = hex.toUpperCase();
    for (final ink in values) {
      if (ink.hex.toUpperCase() == normalized) return ink;
    }
    return SignatureInkColor.charcoal;
  }
}

/// Controller for [SignaturePad] exposing normalized strokes, undo, and clear.
class SignaturePadController extends ChangeNotifier {
  SignaturePadController({
    List<SignatureStroke>? initialStrokes,
    SignatureInkColor initialInk = SignatureInkColor.charcoal,
  })  : _strokes = List<SignatureStroke>.from(initialStrokes ?? const []),
        _ink = initialInk;

  final List<SignatureStroke> _strokes;
  List<SignaturePoint> _activePoints = <SignaturePoint>[];
  SignatureInkColor _ink;

  List<SignatureStroke> get strokes => List.unmodifiable(_strokes);

  List<SignatureStroke> get allStrokes {
    if (_activePoints.isEmpty) return List.unmodifiable(_strokes);
    return List.unmodifiable([
      ..._strokes,
      SignatureStroke(points: List.unmodifiable(_activePoints)),
    ]);
  }

  bool get isEmpty => _strokes.isEmpty && _activePoints.isEmpty;
  int get strokeCount => _strokes.length + (_activePoints.isEmpty ? 0 : 1);
  SignatureInkColor get ink => _ink;

  void setInk(SignatureInkColor ink) {
    if (_ink == ink) return;
    _ink = ink;
    notifyListeners();
  }

  void loadStrokes(List<SignatureStroke> strokes, {SignatureInkColor? ink}) {
    _strokes
      ..clear()
      ..addAll(strokes);
    _activePoints = <SignaturePoint>[];
    if (ink != null) _ink = ink;
    notifyListeners();
  }

  void startStroke(SignaturePoint point) {
    _activePoints = <SignaturePoint>[point];
    notifyListeners();
  }

  void appendPoint(SignaturePoint point) {
    if (_activePoints.isEmpty) {
      _activePoints = <SignaturePoint>[point];
    } else {
      final prev = _activePoints.last;
      final dx = point.x - prev.x;
      final dy = point.y - prev.y;
      if (dx * dx + dy * dy >= 0.00001) {
        _activePoints.add(point);
      }
    }
    notifyListeners();
  }

  void endStroke() {
    if (_activePoints.isEmpty) return;
    _strokes.add(SignatureStroke(points: List.unmodifiable(_activePoints)));
    _activePoints = <SignaturePoint>[];
    notifyListeners();
  }

  void undoStroke() {
    if (_activePoints.isNotEmpty) {
      _activePoints = <SignaturePoint>[];
      notifyListeners();
      return;
    }
    if (_strokes.isNotEmpty) {
      _strokes.removeLast();
      notifyListeners();
    }
  }

  void clear() {
    if (_strokes.isEmpty && _activePoints.isEmpty) return;
    _strokes.clear();
    _activePoints = <SignaturePoint>[];
    notifyListeners();
  }
}

/// Interactive touch and mouse handwritten signature capture surface.
///
/// Captures strokes normalized to `[0.0, 1.0]` and renders smooth quadratic
/// Bezier curves over a paper-toned signing rule with 48dp+ ergonomic controls.
class SignaturePad extends StatelessWidget {
  const SignaturePad({
    super.key,
    required this.controller,
    this.canvasHeight = 200,
    this.placeholder = 'Sign here with finger, stylus, or mouse',
  });

  final SignaturePadController controller;
  final double canvasHeight;
  final String placeholder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              label: 'Handwritten signature pad',
              hint: controller.isEmpty
                  ? placeholder
                  : '${controller.strokeCount} ink strokes drawn',
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth.isFinite &&
                          constraints.maxWidth > 0
                      ? constraints.maxWidth
                      : 300.0;
                  final size = Size(width, canvasHeight);

                  SignaturePoint normalize(Offset local) {
                    return SignaturePoint(
                      (local.dx / size.width).clamp(0.0, 1.0),
                      (local.dy / size.height).clamp(0.0, 1.0),
                    );
                  }

                  return Container(
                    key: const Key('signature_pad_canvas'),
                    height: canvasHeight,
                    decoration: BoxDecoration(
                      color: theme.brightness == Brightness.dark
                          ? theme.colorScheme.surfaceContainerHighest
                          : OhColors.linen50,
                      borderRadius: OhRadii.lg,
                      border: Border.all(
                        color: roles.controlBorder,
                        width: 1.5,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (details) =>
                          controller.startStroke(normalize(details.localPosition)),
                      onPanUpdate: (details) =>
                          controller.appendPoint(normalize(details.localPosition)),
                      onPanEnd: (_) => controller.endStroke(),
                      onPanCancel: controller.endStroke,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          CustomPaint(
                            painter: _SignatureCanvasPainter(
                              strokes: controller.allStrokes,
                              inkColor: controller.ink.color,
                              guideColor: theme.colorScheme.outline,
                            ),
                          ),
                          if (controller.isEmpty)
                            IgnorePointer(
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(OhSpacing.md),
                                  child: Text(
                                    placeholder,
                                    textAlign: TextAlign.center,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: roles.textSecondary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: OhSpacing.sm),
            Wrap(
              spacing: OhSpacing.sm,
              runSpacing: OhSpacing.sm,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Wrap(
                  spacing: OhSpacing.xs,
                  runSpacing: OhSpacing.xs,
                  children: [
                    for (final ink in SignatureInkColor.values)
                      _InkChoiceButton(
                        ink: ink,
                        selected: controller.ink == ink,
                        onPressed: () => controller.setInk(ink),
                      ),
                  ],
                ),
                Wrap(
                  spacing: OhSpacing.xs,
                  runSpacing: OhSpacing.xs,
                  children: [
                    OutlinedButton.icon(
                      key: const Key('signature_undo_button'),
                      onPressed:
                          controller.isEmpty ? null : controller.undoStroke,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                      ),
                      icon: const Icon(Icons.undo),
                      label: const Text('Undo'),
                    ),
                    OutlinedButton.icon(
                      key: const Key('signature_clear_button'),
                      onPressed: controller.isEmpty ? null : controller.clear,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                      ),
                      icon: const Icon(Icons.clear),
                      label: const Text('Clear'),
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _InkChoiceButton extends StatelessWidget {
  const _InkChoiceButton({
    required this.ink,
    required this.selected,
    required this.onPressed,
  });

  final SignatureInkColor ink;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final roles = OhColorRoles.of(context);
    return Semantics(
      button: true,
      selected: selected,
      label: '${ink.label} ink',
      child: InkWell(
        onTap: onPressed,
        borderRadius: OhRadii.full,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    color: ink.color,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: selected ? roles.attention : roles.controlBorder,
                      width: selected ? 2.5 : 1,
                    ),
                  ),
                  child: selected
                      ? const Icon(Icons.check, size: 12, color: Colors.white)
                      : null,
                ),
                const SizedBox(width: 6),
                Text(ink.label),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SignatureCanvasPainter extends CustomPainter {
  const _SignatureCanvasPainter({
    required this.strokes,
    required this.inkColor,
    required this.guideColor,
  });

  final List<SignatureStroke> strokes;
  final Color inkColor;
  final Color guideColor;

  @override
  void paint(Canvas canvas, Size size) {
    // Baseline signature rule near bottom quarter of the pad
    final rulePaint = Paint()
      ..color = guideColor.withValues(alpha: 0.65)
      ..strokeWidth = 1.2;
    final baselineY = size.height * 0.78;
    canvas.drawLine(
      Offset(20, baselineY),
      Offset(size.width - 20, baselineY),
      rulePaint,
    );

    final inkPaint = Paint()
      ..color = inkColor
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    for (final stroke in strokes) {
      if (stroke.points.isEmpty) continue;
      inkPaint.strokeWidth = stroke.strokeWidth;

      Offset toOffset(SignaturePoint p) =>
          Offset(p.x * size.width, p.y * size.height);

      if (stroke.points.length == 1) {
        final dot = toOffset(stroke.points.first);
        canvas.drawCircle(
          dot,
          stroke.strokeWidth * 0.5,
          Paint()..color = inkColor,
        );
        continue;
      }

      final path = Path();
      final first = toOffset(stroke.points.first);
      path.moveTo(first.dx, first.dy);

      for (var i = 1; i < stroke.points.length - 1; i++) {
        final curr = toOffset(stroke.points[i]);
        final next = toOffset(stroke.points[i + 1]);
        final mid = Offset((curr.dx + next.dx) / 2, (curr.dy + next.dy) / 2);
        path.quadraticBezierTo(curr.dx, curr.dy, mid.dx, mid.dy);
      }

      final last = toOffset(stroke.points.last);
      path.lineTo(last.dx, last.dy);
      canvas.drawPath(path, inkPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _SignatureCanvasPainter oldDelegate) {
    return oldDelegate.strokes != strokes ||
        oldDelegate.inkColor != inkColor ||
        oldDelegate.guideColor != guideColor;
  }
}
