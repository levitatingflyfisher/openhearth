/// Calm, low-text playback settings sheet (Overcast / Pocket Casts style).
///
/// Replaces multi-row chip clouds with:
/// - One `- [ 1.4× ] +` speed stepper paired with a clean slider (0.5× to 3.0×
///   in 0.1× steps).
/// - One single-row sleep timer stepper (Off / 15m / 30m / 45m / End of episode).
/// - Full-width toggle rows separated by 1px hairline dividers, with concise
///   one-line labels and zero nested boxes or helper paragraphs.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'mini_player_host.dart' show sheetContextFor;
import 'player_controller.dart';
import 'sleep_timer.dart';
import 'speed_control.dart' show clampSpeed, speedLabel;

const double _sliderMinSpeed = 0.5;
const double _sliderMaxSpeed = 3.0;
const int _sliderDivisions = 25;

/// Discrete stops for the single-row sleep timer stepper.
enum _SleepStop {
  off('Off', null, false),
  m15('15m', Duration(minutes: 15), false),
  m30('30m', Duration(minutes: 30), false),
  m45('45m', Duration(minutes: 45), false),
  endOfEpisode('End of episode', null, true);

  final String label;
  final Duration? duration;
  final bool endEpisode;
  const _SleepStop(this.label, this.duration, this.endEpisode);
}

bool _playbackSheetOpen = false;

/// Opens the unified playback settings sheet, one at a time app-wide.
Future<void> showPlaybackSettingsSheet(
  BuildContext context, {
  required PlayerController controller,
}) {
  if (_playbackSheetOpen) return Future.value();
  _playbackSheetOpen = true;
  return showModalBottomSheet<void>(
    context: sheetContextFor(context),
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => PlaybackSettingsSheet(controller: controller),
  ).whenComplete(() => _playbackSheetOpen = false);
}

class PlaybackSettingsSheet extends StatefulWidget {
  final PlayerController controller;
  const PlaybackSettingsSheet({super.key, required this.controller});

  @override
  State<PlaybackSettingsSheet> createState() => _PlaybackSettingsSheetState();
}

class _PlaybackSettingsSheetState extends State<PlaybackSettingsSheet> {
  bool _trimSilence = false;
  bool _dspLoaded = false;

