import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peckish/core/providers/core_providers.dart';
import 'package:peckish/core/storage/app_database.dart';
import 'package:peckish/features/ai/on_device/food_net.dart';
import 'package:peckish/features/ai/on_device/food_net_provider.dart';
import 'package:peckish/features/diary/presentation/add_sheet.dart';
import 'package:peckish/features/groceries/domain/grocery_item.dart';
import 'package:peckish/features/groceries/presentation/groceries_screen.dart';
import 'package:peckish/shared/theme/app_theme.dart';
import 'package:peckish/shared/widgets/undo_host.dart';

void main() {
  late PeckishFoodNet model;

  setUpAll(() {
    final file = File('assets/models/peckish_food_net_int8.onnx');
    expect(file.existsSync(), isTrue,
        reason: 'Bundled INT8 ONNX food model must exist on disk');
    expect(file.lengthSync(), lessThan(500 * 1024),
        reason: 'Bundled INT8 ONNX model must stay under 500 KB');
    model = PeckishFoodNet.fromOnnxBytes(file.readAsBytesSync());
  });

  test('matches 1-thread CPU ONNX Runtime parity fixtures across all 20 cases',
      () {
    final fixture = jsonDecode(
      File('test/fixtures/peckish_food_net_parity.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final cases = fixture['cases'] as List<dynamic>;
    expect(cases.length, 20);

    for (final raw in cases) {
      final c = raw as Map<String, dynamic>;
      final text = c['text'] as String;
      final expectedAisle = GroceryAisle.values[c['aisleIndex'] as int];
      final expectedLogits =
          (c['logits'] as List<dynamic>).map((v) => (v as num).toDouble()).toList();
      final expectedMacros = c['macrosPer100g'] as Map<String, dynamic>;

      final pred = model.predict(text);
      expect(pred.aisle, expectedAisle, reason: 'Aisle mismatch for "$text"');
      // Default ONNX Runtime CPU fuses DequantizeLinear+MatMul into quantized
      // input activations (MatMulInteger), introducing ~0.05 logit rounding vs
      // exact FP32 activation semantics (which Dart matches to 1e-6).
      for (var i = 0; i < expectedLogits.length; i++) {
        expect(
          (pred.aisleLogits[i] - expectedLogits[i]).abs(),
          lessThan(0.08),
          reason: 'Logit[$i] drift for "$text"',
        );
      }
      expect(
        ((pred.macrosPer100g.kcal ?? 0) -
                (expectedMacros['kcal'] as num).toDouble())
            .abs(),
        lessThan(2.0),
        reason: 'kcal drift for "$text"',
      );
      expect(
        ((pred.macrosPer100g.proteinG ?? 0) -
                (expectedMacros['proteinG'] as num).toDouble())
            .abs(),
        lessThan(0.5),
        reason: 'protein drift for "$text"',
      );
      expect(
        ((pred.macrosPer100g.carbG ?? 0) -
                (expectedMacros['carbG'] as num).toDouble())
            .abs(),
        lessThan(0.5),
        reason: 'carbs drift for "$text"',
      );
      expect(
        ((pred.macrosPer100g.fatG ?? 0) -
                (expectedMacros['fatG'] as num).toDouble())
            .abs(),
        lessThan(0.5),
        reason: 'fat drift for "$text"',
      );
    }
  });

  test('deterministic fallback works when ONNX model is unavailable', () {
    expect(
      PeckishFoodNet.classifyAisleOrFallback('2 honeycrisp apples', model: null),
      GroceryAisle.produce,
    );
    expect(
      PeckishFoodNet.classifyAisleOrFallback('frozen chicken tenders',
          model: null),
      GroceryAisle.frozen,
    );
    expect(
      PeckishFoodNet.classifyAisleOrFallback('birthday candles', model: null),
      GroceryAisle.other,
    );
  });

  test('upgrades items missed by the legacy keyword list', () {
    // All four fall into GroceryAisle.other under legacy classifyAisle().
    expect(classifyAisle('bok choy'), GroceryAisle.other);
    expect(classifyAisle('ribeye'), GroceryAisle.other);
    expect(classifyAisle('brioche'), GroceryAisle.other);
    expect(classifyAisle('tahini paste'), GroceryAisle.other);

    expect(
      PeckishFoodNet.classifyAisleOrFallback('bok choy', model: model),
      GroceryAisle.produce,
    );
    expect(
      PeckishFoodNet.classifyAisleOrFallback('ribeye steak', model: model),
      GroceryAisle.meat,
    );
    expect(
      PeckishFoodNet.classifyAisleOrFallback('brioche buns', model: model),
      GroceryAisle.bakery,
    );
    expect(
      PeckishFoodNet.classifyAisleOrFallback('tahini paste', model: model),
      GroceryAisle.pantry,
    );
  });

  test('runs pure-Dart ONNX inference under 2 ms per query', () {
    // Warm up JIT.
    for (var i = 0; i < 20; i++) {
      model.predict('grilled salmon fillet');
    }
    final sw = Stopwatch()..start();
    const runs = 100;
    for (var i = 0; i < runs; i++) {
      model.predict('grilled salmon fillet');
    }
    sw.stop();
    final avgMs = sw.elapsedMicroseconds / (runs * 1000.0);
    expect(avgMs, lessThan(2.0),
        reason: 'Expected <2 ms average inference, got ${avgMs.toStringAsFixed(3)} ms');
  });

  testWidgets('GroceriesScreen previews and files items with PeckishFoodNet',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.pumpWidget(ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        foodNetProvider.overrideWith((_) async => model),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        builder: (context, child) => UndoHost(child: child!),
        home: const GroceriesScreen(),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'bok choy');
    await tester.pump();
    expect(find.text('Aisle: Produce'), findsOneWidget);

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.text('bok choy'), findsOneWidget);
    expect(find.text('Produce'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('Quick add Estimate per 100 g populates macros offline',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.pumpWidget(ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        foodNetProvider.overrideWith((_) async => model),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showQuickAddDialog(context),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'What was it?'),
      'grilled salmon fillet',
    );
    await tester.pump();

    await tester.tap(find.text('Estimate per 100 g'));
    await tester.pump();

    expect(
      find.text('Offline estimate per 100 g. Edit any number before logging.'),
      findsOneWidget,
    );
    // Kcal field populated with ~188 kcal from the INT8 ONNX model.
    final kcalField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'kcal'),
    );
    final kcalVal = double.tryParse(kcalField.controller?.text ?? '');
    expect(kcalVal, isNotNull);
    expect(kcalVal!, inInclusiveRange(120, 260));

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
