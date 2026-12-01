import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/signature_model.dart';
import '../models/vault_document.dart';
import '../services/pdf_parser.dart';
import '../state/folio_providers.dart';
import '../widgets/signature_pad.dart';

/// Built-in Multi-Page PDF Reader & Interactive Tap-to-Place Form/Signature
/// Studio for OpenHearth Folio.
///
/// Supports multi-page PDF viewing with proportional document sheet rendering,
/// zoom controls (75% - 250%), horizontal thumbnail scrubber rail, in-document
/// search with match jumping, persistent page bookmarks, and interactive
/// tap-to-place/drag stamps (`Signature`, `Initials`, `Date`, `Check`, `Text`)
/// flattened into a linked encrypted signed PDF revision.
class PdfReaderScreen extends ConsumerStatefulWidget {
  const PdfReaderScreen({
    super.key,
    required this.documentId,
    this.viewSignedRevision = false,
    this.revisionId,
    this.initialStampMode = false,
  });

  final String documentId;
  final bool viewSignedRevision;
  final String? revisionId;
  final bool initialStampMode;

  @override
  ConsumerState<PdfReaderScreen> createState() => _PdfReaderScreenState();
}

class _PdfReaderScreenState extends ConsumerState<PdfReaderScreen> {
  final _scrollController = ScrollController();
  final _zoomController = TransformationController();
  final _searchController = TextEditingController();
  final _signerNameController = TextEditingController();
  final _initialsController = TextEditingController();
  final _customTextController = TextEditingController();

  ParsedPdfDocument? _parsedDoc;
  Uint8List? _imageBytes;
  bool _isLoading = true;
  bool _isSavingRevision = false;
  String? _loadErrorMessage;
  String? _statusMessage;

  int _currentPageIndex = 0;
  double _zoom = 1.0;

  // Search state
  bool _searchOpen = false;
  String _searchQuery = '';
  List<PdfSearchMatch> _matches = const [];
  int _activeMatchIndex = 0;

  // Interactive tap-to-place stamp mode state
  bool _stampMode = false;
  PdfStampKind _activeTool = PdfStampKind.signature;
  final List<PdfPlacedStamp> _placedStamps = <PdfPlacedStamp>[];
  String? _selectedStampId;
  List<SignatureStroke> _activeSignatureStrokes = const [];
  SignatureInkColor _activeInk = SignatureInkColor.charcoal;
  int _stampSequence = 0;

  @override
  void initState() {
    super.initState();
    _stampMode = widget.initialStampMode;
    _customTextController.text = 'Approved';
    _bootstrapReader();
  }

  @override
  void dispose() {
    if (_imageBytes != null) {
      _imageBytes!.fillRange(0, _imageBytes!.length, 0);
      _imageBytes = null;
    }
    _scrollController.dispose();
    _zoomController.dispose();
    _searchController.dispose();
    _signerNameController.dispose();
    _initialsController.dispose();
    _customTextController.dispose();
    super.dispose();
  }

  Future<void> _bootstrapReader() async {
    setState(() {
      _isLoading = true;
      _loadErrorMessage = null;
    });
    try {
      await ref.read(folioVaultProvider.notifier).initialize();
      if (!mounted) return;
      final vaultState = ref.read(folioVaultProvider);
      final doc = vaultState.documents.cast<VaultDocument?>().firstWhere(
            (d) => d?.id == widget.documentId,
            orElse: () => null,
          );
      if (doc == null) {
        if (!mounted) return;
        setState(() {
          _isLoading = false;
          _loadErrorMessage = 'This document is no longer in the active vault.';
        });
        return;
      }

      // Pre-load saved signature if available for instant 1-tap placement.
      if (vaultState.savedSignatures.isNotEmpty) {
        final firstSig = vaultState.savedSignatures.first;
        _activeSignatureStrokes = firstSig.strokes;
        _activeInk = SignatureInkColor.fromHex(firstSig.inkHex);
        _signerNameController.text = firstSig.signerName;
        _initialsController.text = _deriveInitials(firstSig.signerName);
      } else {
        _signerNameController.text = doc.signerName ?? 'Household Member';
        _initialsController.text = _deriveInitials(_signerNameController.text);
      }

      final notifier = ref.read(folioVaultProvider.notifier);
      Uint8List? bytes;
      var viewingSigned = false;
      if (widget.revisionId != null) {
        bytes = await notifier.readSignedRevisionBytes(
          doc.id,
          widget.revisionId!,
        );
        viewingSigned = bytes != null;
      } else if (widget.viewSignedRevision && doc.isSigned) {
        bytes = await notifier.readSignedPdfBytes(doc.id);
        viewingSigned = bytes != null;
      }
      bytes ??= await notifier.readDocumentBytes(doc.id);

      final isImageDoc =
          !viewingSigned && doc.mimeType.toLowerCase().startsWith('image/');
      final decryptedImage = isImageDoc ? Uint8List.fromList(bytes) : null;

      final parser = ref.read(pdfParserProvider);
      final parsed = parser.parse(
        bytes,
        fallbackTitle: doc.title,
        fallbackText: doc.ocrText.isNotEmpty ? doc.ocrText : doc.notes,
      );

      if (!mounted) {
        decryptedImage?.fillRange(0, decryptedImage.length, 0);
        return;
      }
      if (_imageBytes != null) {
        _imageBytes!.fillRange(0, _imageBytes!.length, 0);
      }
      setState(() {
        _parsedDoc = parsed;
        _imageBytes = decryptedImage;
        _currentPageIndex = 0;
        _isLoading = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _loadErrorMessage =
            'Could not decrypt or open this document right now. Try again.';
      });
    }
  }

