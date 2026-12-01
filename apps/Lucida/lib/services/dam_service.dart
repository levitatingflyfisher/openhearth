import 'package:flutter/foundation.dart';

import '../models/photo_asset.dart';

/// Saved dynamic search album backed by a Corporate DAM query expression.
@immutable
class SmartAlbum {
  const SmartAlbum({
    required this.id,
    required this.name,
    required this.queryExpression,
    this.description = '',
    this.isBuiltIn = false,
  });

  final String id;
  final String name;
  final String queryExpression;
  final String description;
  final bool isBuiltIn;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'queryExpression': queryExpression,
        'description': description,
        'isBuiltIn': isBuiltIn,
      };

  factory SmartAlbum.fromJson(Map<String, dynamic> json) {
    return SmartAlbum(
      id: json['id'] as String,
      name: json['name'] as String,
      queryExpression: json['queryExpression'] as String,
      description: (json['description'] as String?) ?? '',
      isBuiltIn: (json['isBuiltIn'] as bool?) ?? false,
    );
  }
}

/// Atomic batch edit descriptor applied across multiple selected photos.
@immutable
class DamBatchEdit {
  const DamBatchEdit({
    this.rating,
    this.cullFlag,
    this.colorLabel,
    this.clearance,
    this.isFavorite,
    this.addTags = const [],
    this.removeTags = const [],
    this.addPeople = const [],
    this.filmPreset,
  });

  final int? rating;
  final CullFlag? cullFlag;
  final ColorLabel? colorLabel;
  final PhotoClearance? clearance;
  final bool? isFavorite;
  final List<String> addTags;
  final List<String> removeTags;
  final List<String> addPeople;
  final FilmPreset? filmPreset;

  PhotoAsset apply(PhotoAsset asset) {
    final nextTags = <String>{...asset.tags};
    for (final t in addTags) {
      final clean = t.trim();
      if (clean.isNotEmpty) nextTags.add(clean);
    }
    for (final t in removeTags) {
      nextTags.remove(t.trim());
    }

    final nextPeople = <String>{...asset.people};
    for (final person in addPeople) {
      final clean = person.trim();
      if (clean.isNotEmpty) nextPeople.add(clean);
    }

    return asset.copyWith(
      rating: rating ?? asset.rating,
      cullFlag: cullFlag ?? asset.cullFlag,
      colorLabel: colorLabel ?? asset.colorLabel,
      clearance: clearance ?? asset.clearance,
      isFavorite: isFavorite ?? asset.isFavorite,
      tags: nextTags.toList()..sort(),
      people: nextPeople.toList()..sort(),
      editRecipe: filmPreset != null
          ? asset.editRecipe.copyWith(filmPreset: filmPreset)
          : asset.editRecipe,
    );
  }
}

/// Output of the 1-tap EXIF/GPS strip & Private clearance share guard.
@immutable
class SharePreparationResult {
  const SharePreparationResult({
    required this.asset,
    required this.exportedExif,
    required this.stripExifAndGps,
    required this.strippedFields,
    required this.requiresClearanceConfirmation,
    this.clearanceWarning,
    required this.appliedFilmPreset,
    required this.quickCaption,
  });

  final PhotoAsset asset;
  final PhotoExifMetadata exportedExif;
  final bool stripExifAndGps;
  final List<String> strippedFields;
  final bool requiresClearanceConfirmation;
  final String? clearanceWarning;
  final FilmPreset appliedFilmPreset;
  final String quickCaption;
}

/// Corporate Photo DAM engine: boolean smart-query evaluator, built-in smart
/// albums, hierarchical tag matching, and EXIF/Clearance share guard.
class DamService {
  const DamService._();

