import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';

import '../models/memory_reel.dart';
import '../services/locked_folder_service.dart';
import '../state/lucida_providers.dart';
import '../widgets/memory_reel_player.dart';
import '../widgets/photo_thumbnail_card.dart';
import 'locked_photo_detail_screen.dart';

/// Prompts the user to set up or unlock the Private Vault when moving photos
/// into it from Photo Detail or Library multi-select.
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

class _LockedFolderUnlockDialogState extends State<_LockedFolderUnlockDialog>
    with WidgetsBindingObserver {
  final TextEditingController _pinCtrl = TextEditingController();
  final TextEditingController _confirmCtrl = TextEditingController();
  String? _errorText;
  bool _busy = false;
  int _attemptId = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _attemptId++;
      if (_busy && mounted) {
        setState(() {
          _busy = false;
          _errorText = null;
        });
      }
    } else if (state == AppLifecycleState.resumed && mounted && _busy) {
      setState(() {
        _busy = false;
        _errorText = null;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _attemptId++;
    _pinCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final pin = _pinCtrl.text.trim();
    if (pin.length < LockedFolderService.minPassphraseLength) {
      setState(() {
        _errorText =
            'At least ${LockedFolderService.minPassphraseLength} characters.';
      });
      return;
    }
    if (!widget.isConfigured && pin != _confirmCtrl.text.trim()) {
      setState(() => _errorText = 'PINs do not match.');
      return;
    }
    final attempt = ++_attemptId;
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      if (!widget.isConfigured) {
        await widget.notifier.setupLockedFolderPassphrase(pin);
        if (!mounted || attempt != _attemptId) return;
        TextInput.finishAutofillContext(shouldSave: true);
        Navigator.of(context).pop(true);
      } else {
        final ok = await widget.notifier.unlockLockedFolder(pin);
        if (!mounted || attempt != _attemptId) return;
        if (ok) {
          TextInput.finishAutofillContext(shouldSave: true);
          Navigator.of(context).pop(true);
        } else {
          setState(() {
            _busy = false;
            _errorText = 'Wrong PIN.';
          });
        }
      }
    } on Object catch (e) {
      if (!mounted || attempt != _attemptId) return;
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
      title: Text(isConfigured ? 'Unlock Vault' : 'Set Vault PIN'),
      content: SingleChildScrollView(
        child: AutofillGroup(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('lock_dialog_pin_field'),
                controller: _pinCtrl,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.visiblePassword,
                autofillHints: isConfigured
                    ? const [AutofillHints.password]
                    : const [AutofillHints.newPassword],
                textInputAction: isConfigured
                    ? TextInputAction.done
                    : TextInputAction.next,
                decoration: InputDecoration(
                  labelText: isConfigured ? 'PIN or passphrase' : 'PIN or passphrase',
                ),
                onSubmitted: isConfigured ? (_) => _submit() : null,
              ),
              if (!isConfigured) ...[
                const SizedBox(height: OhSpacing.sm),
                TextField(
                  key: const Key('lock_dialog_confirm_field'),
                  controller: _confirmCtrl,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  keyboardType: TextInputType.visiblePassword,
                  autofillHints: const [AutofillHints.newPassword],
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(
                    labelText: 'Confirm PIN or passphrase',
                  ),
                  onSubmitted: (_) => _submit(),
                ),
                const SizedBox(height: OhSpacing.xs),
                Text(
                  'Short PINs are quick to type; 12+ chars resists offline cracking.',
                  key: const Key('lock_dialog_passphrase_hint'),
                  style: Theme.of(context).textTheme.bodySmall,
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
          child: Text(isConfigured ? 'Unlock & Seal' : 'Set PIN'),
        ),
      ],
    );
  }
}

enum _LockedSubView { photos, memories }

/// Dedicated AEAD-encrypted Private Vault with folder/album separation,
/// 3-column visual photo grid, pinch-zoom detail editor, Folio handoff,
/// search/favorites filter, animated Private Memories, and ZERO Share buttons.
///
/// Automatically locks and zeros all in-memory keys and decrypted image bytes
/// whenever the user leaves the screen or backgrounds the app.
class LockedFolderScreen extends ConsumerStatefulWidget {
  const LockedFolderScreen({super.key, this.embeddedInShell = false});

  final bool embeddedInShell;

  @override
  ConsumerState<LockedFolderScreen> createState() => _LockedFolderScreenState();
}

class _LockedFolderScreenState extends ConsumerState<LockedFolderScreen>
    with WidgetsBindingObserver {
  final TextEditingController _pinCtrl = TextEditingController();
  final TextEditingController _confirmCtrl = TextEditingController();
  final TextEditingController _searchCtrl = TextEditingController();
  final OhUndoController _undoController = OhUndoController();
  late final LockedFolderService _lockedService;
  late final LucidaNotifier _notifier;

  _LockedSubView _subView = _LockedSubView.photos;
  String? _selectedFolder;
  String _searchQuery = '';
  bool _favoritesOnly = false;
  bool _busy = false;
  int _authAttemptId = 0;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lockedService = ref.read(lucidaLockedFolderServiceProvider);
    _notifier = ref.read(lucidaProvider.notifier);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      // Invalidate any in-flight unlock/setup attempt so reopening never lands
      // in a stuck busy/soft-locked gate.
      _authAttemptId++;
      if (_busy && mounted) {
        setState(() {
          _busy = false;
          _errorText = null;
        });
      }
    } else if (state == AppLifecycleState.resumed && mounted) {
      _notifier.refreshLockedFolderState();
      if (_busy && !_lockedService.isUnlocked) {
        setState(() {
          _busy = false;
          _errorText = null;
        });
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _authAttemptId++;
    _pinCtrl.dispose();
    _confirmCtrl.dispose();
    _searchCtrl.dispose();
    _undoController.dispose();
    // Auto-lock immediately on screen exit so keys & bytes never linger.
    if (_lockedService.isUnlocked) {
      _lockedService.lock();
      Future.microtask(() {
        try {
          _notifier.refreshLockedFolderState();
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
            'At least ${LockedFolderService.minPassphraseLength} characters.';
      });
      return;
    }
    if (pin != _confirmCtrl.text.trim()) {
      setState(() => _errorText = 'PINs do not match.');
      return;
    }
    final attempt = ++_authAttemptId;
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      await _notifier.setupLockedFolderPassphrase(pin);
      if (!mounted || attempt != _authAttemptId) return;
      TextInput.finishAutofillContext(shouldSave: true);
      _pinCtrl.clear();
      _confirmCtrl.clear();
    } on Object catch (e) {
      if (mounted && attempt == _authAttemptId) {
        setState(() => _errorText = ohFriendlyErrorMessage(e));
      }
    } finally {
      if (mounted && attempt == _authAttemptId) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _handleUnlock() async {
    final pin = _pinCtrl.text.trim();
    if (pin.isEmpty) {
      setState(() => _errorText = 'Enter your PIN.');
      return;
    }
    final attempt = ++_authAttemptId;
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      final ok = await _notifier.unlockLockedFolder(pin);
      if (!mounted || attempt != _authAttemptId) return;
      if (ok) {
        TextInput.finishAutofillContext(shouldSave: true);
        _pinCtrl.clear();
      } else {
        setState(() => _errorText = 'Incorrect PIN.');
      }
    } on Object catch (e) {
      if (mounted && attempt == _authAttemptId) {
        setState(() => _errorText = ohFriendlyErrorMessage(e));
      }
    } finally {
      if (mounted && attempt == _authAttemptId) {
        setState(() => _busy = false);
      }
    }
  }

  void _lockNow() {
    _authAttemptId++;
    _undoController.dismiss();
    _notifier.lockLockedFolder();
    _pinCtrl.clear();
    _confirmCtrl.clear();
    _searchCtrl.clear();
    setState(() {
      _busy = false;
      _selectedFolder = null;
      _searchQuery = '';
      _favoritesOnly = false;
      _subView = _LockedSubView.photos;
      _errorText = null;
    });
  }

  Future<void> _showCreateFolderDialog() async {
    final created = await showDialog<String>(
      context: context,
      builder: (_) => const _FolderNameDialog(
        fieldKey: Key('locked_new_folder_name_field'),
        confirmKey: Key('locked_new_folder_confirm_button'),
        confirmLabel: 'Create',
      ),
    );
    if (created == null || created.isEmpty || !mounted) return;
    final clean = await _notifier.createLockedFolder(created);
    if (mounted) {
      setState(() {
        _subView = _LockedSubView.photos;
        _selectedFolder = clean;
      });
    }
  }

  Future<void> _showMoveToFolderSheet(
    LockedFolderEntry entry,
    List<String> folders,
  ) async {
    final current = entry.effectiveFolderName;
    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: OhSpacing.insetMd,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Move to Folder',
                style: Theme.of(ctx).textTheme.titleMedium,
              ),
              const SizedBox(height: OhSpacing.xs),
              for (final folder in folders) ...[
                ListTile(
                  key: Key('move_to_locked_folder_$folder'),
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_outlined),
                  title: Text(folder),
                  trailing: folder == current
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () => Navigator.of(ctx).pop(folder),
                ),
                const Divider(height: 1),
              ],
              ListTile(
                key: const Key('move_to_new_locked_folder_tile'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.create_new_folder_outlined),
                title: const Text('New folder'),
                onTap: () => Navigator.of(ctx).pop('__new__'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || selected == null) return;
    if (selected == '__new__') {
      final name = await showDialog<String>(
        context: context,
        builder: (_) => const _FolderNameDialog(
          fieldKey: Key('locked_move_new_folder_field'),
          confirmKey: Key('locked_move_new_folder_confirm'),
          confirmLabel: 'Move',
        ),
      );
      if (name != null && name.isNotEmpty && mounted) {
        await _notifier.moveLockedAssetToFolder(entry.asset.id, name);
      }
      return;
    }
    if (selected != current) {
      await _notifier.moveLockedAssetToFolder(entry.asset.id, selected);
    }
  }

  Future<void> _openLockedDetail(
    String assetId, {
    List<String>? assetIds,
  }) async {
    final result = await Navigator.of(context).push<LockedDetailActionResult?>(
      MaterialPageRoute<LockedDetailActionResult?>(
        builder: (_) => LockedPhotoDetailScreen(
          assetId: assetId,
          assetIds: assetIds,
        ),
      ),
    );
    if (!mounted || result == null) return;
    if (result.wasUnlockedToLibrary) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unlocked "${result.asset.displayTitle}"')),
      );
    } else {
      ScaffoldMessenger.of(context).clearSnackBars();
      final deletedAsset = result.asset;
      final deletedBytes = result.bytes;
      _undoController.show(
        message: 'Deleted "${deletedAsset.displayTitle}"',
        onUndo: () => _notifier.restoreDeletedLockedAsset(
          deletedAsset,
          deletedBytes,
        ),
      );
    }
  }

  Future<void> _createLockedReel(LucidaState state) async {
    final assets = [for (final e in state.lockedEntries) e.asset];
    if (assets.isEmpty) return;
    final picked = await showNewReelDialog(
      context,
      assets: assets,
      memoryBytesById: state.lockedDecryptedBytes,
      isLockedVault: true,
    );
    if (picked == null || picked.assetIds.isEmpty) return;
    await _notifier.addLockedReel(
      title: picked.title,
      assetIds: picked.assetIds,
    );
    if (mounted) {
      setState(() => _subView = _LockedSubView.memories);
    }
  }

  void _playLockedReel(MemoryReel reel, LucidaState state) {
    final byId = {for (final e in state.lockedEntries) e.asset.id: e.asset};
    final assets = [
      for (final id in reel.assetIds)
        if (byId[id] != null) byId[id]!,
    ];
    if (assets.isEmpty) return;
    final videoVolume = ref.read(lucidaVideoVolumeProvider);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MemoryReelPlayerScreen(
          reel: reel,
          assets: assets,
          memoryBytesById: state.lockedDecryptedBytes,
          loadBytes: _lockedService.getDecryptedBytes,
          lockedService: _lockedService,
          isLockedVault: true,
          initialMuted: videoVolume.initialMuted,
          onMutedChanged: (muted) => ref
              .read(lucidaVideoVolumeProvider.notifier)
              .recordUserMuteChoice(muted),
          onOpenAsset: (asset) => _openLockedDetail(asset.id),
        ),
      ),
    );
  }

  List<LockedFolderEntry> _filteredEntries(List<LockedFolderEntry> entries) {
    final q = _searchQuery.trim().toLowerCase();
    final folderFilter = _selectedFolder;
    return entries.where((entry) {
      if (folderFilter != null && entry.effectiveFolderName != folderFilter) {
        return false;
      }
      final a = entry.asset;
      if (_favoritesOnly && !a.isFavorite) return false;
      if (q.isEmpty) return true;
      final hay = [
        a.displayTitle,
        a.caption,
        a.dayKey,
        a.exif.placeLabel,
        entry.effectiveFolderName,
        ...a.tags,
        ...a.people,
      ].join(' ').toLowerCase();
      return hay.contains(q);
    }).toList();
  }

  List<({String folder, List<LockedFolderEntry> entries})> _groupByFolder(
    List<LockedFolderEntry> entries,
  ) {
    final grouped = <String, List<LockedFolderEntry>>{};
    for (final entry in entries) {
      grouped
          .putIfAbsent(entry.effectiveFolderName, () => <LockedFolderEntry>[])
          .add(entry);
    }
    final keys = grouped.keys.toList()
      ..sort((a, b) {
        if (a == LockedFolderService.defaultFolderName &&
            b != LockedFolderService.defaultFolderName) {
          return -1;
        }
        if (b == LockedFolderService.defaultFolderName &&
            a != LockedFolderService.defaultFolderName) {
          return 1;
        }
        return a.toLowerCase().compareTo(b.toLowerCase());
      });
    return [
      for (final key in keys) (folder: key, entries: grouped[key]!),
    ];
  }

  Widget _buildPhotoGridSliver({
    required Key? gridKey,
    required List<LockedFolderEntry> items,
    required List<String> carouselIds,
    required List<String> allFolders,
    required bool blurPreviews,
    required ThemeData theme,
  }) {
    return SliverGrid(
      key: gridKey,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 2,
        crossAxisSpacing: 2,
        childAspectRatio: 1.0,
      ),
      delegate: SliverChildBuilderDelegate(
        (ctx, i) {
          final entry = items[i];
          final asset = entry.asset;
          return Semantics(
            button: true,
            label: asset.displayTitle,
            child: Material(
              key: Key('locked_entry_card_${asset.id}'),
              clipBehavior: Clip.antiAlias,
              borderRadius: OhRadii.sm,
              child: InkWell(
                key: Key('locked_photo_tap_${asset.id}'),
                onTap: () => _openLockedDetail(
                  asset.id,
                  assetIds: carouselIds,
                ),
                onLongPress: () => _showMoveToFolderSheet(entry, allFolders),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    LazyLockedPhotoView(
                      lockedService: _lockedService,
                      entry: entry,
                      compact: true,
                      showDateStampOverlay: false,
                      blurPreview: blurPreviews,
                    ),
                    if (asset.isVideo)
                      Positioned(
                        top: 4,
                        right: 4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            asset.formattedDuration,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 10,
                            ),
                          ),
                        ),
                      ),
                    if (asset.isFavorite)
                      Positioned(
                        bottom: 4,
                        left: 4,
                        child: Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(
                            Icons.favorite,
                            size: 13,
                            color: Colors.white,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
        childCount: items.length,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    final scaffold = Scaffold(
      key: const Key('private_vault_screen'),
      appBar: AppBar(
        title: const Text('Private Vault'),
        actions: [
          if (state.lockedFolderUnlocked)
            OhBarActions(
              children: [
                OhBarAction(
                  key: const Key('locked_new_folder_button'),
                  icon: Icons.create_new_folder_outlined,
                  label: 'Folder',
                  onPressed: _showCreateFolderDialog,
                ),
                OhBarAction(
                  key: const Key('locked_new_reel_button'),
                  icon: Icons.movie_creation_outlined,
                  label: 'Reel',
                  onPressed: state.lockedEntries.isEmpty
                      ? null
                      : () => _createLockedReel(state),
                ),
                OhBarAction(
                  key: const Key('locked_lock_now_button'),
                  icon: Icons.lock_outline,
                  label: 'Lock',
                  onPressed: _lockNow,
                ),
              ],
            ),
        ],
      ),
      body: !state.lockedFolderUnlocked
          ? _buildLockedGate(context, state, theme, roles)
          : _buildUnlockedView(context, state, theme, roles),
    );

    if (widget.embeddedInShell) {
      return scaffold;
    }

    return PopScope(
      onPopInvokedWithResult: (_, _) {
        if (_lockedService.isUnlocked) {
          _undoController.dismiss();
          _notifier.lockLockedFolder();
        }
      },
      child: scaffold,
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
          top: OhSpacing.xl,
          bottom: OhSpacing.xl,
        ),
        children: [
          Icon(
            configured
                ? Icons.lock_outline
                : Icons.enhanced_encryption_outlined,
            size: 44,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(height: OhSpacing.sm),
          Text(
            configured ? 'Private Vault' : 'Set Vault PIN',
            style: theme.textTheme.headlineSmall,
            textAlign: TextAlign.center,
          ),
          if (configured && state.lockedFolderCount > 0) ...[
            const SizedBox(height: OhSpacing.xs),
            Text(
              '${state.lockedFolderCount} '
              '${state.lockedFolderCount == 1 ? 'item' : 'items'}',
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ],
          const SizedBox(height: OhSpacing.lg),
          AutofillGroup(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: Key(
                    configured
                        ? 'locked_unlock_pin_field'
                        : 'locked_setup_pin_field',
                  ),
                  controller: _pinCtrl,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  keyboardType: TextInputType.visiblePassword,
                  autofillHints: configured
                      ? const [AutofillHints.password]
                      : const [AutofillHints.newPassword],
                  textInputAction: configured
                      ? TextInputAction.done
                      : TextInputAction.next,
                  decoration: InputDecoration(
                    labelText: configured
                        ? 'PIN or passphrase'
                        : 'Create PIN or passphrase',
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
                    autocorrect: false,
                    enableSuggestions: false,
                    keyboardType: TextInputType.visiblePassword,
                    autofillHints: const [AutofillHints.newPassword],
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(
                      labelText: 'Confirm PIN or passphrase',
                    ),
                    onSubmitted: (_) => _handleSetup(),
                  ),
                  const SizedBox(height: OhSpacing.xs),
                  Text(
                    'Short PINs are quick to type; 12+ chars resists offline cracking.',
                    key: const Key('vault_passphrase_hint'),
                    style: theme.textTheme.bodySmall,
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
                    configured
                        ? Icons.lock_open_outlined
                        : Icons.shield_outlined,
                  ),
                  label: Text(configured ? 'Unlock' : 'Set PIN'),
                ),
              ],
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
    final folders = state.lockedFolders;
    final activeFolder =
        _selectedFolder != null && folders.contains(_selectedFolder)
            ? _selectedFolder
            : null;
    if (activeFolder != _selectedFolder) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _selectedFolder != activeFolder) {
          setState(() => _selectedFolder = activeFolder);
        }
      });
    }
    final filtered = _filteredEntries(entries);
    final reels = state.lockedReels;
    final blurPreviews = state.blurPreviewThumbnails;
    final carouselIds = [for (final item in filtered) item.asset.id];
    final folderSections =
        activeFolder == null ? _groupByFolder(filtered) : const [];

    return Column(
      children: [
        Expanded(
          child: OhPage(
            padding: EdgeInsets.zero,
            child: CustomScrollView(
              key: const Key('locked_unlocked_list_view'),
              cacheExtent: 100,
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      OhSpacing.md,
                      OhSpacing.xs,
                      OhSpacing.md,
                      OhSpacing.sm,
                    ),
                    child: SegmentedButton<_LockedSubView>(
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment<_LockedSubView>(
                          value: _LockedSubView.photos,
                          label: Text(
                            'Photos (${entries.length})',
                            key: const Key('locked_tab_photos'),
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        ButtonSegment<_LockedSubView>(
                          value: _LockedSubView.memories,
                          label: Text(
                            'Memories (${reels.length})',
                            key: const Key('locked_tab_memories'),
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                      selected: {_subView},
                      onSelectionChanged: (sel) {
                        if (sel.isNotEmpty) {
                          setState(() => _subView = sel.first);
                        }
                      },
                    ),
                  ),
                ),

                if (entries.isEmpty && folders.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.lock_outline,
                            size: 44,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(height: OhSpacing.sm),
                          Text(
                            'Vault is empty',
                            style: theme.textTheme.titleMedium,
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  )
                else if (_subView == _LockedSubView.photos) ...[
                  if (folders.isNotEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          OhSpacing.md,
                          0,
                          OhSpacing.md,
                          OhSpacing.xs,
                        ),
                        child: SingleChildScrollView(
                          key: const Key('locked_folder_filter_row'),
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              Padding(
                                padding:
                                    const EdgeInsets.only(right: OhSpacing.xs),
                                child: ChoiceChip(
                                  key: const Key('locked_folder_chip_all'),
                                  visualDensity: VisualDensity.compact,
                                  selected: activeFolder == null,
                                  label: const Text('All'),
                                  onSelected: (_) =>
                                      setState(() => _selectedFolder = null),
                                ),
                              ),
                              for (final folder in folders)
                                Padding(
                                  padding: const EdgeInsets.only(
                                    right: OhSpacing.xs,
                                  ),
                                  child: ChoiceChip(
                                    key: Key('locked_folder_chip_$folder'),
                                    visualDensity: VisualDensity.compact,
                                    selected: activeFolder == folder,
                                    label: Text(folder),
                                    onSelected: (_) => setState(
                                      () => _selectedFolder = folder,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),

                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        OhSpacing.md,
                        0,
                        OhSpacing.md,
                        OhSpacing.sm,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const Key('locked_search_field'),
                              controller: _searchCtrl,
                              decoration: InputDecoration(
                                isDense: true,
                                hintText: 'Search vault',
                                prefixIcon: const Icon(Icons.search, size: 20),
                                suffixIcon: _searchQuery.isEmpty
                                    ? null
                                    : IconButton(
                                        tooltip: 'Clear vault search',
                                        onPressed: () {
                                          _searchCtrl.clear();
                                          setState(() => _searchQuery = '');
                                        },
                                        icon: const Icon(Icons.clear, size: 18),
                                      ),
                              ),
                              onChanged: (v) =>
                                  setState(() => _searchQuery = v),
                            ),
                          ),
                          const SizedBox(width: OhSpacing.xs),
                          FilterChip(
                            key: const Key('locked_filter_favorites'),
                            selected: _favoritesOnly,
                            avatar: Icon(
                              _favoritesOnly
                                  ? Icons.favorite
                                  : Icons.favorite_border,
                              size: 16,
                            ),
                            label: const Text('Fav'),
                            onSelected: (v) =>
                                setState(() => _favoritesOnly = v),
                          ),
                        ],
                      ),
                    ),
                  ),

                  if (filtered.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: OhSpacing.lg,
                        ),
                        child: Center(
                          child: Text(
                            activeFolder != null && _searchQuery.isEmpty
                                ? 'No photos in $activeFolder'
                                : 'No matching photos',
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                      ),
                    )
                  else if (activeFolder == null && folderSections.length > 1)
                    for (var sIdx = 0; sIdx < folderSections.length; sIdx++) ...[
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(
                            OhSpacing.md,
                            OhSpacing.sm,
                            OhSpacing.md,
                            OhSpacing.xs,
                          ),
                          child: Text(
                            folderSections[sIdx].folder,
                            key: Key(
                              'locked_folder_section_${folderSections[sIdx].folder}',
                            ),
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                      ),
                      _buildPhotoGridSliver(
                        gridKey: sIdx == 0
                            ? const Key('locked_photos_grid')
                            : Key(
                                'locked_photos_grid_${folderSections[sIdx].folder}',
                              ),
                        items: folderSections[sIdx].entries,
                        carouselIds: carouselIds,
                        allFolders: folders,
                        blurPreviews: blurPreviews,
                        theme: theme,
                      ),
                    ]
                  else
                    _buildPhotoGridSliver(
                      gridKey: const Key('locked_photos_grid'),
                      items: filtered,
                      carouselIds: carouselIds,
                      allFolders: folders,
                      blurPreviews: blurPreviews,
                      theme: theme,
                    ),
                ] else ...[
                  if (reels.isEmpty && state.dismissedLockedReelIds.isNotEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: OhSpacing.md,
                        ),
                        child: Column(
                          children: [
                            Text(
                              'No memories shown',
                              style: theme.textTheme.titleSmall,
                            ),
                            const SizedBox(height: OhSpacing.xs),
                            OutlinedButton.icon(
                              key: const Key(
                                'restore_dismissed_locked_reels_button',
                              ),
                              onPressed: _notifier.restoreDismissedLockedReels,
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                              icon: const Icon(Icons.restore),
                              label: Text(
                                'Restore (${state.dismissedLockedReelIds.length})',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (ctx, index) {
                        final reel = reels[index];
                        final coverEntry = state.findLockedEntry(
                          reel.assetIds.first,
                        );
                        if (coverEntry == null) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(
                            OhSpacing.md,
                            0,
                            OhSpacing.md,
                            OhSpacing.sm,
                          ),
                          child: Card(
                            key: Key('locked_reel_card_${reel.id}'),
                            clipBehavior: Clip.antiAlias,
                            margin: EdgeInsets.zero,
                            child: InkWell(
                              onTap: () => _playLockedReel(reel, state),
                              child: SizedBox(
                                height: 184,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    LazyLockedPhotoView(
                                      lockedService: _lockedService,
                                      entry: coverEntry,
                                      compact: false,
                                      showDateStampOverlay: false,
                                      blurPreview: blurPreviews,
                                      decodeWidth: 640,
                                    ),
                                    DecoratedBox(
                                      decoration: BoxDecoration(
                                        gradient: LinearGradient(
                                          begin: Alignment.topCenter,
                                          end: Alignment.bottomCenter,
                                          colors: [
                                            Colors.transparent,
                                            Colors.black.withValues(
                                              alpha: 0.74,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      top: OhSpacing.xs,
                                      right: OhSpacing.xs,
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          IconButton(
                                            key: Key(
                                              'delete_locked_reel_${reel.id}',
                                            ),
                                            tooltip: 'Delete locked memory',
                                            constraints: const BoxConstraints(
                                              minWidth: 48,
                                              minHeight: 48,
                                            ),
                                            onPressed: () => _notifier
                                                .deleteLockedReel(reel.id),
                                            icon: const Icon(
                                              Icons.delete_outline,
                                              color: Colors.white,
                                            ),
                                          ),
                                          const Padding(
                                            padding: EdgeInsets.all(8),
                                            child: Icon(
                                              Icons.play_circle_fill,
                                              color: Colors.white,
                                              size: 36,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Positioned(
                                      left: OhSpacing.md,
                                      right: OhSpacing.md,
                                      bottom: OhSpacing.md,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              const Icon(
                                                Icons.lock_outline,
                                                size: 16,
                                                color: Colors.white70,
                                              ),
                                              const SizedBox(width: 4),
                                              Expanded(
                                                child: Text(
                                                  reel.title,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: theme
                                                      .textTheme.titleMedium
                                                      ?.copyWith(
                                                    color: Colors.white,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          Text(
                                            reel.subtitle,
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                              color: Colors.white70,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                      childCount: reels.length,
                    ),
                  ),
                ],
                const SliverToBoxAdapter(
                  child: SizedBox(height: OhSpacing.xl),
                ),
              ],
            ),
          ),
        ),
        OhUndoBar(controller: _undoController),
      ],
    );
  }
}

class _FolderNameDialog extends StatefulWidget {
  const _FolderNameDialog({
    required this.fieldKey,
    required this.confirmKey,
    required this.confirmLabel,
  });

  final Key fieldKey;
  final Key confirmKey;
  final String confirmLabel;

  @override
  State<_FolderNameDialog> createState() => _FolderNameDialogState();
}

class _FolderNameDialogState extends State<_FolderNameDialog> {
  final TextEditingController _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _ctrl.text.trim();
    if (text.isEmpty) return;
    Navigator.of(context).pop(text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New Folder'),
      content: TextField(
        key: widget.fieldKey,
        controller: _ctrl,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Folder name'),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: widget.confirmKey,
          onPressed: _submit,
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
