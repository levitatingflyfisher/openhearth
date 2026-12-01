import 'package:equatable/equatable.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/app_constants.dart';
import '../../../../core/providers/retry_policy.dart';
import '../../../settings/presentation/controllers/active_baby_controller.dart';
import '../../domain/entities/feeding_log.dart';
import '../../domain/entities/sleep_log.dart';
import 'feeding_controller.dart';
import 'sleep_controller.dart';

enum TimerType { feeding, sleep }

class ActiveTimer extends Equatable {
  const ActiveTimer({
    required this.id,
    required this.type,
    required this.startTime,
    required this.label,
    required this.elapsed,
    this.logId,
  });

  factory ActiveTimer.fromSleep(SleepLogEntity log, {DateTime? now}) {
    final raw = (now ?? DateTime.now()).difference(log.startTime);
    return ActiveTimer(
      id: log.id,
      type: TimerType.sleep,
      startTime: log.startTime,
      label: log.type == SleepType.nap ? 'Nap' : 'Night sleep',
      elapsed: raw.isNegative ? Duration.zero : raw,
      logId: log.id,
    );
  }

  factory ActiveTimer.fromFeeding(FeedingLogEntity log, {DateTime? now}) {
    final raw = (now ?? DateTime.now()).difference(log.startTime);
    return ActiveTimer(
      id: log.id,
      type: TimerType.feeding,
      startTime: log.startTime,
      label: log.side != null ? 'Breast (${log.side!.name})' : 'Breast',
      elapsed: raw.isNegative ? Duration.zero : raw,
      logId: log.id,
    );
  }

  final String id;
  final TimerType type;
  final DateTime startTime;
  final String label;
  final Duration elapsed;
  final String? logId;

  ActiveTimer tick([DateTime? now]) {
    final raw = (now ?? DateTime.now()).difference(startTime);
    return ActiveTimer(
      id: id,
      type: type,
      startTime: startTime,
      label: label,
      // Clamp at zero so a backwards clock change can't render a negative timer
      // (M12).
      elapsed: raw.isNegative ? Duration.zero : raw,
      logId: logId,
    );
  }

  @override
  List<Object?> get props => [id, type, startTime, label, elapsed, logId];
}

/// Lightweight 1-second ticker for elapsed timer formatting. Auto-disposes when
/// no active timer is being watched.
final timerTickProvider = StreamProvider.autoDispose<DateTime>(
  (ref) => Stream<DateTime>.periodic(
    AppConstants.timerTickInterval,
    (_) => DateTime.now(),
  ),
  retry: noAutoRetry,
);

/// Active feeding and sleep timers derived purely from reactive Drift watch
/// streams (`activeSleepProvider` and `activeBreastFeedingProvider`), paired
/// with [timerTickProvider] for elapsed duration formatting.
final activeTimersProvider = Provider.autoDispose<List<ActiveTimer>>((ref) {
  final babyId = ref.watch(activeBabyProvider).value?.id;
  if (babyId == null) return const [];

  final activeSleep = ref.watch(activeSleepProvider(babyId)).value;
  final activeFeed = ref.watch(activeBreastFeedingProvider(babyId)).value;
  if (activeSleep == null && activeFeed == null) return const [];

  final now = ref.watch(timerTickProvider).value ?? DateTime.now();
  return [
    if (activeSleep != null) ActiveTimer.fromSleep(activeSleep, now: now),
    if (activeFeed != null) ActiveTimer.fromFeeding(activeFeed, now: now),
  ];
}, name: 'activeTimersProvider');