  static const List<SmartAlbum> builtInSmartAlbums = [
    SmartAlbum(
      id: 'smart_grandparents_top',
      name: 'Grandparents Safe (4★+)',
      queryExpression:
          'rating >= 4 AND (clearance == grandparentsOk OR clearance == printReady)',
      description: '4+ stars, ready to share with family or print',
      isBuiltIn: true,
    ),
    SmartAlbum(
      id: 'smart_print_ready',
      name: 'Print Ready Selects',
      queryExpression: 'clearance == printReady AND flag == pick',
      description: 'Picked photos cleared for printing',
      isBuiltIn: true,
    ),
    SmartAlbum(
      id: 'smart_picks',
      name: 'Curated Picks',
      queryExpression: 'flag == pick',
      description: 'Photos flagged as picks',
      isBuiltIn: true,
    ),
    SmartAlbum(
      id: 'smart_rejects',
      name: 'Rejects Review',
      queryExpression: 'flag == reject',
      description: 'Photos flagged for review or removal',
      isBuiltIn: true,
    ),
    SmartAlbum(
      id: 'smart_private',
      name: 'Private Vault Only',
      queryExpression: 'clearance == privateVault',
      description: 'Photos kept private to this device',
      isBuiltIn: true,
    ),
    SmartAlbum(
      id: 'smart_punctum',
      name: 'Punctum Day Highlights',
      queryExpression: 'punctum == true',
      description: 'Photos linked to a Punctum Temporis day',
      isBuiltIn: true,
    ),
  ];

  /// Evaluates a Corporate DAM query expression over [assets].
  ///
  /// Supports `AND`, `OR`, `NOT`, parentheses `(...)`, relational operators
  /// (`==`, `!=`, `>=`, `<=`, `>`, `<`, `:`), quoted values, hierarchical tag
  /// prefixes (`tag == "family"` matches `family/kids`), and free-text terms.
  static List<PhotoAsset> filterByQuery(
    List<PhotoAsset> assets,
    String queryExpression,
  ) {
    final openAssets = assets.where((a) => !a.isLocked && !a.isDeleted).toList();
    final trimmed = queryExpression.trim();
    if (trimmed.isEmpty) return openAssets;
    final tokens = _tokenize(trimmed);
    if (tokens.isEmpty) return openAssets;
    final parser = _DamQueryParser(tokens);
    final predicate = parser.parseOr();
    return openAssets.where(predicate).toList();
  }

  /// Checks whether a single [asset] satisfies [queryExpression].
  /// Locked or deleted assets never match open DAM queries.
  static bool matches(PhotoAsset asset, String queryExpression) {
    if (asset.isLocked || asset.isDeleted) return false;
    final trimmed = queryExpression.trim();
    if (trimmed.isEmpty) return true;
    final tokens = _tokenize(trimmed);
    if (tokens.isEmpty) return true;
    return _DamQueryParser(tokens).parseOr()(asset);
  }

  /// Extracts all unique hierarchical tag roots and full tag paths sorted.
  static List<String> collectTagTree(List<PhotoAsset> assets) {
    final set = <String>{};
    for (final a in assets) {
      for (final tag in a.tags) {
        final clean = tag.trim();
        if (clean.isEmpty) continue;
        set.add(clean);
        final parts = clean.split('/');
        for (var i = 1; i < parts.length; i++) {
          set.add(parts.take(i).join('/'));
        }
      }
    }
    return set.toList()..sort();
  }

  /// Prepares a photo for external sharing: checks `Private` clearance guard
  /// and strips GPS & camera EXIF telemetry when [stripExifAndGps] is true.
  static SharePreparationResult prepareForShare(
    PhotoAsset asset, {
    bool stripExifAndGps = true,
  }) {
    final stripped = <String>[];
    final exportedExif =
        stripExifAndGps ? asset.exif.strippedForShare() : asset.exif;

    if (stripExifAndGps) {
      if (asset.exif.hasGps) stripped.add('GPS Coordinates');
      if (asset.exif.placeLabel.isNotEmpty) stripped.add('Location Label');
      if (asset.exif.cameraMake.isNotEmpty ||
          asset.exif.cameraModel.isNotEmpty) {
        stripped.add('Camera Make & Model');
      }
      if (asset.exif.lensModel.isNotEmpty) stripped.add('Lens Telemetry');
      if (asset.exif.iso != null ||
          asset.exif.aperture != null ||
          asset.exif.shutterSpeed.isNotEmpty) {
        stripped.add('Exposure Settings');
      }
    }

    final needsConfirm = asset.clearance.requiresShareConfirmation;
    final warning = needsConfirm
        ? 'This photo is marked Private in your household vault. Confirm only if you intend to share it outside the household.'
        : null;

    return SharePreparationResult(
      asset: asset,
      exportedExif: exportedExif,
      stripExifAndGps: stripExifAndGps,
      strippedFields: List.unmodifiable(stripped),
      requiresClearanceConfirmation: needsConfirm,
      clearanceWarning: warning,
      appliedFilmPreset: asset.editRecipe.filmPreset,
      quickCaption: asset.editRecipe.quickCaption,
    );
  }

