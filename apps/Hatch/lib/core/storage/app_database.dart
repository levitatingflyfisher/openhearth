// lib/core/storage/app_database.dart
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

import 'legacy_settings_migrator.dart';

part 'app_database.drift.dart';

// ─── Tables ───────────────────────────────────────────────────────────────────

/// One hatcher on this device (up to 4). [name] may be empty; the picker
/// shows "Hatcher N" so creating a profile never requires typing.
/// [glyphSeed] drives the egg-avatar painter deterministically;
/// [paletteIndex] rotates the critter palette so siblings' eggs differ.
class Profiles extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withDefault(const Constant(''))();
  IntColumn get glyphSeed => integer()();
  IntColumn get paletteIndex => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime()();
}

/// The append-only answer ledger. Columns mirror mastery_core's AnswerEvent
/// field-for-field so events round-trip and replay losslessly: (factA, factB)
/// is the canonical folded fact (a <= b), [direction] is AskDirection.index
/// (0 forward / 1 reversed), [kind] is EventKind.index, [rung] is Rung.index.
/// [production] must be preserved exactly: only production events may ever
/// earn automaticity credit (engine law). [atMs] preserves millisecond instant
/// precision for exact ledger replay. Row class is named AnswerEventRow so it
/// can coexist with mastery_core's AnswerEvent in one import scope.
@DataClassName('AnswerEventRow')
class AnswerEvents extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get profileId =>
      integer().references(Profiles, #id, onDelete: KeyAction.cascade)();
  IntColumn get factA => integer()();
  IntColumn get factB => integer()();
  IntColumn get direction => integer()();
  IntColumn get kind => integer()();
  IntColumn get rung => integer()();
  BoolColumn get correct => boolean()();
  IntColumn get latencyMs => integer().nullable()();
  BoolColumn get production => boolean()();
  DateTimeColumn get at => dateTime()();
  IntColumn get atMs => integer().nullable()();
}

/// Append-only ledger of strategy vignette completions per profile.
/// [afterAnswerEventId] records the highest AnswerEvents.id for this profile
/// when the vignette finished so ledger replay interleaves answer events and
/// vignette completions in exact causal order even within the same second.
class VignetteCompletions extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get profileId =>
      integer().references(Profiles, #id, onDelete: KeyAction.cascade)();
  TextColumn get family => text()();
  DateTimeColumn get completedAt => dateTime()();
  IntColumn get afterAnswerEventId =>
      integer().withDefault(const Constant(0))();
}

/// Cached MasteryEngine.snapshot() per profile, stored as its JSON encoding.
/// Rebuilt from AnswerEvents + VignetteCompletions if missing or unreadable.
class EngineSnapshots extends Table {
  IntColumn get profileId =>
      integer().references(Profiles, #id, onDelete: KeyAction.cascade)();
  TextColumn get json => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {profileId};
}

/// One profile's habitat biome and critter placement arrangement.
class Habitats extends Table {
  IntColumn get profileId =>
      integer().references(Profiles, #id, onDelete: KeyAction.cascade)();
  TextColumn get json => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {profileId};
}

/// One profile's personal-best Hatch Rush pace curve (JSON array of cumulative
/// milliseconds per hatched egg).
class RushBests extends Table {
  IntColumn get profileId =>
      integer().references(Profiles, #id, onDelete: KeyAction.cascade)();
  TextColumn get cumulativeMsJson => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {profileId};
}

/// Unreadable engine or habitat payloads set aside instead of discarded when
/// recovery rebuilds or overwrites them. Scoped to the owning profile so
/// deleting a profile cascades them cleanly.
class QuarantinedSnapshots extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get profileId =>
      integer().references(Profiles, #id, onDelete: KeyAction.cascade)();

  /// Origin table kind: `'engine'` or `'habitat'`.
  TextColumn get kind => text()();
  TextColumn get payload => text()();
  DateTimeColumn get quarantinedAt => dateTime()();
}

/// Simple key->value store strictly for device-wide preferences (sound mute etc.).
class Settings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

// ─── Database ─────────────────────────────────────────────────────────────────

@DriftDatabase(
  tables: [
    Profiles,
    AnswerEvents,
    VignetteCompletions,
    EngineSnapshots,
    Habitats,
    RushBests,
    QuarantinedSnapshots,
    Settings,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor])
    : super(
        executor ??
            driftDatabase(
              name: 'hatch',
              // Web needs to know where the sqlite3 WASM engine + drift worker
              // live (both shipped in web/); without this drift_flutter throws
              // "the `web` parameter needs to be set" at startup.
              web: DriftWebOptions(
                sqlite3Wasm: Uri.parse('sqlite3.wasm'),
                driftWorker: Uri.parse('drift_worker.js'),
              ),
            ),
      );

  @override
  int get schemaVersion => 2;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _createIndexes();
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.addColumn(answerEvents, answerEvents.atMs);
        await m.createTable(vignetteCompletions);
        await m.createTable(habitats);
        await m.createTable(rushBests);
        await m.createTable(quarantinedSnapshots);
        await _createIndexes();
        await _migrateLegacySettingsToDomainTables();
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

  Future<void> _createIndexes() async {
    // The ledger is read per-profile in event order (replay, round assembly,
    // parent heatmap, pruning all scan this way).
    await customStatement(
      'CREATE INDEX IF NOT EXISTS ix_events_profile_at '
      'ON answer_events(profile_id, at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS ix_vignettes_profile_after '
      'ON vignette_completions(profile_id, after_answer_event_id, id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS ix_quarantined_profile '
      'ON quarantined_snapshots(profile_id, quarantined_at)',
    );
  }

  /// Promotes v1 per-profile KV rows (`habitat.*`, `habitat.aside.*`,
  /// `rush.best.*`, `engine.aside.*`) out of `settings` into their typed
  /// per-profile tables and deletes the old KV rows.
  Future<void> _migrateLegacySettingsToDomainTables() async {
    final now = clock.now();
    final profileRows = await select(profiles).get();
    final validProfileIds = {for (final p in profileRows) p.id};
    final settingRows = await select(settings).get();
    final extracted = extractLegacyPerProfileSettings(
      settingRows.map((r) => (key: r.key, value: r.value)),
      validProfileIds: validProfileIds,
      fallbackAt: now,
    );

    for (final entry in extracted.habitats.entries) {
      await into(habitats).insertOnConflictUpdate(
        HabitatsCompanion.insert(
          profileId: Value(entry.key),
          json: entry.value,
          updatedAt: now,
        ),
      );
    }

    for (final entry in extracted.rushBests.entries) {
      await into(rushBests).insertOnConflictUpdate(
        RushBestsCompanion.insert(
          profileId: Value(entry.key),
          cumulativeMsJson: jsonEncode(entry.value),
          updatedAt: now,
        ),
      );
    }

    for (final item in extracted.quarantinedSnapshots) {
      await into(quarantinedSnapshots).insert(
        QuarantinedSnapshotsCompanion.insert(
          profileId: item.profileId,
          kind: item.kind,
          payload: item.payload,
          quarantinedAt: item.at,
        ),
      );
    }

    if (extracted.legacyKeys.isNotEmpty) {
      await (delete(
        settings,
      )..where((t) => t.key.isIn(extracted.legacyKeys))).go();
    }
  }
}
