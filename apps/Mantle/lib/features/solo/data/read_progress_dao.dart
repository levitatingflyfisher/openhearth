import 'package:drift/drift.dart';

import '../../../core/db/database.dart';

part 'read_progress_dao.g.dart';

@DriftAccessor(tables: [ReadProgress])
class ReadProgressDao extends DatabaseAccessor<MantleDatabase>
    with _$ReadProgressDaoMixin {
  ReadProgressDao(super.db);

  /// Record that [memberId] has read item [itemId] in [curriculum], with
  /// self-report.
  ///
  /// Inserts a new row or replaces an existing one (last-write wins per item
  /// within the given curriculum).
  Future<void> markRead(
    String memberId,
    String itemId, {
    required bool knewIt,
    String curriculum = kCurriculumHouseholdCanon,
  }) async {
    await into(readProgress).insertOnConflictUpdate(
      ReadProgressCompanion.insert(
        memberId: memberId,
        curriculum: Value(curriculum),
        itemId: itemId,
        knewIt: knewIt,
      ),
    );
  }

  /// Returns read-progress rows for [memberId], optionally scoped to
  /// [curriculum].
  Future<List<ReadProgressData>> progressForMember(
    String memberId, {
    String? curriculum,
  }) =>
      (select(readProgress)
            ..where((t) => curriculum == null
                ? t.memberId.equals(memberId)
                : t.memberId.equals(memberId) &
                    t.curriculum.equals(curriculum)))
          .get();
}
