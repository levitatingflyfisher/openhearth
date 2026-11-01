import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:reckon/features/case/data/case_providers.dart';
import 'package:reckon/features/case/domain/entities/case.dart';
import 'package:reckon/features/case/presentation/case_detail_screen.dart';
import 'package:reckon/features/case/presentation/case_summary_screen.dart';
import 'package:reckon/features/forecasters/data/forecaster_providers.dart';
import 'package:reckon/features/outside_view/data/outside_view_providers.dart';
import 'package:reckon/features/party/data/party_providers.dart';
import 'package:reckon/features/party/domain/entities/ballot.dart';
import 'package:reckon/features/party/domain/entities/party.dart';
import 'package:reckon/features/party/domain/entities/party_draft.dart';
import 'package:reckon/features/party/domain/party_deck_codec.dart';
import 'package:reckon/features/party/domain/usecases/build_case_draft_from_party.dart';
import 'package:reckon/features/party/domain/usecases/compute_ranked_result.dart';
import 'package:reckon/features/party/presentation/party_create_screen.dart';
import 'package:reckon/features/party/presentation/party_result_screen.dart';
import 'package:reckon/features/party/sync/party_sync_providers.dart';
import 'package:reckon/features/predictions/data/prediction_providers.dart';
import 'package:reckon/shared/theme/reckon_theme.dart';

import 'presentation/party_screen_fakes.dart';

