import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';

import '../dart_ast.dart';
import '../findings.dart';
import '../package_resolution.dart';

/// C2: the app's backup adoption and secret-storage hygiene, evaluated over
/// real Dart ASTs (`package:analyzer`) instead of lexical text scanning.
///
/// Sub-checks:
/// 1. `pubspec.yaml` depends on `sanctuary_backup_ui` (no hand-rolled backup).
/// 2. `pubspec.lock` (or workspace member `pubspec.yaml`) pins it at
///    `>= minimumPackageVersion`.
/// 3. An actual AST `ClassDeclaration` under `lib/` implements/extends/mixes
///    `BackupSerializer` (or `*BackupSerializer`), references
///    `BackupEnvelope` in executable AST code, and offers
///    `PreviewableBackupSerializer`.
/// 4. If [mergeSemanticsRestore], executable AST code sets BOTH named
///    arguments `confirmTitle:` and `confirmActionLabel:`.
/// 5. If [expectStartupMaintenance], executable AST code invokes
///    `runStartupMaintenance(...)`.
/// 6. No executable `SharedPreferences.setString` call writes vault/master
///    encryption keys or recovery phrases into plaintext preferences.
List<ConformanceFinding> checkBackupConformance({
  required Directory root,
  required bool mergeSemanticsRestore,
  bool expectStartupMaintenance = true,
  String minimumPackageVersion = '0.2.0',
}) {
  const check = 'C2-backup';
  final findings = <ConformanceFinding>[];

  // 1. Declared dependency on the shared package.
  final pubspec = File('${root.path}/pubspec.yaml');
  if (!pubspec.existsSync() ||
      !_dependencyPattern.hasMatch(pubspec.readAsStringSync())) {
    findings.add(const ConformanceFinding(
      check,
      'pubspec.yaml does not depend on sanctuary_backup_ui: backup must go '
      'through the shared package, not a hand-rolled envelope',
    ));
  }

  // 2. Locked version, if the app (or its Dart Pub Workspace root) has locked
  // at all. In a Pub Workspace, workspace members do not appear in root
  // pubspec.lock; read the workspace member's pubspec.yaml version instead.
  final lock = findPubspecLock(root);
  if (lock != null) {
    var locked = _lockedVersion(lock.readAsStringSync());
    final lockDirUri = lock.parent.absolute.uri.normalizePath();
    final rootDirUri = root.absolute.uri.normalizePath();
    if (locked == null && lockDirUri != rootDirUri) {
      try {
        final pkgDir = resolvePackageRoot(root, 'sanctuary_backup_ui');
        final pkgPubspec = File('${pkgDir.path}/pubspec.yaml');
        if (pkgPubspec.existsSync()) {
          final m = RegExp(r'^version:\s*([^\s#]+)', multiLine: true)
              .firstMatch(pkgPubspec.readAsStringSync());
          locked = m?.group(1);
        }
      } on StateError {
        // Fall through to missing-version finding below.
      }
    }
    final minimum = _parseVersion(minimumPackageVersion);
    if (locked == null) {
      findings.add(ConformanceFinding(
        check,
        'pubspec.lock does not record a sanctuary_backup_ui version: '
        'run pub get so the lock pins >= $minimumPackageVersion',
      ));
    } else if (_parseVersion(locked) == null ||
        _compareVersions(_parseVersion(locked)!, minimum!) < 0) {
      findings.add(ConformanceFinding(
        check,
        'pubspec.lock pins sanctuary_backup_ui at $locked, below '
        '$minimumPackageVersion: the app never relocked after the '
        'retention release',
      ));
    }
  }

  // 3. Parse every Dart file under lib/ into a real analyzer AST.
  final libSources = _dartSources(Directory('${root.path}/lib'));
  final units = <String, CompilationUnit>{
    for (final e in libSources.entries)
      e.key: parseDartUnit(e.value, path: e.key),
  };

  final serializerClasses = <ClassDeclaration>[];
  for (final unit in units.values) {
    serializerClasses.addAll(
      findClassesWithSupertype(
        unit,
        (name) => name.endsWith('BackupSerializer'),
      ),
    );
  }

  if (serializerClasses.isEmpty) {
    findings.add(const ConformanceFinding(
      check,
      'no class under lib/ implements BackupSerializer: the app has no '
      'conformant serializer',
    ));
  } else {
    if (!serializerClasses
        .any((cls) => astReferencesStaticTarget(cls, 'BackupEnvelope'))) {
      findings.add(const ConformanceFinding(
        check,
        'no serializer references BackupEnvelope: the payload must be '
        'wrapped in the shared envelope, not a hand-rolled one',
      ));
    }
    final hasPreviewable = serializerClasses.any(
      (cls) => findClassesWithSupertype(
        cls.root as CompilationUnit,
        (name) => name == 'PreviewableBackupSerializer',
      ).contains(cls),
    );
    if (!hasPreviewable) {
      findings.add(const ConformanceFinding(
        check,
        'no serializer offers PreviewableBackupSerializer: restores must '
        'be previewable before they run',
      ));
    }
  }

  // 4. Merge-restore apps must override the destructive-default dialog copy.
  if (mergeSemanticsRestore) {
    for (final argName in const ['confirmTitle', 'confirmActionLabel']) {
      if (!units.values.any((u) => astHasNamedArgument(u, argName))) {
        findings.add(ConformanceFinding(
          check,
          'merge-restore app never sets $argName: the shared package '
          "default copy ('Replace all data?' / 'Replace everything') lies "
          'about what the restore does',
        ));
      }
    }
  }

  // 5. The vault freshness/prune hook: an actual AST method invocation.
  if (expectStartupMaintenance &&
      !units.values
          .any((u) => astCallsFunctionOrMethod(u, 'runStartupMaintenance'))) {
    findings.add(const ConformanceFinding(
      check,
      'no call to runStartupMaintenance under lib/: the vault is never '
      'refreshed/pruned post-first-frame',
    ));
  }

  // 6. Never persist plaintext vault/master keys in SharedPreferences.
  for (final entry in units.entries) {
    for (final offender in findPlaintextSecretsInSharedPrefs(entry.value)) {
      findings.add(ConformanceFinding(check, '${entry.key}: $offender'));
    }
  }

  return findings;
}

