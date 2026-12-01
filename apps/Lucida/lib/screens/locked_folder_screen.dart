import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../services/locked_folder_service.dart';
import '../state/lucida_providers.dart';
import '../widgets/photo_thumbnail_card.dart';

/// Prompts the user to set up or unlock the Locked Folder when moving photos
/// into it from Photo Detail or Library multi-select. Returns true if the
/// Locked Folder is unlocked and ready to accept encrypted items.
Future<bool> ensureLockedFolderUnlocked(
  BuildContext context,
  WidgetRef ref,
) async {
  final state = ref.read(lucidaProvider);
  if (state.lockedFolderUnlocked) return true;

  final result = await showDialog<bool>(
    context: context,
    builder: (_) => _LockedFolderUnlockDialog(
      isConfigured: state.lockedFolderConfigured,
      notifier: ref.read(lucidaProvider.notifier),
    ),
  );
  return result == true;
}

class _LockedFolderUnlockDialog extends StatefulWidget {
  const _LockedFolderUnlockDialog({
    required this.isConfigured,
    required this.notifier,
  });

  final bool isConfigured;
  final LucidaNotifier notifier;

  @override
  State<_LockedFolderUnlockDialog> createState() =>
      _LockedFolderUnlockDialogState();
}

class _LockedFolderUnlockDialogState extends State<_LockedFolderUnlockDialog> {
  final TextEditingController _pinCtrl = TextEditingController();
  final TextEditingController _confirmCtrl = TextEditingController();
  String? _errorText;
  bool _busy = false;

  @override
  void dispose() {
    _pinCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final pin = _pinCtrl.text.trim();
    if (pin.length < LockedFolderService.minPassphraseLength) {
      setState(() {
        _errorText =
            'Enter at least ${LockedFolderService.minPassphraseLength} characters.';
      });
      return;
    }
    if (!widget.isConfigured && pin != _confirmCtrl.text.trim()) {
      setState(() => _errorText = 'PIN or passphrase entries do not match.');
      return;
    }
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      if (!widget.isConfigured) {
        await widget.notifier.setupLockedFolderPassphrase(pin);
        if (!mounted) return;
        Navigator.of(context).pop(true);
      } else {
        final ok = await widget.notifier.unlockLockedFolder(pin);
        if (!mounted) return;
        if (ok) {
          Navigator.of(context).pop(true);
        } else {
          setState(() {
            _busy = false;
            _errorText = 'Incorrect PIN or passphrase.';
          });
        }
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorText = ohFriendlyErrorMessage(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isConfigured = widget.isConfigured;
    return AlertDialog(
      title: Text(
        isConfigured ? 'Unlock Locked Folder' : 'Set Up Locked Folder PIN',
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              isConfigured
                  ? 'Enter your Locked Folder PIN or passphrase to encrypt '
                      'and seal selected photos.'
                  : 'Choose a PIN or passphrase (at least 4 characters). '
                      'Photos are encrypted locally with ChaCha20-Poly1305 '
                      'AEAD and hidden from Library, Search, and Memories.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: OhSpacing.sm),
            TextField(
              key: const Key('lock_dialog_pin_field'),
              controller: _pinCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'PIN or passphrase',
              ),
            ),
            if (!isConfigured) ...[
              const SizedBox(height: OhSpacing.sm),
              TextField(
                key: const Key('lock_dialog_confirm_field'),
                controller: _confirmCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Confirm PIN or passphrase',
                ),
              ),
            ],
            if (_errorText != null) ...[
              const SizedBox(height: OhSpacing.xs),
              Text(
                _errorText!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: OhColorRoles.of(context).urgency,
                    ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('lock_dialog_submit_button'),
          onPressed: _busy ? null : _submit,
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          child: Text(isConfigured ? 'Unlock & Seal' : 'Set PIN & Seal'),
        ),
      ],
    );
  }
}

/// AEAD-encrypted Locked Folder screen for truly sensitive images (passports,
/// ID scans, medical records, surprise gifts, private photos).
///
/// Automatically locks and zeros all in-memory cryptographic keys as soon as
/// the user leaves the screen.
class LockedFolderScreen extends ConsumerStatefulWidget {
  const LockedFolderScreen({super.key});