void main() {
  group('elo_engine pairwise consensus in ranked group votes', () {
    test('detects Condorcet / Ranked Pairs agreement on clear winner', () {
      final party = Party(
        id: 'p1',
        title: 'Where should we camp?',
        options: const [
          PartyOption(id: 'a', label: 'Pine Ridge'),
          PartyOption(id: 'b', label: 'Cedar Lake'),
          PartyOption(id: 'c', label: 'Red Mesa'),
        ],
        votingMethod: VotingMethod.ranked,
        createdAt: DateTime(2026, 11, 29),
      );
      final ballots = [
        Ballot.ranked(id: 'b1', party: party, rankedOptionIds: const ['a', 'b', 'c']),
        Ballot.ranked(id: 'b2', party: party, rankedOptionIds: const ['a', 'c', 'b']),
        Ballot.ranked(id: 'b3', party: party, rankedOptionIds: const ['b', 'a', 'c']),
      ];

      final res = const ComputeRankedResult().call(party, ballots);
      expect(res.winnerId, 'a');
      expect(res.pairwiseConsensus, isNotNull);
      expect(res.pairwiseConsensus!.condorcetWinnerId, 'a');
      expect(res.pairwiseConsensus!.rankedPairsOrder.first, 'a');
      expect(res.pairwiseConsensus!.agreesWithIrv, isTrue);
      expect(res.pairwiseConsensus!.pairwiseComparisonCount, 9);
    });

    test('surfaces IRV vs Condorcet divergence cleanly via elo_engine', () {
      // Classic Condorcet-IRV split:
      // 4 voters: A > B > C
      // 3 voters: C > B > A
      // 2 voters: B > C > A
      // IRV eliminates B first (2 votes) -> C wins 5-4 over A.
      // Pairwise: B beats A (5-4) and B beats C (6-3) -> B is Condorcet winner!
      final party = Party(
        id: 'p-split',
        title: 'Pick a shared project',
        options: const [
          PartyOption(id: 'a', label: 'Greenhouse'),
          PartyOption(id: 'b', label: 'Workshop'),
          PartyOption(id: 'c', label: 'Orchard'),
        ],
        votingMethod: VotingMethod.ranked,
        createdAt: DateTime(2026, 11, 29),
      );
      final ballots = [
        for (var i = 0; i < 4; i++)
          Ballot.ranked(id: 'a$i', party: party, rankedOptionIds: const ['a', 'b', 'c']),
        for (var i = 0; i < 3; i++)
          Ballot.ranked(id: 'c$i', party: party, rankedOptionIds: const ['c', 'b', 'a']),
        for (var i = 0; i < 2; i++)
          Ballot.ranked(id: 'b$i', party: party, rankedOptionIds: const ['b', 'c', 'a']),
      ];

      final res = const ComputeRankedResult().call(party, ballots);
      expect(res.winnerId, 'c');
      expect(res.pairwiseConsensus, isNotNull);
      expect(res.pairwiseConsensus!.condorcetWinnerId, 'b');
      expect(res.pairwiseConsensus!.rankedPairsOrder.first, 'b');
      expect(res.pairwiseConsensus!.agreesWithIrv, isFalse);
    });
  });

  group('Bidirectional Reckon <-> ReckonParty draft & deck codec', () {
    test('PartyDraft.fromCase carries question, options, stakes, and sourceCaseId', () {
      final decision = Case(
        id: 'c-42',
        createdAt: DateTime(2026, 11, 29),
        deadline: null,
        status: CaseStatus.open,
        question: 'Move closer to family?',
        optionA: 'Move this autumn',
        optionB: 'Stay put',
        statedCriteria: const [],
        stakes: Stakes.high,
        regretHorizon: RegretHorizon.years,
      );
      final draft = PartyDraft.fromCase(decision);
      expect(draft.title, 'Move closer to family?');
      expect(draft.options, ['Move this autumn', 'Stay put']);
      expect(draft.considered, isTrue);
      expect(draft.sourceCaseId, 'c-42');
    });

    test('BuildCaseDraftFromParty preserves top two finalists and hides sealed tallies', () {
      final party = Party(
        id: 'p-1',
        title: 'Choose summer trip',
        options: const [
          PartyOption(id: 'o0', label: 'Coast'),
          PartyOption(id: 'o1', label: 'Mountains'),
          PartyOption(id: 'o2', label: 'Desert'),
        ],
        votingMethod: VotingMethod.ranked,
        createdAt: DateTime(2026, 11, 29),
        considered: true,
        closed: true,
      );
      final ballots = [
        Ballot.ranked(id: 'b1', party: party, rankedOptionIds: const ['o2', 'o1', 'o0']),
        Ballot.ranked(id: 'b2', party: party, rankedOptionIds: const ['o2', 'o1', 'o0']),
      ];
      final result = const ComputeRankedResult().call(party, ballots);
      final draft = const BuildCaseDraftFromParty().call(party, result);

      expect(draft.question, 'Choose summer trip');
      expect(draft.optionA, 'Desert');
      expect(draft.optionB, 'Mountains');
      expect(draft.stakes, Stakes.high);
      expect(draft.statedCriteria, isNotEmpty);

      // Sealed party must never leak tally order into CaseDraft.
      final sealedParty = Party(
        id: 'p-sealed',
        title: 'Choose summer trip',
        options: party.options,
        votingMethod: VotingMethod.ranked,
        createdAt: party.createdAt,
        considered: true,
        closed: false,
      );
      final sealedDraft = const BuildCaseDraftFromParty().call(sealedParty, result);
      expect(sealedDraft.optionA, 'Coast');
      expect(sealedDraft.optionB, 'Mountains');
      expect(sealedDraft.statedCriteria, isEmpty);
    });

    test('PartyDeckBundle JSON roundtrip preserves options and guards sealed tallies', () {
      final party = Party(
        id: 'p-deck',
        title: 'Friday dinner',
        options: const [
          PartyOption(id: 'o0', label: 'Ramen'),
          PartyOption(id: 'o1', label: 'Tacos'),
          PartyOption(id: 'o2', label: 'Pizza'),
        ],
        votingMethod: VotingMethod.ranked,
        createdAt: DateTime(2026, 11, 29),
      );
      final ballots = [
        Ballot.ranked(id: 'b1', party: party, rankedOptionIds: const ['o1', 'o0', 'o2']),
      ];
      final res = const ComputeRankedResult().call(party, ballots);
      final bundle = PartyDeckBundle.fromParty(party, result: res);
      final encoded = bundle.encode();
      final decoded = PartyDeckBundle.decode(encoded);

      expect(decoded.title, 'Friday dinner');
      expect(decoded.options, ['Ramen', 'Tacos', 'Pizza']);
      expect(decoded.votingMethod, VotingMethod.ranked);
      expect(decoded.consensusWinnerLabel, 'Tacos');
      expect(decoded.ballotCount, 1);

      final draft = decoded.toPartyDraft();
      expect(draft.title, 'Friday dinner');
      expect(draft.options.length, 3);
    });
  });

  group('Widget integration: one-tap Reckon <-> ReckonParty handoff', () {
    testWidgets('CaseDetailScreen launches pre-filled PartyCreateScreen', (tester) async {
      final openCase = Case(
        id: 'c-handoff',
        createdAt: DateTime(2026, 11, 29),
        deadline: null,
        status: CaseStatus.open,
        question: 'Buy a cargo bike?',
        optionA: 'Buy electric cargo bike',
        optionB: 'Keep current sedan',
        statedCriteria: const [],
        stakes: Stakes.medium,
        regretHorizon: RegretHorizon.years,
      );

      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const CaseDetailScreen(caseId: 'c-handoff'),
          ),
          GoRoute(
            path: '/party/create',
            builder: (_, state) => PartyCreateScreen(
              initialDraft: state.extra as PartyDraft?,
            ),
          ),
        ],
      );

      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            caseByIdProvider('c-handoff').overrideWith((_) async => openCase),
            pollsForCaseProvider('c-handoff').overrideWith((_) async => const []),
            outsideViewForCaseProvider('c-handoff').overrideWith((_) async => null),
            duelForecastsForCaseProvider('c-handoff').overrideWith((_) async => const []),
            runnableForecastersProvider.overrideWith((_) async => const []),
          ],
          child: MaterialApp.router(
            theme: ReckonTheme.light(),
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final btn = find.text('Ask a group to vote');
      await tester.ensureVisible(btn);
      await tester.pumpAndSettle();
      await tester.tap(btn);
      await tester.pumpAndSettle();

      expect(find.text('Group vote'), findsOneWidget);
      expect(find.text('Buy a cargo bike?'), findsOneWidget);
      expect(find.text('Buy electric cargo bike'), findsOneWidget);
      expect(find.text('Keep current sedan'), findsOneWidget);
    });

    testWidgets('PartyResultScreen merges finalists into CaseSummaryScreen', (tester) async {
      final repo = FakePartyRepository();
      final party = await repo.createParty(
        title: 'Pick a garden bed',
        options: const [
          PartyOption(id: 'o0', label: 'Cedar raised beds'),
          PartyOption(id: 'o1', label: 'Galvanized steel'),
          PartyOption(id: 'o2', label: 'In-ground rows'),
        ],
        votingMethod: VotingMethod.ranked,
      );
      await repo.submitBallot(
        party.id,
        Ballot.ranked(
          id: 'b1',
          party: party,
          rankedOptionIds: const ['o1', 'o0', 'o2'],
        ),
      );

      CaseDraft? capturedDraft;
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => PartyResultScreen(partyId: party.id),
          ),
          GoRoute(
            path: '/case-summary',
            builder: (_, state) {
              capturedDraft = state.extra as CaseDraft?;
              return CaseSummaryScreen(draft: capturedDraft!);
            },
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            partyRepositoryProvider.overrideWithValue(repo),
            partySyncServiceProvider
                .overrideWithValue(RecordingSyncService(repo, synced: false)),
            partyIsSyncedProvider(party.id).overrideWith((_) async => false),
          ],
          child: MaterialApp.router(
            theme: ReckonTheme.light(),
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Pairwise consensus agrees with the winner.'), findsOneWidget);

      final mergeBtn = find.text('Turn this into a Reckon decision');
      await tester.ensureVisible(mergeBtn);
      await tester.tap(mergeBtn);
      await tester.pumpAndSettle();

      expect(capturedDraft, isNotNull);
      expect(capturedDraft!.question, 'Pick a garden bed');
      expect(capturedDraft!.optionA, 'Galvanized steel');
      expect(capturedDraft!.optionB, 'Cedar raised beds');
      expect(find.text('Does this look right?'), findsOneWidget);
    });
  });
}
