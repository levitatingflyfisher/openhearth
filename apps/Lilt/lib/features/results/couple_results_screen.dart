import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lilt/core/providers/repository_providers.dart';
import 'package:lilt/core/providers/retry_policy.dart';
import 'package:lilt/domain/models/name.dart';
import 'package:lilt/domain/models/name_session.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:lilt/app/theme_toggle.dart';

/// Not autoDispose, so it keeps what it read: it is in storedDataCaches
/// (lib/app/stored_data_caches.dart), which a restore and an erase reset.
final coupleResultsProvider =
    FutureProvider.family<CoupleResultsData, String>((ref, roundId) async {
  final sessionRepo = ref.watch(sessionRepositoryProvider);
  final namesRepo = ref.watch(namesRepositoryProvider);

  final couple = await sessionRepo.coupleRanking(roundId);
  final allIds = {
    for (final r in couple.rankingsA) r.id,
    for (final r in couple.rankingsB) r.id,
    for (final m in couple.matches) m.nameId,
  }.toList();
  final names = await namesRepo.getByIds(allIds);
  final nameMap = {for (final n in names) n.id: n};
  Name resolve(String id) => nameMap[id] ?? Name.fallbackFromId(id);

  return CoupleResultsData(
    sessionA: couple.sessionA,
    sessionB: couple.sessionB,
    rankingsA: [for (final r in couple.rankingsA) resolve(r.id)],
    rankingsB: [for (final r in couple.rankingsB) resolve(r.id)],
    matches: [
      for (final m in couple.matches)
        CoupleMatchEntry(
          name: resolve(m.nameId),
          rankA: m.rankA,
          rankB: m.rankB,
          harmonicMean: m.harmonicMean,
        ),
    ],
  );
}, retry: noAutoRetry);

class CoupleMatchEntry {
  final Name name;
  final int rankA;
  final int rankB;
  final double harmonicMean;
  const CoupleMatchEntry({
    required this.name,
    required this.rankA,
    required this.rankB,
    required this.harmonicMean,
  });
}

class CoupleResultsData {
  final NameSession sessionA;
  final NameSession sessionB;
  final List<Name> rankingsA;
  final List<Name> rankingsB;
  final List<CoupleMatchEntry> matches;
  const CoupleResultsData({
    required this.sessionA,
    required this.sessionB,
    required this.rankingsA,
    required this.rankingsB,
    required this.matches,
  });
}

class CoupleResultsScreen extends ConsumerWidget {
  final String roundId;

  const CoupleResultsScreen({super.key, required this.roundId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(coupleResultsProvider(roundId));

    return Scaffold(
      appBar: AppBar(
        title: const Text('Matches'),
        actions: const [OhBarActions(children: [LiltThemeToggle()])],
      ),
      body: OhPage(
        padding: EdgeInsets.zero,
        child: data.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, st) => OhErrorState.fromError(e,
              stackTrace: st,
              title: 'Couldn’t load your matches',
              icon: Icons.error_outline,
              onRetry: () => ref.invalidate(coupleResultsProvider(roundId))),
          data: (d) => _CoupleResultsBody(
            data: d,
            onOpenName: (nameId) => context.push(
                '/name/$nameId?a=${d.sessionA.id}&b=${d.sessionB.id}'),
          ),
        ),
      ),
    );
  }
}

class _CoupleResultsBody extends StatelessWidget {
  final CoupleResultsData data;
  final ValueChanged<String> onOpenName;
  const _CoupleResultsBody({required this.data, required this.onOpenName});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: _RankColumn(
            label: data.sessionA.participantLabel ?? 'Partner A',
            names: data.rankingsA,
            highlightIds: data.matches.map((m) => m.name.id).toSet(),
            onOpenName: onOpenName,
          ),
        ),
        SizedBox(
          width: 120,
          child: _MatchesColumn(
              matches: data.matches, onOpenName: onOpenName),
        ),
        Expanded(
          child: _RankColumn(
            label: data.sessionB.participantLabel ?? 'Partner B',
            names: data.rankingsB,
            highlightIds: data.matches.map((m) => m.name.id).toSet(),
            alignRight: true,
            onOpenName: onOpenName,
          ),
        ),
      ],
    );
  }
}

class _RankColumn extends StatelessWidget {
  final String label;
  final List<Name> names;
  final Set<String> highlightIds;
  final bool alignRight;
  final ValueChanged<String> onOpenName;

  const _RankColumn({
    required this.label,
    required this.names,
    required this.highlightIds,
    required this.onOpenName,
    this.alignRight = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text(label,
              style: Theme.of(context).textTheme.labelMedium,
              textAlign: alignRight ? TextAlign.right : TextAlign.left),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            itemCount: names.length,
            itemBuilder: (_, i) {
              final name = names[i];
              final isMatch = highlightIds.contains(name.id);
              final theme = Theme.of(context);
              // The rank is printed, not implied by position alone
              // (dashboard-design-03).
              final rank = Text(
                '${i + 1}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              );
              final label = Expanded(
                child: Text(
                  name.display,
                  textAlign: alignRight ? TextAlign.right : TextAlign.left,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: isMatch ? FontWeight.w600 : FontWeight.normal,
                    color: isMatch ? theme.colorScheme.primary : null,
                  ),
                ),
              );
              return _NameRow(
                onTap: () => onOpenName(name.id),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: alignRight
                      ? [label, const SizedBox(width: 6), rank]
                      : [rank, const SizedBox(width: 6), label],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _MatchesColumn extends StatelessWidget {
  final List<CoupleMatchEntry> matches;
  final ValueChanged<String> onOpenName;
  const _MatchesColumn({required this.matches, required this.onOpenName});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      key: const Key('matches-column'),
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text('Matches',
              style: theme.textTheme.labelMedium,
              textAlign: TextAlign.center),
        ),
        if (matches.isEmpty)
          const Padding(
            padding: EdgeInsets.all(8),
            child: Text('No overlap in top 20 yet.',
                textAlign: TextAlign.center),
          )
        else
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              itemCount: matches.length,
              itemBuilder: (_, i) {
                final m = matches[i];
                // One colour for every match: the rank pair under the
                // name says how high each partner put it, which a second
                // brown with no key never did (visual-display-07).
                return _NameRow(
                  onTap: () => onOpenName(m.name.id),
                  child: Column(
                    children: [
                      Text(
                        m.name.display,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      Text(
                        'A ${m.rankA + 1} · B ${m.rankB + 1}',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

/// A tappable name row that opens Name Detail. Vertical padding brings each
/// row to ~36dp, clearing the WCAG 2.2 AA 24px target floor with room,
/// without redesigning the three-column layout.
class _NameRow extends StatelessWidget {
  final VoidCallback onTap;
  final Widget child;
  const _NameRow({required this.onTap, required this.child});

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: child,
        ),
      );
}
