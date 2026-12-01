import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/vault_document.dart';
import '../services/ocr_extractor.dart';
import '../services/pdf_signer.dart';
import '../state/folio_providers.dart';

/// Mutable draft entry for one staged page inside [ScanAssemblerScreen].
class _StagedScanPage {
  _StagedScanPage({
    required this.id,
    required this.title,
    required this.bodyText,
    this.enhanceHighContrastBw = false,
    this.sourceLabel = 'Scanned Sheet',
  });

  final String id;
  String title;
  String bodyText;
  int rotationQuarterTurns = 0;
  bool enhanceHighContrastBw;
  String sourceLabel;

  int get rotationDegrees => (((rotationQuarterTurns % 4) + 4) % 4) * 90;
  bool get isLandscape => (((rotationQuarterTurns % 4) + 4) % 4).isOdd;

  ScannedPageInput toInput() => ScannedPageInput(
        title: title,
        bodyText: bodyText,
        rotationQuarterTurns: rotationQuarterTurns,
        enhanceHighContrastBw: enhanceHighContrastBw,
        caption: sourceLabel,
      );
}

/// Multi-Page Scan & Document Assembler for OpenHearth Folio.
///
/// Lets household members stage multiple imported files or scanned sheets,
/// reorder pages up/down, rotate 90 degrees, toggle Crisp B&W enhancement,
/// apply offline OCR auto-suggestions (title, category, expiration date, and
/// policy/ID number), and compile directly into an encrypted multi-page PDF.
class ScanAssemblerScreen extends ConsumerStatefulWidget {
  const ScanAssemblerScreen({
    super.key,
    this.initialCategory,
  });

  final DocumentCategory? initialCategory;

  @override
  ConsumerState<ScanAssemblerScreen> createState() =>
      _ScanAssemblerScreenState();
}

class _ScanAssemblerScreenState extends ConsumerState<ScanAssemblerScreen> {
  final _titleController = TextEditingController();
  final _vitalNumberController = TextEditingController();
  final _pageTextController = TextEditingController();
  final List<_StagedScanPage> _pages = <_StagedScanPage>[];

  late DocumentCategory _category;
  DateTime? _expiresAt;
  bool _pinVitalCard = false;
  bool _globalCrispBw = false;
  bool _isCompiling = false;
  String? _statusMessage;
  OcrAutoSuggestion _suggestion = const OcrAutoSuggestion();
  int _nextPageSeq = 1;

  @override
  void initState() {
    super.initState();
    _category = widget.initialCategory ?? DocumentCategory.insuranceLegal;
    // Start with one ready page so users can immediately type or import more.
    _pages.add(
      _StagedScanPage(
        id: 'scan_page_0',
        title: 'Page 1',
        bodyText: '',
        sourceLabel: 'Page 1',
      ),
    );
  }

  @override
  void dispose() {
    _titleController.dispose();
    _vitalNumberController.dispose();
    _pageTextController.dispose();
    super.dispose();
  }

  void _recomputeSuggestions() {
    final combined = _pages
        .map((p) => '${p.title}\n${p.bodyText}')
        .join('\n\n')
        .trim();
    _suggestion = OcrAutoSuggester.analyze(combined);
  }

  void _addBlankPage({String? title, String? text, String? sourceLabel}) {
    final num = _pages.length + 1;
    final page = _StagedScanPage(
      id: 'scan_page_${_nextPageSeq++}',
      title: (title != null && title.trim().isNotEmpty)
          ? title.trim()
          : 'Page $num',
      bodyText: text?.trim() ?? '',
      enhanceHighContrastBw: _globalCrispBw,
      sourceLabel: sourceLabel ?? 'Page $num',
    );
    setState(() {
      _pages.add(page);
      _recomputeSuggestions();
      _statusMessage = 'Added ${page.title} (${_pages.length} staged pages).';
    });
  }

