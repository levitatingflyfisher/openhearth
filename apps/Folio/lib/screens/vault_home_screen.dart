import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/vault_document.dart';
import '../services/search_index.dart';
import '../state/folio_providers.dart';
import '../widgets/expiration_radar_sheet.dart';
import '../widgets/vital_cards_strip.dart';
import 'add_document_screen.dart';
import 'document_detail_screen.dart';
import 'pdf_reader_screen.dart';
import 'scan_assembler_screen.dart';
import 'settings_screen.dart';
import 'signature_screen.dart';

/// Primary Vault Home screen for OpenHearth Folio Document Vault & PDF Signer.
///
/// Designed for one-handed ergonomic reach: instant offline search bar,
/// expiration alerts banner, category filters, encrypted document cards,
/// non-expiring [OhUndoBar] for soft deletes, and centre-low primary actions.
class VaultHomeScreen extends ConsumerStatefulWidget {
  const VaultHomeScreen({super.key});

  @override
  ConsumerState<VaultHomeScreen> createState() => _VaultHomeScreenState();
}

class _VaultHomeScreenState extends ConsumerState<VaultHomeScreen> {
  final _searchController = TextEditingController();
  final _undoController = OhUndoController();

  @override
  void dispose() {
    _searchController.dispose();
    _undoController.dispose();
    super.dispose();
  }

  Future<void> _openAddDocument() async {
    final selectedCategory = ref.read(folioVaultProvider).selectedCategory;
    await Navigator.of(context).push<VaultDocument>(
      MaterialPageRoute(
        builder: (_) => AddDocumentScreen(initialCategory: selectedCategory),
      ),
    );
  }

  Future<void> _openQuickSign() async {
    await Navigator.of(context).push<VaultDocument>(
      MaterialPageRoute(builder: (_) => const SignatureScreen()),
    );
  }

  Future<void> _openScanAssembler() async {
    final selectedCategory = ref.read(folioVaultProvider).selectedCategory;
    await Navigator.of(context).push<VaultDocument>(
      MaterialPageRoute(
        builder: (_) => ScanAssemblerScreen(initialCategory: selectedCategory),
      ),
    );
  }

