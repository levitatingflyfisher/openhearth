import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:sanctuary_auth_core/sanctuary_auth_core.dart';

import '../models/receipt.dart';
import '../services/hledger_exporter.dart';
import '../services/tally_courier_sync_service.dart';
import '../state/tally_providers.dart';

/// Opens the Glean hledger `.journal` preview and export sheet.
Future<bool?> showExportJournalSheet(
  BuildContext context, {
  required List<Receipt> receipts,
}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (_, scrollController) => ExportJournalSheet(
        receipts: receipts,
        scrollController: scrollController,
      ),
    ),
  );
}

/// Interactive preview and one-tap Glean `.journal` exporter sheet.
class ExportJournalSheet extends ConsumerStatefulWidget {
  const ExportJournalSheet({
    super.key,
    required this.receipts,
    this.scrollController,
  });

  final List<Receipt> receipts;
  final ScrollController? scrollController;

  @override
  ConsumerState<ExportJournalSheet> createState() => _ExportJournalSheetState();
}

class _ExportJournalSheetState extends ConsumerState<ExportJournalSheet> {
  bool? _allocateTaxOverride;
  bool _saving = false;
  bool _exportingCourier = false;
  String? _statusMessage;
  bool _statusIsError = false;

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(tallySettingsProvider);
    final allocateTax =
        _allocateTaxOverride ?? settings.allocateTaxProportionally;
    final exporter = HledgerExporter(
      options: HledgerExportOptions(
        allocateTaxProportionally: allocateTax,
        includeItemizedComments: settings.includeItemizedComments,
      ),
    );
    final journalText = widget.receipts.length == 1
        ? exporter.exportReceipt(widget.receipts.first)
        : exporter.exportBatch(widget.receipts);
    final verification = HledgerExporter.verifyJournal(journalText);

    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final scheme = theme.colorScheme;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            OhSpacing.md,
            OhSpacing.md,
            OhSpacing.sm,
            OhSpacing.xs,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  widget.receipts.length == 1
                      ? 'Glean journal export'
                      : 'Export ${widget.receipts.length} receipts',
                  style: theme.textTheme.titleLarge,
                ),
              ),
              TextButton.icon(
                onPressed: () => Navigator.of(context).pop(false),
                icon: const Icon(Icons.close),
                label: const Text('Close'),
                style: TextButton.styleFrom(
                  foregroundColor: roles.icon,
                  minimumSize: const Size(48, 48),
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView(
            controller: widget.scrollController,
            padding: const EdgeInsets.all(OhSpacing.md),
            children: [
              Container(
                padding: const EdgeInsets.all(OhSpacing.sm),
                decoration: BoxDecoration(
                  color: verification.isValid
                      ? roles.successSurface
                      : roles.urgencySurface,
                  borderRadius: OhRadii.md,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      verification.isValid
                          ? Icons.check_circle_outline
                          : Icons.error_outline,
                      color: verification.isValid
                          ? roles.success
                          : roles.urgency,
                    ),
                    const SizedBox(width: OhSpacing.sm),
                    Expanded(
                      child: Text(
                        verification.isValid
                            ? 'Double-entry verified: ${verification.transactionCount} balanced hledger transaction(s) ready for Glean .journal import.'
                            : 'Balance check failed: ${verification.errors.first}',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: verification.isValid
                              ? roles.success
                              : roles.urgency,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: OhSpacing.sm),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Allocate sales tax proportionally'),
                subtitle: const Text(
                  'Splits tax across categories by subtotal instead of a separate tax line',
                ),
                value: allocateTax,
                onChanged: (val) => setState(() => _allocateTaxOverride = val),
              ),
              const SizedBox(height: OhSpacing.sm),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(OhSpacing.md),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: OhRadii.md,
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SelectableText(
                    journalText,
                    key: const Key('journal_preview_text'),
                    style: OhTypography.code(color: scheme.onSurface),
                  ),
                ),
              ),
              if (_statusMessage != null) ...[
                const SizedBox(height: OhSpacing.md),
                Container(
                  padding: const EdgeInsets.all(OhSpacing.sm),
                  decoration: BoxDecoration(
                    color: _statusIsError
                        ? roles.urgencySurface
                        : roles.successSurface,
                    borderRadius: OhRadii.md,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _statusIsError
                            ? Icons.error_outline
                            : Icons.task_alt,
                        color: _statusIsError ? roles.urgency : roles.success,
                      ),
                      const SizedBox(width: OhSpacing.sm),
                      Expanded(
                        child: Text(
                          _statusMessage!,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: _statusIsError
                                ? roles.urgency
                                : roles.success,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(OhSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                FilledButton.icon(
                  key: const Key('export_save_journal_button'),
                  onPressed: _saving || !verification.isValid
                      ? null
                      : () => _saveJournal(
                            journalText: journalText,
                            fileName: settings.gleanJournalFileName,
                          ),
                  icon: const Icon(Icons.save_alt),
                  label: Text(
                    _saving
                        ? 'Saving journal...'
                        : 'Save .journal & mark exported',
                  ),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(52),
                  ),
                ),
                const SizedBox(height: OhSpacing.sm),
                OutlinedButton.icon(
                  key: const Key('export_copy_journal_button'),
                  onPressed: () => _copyJournal(journalText),
                  icon: const Icon(Icons.copy_outlined),
                  label: const Text('Copy hledger text'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                ),
                const SizedBox(height: OhSpacing.sm),
                OutlinedButton.icon(
                  key: const Key('export_courier_bundle_button'),
                  onPressed: _exportingCourier || !verification.isValid
                      ? null
                      : () => _copyCourierBundle(
                            HledgerExportOptions(
                              allocateTaxProportionally: allocateTax,
                              includeItemizedComments:
                                  settings.includeItemizedComments,
                            ),
                          ),
                  icon: const Icon(Icons.enhanced_encryption_outlined),
                  label: Text(
                    _exportingCourier
                        ? 'Encrypting Courier bundle...'
                        : 'Copy encrypted Courier bundle',
                  ),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _copyJournal(String journalText) async {
    await Clipboard.setData(ClipboardData(text: journalText));
    if (!mounted) return;
    setState(() {
      _statusIsError = false;
      _statusMessage = 'Copied hledger entry to clipboard.';
    });
  }

  Future<void> _copyCourierBundle(HledgerExportOptions options) async {
    setState(() {
      _exportingCourier = true;
      _statusMessage = null;
    });
    try {
      final keyStore = ref.read(secureKeyStoreProvider);
      final appDomain = ref.read(sanctuaryAppDomainProvider) ?? 'tally';
      AuthState? authState;
      try {
        authState = await ref.read(authNotifierProvider.future);
      } on Object {
        authState = null;
      }
      final credentials =
          await TallyCourierSyncService.resolvePersistentCredentials(
        keyStore: keyStore,
        masterEncryptionKey: authState?.masterEncryptionKey,
        appDomain: appDomain,
      );
      final bundle = await TallyCourierSyncService.buildEncryptedBundle(
        receipts: widget.receipts,
        familyKey: credentials.familyKey,
        identity: credentials.identity,
        options: options,
      );
      if (!mounted) return;
      setState(() {
        _exportingCourier = false;
        _statusIsError = false;
        _statusMessage =
            'Copied encrypted Courier bundle (${bundle.signedOpCount} signed CRDT ops, state ${bundle.shortStateHash}). Use Save .journal above to import directly into Glean.';
      });
      try {
        await Clipboard.setData(ClipboardData(text: bundle.bundleJson));
      } on Object {
        // Clipboard channel is optional on headless test targets.
      }
    } on CourierIdentityUnavailableException catch (missing) {
      if (!mounted) return;
      setState(() {
        _exportingCourier = false;
        _statusIsError = true;
        _statusMessage = missing.message;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _exportingCourier = false;
        _statusIsError = true;
        _statusMessage =
            'Could not build the encrypted Courier bundle on this device.';
      });
    }
  }

  Future<void> _saveJournal({
    required String journalText,
    required String fileName,
  }) async {
    setState(() {
      _saving = true;
      _statusMessage = null;
    });
    try {
      final writer = ref.read(journalFileWriterProvider);
      final savedPath = await writer.writeJournal(
        fileName: fileName,
        content: journalText,
        append: true,
      );
      await ref
          .read(receiptsProvider.notifier)
          .markExported(widget.receipts.map((r) => r.id));
      if (!mounted) return;
      setState(() {
        _saving = false;
        _statusIsError = false;
        _statusMessage = 'Saved to $savedPath and marked exported.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _statusIsError = true;
        _statusMessage =
            'Could not write the journal file on this device. Copy the text instead.';
      });
    }
  }
}
