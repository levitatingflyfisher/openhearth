import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:peckish/core/providers/retry_policy.dart';
import 'package:peckish/core/providers/shown_value.dart';
import 'package:peckish/shared/widgets/read_failure.dart';
import 'package:peckish/shared/providers/settled_query.dart';
import 'package:uuid/uuid.dart';

import 'package:peckish/core/providers/core_providers.dart';
import 'package:peckish/features/ai/on_device/food_net.dart';
import 'package:peckish/features/ai/on_device/food_net_provider.dart';
import 'package:peckish/features/diary/domain/day_stamp.dart';
import 'package:peckish/features/diary/domain/diary_entry.dart';
import 'package:peckish/features/diary/presentation/day_format.dart';
import 'package:peckish/features/diary/presentation/portion_picker.dart';
import 'package:peckish/features/diary/presentation/regulars_rail.dart';
import 'package:peckish/features/food/domain/custom_food.dart';
import 'package:peckish/features/food/domain/macro_set.dart';
import 'package:peckish/features/food/domain/usda_food.dart';
import 'package:peckish/shared/theme/app_colors.dart';
import 'package:peckish/shared/theme/app_spacing.dart';
import 'package:peckish/shared/widgets/input_modal.dart';
import 'package:peckish/shared/widgets/num_field.dart';

/// The + sheet: offline search over the bundled spine + custom foods, the
/// staples list, and saved meals — pure find-and-relog. Pass [day] to feed
/// a PAST day: every way in is offered there too, and the sheet says which
/// day it's feeding.
///
/// v0.3/#184 lived with a compromise here: the ways IN (Quick add, Scan,
/// Type a barcode, Guess it) sat above the regulars, at the far end of a
/// one-handed reach. `speed_dial_fab.dart` resolves that instead of
/// fighting it — those routes live on the dial now, reachable in the thumb
/// zone without opening this sheet at all, so the sheet itself can go back
/// to being exactly what its name says: a way to FIND a food.
Future<void> showAddSheet(BuildContext context, {String? day}) =>
    showInputSheet<void>(context, builder: (_) => _AddSheet(day: day));

class _AddSheet extends ConsumerStatefulWidget {
  const _AddSheet({this.day});

  /// Null = today; otherwise the past day this sheet feeds.
  final String? day;

  @override
  ConsumerState<_AddSheet> createState() => _AddSheetState();
}

/// How long the search field stays quiet after the last keystroke before
/// the query actually runs — long enough that fast typing costs one query
/// instead of one per key, short enough to still feel instant.
const _searchDebounce = Duration(milliseconds: 250);

class _AddSheetState extends ConsumerState<_AddSheet> {
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  /// Keystrokes land in [_queryProvider] debounced. Clearing the field takes
  /// effect immediately (straight back to the staples, no lag); everything
  /// else waits out the quiet period.
  void _onChanged(String q) {
    _debounce?.cancel();
    if (q.trim().isEmpty) {
      ref.read(_queryProvider.notifier).set('');
      return;
    }
    _debounce = Timer(_searchDebounce, () {
      if (mounted) ref.read(_queryProvider.notifier).set(q);
    });
  }

  @override
  Widget build(BuildContext context) {
    final query = ref.watch(_queryProvider);
    // Watched from the sheet itself — not from _Results — so the customs
    // cache lives exactly as long as one sheet open: read the table once,
    // then filter in memory on every keystroke.
    ref.watch(_customsProvider);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      builder: (context, scroll) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg, AppSpacing.sm, AppSpacing.sm, AppSpacing.lg),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    // Deliberately NOT autofocused. The sheet's first
                    // screenful is taps — your regulars, quick add, the
                    // scanner — and a keyboard that arrives uninvited
                    // covers exactly that. Search is for the food you do
                    // NOT already have a row for; reaching it costs one
                    // tap, which is the rarer case paying the cost.
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Search foods (works offline)',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: _onChanged,
                  ),
                ),
                const SheetCloseButton(),
              ],
            ),
          ),
          Expanded(
            child: query.trim().isEmpty
                ? _IdleSheet(scroll: scroll, day: widget.day)
                : _Results(scroll: scroll, day: widget.day),
          ),
        ],
      ),
    );
  }
}

/// What the sheet shows before any search: which day it's feeding (a past
/// day only — Today names no day), the regulars, then saved meals. The
/// ways IN (Quick add, Scan, Type a code, Guess it) live on the speed-dial
/// now, not here — see `speed_dial_fab.dart`.
class _IdleSheet extends ConsumerWidget {
  const _IdleSheet({required this.scroll, this.day});

