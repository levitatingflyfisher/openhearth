import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/signature_model.dart';
import '../models/vault_document.dart';
import '../state/folio_providers.dart';
import '../widgets/signature_pad.dart';

/// Interactive PDF signature stamping & reusable household signature studio.
///
/// When [document] is provided, signs and stamps that document into a verified
/// `%PDF-1.4` file encrypted in the vault. When [document] is null, creates a
/// new signed form record or manages saved encrypted household signatures.
class SignatureScreen extends ConsumerStatefulWidget {
  const SignatureScreen({
    super.key,
    this.document,
  });

  final VaultDocument? document;

  @override
  ConsumerState<SignatureScreen> createState() => _SignatureScreenState();
}

class _SignatureScreenState extends ConsumerState<SignatureScreen> {
  final _padController = SignaturePadController();
  final _signerNameController = TextEditingController();
  final _formTitleController = TextEditingController();
  bool _saveReusable = true;
  bool _isSigning = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    final saved = ref.read(folioVaultProvider).savedSignatures;
    if (saved.isNotEmpty) {
      _signerNameController.text = saved.first.signerName;
    }
    if (widget.document == null) {
      _formTitleController.text = 'Signed Household Form';
    }
  }

  @override
  void dispose() {
    _padController.dispose();
    _signerNameController.dispose();
    _formTitleController.dispose();
    super.dispose();
  }

  void _applySavedSignature(SavedSignature signature) {
    _signerNameController.text = signature.signerName;
    _padController.loadStrokes(
      signature.strokes,
      ink: SignatureInkColor.fromHex(signature.inkHex),
    );
    setState(() => _errorMessage = null);
  }

  Future<void> _stampAndSave() async {
    final signerName = _signerNameController.text.trim();
    if (signerName.isEmpty) {
      setState(() => _errorMessage = 'Enter the printed signer name first.');
      return;
    }
    if (_padController.isEmpty) {
      setState(() => _errorMessage = 'Draw a signature on the pad first.');
      return;
    }

    setState(() {
      _isSigning = true;
      _errorMessage = null;
    });

    try {
      final notifier = ref.read(folioVaultProvider.notifier);
      final strokes = _padController.allStrokes;
      final inkHex = _padController.ink.hex;

      if (_saveReusable) {
        final alreadySaved = ref
            .read(folioVaultProvider)
            .savedSignatures
            .any((s) => s.signerName.toLowerCase() == signerName.toLowerCase());
        if (!alreadySaved) {
          await notifier.saveSignature(
            label: signerName,
            signerName: signerName,
            strokes: strokes,
            inkHex: inkHex,
          );
        }
      }

      VaultDocument targetDoc;
      if (widget.document != null) {
        targetDoc = widget.document!;
      } else {
        final title = _formTitleController.text.trim().isEmpty
            ? 'Signed Household Form'
            : _formTitleController.text.trim();
        final body = 'Signed offline on device by $signerName.';
        targetDoc = await notifier.addDocument(
          title: title,
          category: DocumentCategory.signedForms,
          contentBytes: Uint8List.fromList(utf8.encode(body)),
          fileName: '${title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_')}.pdf',
          mimeType: 'application/pdf',
          notes: body,
          ocrText: body,
        );
      }

      final signed = await notifier.signDocument(
        document: targetDoc,
        signerName: signerName,
        strokes: strokes,
        inkHex: inkHex,
      );

      if (!mounted) return;
      Navigator.of(context).pop(signed.document);
    } on Object {
      if (!mounted) return;
      setState(() {
        _isSigning = false;
        _errorMessage = 'Could not generate the signed PDF right now.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final vaultState = ref.watch(folioVaultProvider);
    final nowIso = DateFormat('yyyy-MM-dd HH:mm').format(
      ref.watch(folioClockProvider).now().toUtc(),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.document == null ? 'Sign Form' : 'Sign & Stamp PDF'),
      ),
      body: OhPage(
        child: ListView(
          padding: const EdgeInsets.only(
            top: OhSpacing.sm,
            bottom: OhSpacing.xl,
          ),
          children: [
            if (widget.document != null)
              Card(
                child: Padding(
                  padding: OhSpacing.insetMd,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.document!.title,
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: OhSpacing.xs),
                      Text(
                        '${widget.document!.category.label} | UTC stamp: $nowIso',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              )
            else ...[
              TextField(
                key: const Key('sign_form_title_field'),
                controller: _formTitleController,
                decoration: const InputDecoration(
                  labelText: 'Signed Form Title',
                  hintText: 'e.g. School Field Trip Permission Slip',
                ),
              ),
              const SizedBox(height: OhSpacing.md),
            ],
            const SizedBox(height: OhSpacing.sm),

            // Reusable encrypted signatures picker
            if (vaultState.savedSignatures.isNotEmpty) ...[
              Text('Saved Vault Signatures', style: theme.textTheme.titleSmall),
              const SizedBox(height: OhSpacing.xs),
              Wrap(
                spacing: OhSpacing.sm,
                runSpacing: OhSpacing.sm,
                children: [
                  for (final sig in vaultState.savedSignatures)
                    OutlinedButton.icon(
                      onPressed: () => _applySavedSignature(sig),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(Icons.draw_outlined),
                      label: Text(sig.label),
                    ),
                ],
              ),
              const SizedBox(height: OhSpacing.md),
            ],

            TextField(
              key: const Key('signer_name_field'),
              controller: _signerNameController,
              decoration: const InputDecoration(
                labelText: 'Printed Signer Name',
                hintText: 'Full legal name stamped below signature',
              ),
            ),
            const SizedBox(height: OhSpacing.md),

            Text('Handwritten Ink Signature', style: theme.textTheme.titleSmall),
            const SizedBox(height: OhSpacing.xs),
            SignaturePad(controller: _padController),
            const SizedBox(height: OhSpacing.sm),

            CheckboxListTile(
              value: _saveReusable,
              onChanged: (value) =>
                  setState(() => _saveReusable = value ?? false),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('Save signature encrypted in vault for reuse'),
            ),

            if (_errorMessage != null) ...[
              const SizedBox(height: OhSpacing.sm),
              Container(
                padding: OhSpacing.insetMd,
                decoration: BoxDecoration(
                  color: roles.urgencySurface,
                  borderRadius: OhRadii.md,
                ),
                child: Row(
                  children: [
                    Icon(Icons.error_outline, color: roles.urgency),
                    const SizedBox(width: OhSpacing.sm),
                    Expanded(
                      child: Text(
                        _errorMessage!,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: roles.urgency,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: OhSpacing.md),
            Text(
              'Generates a standards-compliant PDF 1.4 file with vector ink '
              'strokes, printed name, UTC ISO-8601 date, and SHA-256 audit footer.',
              style: theme.textTheme.bodySmall,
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
                  key: const Key('stamp_pdf_button'),
                  onPressed: _isSigning ? null : _stampAndSave,
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 52),
                  ),
                  icon: _isSigning
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.verified_outlined),
                  label: Text(
                    _isSigning ? 'Stamping PDF...' : 'Sign & Stamp PDF',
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
