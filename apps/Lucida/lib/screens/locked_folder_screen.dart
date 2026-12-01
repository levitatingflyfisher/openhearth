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

/// Prompts the user to set up or unlock the Locked Folder when moving photos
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
            'At least ${LockedFolderService.minPassphraseLength} characters.';
      });
      return;
    }
    if (!widget.isConfigured && pin != _confirmCtrl.text.trim()) {
      setState(() => _errorText = 'PINs do not match.');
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
            _errorText = 'Wrong PIN.';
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
      title: Text(isConfigured ? 'Unlock Folder' : 'Set Locked PIN'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const Key('lock_dialog_pin_field'),
              controller: _pinCtrl,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'PIN or passphrase'),
            ),
            if (!isConfigured) ...[
              const SizedBox(height: OhSpacing.sm),
              TextField(
                key: const Key('lock_dialog_confirm_field'),
                controller: _confirmCtrl,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Confirm PIN'),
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
          child: Text(isConfigured ? 'Unlock & Seal' : 'Set PIN'),
        ),
      ],
    );
  }
}

enum _LockedSubView { photos, memories }

/// AEAD-encrypted Locked Folder with full unlocked parity (real decrypted photo
/// grid, pinch-zoom detail editor, search/favorites filter, and parallel
/// animated Locked Memories) and ZERO Share buttons.
///
/// Automatically locks and zeros all in-memory keys and decrypted image bytes
/// as soon as the user leaves the screen.
class LockedFolderScreen extends ConsumerStatefulWidget {
  const LockedFolderScreen({super.key});

  @override
  ConsumerState<LockedFolderScreen> createState() => _LockedFolderScreenState();
}

class _LockedFolderScreenState extends ConsumerState<LockedFolderScreen> {
  final TextEditingController _pinCtrl = TextEditingController();
  final TextEditingController _confirmCtrl = TextEditingController();
  final TextEditingController _searchCtrl = TextEditingController();
  final OhUndoController _undoController = OhUndoController();
  late final LockedFolderService _lockedService;
  late final LucidaNotifier _notifier;

