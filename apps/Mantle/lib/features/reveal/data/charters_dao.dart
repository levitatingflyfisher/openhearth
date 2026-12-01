import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/db/database.dart';
import '../../../core/utils/id.dart';
import '../domain/reveal.dart';
import '../domain/throughline_namer.dart';

part 'charters_dao.g.dart';

@DriftAccessor(tables: [Charters])
class ChartersDao extends DatabaseAccessor<MantleDatabase>
    with _$ChartersDaoMixin {
  ChartersDao(super.db);

  Future<Charter> createFromReveal(
    String roundId,
    List<RevealItem> spine,
    List<RevealItem> contested,
    List<NamedThroughline> throughlines, {
    DateTime? createdAt,
    String curriculum = kCurriculumHouseholdCanon,
  }) async {
    final id = secureHexId();
    final now = createdAt ?? DateTime.now();
    await into(charters).insert(ChartersCompanion.insert(
      id: id,
      roundId: roundId,
      curriculum: Value(curriculum),
      createdAt: now,
      spineItemIds: jsonEncode(spine.map((i) => i.id).toList()),
      throughlines: jsonEncode(throughlines.map((t) => t.key).toList()),
      contestedItemIds: jsonEncode(contested.map((i) => i.id).toList()),
    ));
    return (select(charters)..where((t) => t.id.equals(id))).getSingle();
  }

  /// Persists (or updates/returns existing) a menswear Wardrobe Charter for
  /// [roundId] under [kCurriculumMenswearTutor].
  Future<Charter> upsertMenswearCharter({
    required String roundId,
    required List<RevealItem> spine,
    required List<RevealItem> contested,
    required List<String> throughlinePoles,
    DateTime? createdAt,
  }) async {
    return attachedDatabase.transaction(() async {
      final existing = await forRound(
        roundId,
        curriculum: kCurriculumMenswearTutor,
      );
      final spineJson = jsonEncode(spine.map((i) => i.id).toList());
      final throughlinesJson = jsonEncode(throughlinePoles);
      final contestedJson = jsonEncode(contested.map((i) => i.id).toList());
      if (existing != null) {
        await (update(charters)..where((t) => t.id.equals(existing.id))).write(
          ChartersCompanion(
            spineItemIds: Value(spineJson),
            throughlines: Value(throughlinesJson),
            contestedItemIds: Value(contestedJson),
          ),
        );
        return (select(charters)..where((t) => t.id.equals(existing.id)))
            .getSingle();
      }
      final id = secureHexId();
      final now = createdAt ?? DateTime.now();
      await into(charters).insert(ChartersCompanion.insert(
        id: id,
        roundId: roundId,
        curriculum: const Value(kCurriculumMenswearTutor),
        createdAt: now,
        spineItemIds: spineJson,
        throughlines: throughlinesJson,
        contestedItemIds: contestedJson,
      ));
      return (select(charters)..where((t) => t.id.equals(id))).getSingle();
    });
  }

  Future<Charter?> forRound(
    String roundId, {
    String? curriculum,
  }) async {
    final query = select(charters)
      ..where((t) => curriculum == null
          ? t.roundId.equals(roundId)
          : t.roundId.equals(roundId) & t.curriculum.equals(curriculum))
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)])
      ..limit(1);
    final rows = await query.get();
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> updateCharter({
    required String id,
    String? houseName,
    String? motto,
    Map<String, String>? bodyOverrides,
  }) async {
    await (update(charters)..where((t) => t.id.equals(id))).write(
      ChartersCompanion(
        houseName:
            houseName != null ? Value(houseName) : const Value.absent(),
        motto: motto != null ? Value(motto) : const Value.absent(),
        bodyOverrides: bodyOverrides != null
            ? Value(jsonEncode(bodyOverrides))
            : const Value.absent(),
      ),
    );
  }

  Future<Charter?> byId(String id) async {
    final rows = await (select(charters)
          ..where((t) => t.id.equals(id))
          ..limit(1))
        .get();
    return rows.isEmpty ? null : rows.first;
  }

  Future<Charter?> latest({
    String curriculum = kCurriculumHouseholdCanon,
  }) async {
    final rows = await (select(charters)
          ..where((t) => t.curriculum.equals(curriculum))
          ..orderBy([(t) => OrderingTerm.desc(t.createdAt)])
          ..limit(1))
        .get();
    return rows.isEmpty ? null : rows.first;
  }
}
