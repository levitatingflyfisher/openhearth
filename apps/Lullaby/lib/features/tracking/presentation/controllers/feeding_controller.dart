import 'dart:async' show unawaited;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/errors/failures.dart';
import '../../../../core/errors/result.dart';
import '../../../../core/extensions/date_extensions.dart';
import '../../../../core/providers/repository_providers.dart';
import '../../../../core/providers/retry_policy.dart';
import '../../../home_widget/presentation/controllers/home_widget_controller.dart';
import '../../../settings/presentation/controllers/active_baby_controller.dart';
import '../../domain/entities/feeding_log.dart';

const _uuid = Uuid();

final recentFeedingsProvider =
    StreamProvider.family<List<FeedingLogEntity>, String>((ref, babyId) {
  final repo = ref.watch(feedingRepositoryProvider);
  return repo.watchAllForBaby(babyId);
},
  retry: noAutoRetry,
);

final lastFeedingProvider =
    StreamProvider.family<FeedingLogEntity?, String>((ref, babyId) {
  final repo = ref.watch(feedingRepositoryProvider);
  return repo.watchLastFeeding(babyId);
},
  retry: noAutoRetry,
);

final activeBreastFeedingProvider =
    StreamProvider.family<FeedingLogEntity?, String>((ref, babyId) {
  final repo = ref.watch(feedingRepositoryProvider);
  return repo.watchActiveBreastFeeding(babyId);
},
  retry: noAutoRetry,
);

final feedingControllerProvider =
    NotifierProvider<FeedingController, AsyncValue<void>>(
        FeedingController.new);

class FeedingController extends Notifier<AsyncValue<void>> {
  @override
  AsyncValue<void> build() => const AsyncData(null);

  /// Opens a breast feed. [notes] typed before Start go on the new row
  /// (doet-02), so they survive even if the feed is stopped from Home.
  Future<FeedingLogEntity?> startBreastFeeding(BreastSide side,
      {String? notes}) async {
    // Guard against double-taps creating duplicate open sessions (H6).
    if (state is AsyncLoading) return null;
    final baby = ref.read(activeBabyProvider).value;
    if (baby == null) return null;

    state = const AsyncLoading();
    final repo = ref.read(feedingRepositoryProvider);

    // If a breast feed is already in progress, return it instead of opening a
    // second one; the reactive Drift watch stream already surfaces its timer.
    final activeResult = await repo.getActiveBreastFeeding(baby.id);
    if (activeResult is Success<FeedingLogEntity?> && activeResult.value != null) {
      state = const AsyncData(null);
      return activeResult.value;
    }

    final now = DateTime.now();
    final log = FeedingLogEntity(
      id: _uuid.v4(),
      babyId: baby.id,
      type: FeedingType.breast,
      startTime: now,
      side: side,
      notes: notes,
      createdAt: now,
      modifiedAt: now,
    );

    final result = await repo.createFeeding(log);

    state = switch (result) {
      Success() => const AsyncData(null),
      Err(failure: final f) => AsyncError(f.cause ?? f.message, f.stackTrace ?? StackTrace.current),
    };

    if (result is Success) {
      unawaited(ref.read(homeWidgetControllerProvider).triggerUpdate());
    }

    return result is Success ? log : null;
  }

  /// Closes the in-progress breast feed. [notes], when given, replace the
  /// feed's notes (the form's Stop button passes what the parent typed,
  /// doet-02); null leaves existing notes alone (the timer card's Stop).
  Future<Result<void>> stopBreastFeeding(String logId, {String? notes}) async {
    final repo = ref.read(feedingRepositoryProvider);
    final babyId = ref.read(activeBabyProvider).value?.id ?? '';

    // Resolve the actual in-progress breast feed, not merely the last feed of
    // any type, so a bottle/solid logged meanwhile can't strand this session
    // (H7).
    final getResult = await repo.getActiveBreastFeeding(babyId);
    if (getResult is Success<FeedingLogEntity?> && getResult.value != null) {
      final existing = getResult.value!;
      if (existing.id == logId) {
        final now = DateTime.now();
        final updated = existing.copyWith(
          endTime: () => now,
          durationMinutes: () => null,
          notes: notes != null ? () => notes : null,
          modifiedAt: now,
        );
        final updateResult = await repo.updateFeeding(updated);
        unawaited(ref.read(homeWidgetControllerProvider).triggerUpdate());
        return updateResult;
      }
    }

    return const Err(NotFoundFailure('Feeding log not found'));
  }

