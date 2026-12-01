import 'package:drift/drift.dart';

import '../../../core/db/database.dart';

part 'spot_progress_dao.g.dart';

@DriftAccessor(tables: [SpotProgress])
class SpotProgressDao extends DatabaseAccessor<MantleDatabase>
    with _$SpotProgressDaoMixin {
  SpotProgressDao(super.db);

  /// Record an attempt on [questionId] for [memberId] in [curriculum].
  ///
  /// Increments [seenCount] always; increments [correctCount] only when
  /// [correct] is true. Uses a single atomic upsert so the first attempt
  /// auto-creates the row and subsequent attempts increment the counters
  /// without a separate read-then-write.
  Future<void> recordAttempt(
    String memberId,
    String questionId, {
    required bool correct,
    String curriculum = kCurriculumHouseholdCanon,
  }) async {
    await into(spotProgress).insert(
      SpotProgressCompanion.insert(
        memberId: memberId,
        curriculum: Value(curriculum),
        questionId: questionId,
        seenCount: const Value(1),
        correctCount: Value(correct ? 1 : 0),
      ),
      onConflict: DoUpdate.withExcluded(
        (old, excluded) => SpotProgressCompanion.custom(
          seenCount: old.seenCount + const Constant(1),
          correctCount: old.correctCount +
              (correct ? const Constant(1) : const Constant(0)),
        ),
      ),
    );
  }

  /// Returns spot-progress rows for [memberId], optionally scoped to
  /// [curriculum].
  Future<List<SpotProgressData>> progressForMember(
    String memberId, {
    String? curriculum,
  }) =>
      (select(spotProgress)
            ..where((t) => curriculum == null
                ? t.memberId.equals(memberId)
                : t.memberId.equals(memberId) &
                    t.curriculum.equals(curriculum)))
          .get();
}
