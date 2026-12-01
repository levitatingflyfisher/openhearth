import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/receipt.dart';
import '../state/tally_providers.dart';
import 'capture_screen.dart';
import 'export_journal_sheet.dart';
import 'settings_screen.dart';

/// Primary home ledger of scanned receipts with quick search/filter,
/// monthly spend summary, and centre-low thumb-reachable actions.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  late final TextEditingController _searchController;
  final OhUndoController _undoController = OhUndoController();

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController(
      text: ref.read(receiptFilterProvider).query,
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    _undoController.dispose();
    super.dispose();
  }

  Future<void> _openCapture({Receipt? existing}) async {
    final saved = await Navigator.of(context).push<Receipt>(
      MaterialPageRoute(
        builder: (_) => CaptureScreen(existingReceipt: existing),
      ),
    );
    if (saved == null || !mounted) return;
    if (existing != null) {
      await ref.read(receiptsProvider.notifier).updateReceipt(saved);
    } else {
      await ref.read(receiptsProvider.notifier).addReceipt(saved);
    }
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const SettingsScreen()),
    );
  }

  Future<void> _deleteReceiptDeliberate(Receipt receipt) async {
    await ref.read(receiptsProvider.notifier).softDeleteReceipt(receipt.id);
    if (!mounted) return;
    _undoController.show(
      message: 'Deleted "${receipt.merchant}"',
      onUndo: () => ref
          .read(receiptsProvider.notifier)
          .restoreDeletedReceipt(receipt.id),
    );
  }

  Future<void> _removeExampleReceipts() async {
    final removed =
        await ref.read(receiptsProvider.notifier).removeExampleReceipts();
    if (!mounted || removed.isEmpty) return;
    final n = removed.length;
    _undoController.show(
      message: n == 1 ? 'Removed sample receipt' : 'Removed $n sample receipts',
      onUndo: () => ref.read(receiptsProvider.notifier).restoreReceipts(removed),
    );
  }

  Future<void> _exportPendingReceipts() async {
    final active = ref.read(activeReceiptsProvider);
    if (active.isEmpty) return;
    final unexported = active.where((r) => !r.exportedToGlean).toList();
    final targets = unexported.isNotEmpty ? unexported : active;
    await showExportJournalSheet(context, receipts: targets);
  }

  @override
  Widget build(BuildContext context) {
    final allReceipts = ref.watch(receiptsProvider);
    final storageCorruption = ref.watch(receiptStorageCorruptionProvider);
    final activeReceipts = computeActiveReceipts(allReceipts);
    final filter = ref.watch(receiptFilterProvider);
    final receipts = computeFilteredReceipts(activeReceipts, filter);
    final summary = computeMonthlySpendSummary(
      activeReceipts,
      ref.watch(clockProvider)(),
    );
    final activeCount = activeReceipts.length;
    final exampleCount =
        activeReceipts.where((r) => r.isExampleOrLegacySample).length;
    final themePref = ref.watch(themeModePreferenceProvider);
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Tally'),
        actions: [
          OhBarActions(
            children: [
              OhThemeToggle(
                value: themePref,
                onChanged: (pref) => ref
                    .read(themeModePreferenceProvider.notifier)
                    .setPreference(pref),
              ),
              OhBarAction(
                icon: Icons.settings_outlined,
                label: 'Settings',
                onPressed: _openSettings,
              ),
            ],
          ),
        ],
      ),
      body: OhPage(
        child: ListView(
          padding: const EdgeInsets.only(
            top: OhSpacing.xs,
            bottom: OhSpacing.xl,
          ),
          children: [
            if (storageCorruption != null) ...[
              Card(
                key: const Key('storage_corruption_banner'),
                color: roles.urgencySurface,
                child: Padding(
                  padding: const EdgeInsets.all(OhSpacing.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.error_outline, color: roles.urgency),
                          const SizedBox(width: OhSpacing.sm),
                          Expanded(
                            child: Text(
                              'Receipt ledger needs recovery',
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: roles.urgency,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: OhSpacing.xs),
                      Text(
                        'Your local receipt file could not be read and was safely quarantined so nothing was overwritten. Restore an encrypted backup in Settings, or start a fresh ledger.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: roles.urgency,
                        ),
                      ),
                      const SizedBox(height: OhSpacing.sm),
                      Wrap(
                        spacing: OhSpacing.sm,
                        runSpacing: OhSpacing.xs,
                        children: [
                          OutlinedButton.icon(
                            key: const Key('corruption_open_settings_button'),
                            onPressed: _openSettings,
                            icon: const Icon(Icons.settings_backup_restore),
                            label: const Text('Backup settings'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: roles.urgency,
                              side: BorderSide(color: roles.urgency),
                              minimumSize: const Size(48, 48),
                            ),
                          ),
                          TextButton.icon(
                            key: const Key('corruption_reset_ledger_button'),
                            onPressed: () => ref
                                .read(receiptsProvider.notifier)
                                .acknowledgeCorruptionAndReset(),
                            icon: const Icon(Icons.restart_alt),
                            label: const Text('Start fresh ledger'),
                            style: TextButton.styleFrom(
                              foregroundColor: roles.urgency,
                              minimumSize: const Size(48, 48),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: OhSpacing.md),
            ],
            _MonthlySummaryCard(summary: summary),
            const SizedBox(height: OhSpacing.md),
            TextField(
              key: const Key('home_search_field'),
              controller: _searchController,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: 'Search store, item, or category',
                suffixIcon: filter.query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        onPressed: () {
                          _searchController.clear();
                          ref.read(receiptFilterProvider.notifier).setQuery('');
                        },
                        icon: const Icon(Icons.close),
                      ),
              ),
              onChanged: (value) =>
                  ref.read(receiptFilterProvider.notifier).setQuery(value),
            ),
            if (activeCount > 0) ...[
              const SizedBox(height: OhSpacing.sm),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.only(right: OhSpacing.md),
                child: Row(
                  children: [
                    for (final status in ExportStatusFilter.values)
                      Padding(
                        padding: const EdgeInsets.only(right: OhSpacing.xs),
                        child: _FilterButton(
                          label: status.label,
                          selected: filter.exportFilter == status,
                          onPressed: () => ref
                              .read(receiptFilterProvider.notifier)
                              .setExportFilter(status),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: OhSpacing.xs),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.only(right: OhSpacing.md),
                child: Row(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: OhSpacing.xs),
                      child: _FilterButton(
                        label: 'All categories',
                        selected: filter.category == null,
                        onPressed: () => ref
                            .read(receiptFilterProvider.notifier)
                            .setCategory(null),
                      ),
                    ),
                    for (final cat in ExpenseCategories.selectable.take(5))
                      Padding(
                        padding: const EdgeInsets.only(right: OhSpacing.xs),
                        child: _FilterButton(
                          label: ExpenseCategories.shortLabel(cat),
                          selected: filter.category == cat,
                          onPressed: () => ref
                              .read(receiptFilterProvider.notifier)
                              .setCategory(
                                filter.category == cat ? null : cat,
                              ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            if (exampleCount > 0) ...[
              const SizedBox(height: OhSpacing.sm),
              Card(
                key: const Key('remove_example_receipts_banner'),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: OhSpacing.md,
                    vertical: OhSpacing.sm,
                  ),
                  child: Wrap(
                    spacing: OhSpacing.sm,
                    runSpacing: OhSpacing.xs,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        exampleCount == 1
                            ? '1 sample receipt in ledger'
                            : '$exampleCount sample receipts in ledger',
                        style: theme.textTheme.bodyMedium,
                      ),
                      TextButton.icon(
                        key: const Key('remove_example_receipts_button'),
                        onPressed: _removeExampleReceipts,
                        icon: const Icon(Icons.cleaning_services_outlined,
                            size: 18),
                        label: const Text('Remove sample'),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: OhSpacing.md),
            if (receipts.isEmpty)
              _EmptyLedgerState(
                hasAnyReceipts: activeCount > 0,
                onScan: () => _openCapture(),
                onClearFilters: () {
                  _searchController.clear();
                  ref.read(receiptFilterProvider.notifier).clearAll();
                },
              )
            else
              for (final receipt in receipts)
                Padding(
                  padding: const EdgeInsets.only(bottom: OhSpacing.sm),
                  child: _ReceiptCard(
                    receipt: receipt,
                    onTap: () => _openCapture(existing: receipt),
                    onExport: () =>
                        showExportJournalSheet(context, receipts: [receipt]),
                    onDelete: () => _deleteReceiptDeliberate(receipt),
                  ),
                ),
            if (activeCount > 0) ...[
              const SizedBox(height: OhSpacing.sm),
              Text(
                'Showing ${receipts.length} of $activeCount '
                '${activeCount == 1 ? 'receipt' : 'receipts'}.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: roles.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          OhUndoBar(controller: _undoController),
          Material(
            elevation: 2,
            color: theme.colorScheme.surface,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  OhSpacing.md,
                  OhSpacing.sm,
                  OhSpacing.md,
                  OhSpacing.sm,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FilledButton.icon(
                      key: const Key('scan_receipt_primary_button'),
                      onPressed: storageCorruption != null
                          ? null
                          : () => _openCapture(),
                      icon: const Icon(Icons.receipt_long),
                      label: const Text('Scan receipt'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                      ),
                    ),
                    if (activeCount > 0) ...[
                      const SizedBox(height: OhSpacing.xs),
                      OutlinedButton.icon(
                        key: const Key('export_batch_button'),
                        onPressed: _exportPendingReceipts,
                        icon: const Icon(Icons.file_download_outlined),
                        label: Text(
                          summary.unexportedCount > 0
                              ? 'Export ${summary.unexportedCount} to Glean'
                              : 'Export journal',
                        ),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(48),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MonthlySummaryCard extends StatelessWidget {
  const _MonthlySummaryCard({required this.summary});

  final MonthlySpendSummary summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    return Card(
      key: const Key('monthly_summary_card'),
      child: Padding(
        padding: const EdgeInsets.all(OhSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              summary.monthLabel,
              style: theme.textTheme.labelMedium,
            ),
            const SizedBox(height: OhSpacing.xs),
            Text(
              formatCents(summary.totalSpendCents, currency: summary.currency),
              style: theme.textTheme.headlineMedium,
            ),
            const SizedBox(height: OhSpacing.sm),
            Wrap(
              spacing: OhSpacing.sm,
              runSpacing: OhSpacing.xs,
              children: [
                _StatusBadge(
                  icon: Icons.receipt_outlined,
                  label: summary.receiptCount == 1
                      ? '1 receipt'
                      : '${summary.receiptCount} receipts',
                  background: roles.successSurface,
                  foreground: roles.success,
                ),
                if (summary.unexportedCount > 0)
                  _StatusBadge(
                    icon: Icons.upload_file_outlined,
                    label: '${summary.unexportedCount} to export',
                    background: roles.warningSurface,
                    foreground: roles.warningText,
                    iconColor: roles.warningIcon,
                  ),
                if (summary.mismatchCount > 0)
                  _StatusBadge(
                    icon: Icons.warning_amber_rounded,
                    label: '${summary.mismatchCount} math check',
                    background: roles.urgencySurface,
                    foreground: roles.urgency,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ReceiptCard extends StatelessWidget {
  const _ReceiptCard({
    required this.receipt,
    required this.onTap,
    required this.onExport,
    required this.onDelete,
  });

  final Receipt receipt;
  final VoidCallback onTap;
  final VoidCallback onExport;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final dateStr =
        '${receipt.date.year}-${receipt.date.month.toString().padLeft(2, '0')}-${receipt.date.day.toString().padLeft(2, '0')}';

    return Card(
      child: InkWell(
        borderRadius: OhRadii.lg,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(OhSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          receipt.merchant,
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$dateStr - ${receipt.lineItems.length} '
                          '${receipt.lineItems.length == 1 ? 'item' : 'items'}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: OhSpacing.sm),
                  Text(
                    formatCents(receipt.totalCents, currency: receipt.currency),
                    style: theme.textTheme.titleMedium,
                  ),
                ],
              ),
              const SizedBox(height: OhSpacing.sm),
              Wrap(
                spacing: OhSpacing.xs,
                runSpacing: OhSpacing.xs,
                children: [
                  _StatusBadge(
                    icon: Icons.label_outline,
                    label: ExpenseCategories.shortLabel(
                      receipt.primaryCategory,
                    ),
                    background: theme.brightness == Brightness.dark
                        ? OhColors.darkSurfaceElevated
                        : OhColors.hearth100,
                    foreground: theme.brightness == Brightness.dark
                        ? OhColors.hearth300
                        : OhColors.hearth700,
                  ),
                  if (receipt.exportedToGlean)
                    _StatusBadge(
                      icon: Icons.check_circle_outline,
                      label: 'Exported',
                      background: roles.successSurface,
                      foreground: roles.success,
                    )
                  else
                    _StatusBadge(
                      icon: Icons.schedule_outlined,
                      label: 'Pending export',
                      background: roles.warningSurface,
                      foreground: roles.warningText,
                      iconColor: roles.warningIcon,
                    ),
                  if (receipt.isExampleOrLegacySample)
                    _StatusBadge(
                      icon: Icons.science_outlined,
                      label: 'Sample',
                      background: roles.attentionSurface,
                      foreground: roles.attention,
                    ),
                  if (receipt.hasMathDiscrepancy)
                    _StatusBadge(
                      icon: Icons.warning_amber_rounded,
                      label: 'Math check',
                      background: roles.urgencySurface,
                      foreground: roles.urgency,
                    ),
                ],
              ),
              const SizedBox(height: OhSpacing.xs),
              Wrap(
                spacing: OhSpacing.xs,
                runSpacing: OhSpacing.xs,
                children: [
                  TextButton.icon(
                    onPressed: onExport,
                    icon: const Icon(Icons.code, size: 18),
                    label: const Text('Journal'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: onDelete,
                    icon: Icon(
                      Icons.delete_outline,
                      size: 18,
                      color: roles.urgency,
                    ),
                    label: Text(
                      'Delete',
                      style: TextStyle(color: roles.urgency),
                    ),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterButton extends StatelessWidget {
  const _FilterButton({
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final roles = OhColorRoles.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final selectedBg =
        isDark ? OhColors.darkSurfaceElevated : OhColors.hearth100;
    final selectedFg = isDark ? OhColors.hearth300 : OhColors.hearth700;

    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(
          horizontal: OhSpacing.md,
          vertical: OhSpacing.xs,
        ),
        backgroundColor: selected ? selectedBg : null,
        foregroundColor: selected ? selectedFg : scheme.onSurface,
        side: BorderSide(
          color: selected ? roles.warmth : scheme.outline,
          width: selected ? 1.5 : 1.0,
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        softWrap: false,
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({
    required this.icon,
    required this.label,
    required this.background,
    required this.foreground,
    this.iconColor,
  });

  final IconData icon;
  final String label;
  final Color background;
  final Color foreground;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: OhSpacing.sm,
        vertical: OhSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: OhRadii.sm,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: iconColor ?? foreground),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(color: foreground),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyLedgerState extends StatelessWidget {
  const _EmptyLedgerState({
    required this.hasAnyReceipts,
    required this.onScan,
    required this.onClearFilters,
  });

  final bool hasAnyReceipts;
  final VoidCallback onScan;
  final VoidCallback onClearFilters;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(OhSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              hasAnyReceipts ? Icons.filter_list_off : Icons.receipt_long,
              size: 32,
              color: roles.icon,
            ),
            const SizedBox(height: OhSpacing.sm),
            Text(
              hasAnyReceipts
                  ? 'No receipts match those filters'
                  : 'No receipts scanned yet',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: OhSpacing.xs),
            Text(
              hasAnyReceipts
                  ? 'Clear search or filters to see your receipts.'
                  : 'Scan or paste a receipt to verify totals and export to Glean.',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: OhSpacing.md),
            OutlinedButton.icon(
              onPressed: hasAnyReceipts ? onClearFilters : onScan,
              icon: Icon(hasAnyReceipts ? Icons.clear_all : Icons.add),
              label: Text(
                hasAnyReceipts ? 'Clear filters' : 'Scan your first receipt',
              ),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(48, 48),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