  /// Saves notes onto a feed that is still open, as the parent types, so
  /// they survive a Stop from the Home timer card (which passes no notes).
  /// Only the notes column is written. Empty text clears the notes.
  Future<Result<void>> saveFeedNotes(String logId, String notes) =>
      ref
          .read(feedingRepositoryProvider)
          .updateNotes(logId, notes.isEmpty ? null : notes);

  Future<Result<void>> logBottleFeeding({
    required double amountMl,
    double? amountOz,
    String? notes,
  }) async {
    final baby = ref.read(activeBabyProvider).value;
    if (baby == null) return const Err(NotFoundFailure('No active baby'));

    final now = DateTime.now();
    final log = FeedingLogEntity(
      id: _uuid.v4(),
      babyId: baby.id,
      type: FeedingType.bottle,
      startTime: now,
      amountMl: amountMl,
      amountOz: amountOz,
      notes: notes,
      createdAt: now,
      modifiedAt: now,
    );

    final repo = ref.read(feedingRepositoryProvider);
    final result = await repo.createFeeding(log);
    if (result is Success) {
      unawaited(ref.read(homeWidgetControllerProvider).triggerUpdate());
    }
    return result;
  }

  Future<Result<void>> logSolidFeeding({String? notes}) async {
    final baby = ref.read(activeBabyProvider).value;
    if (baby == null) return const Err(NotFoundFailure('No active baby'));

    final now = DateTime.now();
    final log = FeedingLogEntity(
      id: _uuid.v4(),
      babyId: baby.id,
      type: FeedingType.solid,
      startTime: now,
      notes: notes,
      createdAt: now,
      modifiedAt: now,
    );

    final repo = ref.read(feedingRepositoryProvider);
    final result = await repo.createFeeding(log);
    if (result is Success) {
      unawaited(ref.read(homeWidgetControllerProvider).triggerUpdate());
    }
    return result;
  }

  Future<Result<void>> updateLog(FeedingLogEntity log) async {
    final repo = ref.read(feedingRepositoryProvider);
    final result = await repo.updateFeeding(
        log.copyWith(modifiedAt: DateTime.now()));
    unawaited(ref.read(homeWidgetControllerProvider).triggerUpdate());
    return result;
  }

  Future<Result<void>> deleteLog(String id) async {
    final repo = ref.read(feedingRepositoryProvider);
    final result = await repo.deleteFeeding(id);
    unawaited(ref.read(homeWidgetControllerProvider).triggerUpdate());
    return result;
  }

  /// Puts back exactly the row a delete took (same id and timestamps), for
  /// the Undo offered after a deliberate delete.
  Future<Result<void>> restoreLog(FeedingLogEntity deleted) async {
    final repo = ref.read(feedingRepositoryProvider);
    final result = await repo.restoreFeeding(deleted);
    unawaited(ref.read(homeWidgetControllerProvider).triggerUpdate());
    return result;
  }

  Future<int> getTodayFeedingCount(String babyId) async {
    final repo = ref.read(feedingRepositoryProvider);
    final now = DateTime.now();
    final result = await repo.getInRange(babyId, now.startOfDay, now.endOfDay);
    return switch (result) {
      Success(value: final logs) => logs.length,
      Err() => 0,
    };
  }
}