  Future<void> _importLocalFiles() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        withData: true,
        type: FileType.custom,
        allowedExtensions: const [
          'pdf',
          'txt',
          'md',
          'csv',
          'png',
          'jpg',
          'jpeg',
        ],
      );
      if (result == null || result.files.isEmpty) return;

      final extractor = ref.read(ocrExtractorProvider);
      var added = 0;
      for (final file in result.files) {
        Uint8List? bytes = file.bytes;
        if (bytes == null && file.path != null) {
          bytes = await File(file.path!).readAsBytes();
        }
        if (bytes == null) continue;
        final mime = _mimeFromExt(file.extension);
        final extracted = await extractor.extractText(
          bytes,
          mimeType: mime,
          fileName: file.name,
        );
        final cleanName = _stripExt(file.name);
        final page = _StagedScanPage(
          id: 'scan_page_${_nextPageSeq++}',
          title: cleanName,
          bodyText: extracted.isNotEmpty
              ? extracted
              : 'Imported file: ${file.name} (${bytes.length} bytes)',
          enhanceHighContrastBw: _globalCrispBw,
          sourceLabel: file.name,
        );
        // Replace empty starter page on first import
        if (_pages.length == 1 &&
            _pages.first.bodyText.trim().isEmpty &&
            added == 0) {
          _pages[0] = page;
        } else {
          _pages.add(page);
        }
        added++;
      }

      if (!mounted) return;
      setState(() {
        _recomputeSuggestions();
        if (added > 0) {
          _statusMessage =
              'Imported $added ${added == 1 ? 'page' : 'pages'} locally.';
        }
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _statusMessage = 'Could not read those local files right now.';
      });
    }
  }

  void _addTypedScanPage() {
    final text = _pageTextController.text.trim();
    if (text.isEmpty) {
      _addBlankPage();
      return;
    }
    if (_pages.length == 1 && _pages.first.bodyText.trim().isEmpty) {
      setState(() {
        _pages[0].bodyText = text;
        _pageTextController.clear();
        _recomputeSuggestions();
        _statusMessage = 'Updated Page 1 with scanned text.';
      });
      return;
    }
    _addBlankPage(text: text);
    _pageTextController.clear();
  }

  void _movePage(int index, int delta) {
    final target = index + delta;
    if (target < 0 || target >= _pages.length) return;
    setState(() {
      final item = _pages.removeAt(index);
      _pages.insert(target, item);
      _recomputeSuggestions();
    });
  }

  void _rotatePage(int index) {
    setState(() {
      _pages[index].rotationQuarterTurns =
          (_pages[index].rotationQuarterTurns + 1) % 4;
    });
  }

  void _togglePageBw(int index) {
    setState(() {
      _pages[index].enhanceHighContrastBw =
          !_pages[index].enhanceHighContrastBw;
    });
  }

  void _toggleAllBw(bool enabled) {
    setState(() {
      _globalCrispBw = enabled;
      for (final p in _pages) {
        p.enhanceHighContrastBw = enabled;
      }
    });
  }

  void _removePage(int index) {
    if (_pages.length <= 1) return;
    setState(() {
      _pages.removeAt(index);
      _recomputeSuggestions();
    });
  }

  void _applySuggestions() {
    setState(() {
      if (_suggestion.title != null && _suggestion.title!.isNotEmpty) {
        _titleController.text = _suggestion.title!;
      }
      if (_suggestion.category != null) {
        _category = _suggestion.category!;
      }
      if (_suggestion.expiresAt != null) {
        _expiresAt = _suggestion.expiresAt;
      }
      if (_suggestion.vitalNumber != null &&
          _suggestion.vitalNumber!.isNotEmpty) {
        _vitalNumberController.text = _suggestion.vitalNumber!;
      }
      if (_suggestion.suggestPinVital) {
        _pinVitalCard = true;
      }
      _statusMessage = 'Applied OCR suggestions to document metadata.';
    });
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
      setState(
        () => _expiresAt = DateTime.utc(chosen.year, chosen.month, chosen.day),
      );
    }
  }

  Future<void> _compileAndSave() async {
    if (_pages.isEmpty) return;
    // Include any pending typed text in the quick box automatically
    final pendingText = _pageTextController.text.trim();
    if (pendingText.isNotEmpty) {
      if (_pages.length == 1 && _pages.first.bodyText.trim().isEmpty) {
        _pages[0].bodyText = pendingText;
      } else {
        _pages.add(
          _StagedScanPage(
            id: 'scan_page_${_nextPageSeq++}',
            title: 'Page ${_pages.length + 1}',
            bodyText: pendingText,
            enhanceHighContrastBw: _globalCrispBw,
          ),
        );
      }
      _pageTextController.clear();
      _recomputeSuggestions();
    }

    final title = _titleController.text.trim().isNotEmpty
        ? _titleController.text.trim()
        : (_suggestion.title ?? 'Scanned Multi-Page Document');

    setState(() {
      _isCompiling = true;
      _statusMessage = null;
    });

    try {
      final notifier = ref.read(folioVaultProvider.notifier);
      await notifier.initialize();
      final created = await notifier.assembleAndSaveScan(
                title: title,
                category: _category,
                pages: [for (final p in _pages) p.toInput()],
                tags: [
                  'scan',
                  '${_pages.length}-pages',
                  if (_pages.any((p) => p.enhanceHighContrastBw)) 'crisp-bw',
                ],
                expiresAt: _expiresAt,
                isPinnedVital: _pinVitalCard,
                vitalNumber: _vitalNumberController.text.trim(),
              );
      if (!mounted) return;
      Navigator.of(context).pop(created);
    } on Object {
      if (!mounted) return;
      setState(() {
        _isCompiling = false;
        _statusMessage =
            'Could not compile and encrypt this multi-page PDF right now.';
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
        title: const Text('Scan & Assemble PDF'),
      ),
      body: OhPage(
        child: ListView(
          padding: const EdgeInsets.only(
            top: OhSpacing.sm,
            bottom: OhSpacing.xl,
          ),
          children: [
            // Quick stage controls
            Card(
              child: Padding(
                padding: OhSpacing.insetMd,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Stage Pages Offline (${_pages.length} ${_pages.length == 1 ? 'page' : 'pages'})',
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    Text(
                      'Import local scans or paste OCR text per page, reorder, rotate 90 deg, or enhance in Crisp B&W.',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    TextField(
                      key: const Key('scan_page_text_field'),
                      controller: _pageTextController,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Scanned Page Text / OCR Capture',
                        hintText:
                            'e.g. Auto Insurance Policy #AUTO-7741, Expires: 2028-06-15',
                      ),
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    Wrap(
                      spacing: OhSpacing.xs,
                      runSpacing: OhSpacing.xs,
                      children: [
                        ElevatedButton.icon(
                          key: const Key('scan_add_page_button'),
                          onPressed: _isCompiling ? null : _addTypedScanPage,
                          style: ElevatedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.note_add_outlined),
                          label: const Text('Add Page'),
                        ),
                        OutlinedButton.icon(
                          key: const Key('scan_import_files_button'),
                          onPressed: _isCompiling ? null : _importLocalFiles,
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.upload_file_outlined),
                          label: const Text('Import Files'),
                        ),
                      ],
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    SwitchListTile(
                      key: const Key('scan_global_bw_switch'),
                      contentPadding: EdgeInsets.zero,
                      value: _globalCrispBw,
                      onChanged: _toggleAllBw,
                      title: const Text('Crisp B&W Document Enhancement'),
                      subtitle: const Text(
                        'High-contrast monochrome archival formatting for all pages',
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Smart OCR Auto-Suggestions banner
            if (_suggestion.hasAny) ...[
              const SizedBox(height: OhSpacing.sm),
              Container(
                key: const Key('scan_ocr_suggestion_banner'),
                padding: OhSpacing.insetMd,
                decoration: BoxDecoration(
                  color: roles.attentionSurface,
                  borderRadius: OhRadii.lg,
                  border: Border.all(color: roles.attention),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.auto_awesome, color: roles.attention),
                        const SizedBox(width: OhSpacing.xs),
                        Expanded(
                          child: Text(
                            'OCR Auto-Suggestions Ready',
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: roles.attention,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    Text(
                      [
                        if (_suggestion.title != null)
                          'Title: ${_suggestion.title}',
                        if (_suggestion.category != null)
                          'Category: ${_suggestion.category!.shortLabel}',
                        if (_suggestion.expiresAt != null)
                          'Expires: ${dateFmt.format(_suggestion.expiresAt!.toLocal())}',
                        if (_suggestion.vitalNumber != null)
                          'ID/Policy: ${_suggestion.vitalNumber}',
                      ].join(' | '),
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    ElevatedButton.icon(
                      key: const Key('scan_apply_suggestions_button'),
                      onPressed: _applySuggestions,
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(Icons.check_circle_outline),
                      label: const Text('Apply Suggestions'),
                    ),
                  ],
                ),
              ),
            ],

            if (_statusMessage != null) ...[
              const SizedBox(height: OhSpacing.sm),
              Text(
                _statusMessage!,
                style: theme.textTheme.bodySmall?.copyWith(color: roles.info),
              ),
            ],

            const SizedBox(height: OhSpacing.md),
            Text('Staged Pages', style: theme.textTheme.titleSmall),
            const SizedBox(height: OhSpacing.xs),

            for (var i = 0; i < _pages.length; i++)
              Card(
                key: Key('scan_staged_page_$i'),
                margin: const EdgeInsets.only(bottom: OhSpacing.sm),
                child: Padding(
                  padding: OhSpacing.insetMd,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            _pages[i].enhanceHighContrastBw
                                ? Icons.contrast
                                : Icons.description_outlined,
                            color: _pages[i].enhanceHighContrastBw
                                ? roles.textPrimary
                                : roles.warmth,
                          ),
                          const SizedBox(width: OhSpacing.xs),
                          Expanded(
                            child: Text(
                              'Page ${i + 1}: ${_pages[i].title}',
                              style: theme.textTheme.titleSmall,
                            ),
                          ),
                          Text(
                            '${_pages[i].rotationDegrees} deg',
                            key: Key('scan_page_rotation_$i'),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: roles.textSecondary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _pages[i].bodyText.trim().isEmpty
                            ? 'Empty sheet (add text above or import a file)'
                            : _pages[i].bodyText.trim(),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: OhSpacing.sm),
                      Wrap(
                        spacing: OhSpacing.xs,
                        runSpacing: OhSpacing.xs,
                        children: [
                          OutlinedButton.icon(
                            key: Key('scan_page_up_$i'),
                            onPressed: i > 0 ? () => _movePage(i, -1) : null,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            icon: const Icon(Icons.arrow_upward),
                            label: const Text('Up'),
                          ),
                          OutlinedButton.icon(
                            key: Key('scan_page_down_$i'),
                            onPressed: i + 1 < _pages.length
                                ? () => _movePage(i, 1)
                                : null,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            icon: const Icon(Icons.arrow_downward),
                            label: const Text('Down'),
                          ),
                          OutlinedButton.icon(
                            key: Key('scan_page_rotate_$i'),
                            onPressed: () => _rotatePage(i),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            icon: const Icon(Icons.rotate_right),
                            label: const Text('90 deg'),
                          ),
                          OutlinedButton.icon(
                            key: Key('scan_page_bw_$i'),
                            onPressed: () => _togglePageBw(i),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            icon: Icon(
                              _pages[i].enhanceHighContrastBw
                                  ? Icons.check_circle
                                  : Icons.contrast,
                            ),
                            label: const Text('Crisp B&W'),
                          ),
                          if (_pages.length > 1)
                            TextButton.icon(
                              key: Key('scan_page_remove_$i'),
                              onPressed: () => _removePage(i),
                              style: TextButton.styleFrom(
                                foregroundColor: roles.urgency,
                                minimumSize: const Size(48, 48),
                              ),
                              icon: const Icon(Icons.delete_outline),
                              label: const Text('Remove'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

            const SizedBox(height: OhSpacing.sm),
            Text('Vault Metadata', style: theme.textTheme.titleSmall),
            const SizedBox(height: OhSpacing.xs),
            TextField(
              key: const Key('scan_title_field'),
              controller: _titleController,
              decoration: const InputDecoration(
                labelText: 'Compiled PDF Title',
                hintText: 'e.g. Auto Insurance Policy Packet',
              ),
            ),
            const SizedBox(height: OhSpacing.sm),
            Wrap(
              spacing: OhSpacing.xs,
              runSpacing: OhSpacing.xs,
              children: [
                for (final cat in DocumentCategory.values)
                  ChoiceChip(
                    selected: _category == cat,
                    avatar: Icon(cat.icon, size: 16),
                    label: Text(cat.shortLabel),
                    onSelected: (_) => setState(() => _category = cat),
                  ),
              ],
            ),
            const SizedBox(height: OhSpacing.sm),
            Wrap(
              spacing: OhSpacing.xs,
              runSpacing: OhSpacing.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  key: const Key('scan_expiry_button'),
                  onPressed: _pickExpiryDate,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  icon: const Icon(Icons.event_outlined),
                  label: Text(
                    _expiresAt == null
                        ? 'Set Expiry Date'
                        : 'Expires ${dateFmt.format(_expiresAt!.toLocal())}',
                  ),
                ),
                if (_expiresAt != null)
                  TextButton(
                    onPressed: () => setState(() => _expiresAt = null),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    child: const Text('Clear'),
                  ),
              ],
            ),
            const SizedBox(height: OhSpacing.xs),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _pinVitalCard,
              onChanged: (v) => setState(() => _pinVitalCard = v),
              title: const Text('Pin to Vital Wallet Cards'),
              subtitle: const Text('Quick masked access from Vault Home'),
            ),
            if (_pinVitalCard) ...[
              const SizedBox(height: OhSpacing.xs),
              TextField(
                key: const Key('scan_vital_number_field'),
                controller: _vitalNumberController,
                decoration: const InputDecoration(
                  labelText: 'ID / Policy Number (masked on card)',
                  hintText: 'e.g. AUTO-7741',
                ),
              ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            OhSpacing.md,
            OhSpacing.xs,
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
                  key: const Key('scan_compile_save_button'),
                  onPressed: _isCompiling ? null : _compileAndSave,
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 52),
                  ),
                  icon: _isCompiling
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.picture_as_pdf_outlined),
                  label: Text(
                    _isCompiling
                        ? 'Compiling Multi-Page PDF...'
                        : 'Compile & Save Multi-Page PDF (${_pages.length})',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _mimeFromExt(String? ext) {
    return switch ((ext ?? '').toLowerCase()) {
      'pdf' => 'application/pdf',
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'csv' => 'text/csv',
      'md' => 'text/markdown',
      _ => 'text/plain',
    };
  }

  static String _stripExt(String name) {
    final idx = name.lastIndexOf('.');
    return idx > 0 ? name.substring(0, idx) : name;
  }
}
