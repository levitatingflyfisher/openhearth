import 'package:peckish/features/recipe_scanner/domain/scanned_recipe.dart';

/// Deterministic offline parser that turns OCR or manually transcribed text
/// from paper and handwritten family recipe cards into a [ScannedRecipe].
///
/// Pure Dart, zero network calls, zero third-party dependencies.
class RecipeCardParser {
  const RecipeCardParser();

  /// Unicode vulgar fraction code points mapped to ASCII fractions.
  /// Stored as integer code points so no unbundled glyphs appear as string
  /// literals in `lib/`.
  static const Map<int, String> _unicodeFractionCodePoints = {
    0x00BC: '1/4',
    0x00BD: '1/2',
    0x00BE: '3/4',
    0x2150: '1/7',
    0x2151: '1/9',
    0x2152: '1/10',
    0x2153: '1/3',
    0x2154: '2/3',
    0x2155: '1/5',
    0x2156: '2/5',
    0x2157: '3/5',
    0x2158: '4/5',
    0x2159: '1/6',
    0x215A: '5/6',
    0x215B: '1/8',
    0x215C: '3/8',
    0x215D: '5/8',
    0x215E: '7/8',
  };

  static const Map<String, String> _unitAliases = {
    'c': 'cup',
    'cup': 'cup',
    'cups': 'cup',
    'tbsp': 'tbsp',
    'tbs': 'tbsp',
    'tb': 'tbsp',
    'tablespoon': 'tbsp',
    'tablespoons': 'tbsp',
    'tsp': 'tsp',
    'ts': 'tsp',
    'teaspoon': 'tsp',
    'teaspoons': 'tsp',
    'oz': 'oz',
    'ounce': 'oz',
    'ounces': 'oz',
    'lb': 'lb',
    'lbs': 'lb',
    'pound': 'lb',
    'pounds': 'lb',
    'g': 'g',
    'gm': 'g',
    'gms': 'g',
    'gram': 'g',
    'grams': 'g',
    'kg': 'kg',
    'kgs': 'kg',
    'kilogram': 'kg',
    'kilograms': 'kg',
    'ml': 'ml',
    'milliliter': 'ml',
    'milliliters': 'ml',
    'millilitre': 'ml',
    'millilitres': 'ml',
    'l': 'l',
    'liter': 'l',
    'liters': 'l',
    'litre': 'l',
    'litres': 'l',
    'pinch': 'pinch',
    'pinches': 'pinch',
    'dash': 'dash',
    'dashes': 'dash',
    'clove': 'clove',
    'cloves': 'clove',
    'can': 'can',
    'cans': 'can',
    'stick': 'stick',
    'sticks': 'stick',
    'bunch': 'bunch',
    'bunches': 'bunch',
    'slice': 'slice',
    'slices': 'slice',
    'pkg': 'pkg',
    'pkgs': 'pkg',
    'pack': 'pkg',
    'packs': 'pkg',
    'package': 'pkg',
    'packages': 'pkg',
    'qt': 'qt',
    'qts': 'qt',
    'quart': 'qt',
    'quarts': 'qt',
    'pt': 'pt',
    'pts': 'pt',
    'pint': 'pt',
    'pints': 'pt',
    'gal': 'gal',
    'gallon': 'gal',
    'gallons': 'gal',
    'stalk': 'stalk',
    'stalks': 'stalk',
    'sprig': 'sprig',
    'sprigs': 'sprig',
    'head': 'head',
    'heads': 'head',
    'bag': 'bag',
    'bags': 'bag',
    'jar': 'jar',
    'jars': 'jar',
    'box': 'box',
    'boxes': 'box',
    'bottle': 'bottle',
    'bottles': 'bottle',
    'handful': 'handful',
    'handfuls': 'handful',
    'sheet': 'sheet',
    'sheets': 'sheet',
  };

  static const Set<String> _trailingPrepWords = {
    'diced',
    'chopped',
    'minced',
    'sliced',
    'grated',
    'shredded',
    'melted',
    'softened',
    'sifted',
    'divided',
    'beaten',
    'whisked',
    'peeled',
    'cored',
    'seeded',
    'crushed',
    'halved',
    'quartered',
    'cubed',
    'julienned',
    'toasted',
    'roasted',
    'cooked',
    'drained',
    'rinsed',
    'thawed',
    'chilled',
    'warmed',
    'packed',
    'trimmed',
    'pitted',
    'zested',
    'juiced',
    'crumbled',
  };