  Future<void> _openPdfReader(VaultDocument doc) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => PdfReaderScreen(documentId: doc.id),
      ),
    );
  }

  Future<void> _openVitalCard(VaultDocument doc, DateTime now) async {
    await showVitalCardSheet(
      context,
      document: doc,
      now: now,
      onOpenReader: () => _openPdfReader(doc),
      onOpenDetail: () => _openDocumentDetail(doc),
    );
  }

  Future<void> _openExpirationRadar(ExpirationRadarSummary radar) async {
    await showExpirationRadarSheet(
      context,
      radar: radar,
      onSelectDocument: _openDocumentDetail,
    );
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const SettingsScreen()),
    );
  }

  Future<void> _openDocumentDetail(VaultDocument doc) async {
    final result = await Navigator.of(context).push<Object?>(
      MaterialPageRoute(
        builder: (_) => DocumentDetailScreen(documentId: doc.id),
      ),
    );
    if (!mounted) return;
    if (result is DocumentDeletedResult) {
      final deleted = result.document;
      _undoController.show(
        message: 'Moved "${deleted.title}" to Recently Deleted',
        onUndo: () async {
          await ref
              .read(folioVaultProvider.notifier)
              .restoreDocument(deleted.id);
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final vaultState = ref.watch(folioVaultProvider);
    final themePref = ref.watch(folioThemeModeProvider);
    final now = ref.watch(folioClockProvider).now().toUtc();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Folio'),
        actions: [
          OhBarActions(
            children: [
              OhThemeToggle(
                value: themePref,
                onChanged: (pref) => ref
                    .read(folioThemeModeProvider.notifier)
                    .setPreference(pref),
              ),
              OhBarAction(
                icon: Icons.settings_outlined,
                label: 'Vault',
                semanticLabel: 'Vault settings and backup',
                onPressed: _openSettings,
              ),
            ],
          ),
        ],
      ),
      body: OhPage(
        child: _buildBody(context, theme, roles, vaultState, now),
      ),
      bottomSheet: OhUndoBar(controller: _undoController),
      bottomNavigationBar: vaultState.isUnlocked
          ? _ErgonomicBottomBar(
              onAddDocument: _openAddDocument,
              onScanPdf: _openScanAssembler,
              onSignForm: _openQuickSign,
            )
          : null,
    );
  }

  Widget _buildBody(
    BuildContext context,
    ThemeData theme,
    OhColorRoles roles,
    FolioVaultState vaultState,
    DateTime now,
  ) {
    if (!vaultState.isInitialized) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: OhSpacing.md),
            Text('Unlocking encrypted local vault...'),
          ],
        ),
      );
    }

    if (vaultState.error != null && !vaultState.isUnlocked) {
      return OhErrorState.fromError(
        vaultState.error!,
        title: 'Could not unlock your vault',
        message:
            'Your encrypted files are safe on this device. Try unlocking again.',
        onRetry: () => ref.read(folioVaultProvider.notifier).unlockVault(),
      );
    }

    if (!vaultState.isUnlocked) {
      return Center(
        child: Padding(
          padding: OhSpacing.insetLg,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lock_outline, size: 48, color: roles.warmth),
              const SizedBox(height: OhSpacing.md),
              Text(
                'Folio Vault Locked',
                style: theme.textTheme.headlineSmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: OhSpacing.sm),
              Text(
                'All household documents and saved signatures stay encrypted at rest on this device.',
                style: theme.textTheme.bodyMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: OhSpacing.lg),
              ElevatedButton.icon(
                key: const Key('unlock_vault_button'),
                onPressed: () =>
                    ref.read(folioVaultProvider.notifier).unlockVault(),
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(200, 52),
                ),
                icon: const Icon(Icons.lock_open_outlined),
                label: const Text('Unlock Vault'),
              ),
            ],
          ),
        ),
      );
    }

    final hits = vaultState.visibleHits;

    return ListView(
      padding: const EdgeInsets.only(
        top: OhSpacing.xs,
        bottom: OhSpacing.xl,
      ),
      children: [
        // Offline instant search field
        TextField(
          key: const Key('vault_search_field'),
          controller: _searchController,
          onChanged: (value) =>
              ref.read(folioVaultProvider.notifier).setSearchQuery(value),
          decoration: InputDecoration(
            hintText: 'Search documents, tags, or notes',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: vaultState.searchQuery.isNotEmpty
                ? IconButton(
                    tooltip: 'Clear search',
                    onPressed: () {
                      _searchController.clear();
                      ref.read(folioVaultProvider.notifier).setSearchQuery('');
                    },
                    icon: const Icon(Icons.close),
                  )
                : null,
          ),
        ),
        const SizedBox(height: OhSpacing.sm),

        // Pinned Vital Wallet Cards strip
        if (vaultState.pinnedVitalDocuments.isNotEmpty) ...[
          VitalCardsStrip(
            documents: vaultState.pinnedVitalDocuments,
            now: now,
            onCardTap: (doc) => _openVitalCard(doc, now),
          ),
          const SizedBox(height: OhSpacing.sm),
        ],

        // Upcoming expiration alerts & 30/60/90-day Expiration Radar banner
        if (vaultState.expirationAlerts.isNotEmpty ||
            !vaultState.expirationRadar.isEmpty) ...[
          _ExpirationBanner(
            alerts: vaultState.expirationAlerts,
            radar: vaultState.expirationRadar,
            filteringExpiring: vaultState.onlyExpiring,
            onToggleFilter: () => ref
                .read(folioVaultProvider.notifier)
                .toggleExpiringFilter(),
            onOpenRadar: () =>
                _openExpirationRadar(vaultState.expirationRadar),
          ),
          const SizedBox(height: OhSpacing.sm),
        ],

        // Single-row horizontal category filter strip (hidden when vault is empty)
        if (vaultState.documents.isNotEmpty) ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(right: OhSpacing.md),
            child: Row(
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: OhSpacing.xs),
                  child: _CategoryFilterPill(
                    label: 'All (${vaultState.documents.length})',
                    icon: Icons.folder_outlined,
                    selected: vaultState.selectedCategory == null &&
                        !vaultState.onlyExpiring,
                    onTap: () => ref
                        .read(folioVaultProvider.notifier)
                        .selectCategory(null),
                  ),
                ),
                for (final category in DocumentCategory.values)
                  Padding(
                    padding: const EdgeInsets.only(right: OhSpacing.xs),
                    child: _CategoryFilterPill(
                      label: category.shortLabel,
                      icon: category.icon,
                      selected: vaultState.selectedCategory == category,
                      onTap: () => ref
                          .read(folioVaultProvider.notifier)
                          .selectCategory(category),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: OhSpacing.md),
        ],

        if (vaultState.documents.isEmpty)
          _EmptyVaultCard(
            onAddDocument: _openAddDocument,
            onScanPdf: _openScanAssembler,
            onSignForm: _openQuickSign,
          )
        else if (hits.isEmpty)
          Card(
            child: Padding(
              padding: OhSpacing.insetLg,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'No matching documents',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  Text(
                    'Try another search term or switch back to all categories.',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: OhSpacing.md),
                  OutlinedButton(
                    onPressed: () {
                      _searchController.clear();
                      final notifier = ref.read(folioVaultProvider.notifier);
                      notifier.setSearchQuery('');
                      notifier.selectCategory(null);
                    },
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    child: const Text('Show All Documents'),
                  ),
                ],
              ),
            ),
          )
        else
          for (final hit in hits)
            _DocumentCard(
              hit: hit,
              now: now,
              showSnippet: vaultState.searchQuery.trim().isNotEmpty,
              onTap: () => _openDocumentDetail(hit.document),
            ),
      ],
    );
  }
}

