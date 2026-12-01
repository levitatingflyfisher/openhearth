import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:peckish/features/recipe_scanner/data/recipe_card_ocr.dart';
import 'package:peckish/features/recipe_scanner/data/recipe_card_parser.dart';
import 'package:peckish/features/recipe_scanner/domain/scanned_recipe.dart';

void main() {
  const parser = RecipeCardParser();

  group('RecipeCardParser.parseIngredientLine', () {
    test('parses simple, mixed, unicode, decimal, and range quantities', () {
      final simple = parser.parseIngredientLine('1/2 cup whole milk');
      expect(simple.quantity, 0.5);
      expect(simple.unit, 'cup');
      expect(simple.name, 'whole milk');

      final mixed = parser.parseIngredientLine('1 3/4 cups all-purpose flour');
      expect(mixed.quantity, 1.75);
      expect(mixed.unit, 'cup');
      expect(mixed.name, 'all-purpose flour');

      final hyphenMixed = parser.parseIngredientLine('2-1/2 tsp baking powder');
      expect(hyphenMixed.quantity, 2.5);
      expect(hyphenMixed.unit, 'tsp');
      expect(hyphenMixed.name, 'baking powder');

      // Unicode vulgar fractions: 1/2 (U+00BD) and 1 + 1/4 (U+00BC).
      final unicodeHalf = parser.parseIngredientLine(
        '${String.fromCharCode(0x00BD)} cup brown sugar',
      );
      expect(unicodeHalf.quantity, 0.5);
      expect(unicodeHalf.unit, 'cup');
      expect(unicodeHalf.name, 'brown sugar');

      final unicodeMixed = parser.parseIngredientLine(
        '1${String.fromCharCode(0x00BC)} lbs ground beef',
      );
      expect(unicodeMixed.quantity, 1.25);
      expect(unicodeMixed.unit, 'lb');
      expect(unicodeMixed.name, 'ground beef');

      final unicodeThird = parser.parseIngredientLine(
        '${String.fromCharCode(0x2153)} cup olive oil',
      );
      expect(unicodeThird.quantity, closeTo(1 / 3, 1e-6));
      expect(unicodeThird.unit, 'cup');
      expect(unicodeThird.name, 'olive oil');

      final range = parser.parseIngredientLine('2-3 cloves garlic, minced');
      expect(range.quantity, 2.0);
      expect(range.quantityMax, 3.0);
      expect(range.unit, 'clove');
      expect(range.name, 'garlic');
      expect(range.prepNote, 'minced');
    });

    test('handles case-sensitive T/t, metric units, and container sizes', () {
      final bigT = parser.parseIngredientLine('2 T unsalted butter');
      expect(bigT.unit, 'tbsp');
      expect(bigT.name, 'unsalted butter');

      final smallT = parser.parseIngredientLine('1 t vanilla extract');
      expect(smallT.unit, 'tsp');
      expect(smallT.name, 'vanilla extract');

      final metricG = parser.parseIngredientLine('250 g rolled oats');
      expect(metricG.quantity, 250);
      expect(metricG.unit, 'g');
      expect(metricG.name, 'rolled oats');

      final metricMl = parser.parseIngredientLine('500 ml chicken broth');
      expect(metricMl.quantity, 500);
      expect(metricMl.unit, 'ml');
      expect(metricMl.name, 'chicken broth');

      final pinch = parser.parseIngredientLine('a pinch of kosher salt');
      expect(pinch.quantity, 1.0);
      expect(pinch.unit, 'pinch');
      expect(pinch.name, 'kosher salt');

      final canned =
          parser.parseIngredientLine('1 (14 oz) can diced tomatoes');
      expect(canned.quantity, 1.0);
      expect(canned.unit, 'can');
      expect(canned.name, 'diced tomatoes (14 oz)');
    });

    test('extracts comma, parenthetical, and trailing prep notes', () {
      final comma = parser.parseIngredientLine('1 yellow onion, finely diced');
      expect(comma.quantity, 1.0);
      expect(comma.unit, isNull);
      expect(comma.name, 'yellow onion');
      expect(comma.prepNote, 'finely diced');

      final paren = parser.parseIngredientLine('1/2 cup butter (melted)');
      expect(paren.quantity, 0.5);
      expect(paren.unit, 'cup');
      expect(paren.name, 'butter');
      expect(paren.prepNote, 'melted');

      final trailing = parser.parseIngredientLine('3 cloves garlic minced');
      expect(trailing.quantity, 3.0);
      expect(trailing.unit, 'clove');
      expect(trailing.name, 'garlic');
      expect(trailing.prepNote, 'minced');
    });

    test('strips bullets and handles malformed zero-denominator gracefully', () {
      final bulleted = parser.parseIngredientLine('- 2 oz cheddar cheese');
      expect(bulleted.quantity, 2.0);
      expect(bulleted.unit, 'oz');
      expect(bulleted.name, 'cheddar cheese');

      final badFrac = parser.parseIngredientLine('1/0 cup mystery spice');
      expect(badFrac.quantity, isNull);
      expect(badFrac.name, contains('mystery spice'));
    });
  });

  group('RecipeCardParser.parse full cards', () {
    test('parses complete card with metadata, attribution, and steps', () {
      const card = '''
Grandma’s Sunday Rolls
From: Grandma Clara
Prep: 1 hr 15 min | Cook: 25 min | Serves: 12 | 375 F

Ingredients:
- 3 1/2 cups all-purpose flour, sifted
- 1 cup warm water
- 1/4 cup unsalted butter (melted)
- 1 tsp kosher salt
- 2 eggs, beaten

Directions:
1. Preheat oven to 375 F.
2. Mix wet ingredients and fold in flour and salt.
3. Shape into 12 rolls and bake 25 minutes.
''';

      final parsed = parser.parse(card);
      expect(parsed.title, 'Grandma’s Sunday Rolls');
      expect(parsed.attribution, 'Grandma Clara');
      expect(parsed.prepMinutes, 75);
      expect(parsed.cookMinutes, 25);
      expect(parsed.servings, 12);
      expect(
        parsed.ovenTemp,
        const OvenTemp(value: 375, unit: OvenTempUnit.fahrenheit),
      );
      expect(parsed.ingredients, hasLength(5));
      expect(parsed.ingredients[0].quantity, 3.5);
      expect(parsed.ingredients[0].unit, 'cup');
      expect(parsed.ingredients[0].name, 'all-purpose flour');
      expect(parsed.ingredients[0].prepNote, 'sifted');
      expect(parsed.ingredients[1].isPantryStaple, isTrue);
      expect(parsed.ingredients[3].isPantryStaple, isTrue);
      expect(parsed.ingredients[0].isPantryStaple, isFalse);
      expect(parsed.steps, hasLength(3));
      expect(parsed.steps.first, 'Preheat oven to 375 F.');
    });

    test('parses Celsius oven temp from instructions when absent in header',
        () {
      final card = '''
Lemon Loaf
Makes 1 dozen slices

Ingredients:
200 g flour
150 ml milk

Steps:
1. Preheat oven to 180${String.fromCharCode(0x00B0)}C.
2. Stir together and bake 40 minutes.
''';
      final parsed = parser.parse(card);
      expect(parsed.servings, 12);
      expect(
        parsed.ovenTemp,
        const OvenTemp(value: 180, unit: OvenTempUnit.celsius),
      );
      expect(parsed.ovenTemp!.asFahrenheit, 356);
    });

    test('parses multi-section recipe cards preserving section labels', () {
      const card = '''
Berry Crisp
Prep: 15 min | Bake: 35 min | Serves 6

Ingredients:
For the filling:
4 cups fresh berries
1/3 cup sugar
For the topping:
1 cup rolled oats
1/2 cup cold butter, diced

Directions:
1. Toss berries with sugar in a baking dish.
2. Crumble oats and butter over top and bake at 350 F.
''';
      final parsed = parser.parse(card);
      expect(parsed.cookMinutes, 35);
      expect(parsed.ovenTemp,
          const OvenTemp(value: 350, unit: OvenTempUnit.fahrenheit));
      expect(parsed.ingredients, hasLength(4));
      expect(parsed.ingredients[0].section, 'For the filling');
      expect(parsed.ingredients[1].section, 'For the filling');
      expect(parsed.ingredients[2].section, 'For the topping');
      expect(parsed.ingredients[3].section, 'For the topping');
    });

    test('splits headerless handwritten cards heuristically', () {
      const card = '''
Quick Skillet Pasta
Aunt Ruth
2 tbsp olive oil
3 cloves garlic, minced
1 lb pasta
Bring salted water to a boil and cook pasta until tender.
Saute garlic in olive oil and toss with drained pasta.
''';
      final parsed = parser.parse(card);
      expect(parsed.title, 'Quick Skillet Pasta');
      expect(parsed.attribution, 'Aunt Ruth');
      expect(parsed.ingredients, hasLength(3));
      expect(parsed.steps, hasLength(2));
    });

    test('handles empty input safely without throwing', () {
      final parsed = parser.parse('   \n\n  ');
      expect(parsed.title, 'Untitled Recipe Card');
      expect(parsed.ingredients, isEmpty);
      expect(parsed.steps, isEmpty);
    });
  });

  group('Scaling and Recipe conversion', () {
    test('scales 0.5x, 1x, 2x, and 3x with clean kitchen fractions', () {
      const card = '''
Pancakes
Serves 4

Ingredients:
1 3/4 cups flour
1/2 cup milk
1/3 cup blueberries
1-2 tbsp maple syrup

Directions:
1. Whisk and cook on a hot griddle.
''';
      final base = parser.parse(card);

      final half = base.scaled(0.5);
      expect(half.servings, 2);
      expect(half.ingredients[0].format(), '7/8 cup flour');
      expect(half.ingredients[1].format(), '1/4 cup milk');
      expect(half.ingredients[3].format(), '1/2-1 tbsp maple syrup');

      final doubled = base.scaled(2.0);
      expect(doubled.servings, 8);
      expect(doubled.ingredients[0].format(), '3 1/2 cups flour');
      expect(doubled.ingredients[1].format(), '1 cup milk');
      expect(doubled.ingredients[2].format(), '2/3 cup blueberries');
      expect(doubled.ingredients[3].format(), '2-4 tbsp maple syrup');

      final tripled = base.scaled(3.0);
      expect(tripled.servings, 12);
      expect(tripled.ingredients[2].format(), '1 cup blueberries');
    });

    test('groceryLine strips prep notes while preserving scaled quantities',
        () {
      final ing = parser.parseIngredientLine('1 yellow onion, finely diced');
      expect(ing.format(scale: 2.0), '2 yellow onion, finely diced');
      expect(ing.groceryLine(scale: 2.0), '2 yellow onion');
    });

    test('toRecipe builds a persistable Peckish Recipe with metadata', () {
      const card = '''
Sunday Soup
From: Mom
Prep: 10 min | Cook: 30 min | Serves: 4 | 350 F

Ingredients:
2 carrots, chopped
4 cups broth

Directions:
1. Simmer carrots in broth for 30 minutes.
''';
      final recipe = parser.parse(card).toRecipe(scale: 2.0, id: 'r-scan-1');
      expect(recipe.id, 'r-scan-1');
      expect(recipe.title, 'Sunday Soup');
      expect(recipe.servings, 8);
      expect(recipe.sourceUrl, 'Recipe Card: Mom');
      expect(recipe.ingredients.map((i) => i.text), [
        '4 carrots, chopped',
        '8 cups broth',
      ]);
      expect(recipe.instructions, contains('Prep: 10 min'));
      expect(recipe.instructions, contains('Oven: 350 F'));
      expect(recipe.instructions, contains('1. Simmer carrots'));
    });
  });

  group('Pluggable local OCR extractor', () {
    test('ManualFallbackOcrExtractor reports offline manual guidance',
        () async {
      const ocr = ManualFallbackOcrExtractor();
      expect(ocr.isAvailable, isFalse);
      final res = await ocr.extractText('/tmp/card.jpg');
      expect(res.hasText, isFalse);
      expect(res.notice, isNotNull);
    });

    test('DocTrOnnxOcrAdapter invokes local bytes reader and ONNX callback',
        () async {
      final adapter = DocTrOnnxOcrAdapter(
        readImageBytes: (_) async => Uint8List.fromList([1, 2, 3]),
        runOnnxOcr: (bytes) async =>
            bytes.length == 3 ? 'Apple Pie\n2 cups apples' : '',
      );
      expect(adapter.isAvailable, isTrue);
      final res = await adapter.extractText('/tmp/pie.jpg');
      expect(res.hasText, isTrue);
      expect(res.text, contains('Apple Pie'));
      expect(res.engineName, 'DocTR / Tesseract-5');
    });
  });

  group('Brand firewall and typography guard', () {
    test('recipe_scanner code and tests contain zero forbidden brand terms',
        () {
      // Constructed dynamically so reserved sister-brand tokens do not appear
      // literally anywhere in source or tests.
      final forbidden = <String>[
        'heir' 'loom',
        'heri' 'tage',
        String.fromCharCode(0x2014),
      ];
      final roots = [
        Directory('lib/features/recipe_scanner'),
        Directory('test/features/recipe_scanner'),
      ];
      final hits = <String>[];
      for (final root in roots) {
        if (!root.existsSync()) continue;
        for (final entity in root.listSync(recursive: true)) {
          if (entity is! File || !entity.path.endsWith('.dart')) continue;
          final content = entity.readAsStringSync().toLowerCase();
          for (final word in forbidden) {
            if (content.contains(word)) {
              hits.add('${entity.path} contains forbidden token');
            }
          }
        }
      }
      expect(hits, isEmpty);
    });
  });
}
