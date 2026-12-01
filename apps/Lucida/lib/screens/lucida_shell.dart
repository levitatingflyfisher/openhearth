import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/lucida_providers.dart';
import 'library_screen.dart';
import 'locked_folder_screen.dart';
import 'memories_screen.dart';
import 'search_dam_screen.dart';

/// Top-level bottom-navigation shell providing flat, thumb-reachable access to
/// Photos, Memories, Search, and the dedicated Private Vault.
///
/// Switching away from the Vault tab immediately locks the Private Vault and
/// zeros in-memory keys and decrypted thumbnails.
class LucidaShell extends ConsumerStatefulWidget {
  const LucidaShell({super.key, this.initialIndex = 0});

  final int initialIndex;

  @override
  ConsumerState<LucidaShell> createState() => _LucidaShellState();
}

class _LucidaShellState extends ConsumerState<LucidaShell> {
  static const int _kVaultTabIndex = 3;

  late int _index;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex;
  }

  void _selectTab(int nextIndex) {
    if (_index == _kVaultTabIndex && nextIndex != _kVaultTabIndex) {
      ref.read(lucidaProvider.notifier).lockLockedFolder();
    }
    if (_index != nextIndex) {
      setState(() => _index = nextIndex);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: [
          LibraryScreen(onOpenSearch: () => _selectTab(2)),
          const MemoriesScreen(),
          const SearchDamScreen(),
          const LockedFolderScreen(embeddedInShell: true),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        key: const Key('lucida_bottom_nav'),
        selectedIndex: _index,
        onDestinationSelected: _selectTab,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.photo_library_outlined),
            selectedIcon: Icon(Icons.photo_library),
            label: 'Photos',
          ),
          NavigationDestination(
            icon: Icon(Icons.auto_stories_outlined),
            selectedIcon: Icon(Icons.auto_stories),
            label: 'Memories',
          ),
          NavigationDestination(
            icon: Icon(Icons.manage_search_outlined),
            selectedIcon: Icon(Icons.manage_search),
            label: 'Search',
          ),
          NavigationDestination(
            icon: Icon(Icons.lock_outline),
            selectedIcon: Icon(Icons.lock),
            label: 'Vault',
          ),
        ],
      ),
    );
  }
}