  static const Set<String> _imperativeVerbs = {
    'preheat',
    'heat',
    'mix',
    'combine',
    'stir',
    'whisk',
    'beat',
    'cream',
    'fold',
    'pour',
    'bake',
    'cook',
    'simmer',
    'boil',
    'roast',
    'saute',
    'grill',
    'broil',
    'fry',
    'place',
    'put',
    'spread',
    'roll',
    'let',
    'allow',
    'serve',
    'melt',
    'brown',
    'chop',
    'slice',
    'dice',
    'season',
    'cover',
    'chill',
    'refrigerate',
    'freeze',
    'drain',
    'toss',
    'arrange',
    'transfer',
    'bring',
    'add',
    'blend',
    'knead',
    'brush',
    'sprinkle',
    'grease',
    'line',
    'set',
    'remove',
    'cool',
    'shape',
    'press',
    'turn',
    'reduce',
    'return',
    'top',
    'garnish',
    'spoon',
    'scoop',
    'drop',
    'pat',
    'rub',
    'coat',
    'dip',
    'dust',
  };

  static final RegExp _ingredientsHeader = RegExp(
    r'^(ingredients|what you need|you will need|shopping list)\s*:?$',
    caseSensitive: false,
  );

  static final RegExp _stepsHeader = RegExp(
    r'^(directions|instructions|method|steps|preparation|how to make|'
    r'to make|procedure)\s*:?$',
    caseSensitive: false,
  );

  static final RegExp _attributionLine = RegExp(
    r'^(?:from|by|source|recipe\s+by|courtesy\s+of|adapted\s+from|'
    r'card\s+from|note)\s*[:\-]?\s*(.+)$',
    caseSensitive: false,
  );

  static final RegExp _titlePrefix = RegExp(
    r'^(?:recipe|title)\s*:\s*',
    caseSensitive: false,
  );

  static final RegExp _numberedStep = RegExp(
    r'^(?:step\s+\d+\s*[.):\-]?|\d+\s*[.):])\s+(.+)$',
    caseSensitive: false,
  );

  static final RegExp _subSectionForThe = RegExp(
    r'^for\s+the\s+[a-z][a-z\s&/]{1,36}:?$',
    caseSensitive: false,
  );

  /// Parses raw recipe card text into a structured [ScannedRecipe].
  ScannedRecipe parse(String rawText) {
    final normalized = _normalizeText(rawText);
    final rawLines = normalized.split('\n');
    final lines = <String>[
      for (final l in rawLines) l.trim(),
    ];

    String? title;
    String? attribution;
    int? prepMinutes;
    int? cookMinutes;
    int? totalMinutes;
    double? servings;
    OvenTemp? ovenTemp;

    final ingredients = <ParsedIngredient>[];
    final steps = <String>[];

    var section = _CardSection.header;
    String? currentSubSection;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.isEmpty) continue;

      if (_ingredientsHeader.hasMatch(line)) {
        section = _CardSection.ingredients;
        currentSubSection = null;
        continue;
      }

      if (_stepsHeader.hasMatch(line)) {
        section = _CardSection.steps;
        currentSubSection = null;
        continue;
      }

      // Check for metadata lines before steps (never swallow a numbered step
      // such as "1. Preheat oven to 375 F.").
      if (section != _CardSection.steps && !_numberedStep.hasMatch(line)) {
        final meta = _extractMetadata(line);
        if (meta.matched) {
          prepMinutes ??= meta.prepMinutes;
          cookMinutes ??= meta.cookMinutes;
          totalMinutes ??= meta.totalMinutes;
          servings ??= meta.servings;
          ovenTemp ??= meta.ovenTemp;
          if (meta.isPureMetadata) continue;
        }
      }