  PlayerController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    unawaited(_loadDsp());
  }

  Future<void> _loadDsp() async {
    final enabled = await _controller.dspEnabledForCurrent();
    if (!mounted) return;
    setState(() {
      _trimSilence = enabled;
      _dspLoaded = true;
    });
  }

  _SleepStop _currentSleepStop() {
    final mode = _controller.sleepTimerMode;
    if (mode == null) return _SleepStop.off;
    if (mode == SleepTimerMode.endOfEpisode) return _SleepStop.endOfEpisode;
    final rem = _controller.sleepTimerRemaining;
    if (rem == null) return _SleepStop.off;
    final mins = (rem.inSeconds / 60).ceil();
    if (mins <= 20) return _SleepStop.m15;
    if (mins <= 37) return _SleepStop.m30;
    return _SleepStop.m45;
  }

  void _applySleepStop(_SleepStop stop) {
    if (stop == _SleepStop.off) {
      _controller.cancelSleepTimer();
    } else if (stop.endEpisode) {
      _controller.startSleepTimer();
    } else {
      _controller.startSleepTimer(duration: stop.duration);
    }
  }

  void _stepSleep(int delta) {
    final stops = _SleepStop.values;
    final cur = _currentSleepStop().index;
    final next = (cur + delta).clamp(0, stops.length - 1);
    _applySleepStop(stops[next]);
  }

  Future<void> _stepSpeed(double delta) async {
    final next = clampSpeed(
      (_controller.effectiveSpeed + delta).clamp(_sliderMinSpeed, _sliderMaxSpeed),
    );
    await _controller.setSpeed(next);
  }

  Future<void> _toggleTrimSilence(bool on) async {
    setState(() => _trimSilence = on);
    await _controller.setDspForCurrent(on);
  }

  static String _remainingLabel(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final speed = _controller.effectiveSpeed;
        final sliderVal = speed.clamp(_sliderMinSpeed, _sliderMaxSpeed);
        final sleepStop = _currentSleepStop();
        final sleepMode = _controller.sleepTimerMode;
        final remaining = _controller.sleepTimerRemaining;
        final hasFeed = _controller.currentFeed != null;
        final perFeed = _controller.hasFeedSpeedOverride;

        return SafeArea(
          child: SingleChildScrollView(
            key: const Key('playback-settings-sheet'),
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                  child: Text(
                    'Playback settings',
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                // Speed stepper + slider row
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Playback speed',
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                          IconButton.outlined(
                            key: const Key('playback-speed-down'),
                            tooltip: 'Slower',
                            constraints: const BoxConstraints(
                              minWidth: 48,
                              minHeight: 48,
                            ),
                            icon: const Icon(Icons.remove),
                            onPressed: speed > _sliderMinSpeed + 0.001
                                ? () => unawaited(_stepSpeed(-0.1))
                                : null,
                          ),
                          ConstrainedBox(
                            constraints: const BoxConstraints(minWidth: 68),
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              child: Text(
                                speedLabel(speed),
                                key: const Key('playback-speed-value'),
                                textAlign: TextAlign.center,
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          IconButton.outlined(
                            key: const Key('playback-speed-up'),
                            tooltip: 'Faster',
                            constraints: const BoxConstraints(
                              minWidth: 48,
                              minHeight: 48,
                            ),
                            icon: const Icon(Icons.add),
                            onPressed: speed < _sliderMaxSpeed - 0.001
                                ? () => unawaited(_stepSpeed(0.1))
                                : null,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Slider(
                        key: const Key('playback-speed-slider'),
                        value: sliderVal,
                        min: _sliderMinSpeed,
                        max: _sliderMaxSpeed,
                        divisions: _sliderDivisions,
                        label: speedLabel(sliderVal),
                        onChanged: (v) =>
                            unawaited(_controller.setSpeed(clampSpeed(v))),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                // Sleep timer single-row stepper
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Sleep timer',
                              style: theme.textTheme.titleMedium,
                            ),
                            if (sleepMode == SleepTimerMode.duration &&
                                remaining != null)
                              Text(
                                _remainingLabel(remaining),
                                key: const Key('playback-sleep-remaining'),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.primary,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton.outlined(
                        key: const Key('playback-sleep-down'),
                        tooltip: 'Shorter sleep timer',
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        icon: const Icon(Icons.remove),
                        onPressed: sleepStop.index > 0
                            ? () => _stepSleep(-1)
                            : null,
                      ),
                      ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 88),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Text(
                            sleepStop.label,
                            key: const Key('playback-sleep-value'),
                            textAlign: TextAlign.center,
                            style: theme.textTheme.titleSmall,
                          ),
                        ),
                      ),
                      IconButton.outlined(
                        key: const Key('playback-sleep-up'),
                        tooltip: 'Longer sleep timer',
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        icon: const Icon(Icons.add),
                        onPressed:
                            sleepStop.index < _SleepStop.values.length - 1
                                ? () => _stepSleep(1)
                                : null,
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                // Plain full-width toggle rows separated by 1px hairlines
                SwitchListTile(
                  key: const Key('playback-trim-silence'),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                  title: const Text('Trim silence'),
                  value: _trimSilence,
                  onChanged: _dspLoaded ? _toggleTrimSilence : null,
                ),
                const Divider(height: 1),
                SwitchListTile(
                  key: const Key('playback-voice-boost'),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                  title: const Text('Voice boost'),
                  value: _controller.voiceBoost,
                  onChanged: (on) => unawaited(_controller.setVoiceBoost(on)),
                ),
                if (hasFeed) ...[
                  const Divider(height: 1),
                  SwitchListTile(
                    key: const Key('playback-per-podcast-speed'),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                    title: const Text('Apply speed to this podcast only'),
                    value: perFeed,
                    onChanged: (on) => unawaited(
                      _controller.setFeedSpeedOverrideEnabled(on),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
