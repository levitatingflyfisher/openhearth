import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peckish/core/providers/core_providers.dart';
import 'package:peckish/core/storage/app_database.dart';
import 'package:peckish/features/groceries/data/grocery_repository.dart';
import 'package:peckish/features/groceries/domain/grocery_item.dart';
import 'package:peckish/features/recipe_scanner/data/recipe_card_ocr.dart';
import 'package:peckish/features/recipe_scanner/data/recipe_scanner_providers.dart';
import 'package:peckish/features/recipe_scanner/presentation/recipe_card_scanner_screen.dart';
import 'package:peckish/features/recipes/data/recipe_repository.dart';
import 'package:peckish/features/recipes/presentation/recipes_screen.dart';
import 'package:peckish/features/sanctuary_backup/data/backup_serializer.dart';
import 'package:peckish/shared/theme/app_theme.dart';
import 'package:peckish/shared/widgets/undo_host.dart';

void main() {
  const sampleCard = '''
Grandma’s Apple Crisp
From: Grandma Mary
Prep: 15 min | Cook: 35 min | Serves: 4 | 350 F

Ingredients:
4 cups apples, peeled and sliced
1/2 cup unsalted butter, melted
1 cup rolled oats
1/4 tsp kosher salt
2 tbsp water

Directions:
1. Preheat oven to 350 F.
2. Layer sliced apples in a baking dish.
3. Combine oats and melted butter, spread over apples, and bake 35 minutes.
''';

  Future<void> drain(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets(
      'paste, parse, edit ingredient, scale 2x, save to recipe box, and push '
      'checked ingredients to GroceryRepository', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());

    await tester.pumpWidget(ProviderScope(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        theme: AppTheme.light,
        home: const UndoHost(child: RecipeCardScannerScreen()),
      ),
    ));
    await tester.pumpAndSettle();

    // 1. Paste recipe card text and parse.
    await tester.enterText(
      find.byKey(const ValueKey('scanner-raw-input')),
      sampleCard,
    );
    final parseBtn = find.byKey(const ValueKey('scanner-parse-btn'));
    await tester.ensureVisible(parseBtn);
    await tester.tap(parseBtn);
    await tester.pumpAndSettle();

    expect(find.text('Grandma’s Apple Crisp'), findsOneWidget);
    expect(find.text('From Grandma Mary'), findsOneWidget);
    expect(find.text('4 servings'), findsOneWidget);
    expect(find.text('Oven 350 F'), findsOneWidget);

    // Salt and water are pantry staples, so 3 of 5 start selected.
    expect(find.text('Ingredients (3 of 5 selected)'), findsOneWidget);

    // 2. Edit the first ingredient (apples -> honeycrisp apples).
    final editBtn = find.byKey(const ValueKey('scanner-edit-ingredient-0'));
    await tester.ensureVisible(editBtn);
    await tester.tap(editBtn);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('edit-ing-name')),
      'honeycrisp apples',
    );
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(
      find.text('4 cups honeycrisp apples, peeled and sliced'),
      findsOneWidget,
    );

    // 3. Scale to 2x and verify servings + quantities scale cleanly.
    final scale2x = find.byKey(const ValueKey('scale-2x'));
    await tester.ensureVisible(scale2x);
    await tester.tap(scale2x);
    await tester.pumpAndSettle();

    expect(find.text('8 servings'), findsOneWidget);
    expect(
      find.text('8 cups honeycrisp apples, peeled and sliced'),
      findsOneWidget,
    );
    expect(find.text('1 cup unsalted butter, melted'), findsOneWidget);

    // 4. Save to Recipe Box and verify persistence + .ohbk backup inclusion.
    final saveBtn = find.byKey(const ValueKey('scanner-save-recipe-btn'));
    await tester.ensureVisible(saveBtn);
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    final savedRecipes = await tester.runAsync(
      () => RecipeRepository(db).getAll(),
    );
    expect(savedRecipes, hasLength(1));
    expect(savedRecipes!.first.title, 'Grandma’s Apple Crisp');
    expect(savedRecipes.first.servings, 8);
    expect(savedRecipes.first.sourceUrl, 'Recipe Card: Grandma Mary');

    final backupBytes = await tester.runAsync(
      () => PeckishBackupSerializer(db).dumpAll(),
    );
    expect(String.fromCharCodes(backupBytes!), contains('Apple Crisp'));

    // 5. Push checked ingredients to GroceryRepository.
    final addGroceriesBtn =
        find.byKey(const ValueKey('scanner-add-groceries-btn'));
    await tester.ensureVisible(addGroceriesBtn);
    await tester.tap(addGroceriesBtn);
    await tester.pumpAndSettle();

    final groceries = await tester.runAsync(
      () => GroceryRepository(db).getAll(),
    );
    expect(groceries, hasLength(3));
    final names = groceries!.map((g) => g.name).toSet();
    expect(
      names,
      containsAll([
        '8 cups honeycrisp apples',
        '1 cup unsalted butter',
        '2 cups rolled oats',
      ]),
    );
    // Pantry staples were skipped (note "unsalted butter" is not salt).
    expect(names.any((n) => n.contains('kosher salt')), isFalse);
    expect(names.any((n) => n.contains('water')), isFalse);
    // Aisle classification worked (butter -> dairy, apples -> produce).
    final butter = groceries.firstWhere((g) => g.name.contains('butter'));
    expect(butter.aisle, GroceryAisle.dairy);
    expect(butter.manual, isTrue);
    expect(butter.sourceRecipeId, savedRecipes.first.id);

    // Undo removes the newly added grocery items cleanly.
    expect(find.text('Undo'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    final afterUndo = await tester.runAsync(
      () => GroceryRepository(db).getAll(),
    );
    expect(afterUndo, isEmpty);

    await drain(tester);
  });

  testWidgets('pluggable OCR photo flow extracts and parses card text',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final fakeOcr = RapidOnnxOcrAdapter(
      readImageBytes: (_) async => Uint8List.fromList([7, 8, 9]),
      runOnnxOcr: (_) async => '''
Skillet Cornbread
Serves 8
Ingredients:
1 cup yellow cornmeal
1 cup buttermilk
Directions:
1. Bake at 400 F for 22 minutes.
''',
    );

    await tester.pumpWidget(ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        recipeCardPhotoPickerProvider
            .overrideWithValue(({required bool fromCamera}) async => '/tmp/card.png'),
        recipeCardOcrProvider.overrideWithValue(fakeOcr),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        home: const RecipeCardScannerScreen(),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Take photo'));
    await tester.pumpAndSettle();

    expect(find.text('Skillet Cornbread'), findsOneWidget);
    expect(find.text('1 cup yellow cornmeal'), findsOneWidget);
    expect(find.text('Oven 400 F'), findsOneWidget);

    await drain(tester);
  });

  testWidgets('RecipesScreen opens Recipe Card Scanner from + sheet',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());

    await tester.pumpWidget(ProviderScope(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        theme: AppTheme.light,
        home: const RecipesScreen(),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Add recipe'));
    await tester.pumpAndSettle();
    expect(find.text('Scan recipe card'), findsWidgets);

    await tester.tap(find.text('Scan recipe card').last);
    await tester.pumpAndSettle();

    expect(find.text('Recipe Card Scanner'), findsOneWidget);

    await drain(tester);
  });

  testWidgets('RecipeCardScannerScreen survives 320dp at 2.0x text scale',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
      child: MaterialApp(
        theme: AppTheme.light,
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(2.0),
          ),
          child: const RecipeCardScannerScreen(initialText: sampleCard),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Grandma’s Apple Crisp'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await drain(tester);
  });
}
