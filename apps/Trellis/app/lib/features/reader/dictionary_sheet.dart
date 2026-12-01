/// Tap-hold definition and 1-tap capture sheet in the reader.
///
/// Shows an on-device dictionary lookup for a held word alongside 1-tap
/// reading capture actions:
///   - Keep note (saves the quote/fact to the Knowledge Notebook)
///   - 1-tap card (instantly drafts a smart cloze card in My cards)
///   - Ask Steward (flags an open question for your Steward)
///   - Make a card (opens the full card editor)
///   - Add to word ledger (adds the bare word to the Word Ledger)
library;

import 'package:flutter/material.dart';

/// Opens the definition and capture sheet for [word].
Future<void> showDefinitionSheet(
  BuildContext context, {
  required String word,
  required Future<String?> Function(String word) lookupDefinition,
  required Future<void> Function() onKeep,
  Future<void> Function()? onMakeCard,
  String? sentenceContext,
  Future<void> Function()? onKeepNote,
  Future<void> Function()? onQuickCard,
  Future<void> Function(String question)? onAskSteward,
  Future<void> Function()? onListenFromHere,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _DefinitionSheet(
      word: word,
      lookupDefinition: lookupDefinition,
      onKeep: onKeep,
      onMakeCard: onMakeCard,
      sentenceContext: sentenceContext,
      onKeepNote: onKeepNote,
      onQuickCard: onQuickCard,
      onAskSteward: onAskSteward,
      onListenFromHere: onListenFromHere,
    ),
  );
}

class _DefinitionSheet extends StatefulWidget {
  const _DefinitionSheet({
    required this.word,
    required this.lookupDefinition,
    required this.onKeep,
    this.onMakeCard,
    this.sentenceContext,
    this.onKeepNote,
    this.onQuickCard,
    this.onAskSteward,
    this.onListenFromHere,
  });

  final String word;
  final Future<String?> Function(String word) lookupDefinition;
  final Future<void> Function() onKeep;
  final Future<void> Function()? onMakeCard;
  final String? sentenceContext;
  final Future<void> Function()? onKeepNote;
  final Future<void> Function()? onQuickCard;
  final Future<void> Function(String question)? onAskSteward;
  final Future<void> Function()? onListenFromHere;

  @override
  State<_DefinitionSheet> createState() => _DefinitionSheetState();
}

class _DefinitionSheetState extends State<_DefinitionSheet> {
  String? _definition;
  bool _loaded = false;
  bool _askingSteward = false;
  final TextEditingController _questionCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    widget.lookupDefinition(widget.word).then((def) {
      if (!mounted) return;
      setState(() {
        _definition = def;
        _loaded = true;
      });
    });
  }

  @override
  void dispose() {
    _questionCtl.dispose();
    super.dispose();
  }

  bool get _hasQuickCapture =>
      widget.onKeepNote != null ||
      widget.onQuickCard != null ||
      widget.onAskSteward != null ||
      widget.onListenFromHere != null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      key: const Key('dictionary-sheet'),
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 16, 20, 24 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.word,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  key: const Key('definition-sheet-close'),
                  icon: const Icon(Icons.close),
                  tooltip: 'Close',
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (!_loaded)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_definition == null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'No definition available on this device. Download a '
                  'dictionary from Models to look words up offline.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              Text(_definition!, style: theme.textTheme.bodyLarge),
            if (widget.sentenceContext != null &&
                widget.sentenceContext!.trim().isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                key: const Key('definition-sheet-context'),
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '“${widget.sentenceContext!.trim()}”',
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ],
            if (_hasQuickCapture) ...[
              const SizedBox(height: 14),
              Text(
                'Capture in 1 tap',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (widget.onKeepNote case final keepNote?)
                    FilledButton.tonalIcon(
                      key: const Key('definition-sheet-keep-note'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      onPressed: () async {
                        await keepNote();
                        if (context.mounted) Navigator.of(context).pop();
                      },
                      icon: const Icon(Icons.bookmark_outline),
                      label: const Text('Keep note'),
                    ),
                  if (widget.onQuickCard case final quickCard?)
                    FilledButton.tonalIcon(
                      key: const Key('definition-sheet-quick-card'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      onPressed: () async {
                        await quickCard();
                        if (context.mounted) Navigator.of(context).pop();
                      },
                      icon: const Icon(Icons.bolt_outlined),
                      label: const Text('1-tap card'),
                    ),
                  if (widget.onListenFromHere case final listenHere?)
                    OutlinedButton.icon(
                      key: const Key('definition-sheet-listen-here'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      onPressed: () async {
                        Navigator.of(context).pop();
                        await listenHere();
                      },
                      icon: const Icon(Icons.headphones_outlined),
                      label: const Text('Listen from here'),
                    ),
                  if (widget.onAskSteward case final askSteward?)
                    OutlinedButton.icon(
                      key: const Key('definition-sheet-ask-steward'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      onPressed: () async {
                        if (!_askingSteward) {
                          setState(() => _askingSteward = true);
                          return;
                        }
                        await askSteward(_questionCtl.text);
                        if (context.mounted) Navigator.of(context).pop();
                      },
                      icon: const Icon(Icons.help_outline),
                      label: Text(_askingSteward ? 'Send to Steward' : 'Ask Steward'),
                    ),
                ],
              ),
              if (_askingSteward && widget.onAskSteward != null) ...[
                const SizedBox(height: 10),
                TextField(
                  key: const Key('steward-question-input'),
                  controller: _questionCtl,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: 'Question for Steward (optional)',
                    hintText: 'Leave blank to ask about “${widget.word}”',
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    key: const Key('steward-question-submit'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: () async {
                      await widget.onAskSteward!(_questionCtl.text);
                      if (context.mounted) Navigator.of(context).pop();
                    },
                    icon: const Icon(Icons.send_outlined),
                    label: const Text('Flag for Steward'),
                  ),
                ),
              ],
            ],
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                if (widget.onMakeCard case final make?)
                  OutlinedButton.icon(
                    key: const Key('definition-sheet-card'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: () async {
                      // Closed first: the card editor opens as a page
                      // of its own, not over the sheet.
                      Navigator.of(context).pop();
                      await make();
                    },
                    icon: const Icon(Icons.style_outlined),
                    label: const Text('Make a card'),
                  ),
                FilledButton.icon(
                  key: const Key('definition-sheet-keep'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  onPressed: () async {
                    await widget.onKeep();
                    if (context.mounted) Navigator.of(context).pop();
                  },
                  icon: const Icon(Icons.bookmark_add_outlined),
                  label: const Text('Add to word ledger'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
