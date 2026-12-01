import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/vault_document.dart';
import '../services/ocr_extractor.dart';
import '../state/folio_providers.dart';

/// Ergonomic screen for encrypting and adding a new document to the Folio vault.
///
/// Supports picking an existing PDF/image/text file locally or entering a quick
/// structured record, with optional expiration date and local OCR text extraction.
class AddDocumentScreen extends ConsumerStatefulWidget {
  const AddDocumentScreen({
    super.key,
    this.initialCategory,
  });

  final DocumentCategory? initialCategory;

  @override
  ConsumerState<AddDocumentScreen> createState() => _AddDocumentScreenState();
}

class _AddDocumentScreenState extends ConsumerState<AddDocumentScreen> {
  final _formKey = GlobalKey<FormState>();
  final _titleController = TextEditingController();
  final _tagsController = TextEditingController();
  final _notesController = TextEditingController();
  final _ocrController = TextEditingController();
  final _vitalNumberController = TextEditingController();
  final _vitalSubtitleController = TextEditingController();

  late DocumentCategory _category;
  DateTime? _expiresAt;
  bool _pinVitalCard = false;
  Uint8List? _pickedBytes;
  String? _pickedFileName;
  String _pickedMimeType = 'text/plain';
  bool _isSaving = false;
  bool _isExtracting = false;
  String? _statusMessage;
  OcrAutoSuggestion _suggestion = const OcrAutoSuggestion();

  @override
  void initState() {
    super.initState();
    _category = widget.initialCategory ?? DocumentCategory.identityPassports;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _tagsController.dispose();
    _notesController.dispose();
    _ocrController.dispose();
    _vitalNumberController.dispose();
    _vitalSubtitleController.dispose();
    super.dispose();
  }

  void _refreshOcrSuggestions(String text) {
    final next = OcrAutoSuggester.analyze(text, fileName: _pickedFileName);
    setState(() => _suggestion = next);
  }

  void _applyOcrSuggestions() {
    setState(() {
      if (_suggestion.title != null && _titleController.text.trim().isEmpty) {
        _titleController.text = _suggestion.title!;
      }
      if (_suggestion.category != null) {
        _category = _suggestion.category!;
      }
      if (_suggestion.expiresAt != null) {
        _expiresAt = _suggestion.expiresAt;
      }
      if (_suggestion.vitalNumber != null &&
          _vitalNumberController.text.trim().isEmpty) {
        _vitalNumberController.text = _suggestion.vitalNumber!;
      }
      if (_suggestion.suggestPinVital) {
        _pinVitalCard = true;
      }
      _statusMessage = 'Applied offline OCR suggestions.';
    });
  }

  Future<void> _pickFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        withData: true,
        type: FileType.custom,
        allowedExtensions: const ['pdf', 'txt', 'md', 'csv', 'json', 'png', 'jpg', 'jpeg'],
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      Uint8List? bytes = file.bytes;
      if (bytes == null && file.path != null) {
        bytes = await File(file.path!).readAsBytes();
      }
      if (bytes == null) return;

      final mime = _mimeFromExtension(file.extension);
      setState(() {
        _pickedBytes = bytes;
        _pickedFileName = file.name;
        _pickedMimeType = mime;
        _isExtracting = true;
        _statusMessage = null;
        if (_titleController.text.trim().isEmpty) {
          _titleController.text = _stripExtension(file.name);
        }
      });

