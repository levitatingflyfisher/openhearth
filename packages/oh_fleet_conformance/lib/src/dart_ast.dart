import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// Parses a Dart source string into an AST [CompilationUnit] using the real
/// Dart analyzer parser instead of hand-rolled lexical stripping.
CompilationUnit parseDartUnit(String source, {String? path}) {
  final result = parseString(
    content: source,
    path: path,
    throwIfDiagnostics: false,
  );
  return result.unit;
}

/// Returns all [ClassDeclaration] nodes in [unit] whose `implements`,
/// `extends`, or `with` clause names a type matching [matcher].
List<ClassDeclaration> findClassesWithSupertype(
  CompilationUnit unit,
  bool Function(String typeName) matcher,
) {
  final matches = <ClassDeclaration>[];
  for (final decl in unit.declarations) {
    if (decl is! ClassDeclaration) continue;
    if (_classHasSupertype(decl, matcher)) {
      matches.add(decl);
    }
  }
  return matches;
}

bool _classHasSupertype(
  ClassDeclaration decl,
  bool Function(String typeName) matcher,
) {
  final ext = decl.extendsClause?.superclass;
  if (ext != null && matcher(_simpleTypeName(ext))) return true;

  final impls = decl.implementsClause?.interfaces ?? const <NamedType>[];
  for (final iface in impls) {
    if (matcher(_simpleTypeName(iface))) return true;
  }

  final mixins = decl.withClause?.mixinTypes ?? const <NamedType>[];
  for (final mixin in mixins) {
    if (matcher(_simpleTypeName(mixin))) return true;
  }
  return false;
}

String _simpleTypeName(NamedType type) => type.name2.lexeme;

/// Returns true when [node] contains an executable reference to static
/// members of [typeName] (for example `BackupEnvelope.wrap(...)` or
/// `sanctuary.BackupEnvelope.unwrap`).
bool astReferencesStaticTarget(AstNode node, String typeName) {
  final visitor = _StaticTargetVisitor(typeName);
  node.accept(visitor);
  return visitor.found;
}

/// Returns true when [unit] contains an executable method/function invocation
/// whose method name equals [methodName] (comments and string literals are
/// ignored by construction).
bool astCallsFunctionOrMethod(CompilationUnit unit, String methodName) {
  final visitor = _MethodCallVisitor(methodName);
  unit.accept(visitor);
  return visitor.found;
}

/// Returns true when [unit] contains an executable named argument labeled
/// [argumentName] (for example `confirmTitle: '...'`).
bool astHasNamedArgument(CompilationUnit unit, String argumentName) {
  final visitor = _NamedArgumentVisitor(argumentName);
  unit.accept(visitor);
  return visitor.found;
}

/// Scans [unit] for executable writes of secret key material (vault keys,
/// master keys, recovery phrases) into `SharedPreferences` (`setString`).
/// Returns descriptions of any offending call sites.
List<String> findPlaintextSecretsInSharedPrefs(CompilationUnit unit) {
  final visitor = _PlaintextPrefsSecretVisitor();
  unit.accept(visitor);
  return visitor.offenders;
}

class _StaticTargetVisitor extends RecursiveAstVisitor<void> {
  _StaticTargetVisitor(this.typeName);
  final String typeName;
  bool found = false;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (found) return;
    final target = node.target;
    if (target is SimpleIdentifier && target.name == typeName) {
      found = true;
      return;
    }
    if (target is PrefixedIdentifier && target.identifier.name == typeName) {
      found = true;
      return;
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (found) return;
    if (node.prefix.name == typeName) {
      found = true;
      return;
    }
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (found) return;
    final target = node.target;
    if (target is SimpleIdentifier && target.name == typeName) {
      found = true;
      return;
    }
    if (target is PrefixedIdentifier && target.identifier.name == typeName) {
      found = true;
      return;
    }
    super.visitPropertyAccess(node);
  }
}

class _MethodCallVisitor extends RecursiveAstVisitor<void> {
  _MethodCallVisitor(this.methodName);
  final String methodName;
  bool found = false;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (found) return;
    if (node.methodName.name == methodName) {
      found = true;
      return;
    }
    super.visitMethodInvocation(node);
  }
}

class _NamedArgumentVisitor extends RecursiveAstVisitor<void> {
  _NamedArgumentVisitor(this.argumentName);
  final String argumentName;
  bool found = false;

  @override
  void visitNamedExpression(NamedExpression node) {
    if (found) return;
    if (node.name.label.name == argumentName) {
      found = true;
      return;
    }
    super.visitNamedExpression(node);
  }
}

class _PlaintextPrefsSecretVisitor extends RecursiveAstVisitor<void> {
  final List<String> offenders = [];

  static final RegExp _secretKeyPattern = RegExp(
    r'(local_vault_key|vault_master_key|master_encryption_key|vault_dek|mnemonic_phrase|recovery_phrase|seed_phrase)',
    caseSensitive: false,
  );

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.name == 'setString' &&
        node.argumentList.arguments.isNotEmpty) {
      final firstArg = node.argumentList.arguments.first;
      final keySource = firstArg.toSource();
      if (_secretKeyPattern.hasMatch(keySource)) {
        offenders.add(
          'SharedPreferences.setString($keySource, ...) stores secret key '
          'material in plaintext preferences instead of SecureKeyStore',
        );
      }
    }
    super.visitMethodInvocation(node);
  }
}
