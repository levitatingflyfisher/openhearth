/// Three-choice recall mapping for 5-Minute Focus: Forgot, Fuzzy, and Got It.
/// Maps plain human recall judgments onto study_core's FSRS and SM-2 grades
/// without exposing scheduler math or four-button jargon.
library;

import 'package:study_core/study_core.dart' as study;

/// Plain-language recall choices presented during Daily Focus reviews.
enum RecallChoice {
  /// Could not recall; schedule a lapse so it comes back right away.
  forgot,

  /// Remembered partially or with effort; tighten stability via FSRS Hard.
  fuzzy,

  /// Recalled cleanly; advance stability via FSRS Good.
  gotIt,
}

extension RecallChoiceMapping on RecallChoice {
  /// Maps this three-choice judgment onto study_core's canonical [study.Grade].
  study.Grade toGrade() => switch (this) {
    RecallChoice.forgot => study.Grade.again,
    RecallChoice.fuzzy => study.Grade.hard,
    RecallChoice.gotIt => study.Grade.good,
  };

  /// Short button label sized for one-handed 48dp+ touch targets.
  String get label => switch (this) {
    RecallChoice.forgot => 'Forgot',
    RecallChoice.fuzzy => 'Fuzzy',
    RecallChoice.gotIt => 'Got It',
  };

  /// Consequence caption naming what happens next in plain speech.
  String get caption => switch (this) {
    RecallChoice.forgot => 'See again soon',
    RecallChoice.fuzzy => 'Check back sooner',
    RecallChoice.gotIt => 'I’ve got this',
  };
}

/// Estimates a calm focus duration (1 to 5 minutes) for [dueCount] items.
int estimateFocusMinutes(int dueCount) {
  if (dueCount <= 0) return 0;
  final minutes = (dueCount * 0.45).ceil();
  return minutes.clamp(1, 5);
}

/// Human summary line for the Daily Focus card on the Courses screen.
String dailyFocusSubtitle(int dueCount) {
  final mins = estimateFocusMinutes(dueCount);
  final noun = dueCount == 1 ? 'idea' : 'ideas';
  return '$mins min · $dueCount $noun worth keeping today';
}
