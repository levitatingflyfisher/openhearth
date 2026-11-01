import 'package:flutter/material.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../shared/widgets/oh_button.dart';
import '../../../shared/widgets/oh_text_field.dart';
import '../../../shared/widgets/section_header.dart';
import '../data/party_providers.dart';
import '../domain/entities/party.dart';
import '../domain/entities/party_draft.dart';

/// Create a ReckonParty group decision. Local-first: the party is written to
/// the on-device database and the creator is taken straight to voting (the
/// pass-the-phone flow). No account, no network.
///
/// With a [groupId] the decision is scoped to a persistent group and may be
/// marked *considered*: results stay sealed until voting closes, so the
/// where-do-we-live class of decisions is voted blind and revealed mutually.
class PartyCreateScreen extends ConsumerStatefulWidget {
  const PartyCreateScreen({super.key, this.groupId, this.initialDraft});

  /// The persistent group this decision belongs to, when started from a
  /// group's home. Null = the original one-shot flow.
  final String? groupId;

  /// Optional pre-filled question and options (for example launched from an
  /// open Reckon decision or imported from an offline deck).
  final PartyDraft? initialDraft;

  @override
  ConsumerState<PartyCreateScreen> createState() => _PartyCreateScreenState();
}

class _PartyCreateScreenState extends ConsumerState<PartyCreateScreen> {
  static const _minOptions = 2;
  static const _maxOptions = 10;

  late final TextEditingController _title;
  late final List<TextEditingController> _options;
  late VotingMethod _method;
  late bool _considered;
  bool _creating = false;

  @override
  void initState() {
    super.initState();
    final draft = widget.initialDraft;
    _title = TextEditingController(text: draft?.title ?? '');
    final seedOptions = draft?.options ?? const <String>[];
    if (seedOptions.length >= _minOptions) {
      _options = [
        for (final label in seedOptions.take(_maxOptions))
          TextEditingController(text: label),
      ];
    } else {
      _options = [
        TextEditingController(text: seedOptions.isNotEmpty ? seedOptions[0] : ''),
        TextEditingController(text: seedOptions.length > 1 ? seedOptions[1] : ''),
      ];
    }
    _method = draft?.votingMethod ?? VotingMethod.approval;
    _considered = draft?.considered ?? false;
    _title.addListener(_refresh);
    for (final c in _options) {
      c.addListener(_refresh);
    }
  }

  void _refresh() => setState(() {});

  @override
  void dispose() {
    _title.dispose();
    for (final c in _options) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> get _filledOptions =>
      _options.map((c) => c.text.trim()).where((t) => t.isNotEmpty).toList();

  bool get _canCreate =>
      _title.text.trim().isNotEmpty && _filledOptions.length >= _minOptions;

  void _addOption() {
    if (_options.length >= _maxOptions) return;
    final c = TextEditingController()..addListener(_refresh);
    setState(() => _options.add(c));
  }

  void _removeOption(int i) {
    if (_options.length <= _minOptions) return;
    final c = _options.removeAt(i);
    c.dispose();
    setState(() {});
  }

  Future<void> _create() async {
    if (!_canCreate || _creating) return;
    setState(() => _creating = true);

    // Stable option ids by position; labels are the trimmed, non-empty entries.
    final options = <PartyOption>[];
    for (var i = 0; i < _options.length; i++) {
      final label = _options[i].text.trim();
      if (label.isNotEmpty) {
        options.add(PartyOption(id: 'o$i', label: label));
      }
    }

    try {
      final party = await ref.read(partyRepositoryProvider).createParty(
            title: _title.text.trim(),
            options: options,
            votingMethod: _method,
            groupId: widget.groupId,
            considered: widget.groupId != null && _considered,
          );
      if (!mounted) return;
      context.go('/party/${party.id}/vote');
    } catch (e) {
      debugPrint('Reckon: starting a vote failed: $e');
      if (!mounted) return;
      setState(() => _creating = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text("Couldn’t start the vote. ${ohFriendlyErrorMessage(e)}")));
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Group vote')),
      body: OhPage(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                Text('What are you deciding together?', style: textTheme.bodyLarge),
                const SizedBox(height: 12),
                OHTextField(
                  controller: _title,
                  hint: 'e.g. Where should we eat tonight?',
                  autofocus: true,
                ),
                const SectionHeader(label: 'Options'),
                for (var i = 0; i < _options.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: OHTextField(
                            controller: _options[i],
                            hint: 'Option ${i + 1}',
                          ),
                        ),
                        if (_options.length > _minOptions)
                          IconButton(
                            icon: const Icon(Icons.close),
                            tooltip: 'Remove option',
                            onPressed: () => _removeOption(i),
                          ),
                      ],
                    ),
                  ),
                if (_options.length < _maxOptions)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _addOption,
                      icon: const Icon(Icons.add),
                      label: const Text('Add option'),
                    ),
                  ),
                const SectionHeader(label: 'How to decide'),
                SegmentedButton<VotingMethod>(
                  segments: const [
                    ButtonSegment(
                      value: VotingMethod.approval,
                      label: Text('Approval'),
                      icon: Icon(Icons.done_all),
                    ),
                    ButtonSegment(
                      value: VotingMethod.ranked,
                      label: Text('Ranked'),
                      icon: Icon(Icons.format_list_numbered),
                    ),
                  ],
                  selected: {_method},
                  onSelectionChanged: (s) => setState(() => _method = s.first),
                ),
                const SizedBox(height: 8),
                Text(
                  _method == VotingMethod.approval
                      ? 'Everyone ticks every option they’d be happy with. Most ticks wins.'
                      : 'Everyone ranks the options. Resolved by instant-runoff so the '
                          'least-disliked option wins.',
                  style: textTheme.bodySmall,
                ),
                if (widget.groupId != null) ...[
                  const SectionHeader(label: 'How serious is it?'),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Serious decision'),
                    subtitle: const Text(
                        'Results stay hidden until voting closes. Everyone votes '
                        'blind, then you reveal together.'),
                    value: _considered,
                    onChanged: (v) => setState(() => _considered = v),
                  ),
                ],
                  const SizedBox(height: 8),
                OHButton(
                  label: 'Join with a link',
                  style: OHButtonStyle.text,
                  expanded: true,
                  onPressed: _creating ? null : () => context.push('/party/join'),
                ),
                if (widget.groupId == null)
                  OHButton(
                    label: 'Your groups',
                    style: OHButtonStyle.text,
                    expanded: true,
                    onPressed: _creating ? null : () => context.push('/groups'),
                  ),
                ],
              ),
            ),
            // Pinned under the list so the one thing this screen is for
            // is always on screen, at any text size.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: OHButton(
                label: _creating ? 'Creating…' : 'Start voting',
                expanded: true,
                onPressed: _canCreate && !_creating ? _create : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