  _LockedSubView _subView = _LockedSubView.photos;
  String _searchQuery = '';
  bool _favoritesOnly = false;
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
      setState(() => _errorText = 'Enter your PIN.');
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
        setState(() => _errorText = 'Incorrect PIN.');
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
    _undoController.dismiss();
    _notifier.lockLockedFolder();
    _pinCtrl.clear();
    _confirmCtrl.clear();
    _searchCtrl.clear();
    setState(() {
      _searchQuery = '';
      _favoritesOnly = false;
      _subView = _LockedSubView.photos;
      _errorText = null;
    });
  }

  Future<void> _restoreEntry(LockedFolderEntry entry) async {
    try {
      await _notifier.restoreFromLockedFolder(entry.asset.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unlocked "${entry.asset.displayTitle}"')),
      );
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ohFriendlyErrorMessage(e))),
      );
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
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MemoryReelPlayerScreen(
          reel: reel,
          assets: assets,
          memoryBytesById: state.lockedDecryptedBytes,
          loadBytes: _lockedService.getDecryptedBytes,
          isLockedVault: true,
          onOpenAsset: (asset) => _openLockedDetail(asset.id),
        ),
      ),
    );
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
                    'Suggested Category: ${handoff.suggestedCategory}',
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
                        const SnackBar(content: Text('Copied Folio handoff')),
                      );
                    },
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    icon: const Icon(Icons.copy_outlined),
                    label: const Text('Copy Handoff'),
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

  List<LockedFolderEntry> _filteredEntries(List<LockedFolderEntry> entries) {
    final q = _searchQuery.trim().toLowerCase();
    return entries.where((entry) {
      final a = entry.asset;
      if (_favoritesOnly && !a.isFavorite) return false;
      if (q.isEmpty) return true;
      final hay = [
        a.displayTitle,
        a.caption,
        a.dayKey,
        a.exif.placeLabel,
        ...a.tags,
        ...a.people,
      ].join(' ').toLowerCase();
      return hay.contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(lucidaProvider);
    final theme = Theme.of(context);
    final roles = OhColorRoles.of(context);

    return PopScope(
      onPopInvokedWithResult: (_, _) {
        if (_lockedService.isUnlocked) {
          _undoController.dismiss();
          _notifier.lockLockedFolder();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(state.lockedFolderUnlocked ? 'Locked' : 'Locked Folder'),
          actions: [
            if (state.lockedFolderUnlocked)
              OhBarActions(
                children: [
                  OhBarAction(
                    key: const Key('locked_new_reel_button'),
                    icon: Icons.movie_creation_outlined,
                    label: 'New Reel',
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
                    configured
                        ? Icons.lock_outline
                        : Icons.enhanced_encryption_outlined,
                    size: 44,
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
                            '${state.lockedFolderCount == 1 ? 'item' : 'items'}'
                        : '4+ character local PIN',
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
                      labelText: configured ? 'PIN' : 'Create PIN',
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
                        labelText: 'Confirm PIN',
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
                      configured
                          ? Icons.lock_open_outlined
                          : Icons.shield_outlined,
                    ),
                    label: Text(configured ? 'Unlock' : 'Set PIN'),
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
    final filtered = _filteredEntries(entries);
    final reels = state.lockedReels;
    final blurPreviews = state.blurPreviewThumbnails;

    return Column(
      children: [
        Expanded(
          child: OhPage(
            child: CustomScrollView(
              key: const Key('locked_unlocked_list_view'),
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(
                      top: OhSpacing.xs,
                      bottom: OhSpacing.sm,
                    ),
                    child: Wrap(
                      spacing: OhSpacing.xs,
                      runSpacing: OhSpacing.xs,
                      children: [
                        ChoiceChip(
                          key: const Key('locked_tab_photos'),
                          selected: _subView == _LockedSubView.photos,
                          avatar: const Icon(
                            Icons.photo_library_outlined,
                            size: 16,
                          ),
                          label: Text('Photos (${entries.length})'),
                          onSelected: (_) =>
                              setState(() => _subView = _LockedSubView.photos),
                        ),
                        ChoiceChip(
                          key: const Key('locked_tab_memories'),
                          selected: _subView == _LockedSubView.memories,
                          avatar: const Icon(
                            Icons.auto_stories_outlined,
                            size: 16,
                          ),
                          label: Text('Memories (${reels.length})'),
                          onSelected: (_) => setState(
                            () => _subView = _LockedSubView.memories,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                if (entries.isEmpty)
                  SliverToBoxAdapter(
                    child: Card(
                      child: Padding(
                        padding: OhSpacing.insetLg,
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
                              'Locked Folder Is Empty',
                              style: theme.textTheme.titleMedium,
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                else if (_subView == _LockedSubView.photos) ...[
                  // Parallel search & favorites filter strictly inside Locked Vault
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: OhSpacing.sm),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const Key('locked_search_field'),
                              controller: _searchCtrl,
                              decoration: InputDecoration(
                                isDense: true,
                                hintText: 'Search locked',
                                prefixIcon: const Icon(Icons.search, size: 20),
                                suffixIcon: _searchQuery.isEmpty
                                    ? null
                                    : IconButton(
                                        tooltip: 'Clear locked search',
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
                            'No matching locked photos',
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                      ),
                    )
                  else
                    SliverGrid(
                      key: const Key('locked_photos_grid'),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 2,
                        mainAxisSpacing: 8,
                        crossAxisSpacing: 8,
                        childAspectRatio: 0.82,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (ctx, i) {
                          final entry = filtered[i];
                          final asset = entry.asset;
                          return Card(
                            key: Key('locked_entry_card_${asset.id}'),
                            clipBehavior: Clip.antiAlias,
                            margin: EdgeInsets.zero,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(
                                  child: InkWell(
                                    key: Key('locked_photo_tap_${asset.id}'),
                                    onTap: () => _openLockedDetail(
                                      asset.id,
                                      assetIds: [
                                        for (final item in filtered)
                                          item.asset.id,
                                      ],
                                    ),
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
                                        if (asset.isFavorite)
                                          Positioned(
                                            top: 6,
                                            right: 6,
                                            child: Container(
                                              padding: const EdgeInsets.all(4),
                                              decoration: BoxDecoration(
                                                color: Colors.black.withValues(
                                                  alpha: 0.65,
                                                ),
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                              ),
                                              child: const Icon(
                                                Icons.favorite,
                                                size: 14,
                                                color: Colors.white,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                                Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(8, 4, 4, 2),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          asset.displayTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.labelMedium,
                                        ),
                                      ),
                                      IconButton(
                                        key: Key('locked_restore_${asset.id}'),
                                        tooltip: 'Unlock to Photos',
                                        constraints: const BoxConstraints(
                                          minWidth: 48,
                                          minHeight: 48,
                                        ),
                                        onPressed: () => _restoreEntry(entry),
                                        icon: const Icon(
                                          Icons.lock_open_outlined,
                                          size: 18,
                                        ),
                                      ),
                                      IconButton(
                                        key: Key(
                                          'locked_folio_handoff_${asset.id}',
                                        ),
                                        tooltip: 'Folio Handoff',
                                        constraints: const BoxConstraints(
                                          minWidth: 48,
                                          minHeight: 48,
                                        ),
                                        onPressed: () =>
                                            _openFolioHandoff(entry),
                                        icon: const Icon(
                                          Icons.folder_shared_outlined,
                                          size: 18,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                        childCount: filtered.length,
                      ),
                    ),
                ] else ...[
                  // Locked Memories: parallel auto + custom short animated reels
                  if (reels.isEmpty && state.dismissedLockedReelIds.isNotEmpty)
                    SliverToBoxAdapter(
                      child: Card(
                        child: Padding(
                          padding: OhSpacing.insetMd,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'No locked memories shown',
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
                                  'Restore dismissed memories (${state.dismissedLockedReelIds.length})',
                                ),
                              ),
                            ],
                          ),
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
                          padding: const EdgeInsets.only(bottom: OhSpacing.sm),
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
