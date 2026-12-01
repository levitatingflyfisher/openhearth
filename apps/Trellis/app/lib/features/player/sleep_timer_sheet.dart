import 'package:flutter/material.dart';

import 'player_controller.dart';
import 'sleep_timer.dart';

/// The sleep timer's own small settings surface, opened from the mini
/// player bar: durations, "end of episode", and — once one is armed — the
/// remaining time and a cancel button in the SAME sheet, so wherever you
/// set it is where you go to check or cancel it.
///
/// Campaign 9 Phase 1 note: a segmented drag bar (one continuous control
/// instead of discrete duration buttons) was considered as a replacement
/// for this picker — the device-test user raised it themselves, then
/// wasn't sure it was actually better. Left as buttons for now; revisit
/// only with a concrete case for the drag bar, not by default.
class SleepTimerSheet extends StatelessWidget {
  final PlayerController controller;
  const SleepTimerSheet({super.key, required this.controller});

  static const _durationsMin = [15, 30, 45, 60];

  Future<void> _custom(BuildContext context) async {
    final minutes = await showDialog<int>(
      context: context,
      builder: (_) => const _CustomMinutesDialog(),
    );
    if (minutes == null || !context.mounted) return;
    controller.startSleepTimer(duration: Duration(minutes: minutes));
    Navigator.of(context).pop();
  }

  void _pickDuration(BuildContext context, int minutes) {
    controller.startSleepTimer(duration: Duration(minutes: minutes));
    Navigator.of(context).pop();
  }

  void _endOfEpisode(BuildContext context) {
    controller.startSleepTimer();
    Navigator.of(context).pop();
  }

  void _cancel(BuildContext context) {
    controller.cancelSleepTimer();
    Navigator.of(context).pop();
  }

  static String _remainingLabel(Duration d) {
    final hours = d.inHours;
    final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final mode = controller.sleepTimerMode;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Sleep timer', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 16),
                if (mode != null)
                  ..._activeContent(context, mode)
                else
                  ..._pickerContent(context),
              ],
            ),
          ),
        );
      },
    );
  }

  List<Widget> _activeContent(BuildContext context, SleepTimerMode mode) {
    final remaining = controller.sleepTimerRemaining ?? Duration.zero;
    return [
      Text(
        mode == SleepTimerMode.endOfEpisode
            ? 'Stopping at the end of this episode.'
            : 'Stopping in ${_remainingLabel(remaining)}.',
        style: Theme.of(context).textTheme.bodyLarge,
      ),
      const SizedBox(height: 16),
      if (mode == SleepTimerMode.duration) ...[
        SizedBox(
          height: 48,
          child: OutlinedButton(
            key: const Key('sleep-timer-extend'),
            onPressed: controller.extendSleepTimer,
            child: const Text('+10 minutes'),
          ),
        ),
        const SizedBox(height: 8),
      ],
      SizedBox(
        height: 48,
        child: FilledButton(
          key: const Key('sleep-timer-cancel'),
          onPressed: () => _cancel(context),
          child: const Text('Cancel timer'),
        ),
      ),
    ];
  }

  List<Widget> _pickerContent(BuildContext context) {
    return [
      for (final m in _durationsMin) ...[
        ListTile(
          key: Key('sleep-timer-$m'),
          contentPadding: EdgeInsets.zero,
          minTileHeight: 48,
          title: Text('$m min'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _pickDuration(context, m),
        ),
        const Divider(height: 1),
      ],
      ListTile(
        key: const Key('sleep-timer-end-of-episode'),
        contentPadding: EdgeInsets.zero,
        minTileHeight: 48,
        title: const Text('End of episode'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => _endOfEpisode(context),
      ),
      const Divider(height: 1),
      const SizedBox(height: 8),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: OutlinedButton(
          key: const Key('sleep-timer-custom'),
          style: OutlinedButton.styleFrom(minimumSize: const Size(100, 48)),
          onPressed: () => _custom(context),
          child: const Text('Custom...'),
        ),
      ),
    ];
  }
}

/// Any other length, by steps of 5 minutes (owner, 12 Nov: no typed box
/// for a number from a small range).
class _CustomMinutesDialog extends StatefulWidget {
  const _CustomMinutesDialog();

  static const step = 5;
  static const least = 5;
  static const most = 180;

  @override
  State<_CustomMinutesDialog> createState() => _CustomMinutesDialogState();
}

class _CustomMinutesDialogState extends State<_CustomMinutesDialog> {
  int _minutes = 20;

  void _by(int delta) => setState(() => _minutes = (_minutes + delta)
      .clamp(_CustomMinutesDialog.least, _CustomMinutesDialog.most));

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Minutes'),
      content: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton.outlined(
            key: const Key('sleep-timer-custom-less'),
            tooltip: '5 minutes less',
            icon: const Icon(Icons.remove),
            onPressed: _minutes > _CustomMinutesDialog.least
                ? () => _by(-_CustomMinutesDialog.step)
                : null,
          ),
          Flexible(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                '$_minutes min',
                key: const Key('sleep-timer-custom-minutes'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            ),
          ),
          IconButton.outlined(
            key: const Key('sleep-timer-custom-more'),
            tooltip: '5 minutes more',
            icon: const Icon(Icons.add),
            onPressed: _minutes < _CustomMinutesDialog.most
                ? () => _by(_CustomMinutesDialog.step)
                : null,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('sleep-timer-custom-confirm'),
          onPressed: () => Navigator.of(context).pop(_minutes),
          child: const Text('Set'),
        ),
      ],
    );
  }
}