final _dependencyPattern =
    RegExp(r'^\s+sanctuary_backup_ui\s*:', multiLine: true);

Map<String, String> _dartSources(Directory lib) {
  if (!lib.existsSync()) return const {};
  return {
    for (final f in lib.listSync(recursive: true).whereType<File>())
      if (f.path.endsWith('.dart')) f.path: f.readAsStringSync(),
  };
}

String? _lockedVersion(String lockYaml) {
  final lines = lockYaml.split('\n');
  final start = lines
      .indexWhere((l) => RegExp(r'^(\s*)sanctuary_backup_ui:\s*$').hasMatch(l));
  if (start == -1) return null;
  final blockIndent = lines[start].indexOf('s');
  for (var i = start + 1; i < lines.length; i++) {
    final line = lines[i];
    if (line.trim().isEmpty) continue;
    final indent = line.length - line.trimLeft().length;
    if (indent <= blockIndent) break;
    final version = RegExp(r'^version:\s*"([^"]+)"').firstMatch(line.trim());
    if (version != null) return version.group(1);
  }
  return null;
}

List<int>? _parseVersion(String version) {
  final parts = version.split(RegExp(r'[-+]')).first.split('.');
  final components = <int>[];
  for (final part in parts) {
    final n = int.tryParse(part);
    if (n == null) return null;
    components.add(n);
  }
  return components;
}

int _compareVersions(List<int> a, List<int> b) {
  final length = a.length > b.length ? a.length : b.length;
  for (var i = 0; i < length; i++) {
    final av = i < a.length ? a[i] : 0;
    final bv = i < b.length ? b[i] : 0;
    if (av != bv) return av.compareTo(bv);
  }
  return 0;
}
