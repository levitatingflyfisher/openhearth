import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/vault_document.dart';

/// Opens the Visual 30/60/90-Day Expiration Radar modal sheet grouping
/// expiring household documents cleanly by urgency window.
Future<void> showExpirationRadarSheet(
  BuildContext context, {
  required ExpirationRadarSummary radar,
  required ValueChanged<VaultDocument> onSelectDocument,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetContext) => _ExpirationRadarSheetBody(
      radar: radar,
      onSelectDocument: (doc) {
        Navigator.of(sheetContext).pop();
        onSelectDocument(doc);
      },
    ),
  );
}

class _ExpirationRadarSheetBody extends StatelessWidget {
  const _ExpirationRadarSheetBody({
    required this.radar,
    required this.onSelectDocument,
  });

  final ExpirationRadarSummary radar;
  final ValueChanged<VaultDocument> onSelectDocument;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      child: SingleChildScrollView(
        key: const Key('expiration_radar_sheet'),
        padding: const EdgeInsets.fromLTRB(
          OhSpacing.md,
          OhSpacing.xs,
          OhSpacing.md,
          OhSpacing.xl,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.radar_outlined, color: roles.warmth),
                const SizedBox(width: OhSpacing.sm),
                Expanded(
                  child: Text(
                    '30 / 60 / 90-Day Expiration Radar',
                    style: theme.textTheme.titleLarge,
                  ),
                ),
              ],
            ),
            const SizedBox(height: OhSpacing.xs),
            Text(
              radar.isEmpty
                  ? 'All household documents are clear for the next 90 days.'
                  : '${radar.totalCount} ${radar.totalCount == 1 ? 'document' : 'documents'} need attention within 90 days.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: roles.textSecondary,
              ),
            ),
            const SizedBox(height: OhSpacing.md),

            // Visual 4-bucket summary chips
            Wrap(
              spacing: OhSpacing.xs,
              runSpacing: OhSpacing.xs,
              children: [
                _RadarCountChip(
                  label: 'Expired: ${radar.expired.length}',
                  foreground: roles.urgency,
                  background: roles.urgencySurface,
                ),
                _RadarCountChip(
                  label: '0-30d: ${radar.within30Days.length}',
                  foreground: roles.warningText,
                  background: roles.warningSurface,
                ),
                _RadarCountChip(
                  label: '31-60d: ${radar.within60Days.length}',
                  foreground: roles.attention,
                  background: roles.attentionSurface,
                ),
                _RadarCountChip(
                  label: '61-90d: ${radar.within90Days.length}',
                  foreground: roles.info,
                  background: theme.colorScheme.surfaceContainerHighest,
                ),
              ],
            ),

            if (!radar.isEmpty) ...[
              const SizedBox(height: OhSpacing.sm),
              // Proportional urgency distribution bar
              ClipRRect(
                borderRadius: OhRadii.full,
                child: SizedBox(
                  height: 10,
                  child: Row(
                    children: [
                      if (radar.expired.isNotEmpty)
                        Expanded(
                          flex: radar.expired.length,
                          child: Container(color: roles.urgency),
                        ),
                      if (radar.within30Days.isNotEmpty)
                        Expanded(
                          flex: radar.within30Days.length,
                          child: Container(color: roles.warningIcon),
                        ),
                      if (radar.within60Days.isNotEmpty)
                        Expanded(
                          flex: radar.within60Days.length,
                          child: Container(color: roles.attention),
                        ),
                      if (radar.within90Days.isNotEmpty)
                        Expanded(
                          flex: radar.within90Days.length,
                          child: Container(color: roles.info),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: OhSpacing.md),
            ],

            if (radar.expired.isNotEmpty)
              _RadarSection(
                title: 'Expired Now',
                icon: Icons.report_outlined,
                accentColor: roles.urgency,
                surfaceColor: roles.urgencySurface,
                alerts: radar.expired,
                onSelect: onSelectDocument,
              ),
            if (radar.within30Days.isNotEmpty)
              _RadarSection(
                title: 'Next 30 Days',
                icon: Icons.warning_amber_rounded,
                accentColor: roles.warningText,
                surfaceColor: roles.warningSurface,
                alerts: radar.within30Days,
                onSelect: onSelectDocument,
              ),
            if (radar.within60Days.isNotEmpty)
              _RadarSection(
                title: '31 to 60 Days',
                icon: Icons.schedule_outlined,
                accentColor: roles.attention,
                surfaceColor: roles.attentionSurface,
                alerts: radar.within60Days,
                onSelect: onSelectDocument,
              ),
            if (radar.within90Days.isNotEmpty)
              _RadarSection(
                title: '61 to 90 Days',
                icon: Icons.event_available_outlined,
                accentColor: roles.info,
                surfaceColor: theme.colorScheme.surfaceContainerHighest,
                alerts: radar.within90Days,
                onSelect: onSelectDocument,
              ),
          ],
        ),
      ),
    );
  }
}

class _RadarCountChip extends StatelessWidget {
  const _RadarCountChip({
    required this.label,
    required this.foreground,
    required this.background,
  });

  final String label;
  final Color foreground;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: background,
        borderRadius: OhRadii.full,
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: foreground,
            ),
      ),
    );
  }
}

class _RadarSection extends StatelessWidget {
  const _RadarSection({
    required this.title,
    required this.icon,
    required this.accentColor,
    required this.surfaceColor,
    required this.alerts,
    required this.onSelect,
  });

  final String title;
  final IconData icon;
  final Color accentColor;
  final Color surfaceColor;
  final List<ExpirationAlert> alerts;
  final ValueChanged<VaultDocument> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dateFmt = DateFormat('yyyy-MM-dd');

    return Padding(
      padding: const EdgeInsets.only(bottom: OhSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: accentColor),
              const SizedBox(width: OhSpacing.xs),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: accentColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: OhSpacing.xs),
          for (final alert in alerts)
            Card(
              margin: const EdgeInsets.only(bottom: OhSpacing.xs),
              child: InkWell(
                onTap: () => onSelect(alert.document),
                borderRadius: OhRadii.lg,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 56),
                  child: Padding(
                    padding: OhSpacing.insetMd,
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                alert.document.title,
                                style: theme.textTheme.titleSmall,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${alert.summaryLabel} | ${alert.document.expiresAt != null ? dateFmt.format(alert.document.expiresAt!.toLocal()) : ''}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: accentColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: surfaceColor,
                            borderRadius: OhRadii.full,
                          ),
                          child: Text(
                            alert.document.category.shortLabel,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: accentColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
