import 'package:domovoi/domovoi.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../state/domovoi_providers.dart';

/// Root screen for OpenHearth Domovoi: Vault, Assist, and Settings tabs.
class DomovoiHomeScreen extends ConsumerStatefulWidget {
  const DomovoiHomeScreen({super.key});

  @override
  ConsumerState<DomovoiHomeScreen> createState() => _DomovoiHomeScreenState();
}

class _DomovoiHomeScreenState extends ConsumerState<DomovoiHomeScreen> {
  int _tabIndex = 0;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(domovoiControllerProvider);
    const titles = ['Model Vault', 'Cloud Assist', 'Settings'];

    return Scaffold(
      appBar: AppBar(
        title: Text(
          titles[_tabIndex],
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: OhSpacing.sm),
            child: Center(
              child: _ModePill(cloudAssistEnabled: state.cloudAssistEnabled),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: IndexedStack(
          index: _tabIndex,
          children: const [
            _VaultTab(),
            _AssistTab(),
            _SettingsTab(),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (idx) => setState(() => _tabIndex = idx),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.memory_outlined),
            selectedIcon: Icon(Icons.memory),
            label: 'Vault',
          ),
          NavigationDestination(
            icon: Icon(Icons.shield_outlined),
            selectedIcon: Icon(Icons.shield),
            label: 'Assist',
          ),
          NavigationDestination(
            icon: Icon(Icons.tune_outlined),
            selectedIcon: Icon(Icons.tune),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}

class _ModePill extends StatelessWidget {
  const _ModePill({required this.cloudAssistEnabled});
  final bool cloudAssistEnabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = cloudAssistEnabled
        ? scheme.primaryContainer
        : scheme.surfaceContainerHighest;
    final fg =
        cloudAssistEnabled ? scheme.onPrimaryContainer : scheme.onSurfaceVariant;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 168),
      child: Container(
        key: const Key('mode_header_pill'),
        padding: const EdgeInsets.symmetric(
          horizontal: OhSpacing.sm,
          vertical: OhSpacing.xs,
        ),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: OhRadii.full,
        ),
        child: Text(
          cloudAssistEnabled ? 'Cloud Assist' : 'On-Device Only',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: fg,
                fontWeight: FontWeight.w600,
              ),
        ),
      ),
    );
  }
}

class _VaultTab extends ConsumerWidget {
  const _VaultTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(domovoiControllerProvider);
    final controller = ref.read(domovoiControllerProvider.notifier);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return ListView(
      padding: const EdgeInsets.all(OhSpacing.md),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(OhSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: OhSpacing.sm,
                  runSpacing: OhSpacing.sm,
                  children: [
                    Text(
                      state.cloudAssistEnabled
                          ? 'Cloud Assist'
                          : 'On-Device Only',
                      style: theme.textTheme.titleMedium,
                    ),
                    Switch(
                      key: const Key('cloud_assist_switch'),
                      value: state.cloudAssistEnabled,
                      onChanged: controller.setCloudAssistEnabled,
                    ),
                  ],
                ),
                const SizedBox(height: OhSpacing.sm),
                Text(
                  state.cloudAssistEnabled
                      ? 'Cloud Assist sends prompts to your chosen AI provider. Auto-redaction masks saved names and number patterns (cards, SSNs, phones, emails), but cannot catch everything.'
                      : 'Nothing leaves this device. All AI runs locally.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: OhSpacing.md),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(OhSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Idle Memory Guard',
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: OhSpacing.sm),
                Wrap(
                  spacing: OhSpacing.sm,
                  runSpacing: OhSpacing.sm,
                  children: [
                    _InfoTag(label: '${state.residentMb} MB idle'),
                    _InfoTag(label: '${state.idleUnloadSeconds}s LRU unload'),
                    const _InfoTag(label: 'onTrimMemory ready'),
                  ],
                ),
                const SizedBox(height: OhSpacing.md),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: controller.unloadIdleModels,
                    icon: const Icon(Icons.cleaning_services_outlined),
                    label: const Text('Unload now'),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (state.statusBanner != null) ...[
          const SizedBox(height: OhSpacing.md),
          Container(
            padding: const EdgeInsets.all(OhSpacing.md),
            decoration: BoxDecoration(
              color: scheme.secondaryContainer,
              borderRadius: OhRadii.md,
            ),
            child: Text(
              state.statusBanner!,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSecondaryContainer,
              ),
            ),
          ),
        ],
        const SizedBox(height: OhSpacing.md),
        Text(
          'OpenHearth Model Zoo (v0-models)',
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: OhSpacing.sm),
        for (final model in state.models) ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(OhSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: OhSpacing.sm,
                    runSpacing: OhSpacing.sm,
                    children: [
                      Text(model.name, style: theme.textTheme.titleSmall),
                      _InfoTag(
                        label: model.status == 'training_in_progress'
                            ? 'Training'
                            : (model.installed ? 'Ready' : 'Not installed'),
                      ),
                    ],
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  Text(
                    '${model.role} · ${model.vendor}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  Text(
                    model.benchmarkSummary,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: OhSpacing.sm),
                  Wrap(
                    spacing: OhSpacing.xs,
                    runSpacing: OhSpacing.xs,
                    children: [
                      _InfoTag(label: model.sizeLabel),
                      _InfoTag(label: model.ramFootprint),
                      _InfoTag(label: model.license),
                      _InfoTag(label: model.originBadge),
                      _InfoTag(label: model.sha256Prefix),
                    ],
                  ),
                  const SizedBox(height: OhSpacing.sm),
                  Wrap(
                    spacing: OhSpacing.xs,
                    runSpacing: OhSpacing.xs,
                    children: [
                      for (final app in model.sharedBy) _InfoTag(label: app),
                    ],
                  ),
                  if (model.status != 'training_in_progress') ...[
                    const SizedBox(height: OhSpacing.sm),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () =>
                            controller.toggleModelInstalled(model.id),
                        child: Text(
                          model.installed ? 'Remove model' : 'Install model',
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: OhSpacing.sm),
        ],
      ],
    );
  }
}