  @override
  ConsumerState<LockedFolderScreen> createState() => _LockedFolderScreenState();
}

class _LockedFolderScreenState extends ConsumerState<LockedFolderScreen> {
  final TextEditingController _pinCtrl = TextEditingController();
  final TextEditingController _confirmCtrl = TextEditingController();
  late final LockedFolderService _lockedService;
  late final LucidaNotifier _notifier;
  bool _busy = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _lockedService = ref.read(lucidaLockedFolderServiceProvider);
    _notifier = ref.read(lucidaProvider.notifier);
  }

  @override
  void dispose() {
    _pinCtrl.dispose();
    _confirmCtrl.dispose();
    // Auto-lock immediately on screen exit so keys never linger in memory.
    if (_lockedService.isUnlocked) {
      _lockedService.lock();
      Future.microtask(() {
        try {
          _notifier.refreshFromService();
        } on Object {
          // Provider container may already be disposed in tests.
        }
      });
    }
    super.dispose();
  }

  Future<void> _handleSetup() async {
    final pin = _pinCtrl.text.trim();
    if (pin.length < LockedFolderService.minPassphraseLength) {
      setState(() {
        _errorText =
            'Passphrase or PIN must be at least ${LockedFolderService.minPassphraseLength} characters.';
      });
      return;
    }
    if (pin != _confirmCtrl.text.trim()) {
      setState(() => _errorText = 'Passphrase or PIN entries do not match.');
      return;
    }
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      await _notifier.setupLockedFolderPassphrase(pin);
      _pinCtrl.clear();
      _confirmCtrl.clear();
    } on Object catch (e) {
      if (mounted) {
        setState(() => _errorText = ohFriendlyErrorMessage(e));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _handleUnlock() async {
    final pin = _pinCtrl.text.trim();
    if (pin.isEmpty) {
      setState(() => _errorText = 'Enter your Locked Folder PIN or passphrase.');
      return;
    }
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      final ok = await _notifier.unlockLockedFolder(pin);
      if (!mounted) return;
      if (ok) {
        _pinCtrl.clear();
      } else {
        setState(() => _errorText = 'Incorrect PIN or passphrase.');
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() => _errorText = ohFriendlyErrorMessage(e));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  void _lockNow() {
    _notifier.lockLockedFolder();
    _pinCtrl.clear();
    _confirmCtrl.clear();
    setState(() => _errorText = null);
  }

  Future<void> _restoreEntry(LockedFolderEntry entry) async {
    try {
      await _notifier.restoreFromLockedFolder(entry.asset.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Restored "${entry.asset.displayTitle}" back to Library.',
          ),
        ),
      );
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ohFriendlyErrorMessage(e))),
      );
    }
  }

  Future<void> _openFolioHandoff(LockedFolderEntry entry) async {
    try {
      final handoff = await _notifier.buildFolioVitalExport(entry.asset.id);
      if (!mounted) return;
      final jsonText = handoff.toPrettyJson(includeBase64Bytes: false);
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => SafeArea(
          child: Padding(
            padding: OhSpacing.insetMd,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'OpenHearth Folio Handoff',
                    style: Theme.of(ctx).textTheme.titleLarge,
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  Text(
                    'Suggested Category: ${handoff.suggestedCategory}\n'
                    'SHA-256: ${handoff.sha256Hex.length >= 16 ? '${handoff.sha256Hex.substring(0, 16)}...' : handoff.sha256Hex}',
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                  const SizedBox(height: OhSpacing.sm),
                  Container(
                    padding: OhSpacing.insetSm,
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).colorScheme.surfaceContainerHighest,
                      borderRadius: OhRadii.sm,
                    ),
                    child: SelectableText(
                      jsonText,
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: OhSpacing.md),
                  FilledButton.icon(
                    key: const Key('copy_folio_handoff_button'),
                    onPressed: () async {
                      final messenger = ScaffoldMessenger.of(context);
                      await Clipboard.setData(ClipboardData(text: jsonText));
                      if (!ctx.mounted) return;
                      Navigator.of(ctx).pop();
                      messenger.showSnackBar(
                        const SnackBar(
                          content: Text('Copied Folio handoff JSON'),
                        ),
                      );
                    },
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    icon: const Icon(Icons.copy_outlined),
                    label: const Text('Copy Folio Handoff'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ohFriendlyErrorMessage(e))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    return PopScope(
      onPopInvokedWithResult: (_, _) {
        if (_lockedService.isUnlocked) {
          _notifier.lockLockedFolder();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Locked Folder'),
          actions: [
            if (state.lockedFolderUnlocked)
              OhBarActions(
                children: [
                  OhBarAction(
                    key: const Key('locked_lock_now_button'),
                    icon: Icons.lock_outline,
                    label: 'Lock Now',
                    onPressed: _lockNow,
                  ),
                ],
              ),
          ],
        ),
        body: !state.lockedFolderUnlocked
            ? _buildLockedGate(context, state, theme, roles)
            : _buildUnlockedView(context, state, theme, roles),
      ),
    );
  }

  Widget _buildLockedGate(
    BuildContext context,
    LucidaState state,
    ThemeData theme,
    OhColorRoles roles,
  ) {
    final configured = state.lockedFolderConfigured;
    return OhPage(
      child: ListView(
        key: const Key('locked_gate_list_view'),
        padding: const EdgeInsets.only(
          top: OhSpacing.md,
          bottom: OhSpacing.xl,
        ),
        children: [
          Card(
            child: Padding(
              padding: OhSpacing.insetLg,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(
                    configured ? Icons.lock_outline : Icons.enhanced_encryption_outlined,
                    size: 48,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(height: OhSpacing.sm),
                  Text(
                    configured
                        ? 'Locked Folder Is Sealed'
                        : 'Set Up Your Locked Folder',
                    style: theme.textTheme.headlineSmall,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  Text(
                    configured
                        ? '${state.lockedFolderCount} encrypted '
                            '${state.lockedFolderCount == 1 ? 'item' : 'items'} '
                            'protected with ChaCha20-Poly1305 AEAD. Hidden from '
                            'Library, Search, Smart Albums, People, Places, '
                            'Memories, and PunctumTemporis.'
                        : 'Protect passports, ID scans, medical records, and '
                            'private photos with local ChaCha20-Poly1305 AEAD '
                            'encryption. Your PIN or passphrase is never stored '
                            'in plaintext.',
                    style: theme.textTheme.bodySmall,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: OhSpacing.md),
                  TextField(
                    key: Key(
                      configured
                          ? 'locked_unlock_pin_field'
                          : 'locked_setup_pin_field',
                    ),
                    controller: _pinCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: configured
                          ? 'Enter PIN or passphrase'
                          : 'Create PIN or passphrase (4+ chars)',
                    ),
                    onSubmitted: (_) =>
                        configured ? _handleUnlock() : _handleSetup(),
                  ),
                  if (!configured) ...[
                    const SizedBox(height: OhSpacing.sm),
                    TextField(
                      key: const Key('locked_setup_confirm_field'),
                      controller: _confirmCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'Confirm PIN or passphrase',
                      ),
                      onSubmitted: (_) => _handleSetup(),
                    ),
                  ],
                  if (_errorText != null) ...[
                    const SizedBox(height: OhSpacing.sm),
                    Text(
                      _errorText!,
                      key: const Key('locked_unlock_error'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: roles.urgency,
                      ),
                    ),
                  ],
                  const SizedBox(height: OhSpacing.md),
                  FilledButton.icon(
                    key: Key(
                      configured
                          ? 'locked_unlock_submit_button'
                          : 'locked_setup_submit_button',
                    ),
                    onPressed: _busy
                        ? null
                        : (configured ? _handleUnlock : _handleSetup),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    icon: Icon(
                      configured ? Icons.lock_open_outlined : Icons.shield_outlined,
                    ),
                    label: Text(
                      configured ? 'Unlock Folder' : 'Set Up Locked Folder',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUnlockedView(
    BuildContext context,
    LucidaState state,
    ThemeData theme,
    OhColorRoles roles,
  ) {
    final entries = state.lockedEntries;
    return Column(
      children: [
        Expanded(
          child: OhPage(
            child: ListView(
              key: const Key('locked_unlocked_list_view'),
              padding: const EdgeInsets.only(
                top: OhSpacing.sm,
                bottom: OhSpacing.xl,
              ),
              children: [
                Card(
                  child: Padding(
                    padding: OhSpacing.insetMd,
                    child: Row(
                      children: [
                        Icon(Icons.verified_user_outlined, color: roles.success),
                        const SizedBox(width: OhSpacing.sm),
                        Expanded(
                          child: Text(
                            'Unlocked (${entries.length} '
                            '${entries.length == 1 ? 'item' : 'items'}). '
                            'Locks automatically when you leave this screen.',
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: OhSpacing.sm),
                if (entries.isEmpty)
                  Card(
                    child: Padding(
                      padding: OhSpacing.insetLg,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.lock_outline,
                            size: 48,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(height: OhSpacing.sm),
                          Text(
                            'Locked Folder Is Empty',
                            style: theme.textTheme.titleMedium,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: OhSpacing.xs),
                          Text(
                            'Choose "Move to Locked Folder" from any Photo '
                            'Detail screen or Library multi-select.',
                            style: theme.textTheme.bodySmall,
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  for (final entry in entries)
                    Card(
                      key: Key('locked_entry_card_${entry.asset.id}'),
                      margin: const EdgeInsets.only(bottom: OhSpacing.sm),
                      child: Padding(
                        padding: OhSpacing.insetMd,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                  width: 56,
                                  height: 56,
                                  child: ClipRRect(
                                    borderRadius: OhRadii.sm,
                                    child: PhotoCanvasView(
                                      asset: entry.asset,
                                      compact: true,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: OhSpacing.sm),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        entry.asset.displayTitle,
                                        style: theme.textTheme.titleMedium,
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${entry.asset.dayKey} | AEAD Encrypted',
                                        style: theme.textTheme.bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: OhSpacing.sm),
                            Wrap(
                              spacing: OhSpacing.sm,
                              runSpacing: OhSpacing.sm,
                              children: [
                                FilledButton.tonalIcon(
                                  key: Key('locked_restore_${entry.asset.id}'),
                                  onPressed: () => _restoreEntry(entry),
                                  style: FilledButton.styleFrom(
                                    minimumSize: const Size(48, 48),
                                  ),
                                  icon: const Icon(Icons.lock_open_outlined),
                                  label: const Text('Restore to Library'),
                                ),
                                OutlinedButton.icon(
                                  key: Key(
                                    'locked_folio_handoff_${entry.asset.id}',
                                  ),
                                  onPressed: () => _openFolioHandoff(entry),
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(48, 48),
                                  ),
                                  icon: const Icon(Icons.folder_shared_outlined),
                                  label: const Text('Folio Handoff'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
              ],
            ),
          ),
        ),
        Material(
          color: theme.colorScheme.surfaceContainerHigh,
          elevation: 4,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: OhSpacing.insetSm,
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const Key('locked_bottom_lock_now_button'),
                  onPressed: _lockNow,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  icon: const Icon(Icons.lock_outline),
                  label: const Text('Lock Now'),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