  static List<String> _tokenize(String input) {
    final tokens = <String>[];
    var i = 0;
    while (i < input.length) {
      final ch = input[i];
      if (ch.trim().isEmpty) {
        i++;
        continue;
      }
      if (ch == '(' || ch == ')') {
        tokens.add(ch);
        i++;
        continue;
      }
      if (i + 1 < input.length) {
        final two = input.substring(i, i + 2);
        if (two == '==' || two == '!=' || two == '>=' || two == '<=') {
          tokens.add(two);
          i += 2;
          continue;
        }
      }
      if (ch == '>' || ch == '<' || ch == '=' || ch == ':') {
        tokens.add(ch == '=' ? '==' : ch);
        i++;
        continue;
      }
      if (ch == '"' || ch == "'") {
        final quote = ch;
        i++;
        final start = i;
        while (i < input.length && input[i] != quote) {
          i++;
        }
        tokens.add(input.substring(start, i));
        if (i < input.length) i++;
        continue;
      }
      final start = i;
      while (i < input.length &&
          input[i].trim().isNotEmpty &&
          !'()><=!:'.contains(input[i])) {
        i++;
      }
      tokens.add(input.substring(start, i));
    }
    return tokens;
  }
}

typedef _AssetPredicate = bool Function(PhotoAsset asset);

class _DamQueryParser {
  _DamQueryParser(this.tokens);

  final List<String> tokens;
  int pos = 0;

  bool get _atEnd => pos >= tokens.length;
  String get _peek => tokens[pos];

  _AssetPredicate parseOr() {
    var left = parseAnd();
    while (!_atEnd && _peek.toUpperCase() == 'OR') {
      pos++;
      final right = parseAnd();
      final prev = left;
      left = (a) => prev(a) || right(a);
    }
    return left;
  }

  _AssetPredicate parseAnd() {
    var left = parseNot();
    while (!_atEnd &&
        _peek != ')' &&
        _peek.toUpperCase() != 'OR') {
      if (_peek.toUpperCase() == 'AND') {
        pos++;
      }
      if (_atEnd || _peek == ')') break;
      final right = parseNot();
      final prev = left;
      left = (a) => prev(a) && right(a);
    }
    return left;
  }

  _AssetPredicate parseNot() {
    if (!_atEnd && (_peek.toUpperCase() == 'NOT' || _peek == '!')) {
      pos++;
      final inner = parseNot();
      return (a) => !inner(a);
    }
    return parsePrimary();
  }

  _AssetPredicate parsePrimary() {
    if (_atEnd) return (_) => true;
    if (_peek == '(') {
      pos++;
      final expr = parseOr();
      if (!_atEnd && _peek == ')') pos++;
      return expr;
    }

    final fieldOrWord = tokens[pos++];
    if (!_atEnd && _isOperator(_peek)) {
      final op = tokens[pos++];
      final value = _atEnd ? '' : tokens[pos++];
      return _buildFieldPredicate(fieldOrWord.toLowerCase(), op, value);
    }

    // Free-text fallback term across common DAM metadata fields.
    final needle = fieldOrWord.toLowerCase();
    return (a) {
      final hay = [
        a.title,
        a.caption,
        a.fileName,
        a.folderName,
        a.exif.placeLabel,
        a.exif.cameraSummary,
        a.ocrText,
        ...a.people,
        ...a.tags,
      ].join(' ').toLowerCase();
      return hay.contains(needle);
    };
  }

