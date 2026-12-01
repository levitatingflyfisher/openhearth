import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

Directory _monorepoRoot() {
  final dir = Directory.current;
  final candidate = dir.parent.parent;
  if (File('${candidate.path}/AGENTS.md').existsSync() &&
      Directory('${candidate.path}/packages').existsSync()) {
    return candidate;
  }
  if (File('${dir.path}/AGENTS.md').existsSync() &&
      Directory('${dir.path}/packages').existsSync()) {
    return dir;
  }
  throw StateError('Could not locate OpenHearth monorepo root from ${dir.path}');
}

const _skipDirs = <String>{
  '.git',
  '.dart_tool',
  '.gradle',
  'build',
  'node_modules',
  'target',
  'ios',
  'macos',
  'linux',
  'windows',
};

Iterable<File> _walkFiles(Directory root) sync* {
  if (!root.existsSync()) return;
  for (final entity in root.listSync(followLinks: false)) {
    if (entity is Directory) {
      final name = entity.uri.pathSegments
          .where((s) => s.isNotEmpty)
          .lastOrNull;
      if (name != null && _skipDirs.contains(name)) continue;
      yield* _walkFiles(entity);
    } else if (entity is File) {
      yield entity;
    }
  }
}

void main() {
  group('OpenHearth architecture invariants', () {
    test('root AGENTS.md exists, stays <= 8192 bytes, and has zero em-dashes', () {
      final root = _monorepoRoot();
      final agents = File('${root.path}/AGENTS.md');
      expect(agents.existsSync(), isTrue, reason: 'AGENTS.md must exist at monorepo root.');
      final bytes = agents.readAsBytesSync();
      expect(
        bytes.length,
        lessThanOrEqualTo(8192),
        reason:
            'AGENTS.md is ${bytes.length} bytes (cap 8192). Keep deep reference in docs/ or package AGENTS.md.',
      );
      final text = agents.readAsStringSync();
      expect(
        text.contains('\u2014'),
        isFalse,
        reason: 'AGENTS.md contains Unicode em-dash U+2014; use plain punctuation instead.',
      );
    });

    test('mandatory release APK script exists', () {
      final root = _monorepoRoot();
      expect(
        File('${root.path}/scripts/build-release-apk.sh').existsSync(),
        isTrue,
        reason: 'scripts/build-release-apk.sh is the single canonical Android release APK builder.',
      );
    });

    test('SyncOrchestrator is not re-introduced anywhere in apps/ or packages/', () {
      final root = _monorepoRoot();
      final offenders = <String>[];
      for (final top in ['apps', 'packages']) {
        for (final file in _walkFiles(Directory('${root.path}/$top'))) {
          final rel = file.path.substring(root.path.length + 1);
          if (rel.startsWith('packages/oh_fleet_conformance/test/')) continue;
          if (rel.endsWith('sync_orchestrator.dart')) {
            offenders.add(rel);
          } else if (rel.endsWith('.dart')) {
            final content = file.readAsStringSync();
            if (RegExp(r'\bclass\s+SyncOrchestrator\b').hasMatch(content)) {
              offenders.add(rel);
            }
          }
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            'SyncOrchestrator must not be re-introduced (found: $offenders). '
            'Use packages/oh_courier + native/hearthSync for all encrypted sync.',
      );
    });

    test('plaintext .ohbk.json backup files are not tracked under apps/, packages/, or web/', () {
      final root = _monorepoRoot();
      final offenders = <String>[];
      for (final top in ['apps', 'packages', 'web']) {
        for (final file in _walkFiles(Directory('${root.path}/$top'))) {
          final rel = file.path.substring(root.path.length + 1);
          if (rel.endsWith('.ohbk.json')) {
            offenders.add(rel);
          }
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            'Plaintext .ohbk.json backups must not be used (found: $offenders). '
            'Use authenticated OHBK v3 containers via sanctuary_auth_core and web/pwas/shared/ohbk.js.',
      );
    });
  });
}