  final ScrollController scroll;
  final String? day;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final meals = ref.watch(_mealsProvider);
    if (readFailure(ref, [_mealsProvider, regularsProvider],
            title: 'Couldn’t read your foods')
        case final failed?) {
      return failed;
    }
    return ListView(
      controller: scroll,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      children: [
        if (day != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Text('Adding to ${prettyDay(day!)}',
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(color: AppColors.paprika)),
          ),
        RegularsList(day: day, onLogged: () => Navigator.of(context).pop()),
        if ((meals.shownValue ?? const []).isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Text('Saved meals',
                style: Theme.of(context).textTheme.titleMedium),
          ),
          for (final meal in meals.shownValue!)
            ListTile(
              leading: const Icon(Icons.restaurant_outlined),
              title: Text(meal.name),
              subtitle: Text(meal.totals.kcal == null
                  ? '${meal.items.length} items'
                  : '${meal.items.length} items · ${meal.totals.kcal!.round()} kcal'),
              onTap: () async {
                final stamp = dayStamp(day);
                await ref
                    .read(savedMealRepositoryProvider)
                    .logMeal(meal.id, at: stamp.at, day: stamp.day);
                if (context.mounted) Navigator.of(context).pop();
              },
            ),
        ],
      ],
    );
  }
}

final _mealsProvider = FutureProvider.autoDispose(
    (ref) => ref.watch(savedMealRepositoryProvider).getAll(),
    retry: noAutoRetry);

class _Results extends ConsumerWidget {
  const _Results({required this.scroll, this.day});

  final ScrollController scroll;
  final String? day;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spine = ref.watch(spineReadyProvider);
    final results = ref.watch(_searchProvider);
    if (spine.isLoading) {
      return const Center(child: Text('Setting the table, one moment…'));
    }
    if (readFailure(ref, [_searchProvider], title: 'Couldn’t read your foods')
        case final failed?) {
      return failed;
    }
    final customs = results.shownValue?.$1 ?? const <CustomFood>[];
    final foods = results.shownValue?.$2 ?? const <UsdaFood>[];
    if (customs.isEmpty && foods.isEmpty && !results.isLoading) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Text(
            'Nothing found. Try fewer words, or close this and Quick add '
            'it from the + menu.',
            style: Theme.of(context)
                .textTheme
                .bodyMedium
                ?.copyWith(color: AppColors.secondaryText(context)),
          ),
        ),
      );
    }
    return ListView(
      controller: scroll,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      children: [
        for (final c in customs)
          ListTile(
            leading: const Icon(Icons.home_outlined, color: AppColors.paprika),
            title: Text(c.name),
            subtitle: Text(
                '${c.servingLabel}${c.perServing.kcal == null ? '' : ' · ${c.perServing.kcal!.round()} kcal'}'),
            onTap: () => _logCustom(context, ref, c),
          ),
        for (final f in foods)
          ListTile(
            title: Text(f.name, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text(f.per100g.kcal == null
                ? 'per 100 g'
                : '${f.per100g.kcal!.round()} kcal per 100 g'),
            onTap: () => _pickPortion(context, ref, f),
          ),
      ],
    );
  }

  Future<void> _logCustom(
      BuildContext context, WidgetRef ref, CustomFood c) async {
    final stamp = dayStamp(day);
    await ref.read(diaryRepositoryProvider).log(DiaryEntry(
          id: const Uuid().v4(),
          day: stamp.day,
          at: stamp.at,
          food: FoodRef.custom(c.id),
          label: c.name,
          qty: 1,
          unitLabel: c.servingLabel,
          grams: null,
          macros: c.perServing,
          source: EntrySource.search,
          createdAt: DateTime.now(),
        ));
    if (context.mounted) Navigator.of(context).pop();
  }

  Future<void> _pickPortion(
      BuildContext context, WidgetRef ref, UsdaFood food) async {
    await showPortionPicker(context, ref, food, day: day);
    if (context.mounted) Navigator.of(context).pop();
  }
}

/// The settled (debounced) search text. Module-private and autoDispose: the
/// sheet is its only writer and watcher, so it resets to '' when the sheet
/// closes.
final _queryProvider =
    NotifierProvider.autoDispose<SettledQuery, String>(SettledQuery.new);

/// The custom-foods table, read ONCE per sheet open (the sheet state keeps
/// this alive for its whole lifetime). Per-keystroke filtering happens in
/// memory in [_searchProvider] — the table is never re-read while typing.
final _customsProvider = FutureProvider.autoDispose(
    (ref) => ref.watch(customFoodRepositoryProvider).getAll(),
    retry: noAutoRetry);

/// One evaluation per settled query. A single provider watching the query —
/// not a per-query family — so a query change reloads IN PLACE: AsyncValue
/// carries the previous results through the reload and the list never
/// flickers empty between keystrokes.
final _searchProvider = FutureProvider.autoDispose((ref) async {
  final query = ref.watch(_queryProvider);
  final needle = query.trim().toLowerCase();
  return (
    (await ref.watch(_customsProvider.future))
        .where((c) => c.name.toLowerCase().contains(needle))
        .toList(),
    await ref.watch(usdaFoodRepositoryProvider).search(query),
  );
}, retry: noAutoRetry);

