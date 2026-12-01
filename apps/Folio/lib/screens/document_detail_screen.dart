import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../models/vault_document.dart';
import '../state/folio_providers.dart';
import 'pdf_reader_screen.dart';
import 'signature_screen.dart';

/// Result returned when the user deliberately deletes a document on the detail
/// screen so [VaultHomeScreen] can display the non-expiring [OhUndoBar].
class DocumentDeletedResult {
  const DocumentDeletedResult(this.document);
  final VaultDocument document;
}

/// Document Detail & Viewer screen with SHA-256 fingerprint, OCR preview,
/// expiration badge, offline PDF signing, export, and deliberate soft-delete.
class DocumentDetailScreen extends ConsumerStatefulWidget {
  const DocumentDetailScreen({
    super.key,
    required this.documentId,
  });

  final String documentId;

  @override
  ConsumerState<DocumentDetailScreen> createState() =>
      _DocumentDetailScreenState();
}

class _DocumentDetailScreenState extends ConsumerState<DocumentDetailScreen> {
  String? _shareFeedback;
  bool _isExporting = false;
  bool _isExportingWatermark = false;

  Future<void> _openPdfReader(
    VaultDocument doc, {
    bool viewSignedRevision = false,
    String? revisionId,
    bool initialStampMode = false,
  }) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => PdfReaderScreen(
          documentId: doc.id,
          viewSignedRevision: viewSignedRevision,
          revisionId: revisionId,
          initialStampMode: initialStampMode,
        ),
      ),
    );
  }

  Future<void> _openSigner(VaultDocument doc) async {
    final result = await Navigator.of(context).push<VaultDocument>(
      MaterialPageRoute(
        builder: (_) => SignatureScreen(document: doc),
      ),
    );
    if (result != null && mounted) {
      setState(() {
        _shareFeedback =
            'Signed PDF stamped and encrypted locally for ${result.signerName ?? 'signer'}.';
      });
    }
  }

  Future<void> _exportWatermarkedCopy(VaultDocument doc) async {
    setState(() {
      _isExportingWatermark = true;
      _shareFeedback = null;
    });
    try {
      final bytes = await ref
          .read(folioVaultProvider.notifier)
          .buildWatermarkedCopy(
            doc,
            useSignedRevision: doc.isSigned,
            stripMetadata: true,
          );
      final tempDir = await getTemporaryDirectory();
      final slug = doc.title
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
          .replaceAll(RegExp(r'^_+|_+$'), '');
      final file = File(
        '${tempDir.path}${Platform.pathSeparator}${slug.isEmpty ? 'folio_copy' : slug}_verification_copy.pdf',
      );
      await file.writeAsBytes(bytes, flush: true);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'application/pdf')],
          subject: '${doc.title} (Verification Copy)',
        ),
      );
      if (!mounted) return;
      setState(() {
        _isExportingWatermark = false;
        _shareFeedback =
            'Watermarked verification copy exported with metadata stripped (${bytes.length} bytes).';
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _isExportingWatermark = false;
        _shareFeedback =
            'Watermarked copy generated, but share sheet is unavailable on this platform.';
      });
    }
  }

  Future<void> _editVitalCardMetadata(VaultDocument doc) async {
    final numberController = TextEditingController(text: doc.vitalNumber);
    final subtitleController = TextEditingController(text: doc.vitalSubtitle);
    var pinned = doc.isPinnedVital;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Vital Wallet Card'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: pinned,
                      onChanged: (v) => setDialogState(() => pinned = v),
                      title: const Text('Pin to Vault Home strip'),
                    ),
                    TextField(
                      key: const Key('vital_dialog_number_field'),
                      controller: numberController,
                      decoration: const InputDecoration(
                        labelText: 'ID / Policy / Passport Number',
                        hintText: 'Masked by default on card',
                      ),
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    TextField(
                      key: const Key('vital_dialog_subtitle_field'),
                      controller: subtitleController,
                      decoration: const InputDecoration(
                        labelText: 'Holder or Carrier (optional)',
                        hintText: 'e.g. Member: Alex Mercer',
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  key: const Key('vital_dialog_save_button'),
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: const Text('Save Card'),
                ),
              ],
            );
          },
        );
      },
    );

    if (saved == true && mounted) {
      await ref.read(folioVaultProvider.notifier).updateVitalCard(
            documentId: doc.id,
            isPinnedVital: pinned,
            vitalNumber: numberController.text,
            vitalSubtitle: subtitleController.text,
          );
      if (mounted) {
        setState(() {
          _shareFeedback = pinned
              ? 'Pinned to Vital Wallet Cards on Vault Home.'
              : 'Updated Vital Wallet Card details.';
        });
      }
    }
    numberController.dispose();
    subtitleController.dispose();
  }

  Future<void> _exportSignedPdf(VaultDocument doc) async {
    setState(() {
      _isExporting = true;
      _shareFeedback = null;
    });
    try {
      final bytes = await ref
          .read(folioVaultProvider.notifier)
          .readSignedPdfBytes(doc.id);
      if (bytes == null) {
        if (!mounted) return;
        setState(() {
          _isExporting = false;
          _shareFeedback = 'Sign this document first before exporting a PDF.';
        });
        return;
      }
      final tempDir = await getTemporaryDirectory();
      final slug = doc.title
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
          .replaceAll(RegExp(r'^_+|_+$'), '');
      final file = File(
        '${tempDir.path}${Platform.pathSeparator}${slug.isEmpty ? 'folio_signed' : slug}_signed.pdf',
      );
      await file.writeAsBytes(bytes, flush: true);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'application/pdf')],
          subject: '${doc.title} (Signed PDF)',
        ),
      );
      if (!mounted) return;
      setState(() {
        _isExporting = false;
        _shareFeedback = 'Signed PDF exported (${bytes.length} bytes).';
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _isExporting = false;
        _shareFeedback = 'Export could not be opened on this platform.';
      });
    }
  }

  Future<void> _deleteDocument(VaultDocument doc) async {
    await ref.read(folioVaultProvider.notifier).softDeleteDocument(doc.id);
    if (!mounted) return;
    Navigator.of(context).pop(DocumentDeletedResult(doc));
  }

  @override
  Widget build(BuildContext context) {
    final vaultState = ref.watch(folioVaultProvider);
    final doc = vaultState.documents.cast<VaultDocument?>().firstWhere(
          (d) => d?.id == widget.documentId,
          orElse: () => null,
        );

    if (doc == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Document')),
        body: OhPage(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('This document is no longer in the active vault.'),
                const SizedBox(height: OhSpacing.md),
                OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Back to Vault'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final now = ref.watch(folioClockProvider).now().toUtc();
    final expiry = doc.expirationAlert(now);
    final dateFmt = DateFormat('yyyy-MM-dd');

    return Scaffold(
      appBar: AppBar(
        title: Text(doc.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          OhBarActions(
            children: [
              OhBarAction(
                icon: Icons.delete_outline,
                label: 'Delete',
                semanticLabel: 'Delete document',
                onPressed: () => _deleteDocument(doc),
              ),
            ],
          ),
        ],
      ),
      body: OhPage(
        child: ListView(
          padding: const EdgeInsets.only(
            top: OhSpacing.sm,
            bottom: OhSpacing.xl,
          ),
          children: [
            // Status badges row
            Wrap(
              spacing: OhSpacing.sm,
              runSpacing: OhSpacing.sm,
              children: [
                _StatusBadge(
                  icon: doc.category.icon,
                  label: doc.category.label,
                  foreground: roles.textPrimary,
                  background: theme.colorScheme.surfaceContainerHighest,
                ),
                _StatusBadge(
                  icon: Icons.lock_outline,
                  label: 'Encrypted at rest',
                  foreground: roles.success,
                  background: roles.successSurface,
                ),
                if (doc.isSigned)
                  _StatusBadge(
                    icon: Icons.verified_outlined,
                    label: 'Signed PDF',
                    foreground: roles.attention,
                    background: roles.attentionSurface,
                  ),
                if (expiry != null)
                  _StatusBadge(
                    icon: expiry.urgency == ExpirationUrgency.expired
                        ? Icons.report_outlined
                        : Icons.schedule_outlined,
                    label: expiry.summaryLabel,
                    foreground: expiry.urgency == ExpirationUrgency.expired
                        ? roles.urgency
                        : expiry.urgency == ExpirationUrgency.expiringSoon
                            ? roles.warningText
                            : roles.success,
                    background: expiry.urgency == ExpirationUrgency.expired
                        ? roles.urgencySurface
                        : expiry.urgency == ExpirationUrgency.expiringSoon
                            ? roles.warningSurface
                            : roles.successSurface,
                  ),
              ],
            ),
            const SizedBox(height: OhSpacing.md),

            if (_shareFeedback != null) ...[
              Container(
                padding: OhSpacing.insetMd,
                decoration: BoxDecoration(
                  color: roles.successSurface,
                  borderRadius: OhRadii.md,
                ),
                child: Row(
                  children: [
                    Icon(Icons.check_circle_outline, color: roles.success),
                    const SizedBox(width: OhSpacing.sm),
                    Expanded(
                      child: Text(
                        _shareFeedback!,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: roles.success,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: OhSpacing.md),
            ],

            // Quick Reader & Verification Copy actions card
            Card(
              child: Padding(
                padding: OhSpacing.insetMd,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'PDF Reader & Safe Sharing',
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    Text(
                      'Inspect pages, search text, bookmark pages, place stamps directly on any page, or export a watermarked copy with metadata stripped.',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    Wrap(
                      spacing: OhSpacing.xs,
                      runSpacing: OhSpacing.xs,
                      children: [
                        ElevatedButton.icon(
                          key: const Key('detail_open_pdf_reader_button'),
                          onPressed: () => _openPdfReader(
                            doc,
                            viewSignedRevision: doc.isSigned,
                          ),
                          style: ElevatedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.menu_book_outlined),
                          label: const Text('Open PDF Reader'),
                        ),
                        OutlinedButton.icon(
                          key: const Key('detail_place_stamps_button'),
                          onPressed: () => _openPdfReader(
                            doc,
                            initialStampMode: true,
                          ),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.edit_note_outlined),
                          label: const Text('Place Stamps on Page'),
                        ),
                        OutlinedButton.icon(
                          key: const Key('export_watermarked_pdf_button'),
                          onPressed: _isExportingWatermark
                              ? null
                              : () => _exportWatermarkedCopy(doc),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.verified_user_outlined),
                          label: Text(
                            _isExportingWatermark
                                ? 'Watermarking...'
                                : 'Watermarked Copy',
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.md),

            // Vital Wallet Card pin & masked number configuration
            Card(
              child: Padding(
                padding: OhSpacing.insetMd,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SwitchListTile(
                      key: const Key('detail_pin_vital_switch'),
                      contentPadding: EdgeInsets.zero,
                      value: doc.isPinnedVital,
                      onChanged: (value) async {
                        await ref
                            .read(folioVaultProvider.notifier)
                            .updateVitalCard(
                              documentId: doc.id,
                              isPinnedVital: value,
                            );
                      },
                      title: const Text('Pin to Vital Wallet Cards'),
                      subtitle: Text(
                        doc.vitalNumber.isNotEmpty
                            ? 'Masked ID/Policy: ${doc.maskedVitalNumber}'
                            : 'Keep passports, licenses, and insurance 1 tap away',
                      ),
                    ),
                    Wrap(
                      spacing: OhSpacing.xs,
                      runSpacing: OhSpacing.xs,
                      children: [
                        OutlinedButton.icon(
                          key: const Key('detail_edit_vital_button'),
                          onPressed: () => _editVitalCardMetadata(doc),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.credit_card_outlined),
                          label: Text(
                            doc.vitalNumber.isEmpty
                                ? 'Add Masked ID / Policy #'
                                : 'Edit Vital Card',
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.md),

            // Metadata card
            Card(
              child: Padding(
                padding: OhSpacing.insetMd,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Vault Metadata', style: theme.textTheme.titleSmall),
                    const SizedBox(height: OhSpacing.sm),
                    _MetaRow(label: 'File Name', value: doc.fileName),
                    _MetaRow(label: 'Type', value: doc.mimeType),
                    _MetaRow(label: 'Size', value: '${doc.byteLength} bytes'),
                    _MetaRow(
                      label: 'Added',
                      value: dateFmt.format(doc.createdAt.toLocal()),
                    ),
                    if (doc.expiresAt != null)
                      _MetaRow(
                        label: 'Expires',
                        value: dateFmt.format(doc.expiresAt!.toLocal()),
                      ),
                    _MetaRow(
                      label: 'SHA-256',
                      value: doc.sha256Hex,
                      monospace: true,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.md),

            // Signed PDF card
            if (doc.isSigned) ...[
              Card(
                child: Padding(
                  padding: OhSpacing.insetMd,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.verified_outlined, color: roles.attention),
                          const SizedBox(width: OhSpacing.sm),
                          Expanded(
                            child: Text(
                              'Signed PDF Record',
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: OhSpacing.sm),
                      _MetaRow(
                        label: 'Signed By',
                        value: doc.signerName ?? 'Unknown',
                      ),
                      _MetaRow(
                        label: 'Signed At (UTC)',
                        value: doc.signedAt!.toUtc().toIso8601String(),
                        monospace: true,
                      ),
                      _MetaRow(
                        label: 'PDF SHA-256',
                        value: doc.signedPdfSha256Hex ?? '',
                        monospace: true,
                      ),
                      const SizedBox(height: OhSpacing.sm),
                      OutlinedButton.icon(
                        key: const Key('export_signed_pdf_button'),
                        onPressed:
                            _isExporting ? null : () => _exportSignedPdf(doc),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        icon: const Icon(Icons.share_outlined),
                        label: Text(
                          _isExporting ? 'Preparing PDF...' : 'Share Signed PDF',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: OhSpacing.md),
            ],

            // Linked Revision History card (Original + Signed Revisions with SHA-256 provenance)
            if (doc.signedRevisions.isNotEmpty) ...[
              Card(
                key: const Key('revision_history_card'),
                child: Padding(
                  padding: OhSpacing.insetMd,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.history_outlined, color: roles.warmth),
                          const SizedBox(width: OhSpacing.sm),
                          Expanded(
                            child: Text(
                              'Linked Revision History (${doc.signedRevisions.length + 1})',
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: OhSpacing.xs),
                      Text(
                        'Original unsigned bytes stay preserved alongside every signed revision with independent SHA-256 hashes.',
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: OhSpacing.sm),
                      _RevisionRow(
                        title: 'Original Unsigned Document',
                        subtitle:
                            'Added ${dateFmt.format(doc.createdAt.toLocal())}',
                        sha256Hex: doc.sha256Hex,
                        onOpen: () => _openPdfReader(
                          doc,
                          viewSignedRevision: false,
                        ),
                      ),
                      for (final rev in doc.signedRevisions.reversed)
                        _RevisionRow(
                          title:
                              'Signed Revision #${rev.revisionNumber} (${rev.signerName})',
                          subtitle:
                              '${rev.stampSummary.isNotEmpty ? '${rev.stampSummary} | ' : ''}${rev.signedAt.toUtc().toIso8601String()}',
                          sha256Hex: rev.pdfSha256Hex,
                          onOpen: () => _openPdfReader(
                            doc,
                            revisionId: rev.id,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: OhSpacing.md),
            ],

            if (doc.tags.isNotEmpty) ...[
              Text('Tags', style: theme.textTheme.titleSmall),
              const SizedBox(height: OhSpacing.xs),
              Wrap(
                spacing: OhSpacing.xs,
                runSpacing: OhSpacing.xs,
                children: [
                  for (final tag in doc.tags)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest,
                        borderRadius: OhRadii.full,
                      ),
                      child: Text('#$tag', style: theme.textTheme.bodySmall),
                    ),
                ],
              ),
              const SizedBox(height: OhSpacing.md),
            ],

            if (doc.notes.isNotEmpty) ...[
              Card(
                child: Padding(
                  padding: OhSpacing.insetMd,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Household Notes', style: theme.textTheme.titleSmall),
                      const SizedBox(height: OhSpacing.xs),
                      Text(doc.notes, style: theme.textTheme.bodyMedium),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: OhSpacing.md),
            ],

            // OCR Text preview
            Card(
              child: Padding(
                padding: OhSpacing.insetMd,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Offline Search & OCR Text Preview',
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    SelectableText(
                      doc.ocrText.isEmpty
                          ? 'No extracted text stored yet. Edit or re-import with OCR text to make body text searchable.'
                          : doc.ocrText,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            OhSpacing.md,
            OhSpacing.sm,
            OhSpacing.md,
            OhSpacing.md,
          ),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: OhPage.phoneMaxWidth),
              child: SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  key: const Key('detail_sign_pdf_button'),
                  onPressed: () => _openSigner(doc),
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 52),
                  ),
                  icon: const Icon(Icons.draw_outlined),
                  label: Text(
                    doc.isSigned ? 'Re-Sign & Stamp PDF' : 'Sign & Stamp PDF',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({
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
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: background,
        borderRadius: OhRadii.full,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: foreground),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: foreground,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RevisionRow extends StatelessWidget {
  const _RevisionRow({
    required this.title,
    required this.subtitle,
    required this.sha256Hex,
    required this.onOpen,
  });

  final String title;
  final String subtitle;
  final String sha256Hex;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final shortHash = sha256Hex.length > 16
        ? '${sha256Hex.substring(0, 16)}...'
        : sha256Hex;

    return Container(
      margin: const EdgeInsets.only(bottom: OhSpacing.xs),
      padding: OhSpacing.insetSm,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: OhRadii.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleSmall),
          const SizedBox(height: 2),
          Text(subtitle, style: theme.textTheme.bodySmall),
          const SizedBox(height: 2),
          Text(
            'SHA-256: $shortHash',
            style: theme.textTheme.labelSmall?.copyWith(
              fontFamily: 'monospace',
              color: roles.textSecondary,
            ),
          ),
          const SizedBox(height: OhSpacing.xs),
          OutlinedButton.icon(
            onPressed: onOpen,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(48, 48),
            ),
            icon: const Icon(Icons.visibility_outlined, size: 18),
            label: const Text('Read Revision'),
          ),
        ],
      ),
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({
    required this.label,
    required this.value,
    this.monospace = false,
  });

  final String label;
  final String value;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.labelSmall),
          const SizedBox(height: 2),
          SelectableText(
            value,
            style: monospace
                ? theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace')
                : theme.textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}