      final extractor = ref.read(ocrExtractorProvider);
      final extracted = await extractor.extractText(
            bytes,
            mimeType: mime,
            fileName: file.name,
          );
      if (!mounted) return;
      setState(() {
        _isExtracting = false;
        if (extracted.isNotEmpty) {
          _ocrController.text = extracted;
          _suggestion = OcrAutoSuggester.analyze(
            extracted,
            fileName: file.name,
          );
          _statusMessage = 'Extracted searchable text locally on device.';
        } else if (mime.startsWith('image/') && !extractor.supportsImageOcr) {
          _statusMessage =
              'Image OCR is unavailable in this build (no native OCR runtime linked). '
              'Enter searchable text or notes manually below.';
        } else {
          _statusMessage =
              'File ready to encrypt. Add notes or OCR text below for instant search.';
        }
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _isExtracting = false;
        _statusMessage = 'Could not read that file. Try choosing another file.';
      });
    }
  }

  Future<void> _pickExpiryDate() async {
    final now = ref.read(folioClockProvider).now();
    final chosen = await showDatePicker(
      context: context,
      initialDate: _expiresAt ?? now.add(const Duration(days: 365)),
      firstDate: DateTime(now.year - 10),
      lastDate: DateTime(now.year + 50),
    );
    if (chosen != null && mounted) {
      setState(() => _expiresAt = DateTime.utc(chosen.year, chosen.month, chosen.day));
    }
  }

  Future<void> _saveDocument() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _isSaving = true;
      _statusMessage = null;
    });

    try {
      final title = _titleController.text.trim();
      final tags = _tagsController.text
          .split(',')
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .toList();
      final notes = _notesController.text.trim();
      final ocrText = _ocrController.text.trim();

      final Uint8List contentBytes;
      final String fileName;
      final String mimeType;

      if (_pickedBytes != null) {
        contentBytes = _pickedBytes!;
        fileName = _pickedFileName ?? '${_slugify(title)}.bin';
        mimeType = _pickedMimeType;
      } else {
        final fallbackBody = [
          title,
          if (notes.isNotEmpty) notes,
          if (ocrText.isNotEmpty) ocrText,
        ].join('\n\n');
        contentBytes = Uint8List.fromList(utf8.encode(fallbackBody));
        fileName = '${_slugify(title)}.txt';
        mimeType = 'text/plain';
      }

      final created = await ref.read(folioVaultProvider.notifier).addDocument(
            title: title,
            category: _category,
            contentBytes: contentBytes,
            fileName: fileName,
            mimeType: mimeType,
            tags: tags,
            notes: notes,
            ocrText: ocrText.isNotEmpty ? ocrText : null,
            expiresAt: _expiresAt,
            isPinnedVital: _pinVitalCard,
            vitalNumber: _vitalNumberController.text.trim(),
            vitalSubtitle: _vitalSubtitleController.text.trim(),
          );

      if (!mounted) return;
      Navigator.of(context).pop(created);
    } on Object {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _statusMessage = 'Could not encrypt and save this document right now.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final dateFmt = DateFormat('yyyy-MM-dd');

    return Scaffold(
      appBar: AppBar(
        title: const Text('Add Document'),
      ),
      body: OhPage(
        child: Form(
          key: _formKey,
          child: ListView(
            padding: const EdgeInsets.only(
              top: OhSpacing.sm,
              bottom: OhSpacing.xl,
            ),
            children: [
              // Import file card
              Card(
                child: Padding(
                  padding: OhSpacing.insetMd,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.upload_file_outlined, color: roles.icon),
                          const SizedBox(width: OhSpacing.sm),
                          Expanded(
                            child: Text(
                              _pickedFileName ?? 'Optional file import (PDF, image, text)',
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: OhSpacing.sm),
                      Text(
                        _pickedBytes != null
                            ? '${_pickedBytes!.length} bytes loaded locally. Will be encrypted with ChaCha20-Poly1305.'
                            : 'Pick a file from this device, or leave blank to store a text record.',
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: OhSpacing.sm),
                      OutlinedButton.icon(
                        key: const Key('pick_file_button'),
                        onPressed: _isSaving ? null : _pickFile,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        icon: const Icon(Icons.folder_open_outlined),
                        label: Text(
                          _pickedBytes == null ? 'Choose Local File' : 'Replace File',
                        ),
                      ),
                      if (_isExtracting) ...[
                        const SizedBox(height: OhSpacing.sm),
                        const LinearProgressIndicator(),
                      ],
                      if (_statusMessage != null) ...[
                        const SizedBox(height: OhSpacing.sm),
                        Text(
                          _statusMessage!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: roles.info,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: OhSpacing.md),

              TextFormField(
                key: const Key('doc_title_field'),
                controller: _titleController,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Document Title',
                  hintText: 'e.g. Family Passport Renewal',
                ),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Enter a title for this document';
                  }
                  return null;
                },
              ),
              const SizedBox(height: OhSpacing.md),

              Text('Category', style: theme.textTheme.titleSmall),
              const SizedBox(height: OhSpacing.xs),
              Wrap(
                spacing: OhSpacing.sm,
                runSpacing: OhSpacing.sm,
                children: [
                  for (final cat in DocumentCategory.values)
                    _CategorySelectPill(
                      category: cat,
                      selected: _category == cat,
                      onTap: () => setState(() => _category = cat),
                    ),
                ],
              ),
              const SizedBox(height: OhSpacing.md),

              // Expiration date selector
              Card(
                child: Padding(
                  padding: OhSpacing.insetMd,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.event_outlined, color: roles.icon),
                          const SizedBox(width: OhSpacing.sm),
                          Expanded(
                            child: Text(
                              _expiresAt == null
                                  ? 'Expiration Date (optional)'
                                  : 'Expires: ${dateFmt.format(_expiresAt!.toLocal())}',
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: OhSpacing.xs),
                      Text(
                        'Folio alerts you 60 days before passports, policies, or warranties expire.',
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: OhSpacing.sm),
                      Wrap(
                        spacing: OhSpacing.sm,
                        runSpacing: OhSpacing.sm,
                        children: [
                          OutlinedButton.icon(
                            key: const Key('pick_expiry_button'),
                            onPressed: _isSaving ? null : _pickExpiryDate,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            icon: const Icon(Icons.calendar_today_outlined),
                            label: Text(
                              _expiresAt == null ? 'Set Expiry Date' : 'Change Date',
                            ),
                          ),
                          if (_expiresAt != null)
                            TextButton.icon(
                              onPressed: () => setState(() => _expiresAt = null),
                              style: TextButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                              icon: const Icon(Icons.close),
                              label: const Text('Clear Date'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: OhSpacing.md),

              TextFormField(
                key: const Key('doc_tags_field'),
                controller: _tagsController,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Tags (comma-separated)',
                  hintText: 'passport, travel, renewal',
                ),
              ),
              const SizedBox(height: OhSpacing.md),

              TextFormField(
                key: const Key('doc_notes_field'),
                controller: _notesController,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Household Notes',
                  hintText: 'Policy number, storage drawer, or renewal instructions',
                ),
              ),
              const SizedBox(height: OhSpacing.md),

              TextFormField(
                key: const Key('doc_ocr_field'),
                controller: _ocrController,
                maxLines: 4,
                onChanged: _refreshOcrSuggestions,
                decoration: const InputDecoration(
                  labelText: 'Searchable OCR / Extracted Text',
                  hintText: 'Auto-filled from local PDFs/text or pasted scan text',
                ),
              ),
              if (_suggestion.hasAny) ...[
                const SizedBox(height: OhSpacing.sm),
                OutlinedButton.icon(
                  key: const Key('add_doc_apply_ocr_suggestions_button'),
                  onPressed: _applyOcrSuggestions,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  icon: const Icon(Icons.auto_awesome),
                  label: const Text('Apply OCR Metadata Suggestions'),
                ),
              ],
              const SizedBox(height: OhSpacing.md),

              Card(
                child: Padding(
                  padding: OhSpacing.insetMd,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SwitchListTile(
                        key: const Key('add_doc_pin_vital_switch'),
                        contentPadding: EdgeInsets.zero,
                        value: _pinVitalCard,
                        onChanged: (v) => setState(() => _pinVitalCard = v),
                        title: const Text('Pin to Vital Wallet Cards'),
                        subtitle: const Text(
                          'Show at the top of Vault Home with masked ID/policy number',
                        ),
                      ),
                      if (_pinVitalCard) ...[
                        const SizedBox(height: OhSpacing.xs),
                        TextFormField(
                          key: const Key('doc_vital_number_field'),
                          controller: _vitalNumberController,
                          decoration: const InputDecoration(
                            labelText: 'ID / Policy / Passport Number',
                            hintText: 'e.g. AUTO-7741 (masked by default)',
                          ),
                        ),
                        const SizedBox(height: OhSpacing.sm),
                        TextFormField(
                          key: const Key('doc_vital_subtitle_field'),
                          controller: _vitalSubtitleController,
                          decoration: const InputDecoration(
                            labelText: 'Card Holder or Carrier (optional)',
                            hintText: 'e.g. Member: Alex Mercer',
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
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
                  key: const Key('save_document_button'),
                  onPressed: _isSaving ? null : _saveDocument,
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 52),
                  ),
                  icon: _isSaving
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.lock_outline),
                  label: Text(
                    _isSaving ? 'Encrypting...' : 'Encrypt & Save to Vault',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _mimeFromExtension(String? ext) {
    return switch ((ext ?? '').toLowerCase()) {
      'pdf' => 'application/pdf',
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'json' => 'application/json',
      'csv' => 'text/csv',
      'md' => 'text/markdown',
      _ => 'text/plain',
    };
  }

  static String _stripExtension(String name) {
    final idx = name.lastIndexOf('.');
    return idx > 0 ? name.substring(0, idx) : name;
  }

  static String _slugify(String value) {
    final slug = value
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    return slug.isEmpty ? 'document' : slug;
  }
}

class _CategorySelectPill extends StatelessWidget {
  const _CategorySelectPill({
    required this.category,
    required this.selected,
    required this.onTap,
  });

  final DocumentCategory category;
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
      label: category.label,
      child: Material(
        color: selected ? selectedBg : theme.colorScheme.surface,
        borderRadius: OhRadii.full,
        child: InkWell(
          onTap: onTap,
          borderRadius: OhRadii.full,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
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
                    selected ? Icons.check_circle : category.icon,
                    size: 18,
                    color: selected ? selectedFg : roles.icon,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      category.label,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: selected ? selectedFg : roles.textPrimary,
                      ),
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
