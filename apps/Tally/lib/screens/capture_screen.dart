import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/receipt.dart';
import '../services/ocr_engine.dart';
import '../state/tally_providers.dart';
import 'export_journal_sheet.dart';

/// Sample receipt fixture to let someone try parsing offline right away.
const String kSampleGroceryReceiptText = '''
TRADER JOE'S #142
450 OAK STREET
PORTLAND, OR 97204
2026-11-14 17:42

ORGANIC WHOLE MILK 1GAL       4.99
SOURDOUGH BOULE               3.99
BANANAS                       1.49
PAPER TOWELS 2PK              6.49 T
TYLENOL EXTRA STRENGTH        8.99 T
SUBTOTAL                     25.95
SALES TAX                     1.24
TOTAL                        27.19
VISA XXXX-4242               27.19
''';

/// One-handed capture, OCR import, and line-item category split editor screen.
class CaptureScreen extends ConsumerStatefulWidget {
  const CaptureScreen({
    super.key,
    this.existingReceipt,
  });

  final Receipt? existingReceipt;

  @override
  ConsumerState<CaptureScreen> createState() => _CaptureScreenState();
}

class _CaptureScreenState extends ConsumerState<CaptureScreen> {
  late final TextEditingController _ocrController;
  late final TextEditingController _imagePathController;
  late final TextEditingController _merchantController;
  late final TextEditingController _dateController;
  late final TextEditingController _taxController;
  late final TextEditingController _tipController;
  late final TextEditingController _totalController;

  late Receipt _draft;
  final OhUndoController _undoController = OhUndoController();
  String? _ocrNotice;
  bool _ocrRunning = false;
  int _manualLineCounter = 0;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingReceipt;
    final settings = ref.read(tallySettingsProvider);
    final now = ref.read(clockProvider)();

    _draft = existing ??
        Receipt(
          id: 'rcpt-${now.microsecondsSinceEpoch.toRadixString(36)}',
          merchant: '',
          date: DateTime(now.year, now.month, now.day),
          lineItems: const [],
          subtotalCents: 0,
          taxCents: 0,
          tipCents: 0,
          totalCents: 0,
          paymentAccount: settings.defaultPaymentAccount,
          parseConfidence: 0.0,
          createdAt: now.toUtc(),
        );

