import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/database/app_database.dart';
import '../domain/entities/ballot.dart';
import '../domain/entities/party.dart';
import '../domain/repositories/party_repository.dart';
import '../domain/usecases/compute_approval_result.dart';
import '../domain/usecases/compute_ranked_result.dart';

/// Local-first [PartyRepository]: a party lives entirely in the on-device
/// Drift database. No account, no server — a group decides by passing the
/// phone (or, later, over an optional self-hostable relay that mirrors these
/// same rows). All voting math runs on-device via the Stage-1 usecases.
class LocalPartyRepository implements PartyRepository {
  LocalPartyRepository(this._db, {Uuid? uuid}) : _uuid = uuid ?? const Uuid();

  final AppDatabase _db;
  final Uuid _uuid;

  @override
  Future<Party> createParty({
    required String title,
    required List<PartyOption> options,
    required VotingMethod votingMethod,
    String? groupId,
    bool considered = false,
  }) async {
    final party = Party(
      id: _uuid.v4(),
      title: title,
      options: options,
      votingMethod: votingMethod,
      createdAt: DateTime.now(),
      groupId: groupId,
      considered: considered,
    );
    await _db.into(_db.parties).insert(
          PartiesCompanion.insert(
            id: party.id,
            title: party.title,
            votingMethod: party.votingMethod.name,
            options: [
              for (final o in options) {'id': o.id, 'label': o.label},
            ],
            createdAt: party.createdAt,
            groupId: Value(party.groupId),
            considered: Value(party.considered),
          ),
        );
    return party;
  }

  @override
  Future<Party?> getParty(String id) async {
    final row = await (_db.select(_db.parties)..where((t) => t.id.equals(id)))
        .getSingleOrNull();
    return row == null ? null : partyFromRow(row);
  }

  /// All locally-stored ballots for a party (validated). Used to seed remote
  /// relays and LAN hosts with votes already cast on this device.
  Future<List<Ballot>> getBallots(String partyId) async {
    final party = await getParty(partyId);
    if (party == null) return const [];
    return _ballotsForParty(party);
  }

  @override
  Future<Ballot?> getMemberBallot(String partyId, String memberId) async {
    final party = await getParty(partyId);
    if (party == null) return null;
    final rows = await (_db.select(_db.partyBallots)
          ..where(
              (t) => t.partyId.equals(partyId) & t.memberId.equals(memberId)))
        .get();
    Ballot? best;
    for (final r in rows) {
      final b = _ballotFromRow(r, party);
      if (b == null) continue;
      if (best == null || Ballot.supersedes(b, best)) {
        best = b;
      }
    }
    return best;
  }

  @override
  Future<void> submitBallot(String partyId, Ballot ballot) async {
    // Idempotent by ballot id so re-submits and sync-merges can't create
    // duplicates. Attributed (group) ballots enforce ONE ballot per member
    // using a deterministic (revision, ballotId) total order so merges
    // converge identically regardless of map iteration or arrival order.
    // Anonymous (pass-the-phone) ballots keep accumulating because several
    // voters legitimately share one device.
    await _db.transaction(() async {
      final memberId = ballot.memberId;
      if (memberId != null) {
        final existingRows = await (_db.select(_db.partyBallots)
              ..where((t) =>
                  t.partyId.equals(partyId) & t.memberId.equals(memberId)))
            .get();
        if (existingRows.isNotEmpty) {
          PartyBallotRow best = existingRows.first;
          for (final row in existingRows.skip(1)) {
            if (_rowSupersedes(row.revision, row.id, best.revision, best.id)) {
              best = row;
            }
          }
          if (!_rowSupersedes(
              ballot.revision, ballot.id, best.revision, best.id)) {
            return;
          }
          await (_db.delete(_db.partyBallots)
                ..where((t) =>
                    t.partyId.equals(partyId) & t.memberId.equals(memberId)))
              .go();
        }
        await _db.into(_db.partyBallots).insert(
              PartyBallotsCompanion.insert(
                id: ballot.id,
                partyId: partyId,
                method: ballot.method.name,
                approvals: ballot.approvals.toList(),
                ranking: ballot.ranking,
                submittedAt: DateTime.now(),
                memberId: Value(ballot.memberId),
                revision: Value(ballot.revision),
              ),
              mode: InsertMode.insertOrReplace,
            );
        return;
      }
      await _db.into(_db.partyBallots).insert(
            PartyBallotsCompanion.insert(
              id: ballot.id,
              partyId: partyId,
              method: ballot.method.name,
              approvals: ballot.approvals.toList(),
              ranking: ballot.ranking,
              submittedAt: DateTime.now(),
              memberId: Value(ballot.memberId),
              revision: Value(ballot.revision),
            ),
            mode: InsertMode.insertOrIgnore,
          );
    });
  }