  void _updateSearch(String query) {
    final parsed = _parsedDoc;
    if (parsed == null) return;
    final found = parsed.search(query);
    setState(() {
      _searchQuery = query;
      _matches = found;
      _activeMatchIndex = 0;
      if (found.isNotEmpty) {
        _currentPageIndex = found.first.pageIndex;
      }
    });
  }

  void _jumpMatch(int delta) {
    if (_matches.isEmpty) return;
    setState(() {
      _activeMatchIndex =
          (_activeMatchIndex + delta + _matches.length) % _matches.length;
      _currentPageIndex = _matches[_activeMatchIndex].pageIndex;
    });
  }

  Future<void> _toggleBookmark(VaultDocument doc) async {
    await ref
        .read(folioVaultProvider.notifier)
        .togglePageBookmark(doc.id, _currentPageIndex);
  }

  void _setZoom(double next) {
    final clamped = next.clamp(0.75, 4.0);
    _zoomController.value = Matrix4.diagonal3Values(clamped, clamped, 1.0);
    setState(() {
      _zoom = clamped;
    });
  }

  void _toggleDoubleTapZoom() {
    if (_zoom > 1.15) {
      _setZoom(1.0);
    } else {
      _setZoom(2.0);
    }
  }

  void _syncZoomFromController() {
    final scale = _zoomController.value.getMaxScaleOnAxis().clamp(0.75, 4.0);
    if ((scale - _zoom).abs() >= 0.01) {
      setState(() {
        _zoom = scale;
      });
    }
  }