/// Quick add, opened directly from the speed-dial — no sheet underneath to
/// also close. The dialog pops itself (with `true` on a real log, `false`
/// on Cancel); nothing further to do here.
Future<void> showQuickAddDialog(BuildContext context, {String? day}) =>
    showInputDialog<bool>(context, builder: (_) => _QuickAddDialog(day: day));

/// Quick add: a name plus any of the four numbers you know — every macro is
/// enterable, none is required. "Remember this food" turns the one-off line
/// into a custom food so search (and My Foods) finds it next time.
class _QuickAddDialog extends ConsumerStatefulWidget {
  const _QuickAddDialog({this.day});

  final String? day;

  @override
  ConsumerState<_QuickAddDialog> createState() => _QuickAddDialogState();
}

class _QuickAddDialogState extends ConsumerState<_QuickAddDialog> {
  final _label = TextEditingController();
  final _kcal = TextEditingController();
  final _protein = TextEditingController();
  final _carbs = TextEditingController();
  final _fat = TextEditingController();
  bool _remember = false;

  /// A double-tapped Log it must land ONE line — the second pop would
  /// otherwise cascade past the + sheet into whatever is beneath it.
  bool _saving = false;
  bool _estimated = false;

  @override
  void dispose() {
    _label.dispose();
    _kcal.dispose();
    _protein.dispose();
    _carbs.dispose();
    _fat.dispose();
    super.dispose();
  }

  void _estimateOffline(PeckishFoodNet model) {
    final name = _label.text.trim();
    if (name.isEmpty) return;
    final pred = model.predict(name);
    final m = pred.macrosPer100g;
    setState(() {
      _kcal.text = (m.kcal ?? 0).round().toString();
      _protein.text = (m.proteinG ?? 0).toStringAsFixed(1);
      _carbs.text = (m.carbG ?? 0).toStringAsFixed(1);
      _fat.text = (m.fatG ?? 0).toStringAsFixed(1);
      _estimated = true;
    });
  }

  static double? _num(TextEditingController c) => parseFlexibleDouble(c.text);

  Widget _numField(TextEditingController c, String label) =>
      NumField(controller: c, label: label);

  Future<void> _log() async {
    final name = _label.text.trim();
    if (name.isEmpty || _saving) return;
    _saving = true;
    final now = DateTime.now();
    final macros = MacroSet(
      kcal: _num(_kcal),
      proteinG: _num(_protein),
      carbG: _num(_carbs),
      fatG: _num(_fat),
    );

    var food = const FoodRef.quick();
    if (_remember) {
      final id = const Uuid().v4();
      await ref.read(customFoodRepositoryProvider).create(CustomFood(
            id: id,
            name: name,
            servingLabel: 'serving',
            perServing: macros,
            createdAt: now,
          ));
      food = FoodRef.custom(id);
    }

    final stamp = dayStamp(widget.day);
    await ref.read(diaryRepositoryProvider).log(DiaryEntry(
          id: const Uuid().v4(),
          day: stamp.day,
          at: stamp.at,
          food: food,
          label: name,
          qty: 1,
          unitLabel: 'serving',
          grams: null,
          macros: macros,
          source: EntrySource.manual,
          createdAt: now,
        ));
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final foodNet = ref.watch(foodNetProvider).value;
    return AlertDialog(
      title: const Text('Quick add'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _label,
              decoration: const InputDecoration(labelText: 'What was it?'),
              onChanged: (_) => setState(() => _estimated = false),
            ),
            if (foodNet != null) ...[
              const SizedBox(height: AppSpacing.xs),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                  label: const Text('Estimate per 100 g'),
                  onPressed: _label.text.trim().isEmpty
                      ? null
                      : () => _estimateOffline(foodNet),
                ),
              ),
              if (_estimated)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                  child: Text(
                    'Offline estimate per 100 g. Edit any number before logging.',
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: AppColors.secondaryText(context)),
                  ),
                ),
            ],
            _numField(_kcal, 'kcal'),
            _numField(_protein, 'Protein g'),
            _numField(_carbs, 'Carbs g'),
            _numField(_fat, 'Fat g'),
            const SizedBox(height: AppSpacing.sm),
            CheckboxListTile(
              value: _remember,
              onChanged: (v) => setState(() => _remember = v ?? false),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('Remember this food'),
              subtitle: const Text('Shows up in search next time'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel')),
        FilledButton(onPressed: _log, child: const Text('Log it')),
      ],
    );
  }
}
