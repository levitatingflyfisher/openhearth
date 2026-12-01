import 'package:drift/drift.dart';

/// User-authored custom names stored in SQLite.
/// The read-only bundled name catalog lives in assets/data/names.json and is
/// loaded into memory at startup rather than copied into this table.
@DataClassName('CustomNameRow')
class CustomNames extends Table {
  TextColumn get id => text()(); // e.g. "cressida-f"
  TextColumn get display => text()(); // e.g. "Cressida"
  TextColumn get gender => text()(); // "m" | "f" | "n"
  TextColumn get variants => text()(); // JSON array of variant spellings

  @override
  Set<Column> get primaryKey => {id};
}

/// First-class ranking round aggregate owning shared pool configuration,
/// peeking-prevention lock state, and soft-delete lifecycle.
/// Solo rounds have one child row in [Sessions]; couple rounds have two.
@DataClassName('RankingRoundRow')
class RankingRounds extends Table {
  TextColumn get id => text()(); // UUID v4
  TextColumn get poolIds => text()(); // JSON-encoded List<String> of name IDs
  TextColumn get genderFilter => text()(); // "m" | "f" | "all"
  IntColumn get poolSize => integer()(); // 30 | 60 | 120 | custom

  /// When true, a couple round keeps each partner's results locked until both
  /// partners finish. Default true = peeking prevention on.
  BoolColumn get resultsLocked =>
      boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();

  /// Set by "Clear all sessions" (a soft delete); null for a live round.
  /// Both halves of a couple round share this timestamp atomically.
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// One ranking session per participant inside a [RankingRounds] aggregate.
/// Two rows for same-device two-player; one row for solo.
@DataClassName('SessionRow')
class Sessions extends Table {
  TextColumn get id => text()(); // UUID v4
  TextColumn get roundId =>
      text().references(RankingRounds, #id, onDelete: KeyAction.cascade)();
  TextColumn get participantLabel =>
      text().nullable()(); // "Partner A" | "Partner B" | null
  BoolColumn get isComplete =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get completedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// One row per recorded head-to-head comparison.
/// Normalized storage: EloEngine is replayed from this history on load/undo.
@DataClassName('EloMatchRow')
class EloMatchRows extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get sessionId =>
      text().references(Sessions, #id, onDelete: KeyAction.cascade)();
  TextColumn get nameIdA => text()();
  TextColumn get nameIdB => text()();
  TextColumn get outcome => text()(); // "aWins" | "bWins" | "tie" | "skip"
  DateTimeColumn get matchedAt => dateTime()();
}

/// User's saved shortlist of names under active consideration.
/// [nameId] may refer to a bundled catalog name, a row in [CustomNames], or a
/// retired catalog ID from an older backup, so it has no hard SQLite FK.
@DataClassName('ShortlistEntryRow')
class ShortlistEntries extends Table {
  TextColumn get id => text()(); // UUID v4
  TextColumn get nameId => text()();
  TextColumn get note => text().nullable()();
  DateTimeColumn get addedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}