    _ocrController = TextEditingController(text: _draft.rawOcrText);
    _imagePathController = TextEditingController(text: _draft.imagePath ?? '');
    _merchantController = TextEditingController(text: _draft.merchant);
    _dateController = TextEditingController(text: _formatDate(_draft.date));
    _taxController =
        TextEditingController(text: _centsToPlainDecimal(_draft.taxCents));
    _tipController =
        TextEditingController(text: _centsToPlainDecimal(_draft.tipCents));
    _totalController =
        TextEditingController(text: _centsToPlainDecimal(_draft.totalCents));
  }

  @override
  void dispose() {
    _ocrController.dispose();
    _imagePathController.dispose();
    _merchantController.dispose();
    _dateController.dispose();
    _taxController.dispose();
    _tipController.dispose();
    _totalController.dispose();
    _undoController.dispose();
    super.dispose();
  }

  String _formatDate(DateTime d) {
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }

  String _centsToPlainDecimal(int cents) {
    final neg = cents < 0;
    final abs = cents.abs();
    return '${neg ? '-' : ''}${abs ~/ 100}.${(abs % 100).toString().padLeft(2, '0')}';
  }

  void _runParse({bool asExample = false}) {
    final raw = _ocrController.text.trim();
    if (raw.isEmpty) {
      setState(() {
        _ocrNotice = 'Paste receipt text or pick a local file first.';
      });
      return;
    }

    final parser = ref.read(receiptParserProvider);
    final settings = ref.read(tallySettingsProvider);
    final parsed = parser.parse(
      raw,
      defaultPaymentAccount: settings.defaultPaymentAccount,
      imagePath: _imagePathController.text.trim().isEmpty
          ? null
          : _imagePathController.text.trim(),
      receiptId: _draft.id,
    );

    setState(() {
      _draft = parsed.copyWith(
        exportedToGlean: _draft.exportedToGlean,
        exportedAt: _draft.exportedAt,
        isExample: asExample,
      );
      _merchantController.text = parsed.merchant;
      _dateController.text = _formatDate(parsed.date);
      _taxController.text = _centsToPlainDecimal(parsed.taxCents);
      _tipController.text = _centsToPlainDecimal(parsed.tipCents);
      _totalController.text = _centsToPlainDecimal(parsed.totalCents);
      _ocrNotice = null;
    });
  }

  Future<void> _pickReceiptFile() async {
    setState(() {
      _ocrRunning = true;
      _ocrNotice = null;
    });
    try {
      final picked = await ref.read(receiptFilePickerProvider)();
      if (!mounted) return;
      if (picked == null) {
        setState(() => _ocrRunning = false);
        return;
      }
      if (picked.path != null && picked.path!.isNotEmpty) {
        _imagePathController.text = picked.path!;
      }
      if (picked.textContent != null && picked.textContent!.trim().isNotEmpty) {
        _ocrController.text = picked.textContent!;
        setState(() => _ocrRunning = false);
        _runParse(asExample: false);
        return;
      }
      final engine = ref.read(ocrEngineProvider);
      final lowerName = picked.name.toLowerCase();
      final looksLikeImage = lowerName.endsWith('.jpg') ||
          lowerName.endsWith('.jpeg') ||
          lowerName.endsWith('.png') ||
          lowerName.endsWith('.webp');
      if (looksLikeImage && !engine.isNativeOcrAvailable) {
        setState(() {
          _ocrRunning = false;
          _ocrNotice =
              'On-device image OCR is not available in this build for ${picked.name}. '
              'Import a .txt or .ocr receipt text file, or paste receipt text directly.';
        });
        return;
      }
      if (picked.path != null && picked.path!.isNotEmpty) {
        setState(() => _ocrRunning = false);
        await _runLocalOcrFromPath();
        return;
      }
      setState(() {
        _ocrRunning = false;
        _ocrNotice =
            'Could not read ${picked.name} locally. Pick a .txt/.ocr file or paste receipt text.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _ocrRunning = false;
        _ocrNotice = 'Could not open the file picker. Paste receipt text instead.';
      });
    }
  }

  Future<void> _runLocalOcrFromPath() async {
    final path = _imagePathController.text.trim();
    if (path.isEmpty) {
      final hasNativeOcr = ref.read(nativeOcrAvailableProvider);
      setState(() {
        _ocrNotice = hasNativeOcr
            ? 'Enter a local file path (.txt/.ocr or receipt image) first.'
            : 'Enter a local .txt or .ocr file path first.';
      });
      return;
    }

    setState(() {
      _ocrRunning = true;
      _ocrNotice = null;
    });

    try {
      final engine = ref.read(ocrEngineProvider);
      final result = await engine.extractTextFromImage(path);
      if (!mounted) return;
      _ocrController.text = result.rawText;
      setState(() => _ocrRunning = false);
      _runParse(asExample: false);
    } on OcrEngineUnavailableException catch (err) {
      if (!mounted) return;
      setState(() {
        _ocrRunning = false;
        _ocrNotice = err.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _ocrRunning = false;
        _ocrNotice =
            'Could not read that file locally. Paste receipt text directly instead.';
      });
    }
  }

  void _loadSampleReceipt() {
    _ocrController.text = kSampleGroceryReceiptText.trim();
    _imagePathController.clear();
    _runParse(asExample: true);
  }

  void _clearOcrInput() {
    setState(() {
      _ocrController.clear();
      _imagePathController.clear();
      _ocrNotice = null;
      if (_draft.isExample) {
        _merchantController.clear();
        _taxController.text = '0.00';
        _tipController.text = '0.00';
        _totalController.text = '0.00';
        _draft = _draft.copyWith(
          merchant: '',
          lineItems: const [],
          subtotalCents: 0,
          taxCents: 0,
          tipCents: 0,
          totalCents: 0,
          rawOcrText: '',
          clearImagePath: true,
          parseConfidence: 0.0,
          isExample: false,
        );
      }
    });
  }

  Receipt _buildCurrentReceipt() {
    final parsedDate = DateTime.tryParse(_dateController.text.trim());
    final date = parsedDate != null
        ? DateTime(parsedDate.year, parsedDate.month, parsedDate.day)
        : _draft.date;
    final taxCents = parseDecimalToCents(_taxController.text) ?? _draft.taxCents;
    final tipCents = parseDecimalToCents(_tipController.text) ?? _draft.tipCents;
    final totalCents =
        parseDecimalToCents(_totalController.text) ?? _draft.totalCents;
    final lineSum =
        _draft.lineItems.fold<int>(0, (acc, item) => acc + item.totalCents);

    return _draft.copyWith(
      merchant: _merchantController.text.trim().isEmpty
          ? 'Unknown Merchant'
          : _merchantController.text.trim(),
      date: date,
      subtotalCents: lineSum,
      taxCents: taxCents,
      tipCents: tipCents,
      totalCents: totalCents,
      rawOcrText: _ocrController.text,
      imagePath: _imagePathController.text.trim().isEmpty
          ? null
          : _imagePathController.text.trim(),
      clearImagePath: _imagePathController.text.trim().isEmpty,
    );
  }

  void _syncTotalToItems() {
    final current = _buildCurrentReceipt();
    final expected = current.mathCheck.expectedTotalCents;
    setState(() {
      _draft = current.copyWith(totalCents: expected);
      _totalController.text = _centsToPlainDecimal(expected);
    });
  }

  void _addLineItem() {
    _manualLineCounter += 1;
    final newItem = ReceiptLineItem(
      id: 'manual-$_manualLineCounter-${DateTime.now().microsecondsSinceEpoch}',
      description: 'New item',
      quantity: 1.0,
      unitPriceCents: 0,
      totalCents: 0,
      category: ExpenseCategories.groceries,
    );
    setState(() {
      _draft = _buildCurrentReceipt().copyWith(
        lineItems: [..._draft.lineItems, newItem],
      );
    });
    _editLineItemDialog(newItem);
  }

  Future<void> _editLineItemDialog(ReceiptLineItem item) async {
    final descCtrl = TextEditingController(text: item.description);
    final qtyCtrl = TextEditingController(
      text: item.quantity == item.quantity.roundToDouble()
          ? item.quantity.toInt().toString()
          : item.quantity.toString(),
    );
    final totalCtrl =
        TextEditingController(text: _centsToPlainDecimal(item.totalCents));
    var selectedCategory = item.category;

    final updated = await showDialog<ReceiptLineItem>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Edit line item'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  key: const Key('line_item_desc_field'),
                  controller: descCtrl,
                  decoration: const InputDecoration(labelText: 'Item description'),
                ),
                const SizedBox(height: OhSpacing.sm),
                TextField(
                  key: const Key('line_item_qty_field'),
                  controller: qtyCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Quantity'),
                ),
                const SizedBox(height: OhSpacing.sm),
                TextField(
                  key: const Key('line_item_total_field'),
                  controller: totalCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Line total (${_draft.currency})',
                  ),
                ),
                const SizedBox(height: OhSpacing.sm),
                DropdownButtonFormField<String>(
                  key: const Key('line_item_category_dropdown'),
                  isExpanded: true,
                  initialValue: ExpenseCategories.selectable
                          .contains(selectedCategory)
                      ? selectedCategory
                      : ExpenseCategories.other,
                  decoration: const InputDecoration(labelText: 'Category'),
                  items: [
                    for (final cat in ExpenseCategories.selectable)
                      DropdownMenuItem(
                        value: cat,
                        child: Text(
                          ExpenseCategories.shortLabel(cat),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (val) {
                    if (val != null) {
                      setDialogState(() => selectedCategory = val);
                    }
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const Key('line_item_save_button'),
              onPressed: () {
                final qty = double.tryParse(qtyCtrl.text.trim()) ?? 1.0;
                final totalCents =
                    parseDecimalToCents(totalCtrl.text) ?? item.totalCents;
                final unitCents =
                    qty > 0 ? (totalCents / qty).round() : totalCents;
                Navigator.of(ctx).pop(
                  item.copyWith(
                    description: descCtrl.text.trim().isEmpty
                        ? item.description
                        : descCtrl.text.trim(),
                    quantity: qty <= 0 ? 1.0 : qty,
                    unitPriceCents: unitCents,
                    totalCents: totalCents,
                    category: selectedCategory,
                  ),
                );
              },
              style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
              child: const Text('Apply'),
            ),
          ],
        ),
      ),
    );

    descCtrl.dispose();
    qtyCtrl.dispose();
    totalCtrl.dispose();

    if (updated != null && mounted) {
      setState(() {
        final nextItems = [
          for (final li in _draft.lineItems)
            if (li.id == updated.id) updated else li,
        ];
        _draft = _buildCurrentReceipt().copyWith(lineItems: nextItems);
      });
    }
  }

  void _removeLineItem(String id) {
    final index = _draft.lineItems.indexWhere((i) => i.id == id);
    if (index < 0) return;
    final removed = _draft.lineItems[index];
    setState(() {
      final nextItems = List<ReceiptLineItem>.of(_draft.lineItems)
        ..removeAt(index);
      _draft = _buildCurrentReceipt().copyWith(lineItems: nextItems);
    });
    _undoController.show(
      message: 'Removed "${removed.description}"',
      onUndo: () async {
        if (!mounted) return;
        setState(() {
          final restored = List<ReceiptLineItem>.of(_draft.lineItems);
          final insertAt = index.clamp(0, restored.length);
          restored.insert(insertAt, removed);
          _draft = _buildCurrentReceipt().copyWith(lineItems: restored);
        });
      },
    );
  }

  Future<void> _saveReceipt() async {
    final finalReceipt = _buildCurrentReceipt();
    if (!mounted) return;
    Navigator.of(context).pop(finalReceipt);
  }

  Future<void> _previewExport() async {
    final current = _buildCurrentReceipt();
    await showExportJournalSheet(context, receipts: [current]);
  }

  @override
  Widget build(BuildContext context) {
    final current = _buildCurrentReceipt();
    final math = current.mathCheck;
    final ocrEngine = ref.watch(ocrEngineProvider);
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final isEditing = widget.existingReceipt != null;

    return Scaffold(
      appBar: AppBar(
        title: Text(isEditing ? 'Edit receipt' : 'Scan receipt'),
        actions: [
          if (!isEditing)
            OhBarActions(
              children: [
                OhBarAction(
                  icon: Icons.science_outlined,
                  label: 'Sample',
                  semanticLabel: 'Load sample receipt',
                  onPressed: _loadSampleReceipt,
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
            _MathCheckBanner(
              receipt: current,
              math: math,
              onSyncTotal: _syncTotalToItems,
            ),
            const SizedBox(height: OhSpacing.md),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(OhSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Receipt text',
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    Text(
                      ocrEngine.isNativeOcrAvailable
                          ? 'Pick a receipt image or .txt file, or paste receipt text. Parsing stays offline.'
                          : 'Paste text or pick a .txt/.ocr file. On-device image OCR is not linked in this build.',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    TextField(
                      key: const Key('ocr_text_input'),
                      controller: _ocrController,
                      minLines: 4,
                      maxLines: 6,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: 'Paste receipt OCR text here...',
                      ),
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    Wrap(
                      spacing: OhSpacing.sm,
                      runSpacing: OhSpacing.sm,
                      children: [
                        FilledButton.icon(
                          key: const Key('parse_receipt_button'),
                          onPressed: _runParse,
                          icon: const Icon(Icons.auto_fix_high),
                          label: const Text('Parse receipt'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                        ),
                        OutlinedButton.icon(
                          key: const Key('pick_receipt_file_button'),
                          onPressed: _ocrRunning ? null : _pickReceiptFile,
                          icon: const Icon(Icons.folder_open_outlined),
                          label: Text(
                            _ocrRunning ? 'Reading...' : 'Pick file',
                          ),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                        ),
                        if (_ocrController.text.isNotEmpty)
                          TextButton.icon(
                            key: const Key('clear_ocr_text_button'),
                            onPressed: _clearOcrInput,
                            icon: const Icon(Icons.clear),
                            label: const Text('Clear'),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    Theme(
                      data: theme.copyWith(dividerColor: Colors.transparent),
                      child: ExpansionTile(
                        key: const Key('advanced_local_path_tile'),
                        tilePadding: EdgeInsets.zero,
                        childrenPadding: const EdgeInsets.only(
                          bottom: OhSpacing.xs,
                        ),
                        title: Text(
                          'Advanced: Local file path',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: roles.textSecondary,
                          ),
                        ),
                        children: [
                          TextField(
                            key: const Key('ocr_image_path_input'),
                            controller: _imagePathController,
                            decoration: const InputDecoration(
                              labelText: 'Local file path',
                              hintText: 'receipt.txt',
                            ),
                          ),
                          const SizedBox(height: OhSpacing.xs),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              key: const Key('run_local_ocr_button'),
                              onPressed:
                                  _ocrRunning ? null : _runLocalOcrFromPath,
                              icon:
                                  const Icon(Icons.document_scanner_outlined),
                              label: Text(
                                _ocrRunning
                                    ? 'Reading local file...'
                                    : 'Import from local path',
                              ),
                              style: TextButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_ocrNotice != null) ...[
                      const SizedBox(height: OhSpacing.xs),
                      Container(
                        padding: const EdgeInsets.all(OhSpacing.sm),
                        decoration: BoxDecoration(
                          color: roles.warningSurface,
                          borderRadius: OhRadii.sm,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              color: roles.warningIcon,
                            ),
                            const SizedBox(width: OhSpacing.sm),
                            Expanded(
                              child: Text(
                                _ocrNotice!,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: roles.warningText,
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
            ),
            const SizedBox(height: OhSpacing.md),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(OhSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Receipt details',
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    TextField(
                      key: const Key('merchant_field'),
                      controller: _merchantController,
                      decoration: const InputDecoration(labelText: 'Merchant'),
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    TextField(
                      key: const Key('date_field'),
                      controller: _dateController,
                      decoration: const InputDecoration(
                        labelText: 'Date (YYYY-MM-DD)',
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    DropdownButtonFormField<String>(
                      key: const Key('payment_account_dropdown'),
                      isExpanded: true,
                      initialValue: PaymentAccounts.presets
                              .contains(_draft.paymentAccount)
                          ? _draft.paymentAccount
                          : PaymentAccounts.creditCard,
                      decoration:
                          const InputDecoration(labelText: 'Payment account'),
                      items: [
                        for (final acct in PaymentAccounts.presets)
                          DropdownMenuItem(
                            value: acct,
                            child: Text(
                              acct,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          setState(() {
                            _draft = _draft.copyWith(paymentAccount: val);
                          });
                        }
                      },
                    ),
                    const SizedBox(height: OhSpacing.sm),
                    Wrap(
                      spacing: OhSpacing.sm,
                      runSpacing: OhSpacing.sm,
                      children: [
                        SizedBox(
                          width: 132,
                          child: TextField(
                            key: const Key('tax_field'),
                            controller: _taxController,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: InputDecoration(
                              labelText: 'Tax (${_draft.currency})',
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        SizedBox(
                          width: 132,
                          child: TextField(
                            key: const Key('tip_field'),
                            controller: _tipController,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: InputDecoration(
                              labelText: 'Tip (${_draft.currency})',
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        SizedBox(
                          width: 132,
                          child: TextField(
                            key: const Key('total_field'),
                            controller: _totalController,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: InputDecoration(
                              labelText: 'Total (${_draft.currency})',
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: OhSpacing.md),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Line items (${current.lineItems.length})',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                OutlinedButton.icon(
                  key: const Key('add_line_item_button'),
                  onPressed: _addLineItem,
                  icon: const Icon(Icons.add),
                  label: const Text('Add item'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                ),
              ],
            ),
            const SizedBox(height: OhSpacing.sm),
            if (current.lineItems.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(OhSpacing.md),
                  child: Text(
                    'No line items yet. Parse receipt text above or tap Add item to split categories manually.',
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              )
            else
              for (final item in current.lineItems)
                Padding(
                  padding: const EdgeInsets.only(bottom: OhSpacing.sm),
                  child: Card(
                    child: InkWell(
                      borderRadius: OhRadii.lg,
                      onTap: () => _editLineItemDialog(item),
                      child: Padding(
                        padding: const EdgeInsets.all(OhSpacing.md),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Text(
                                    item.description,
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      color: roles.textPrimary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: OhSpacing.sm),
                                Text(
                                  formatCents(
                                    item.totalCents,
                                    currency: current.currency,
                                  ),
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    color: roles.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: OhSpacing.xs),
                            Wrap(
                              spacing: OhSpacing.sm,
                              runSpacing: OhSpacing.xs,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: OhSpacing.sm,
                                    vertical: OhSpacing.xs,
                                  ),
                                  decoration: BoxDecoration(
                                    color: roles.attentionSurface,
                                    borderRadius: OhRadii.sm,
                                  ),
                                  child: Text(
                                    ExpenseCategories.shortLabel(item.category),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: roles.attention,
                                    ),
                                  ),
                                ),
                                if (item.quantity != 1.0)
                                  Text(
                                    'Qty ${item.quantity}',
                                    style: theme.textTheme.bodySmall,
                                  ),
                                TextButton.icon(
                                  onPressed: () => _editLineItemDialog(item),
                                  icon: const Icon(Icons.edit_outlined, size: 18),
                                  label: const Text('Edit'),
                                  style: TextButton.styleFrom(
                                    minimumSize: const Size(48, 48),
                                  ),
                                ),
                                TextButton.icon(
                                  onPressed: () => _removeLineItem(item.id),
                                  icon: Icon(
                                    Icons.delete_outline,
                                    size: 18,
                                    color: roles.urgency,
                                  ),
                                  label: Text(
                                    'Remove',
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
                  ),
                ),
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
                      key: const Key('save_receipt_button'),
                      onPressed: _saveReceipt,
                      icon: const Icon(Icons.check),
                      label: Text(isEditing ? 'Save changes' : 'Save receipt'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                      ),
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    OutlinedButton.icon(
                      key: const Key('preview_journal_button'),
                      onPressed: _previewExport,
                      icon: const Icon(Icons.code),
                      label: const Text('Preview Glean .journal'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                      ),
                    ),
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

class _MathCheckBanner extends StatelessWidget {
  const _MathCheckBanner({
    required this.receipt,
    required this.math,
    required this.onSyncTotal,
  });

  final Receipt receipt;
  final MathCheckResult math;
  final VoidCallback onSyncTotal;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final hasMismatch = receipt.hasMathDiscrepancy;
    final hasItems = receipt.lineItems.isNotEmpty;

    final Color bg;
    final Color fg;
    final IconData icon;
    final String headline;
    final String detail;

    if (!hasItems && receipt.totalCents == 0) {
      bg = roles.attentionSurface;
      fg = roles.attention;
      icon = Icons.info_outline;
      headline = 'Ready to parse';
      detail = 'Paste OCR text and tap Parse receipt to verify totals.';
    } else if (hasMismatch) {
      bg = roles.warningSurface;
      fg = roles.warningText;
      icon = Icons.warning_amber_rounded;
      headline =
          'Math mismatch (${formatCents(math.discrepancyCents, currency: receipt.currency)})';
      detail =
          'Items ${formatCents(math.lineItemsSumCents, currency: receipt.currency)} + '
          'tax ${formatCents(math.taxCents, currency: receipt.currency)}'
          '${math.tipCents != 0 ? ' + tip ${formatCents(math.tipCents, currency: receipt.currency)}' : ''} '
          '= ${formatCents(math.expectedTotalCents, currency: receipt.currency)}, '
          'recorded total is ${formatCents(math.recordedTotalCents, currency: receipt.currency)}.';
    } else {
      bg = roles.successSurface;
      fg = roles.success;
      icon = Icons.verified_outlined;
      final pct = (receipt.parseConfidence * 100).round();
      headline = 'Math balanced (confidence $pct%)';
      detail =
          'Items ${formatCents(math.lineItemsSumCents, currency: receipt.currency)} + '
          'tax ${formatCents(math.taxCents, currency: receipt.currency)}'
          '${math.tipCents != 0 ? ' + tip ${formatCents(math.tipCents, currency: receipt.currency)}' : ''} '
          '= ${formatCents(math.recordedTotalCents, currency: receipt.currency)}.';
    }

    return Container(
      key: const Key('math_check_banner'),
      padding: const EdgeInsets.all(OhSpacing.md),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: OhRadii.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: hasMismatch ? roles.warningIcon : fg),
              const SizedBox(width: OhSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      headline,
                      style: theme.textTheme.titleSmall?.copyWith(color: fg),
                    ),
                    const SizedBox(height: OhSpacing.xs),
                    Text(
                      detail,
                      style: theme.textTheme.bodySmall?.copyWith(color: fg),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (hasMismatch) ...[
            const SizedBox(height: OhSpacing.sm),
            OutlinedButton.icon(
              key: const Key('sync_total_button'),
              onPressed: onSyncTotal,
              icon: const Icon(Icons.calculate_outlined),
              label: Text(
                'Set total to ${formatCents(math.expectedTotalCents, currency: receipt.currency)}',
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: fg,
                side: BorderSide(color: fg),
                minimumSize: const Size(48, 48),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