      if (section == _CardSection.header) {
        // Explicit attribution line (for example "From: Grandma Clara").
        final attrMatch = _attributionLine.firstMatch(line);
        if (attrMatch != null) {
          final candidate = attrMatch.group(1)!.trim();
          if (candidate.isNotEmpty) {
            attribution ??= candidate;
            continue;
          }
        }

        if (title == null) {
          if (_looksLikeSubSection(line)) {
            title = 'Untitled Recipe Card';
            section = _CardSection.ingredients;
            currentSubSection = _cleanSubSection(line);
            continue;
          }
          if (_looksLikeIngredientLine(line) && i > 0) {
            title = 'Untitled Recipe Card';
            section = _CardSection.ingredients;
            ingredients.add(parseIngredientLine(line));
            continue;
          }
          title = line.replaceFirst(_titlePrefix, '').trim();
          continue;
        }

        // After title, check if this starts a sub-section, ingredient, or step.
        if (_looksLikeSubSection(line)) {
          section = _CardSection.ingredients;
          currentSubSection = _cleanSubSection(line);
          continue;
        }
        if (_numberedStep.hasMatch(line) || _looksLikeStepSentence(line)) {
          section = _CardSection.steps;
          _appendStep(steps, line, currentSubSection);
          continue;
        }
        if (_looksLikeIngredientLine(line)) {
          section = _CardSection.ingredients;
          ingredients.add(parseIngredientLine(line));
          continue;
        }

        // A short second line right after title with no digits is typically an
        // attribution note such as "Grandma Ruth" or "Aunt Mary".
        if (attribution == null &&
            line.length <= 60 &&
            !RegExp(r'\d').hasMatch(line)) {
          attribution = line;
          continue;
        }

        // Otherwise treat as ingredient.
        section = _CardSection.ingredients;
        ingredients.add(parseIngredientLine(line));
        continue;
      }

      if (section == _CardSection.ingredients) {
        if (_looksLikeSubSection(line)) {
          currentSubSection = _cleanSubSection(line);
          continue;
        }

        // Heuristic transition to steps when no explicit Directions header
        // was written on the card.
        if (_numberedStep.hasMatch(line) || _looksLikeStepSentence(line)) {
          section = _CardSection.steps;
          currentSubSection = null;
          _appendStep(steps, line, null);
          continue;
        }

        // Check inline attribution/notes at the foot of an ingredient-only card.
        final attrMatch = _attributionLine.firstMatch(line);
        if (attrMatch != null && ingredients.isNotEmpty) {
          attribution ??= attrMatch.group(1)!.trim();
          continue;
        }

        ingredients.add(
          parseIngredientLine(line, section: currentSubSection),
        );
        continue;
      }

