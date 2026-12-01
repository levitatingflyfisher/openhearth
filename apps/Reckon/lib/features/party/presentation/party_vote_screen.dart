import 'package:flutter/material.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../../core/auth/auth_providers.dart';
import '../../../shared/widgets/oh_button.dart';
import '../data/party_providers.dart';
import '../domain/entities/ballot.dart';
import '../domain/entities/party.dart';
import '../sync/party_sync_providers.dart';

/// Cast one ballot for a party. This is the pass-the-phone surface: each voter
/// fills it in, submits, and hands the device on. Fully on-device — except
/// that a vote on a shared/joined party is also pushed to its relay/host, so
/// remote participants' ballots actually reach the tally.
class PartyVoteScreen extends ConsumerStatefulWidget {
  const PartyVoteScreen({super.key, required this.partyId});
  final String partyId;

  @override
  ConsumerState<PartyVoteScreen> createState() => _PartyVoteScreenState();
}

class _PartyVoteScreenState extends ConsumerState<PartyVoteScreen> {
  final _approved = <String>{};
  List<String> _rankOrder = [];
  bool _inited = false;
  bool _submitting = false;

  void _ensureInit(Party party) {
    if (_inited) return;
    _rankOrder = party.options.map((o) => o.id).toList();
    _inited = true;
  }

  bool _canSubmit(Party party) => party.votingMethod == VotingMethod.approval
      ? _approved.isNotEmpty
      : _rankOrder.isNotEmpty;

  Future<void> _submit(Party party) async {
    if (_submitting || !_canSubmit(party)) return;
    setState(() => _submitting = true);

    try {
      // Group decisions are attributed: the ballot carries this device's
      // stable ghost account id as the member id, a deterministic per-voter
      // ballot id, and a monotonic revision so re-votes overwrite cleanly.
      // One-shot parties stay anonymous with random per-vote ids.
      final memberId = party.groupId == null
          ? null
          : await ref.read(authRepositoryProvider).getOrCreateAccountId();
      final repo = ref.read(partyRepositoryProvider);
      final String id;
      final int revision;
      if (memberId != null) {
        final existing = await repo.getMemberBallot(party.id, memberId);
        id = Ballot.attributedId(party.id, memberId);
        revision = (existing?.revision ?? 0) + 1;
      } else {
        id = const Uuid().v4();
        revision = 1;
      }
      final ballot = party.votingMethod == VotingMethod.approval
          ? Ballot.approval(
              id: id,
              party: party,
              approvedOptionIds: _approved,
              memberId: memberId,
              revision: revision)
          : Ballot.ranked(
              id: id,
              party: party,
              rankedOptionIds: _rankOrder,
              memberId: memberId,
              revision: revision);

      await repo.submitBallot(party.id, ballot);
      // Synced party? Send the ballot to the relay/host too (a no-op when no
      // sync key exists). A push failure must NOT lose the vote: the local
      // store is the source of truth, so we save, warn, and move on.
      var pushed = true;
      try {
        await ref.read(partySyncServiceProvider).pushBallot(party.id, ballot);
      } catch (_) {
        pushed = false;
      }
      ref.invalidate(partyResultProvider(party.id));
      if (!mounted) return;
      if (!pushed) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              "Saved on this device. Couldn’t reach the person hosting the vote. Your "
              'vote counts here; it just may not show up remotely.'),
        ));
      }
      context.go('/party/${party.id}/result');
    } catch (e) {
      debugPrint('Reckon: sending a vote failed: $e');
      if (!mounted) return;
      setState(() => _submitting = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text("Couldn’t send your vote. ${ohFriendlyErrorMessage(e)}")));
    }
  }

  @override
  Widget build(BuildContext context) {
    final partyAsync = ref.watch(partyProvider(widget.partyId));
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Your vote')),
      body: OhPage(
        padding: EdgeInsets.zero,
        child: partyAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, st) => OhErrorState.fromError(e,
              stackTrace: st, title: "Couldn’t load this vote"),
          data: (party) {
            if (party == null) {
              return const Center(child: Text('This vote no longer exists.'));
            }
            _ensureInit(party);
            final labels = {for (final o in party.options) o.id: o.label};
  
            return Column(
              children: [
                // At large text the question and instructions can outgrow
                // the screen; they scroll in at most half of it, and the
                // ballot keeps the rest.
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(party.title, style: textTheme.headlineMedium),
                        const SizedBox(height: 8),
                        Text(
                          party.votingMethod == VotingMethod.approval
                              ? 'Tick every option you’d be happy with.'
                              : 'Drag to rank, most preferred at the top.',
                          style: textTheme.bodyMedium,
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: party.votingMethod == VotingMethod.approval
                      ? _ApprovalBallot(
                          party: party,
                          selected: _approved,
                          onToggle: (id, on) => setState(() {
                            on ? _approved.add(id) : _approved.remove(id);
                          }),
                        )
                      : ReorderableListView(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          // onReorder is kept (vs the newer onReorderItem) so the
                          // widget compiles across the supported Flutter range.
                          // ignore: deprecated_member_use
                          onReorder: (oldI, newI) => setState(() {
                            if (newI > oldI) newI -= 1;
                            final id = _rankOrder.removeAt(oldI);
                            _rankOrder.insert(newI, id);
                          }),
                          children: [
                            for (var i = 0; i < _rankOrder.length; i++)
                              ListTile(
                                key: ValueKey(_rankOrder[i]),
                                leading: CircleAvatar(child: Text('${i + 1}')),
                                title: Text(labels[_rankOrder[i]] ?? '?'),
                                trailing: const Icon(Icons.drag_handle),
                              ),
                          ],
                        ),
                ),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: OHButton(
                      label: _submitting ? 'Submitting…' : 'Submit vote',
                      expanded: true,
                      onPressed: _canSubmit(party) && !_submitting
                          ? () => _submit(party)
                          : null,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ApprovalBallot extends StatelessWidget {
  const _ApprovalBallot({
    required this.party,
    required this.selected,
    required this.onToggle,
  });

  final Party party;
  final Set<String> selected;
  final void Function(String id, bool on) onToggle;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      children: [
        for (final o in party.options)
          CheckboxListTile(
            value: selected.contains(o.id),
            onChanged: (v) => onToggle(o.id, v ?? false),
            title: Text(o.label),
          ),
      ],
    );
  }
}
