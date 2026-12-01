import 'package:drift/drift.dart';

class Babies extends Table {
  TextColumn get id => text()();
  TextColumn get name => text().withLength(min: 1, max: 100)();
  DateTimeColumn get dateOfBirth => dateTime()();
  TextColumn get gender => text().nullable()();
  TextColumn get photoPath => text().nullable()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get modifiedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

class FeedingLogs extends Table {
  TextColumn get id => text()();
  TextColumn get babyId => text().references(Babies, #id)();
  TextColumn get type => text()(); // breast, bottle, solid
  DateTimeColumn get startTime => dateTime()();
  DateTimeColumn get endTime => dateTime().nullable()();
  IntColumn get durationMinutes => integer().nullable()();
  TextColumn get side => text().nullable()(); // left, right, both
  RealColumn get amountMl => real().nullable()();
  RealColumn get amountOz => real().nullable()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get modifiedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

class SleepLogs extends Table {
  TextColumn get id => text()();
  TextColumn get babyId => text().references(Babies, #id)();
  DateTimeColumn get startTime => dateTime()();
  DateTimeColumn get endTime => dateTime().nullable()();
  IntColumn get durationMinutes => integer().nullable()();
  TextColumn get type => text()(); // nap, night
  TextColumn get location => text().nullable()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get modifiedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

class DiaperLogs extends Table {
  TextColumn get id => text()();
  TextColumn get babyId => text().references(Babies, #id)();
  DateTimeColumn get time => dateTime()();
  TextColumn get type => text()(); // wet, dirty, both, dry
  TextColumn get color => text().nullable()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get modifiedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

class GrowthRecords extends Table {
  TextColumn get id => text()();
  TextColumn get babyId => text().references(Babies, #id)();
  DateTimeColumn get measuredAt => dateTime()();
  RealColumn get weightKg => real().nullable()();
  RealColumn get heightCm => real().nullable()();
  RealColumn get headCircumferenceCm => real().nullable()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get modifiedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

class MedicineLogs extends Table {
  TextColumn get id => text()();
  TextColumn get babyId => text().references(Babies, #id)();
  TextColumn get medicineName => text()();
  RealColumn get dosage => real().nullable()();
  TextColumn get dosageUnit => text().nullable()();
  DateTimeColumn get administeredAt => dateTime()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get modifiedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

class VaccineRecords extends Table {
  TextColumn get id => text()();
  TextColumn get babyId => text().references(Babies, #id)();
  TextColumn get vaccineName => text()();
  IntColumn get doseNumber => integer().nullable()();
  DateTimeColumn get scheduledDate => dateTime().nullable()();
  DateTimeColumn get administeredDate => dateTime().nullable()();
  TextColumn get provider => text().nullable()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get modifiedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A line left for whoever takes the next shift (docs/adr/0007-household-sync.md).
/// Append-only: a correction is a new note. No foreign key on purpose: with
/// sync on, a note can arrive before (or outlive) its baby on this phone, and
/// a note whose baby is gone is simply not shown.
class HandoffNotes extends Table {
  TextColumn get id => text()();
  TextColumn get babyId => text()();
  TextColumn get body => text()();
  /// The name of the phone that wrote it ("Mei's phone").
  TextColumn get author => text().nullable()();
  DateTimeColumn get writtenAt => dateTime()();
  /// The hex op id once this note has been appended to the household sync stream.
  TextColumn get logEntryId => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Rows received from household sync before their parent baby arrived locally.
class SyncParkedRows extends Table {
  @override
  String get tableName => 'sync_parked_rows';

  TextColumn get tbl => text()();
  TextColumn get id => text()();
  TextColumn get babyId => text().nullable()();
  TextColumn get fields => text()();

  @override
  Set<Column> get primaryKey => {tbl, id};
}

/// Local deletes recorded while sync was enabled but the log could not be opened.
class SyncGapDeletes extends Table {
  @override
  String get tableName => 'sync_gap_deletes';

  TextColumn get tbl => text()();
  TextColumn get id => text()();

  @override
  Set<Column> get primaryKey => {tbl, id};
}