class _AssistTab extends ConsumerStatefulWidget {
  const _AssistTab();

  @override
  ConsumerState<_AssistTab> createState() => _AssistTabState();
}

class _AssistTabState extends ConsumerState<_AssistTab> {
  final TextEditingController _shareInputController = TextEditingController(
    text:
        'Cornerstone Market #402\nCashier: Marcus | Phone 801-555-0144\nVISA 4532 0151 1283 0366\nWhole Milk \$4.29\nTotal \$4.29',
  );
  final TextEditingController _pasteReplyController = TextEditingController();
  final TextEditingController _stoveHostController = TextEditingController();
  final TextEditingController _stovePhraseController = TextEditingController();

  String _selectedProviderId = kOfficialCloudProviders.first.id;
  String? _rehydratedReply;
  ScrubResult? _lastShareScrub;
  String? _lastApprovedOutboundText;
  String? _stoveError;

  @override
  void initState() {
    super.initState();
    final state = ref.read(domovoiControllerProvider);
    _stoveHostController.text = state.stoveHost;
  }

  @override
  void dispose() {
    _shareInputController.dispose();
    _pasteReplyController.dispose();
    _stoveHostController.dispose();
    _stovePhraseController.dispose();
    super.dispose();
  }

  Future<void> _openKeyDialog(CloudProviderSpec spec) async {
    final keyController = TextEditingController();
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(spec.name),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Stored encrypted in Android Keystore.'),
              const SizedBox(height: OhSpacing.md),
              TextField(
                controller: keyController,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: 'API key',
                  hintText: spec.hint,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(keyController.text),
            child: const Text('Save key'),
          ),
        ],
      ),
    );
    keyController.dispose();
    if (saved != null && saved.trim().isNotEmpty) {
      await ref
          .read(domovoiControllerProvider.notifier)
          .saveProviderKey(spec.id, saved);
    }
  }

  Future<void> _openReviewBeforeSendingSheet({
    required String providerLabel,
    required bool sendToShareSheetOnApprove,
  }) async {
    final state = ref.read(domovoiControllerProvider);
    final controller = ref.read(domovoiControllerProvider.notifier);
    final result = state.redactor.scrub(
      _shareInputController.text,
      zone: ClearanceZone.receipts,
      providerLabel: providerLabel,
    );
    setState(() => _lastShareScrub = result);

    final approvedText = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _ReviewBeforeSendingSheet(
        scrubResult: result,
        approveButtonLabel:
            sendToShareSheetOnApprove ? 'Approve & Share' : 'Approve & Send',
      ),
    );

    if (approvedText == null || !mounted) return;
    setState(() => _lastApprovedOutboundText = approvedText);
    if (sendToShareSheetOnApprove) {
      await controller.launchShareSheetBridge(
        appName: 'Tally',
        taskInstruction: 'Categorize receipt items into structured JSON.',
        reviewedOutboundText: approvedText,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(domovoiControllerProvider);
    final controller = ref.read(domovoiControllerProvider.notifier);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return ListView(
      padding: const EdgeInsets.all(OhSpacing.md),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(OhSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Always On-Device', style: theme.textTheme.titleSmall),
                const SizedBox(height: OhSpacing.sm),
                const Wrap(
                  spacing: OhSpacing.sm,
                  runSpacing: OhSpacing.sm,
                  children: [
                    _InfoTag(label: 'Lucida Locked'),
                    _InfoTag(label: 'Folio Vault'),
                    _InfoTag(label: 'Bulwark Secrets'),
                  ],
                ),
                const SizedBox(height: OhSpacing.sm),
                Text(
                  'Locked folders and vaults never leave this device.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: OhSpacing.md),

        // Path A: 2-Tap Official Key Vault
        Text('Path A: Key Vault', style: theme.textTheme.titleMedium),
        const SizedBox(height: OhSpacing.sm),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(OhSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final spec in kOfficialCloudProviders) ...[
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: OhSpacing.sm,
                    runSpacing: OhSpacing.sm,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(spec.name, style: theme.textTheme.titleSmall),
                          Text(
                            state.savedProviders.contains(spec.id)
                                ? '${spec.badge} · Key saved'
                                : spec.badge,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      Wrap(
                        spacing: OhSpacing.sm,
                        children: [
                          OutlinedButton(
                            onPressed: () {
                              setState(() => _selectedProviderId = spec.id);
                              _openKeyDialog(spec);
                            },
                            child: Text(
                              state.savedProviders.contains(spec.id)
                                  ? 'Update'
                                  : 'Add key',
                            ),
                          ),
                          if (state.savedProviders.contains(spec.id))
                            TextButton(
                              onPressed: () =>
                                  controller.removeProviderKey(spec.id),
                              child: const Text('Remove'),
                            ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: OhSpacing.sm),
                ],
                const Divider(),
                const SizedBox(height: OhSpacing.sm),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.tonal(
                    key: const Key('review_before_sending_button'),
                    onPressed: () => _openReviewBeforeSendingSheet(
                      providerLabel: _selectedProviderId,
                      sendToShareSheetOnApprove: false,
                    ),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.visibility_outlined),
                        SizedBox(width: OhSpacing.xs),
                        Flexible(
                          child: Text(
                            'Review Before Sending',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_lastApprovedOutboundText != null) ...[
                  const SizedBox(height: OhSpacing.sm),
                  Text(
                    'Approved outbound text ready (${_lastApprovedOutboundText!.length} chars).',
                    key: const Key('approved_outbound_summary'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: OhSpacing.md),

        // Path B: $0 Share-Sheet Bridge
        Text('Path B: Share Bridge', style: theme.textTheme.titleMedium),
        const SizedBox(height: OhSpacing.sm),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(OhSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '\$0 API key. Auto-redacts saved names and number patterns before sharing to Claude, ChatGPT, or Gemini, then restores saved names locally.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: OhSpacing.md),
                TextField(
                  controller: _shareInputController,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'Text to review & redact',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: OhSpacing.md),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const Key('review_share_button'),
                    onPressed: () => _openReviewBeforeSendingSheet(
                      providerLabel: 'Share Sheet',
                      sendToShareSheetOnApprove: true,
                    ),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.share_outlined),
                        SizedBox(width: OhSpacing.xs),
                        Flexible(
                          child: Text(
                            'Review & Share',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: OhSpacing.md),
                TextField(
                  key: const Key('paste_reply_field'),
                  controller: _pasteReplyController,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Paste reply',
                    hintText: '---OH-JSON--- ... ---END-OH-JSON---',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: OhSpacing.sm),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    key: const Key('restore_reply_button'),
                    onPressed: () {
                      final scrub = _lastShareScrub ??
                          state.redactor.scrub(
                            _shareInputController.text,
                            zone: ClearanceZone.receipts,
                          );
                      final restored = state.redactor
                          .extractAndRehydrateShareReply(
                            _pasteReplyController.text,
                            scrub.rehydrationMap,
                          );
                      setState(() {
                        _rehydratedReply = restored ??
                            'No ---OH-JSON--- block found in pasted text.';
                      });
                    },
                    child: const Text('Restore names'),
                  ),
                ),
                if (_rehydratedReply != null) ...[
                  const SizedBox(height: OhSpacing.sm),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(OhSpacing.md),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: OhRadii.md,
                    ),
                    child: SelectableText(_rehydratedReply!),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: OhSpacing.md),

        // Path C: 1-Tap Home Stove QR Pair
        Text('Path C: Home Stove', style: theme.textTheme.titleMedium),
        const SizedBox(height: OhSpacing.sm),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(OhSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: OhSpacing.sm,
                  runSpacing: OhSpacing.sm,
                  children: [
                    _InfoTag(label: 'Port ${state.stovePort}'),
                    const _InfoTag(label: 'ChaCha20-Poly1305'),
                    _InfoTag(
                      label: state.stovePaired ? 'Paired' : 'Not paired',
                    ),
                  ],
                ),
                const SizedBox(height: OhSpacing.md),
                TextField(
                  key: const Key('stove_host_field'),
                  controller: _stoveHostController,
                  decoration: const InputDecoration(
                    labelText: 'Stove QR or IP',
                    hintText: 'stove://192.168.1.50:4663',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: OhSpacing.sm),
                TextField(
                  key: const Key('stove_phrase_field'),
                  controller: _stovePhraseController,
                  decoration: const InputDecoration(
                    labelText: 'Household phrase (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
                if (_stoveError != null) ...[
                  const SizedBox(height: OhSpacing.sm),
                  Text(
                    _stoveError!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                ],
                const SizedBox(height: OhSpacing.md),
                Wrap(
                  spacing: OhSpacing.sm,
                  runSpacing: OhSpacing.sm,
                  children: [
                    FilledButton.icon(
                      key: const Key('pair_stove_button'),
                      onPressed: () async {
                        final err = await controller.pairStove(
                          hostOrUri: _stoveHostController.text,
                          phrase: _stovePhraseController.text,
                        );
                        setState(() => _stoveError = err);
                      },
                      icon: const Icon(Icons.qr_code_scanner),
                      label: const Text('Pair Stove'),
                    ),
                    if (state.stovePaired)
                      TextButton(
                        onPressed: controller.unpairStove,
                        child: const Text('Unpair'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Interactive preview sheet showing exact outbound text with auto-masked tokens
/// highlighted and an inline editor so the user can trim or edit before sending.
class _ReviewBeforeSendingSheet extends StatefulWidget {
  const _ReviewBeforeSendingSheet({
    required this.scrubResult,
    required this.approveButtonLabel,
  });

  final ScrubResult scrubResult;
  final String approveButtonLabel;

  @override
  State<_ReviewBeforeSendingSheet> createState() =>
      _ReviewBeforeSendingSheetState();
}

class _ReviewBeforeSendingSheetState extends State<_ReviewBeforeSendingSheet> {
  static final RegExp _tokenPattern = RegExp(r'\[[A-Z_]+_\d+\]');
  late final TextEditingController _outboundController;

  @override
  void initState() {
    super.initState();
    _outboundController = TextEditingController(
      text: widget.scrubResult.scrubbedText,
    );
  }

  @override
  void dispose() {
    _outboundController.dispose();
    super.dispose();
  }

  List<InlineSpan> _buildHighlightedSpans(
    String text,
    TextStyle baseStyle,
    ColorScheme scheme,
  ) {
    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final match in _tokenPattern.allMatches(text)) {
      if (match.start > cursor) {
        spans.add(
          TextSpan(
            text: text.substring(cursor, match.start),
            style: baseStyle,
          ),
        );
      }
      spans.add(
        TextSpan(
          text: match.group(0),
          style: baseStyle.copyWith(
            backgroundColor: scheme.primaryContainer,
            color: scheme.onPrimaryContainer,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
      cursor = match.end;
    }
    if (cursor < text.length) {
      spans.add(
        TextSpan(
          text: text.substring(cursor),
          style: baseStyle,
        ),
      );
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final viewInsets = MediaQuery.of(context).viewInsets;
    final baseStyle = theme.textTheme.bodyMedium ?? const TextStyle();

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: viewInsets.bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(OhSpacing.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Review Before Sending',
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: OhSpacing.xs),
              Text(
                'Auto-redaction masks saved names and number patterns (cards, SSNs, phones, emails), but cannot catch everything. Review and trim the outbound text below.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: OhSpacing.sm),
              if (widget.scrubResult.hits.isNotEmpty) ...[
                Wrap(
                  spacing: OhSpacing.xs,
                  runSpacing: OhSpacing.xs,
                  children: [
                    for (final hit in widget.scrubResult.hits)
                      _InfoTag(label: '${hit.token} (${hit.originalPreview})'),
                  ],
                ),
                const SizedBox(height: OhSpacing.md),
              ],
              Text(
                'Exact outbound preview',
                style: theme.textTheme.labelLarge,
              ),
              const SizedBox(height: OhSpacing.xs),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(OhSpacing.md),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: OhRadii.md,
                ),
                child: Text.rich(
                  TextSpan(
                    children: _buildHighlightedSpans(
                      _outboundController.text,
                      baseStyle,
                      scheme,
                    ),
                  ),
                  key: const Key('outbound_highlighted_preview'),
                ),
              ),
              const SizedBox(height: OhSpacing.md),
              TextField(
                key: const Key('outbound_edit_field'),
                controller: _outboundController,
                maxLines: 5,
                minLines: 3,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Edit or trim outbound text',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: OhSpacing.md),
              Wrap(
                spacing: OhSpacing.sm,
                runSpacing: OhSpacing.sm,
                children: [
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    key: const Key('approve_send_outbound_button'),
                    onPressed: () =>
                        Navigator.of(context).pop(_outboundController.text),
                    child: Text(widget.approveButtonLabel),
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

class _SettingsTab extends ConsumerStatefulWidget {
  const _SettingsTab();

  @override
  ConsumerState<_SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends ConsumerState<_SettingsTab> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _storeController = TextEditingController();

  @override
  void dispose() {
    _nameController.dispose();
    _storeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(domovoiControllerProvider);
    final controller = ref.read(domovoiControllerProvider.notifier);
    final themePref = ref.watch(themeModePreferenceProvider);
    final theme = Theme.of(context);

    return ListView(
      padding: const EdgeInsets.all(OhSpacing.md),
      children: [
        Text('Appearance', style: theme.textTheme.titleMedium),
        const SizedBox(height: OhSpacing.sm),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(OhSpacing.md),
            child: SegmentedButton<OhThemeModePreference>(
              segments: const [
                ButtonSegment(
                  value: OhThemeModePreference.system,
                  label: Text('System'),
                ),
                ButtonSegment(
                  value: OhThemeModePreference.light,
                  label: Text('Light'),
                ),
                ButtonSegment(
                  value: OhThemeModePreference.dark,
                  label: Text('Dark'),
                ),
              ],
              selected: {themePref},
              onSelectionChanged: (sel) => ref
                  .read(themeModePreferenceProvider.notifier)
                  .setMode(sel.first),
            ),
          ),
        ),
        const SizedBox(height: OhSpacing.md),
        Text('Family Dictionary', style: theme.textTheme.titleMedium),
        const SizedBox(height: OhSpacing.sm),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(OhSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Saved names auto-masked to [PERSON_N] before sending.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: OhSpacing.sm),
                Wrap(
                  spacing: OhSpacing.sm,
                  runSpacing: OhSpacing.sm,
                  children: [
                    for (final name in state.familyNames)
                      InputChip(
                        label: Text(name),
                        onDeleted: () => controller.removeFamilyName(name),
                      ),
                  ],
                ),
                const SizedBox(height: OhSpacing.md),
                TextField(
                  controller: _nameController,
                  decoration: const InputDecoration(
                    labelText: 'Add family name',
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (value) async {
                    await controller.addFamilyName(value);
                    _nameController.clear();
                  },
                ),
                const SizedBox(height: OhSpacing.sm),
                OutlinedButton(
                  onPressed: () async {
                    await controller.addFamilyName(_nameController.text);
                    _nameController.clear();
                  },
                  child: const Text('Add name'),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: OhSpacing.md),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(OhSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Saved store names auto-masked to [STORE_N] before sending.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: OhSpacing.sm),
                Wrap(
                  spacing: OhSpacing.sm,
                  runSpacing: OhSpacing.sm,
                  children: [
                    for (final store in state.storeAliases)
                      InputChip(
                        label: Text(store),
                        onDeleted: () => controller.removeStoreAlias(store),
                      ),
                  ],
                ),
                const SizedBox(height: OhSpacing.md),
                TextField(
                  controller: _storeController,
                  decoration: const InputDecoration(
                    labelText: 'Add store alias',
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (value) async {
                    await controller.addStoreAlias(value);
                    _storeController.clear();
                  },
                ),
                const SizedBox(height: OhSpacing.sm),
                OutlinedButton(
                  onPressed: () async {
                    await controller.addStoreAlias(_storeController.text);
                    _storeController.clear();
                  },
                  child: const Text('Add store'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _InfoTag extends StatelessWidget {
  const _InfoTag({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: OhSpacing.sm,
        vertical: OhSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: OhRadii.sm,
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
      ),
    );
  }
}
