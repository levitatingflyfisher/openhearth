import 'package:flutter/material.dart';

import 'library_screen.dart';
import 'memories_screen.dart';
import 'search_dam_screen.dart';

/// Top-level 3-tab bottom-navigation shell providing flat, thumb-reachable
/// access to Photos, Memories, and Search.
///
/// Private Vault lives discreetly inside Settings rather than as a prominent
/// bottom-bar tab.
class LucidaShell extends StatefulWidget {
  const LucidaShell({super.key, this.initialIndex = 0});

  final int initialIndex;

  @override
  State<LucidaShell> createState() => _LucidaShellState();
}

class _LucidaShellState extends State<LucidaShell> {
  late int _index;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, 2);
  }

  void _selectTab(int nextIndex) {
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
        ],
      ),
    );
  }
}
