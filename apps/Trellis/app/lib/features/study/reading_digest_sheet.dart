/// Modal sheet to preview, copy, and export the local-first Reading & Mastery
/// Digest (Domovoi JSONL and <800-token Markdown Brief).
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../db/database.dart';
import '../../services/reading_digest_exporter.dart';
import '../backup/backup_gateway.dart';

enum _DigestFormat { markdown, jsonl }

/// Opens the Reading Digest preview and export sheet for [profile].
Future<void> showReadingDigestSheet(
  BuildContext context, {
  required AppDatabase db,
  required Profile profile,
  BackupGateway? gateway,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _ReadingDigestSheet(
      db: db,
      profile: profile,
      gateway: gateway ?? FilePickerBackupGateway(),
    ),
  );
}

class _ReadingDigestSheet extends StatefulWidget {
  const _ReadingDigestSheet({
    required this.db,
    required this.profile,
    required this.gateway,
  });

  final AppDatabase db;
  final Profile profile;
  final BackupGateway gateway;

  @override
  State<_ReadingDigestSheet> createState() => _ReadingDigestSheetState();
}

class _ReadingDigestSheetState extends State<_ReadingDigestSheet> {
  _DigestFormat _format = _DigestFormat.markdown;
  ReadingDigest? _digest;
  String _markdown = '';
  String _jsonl = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final digest =
        await ReadingDigestExporter(widget.db).buildDigest(widget.profile);
    if (!mounted) return;
    setState(() {
      _digest = digest;
      _markdown = ReadingDigestExporter.toMarkdownBrief(digest);
      _jsonl = ReadingDigestExporter.toJsonl(digest);
    });
  }

  String get _activeText =>
      _format == _DigestFormat.markdown ? _markdown : _jsonl;

  String get _activeFileName => _format == _DigestFormat.markdown
      ? kDigestMarkdownFileName
      : kDigestJsonlFileName;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _activeText));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text('Copied $_activeFileName to clipboard.')),
      );
  }

  Future<void> _save() async {
    final bytes = Uint8List.fromList(utf8.encode(_activeText));
    final saved = await widget.gateway.saveBytes(_activeFileName, bytes);
    if (!mounted || !saved) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Saved $_activeFileName.')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final digest = _digest;
    final tokens = ReadingDigestExporter.estimateTokens(_markdown);
    return SafeArea(
      key: const Key('reading-digest-sheet'),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.78,
        minChildSize: 0.45,
        maxChildSize: 0.94,
        builder: (context, scrollController) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Reading & Mastery Digest',
                style: theme.textTheme.titleLarge,
              ),
              const SizedBox(height: 4),
              Text(
                'Local-first brief for your Steward and Domovoi. '
                'Nothing leaves this device unless you export it.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              SegmentedButton<_DigestFormat>(
                key: const Key('digest-format-toggle'),
                segments: [
                  ButtonSegment(
                    value: _DigestFormat.markdown,
                    label: Text('Brief (~$tokens tok)'),
                    icon: const Icon(Icons.description_outlined),
                  ),
                  const ButtonSegment(
                    value: _DigestFormat.jsonl,
                    label: Text('Domovoi JSONL'),
                    icon: Icon(Icons.data_object),
                  ),
                ],
                selected: {_format},
                onSelectionChanged: (s) => setState(() => _format = s.single),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: digest == null
                    ? const Center(child: CircularProgressIndicator())
                    : Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: SingleChildScrollView(
                          controller: scrollController,
                          child: SelectableText(
                            _activeText,
                            key: const Key('digest-preview-text'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontFamily: 'NotoSansMono',
                              height: 1.45,
                            ),
                          ),
                        ),
                      ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  OutlinedButton.icon(
                    key: const Key('digest-copy-btn'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: digest == null ? null : _copy,
                    icon: const Icon(Icons.copy_outlined),
                    label: const Text('Copy'),
                  ),
                  FilledButton.icon(
                    key: const Key('digest-export-btn'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: digest == null ? null : _save,
                    icon: const Icon(Icons.ios_share_outlined),
                    label: Text('Export $_activeFileName'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
