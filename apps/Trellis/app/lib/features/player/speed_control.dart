/// The one playback-speed control (1.5.5, user: "a simple number spinning
/// thing you swipe your finger up and down on"). Tap-cycling meant going
/// up through every step to come back down; a swipe goes either way, and
/// a tap opens a plain list of presets (1.5.6: a second wheel confused).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'mini_player_host.dart' show sheetContextFor;
import 'playback_settings_sheet.dart' show showPlaybackSettingsSheet;
import 'player_controller.dart';

const double minSpeed = 0.5;
const double maxSpeed = 4.0;
const List<double> speedPresets = [
  0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 4.0, //
];

/// How far a finger travels for one 0.1 step.
const double dpPerSpeedStep = 24;

/// Speeds live on a 0.05 grid: adding 0.1 in floating point drifts
/// (1.2000000000000002), and a label or an equality check would show it.
/// Twentieths, not tenths, so the 1.25 and 1.75 presets hold.
double clampSpeed(double s) =>
    (s.clamp(minSpeed, maxSpeed) * 20).round() / 20;

/// The speed a vertical drag of [dy] (screen pixels, down positive) lands
/// on from [start]: up is faster, one step per [dpPerSpeedStep].
double speedAfterDrag(double start, double dy) =>
    clampSpeed(start + (-dy ~/ dpPerSpeedStep) / 10);

/// `1×`, `1.5×`; an older per-show override like 1.25 keeps its digits.
String speedLabel(double s) {
  final fixed = s.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  return '$fixed×';
}

class SpeedControl extends StatefulWidget {
  final double speed;
  final ValueChanged<double> onChanged;

  /// When provided, tapping opens the unified Playback settings sheet
  /// (speed stepper + slider, sleep timer, silence trim, voice boost,
  /// per-podcast speed). Otherwise opens the calm speed stepper/slider sheet.
  final PlayerController? controller;

  const SpeedControl({
    super.key,
    required this.speed,
    required this.onChanged,
    this.controller,
  });

  @override
  State<SpeedControl> createState() => _SpeedControlState();
}

class _SpeedControlState extends State<SpeedControl> {
  double _dragStart = 1.0;
  double _downY = 0;

  // Measured from where the finger went down, so the gesture's slop still
  // counts toward the first step.
  void _onDrag(DragUpdateDetails d) {
    final next = speedAfterDrag(_dragStart, d.globalPosition.dy - _downY);
    if (next != widget.speed) {
      HapticFeedback.selectionClick();
      widget.onChanged(next);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Playback speed',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragDown: (d) {
          _dragStart = widget.speed;
          _downY = d.globalPosition.dy;
        },
        onVerticalDragUpdate: _onDrag,
        child: TextButton(
          onPressed: () {
            final ctrl = widget.controller;
            if (ctrl != null) {
              showPlaybackSettingsSheet(context, controller: ctrl);
            } else {
              showSpeedSheet(context,
                  speed: widget.speed, onChanged: widget.onChanged);
            }
          },
          style: TextButton.styleFrom(minimumSize: const Size(56, 48)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.unfold_more, size: 16),
              FittedBox(
                  fit: BoxFit.scaleDown, child: Text(speedLabel(widget.speed))),
            ],
          ),
        ),
      ),
    );
  }
}

/// Calm speed stepper (`- [ 1.4× ] +`) and slider sheet (0.5× to 3.0× in
/// 0.1× steps). One at a time, app-wide.
Future<void> showSpeedSheet(BuildContext context,
    {required double speed, required ValueChanged<double> onChanged}) {
  if (_speedSheetOpen) return Future.value();
  _speedSheetOpen = true;
  var current = clampSpeed(speed);
  return showModalBottomSheet<void>(
    context: sheetContextFor(context),
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => StatefulBuilder(
      builder: (sheet, setSheetState) {
        final theme = Theme.of(sheet);
        final sliderVal = current.clamp(0.5, 3.0);
        void update(double next) {
          final clamped = clampSpeed(next);
          setSheetState(() => current = clamped);
          onChanged(clamped);
        }

        return SafeArea(
          child: Padding(
            key: const Key('speed-sheet'),
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Playback speed', style: theme.textTheme.titleLarge),
                const SizedBox(height: 16),
                Row(
                  children: [
                    IconButton.outlined(
                      key: const Key('speed-step-down'),
                      tooltip: 'Slower',
                      constraints:
                          const BoxConstraints(minWidth: 48, minHeight: 48),
                      icon: const Icon(Icons.remove),
                      onPressed: current > minSpeed + 0.001
                          ? () => update((current - 0.1).clamp(0.5, 3.0))
                          : null,
                    ),
                    Expanded(
                      child: Text(
                        speedLabel(current),
                        key: const Key('speed-sheet-value'),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    IconButton.outlined(
                      key: const Key('speed-step-up'),
                      tooltip: 'Faster',
                      constraints:
                          const BoxConstraints(minWidth: 48, minHeight: 48),
                      icon: const Icon(Icons.add),
                      onPressed: current < 3.0 - 0.001
                          ? () => update((current + 0.1).clamp(0.5, 3.0))
                          : null,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Slider(
                  key: const Key('speed-slider'),
                  value: sliderVal,
                  min: 0.5,
                  max: 3.0,
                  divisions: 25,
                  label: speedLabel(sliderVal),
                  onChanged: update,
                ),
              ],
            ),
          ),
        );
      },
    ),
  ).whenComplete(() => _speedSheetOpen = false);
}

bool _speedSheetOpen = false;