      if (section == _CardSection.steps) {
        final attrMatch = _attributionLine.firstMatch(line);
        if (attrMatch != null &&
            line.toLowerCase().startsWith('from') &&
            attribution == null) {
          attribution = attrMatch.group(1)!.trim();
          continue;
        }
        if (_looksLikeSubSection(line)) {
          currentSubSection = _cleanSubSection(line);
          continue;
        }
        _appendStep(steps, line, currentSubSection);
        currentSubSection = null;
      }
    }

    // Fallback: scan instructions for oven temperature if not stated in header.
    if (ovenTemp == null) {
      for (final step in steps) {
        final found = _extractOvenTemp(step);
        if (found != null) {
          ovenTemp = found;
          break;
        }
      }
    }

    return ScannedRecipe(
      title: (title == null || title.isEmpty) ? 'Untitled Recipe Card' : title,
      attribution: attribution,
      prepMinutes: prepMinutes,
      cookMinutes: cookMinutes,
      totalMinutes: totalMinutes,
      servings: servings,
      ovenTemp: ovenTemp,
      ingredients: ingredients,
      steps: steps,
      rawText: rawText,
    );
  }

  /// Parses a single ingredient line into quantity, unit, core name, and
  /// preparation note.
  ParsedIngredient parseIngredientLine(String rawLine, {String? section}) {
    final normalized = _normalizeText(rawLine).trim();
    var work = _stripBullet(normalized).trim();
    if (work.isEmpty) {
      return ParsedIngredient(
        rawLine: rawLine,
        name: '',
        section: section,
      );
    }

    // 1. Leading quantity or range.
    double? quantity;
    double? quantityMax;

    final qtyParsed = _consumeLeadingQuantity(work);
    if (qtyParsed != null) {
      quantity = qtyParsed.low;
      quantityMax = qtyParsed.high;
      work = qtyParsed.rest.trimLeft();
    }

    // Handle parenthetical package size right after quantity, e.g.
    // "1 (14 oz) can diced tomatoes" -> preserve "(14 oz)" on the item name
    // while extracting unit "can".
    String? sizeNote;
    final leadingParen = RegExp(r'^\(([^)]+)\)\s*').firstMatch(work);
    if (leadingParen != null && quantity != null) {
      sizeNote = leadingParen.group(1)!.trim();
      work = work.substring(leadingParen.end).trimLeft();
    }

    // 2. Unit token (only when a quantity was found, or leading "pinch of").
    String? unit;
    if (quantity != null || _startsWithUnitlessMeasure(work)) {
      final unitParsed = _consumeLeadingUnit(work);
      if (unitParsed != null) {
        unit = unitParsed.unit;
        work = unitParsed.rest.trimLeft();
        quantity ??= 1.0;
      }
    }

    // Strip leading "of " after a unit (e.g. "2 cups of flour").
    if (unit != null) {
      work = work.replaceFirst(RegExp(r'^of\s+', caseSensitive: false), '');
    }

    // 3. Extract preparation note from trailing comma or parenthetical.
    String? prepNote;
    final commaIdx = work.indexOf(',');
    if (commaIdx > 0) {
      final before = work.substring(0, commaIdx).trim();
      final after = work.substring(commaIdx + 1).trim();
      if (before.isNotEmpty && after.isNotEmpty) {
        work = before;
        prepNote = after;
      }
    }

    if (prepNote == null) {
      final trailingParen = RegExp(r'\(([^)]+)\)\s*$').firstMatch(work);
      if (trailingParen != null) {
        final inside = trailingParen.group(1)!.trim();
        // Keep numeric size notes like "(14 oz)" with the name; treat
        // non-numeric notes like "(melted)" or "(room temperature)" as prep.
        if (inside.isNotEmpty && !RegExp(r'\d').hasMatch(inside)) {
          prepNote = inside;
          work = work.substring(0, trailingParen.start).trimRight();
        }
      }
    }

    if (prepNote == null) {
      final tokens = work.split(RegExp(r'\s+'));
      if (tokens.length >= 2) {
        final lastClean = tokens.last
            .toLowerCase()
            .replaceAll(RegExp(r'[^a-z]'), '');
        if (_trailingPrepWords.contains(lastClean)) {
          prepNote = tokens.last;
          work = tokens.sublist(0, tokens.length - 1).join(' ').trim();
        }
      }
    }

    if (sizeNote != null && sizeNote.isNotEmpty) {
      work = work.isEmpty ? '($sizeNote)' : '$work ($sizeNote)';
    }

    return ParsedIngredient(
      rawLine: rawLine.trim(),
      quantity: quantity,
      quantityMax: quantityMax,
      unit: unit,
      name: work.trim(),
      prepNote: prepNote,
      section: section,
    );
  }

  static String _normalizeText(String input) {
    final buf = StringBuffer();
    final runes = input.replaceAll('\r\n', '\n').replaceAll('\r', '\n').runes;
    int? prev;
    for (final r in runes) {
      final frac = _unicodeFractionCodePoints[r];
      if (frac != null) {
        if (prev != null && prev >= 0x30 && prev <= 0x39) {
          buf.write(' ');
        }
        buf.write(frac);
        prev = 0x30;
        continue;
      }
      if (r == 0x2013 || r == 0x2212) {
        buf.write('-');
        prev = 0x2D;
        continue;
      }
      if (r == 0x2044) {
        buf.write('/');
        prev = 0x2F;
        continue;
      }
      buf.writeCharCode(r);
      prev = r;
    }
    return buf.toString();
  }

  static String _stripBullet(String line) {
    var s = line.trimLeft();
    // Strip markdown/checkbox prefixes like "[ ] ", "- ", "* ", "+ ".
    s = s.replaceFirst(RegExp(r'^\[[ xX]?\]\s*'), '');
    if (s.isEmpty) return s;
    final first = s.codeUnitAt(0);
    // ASCII bullets (-, *, +) or Unicode bullets (• 0x2022, · 0x00B7,
    // ▪ 0x25AA, ◦ 0x25E6).
    const bulletCodes = {0x2D, 0x2A, 0x2B, 0x2022, 0x00B7, 0x25AA, 0x25E6};
    if (bulletCodes.contains(first)) {
      return s.substring(1).trimLeft();
    }
    return s;
  }

  static _QtyParseResult? _consumeLeadingQuantity(String input) {
    // Handle leading word quantities: "a pinch", "an egg", "half a cup",
    // "one cup", "two eggs".
    final wordMatch = RegExp(
      r'^(a|an|one|two|three|four|half(?:\s+(?:a|an))?)\b\s+',
      caseSensitive: false,
    ).firstMatch(input);
    if (wordMatch != null) {
      final w = wordMatch.group(1)!.toLowerCase();
      final val = switch (w) {
        'a' || 'an' || 'one' => 1.0,
        'two' => 2.0,
        'three' => 3.0,
        'four' => 4.0,
        _ => 0.5,
      };
      return _QtyParseResult(
        low: val,
        high: null,
        rest: input.substring(wordMatch.end),
      );
    }

    // Numeric expression: supports mixed fractions (1 3/4, 2-1/2), simple
    // fractions (1/2), decimals (1.5), integers (2), and optional ranges
    // (1-2, 1 to 2, 1/2 - 3/4).
    const singleNum = r'(?:\d+\s+\d+/\d+|\d+-\d+/\d+|\d+/\d+|\d+(?:\.\d+)?)';
    final rangePattern = RegExp(
      '^($singleNum)(?:\\s*(?:-|to)\\s*($singleNum))?(?=\\s|[a-zA-Z]|\\(|\$)',
      caseSensitive: false,
    );

    final m = rangePattern.firstMatch(input);
    if (m == null) return null;

    final low = _parseNumberToken(m.group(1)!);
    if (low == null) return null;
    final highStr = m.group(2);
    final high = highStr == null ? null : _parseNumberToken(highStr);
    return _QtyParseResult(
      low: low,
      high: high,
      rest: input.substring(m.end),
    );
  }

  static double? _parseNumberToken(String token) {
    final t = token.trim();
    // Mixed fraction: "1 3/4" or "1-3/4".
    final mixed = RegExp(r'^(\d+)[\s\-]+(\d+)/(\d+)$').firstMatch(t);
    if (mixed != null) {
      final whole = int.parse(mixed.group(1)!);
      final num_ = int.parse(mixed.group(2)!);
      final den = int.parse(mixed.group(3)!);
      if (den == 0) return null;
      return whole + (num_ / den);
    }
    // Simple fraction: "3/4".
    final frac = RegExp(r'^(\d+)/(\d+)$').firstMatch(t);
    if (frac != null) {
      final num_ = int.parse(frac.group(1)!);
      final den = int.parse(frac.group(2)!);
      if (den == 0) return null;
      return num_ / den;
    }
    return double.tryParse(t);
  }

  static bool _startsWithUnitlessMeasure(String input) {
    final lower = input.toLowerCase();
    return lower.startsWith('pinch ') ||
        lower.startsWith('dash ') ||
        lower.startsWith('handful ');
  }

  static _UnitParseResult? _consumeLeadingUnit(String input) {
    final tokenMatch = RegExp(r'^([A-Za-z]+)\.?(?=\s|$)').firstMatch(input);
    if (tokenMatch == null) return null;
    final raw = tokenMatch.group(1)!;
    // Preserve classic recipe card shorthand: uppercase "T" = tbsp,
    // lowercase "t" = tsp.
    if (raw == 'T') {
      return _UnitParseResult(
        unit: 'tbsp',
        rest: input.substring(tokenMatch.end),
      );
    }
    if (raw == 't') {
      return _UnitParseResult(
        unit: 'tsp',
        rest: input.substring(tokenMatch.end),
      );
    }
    final canonical = _unitAliases[raw.toLowerCase()];
    if (canonical == null) return null;
    return _UnitParseResult(
      unit: canonical,
      rest: input.substring(tokenMatch.end),
    );
  }

  static bool _looksLikeSubSection(String line) {
    if (_subSectionForThe.hasMatch(line)) return true;
    if (!line.endsWith(':')) return false;
    final body = line.substring(0, line.length - 1).trim();
    if (body.isEmpty || body.length > 36) return false;
    if (RegExp(r'\d').hasMatch(body)) return false;
    final words = body.split(RegExp(r'\s+'));
    return words.length <= 5;
  }

  static String _cleanSubSection(String line) =>
      line.endsWith(':') ? line.substring(0, line.length - 1).trim() : line;

  static bool _looksLikeIngredientLine(String line) {
    final stripped = _stripBullet(line);
    if (stripped.isEmpty) return false;
    // Numbered steps ("1. Preheat oven") are NOT ingredients.
    if (_numberedStep.hasMatch(stripped)) return false;
    if (RegExp(r'^\d').hasMatch(stripped)) return true;
    final lower = stripped.toLowerCase();
    if (lower.startsWith('a pinch ') ||
        lower.startsWith('pinch of ') ||
        lower.startsWith('dash of ') ||
        lower.startsWith('salt and pepper')) {
      return true;
    }
    return false;
  }

  static bool _looksLikeStepSentence(String line) {
    final stripped = _stripBullet(line).trim();
    if (stripped.isEmpty) return false;
    final firstWord =
        stripped.split(RegExp(r'\s+')).first.toLowerCase().replaceAll(
              RegExp(r'[^a-z]'),
              '',
            );
    if (_imperativeVerbs.contains(firstWord)) {
      final wordCount = stripped.split(RegExp(r'\s+')).length;
      if (wordCount >= 4) return true;
    }
    // Long sentence with period and multiple clauses is a step, not an
    // ingredient.
    if (stripped.length > 75 && stripped.contains('.')) return true;
    return false;
  }

  static void _appendStep(
    List<String> steps,
    String line,
    String? subSection,
  ) {
    var cleaned = _stripBullet(line).trim();
    final numbered = _numberedStep.firstMatch(cleaned);
    if (numbered != null) {
      cleaned = numbered.group(1)!.trim();
    }
    if (cleaned.isEmpty) return;
    if (subSection != null && subSection.isNotEmpty) {
      steps.add('$subSection: $cleaned');
    } else {
      steps.add(cleaned);
    }
  }

  static _MetadataResult _extractMetadata(String line) {
    int? prep;
    int? cook;
    int? total;
    double? servings;
    OvenTemp? temp;
    var matchedSegments = 0;

    // Split on common card separators: |, · (0x00B7), • (0x2022), ;.
    final sepPattern = RegExp(
      '[|;${String.fromCharCode(0x00B7)}${String.fromCharCode(0x2022)}]',
    );
    final segments = line
        .split(sepPattern)
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    for (final seg in segments) {
      var segMatched = false;

      final prepMatch = RegExp(
        r'^(?:prep(?:\s*time)?|preparation)\s*[:\-]?\s*(.+)$',
        caseSensitive: false,
      ).firstMatch(seg);
      if (prepMatch != null) {
        final mins = _parseDurationMinutes(prepMatch.group(1)!);
        if (mins != null) {
          prep ??= mins;
          segMatched = true;
        }
      }

      final cookMatch = RegExp(
        r'^(?:cook(?:\s*time)?|bake(?:\s*time)?|baking(?:\s*time)?)\s*[:\-]?\s*(.+)$',
        caseSensitive: false,
      ).firstMatch(seg);
      if (cookMatch != null) {
        final mins = _parseDurationMinutes(cookMatch.group(1)!);
        if (mins != null) {
          cook ??= mins;
          segMatched = true;
        }
      }

      final totalMatch = RegExp(
        r'^(?:total(?:\s*time)?|ready\s+in)\s*[:\-]?\s*(.+)$',
        caseSensitive: false,
      ).firstMatch(seg);
      if (totalMatch != null) {
        final mins = _parseDurationMinutes(totalMatch.group(1)!);
        if (mins != null) {
          total ??= mins;
          segMatched = true;
        }
      }

      final servMatch = RegExp(
        r'^(?:serves?|servings?|yields?|makes?)\s*[:\-]?\s*(.+)$',
        caseSensitive: false,
      ).firstMatch(seg);
      if (servMatch != null) {
        final s = _parseServings(servMatch.group(1)!);
        if (s != null) {
          servings ??= s;
          segMatched = true;
        }
      }

      final tempInSeg = _extractOvenTemp(seg);
      if (tempInSeg != null) {
        temp ??= tempInSeg;
        // Consider pure metadata if the segment is short (not a full step).
        if (seg.split(RegExp(r'\s+')).length <= 6) {
          segMatched = true;
        }
      }

      if (segMatched) matchedSegments++;
    }

    return _MetadataResult(
      prepMinutes: prep,
      cookMinutes: cook,
      totalMinutes: total,
      servings: servings,
      ovenTemp: temp,
      matched: matchedSegments > 0 || temp != null,
      isPureMetadata:
          segments.isNotEmpty && matchedSegments == segments.length,
    );
  }

  static int? _parseDurationMinutes(String text) {
    var total = 0;
    var found = false;

    final hrMatch = RegExp(
      r'(\d+(?:\.\d+)?)\s*(?:hours?|hrs?|h)\b',
      caseSensitive: false,
    ).firstMatch(text);
    if (hrMatch != null) {
      total += (double.parse(hrMatch.group(1)!) * 60).round();
      found = true;
    }

    final minMatch = RegExp(
      r'(\d+)\s*(?:minutes?|mins?|m)\b',
      caseSensitive: false,
    ).firstMatch(text);
    if (minMatch != null) {
      total += int.parse(minMatch.group(1)!);
      found = true;
    }

    if (!found) {
      final bare = RegExp(r'^(\d+)$').firstMatch(text.trim());
      if (bare != null) {
        total = int.parse(bare.group(1)!);
        found = true;
      }
    }

    return found && total > 0 ? total : null;
  }

  static double? _parseServings(String text) {
    final lower = text.toLowerCase();
    final dozen = RegExp(r'(\d+(?:\.\d+)?)\s*dozen').firstMatch(lower);
    if (dozen != null) {
      return double.parse(dozen.group(1)!) * 12;
    }
    if (lower.contains('a dozen') || lower.trim() == 'dozen') {
      return 12;
    }
    final numMatch = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(text);
    if (numMatch == null) return null;
    return double.tryParse(numMatch.group(1)!);
  }

  static OvenTemp? _extractOvenTemp(String text) {
    final deg = String.fromCharCode(0x00B0);
    // Explicit F/C with optional degree symbol or "degrees".
    final explicit = RegExp(
      '(?:oven|bake(?:\\s+at)?|temp(?:erature)?|preheat(?:\\s+oven)?(?:\\s+to)?)?'
      '\\s*(\\d{3})\\s*(?:$deg|deg(?:rees?)?)?\\s*([FCfc])\\b',
    ).firstMatch(text);
    if (explicit != null) {
      final val = int.parse(explicit.group(1)!);
      final u = explicit.group(2)!.toUpperCase();
      if (u == 'F' && val >= 150 && val <= 550) {
        return OvenTemp(value: val, unit: OvenTempUnit.fahrenheit);
      }
      if (u == 'C' && val >= 70 && val <= 300) {
        return OvenTemp(value: val, unit: OvenTempUnit.celsius);
      }
    }

    // Bare temperature with oven context: "Bake at 350", "Oven 375 degrees".
    final implicit = RegExp(
      '(?:oven|preheat(?:\\s+oven)?(?:\\s+to)?|bake\\s+at)\\s*'
      '[:\\-]?\\s*(\\d{3})(?:\\s*(?:$deg|deg(?:rees?)?))?\\b',
      caseSensitive: false,
    ).firstMatch(text);
    if (implicit != null) {
      final val = int.parse(implicit.group(1)!);
      if (val >= 250 && val <= 550) {
        return OvenTemp(value: val, unit: OvenTempUnit.fahrenheit);
      }
      if (val >= 100 && val < 250) {
        return OvenTemp(value: val, unit: OvenTempUnit.celsius);
      }
    }

    return null;
  }
}

enum _CardSection { header, ingredients, steps }

class _QtyParseResult {
  const _QtyParseResult({
    required this.low,
    required this.high,
    required this.rest,
  });

  final double low;
  final double? high;
  final String rest;
}

class _UnitParseResult {
  const _UnitParseResult({required this.unit, required this.rest});

  final String unit;
  final String rest;
}

class _MetadataResult {
  const _MetadataResult({
    required this.prepMinutes,
    required this.cookMinutes,
    required this.totalMinutes,
    required this.servings,
    required this.ovenTemp,
    required this.matched,
    required this.isPureMetadata,
  });

  final int? prepMinutes;
  final int? cookMinutes;
  final int? totalMinutes;
  final double? servings;
  final OvenTemp? ovenTemp;
  final bool matched;
  final bool isPureMetadata;
}