class _ExpirationBanner extends StatelessWidget {
  const _ExpirationBanner({
    required this.alerts,
    required this.radar,
    required this.filteringExpiring,
    required this.onToggleFilter,
    required this.onOpenRadar,
  });

  final List<ExpirationAlert> alerts;
  final ExpirationRadarSummary radar;
  final bool filteringExpiring;
  final VoidCallback onToggleFilter;
  final VoidCallback onOpenRadar;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final allRadarAlerts = <ExpirationAlert>[
      ...radar.expired,
      ...radar.within30Days,
      ...radar.within60Days,
      ...radar.within90Days,
    ];
    final effectiveAlerts = alerts.isNotEmpty ? alerts : allRadarAlerts;
    if (effectiveAlerts.isEmpty) return const SizedBox.shrink();

    final hasExpired =
        effectiveAlerts.any((a) => a.urgency == ExpirationUrgency.expired);
    final first = effectiveAlerts.first;

    final bg = hasExpired ? roles.urgencySurface : roles.warningSurface;
    final fg = hasExpired ? roles.urgency : roles.warningText;
    final icon = hasExpired ? Icons.report_outlined : Icons.warning_amber_rounded;

    return Material(
      key: const Key('expiration_alert_banner'),
      color: bg,
      borderRadius: OhRadii.lg,
      child: InkWell(
        onTap: onToggleFilter,
        borderRadius: OhRadii.lg,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: OhSpacing.insetMd,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(icon, color: fg),
                    const SizedBox(width: OhSpacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            effectiveAlerts.length == 1
                                ? 'Renewal alert: ${first.document.title}'
                                : '${effectiveAlerts.length} upcoming renewal alerts',
                            style: theme.textTheme.titleMedium?.copyWith(color: fg),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${first.document.title}: ${first.summaryLabel}. '
                            '${filteringExpiring ? 'Tap to show all documents.' : 'Tap to filter.'}',
                            style: theme.textTheme.bodySmall?.copyWith(color: fg),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: OhSpacing.xs),
                Wrap(
                  spacing: OhSpacing.xs,
                  runSpacing: OhSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      key: const Key('open_expiration_radar_button'),
                      onPressed: onOpenRadar,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: fg,
                        side: BorderSide(color: fg.withValues(alpha: 0.45)),
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(Icons.radar_outlined, size: 18),
                      label: Text('30/60/90d Radar (${radar.totalCount})'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CategoryFilterPill extends StatelessWidget {
  const _CategoryFilterPill({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final selectedBg =
        isDark ? OhColors.darkSurfaceElevated : OhColors.hearth100;
    final selectedFg = isDark ? OhColors.hearth300 : OhColors.hearth700;

    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected ? selectedBg : theme.colorScheme.surface,
        borderRadius: OhRadii.full,
        child: InkWell(
          onTap: onTap,
          borderRadius: OhRadii.full,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: OhRadii.full,
                border: Border.all(
                  color: selected ? roles.warmth : roles.controlBorder,
                  width: selected ? 2 : 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    selected ? Icons.check : icon,
                    size: 16,
                    color: selected ? selectedFg : roles.icon,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: selected ? selectedFg : roles.textPrimary,
                      fontWeight: selected ? FontWeight.w600 : null,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DocumentCard extends StatelessWidget {
  const _DocumentCard({
    required this.hit,
    required this.now,
    required this.showSnippet,
    required this.onTap,
  });

  final SearchHit hit;
  final DateTime now;
  final bool showSnippet;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final doc = hit.document;
    final alert = doc.expirationAlert(now);

    return Card(
      margin: const EdgeInsets.only(bottom: OhSpacing.sm),
      child: InkWell(
        onTap: onTap,
        borderRadius: OhRadii.lg,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 72),
          child: Padding(
            padding: OhSpacing.insetMd,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(doc.category.icon, color: roles.icon),
                    const SizedBox(width: OhSpacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            doc.title,
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            doc.category.label,
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right, color: roles.icon),
                  ],
                ),
                if (showSnippet && hit.snippet.isNotEmpty) ...[
                  const SizedBox(height: OhSpacing.xs),
                  Text(
                    hit.snippet,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: OhSpacing.sm),
                Wrap(
                  spacing: OhSpacing.xs,
                  runSpacing: OhSpacing.xs,
                  children: [
                    _TinyBadge(
                      icon: Icons.lock_outline,
                      label: 'Encrypted',
                      foreground: roles.success,
                      background: roles.successSurface,
                    ),
                    if (doc.isPinnedVital)
                      _TinyBadge(
                        icon: Icons.credit_card_outlined,
                        label: 'Vital Card',
                        foreground: roles.warmth,
                        background: theme.colorScheme.surfaceContainerHighest,
                      ),
                    if (doc.isSigned)
                      _TinyBadge(
                        icon: Icons.verified_outlined,
                        label: doc.signedRevisions.length > 1
                            ? 'Signed (${doc.signedRevisions.length} revs)'
                            : 'Signed',
                        foreground: theme.brightness == Brightness.dark
                            ? OhColors.hearth300
                            : OhColors.hearth700,
                        background: theme.brightness == Brightness.dark
                            ? OhColors.darkSurfaceElevated
                            : OhColors.hearth100,
                      ),
                    if (alert != null && alert.urgency != ExpirationUrgency.valid)
                      _TinyBadge(
                        icon: alert.urgency == ExpirationUrgency.expired
                            ? Icons.report_outlined
                            : Icons.schedule_outlined,
                        label: alert.summaryLabel,
                        foreground: alert.urgency == ExpirationUrgency.expired
                            ? roles.urgency
                            : roles.warningText,
                        background: alert.urgency == ExpirationUrgency.expired
                            ? roles.urgencySurface
                            : roles.warningSurface,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TinyBadge extends StatelessWidget {
  const _TinyBadge({
    required this.icon,
    required this.label,
    required this.foreground,
    required this.background,
  });

  final IconData icon;
  final String label;
  final Color foreground;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: OhRadii.full,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: foreground),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: foreground,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyVaultCard extends StatelessWidget {
  const _EmptyVaultCard({
    required this.onAddDocument,
    required this.onScanPdf,
    required this.onSignForm,
  });

  final VoidCallback onAddDocument;
  final VoidCallback onScanPdf;
  final VoidCallback onSignForm;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    return Card(
      child: Padding(
        padding: OhSpacing.insetLg,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(Icons.folder_special_outlined, size: 40, color: roles.warmth),
            const SizedBox(height: OhSpacing.md),
            Text(
              'Your local household vault is ready',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: OhSpacing.xs),
            Text(
              'Store passports, tax returns, insurance policies, and medical records encrypted on this device, assemble multi-page scans, or sign a PDF completely offline.',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: OhSpacing.md),
            ElevatedButton.icon(
              onPressed: onAddDocument,
              style: ElevatedButton.styleFrom(
                minimumSize: const Size(double.infinity, 48),
              ),
              icon: const Icon(Icons.add),
              label: const Text('Add First Document'),
            ),
            const SizedBox(height: OhSpacing.sm),
            OutlinedButton.icon(
              onPressed: onScanPdf,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(double.infinity, 48),
              ),
              icon: const Icon(Icons.document_scanner_outlined),
              label: const Text('Scan & Assemble Multi-Page PDF'),
            ),
            const SizedBox(height: OhSpacing.sm),
            OutlinedButton.icon(
              onPressed: onSignForm,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(double.infinity, 48),
              ),
              icon: const Icon(Icons.draw_outlined),
              label: const Text('Sign a Form Offline'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Centre-low ergonomic action dock reachable without re-gripping.
class _ErgonomicBottomBar extends StatelessWidget {
  const _ErgonomicBottomBar({
    required this.onAddDocument,
    required this.onScanPdf,
    required this.onSignForm,
  });

  final VoidCallback onAddDocument;
  final VoidCallback onScanPdf;
  final VoidCallback onSignForm;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.scaffoldBackgroundColor,
      elevation: 2,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            OhSpacing.md,
            OhSpacing.sm,
            OhSpacing.md,
            OhSpacing.sm,
          ),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: OhPage.phoneMaxWidth),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final textScale =
                      MediaQuery.textScalerOf(context).scale(14) / 14.0;
                  final singleRowFits =
                      constraints.maxWidth >= 352 * textScale;
                  final secondaryRowFits =
                      constraints.maxWidth >= 240 * textScale;
                  final compactOutlinedStyle = OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 52),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                  );
                  final compactElevatedStyle = ElevatedButton.styleFrom(
                    minimumSize: const Size(48, 52),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                  );

                  if (singleRowFits) {
                    return Row(
                      children: [
                        OutlinedButton.icon(
                          key: const Key('home_scan_pdf_button'),
                          onPressed: onScanPdf,
                          style: compactOutlinedStyle,
                          icon: const Icon(
                            Icons.document_scanner_outlined,
                            size: 18,
                          ),
                          label: const Text(
                            'Scan',
                            maxLines: 1,
                            softWrap: false,
                          ),
                        ),
                        const SizedBox(width: OhSpacing.xs),
                        OutlinedButton.icon(
                          key: const Key('home_sign_form_button'),
                          onPressed: onSignForm,
                          style: compactOutlinedStyle,
                          icon: const Icon(Icons.draw_outlined, size: 18),
                          label: const Text(
                            'Sign',
                            maxLines: 1,
                            softWrap: false,
                          ),
                        ),
                        const SizedBox(width: OhSpacing.xs),
                        Expanded(
                          child: ElevatedButton.icon(
                            key: const Key('home_add_document_button'),
                            onPressed: onAddDocument,
                            style: compactElevatedStyle,
                            icon: const Icon(Icons.add, size: 18),
                            label: const Text(
                              'Add Document',
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    );
                  }

                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ElevatedButton.icon(
                        key: const Key('home_add_document_button'),
                        onPressed: onAddDocument,
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size(double.infinity, 48),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                        ),
                        icon: const Icon(Icons.add),
                        label: const Text('Add Document'),
                      ),
                      const SizedBox(height: OhSpacing.xs),
                      if (secondaryRowFits)
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                key: const Key('home_scan_pdf_button'),
                                onPressed: onScanPdf,
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(48, 48),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                ),
                                icon: const Icon(
                                  Icons.document_scanner_outlined,
                                  size: 18,
                                ),
                                label: const Text(
                                  'Scan PDF',
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            const SizedBox(width: OhSpacing.xs),
                            Expanded(
                              child: OutlinedButton.icon(
                                key: const Key('home_sign_form_button'),
                                onPressed: onSignForm,
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(48, 48),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                ),
                                icon: const Icon(Icons.draw_outlined, size: 18),
                                label: const Text(
                                  'Sign Form',
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ],
                        )
                      else
                        Wrap(
                          spacing: OhSpacing.xs,
                          runSpacing: OhSpacing.xs,
                          children: [
                            OutlinedButton.icon(
                              key: const Key('home_scan_pdf_button'),
                              onPressed: onScanPdf,
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                              icon: const Icon(Icons.document_scanner_outlined),
                              label: const Text('Scan PDF'),
                            ),
                            OutlinedButton.icon(
                              key: const Key('home_sign_form_button'),
                              onPressed: onSignForm,
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                              icon: const Icon(Icons.draw_outlined),
                              label: const Text('Sign Form'),
                            ),
                          ],
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
