import 'package:uuid/uuid.dart';

import 'package:peckish/features/recipes/domain/recipe.dart';
import 'package:peckish/shared/extensions/qty_format.dart';

/// Temperature scale used on a paper or handwritten recipe card.
enum OvenTempUnit { fahrenheit, celsius }

/// Parsed oven temperature extracted from a recipe card.
class OvenTemp {
  const OvenTemp({required this.value, required this.unit});

  final int value;
  final OvenTempUnit unit;

  int get asFahrenheit =>
      unit == OvenTempUnit.fahrenheit ? value : ((value * 9 / 5) + 32).round();

  int get asCelsius =>
      unit == OvenTempUnit.celsius ? value : ((value - 32) * 5 / 9).round();

  String format() => unit == OvenTempUnit.fahrenheit ? '$value F' : '$value C';

  @override
  bool operator ==(Object other) =>
      other is OvenTemp && other.value == value && other.unit == unit;

  @override
  int get hashCode => Object.hash(value, unit);

  @override
  String toString() => format();
}

/// Formats a numeric kitchen quantity cleanly using friendly fractions when
/// close to common cooking fractions (1/8, 1/4, 1/3, 3/8, 1/2, 5/8, 2/3,
/// 3/4, 7/8) and falling back to [formatQty] otherwise.
String formatKitchenQuantity(double value) {
  if (value <= 0) return formatQty(value);
  final whole = value.floor();
  final frac = value - whole;

  const fractions = <(double, String)>[
    (0.0, ''),
    (0.125, '1/8'),
    (0.25, '1/4'),
    (1 / 3, '1/3'),
    (0.375, '3/8'),
    (0.5, '1/2'),
    (0.625, '5/8'),
    (2 / 3, '2/3'),
    (0.75, '3/4'),
    (0.875, '7/8'),
    (1.0, '1'),
  ];

  const tolerance = 0.025;
  for (final (target, label) in fractions) {
    if ((frac - target).abs() <= tolerance) {
      if (label == '1') return (whole + 1).toString();
      if (label.isEmpty) return whole.toString();
      return whole == 0 ? label : '$whole $label';
    }
  }
  return formatQty(value);
}

/// One structured ingredient parsed from a recipe card line.
class ParsedIngredient {
  const ParsedIngredient({
    required this.rawLine,
    required this.name,
    this.quantity,
    this.quantityMax,
    this.unit,
    this.prepNote,
    this.section,
  });

  final String rawLine;
  final double? quantity;

  /// Upper bound when the card specifies a range such as "1-2 cloves".
  final double? quantityMax;

  /// Normalized singular unit (for example `cup`, `tbsp`, `tsp`, `oz`, `lb`,
  /// `g`, `ml`, `pinch`, `clove`), or null for countable items like "2 eggs".
  final String? unit;

  /// Core ingredient name without quantity, unit, or preparation note.
  final String name;

  /// Optional preparation instruction such as `diced`, `melted`, or `sifted`.
  final String? prepNote;

  /// Optional multi-section heading such as `For the dough` or `Frosting`.
  final String? section;

  static const Set<String> _stapleExact = {
    'salt',
    'kosher salt',
    'sea salt',
    'table salt',
    'fine salt',
    'flaky salt',
    'water',
    'warm water',
    'cold water',
    'hot water',
    'boiling water',
    'ice water',
    'ice',
    'pepper',
    'black pepper',
    'ground black pepper',
    'freshly ground black pepper',
    'salt and pepper',
    'salt and black pepper',
  };

  /// True for universal tap/shaker staples (salt, water, black pepper) that
  /// most households already have on hand, so the grocery checklist leaves
  /// them unchecked by default while still letting the user tick them on.
  bool get isPantryStaple {
    final norm = name.toLowerCase().trim().replaceAll(RegExp(r'\s+'), ' ');
    return _stapleExact.contains(norm);
  }

