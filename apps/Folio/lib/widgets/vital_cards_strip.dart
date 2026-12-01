import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/vault_document.dart';

/// Top horizontal strip of pinned household Vital Wallet Cards (Passports,
/// Driver's Licenses, Health/Auto Insurance) with 1-tap card inspection.
class VitalCardsStrip extends StatelessWidget {
  const VitalCardsStrip({
    super.key,
    required this.documents,
    required this.now,
    required this.onCardTap,
  });

  final List<VaultDocument> documents;
  final DateTime now;
  final ValueChanged<VaultDocument> onCardTap;

  @override
  Widget build(BuildContext context) {
    if (documents.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    return Column(
      key: const Key('vital_cards_strip'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: OhSpacing.xs),
          child: Row(
            children: [
              Icon(Icons.credit_card_outlined, size: 18, color: roles.warmth),
              const SizedBox(width: OhSpacing.xs),
              Expanded(
                child: Text(
                  'Vital Wallet Cards',
                  style: theme.textTheme.titleSmall,
                ),
              ),
              Text(
                '${documents.length} pinned',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: roles.textSecondary,
                ),
              ),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < documents.length; i++) ...[
                _VitalWalletTile(
                  document: documents[i],
                  now: now,
                  onTap: () => onCardTap(documents[i]),
                ),
                if (i + 1 < documents.length) const SizedBox(width: OhSpacing.sm),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _VitalWalletTile extends StatelessWidget {
  const _VitalWalletTile({
    required this.document,
    required this.now,
    required this.onTap,
  });

  final VaultDocument document;
  final DateTime now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final alert = document.expirationAlert(now, warningWindowDays: 60);
    final isUrgent = alert != null &&
        (alert.urgency == ExpirationUrgency.expired ||
            alert.urgency == ExpirationUrgency.expiringSoon);

    final isDark = theme.brightness == Brightness.dark;
    final cardBg = isDark
        ? theme.colorScheme.surfaceContainerHigh
        : OhColors.linen100;

    return Semantics(
      button: true,
      label: 'Pinned vital card ${document.title}',
      child: Material(
        key: Key('vital_card_${document.id}'),
        color: cardBg,
        borderRadius: OhRadii.lg,
        child: InkWell(
          onTap: onTap,
          borderRadius: OhRadii.lg,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: 176,
              maxWidth: 236,
              minHeight: 88,
            ),
            child: Container(
              padding: OhSpacing.insetMd,
              decoration: BoxDecoration(
                borderRadius: OhRadii.lg,
                border: Border.all(
                  color: isUrgent ? roles.warningIcon : roles.controlBorder,
                  width: isUrgent ? 1.5 : 1,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(
                        document.category.icon,
                        size: 18,
                        color: roles.warmth,
                      ),
                      const SizedBox(width: OhSpacing.xs),
                      Expanded(
                        child: Text(
                          document.category.shortLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: roles.textSecondary,
                          ),
                        ),
                      ),
                      if (isUrgent)
                        Icon(
                          alert.urgency == ExpirationUrgency.expired
                              ? Icons.report_outlined
                              : Icons.schedule_outlined,
                          size: 16,
                          color: alert.urgency == ExpirationUrgency.expired
                              ? roles.urgency
                              : roles.warningIcon,
                        ),
                    ],
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  Text(
                    document.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    document.vitalNumber.isNotEmpty
                        ? document.maskedVitalNumber
                        : (document.vitalSubtitle.isNotEmpty
                            ? document.vitalSubtitle
                            : 'Tap to inspect card'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: document.vitalNumber.isNotEmpty
                          ? 'monospace'
                          : null,
                      color: roles.textSecondary,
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

/// Opens a full-screen-friendly modal sheet for a pinned Vital Wallet Card with
/// masked-by-default sensitive number, reveal toggle, and 1-tap copy.
Future<void> showVitalCardSheet(
  BuildContext context, {
  required VaultDocument document,
  required DateTime now,
  required VoidCallback onOpenReader,
  required VoidCallback onOpenDetail,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetContext) => _VitalCardSheetContent(
      document: document,
      now: now,
      onOpenReader: () {
        Navigator.of(sheetContext).pop();
        onOpenReader();
      },
      onOpenDetail: () {
        Navigator.of(sheetContext).pop();
        onOpenDetail();
      },
    ),
  );
}

class _VitalCardSheetContent extends StatefulWidget {
  const _VitalCardSheetContent({
    required this.document,
    required this.now,
    required this.onOpenReader,
    required this.onOpenDetail,
  });

  final VaultDocument document;
  final DateTime now;
  final VoidCallback onOpenReader;
  final VoidCallback onOpenDetail;

  @override
  State<_VitalCardSheetContent> createState() => _VitalCardSheetContentState();
}

class _VitalCardSheetContentState extends State<_VitalCardSheetContent> {
  bool _revealed = false;
  bool _copied = false;

  Future<void> _copyNumber() async {
    final value = widget.document.vitalNumber.trim();
    if (value.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final doc = widget.document;
    final alert = doc.expirationAlert(widget.now, warningWindowDays: 60);
    final dateFmt = DateFormat('yyyy-MM-dd');

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        OhSpacing.md,
        OhSpacing.xs,
        OhSpacing.md,
        OhSpacing.lg + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        key: const Key('vital_card_sheet'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(doc.category.icon, size: 28, color: roles.warmth),
              const SizedBox(width: OhSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(doc.title, style: theme.textTheme.headlineSmall),
                    const SizedBox(height: 2),
                    Text(
                      doc.vitalSubtitle.isNotEmpty
                          ? '${doc.category.label} | ${doc.vitalSubtitle}'
                          : doc.category.label,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: roles.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: OhSpacing.md),

          // Masked-by-default ID / Policy number card
          Container(
            padding: OhSpacing.insetMd,
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: OhRadii.lg,
              border: Border.all(color: roles.controlBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'ID / Policy Number',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: roles.textSecondary,
                  ),
                ),
                const SizedBox(height: OhSpacing.xs),
                SelectableText(
                  key: const Key('vital_card_number_text'),
                  doc.vitalNumber.isEmpty
                      ? 'No ID or policy number saved yet'
                      : (_revealed ? doc.vitalNumber : doc.maskedVitalNumber),
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontFamily: doc.vitalNumber.isEmpty ? null : 'monospace',
                    letterSpacing: doc.vitalNumber.isEmpty ? null : 1.1,
                  ),
                ),
                if (doc.vitalNumber.isNotEmpty) ...[
                  const SizedBox(height: OhSpacing.sm),
                  Wrap(
                    spacing: OhSpacing.sm,
                    runSpacing: OhSpacing.sm,
                    children: [
                      OutlinedButton.icon(
                        key: const Key('vital_card_reveal_button'),
                        onPressed: () =>
                            setState(() => _revealed = !_revealed),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        icon: Icon(
                          _revealed
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                        ),
                        label: Text(_revealed ? 'Mask Number' : 'Reveal Number'),
                      ),
                      ElevatedButton.icon(
                        key: const Key('vital_card_copy_button'),
                        onPressed: _copyNumber,
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        icon: Icon(
                          _copied ? Icons.check : Icons.copy_outlined,
                        ),
                        label: Text(_copied ? 'Copied' : 'Copy Number'),
                      ),
                    ],
                  ),
                ],
                if (_copied) ...[
                  const SizedBox(height: OhSpacing.xs),
                  Text(
                    'Copied to clipboard locally on this device.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: roles.success,
                    ),
                  ),
                ],
              ],
            ),
          ),

          if (doc.expiresAt != null && alert != null) ...[
            const SizedBox(height: OhSpacing.sm),
            Container(
              padding: OhSpacing.insetMd,
              decoration: BoxDecoration(
                color: alert.urgency == ExpirationUrgency.expired
                    ? roles.urgencySurface
                    : alert.urgency == ExpirationUrgency.expiringSoon
                        ? roles.warningSurface
                        : roles.successSurface,
                borderRadius: OhRadii.md,
              ),
              child: Row(
                children: [
                  Icon(
                    alert.urgency == ExpirationUrgency.expired
                        ? Icons.report_outlined
                        : Icons.event_outlined,
                    color: alert.urgency == ExpirationUrgency.expired
                        ? roles.urgency
                        : alert.urgency == ExpirationUrgency.expiringSoon
                            ? roles.warningText
                            : roles.success,
                  ),
                  const SizedBox(width: OhSpacing.sm),
                  Expanded(
                    child: Text(
                      'Expires ${dateFmt.format(doc.expiresAt!.toLocal())} (${alert.summaryLabel})',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: alert.urgency == ExpirationUrgency.expired
                            ? roles.urgency
                            : alert.urgency == ExpirationUrgency.expiringSoon
                                ? roles.warningText
                                : roles.success,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          if (doc.notes.isNotEmpty) ...[
            const SizedBox(height: OhSpacing.sm),
            Text('Notes', style: theme.textTheme.labelSmall),
            const SizedBox(height: 2),
            Text(doc.notes, style: theme.textTheme.bodyMedium),
          ],

          const SizedBox(height: OhSpacing.md),
          Wrap(
            spacing: OhSpacing.sm,
            runSpacing: OhSpacing.sm,
            children: [
              ElevatedButton.icon(
                key: const Key('vital_card_open_reader_button'),
                onPressed: widget.onOpenReader,
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(48, 48),
                ),
                icon: const Icon(Icons.menu_book_outlined),
                label: const Text('Open PDF Reader'),
              ),
              OutlinedButton.icon(
                key: const Key('vital_card_open_detail_button'),
                onPressed: widget.onOpenDetail,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(48, 48),
                ),
                icon: const Icon(Icons.description_outlined),
                label: const Text('Full Record'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