  static bool _isOperator(String tok) =>
      tok == '==' ||
      tok == '!=' ||
      tok == '>=' ||
      tok == '<=' ||
      tok == '>' ||
      tok == '<' ||
      tok == ':';

  static _AssetPredicate _buildFieldPredicate(
    String field,
    String op,
    String rawValue,
  ) {
    final val = rawValue.trim().toLowerCase();

    bool compareNum(num lhs, num? rhs) {
      if (rhs == null) return false;
      switch (op) {
        case '==':
        case ':':
          return lhs == rhs;
        case '!=':
          return lhs != rhs;
        case '>=':
          return lhs >= rhs;
        case '<=':
          return lhs <= rhs;
        case '>':
          return lhs > rhs;
        case '<':
          return lhs < rhs;
      }
      return false;
    }

    bool compareStr(String lhs) {
      final lower = lhs.toLowerCase();
      if (op == '!=') return lower != val && !lower.contains(val);
      if (op == ':') return lower.contains(val);
      return lower == val || lower.contains(val);
    }

    switch (field) {
      case 'rating':
      case 'stars':
        final target = int.tryParse(val);
        return (a) => compareNum(a.rating, target);
      case 'year':
        final target = int.tryParse(val);
        return (a) => compareNum(a.capturedAt.year, target);
      case 'iso':
        final target = int.tryParse(val);
        return (a) => a.exif.iso != null && compareNum(a.exif.iso!, target);
      case 'clearance':
      case 'rights':
        return (a) {
          final normName = a.clearance.name.toLowerCase();
          final normLabel = a.clearance.label.toLowerCase();
          final eq = normName == val || normLabel == val;
          return op == '!=' ? !eq : eq;
        };
      case 'flag':
      case 'cull':
        return (a) {
          final eq = a.cullFlag.name.toLowerCase() == val ||
              a.cullFlag.label.toLowerCase() == val;
          return op == '!=' ? !eq : eq;
        };
      case 'color':
      case 'label':
        return (a) {
          final eq = a.colorLabel.name.toLowerCase() == val ||
              a.colorLabel.label.toLowerCase() == val;
          return op == '!=' ? !eq : eq;
        };
      case 'person':
      case 'people':
        return (a) {
          final hit = a.people.any((p) => p.toLowerCase().contains(val));
          return op == '!=' ? !hit : hit;
        };
      case 'tag':
      case 'tags':
        // Supports exact match OR hierarchical prefix match (e.g. `family` -> `family/kids`).
        return (a) {
          final hit = a.tags.any((t) {
            final lt = t.toLowerCase();
            return lt == val || lt.startsWith('$val/');
          });
          return op == '!=' ? !hit : hit;
        };
      case 'place':
      case 'location':
        return (a) => compareStr(a.exif.placeLabel);
      case 'camera':
        return (a) => compareStr(a.exif.cameraSummary);
      case 'folder':
        return (a) => compareStr(a.folderName);
      case 'day':
      case 'daykey':
        return (a) {
          final eq = a.dayKey.toLowerCase() == val;
          return op == '!=' ? !eq : eq;
        };
      case 'favorite':
      case 'fav':
        final want = val == 'true' || val == '1' || val == 'yes';
        return (a) => op == '!=' ? a.isFavorite != want : a.isFavorite == want;
      case 'punctum':
        final want = val == 'true' || val == '1' || val == 'yes';
        return (a) =>
            op == '!=' ? a.punctumHighlight != want : a.punctumHighlight == want;
      case 'edited':
        final want = val == 'true' || val == '1' || val == 'yes';
        return (a) => op == '!=' ? a.isEdited != want : a.isEdited == want;
      case 'archived':
        final want = val == 'true' || val == '1' || val == 'yes';
        return (a) => op == '!=' ? a.isArchived != want : a.isArchived == want;
      default:
        return (a) => compareStr('${a.title} ${a.caption} ${a.ocrText}');
    }
  }
}