  /// Returns a copy scaled by [factor] (for example 0.5, 1.0, 2.0, 3.0).
  ParsedIngredient scaled(double factor) {
    if (factor == 1.0 || quantity == null) return this;
    return ParsedIngredient(
      rawLine: rawLine,
      name: name,
      quantity: quantity! * factor,
      quantityMax: quantityMax == null ? null : quantityMax! * factor,
      unit: unit,
      prepNote: prepNote,
      section: section,
    );
  }

  /// Formats the ingredient line for display or recipe box storage.
  String format({double scale = 1.0, bool includePrepNote = true}) {
    final item = scale == 1.0 ? this : scaled(scale);
    final parts = <String>[];

    if (item.quantity != null) {
      final low = formatKitchenQuantity(item.quantity!);
      if (item.quantityMax != null) {
        final high = formatKitchenQuantity(item.quantityMax!);
        parts.add('$low-$high');
      } else {
        parts.add(low);
      }
    }

    if (item.unit != null && item.unit!.isNotEmpty) {
      final effectiveQty = item.quantityMax ?? item.quantity ?? 1.0;
      parts.add(_pluralizeUnit(item.unit!, effectiveQty));
    }

    if (item.name.isNotEmpty) {
      parts.add(item.name);
    }

    final base = parts.join(' ').trim();
    if (includePrepNote &&
        item.prepNote != null &&
        item.prepNote!.trim().isNotEmpty) {
      return base.isEmpty ? item.prepNote!.trim() : '$base, ${item.prepNote}';
    }
    return base.isEmpty ? rawLine.trim() : base;
  }

  /// Formats a clean grocery list line (scaled quantity + unit + item name,
  /// without prep verbs like "diced" or "softened").
  String groceryLine({double scale = 1.0}) =>
      format(scale: scale, includePrepNote: false);

  ParsedIngredient copyWith({
    String? rawLine,
    double? quantity,
    bool clearQuantity = false,
    double? quantityMax,
    bool clearQuantityMax = false,
    String? unit,
    bool clearUnit = false,
    String? name,
    String? prepNote,
    bool clearPrepNote = false,
    String? section,
    bool clearSection = false,
  }) =>
      ParsedIngredient(
        rawLine: rawLine ?? this.rawLine,
        quantity: clearQuantity ? null : (quantity ?? this.quantity),
        quantityMax: clearQuantityMax ? null : (quantityMax ?? this.quantityMax),
        unit: clearUnit ? null : (unit ?? this.unit),
        name: name ?? this.name,
        prepNote: clearPrepNote ? null : (prepNote ?? this.prepNote),
        section: clearSection ? null : (section ?? this.section),
      );

  static String _pluralizeUnit(String unit, double qty) {
    if (qty <= 1.0 + 1e-6) return unit;
    return switch (unit) {
      'cup' => 'cups',
      'pinch' => 'pinches',
      'dash' => 'dashes',
      'clove' => 'cloves',
      'can' => 'cans',
      'stick' => 'sticks',
      'bunch' => 'bunches',
      'slice' => 'slices',
      'stalk' => 'stalks',
      'sprig' => 'sprigs',
      'head' => 'heads',
      'bag' => 'bags',
      'jar' => 'jars',
      'box' => 'boxes',
      'bottle' => 'bottles',
      'handful' => 'handfuls',
      'sheet' => 'sheets',
      _ => unit,
    };
  }

  @override
  bool operator ==(Object other) =>
      other is ParsedIngredient &&
      other.rawLine == rawLine &&
      other.quantity == quantity &&
      other.quantityMax == quantityMax &&
      other.unit == unit &&
      other.name == name &&
      other.prepNote == prepNote &&
      other.section == section;

  @override
  int get hashCode => Object.hash(
      rawLine, quantity, quantityMax, unit, name, prepNote, section);
}

/// Complete structured output from parsing a paper or handwritten recipe card.
class ScannedRecipe {
  const ScannedRecipe({
    required this.title,
    this.attribution,
    this.prepMinutes,
    this.cookMinutes,
    this.totalMinutes,
    this.servings,
    this.ovenTemp,
    this.ingredients = const [],
    this.steps = const [],
    this.rawText = '',
  });