  static bool _rowSupersedes(
    int candidateRev,
    String candidateId,
    int currentRev,
    String currentId,
  ) {
    if (candidateRev != currentRev) return candidateRev > currentRev;
    return candidateId.compareTo(currentId) > 0;
  }

  /// Insert a party that was created elsewhere and joined via a link, keeping
  /// its original id. Idempotent — a no-op if the party already exists locally.
  Future<void> importParty(Party party) async {
    await _db.into(_db.parties).insert(
          PartiesCompanion.insert(
            id: party.id,
            title: party.title,
            votingMethod: party.votingMethod.name,
            options: [
              for (final o in party.options) {'id': o.id, 'label': o.label},
            ],
            createdAt: party.createdAt,
            closed: Value(party.closed),
            groupId: Value(party.groupId),
            considered: Value(party.considered),
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }

  @override
  Future<void> closeParty(String partyId) async {
    await (_db.update(_db.parties)..where((t) => t.id.equals(partyId)))
        .write(const PartiesCompanion(closed: Value(true)));
  }

  @override
  Future<Object> computeResult(String partyId) async {
    final party = await getParty(partyId);
    if (party == null) {
      throw StateError('No party with id “$partyId”');
    }
    final ballots = await _ballotsForParty(party);
    switch (party.votingMethod) {
      case VotingMethod.approval:
        return const ComputeApprovalResult().call(party, ballots);
      case VotingMethod.ranked:
        return const ComputeRankedResult().call(party, ballots);
    }
  }

  /// Rebuild the [Party] entity from its stored row. Static and public so
  /// other party-feature repositories (e.g. group decision history) map rows
  /// identically instead of drifting apart.
  static Party partyFromRow(PartyRow row) => Party(
        id: row.id,
        title: row.title,
        votingMethod: _methodFromName(row.votingMethod),
        options: [
          for (final o in row.options)
            PartyOption(
              id: (o as Map)['id'] as String,
              label: o['label'] as String,
            ),
        ],
        createdAt: row.createdAt,
        closed: row.closed,
        groupId: row.groupId,
        considered: row.considered,
      );

  /// Rebuild [Ballot] entities from stored rows, routing each through its
  /// validating factory so persisted ballots are re-checked against the party.
  /// Rows that no longer validate (e.g. an option removed) are skipped rather
  /// than poisoning the tally.
  Future<List<Ballot>> _ballotsForParty(Party party) async {
    final rows = await (_db.select(_db.partyBallots)
          ..where((t) => t.partyId.equals(party.id)))
        .get();
    final ballots = <Ballot>[];
    for (final r in rows) {
      final b = _ballotFromRow(r, party);
      if (b != null) ballots.add(b);
    }
    return ballots;
  }

  Ballot? _ballotFromRow(PartyBallotRow r, Party party) {
    try {
      switch (party.votingMethod) {
        case VotingMethod.approval:
          return Ballot.approval(
            id: r.id,
            party: party,
            approvedOptionIds: r.approvals.cast<String>(),
            memberId: r.memberId,
            revision: r.revision,
          );
        case VotingMethod.ranked:
          return Ballot.ranked(
            id: r.id,
            party: party,
            rankedOptionIds: r.ranking.cast<String>(),
            memberId: r.memberId,
            revision: r.revision,
          );
      }
    } on ArgumentError {
      // Stale ballot referencing an unknown option; ignore it.
      return null;
    }
  }

  static VotingMethod _methodFromName(String name) =>
      VotingMethod.values.firstWhere(
        (m) => m.name == name,
        orElse: () => VotingMethod.approval,
      );
}
