import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lilt/core/providers/repository_providers.dart';
import 'package:lilt/core/providers/retry_policy.dart';
import 'package:lilt/domain/models/name_session.dart';
import 'package:lilt/features/move/move_page.dart';
import 'package:sanctuary_backup_ui/sanctuary_backup_ui.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:lilt/app/theme_toggle.dart';

/// Reactive stream of all live sessions (most-recent first) backed by Drift
/// `.watch()`, so completions, clears, restores, and backups propagate
/// automatically without manual cache invalidation.
final allSessionsProvider = StreamProvider<List<NameSession>>((ref) {
  return ref.watch(sessionRepositoryProvider).watchAllSessions();
}, retry: noAutoRetry);

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sessions = ref.watch(allSessionsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Lilt'),
        actions: [
          OhBarActions(children: [
            OhBarAction(
              icon: Icons.list_alt_outlined,
              label: 'Shortlist',
              onPressed: () => context.push('/shortlist'),
            ),
            const LiltThemeToggle(),
          ]),
        ],
      ),
      body: OhPage(
        padding: EdgeInsets.zero,
        child: sessions.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, st) => OhErrorState.fromError(e,
              stackTrace: st,
              title: 'Couldn’t load your sessions',
              icon: Icons.error_outline,
              onRetry: () => ref.invalidate(allSessionsProvider)),
          data: (all) => _HomeBody(sessions: all),
        ),
      ),
    );
  }
}

class _HomeBody extends StatelessWidget {
  final List<NameSession> sessions;
  const _HomeBody({required this.sessions});

  @override
  Widget build(BuildContext context) {
    final byRound = <String, List<NameSession>>{};
    for (final s in sessions) {
      byRound.putIfAbsent(s.roundId, () => []).add(s);
    }

    final incomplete = <(NameSession, NameSession?)>[];
    final couples = <(NameSession, NameSession)>[];
    final soloComplete = <(NameSession, NameSession?)>[];

    for (final peers in byRound.values) {
      if (peers.length == 2) {
        final ordered = List<NameSession>.of(peers)
          ..sort((x, y) {
            final byTime = x.createdAt.compareTo(y.createdAt);
            return byTime != 0 ? byTime : x.id.compareTo(y.id);
          });
        final a = ordered.firstWhere(
          (s) => s.participantLabel == 'Partner A',
          orElse: () => ordered.first,
        );
        final b = ordered.firstWhere((s) => s.id != a.id);

        if (a.isComplete && b.isComplete) {
          couples.add((a, b));
        } else {
          for (final (s, other) in [(a, b), (b, a)]) {
            if (!s.isComplete) {
              incomplete.add((s, other));
            } else {
              soloComplete.add((s, other));
            }
          }
        }
      } else {
        for (final s in peers) {
          if (!s.isComplete) {
            incomplete.add((s, null));
          } else {
            soloComplete.add((s, null));
          }
        }
      }
    }

    incomplete.sort((x, y) => y.$1.createdAt.compareTo(x.$1.createdAt));
    couples.sort((x, y) => y.$2.createdAt.compareTo(x.$2.createdAt));
    soloComplete.sort((x, y) => y.$1.createdAt.compareTo(x.$1.createdAt));

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // On the web, an empty browser at the new address offers the way
          // back to the old one (OhMovedHereOffer).
          const MovedHereOfferSlot(),
          if (incomplete.isNotEmpty) ...[
            Text('In Progress', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            for (final (session, partner) in incomplete)
              _SessionTile(session: session, partner: partner),
            const SizedBox(height: 24),
          ],
          if (couples.isNotEmpty || soloComplete.isNotEmpty) ...[
            Text('Completed', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            for (final (a, b) in couples) _CompletedCoupleTile(a: a, b: b),
            for (final (session, partner) in soloComplete)
              _SessionTile(
                session: session,
                partner: partner,
                lockedUntil: _lockedUntil(session, partner),
              ),
            const SizedBox(height: 24),
          ],
          FilledButton.icon(
            icon: const Icon(Icons.add),
            label: const Text('New Session'),
            onPressed: () => context.push('/pool-config'),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            icon: const Icon(Icons.people_outline),
            label: const Text('Same-device two-player'),
            onPressed: () => context.push('/pool-config?couple=1'),
          ),
          // First-run ruling: the task comes first; unfinished backup setup
          // waits here as a dismissible line (no space once done/dismissed).
          const SizedBox(height: 16),
          const BackupSetupReminder(),
          const SizedBox(height: 8),
          // Settings is a rare stop, so it waits below the task instead of
          // taking bar space from the app's name, the Shortlist and the
          // theme switch (three labelled actions do not fit a 360dp bar).
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              icon: const Icon(Icons.settings_outlined),
              label: const Text('Settings'),
              onPressed: () => context.push('/settings'),
            ),
          ),
        ],
      ),
    );
  }
}

/// The partner whose unfinished ranking keeps [s]'s results closed (the
/// peeking lock the `/results/solo` guard enforces), or null if none.
NameSession? _lockedUntil(NameSession s, NameSession? partner) {
  if (!s.resultsLocked || partner == null || partner.isComplete) return null;
  return partner;
}

class _SessionTile extends ConsumerWidget {
  final NameSession session;
  final NameSession? partner;
  final NameSession? lockedUntil;
  const _SessionTile({
    required this.session,
    this.partner,
    this.lockedUntil,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final label = session.participantLabel ?? 'Solo';
    final waitingOn = lockedUntil;
    if (waitingOn != null) {
      final partnerName = waitingOn.participantLabel ?? 'your partner';
      // Not a link: the results route would refuse it. Say why, and offer
      // the way out for a partner who never finishes.
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${session.poolSize} names · Locked until '
                '$partnerName finishes'),
            TextButton(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: () => _confirmEndPairing(context, ref, partnerName),
              child: const Text('End pairing'),
            ),
          ],
        ),
        trailing: const Icon(Icons.lock_outline),
      );
    }
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      subtitle: Text('${session.poolSize} names · '
          '${session.isComplete ? 'Complete' : 'In progress'}'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.push(session.isComplete
          ? '/results/solo/${session.id}'
          : _resumeRoute(session, partner)),
    );
  }

  Future<void> _confirmEndPairing(
      BuildContext context, WidgetRef ref, String partnerName) async {
    // An easy tap on a list tile that gives up independence, so it asks;
    // it deletes nothing, so the confirm is neutral, not destructive.
    final confirmed = await showOhConfirm(
      context,
      title: 'End pairing?',
      message: 'Your results open now. $partnerName’s session is kept, but '
          'if they see your list before finishing, your matches will no '
          'longer be independent.',
      confirmLabel: 'End pairing',
    );
    if (!confirmed) return;
    await ref.read(sessionRepositoryProvider).endPairing(session.id);
  }
}

/// A resumed Partner B keeps the couple flow: the matchup screen needs
/// Partner A's id to offer "See Results Together" instead of a hand-off.
String _resumeRoute(NameSession s, NameSession? partner) {
  if (s.participantLabel == 'Partner B' && partner != null) {
    return '/matchup/${s.id}?partnerA=${partner.id}';
  }
  return '/matchup/${s.id}';
}

class _CompletedCoupleTile extends StatelessWidget {
  final NameSession a;
  final NameSession b;
  const _CompletedCoupleTile({required this.a, required this.b});

  @override
  Widget build(BuildContext context) => ListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Couple session'),
        subtitle: Text('${a.poolSize} names'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push('/results/couple/${a.roundId}'),
      );
}
