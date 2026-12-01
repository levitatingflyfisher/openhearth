import 'package:flutter/material.dart';

import 'library_screen.dart';
import 'memories_screen.dart';
import 'search_dam_screen.dart';
import 'settings_screen.dart';

/// Top-level bottom-navigation shell providing flat, thumb-reachable access to
/// Photos, Memories, Search, and Vault.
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
    _index = widget.initialIndex;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: [
          LibraryScreen(onOpenSearch: () => setState(() => _index = 2)),
          const MemoriesScreen(),
          const SearchDamScreen(),
          const SettingsScreen(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        key: const Key('lucida_bottom_nav'),
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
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
            icon: Icon(Icons.shield_outlined),
            selectedIcon: Icon(Icons.shield),
            label: 'Vault',
          ),
        ],
      ),
    );
  }
}
