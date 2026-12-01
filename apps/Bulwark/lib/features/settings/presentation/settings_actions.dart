// Destructive settings actions. Kept out of the widget so the erase path is a
// single, testable unit: wipe the tables, cancel reminders, drop any pending
// undo offer, and wait for the reactive profile stream to emit null so the
// router redirect is ready before the caller navigates to onboarding.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';

import 'package:bulwark/core/providers/core_providers.dart';
import 'package:bulwark/features/adoption/domain/profile.dart';
import 'package:bulwark/features/adoption/presentation/providers.dart';
import 'package:bulwark/features/notifications/notification_providers.dart';
import 'package:bulwark/shared/widgets/undo_host.dart';

/// What "Erase all data" did.
enum EraseOutcome {
  /// A verified safety copy is in Previous backups; restoring it undoes the
  /// erase.
  erasedWithSafetyCopy,

  /// No recovery words, so no copy could be sealed; the person agreed in a
  /// dialog that said there is no way back.
  erasedNoCopy,

  /// The safety copy failed, so nothing was erased.
  keptBecauseSnapshotFailed,
}

/// The erase, behind sanctuary_backup_ui's pre-wipe snapshot: wipe only once
/// a verified copy of the current data is in the vault, never after the copy
/// failed. With no recovery words there is no copy to take, and the wipe goes
/// ahead only if the person was told so ([promisedCopy] false): someone who
/// agreed to an erase with a safety copy did not agree to one without.
Future<EraseOutcome> eraseAfterSnapshot({
  required Future<PreWipeSnapshot> Function() snapshot,
  required Future<void> Function() wipe,
  required bool promisedCopy,
}) async {
  final snap = await snapshot();
  switch (snap.outcome) {
    case PreWipeOutcome.taken:
      await wipe();
      return EraseOutcome.erasedWithSafetyCopy;
    case PreWipeOutcome.noKey:
      if (promisedCopy) return EraseOutcome.keptBecauseSnapshotFailed;
      await wipe();
      return EraseOutcome.erasedNoCopy;
    case PreWipeOutcome.failed:
      return EraseOutcome.keptBecauseSnapshotFailed;
  }
}

/// Erase every habit, check-in, pulse, shopping state, and the profile, then
/// cancel all reminders and drop any pending Undo offer. Shell prefs (theme,
/// reminders switch) survive. Drift `.watch()` streams propagate the wipe to
/// every read model automatically.
Future<void> eraseAllData(WidgetRef ref) async {
  await ref.read(appDatabaseProvider).eraseUserData();
  ref.read(undoControllerProvider).cancel();

  // Cancel all scheduled reminders (empty plan = cancelAll). Best-effort: a
  // notification-platform failure must not abort the wipe the user asked for.
  try {
    await ref.read(notificationServiceProvider).reschedule(const []);
  } catch (_) {}

  // Wait for the reactive profile stream to emit null so the router redirect
  // sees the wiped state before the caller navigates to onboarding.
  await _waitForProfile(ref, (p) => p == null);
}

/// The `Ref`-typed hook `SanctuaryBackupConfig.onAfterRestore` runs after a
/// destructive encrypted-backup restore. Drift `.watch()` streams update all
/// adoption read models automatically; this hook cancels any pending Undo
/// offer from before the restore and replans daily reminders from the restored
/// rows.
Future<void> afterBackupRestore(Ref ref) async {
  ref.read(undoControllerProvider).cancel();
  await rescheduleNotificationsFrom(ref.read);
}

Future<void> _waitForProfile(
  WidgetRef ref,
  bool Function(Profile?) predicate,
) async {
  final current = ref.read(profileProvider);
  if (current.hasValue && predicate(current.value)) return;
  final done = Completer<void>();
  final sub = ref.listenManual<AsyncValue<Profile?>>(
    profileProvider,
    (_, next) {
      if (!done.isCompleted && next.hasValue && predicate(next.value)) {
        done.complete();
      }
    },
    fireImmediately: true,
  );
  try {
    await done.future.timeout(const Duration(seconds: 2));
  } on TimeoutException {
    // Best-effort wait; proceed if the stream did not settle in time.
  } finally {
    sub.close();
  }
}