  Future<void> _openSignatureCaptureSheet() async {
    final controller = SignaturePadController(
      initialStrokes: _activeSignatureStrokes,
      initialInk: _activeInk,
    );
    final savedSigs = ref.read(folioVaultProvider).savedSignatures;

    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            OhSpacing.md,
            OhSpacing.xs,
            OhSpacing.md,
            OhSpacing.lg + MediaQuery.viewInsetsOf(sheetContext).bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Signature Stamp Ink',
                style: Theme.of(sheetContext).textTheme.titleLarge,
              ),
              const SizedBox(height: OhSpacing.xs),
              Text(
                'Draw or choose a saved signature, then tap anywhere on any PDF page to place it.',
                style: Theme.of(sheetContext).textTheme.bodySmall,
              ),
              if (savedSigs.isNotEmpty) ...[
                const SizedBox(height: OhSpacing.sm),
                Wrap(
                  spacing: OhSpacing.xs,
                  runSpacing: OhSpacing.xs,
                  children: [
                    for (final sig in savedSigs)
                      OutlinedButton.icon(
                        onPressed: () {
                          _signerNameController.text = sig.signerName;
                          _initialsController.text =
                              _deriveInitials(sig.signerName);
                          controller.loadStrokes(
                            sig.strokes,
                            ink: SignatureInkColor.fromHex(sig.inkHex),
                          );
                        },
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        icon: const Icon(Icons.draw_outlined),
                        label: Text(sig.label),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: OhSpacing.sm),
              TextField(
                key: const Key('reader_signer_name_field'),
                controller: _signerNameController,
                decoration: const InputDecoration(
                  labelText: 'Signer Name',
                ),
              ),
              const SizedBox(height: OhSpacing.sm),
              SignaturePad(controller: controller, canvasHeight: 168),
              const SizedBox(height: OhSpacing.md),
              ElevatedButton.icon(
                key: const Key('reader_apply_signature_button'),
                onPressed: () {
                  if (controller.isEmpty) return;
                  Navigator.of(sheetContext).pop(true);
                },
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 48),
                ),
                icon: const Icon(Icons.check),
                label: const Text('Use Signature for Placement'),
              ),
            ],
          ),
        );
      },
    );

    if (result == true && !controller.isEmpty && mounted) {
      setState(() {
        _activeSignatureStrokes = controller.allStrokes;
        _activeInk = controller.ink;
        if (_initialsController.text.trim().isEmpty) {
          _initialsController.text =
              _deriveInitials(_signerNameController.text);
        }
        _statusMessage = 'Signature ready. Tap anywhere on the page to place.';
      });
    }
    controller.dispose();
  }

  Future<void> _placeStampAt(double normX, double normY) async {
    if (!_stampMode) return;

    if (_activeTool == PdfStampKind.signature &&
        _activeSignatureStrokes.isEmpty) {
      await _openSignatureCaptureSheet();
      if (_activeSignatureStrokes.isEmpty || !mounted) return;
    }

    final now = ref.read(folioClockProvider).now().toUtc();
    final dateStr = DateFormat('yyyy-MM-dd').format(now);
    final signerName = _signerNameController.text.trim().isEmpty
        ? 'Household Member'
        : _signerNameController.text.trim();

    final String stampText = switch (_activeTool) {
      PdfStampKind.signature => signerName,
      PdfStampKind.initials => _initialsController.text.trim().isEmpty
          ? _deriveInitials(signerName)
          : _initialsController.text.trim().toUpperCase(),
      PdfStampKind.date => dateStr,
      PdfStampKind.checkmark => '✓',
      PdfStampKind.textField => _customTextController.text.trim().isEmpty
          ? 'Verified'
          : _customTextController.text.trim(),
    };

    _stampSequence++;
    final stamp = PdfPlacedStamp(
      id: 'stamp_$_stampSequence',
      pageIndex: _currentPageIndex,
      x: normX.clamp(0.08, 0.92),
      y: normY.clamp(0.08, 0.92),
      kind: _activeTool,
      scale: 1.0,
      text: stampText,
      strokes: _activeTool == PdfStampKind.signature
          ? _activeSignatureStrokes
          : const [],
      inkHex: _activeInk.hex,
      signerName: signerName,
    );

    setState(() {
      _placedStamps.add(stamp);
      _selectedStampId = stamp.id;
      _statusMessage =
          'Placed ${_activeTool.label} on page ${_currentPageIndex + 1}. Drag to reposition.';
    });
  }

  void _moveStamp(String stampId, double dxNorm, double dyNorm) {
    final idx = _placedStamps.indexWhere((s) => s.id == stampId);
    if (idx < 0) return;
    final current = _placedStamps[idx];
    setState(() {
      _selectedStampId = stampId;
      _placedStamps[idx] = current.copyWith(
        x: (current.x + dxNorm).clamp(0.06, 0.94),
        y: (current.y + dyNorm).clamp(0.06, 0.94),
      );
    });
  }

  void _scaleSelectedStamp(double delta) {
    final id = _selectedStampId;
    if (id == null) return;
    final idx = _placedStamps.indexWhere((s) => s.id == id);
    if (idx < 0) return;
    final current = _placedStamps[idx];
    setState(() {
      _placedStamps[idx] = current.copyWith(
        scale: (current.scale + delta).clamp(0.6, 1.8),
      );
    });
  }

  void _removeSelectedStamp() {
    final id = _selectedStampId;
    if (id == null) return;
    setState(() {
      _placedStamps.removeWhere((s) => s.id == id);
      _selectedStampId =
          _placedStamps.isNotEmpty ? _placedStamps.last.id : null;
    });
  }

  Future<void> _flattenAndSaveRevision(VaultDocument doc) async {
    final parsed = _parsedDoc;
    if (parsed == null || _placedStamps.isEmpty) return;

    final signerName = _signerNameController.text.trim().isEmpty
        ? 'Household Member'
        : _signerNameController.text.trim();

    setState(() {
      _isSavingRevision = true;
      _statusMessage = null;
    });

    try {
      final outcome =
          await ref.read(folioVaultProvider.notifier).stampDocumentPages(
                document: doc,
                pages: parsed.pages,
                stamps: List<PdfPlacedStamp>.from(_placedStamps),
                signerName: signerName,
              );

      // Re-parse the newly flattened signed PDF so the reader immediately shows it.
      final freshParsed = ref.read(pdfParserProvider).parse(
            outcome.result.pdfBytes,
            fallbackTitle: doc.title,
          );

      if (!mounted) return;
      final revCount = outcome.document.signedRevisions.length;
      setState(() {
        _isSavingRevision = false;
        _parsedDoc = freshParsed;
        _currentPageIndex =
            _currentPageIndex.clamp(0, math.max(0, freshParsed.pageCount - 1));
        _placedStamps.clear();
        _selectedStampId = null;
        _stampMode = false;
        _statusMessage =
            'Saved Signed Revision #$revCount (${outcome.result.stampCount} stamps encrypted in vault).';
      });
      if (_scrollController.hasClients) {
        await _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    } on Object {
      if (!mounted) return;
      setState(() {
        _isSavingRevision = false;
        _statusMessage =
            'Could not flatten and save this signed revision right now.';
      });
    }
  }

  static String _deriveInitials(String name) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return 'HM';
    if (parts.length == 1) {
      return parts.first
          .substring(0, math.min(2, parts.first.length))
          .toUpperCase();
    }
    return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);
    final vaultState = ref.watch(folioVaultProvider);
    final doc = vaultState.documents.cast<VaultDocument?>().firstWhere(
          (d) => d?.id == widget.documentId,
          orElse: () => null,
        );

    final isCurrentBookmarked =
        doc != null && doc.bookmarkedPages.contains(_currentPageIndex);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          doc?.title ?? 'PDF Reader',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (doc != null && _parsedDoc != null)
            OhBarActions(
              children: [
                OhBarAction(
                  key: const Key('pdf_search_toggle_action'),
                  icon: _searchOpen ? Icons.search_off : Icons.search,
                  label: 'Search',
                  semanticLabel: 'Search inside PDF',
                  onPressed: () {
                    setState(() {
                      _searchOpen = !_searchOpen;
                      if (!_searchOpen) {
                        _searchController.clear();
                        _searchQuery = '';
                        _matches = const [];
                      }
                    });
                  },
                ),
                OhBarAction(
                  key: const Key('pdf_bookmark_action'),
                  icon: isCurrentBookmarked
                      ? Icons.bookmark
                      : Icons.bookmark_border,
                  label: isCurrentBookmarked ? 'Saved' : 'Mark',
                  semanticLabel: isCurrentBookmarked
                      ? 'Remove page bookmark'
                      : 'Bookmark this page',
                  onPressed: () => _toggleBookmark(doc),
                ),
                OhBarAction(
                  key: const Key('pdf_stamp_mode_action'),
                  icon: _stampMode ? Icons.check : Icons.draw_outlined,
                  label: _stampMode ? 'Done' : 'Stamp',
                  semanticLabel: 'Toggle form and signature placement tools',
                  onPressed: () {
                    setState(() {
                      _stampMode = !_stampMode;
                      if (_stampMode) {
                        _statusMessage =
                            'Tap anywhere on the page to place ${_activeTool.label}.';
                      }
                    });
                  },
                ),
              ],
            ),
        ],
      ),
      body: OhPage(
        child: _buildBody(context, theme, roles, doc),
      ),
      bottomNavigationBar: doc != null && _stampMode && _placedStamps.isNotEmpty
          ? SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  OhSpacing.md,
                  OhSpacing.xs,
                  OhSpacing.md,
                  OhSpacing.sm,
                ),
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints:
                        const BoxConstraints(maxWidth: OhPage.phoneMaxWidth),
                    child: SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        key: const Key('pdf_flatten_save_button'),
                        onPressed: _isSavingRevision
                            ? null
                            : () => _flattenAndSaveRevision(doc),
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size(double.infinity, 52),
                        ),
                        icon: _isSavingRevision
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.verified_outlined),
                        label: Text(
                          _isSavingRevision
                              ? 'Flattening PDF...'
                              : 'Flatten & Save Signed Revision (${_placedStamps.length})',
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            )
          : null,
    );
  }

  Widget _buildBody(
    BuildContext context,
    ThemeData theme,
    OhColorRoles roles,
    VaultDocument? doc,
  ) {
    if (_isLoading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: OhSpacing.md),
            Text('Decrypting and parsing document pages...'),
          ],
        ),
      );
    }

    if (_loadErrorMessage != null || doc == null || _parsedDoc == null) {
      return OhErrorState(
        title: 'Unable to open document',
        message:
            _loadErrorMessage ?? 'This document could not be loaded right now.',
        onRetry: _bootstrapReader,
      );
    }

    final parsed = _parsedDoc!;
    final safeIndex = _currentPageIndex.clamp(0, parsed.pageCount - 1);
    final currentPage = parsed.pages[safeIndex];
    final pageStamps =
        _placedStamps.where((s) => s.pageIndex == safeIndex).toList();
    final selectedStamp = _placedStamps.cast<PdfPlacedStamp?>().firstWhere(
          (s) => s?.id == _selectedStampId,
          orElse: () => null,
        );
    final isBookmarked = doc.bookmarkedPages.contains(safeIndex);

    return ListView(
      controller: _scrollController,
      padding: const EdgeInsets.only(
        top: OhSpacing.xs,
        bottom: OhSpacing.xl,
      ),
      children: [
        // In-document search bar
        if (_searchOpen) ...[
          Card(
            child: Padding(
              padding: OhSpacing.insetSm,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    key: const Key('pdf_search_field'),
                    controller: _searchController,
                    onChanged: _updateSearch,
                    decoration: InputDecoration(
                      hintText: 'Search text across all pages',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _searchQuery.isNotEmpty
                          ? IconButton(
                              tooltip: 'Clear document search',
                              onPressed: () {
                                _searchController.clear();
                                _updateSearch('');
                              },
                              icon: const Icon(Icons.close),
                            )
                          : null,
                    ),
                  ),
                  if (_searchQuery.trim().isNotEmpty) ...[
                    const SizedBox(height: OhSpacing.xs),
                    Wrap(
                      spacing: OhSpacing.xs,
                      runSpacing: OhSpacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      alignment: WrapAlignment.spaceBetween,
                      children: [
                        Text(
                          key: const Key('pdf_search_match_counter'),
                          _matches.isEmpty
                              ? '0 matches'
                              : 'Match ${_activeMatchIndex + 1} of ${_matches.length} (Page ${_matches[_activeMatchIndex].pageIndex + 1})',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: _matches.isEmpty
                                ? roles.textSecondary
                                : roles.attention,
                          ),
                        ),
                        Wrap(
                          spacing: OhSpacing.xs,
                          children: [
                            OutlinedButton.icon(
                              key: const Key('pdf_search_prev_button'),
                              onPressed:
                                  _matches.isEmpty ? null : () => _jumpMatch(-1),
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                              icon: const Icon(Icons.keyboard_arrow_up),
                              label: const Text('Prev'),
                            ),
                            OutlinedButton.icon(
                              key: const Key('pdf_search_next_button'),
                              onPressed:
                                  _matches.isEmpty ? null : () => _jumpMatch(1),
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                              icon: const Icon(Icons.keyboard_arrow_down),
                              label: const Text('Next'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: OhSpacing.sm),
        ],

        if (_statusMessage != null) ...[
          Container(
            padding: OhSpacing.insetSm,
            decoration: BoxDecoration(
              color: roles.successSurface,
              borderRadius: OhRadii.md,
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline, size: 18, color: roles.success),
                const SizedBox(width: OhSpacing.xs),
                Expanded(
                  child: Text(
                    _statusMessage!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: roles.success,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: OhSpacing.sm),
        ],

        // Interactive Tap-to-Place Form & Signature Toolkit panel
        if (_stampMode) ...[
          Card(
            child: Padding(
              padding: OhSpacing.insetSm,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Tap-to-Place Form & Signature Tools',
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  Wrap(
                    spacing: OhSpacing.xs,
                    runSpacing: OhSpacing.xs,
                    children: [
                      for (final kind in PdfStampKind.values)
                        _ToolChoicePill(
                          key: Key('stamp_tool_${kind.name}'),
                          kind: kind,
                          selected: _activeTool == kind,
                          onTap: () => setState(() => _activeTool = kind),
                        ),
                    ],
                  ),
                  const SizedBox(height: OhSpacing.sm),
                  if (_activeTool == PdfStampKind.signature)
                    Wrap(
                      spacing: OhSpacing.xs,
                      runSpacing: OhSpacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        OutlinedButton.icon(
                          key: const Key('reader_draw_signature_button'),
                          onPressed: _openSignatureCaptureSheet,
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.draw_outlined),
                          label: Text(
                            _activeSignatureStrokes.isEmpty
                                ? 'Draw Signature Ink'
                                : 'Change Signature (${_activeSignatureStrokes.length} strokes)',
                          ),
                        ),
                      ],
                    ),
                  if (_activeTool == PdfStampKind.initials)
                    TextField(
                      key: const Key('reader_initials_field'),
                      controller: _initialsController,
                      decoration: const InputDecoration(
                        labelText: 'Initials Text',
                        hintText: 'e.g. ME',
                      ),
                    ),
                  if (_activeTool == PdfStampKind.textField)
                    TextField(
                      key: const Key('reader_custom_text_field'),
                      controller: _customTextController,
                      decoration: const InputDecoration(
                        labelText: 'Custom Form Field Text',
                        hintText: 'e.g. 42 Maple St, Apt 3B',
                      ),
                    ),
                  if (selectedStamp != null) ...[
                    const SizedBox(height: OhSpacing.sm),
                    Wrap(
                      spacing: OhSpacing.xs,
                      runSpacing: OhSpacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Selected ${selectedStamp.kind.label} (${(selectedStamp.scale * 100).round()}%)',
                          style: theme.textTheme.labelMedium,
                        ),
                        OutlinedButton(
                          key: const Key('stamp_scale_down_button'),
                          onPressed: () => _scaleSelectedStamp(-0.15),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          child: const Text('A-'),
                        ),
                        OutlinedButton(
                          key: const Key('stamp_scale_up_button'),
                          onPressed: () => _scaleSelectedStamp(0.15),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          child: const Text('A+'),
                        ),
                        TextButton.icon(
                          key: const Key('stamp_remove_button'),
                          onPressed: _removeSelectedStamp,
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
                ],
              ),
            ),
          ),
          const SizedBox(height: OhSpacing.sm),
        ],

        // Page navigation + Zoom bar (wraps safely at 320dp x 2.0x)
        Wrap(
          spacing: OhSpacing.xs,
          runSpacing: OhSpacing.xs,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Wrap(
              spacing: OhSpacing.xs,
              runSpacing: OhSpacing.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton(
                  key: const Key('pdf_prev_page_button'),
                  onPressed: safeIndex > 0
                      ? () => setState(() => _currentPageIndex = safeIndex - 1)
                      : null,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  child: const Icon(Icons.chevron_left),
                ),
                Text(
                  key: const Key('pdf_page_indicator'),
                  'Page ${safeIndex + 1} of ${parsed.pageCount}',
                  style: theme.textTheme.labelLarge,
                ),
                OutlinedButton(
                  key: const Key('pdf_next_page_button'),
                  onPressed: safeIndex + 1 < parsed.pageCount
                      ? () => setState(() => _currentPageIndex = safeIndex + 1)
                      : null,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  child: const Icon(Icons.chevron_right),
                ),
                if (isBookmarked)
                  Chip(
                    key: const Key('pdf_bookmarked_chip'),
                    avatar: Icon(Icons.bookmark, size: 16, color: roles.warmth),
                    label: const Text('Bookmarked'),
                  ),
              ],
            ),
            Wrap(
              spacing: OhSpacing.xs,
              runSpacing: OhSpacing.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton(
                  key: const Key('pdf_zoom_out_button'),
                  onPressed:
                      _zoom > 0.76 ? () => _setZoom(_zoom - 0.25) : null,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  child: const Icon(Icons.zoom_out),
                ),
                Text(
                  key: const Key('pdf_zoom_label'),
                  '${(_zoom * 100).round()}%',
                  style: theme.textTheme.labelMedium,
                ),
                OutlinedButton(
                  key: const Key('pdf_zoom_in_button'),
                  onPressed:
                      _zoom < 3.99 ? () => _setZoom(_zoom + 0.25) : null,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  child: const Icon(Icons.zoom_in),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: OhSpacing.sm),

        // Proportional Rendered Document Sheet Canvas with native pinch-zoom
        LayoutBuilder(
          builder: (context, constraints) {
            final viewportWidth = constraints.maxWidth.isFinite &&
                    constraints.maxWidth > 0
                ? constraints.maxWidth
                : 300.0;
            final sheetWidth = math.min(viewportWidth, 540.0);
            final sheetHeight =
                (sheetWidth / currentPage.aspectRatio).clamp(320.0, 1400.0);

            return GestureDetector(
              key: const Key('pdf_double_tap_zoom_target'),
              onDoubleTap: _stampMode ? null : _toggleDoubleTapZoom,
              child: InteractiveViewer(
                key: const Key('pdf_interactive_viewer'),
                transformationController: _zoomController,
                minScale: 0.75,
                maxScale: 4.0,
                panEnabled: !_stampMode,
                scaleEnabled: !_stampMode,
                onInteractionUpdate: (_) => _syncZoomFromController(),
                onInteractionEnd: (_) => _syncZoomFromController(),
                child: Center(
                  child: _DocumentPageCanvas(
                    page: currentPage,
                    width: sheetWidth,
                    height: sheetHeight,
                    imageBytes: safeIndex == 0 ? _imageBytes : null,
                    searchQuery: _searchQuery,
                    stampMode: _stampMode,
                    placedStamps: pageStamps,
                    selectedStampId: _selectedStampId,
                    onTapNormalized: _placeStampAt,
                    onSelectStamp: (id) => setState(() => _selectedStampId = id),
                    onDragStamp: _moveStamp,
                  ),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: OhSpacing.md),

        // Horizontal Thumbnail Scrubber Rail
        Text('Pages', style: theme.textTheme.titleSmall),
        const SizedBox(height: OhSpacing.xs),
        SizedBox(
          height: 92,
          child: ListView.separated(
            key: const Key('pdf_thumbnail_rail'),
            scrollDirection: Axis.horizontal,
            itemCount: parsed.pageCount,
            separatorBuilder: (_, _) => const SizedBox(width: OhSpacing.xs),
            itemBuilder: (context, index) {
              final selected = index == safeIndex;
              final bookmarked = doc.bookmarkedPages.contains(index);
              final stampCount =
                  _placedStamps.where((s) => s.pageIndex == index).length;
              return _PageThumbnailTile(
                key: Key('pdf_thumb_$index'),
                pageNumber: index + 1,
                selected: selected,
                bookmarked: bookmarked,
                stampCount: stampCount,
                onTap: () => setState(() => _currentPageIndex = index),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ToolChoicePill extends StatelessWidget {
  const _ToolChoicePill({
    super.key,
    required this.kind,
    required this.selected,
    required this.onTap,
  });

  final PdfStampKind kind;
  final bool selected;
  final VoidCallback onTap;

  IconData get _icon => switch (kind) {
        PdfStampKind.signature => Icons.draw_outlined,
        PdfStampKind.initials => Icons.badge_outlined,
        PdfStampKind.date => Icons.event_outlined,
        PdfStampKind.checkmark => Icons.check_box_outlined,
        PdfStampKind.textField => Icons.text_fields_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    return Semantics(
      button: true,
      selected: selected,
      label: '${kind.label} stamp tool',
      child: Material(
        color: selected ? roles.attentionSurface : theme.colorScheme.surface,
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
                  color: selected ? roles.attention : roles.controlBorder,
                  width: selected ? 2 : 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _icon,
                    size: 16,
                    color: selected ? roles.attention : roles.icon,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    kind.label,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: selected ? roles.attention : roles.textPrimary,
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

class _DocumentPageCanvas extends StatelessWidget {
  const _DocumentPageCanvas({
    required this.page,
    required this.width,
    required this.height,
    this.imageBytes,
    required this.searchQuery,
    required this.stampMode,
    required this.placedStamps,
    required this.selectedStampId,
    required this.onTapNormalized,
    required this.onSelectStamp,
    required this.onDragStamp,
  });

  final ParsedPdfPage page;
  final double width;
  final double height;
  final Uint8List? imageBytes;
  final String searchQuery;
  final bool stampMode;
  final List<PdfPlacedStamp> placedStamps;
  final String? selectedStampId;
  final Future<void> Function(double normX, double normY) onTapNormalized;
  final ValueChanged<String> onSelectStamp;
  final void Function(String stampId, double dxNorm, double dyNorm) onDragStamp;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    return GestureDetector(
      key: const Key('pdf_page_canvas'),
      behavior: HitTestBehavior.opaque,
      onTapUp: stampMode
          ? (details) {
              final nx = (details.localPosition.dx / width).clamp(0.0, 1.0);
              final ny = (details.localPosition.dy / height).clamp(0.0, 1.0);
              onTapNormalized(nx, ny);
            }
          : null,
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: OhColors.linen50,
          borderRadius: OhRadii.md,
          border: Border.all(
            color: stampMode ? roles.attention : roles.controlBorder,
            width: stampMode ? 2 : 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.08),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (imageBytes != null)
              Container(
                color: Colors.black,
                alignment: Alignment.center,
                child: Image.memory(
                  imageBytes!,
                  key: const Key('folio_decrypted_image'),
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => Center(
                    child: Text(
                      'Image preview unavailable',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: Colors.white70,
                      ),
                    ),
                  ),
                ),
              )
            else
              // Rendered page text layer with live search highlight
              Padding(
                padding: EdgeInsets.all(math.max(12, width * 0.06)),
                child: SingleChildScrollView(
                  physics: stampMode
                      ? const NeverScrollableScrollPhysics()
                      : const ClampingScrollPhysics(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(
                            child: Text(
                              'Page ${page.pageIndex + 1} (${page.widthPoints.round()}x${page.heightPoints.round()} pt)',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: OhColors.linen700,
                              ),
                            ),
                          ),
                          if (stampMode)
                            Text(
                              'Tap to place',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: roles.attention,
                              ),
                            ),
                        ],
                      ),
                      const Divider(height: 14, color: OhColors.linen300),
                      if (page.plainText.trim().isEmpty)
                        Text(
                          'Page ${page.pageIndex + 1} has no extractable text layer.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: OhColors.linen700,
                          ),
                        )
                      else
                        Text.rich(
                          _buildHighlightedSpan(
                            page.plainText,
                            searchQuery,
                            baseStyle: TextStyle(
                              fontSize: (width / 34).clamp(10.0, 18.0),
                              height: 1.4,
                              color: OhColors.linen900,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),

            // Interactive placed stamps overlay
            for (final stamp in placedStamps)
              _PlacedStampOverlay(
                key: Key('placed_stamp_${stamp.id}'),
                stamp: stamp,
                canvasWidth: width,
                canvasHeight: height,
                selected: stamp.id == selectedStampId,
                onTap: () => onSelectStamp(stamp.id),
                onDragDelta: (delta) => onDragStamp(
                  stamp.id,
                  delta.dx / width,
                  delta.dy / height,
                ),
              ),
          ],
        ),
      ),
    );
  }

  TextSpan _buildHighlightedSpan(
    String text,
    String query, {
    required TextStyle baseStyle,
  }) {
    final clean = query.trim();
    if (clean.isEmpty) {
      return TextSpan(text: text, style: baseStyle);
    }

    final lower = text.toLowerCase();
    final needle = clean.toLowerCase();
    final children = <TextSpan>[];
    var cursor = 0;

    while (cursor < text.length) {
      final idx = lower.indexOf(needle, cursor);
      if (idx < 0) {
        children.add(TextSpan(text: text.substring(cursor), style: baseStyle));
        break;
      }
      if (idx > cursor) {
        children.add(
          TextSpan(text: text.substring(cursor, idx), style: baseStyle),
        );
      }
      children.add(
        TextSpan(
          text: text.substring(idx, idx + needle.length),
          style: baseStyle.copyWith(
            backgroundColor: const Color(0xFFFFD54F),
            fontWeight: FontWeight.w700,
          ),
        ),
      );
      cursor = idx + needle.length;
    }

    return TextSpan(children: children);
  }
}

class _PlacedStampOverlay extends StatelessWidget {
  const _PlacedStampOverlay({
    super.key,
    required this.stamp,
    required this.canvasWidth,
    required this.canvasHeight,
    required this.selected,
    required this.onTap,
    required this.onDragDelta,
  });

  final PdfPlacedStamp stamp;
  final double canvasWidth;
  final double canvasHeight;
  final bool selected;
  final VoidCallback onTap;
  final ValueChanged<Offset> onDragDelta;

  @override
  Widget build(BuildContext context) {
    final roles = OhColorRoles.of(context);
    final inkColor = SignatureInkColor.fromHex(stamp.inkHex).color;
    final scale = stamp.scale;

    final stampW = switch (stamp.kind) {
      PdfStampKind.signature => (canvasWidth * 0.34 * scale).clamp(72.0, 220.0),
      PdfStampKind.initials => (52.0 * scale).clamp(36.0, 96.0),
      PdfStampKind.date => (96.0 * scale).clamp(64.0, 180.0),
      PdfStampKind.checkmark => (34.0 * scale).clamp(26.0, 64.0),
      PdfStampKind.textField => (116.0 * scale).clamp(72.0, 220.0),
    };
    final stampH = switch (stamp.kind) {
      PdfStampKind.signature => (stampW * 0.36).clamp(32.0, 92.0),
      PdfStampKind.initials => (32.0 * scale).clamp(26.0, 64.0),
      PdfStampKind.date => (28.0 * scale).clamp(24.0, 56.0),
      PdfStampKind.checkmark => (34.0 * scale).clamp(26.0, 64.0),
      PdfStampKind.textField => (30.0 * scale).clamp(24.0, 64.0),
    };

    final left = (stamp.x * canvasWidth - stampW / 2)
        .clamp(4.0, math.max(4.0, canvasWidth - stampW - 4.0))
        .toDouble();
    final top = (stamp.y * canvasHeight - stampH / 2)
        .clamp(4.0, math.max(4.0, canvasHeight - stampH - 4.0))
        .toDouble();

    return Positioned(
      left: left,
      top: top,
      width: stampW,
      height: stampH,
      child: GestureDetector(
        onTap: onTap,
        onPanUpdate: (details) => onDragDelta(details.delta),
        child: Container(
          decoration: BoxDecoration(
            color: selected
                ? roles.attentionSurface.withValues(alpha: 0.55)
                : Colors.white.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              color: selected ? roles.attention : inkColor.withValues(alpha: 0.5),
              width: selected ? 2 : 1,
            ),
          ),
          padding: const EdgeInsets.all(3),
          child: switch (stamp.kind) {
            PdfStampKind.signature => CustomPaint(
                painter: _MiniStrokePainter(
                  strokes: stamp.strokes,
                  inkColor: inkColor,
                ),
              ),
            PdfStampKind.initials => Center(
                child: FittedBox(
                  child: Text(
                    stamp.text,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: inkColor,
                    ),
                  ),
                ),
              ),
            PdfStampKind.date => Center(
                child: FittedBox(
                  child: Text(
                    stamp.text,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.w600,
                      color: inkColor,
                    ),
                  ),
                ),
              ),
            PdfStampKind.checkmark => Center(
                child: Icon(Icons.check, color: inkColor, size: stampH * 0.7),
              ),
            PdfStampKind.textField => Center(
                child: FittedBox(
                  child: Text(
                    stamp.text,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: inkColor,
                    ),
                  ),
                ),
              ),
          },
        ),
      ),
    );
  }
}

class _MiniStrokePainter extends CustomPainter {
  const _MiniStrokePainter({
    required this.strokes,
    required this.inkColor,
  });

  final List<SignatureStroke> strokes;
  final Color inkColor;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = inkColor
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;

    for (final stroke in strokes) {
      if (stroke.points.isEmpty) continue;
      if (stroke.points.length == 1) {
        final p = stroke.points.first;
        canvas.drawCircle(
          Offset(p.x * size.width, p.y * size.height),
          1.2,
          Paint()..color = inkColor,
        );
        continue;
      }
      final path = Path();
      final first = stroke.points.first;
      path.moveTo(first.x * size.width, first.y * size.height);
      for (var i = 1; i < stroke.points.length; i++) {
        final p = stroke.points[i];
        path.lineTo(p.x * size.width, p.y * size.height);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _MiniStrokePainter oldDelegate) {
    return oldDelegate.strokes != strokes || oldDelegate.inkColor != inkColor;
  }
}

class _PageThumbnailTile extends StatelessWidget {
  const _PageThumbnailTile({
    super.key,
    required this.pageNumber,
    required this.selected,
    required this.bookmarked,
    required this.stampCount,
    required this.onTap,
  });

  final int pageNumber;
  final bool selected;
  final bool bookmarked;
  final int stampCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    return Semantics(
      button: true,
      selected: selected,
      label: 'Jump to page $pageNumber',
      child: Material(
        color: selected ? roles.attentionSurface : theme.colorScheme.surface,
        borderRadius: OhRadii.md,
        child: InkWell(
          onTap: onTap,
          borderRadius: OhRadii.md,
          child: Container(
            width: 68,
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              borderRadius: OhRadii.md,
              border: Border.all(
                color: selected ? roles.attention : roles.controlBorder,
                width: selected ? 2 : 1,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '$pageNumber',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: selected ? roles.attention : roles.textPrimary,
                      ),
                    ),
                    if (bookmarked)
                      Icon(Icons.bookmark, size: 14, color: roles.warmth),
                  ],
                ),
                // Minimal page lines glyph
                Column(
                  children: [
                    Container(height: 3, color: roles.controlBorder),
                    const SizedBox(height: 3),
                    Container(height: 3, color: roles.controlBorder),
                    const SizedBox(height: 3),
                    Container(
                      height: 3,
                      width: 34,
                      color: roles.controlBorder,
                    ),
                  ],
                ),
                if (stampCount > 0)
                  Text(
                    '$stampCount sig',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: roles.attention,
                    ),
                  )
                else
                  const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