  final String title;
  final String? attribution;
  final int? prepMinutes;
  final int? cookMinutes;
  final int? totalMinutes;
  final double? servings;
  final OvenTemp? ovenTemp;
  final List<ParsedIngredient> ingredients;
  final List<String> steps;
  final String rawText;

  /// Scales servings and every parsed ingredient quantity by [factor].
  ScannedRecipe scaled(double factor) {
    if (factor == 1.0) return this;
    return ScannedRecipe(
      title: title,
      attribution: attribution,
      prepMinutes: prepMinutes,
      cookMinutes: cookMinutes,
      totalMinutes: totalMinutes,
      servings: servings == null ? null : servings! * factor,
      ovenTemp: ovenTemp,
      ingredients: [for (final i in ingredients) i.scaled(factor)],
      steps: steps,
      rawText: rawText,
    );
  }

  /// Human-readable metadata summary line (prep/cook time and oven temp),
  /// or null when none of those fields are present.
  String? get metadataSummary {
    final bits = <String>[
      if (prepMinutes != null) 'Prep: ${_formatMinutes(prepMinutes!)}',
      if (cookMinutes != null) 'Cook: ${_formatMinutes(cookMinutes!)}',
      if (prepMinutes == null && cookMinutes == null && totalMinutes != null)
        'Total: ${_formatMinutes(totalMinutes!)}',
      if (ovenTemp != null) 'Oven: ${ovenTemp!.format()}',
    ];
    return bits.isEmpty ? null : bits.join(' · ');
  }

  /// Converts this scanned recipe into a persisted Peckish [Recipe] ready for
  /// `RecipeRepository.create` (which survives restarts, syncs over LAN, and
  /// serializes into `.ohbk` backups).
  Recipe toRecipe({
    double scale = 1.0,
    String? id,
    DateTime? createdAt,
  }) {
    final target = scale == 1.0 ? this : scaled(scale);
    final uuid = const Uuid();
    final header = target.metadataSummary;
    final instructionBlocks = <String>[
      ?header,
      for (final (idx, step) in target.steps.indexed) '${idx + 1}. $step',
    ];
    final source = target.attribution != null &&
            target.attribution!.trim().isNotEmpty
        ? 'Recipe Card: ${target.attribution!.trim()}'
        : 'Recipe Card';

    return Recipe(
      id: id ?? uuid.v4(),
      title: target.title.trim().isEmpty
          ? 'Untitled Recipe Card'
          : target.title.trim(),
      servings: target.servings,
      sourceUrl: source,
      instructions: instructionBlocks.join('\n\n'),
      createdAt: createdAt ?? DateTime.now(),
      ingredients: [
        for (final ing in target.ingredients)
          RecipeIngredient(
            id: uuid.v4(),
            text: ing.section != null && ing.section!.isNotEmpty
                ? '[${ing.section}] ${ing.format()}'
                : ing.format(),
          ),
      ],
    );
  }

  ScannedRecipe copyWith({
    String? title,
    String? attribution,
    bool clearAttribution = false,
    int? prepMinutes,
    int? cookMinutes,
    int? totalMinutes,
    double? servings,
    bool clearServings = false,
    OvenTemp? ovenTemp,
    List<ParsedIngredient>? ingredients,
    List<String>? steps,
    String? rawText,
  }) =>
      ScannedRecipe(
        title: title ?? this.title,
        attribution:
            clearAttribution ? null : (attribution ?? this.attribution),
        prepMinutes: prepMinutes ?? this.prepMinutes,
        cookMinutes: cookMinutes ?? this.cookMinutes,
        totalMinutes: totalMinutes ?? this.totalMinutes,
        servings: clearServings ? null : (servings ?? this.servings),
        ovenTemp: ovenTemp ?? this.ovenTemp,
        ingredients: ingredients ?? this.ingredients,
        steps: steps ?? this.steps,
        rawText: rawText ?? this.rawText,
      );

  static String _formatMinutes(int minutes) {
    if (minutes < 60) return '$minutes min';
    final h = minutes ~/ 60;
    final m = minutes % 60;
    if (m == 0) return '$h hr';
    return '$h hr $m min';
  }
}
