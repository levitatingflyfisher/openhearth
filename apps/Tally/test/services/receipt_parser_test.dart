import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tally/models/receipt.dart';
import 'package:tally/screens/capture_screen.dart';
import 'package:tally/services/ocr_engine.dart';
import 'package:tally/services/receipt_parser.dart';

void main() {
  DateTime fixedClock() => DateTime(2026, 11, 20, 10, 30);

  group('ReceiptParser', () {
    test('parses built-in kSampleGroceryReceiptText with balanced math', () {
      final parser = ReceiptParser(clock: fixedClock, idGenerator: () => 'sample');
      final r = parser.parse(kSampleGroceryReceiptText);
      expect(r.merchant, "Trader Joe's");
      expect(r.lineItems.length, 5);
      expect(r.subtotalCents, 2595);
      expect(r.taxCents, 124);
      expect(r.totalCents, 2719);
      expect(r.hasMathDiscrepancy, isFalse, reason: r.warnings.join('; '));
    });
    test('parses messy grocery receipt with weighted produce, coupons, and tax flags', () {
      const raw = '''
*** WELCOME TO TRADER JOE'S #142 ***
450 OAK STREET
PORTLAND, OR 97204
(503) 555-0192
CASHIER: ALEX   REG 04
11/14/2026 05:42 PM
------------------------------------
0012345 ORGANIC WHOLE MILK 1GAL   4.99 F
2 x SOURDOUGH BOULE               7.98 F
HONEYCRISP APPLES
1.50 lb @ \$2.99/lb                4.49
PAPER TOWELS 2PK                  6.49 T
MFR COUPON                       -1.50
------------------------------------
SUBTOTAL                         22.45
SALES TAX                         0.58
TOTAL                            23.03
VISA XXXX-XXXX-XXXX-4242         23.03
ITEMS SOLD 5
YOU SAVED 1.50
THANK YOU FOR SHOPPING!
''';

      final parser = ReceiptParser(clock: fixedClock, idGenerator: () => 'rcpt-1');
      final receipt = parser.parse(raw);

      expect(receipt.id, 'rcpt-1');
      expect(receipt.merchant, "Trader Joe's");
      expect(receipt.date, DateTime(2026, 11, 14));
      expect(receipt.currency, r'$');
      expect(receipt.paymentAccount, PaymentAccounts.creditCard);
      expect(receipt.lineItems.length, 5);

      expect(receipt.lineItems[0].description, 'Organic Whole Milk 1gal');
      expect(receipt.lineItems[0].totalCents, 499);
      expect(receipt.lineItems[0].category, ExpenseCategories.groceries);

      expect(receipt.lineItems[1].description, 'Sourdough Boule');
      expect(receipt.lineItems[1].quantity, 2.0);
      expect(receipt.lineItems[1].unitPriceCents, 399);
      expect(receipt.lineItems[1].totalCents, 798);

      expect(receipt.lineItems[2].description, 'Honeycrisp Apples');
      expect(receipt.lineItems[2].quantity, 1.5);
      expect(receipt.lineItems[2].unitPriceCents, 299);
      expect(receipt.lineItems[2].totalCents, 449);
      expect(receipt.lineItems[2].category, ExpenseCategories.groceries);

      expect(receipt.lineItems[3].description, 'Paper Towels 2pk');
      expect(receipt.lineItems[3].category, ExpenseCategories.household);
      expect(receipt.lineItems[3].taxable, isTrue);

      expect(receipt.lineItems[4].totalCents, -150);

      expect(receipt.subtotalCents, 2245);
      expect(receipt.taxCents, 58);
      expect(receipt.tipCents, 0);
      expect(receipt.totalCents, 2303);
      expect(receipt.hasMathDiscrepancy, isFalse);
      expect(receipt.mathCheck.isBalanced, isTrue);
      expect(receipt.parseConfidence, 1.0);
      expect(receipt.warnings, isEmpty);
    });

    test('parses pharmacy receipt with split taxes and debit payment', () {
      const raw = '''
WALGREENS STORE #04219
1200 MAIN AVE
2026-10-03
TYLENOL EXTRA STRENGTH           11.49 T
BAND-AID FLEXIBLE FABRIC          4.79 T
DISH SOAP LEMON                   3.99 T
SUB-TOTAL                        20.27
STATE TAX                         1.22
CITY TAX                          0.40
BALANCE DUE                      21.89
DEBIT CARD                       21.89
''';

      final parser = ReceiptParser(clock: fixedClock, idGenerator: () => 'rcpt-2');
      final receipt = parser.parse(raw);

      expect(receipt.merchant, 'Walgreens');
      expect(receipt.date, DateTime(2026, 10, 3));
      expect(receipt.paymentAccount, PaymentAccounts.checking);
      expect(receipt.lineItems.length, 3);
      expect(receipt.lineItems[0].category, ExpenseCategories.pharmacy);
      expect(receipt.lineItems[1].category, ExpenseCategories.pharmacy);
      expect(receipt.lineItems[2].category, ExpenseCategories.household);
      expect(receipt.taxCents, 162);
      expect(receipt.totalCents, 2189);
      expect(receipt.hasMathDiscrepancy, isFalse);
    });

    test('parses restaurant receipt with tip and cash payment', () {
      const raw = '''
CEDAR STREET BISTRO
Nov 18, 2026
2 OAT LATTE                      11.00
SOURDOUGH PANINI                 13.50
SUBTOTAL                         24.50
SALES TAX                         2.20
TIP                               4.90
GRAND TOTAL                      31.60
CASH TENDER                      40.00
CHANGE DUE                        8.40
''';

      final parser = ReceiptParser(clock: fixedClock, idGenerator: () => 'rcpt-3');
      final receipt = parser.parse(raw);

      expect(receipt.merchant, 'Cedar Street Bistro');
      expect(receipt.date, DateTime(2026, 11, 18));
      expect(receipt.paymentAccount, PaymentAccounts.cash);
      expect(receipt.lineItems.length, 2);
      expect(receipt.lineItems[0].category, ExpenseCategories.dining);
      expect(receipt.lineItems[1].category, ExpenseCategories.dining);
      expect(receipt.taxCents, 220);
      expect(receipt.tipCents, 490);
      expect(receipt.totalCents, 3160);
      expect(receipt.hasMathDiscrepancy, isFalse);
    });

    test('flags math discrepancy when OCR misreads a line price or total', () {
      const raw = '''
CORNER MARKET
2026-11-10
EGGS DOZEN                        5.50
ALMOND MILK                       4.25
TAX                               0.50
TOTAL                            12.25
''';

      final parser = ReceiptParser(clock: fixedClock, idGenerator: () => 'rcpt-4');
      final receipt = parser.parse(raw);

      expect(receipt.lineItems.length, 2);
      expect(receipt.mathCheck.lineItemsSumCents, 975);
      expect(receipt.mathCheck.expectedTotalCents, 1025);
      expect(receipt.mathCheck.recordedTotalCents, 1225);
      expect(receipt.mathCheck.discrepancyCents, 200);
      expect(receipt.hasMathDiscrepancy, isTrue);
      expect(
        receipt.warnings.any((w) => w.contains('Math mismatch')),
        isTrue,
      );
      expect(receipt.parseConfidence, lessThan(1.0));
    });

    test('detects Euro currency and European DD/MM/YYYY date', () {
      const raw = '''
BOULANGERIE NORD
24/11/2026
CROISSANT                         €2.40
ESPRESSO                          €2.80
VAT                               €0.52
TOTAL                             €5.72
''';

      final parser = ReceiptParser(clock: fixedClock, idGenerator: () => 'rcpt-5');
      final receipt = parser.parse(raw);

      expect(receipt.currency, '€');
      expect(receipt.date, DateTime(2026, 11, 24));
      expect(receipt.taxCents, 52);
      expect(receipt.totalCents, 572);
      expect(receipt.hasMathDiscrepancy, isFalse);
    });

    test('handles empty OCR text gracefully with zero confidence', () {
      final parser = ReceiptParser(clock: fixedClock, idGenerator: () => 'rcpt-empty');
      final receipt = parser.parse('   \n  ');

      expect(receipt.merchant, 'Unknown Merchant');
      expect(receipt.totalCents, 0);
      expect(receipt.parseConfidence, 0.0);
      expect(receipt.warnings, isNotEmpty);
    });

    test('roundtrips Receipt JSON serialization faithfully', () {
      final parser = ReceiptParser(clock: fixedClock, idGenerator: () => 'rcpt-rt');
      final original = parser.parse('''
WHOLE FOODS MARKET
2026-11-12
ORGANIC SPINACH                   3.99
OLIVE OIL                        12.50
TAX                               0.00
TOTAL                            16.49
''').copyWith(
        exportedToGlean: true,
        exportedAt: DateTime.utc(2026, 11, 13, 9, 0),
        imagePath: '/local/receipts/wfm.jpg',
      );

      final json = original.toJson();
      final decoded = Receipt.fromJson(Map<String, dynamic>.from(json));

      expect(decoded.id, original.id);
      expect(decoded.merchant, original.merchant);
      expect(decoded.date, original.date);
      expect(decoded.currency, original.currency);
      expect(decoded.lineItems, original.lineItems);
      expect(decoded.totalCents, original.totalCents);
      expect(decoded.exportedToGlean, isTrue);
      expect(decoded.exportedAt, original.exportedAt);
      expect(decoded.imagePath, original.imagePath);
    });

    test('repairs crumpled thermal OCR glyph swaps (O/0, l/1, S/5, B/8) and reconciles exact cents', () {
      const raw = '''
SAFEWAY MARKET #0812
2026-11-18
ORGANIC EGGS DOZEN                4.O9 F
OLIVE OIL EXTRA VIRGIN           l2.50 F
DISH SOAP LEMON                   3.S0 T
WOOD GLUE 16OZ                    B.99 T
SUBT0TAL                         29.O8
SALES TAX (8.25%):                1.03
T0TAL:                           30.11
''';
      final parser = ReceiptParser(clock: fixedClock, idGenerator: () => 'rcpt-ocr');
      final receipt = parser.parse(raw);

      expect(receipt.lineItems.length, 4);
      expect(receipt.lineItems.map((e) => e.totalCents), [409, 1250, 350, 899]);
      expect(receipt.subtotalCents, 2908);
      expect(receipt.taxCents, 103);
      expect(receipt.totalCents, 3011);
      expect(receipt.hasMathDiscrepancy, isFalse, reason: receipt.warnings.join('; '));
    });

    test('ignores SUGGESTED TIP footer traps and handles CR credits, Euro commas, and split decimals', () {
      const restaurantRaw = '''
CEDAR STREET BISTRO
Nov 18, 2026
2 OAT LATTE                      11.00 T
SOURDOUGH PANINI                 13.50 T
SUBTOTAL:                        24.50
SALES TAX:                        2.20
ADDL TIP:                         4.90
GRAND TOTAL:                     31.60
SUGGESTED TIP 15%: 3.68
SUGGESTED TIP 18%: 4.41
SUGGESTED TIP 20%: 4.90
''';
      final parser = ReceiptParser(clock: fixedClock, idGenerator: () => 'rcpt-tip');
      final dining = parser.parse(restaurantRaw);
      expect(dining.tipCents, 490);
      expect(dining.totalCents, 3160);
      expect(dining.hasMathDiscrepancy, isFalse);

      const euroCreditRaw = '''
BOULANGERIE NORD
24/11/2026
ORGANIC OATS .......             €4, 99
CROISSANT BEURRE                 €2,40
RETURN BONUS                     1,50CR
SUBTOTAL:                        €5,89
VAT                              €0,59
TOTAL:                           €6,48
''';
      final euro = parser.parse(euroCreditRaw);
      expect(euro.currency, '€');
      expect(euro.lineItems.map((e) => e.totalCents), [499, 240, -150]);
      expect(euro.subtotalCents, 589);
      expect(euro.taxCents, 59);
      expect(euro.totalCents, 648);
      expect(euro.hasMathDiscrepancy, isFalse);
    });

    test('parses 3-decimal fuel pump rates and split food/non-food taxes', () {
      const fuelRaw = '''
SHELL STATION #442
11/17/2026
UNLEADED 87
3.502 gal @ \$3.899/gal           13.65
TRAIL MIX PACK                    2.99 F
BOTTLED WATER                     1.79 T
SUBTOTAL:                        18.43
FOOD TAX                          0.05
NON-FOOD TAX                      0.14
TOTAL SALE:                      18.62
''';
      final parser = ReceiptParser(clock: fixedClock, idGenerator: () => 'rcpt-fuel');
      final fuel = parser.parse(fuelRaw);
      expect(fuel.lineItems.length, 3);
      expect(fuel.lineItems[0].totalCents, 1365);
      expect(fuel.taxCents, 19);
      expect(fuel.totalCents, 1862);
      expect(fuel.hasMathDiscrepancy, isFalse);
    });
  });

  group('ReceiptOcrEngine', () {
    test('LocalTextFileOcrEngine reads a local .txt capture offline and reports native OCR unavailable', () async {
      final dir = await Directory.systemTemp.createTemp('tally_ocr_test_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/sample.txt');
      await file.writeAsString('CAFE ONE\n2026-11-01\nLATTE 4.50\nTOTAL 4.50\n');

      const engine = LocalTextFileOcrEngine();
      expect(engine.isNativeOcrAvailable, isFalse);
      expect(engine.isModelReady, isTrue);

      final result = await engine.extractTextFromImage(file.path);
      expect(result.rawText, contains('CAFE ONE'));
      expect(result.confidence, greaterThan(0.9));

      final img = File('${dir.path}/receipt.jpg');
      await img.writeAsBytes(const [0xFF, 0xD8, 0xFF, 0xD9]);
      await expectLater(
        () => engine.extractTextFromImage(img.path),
        throwsA(isA<OcrEngineUnavailableException>()),
      );
    });

    test('DocTrOcrEngine reports unavailable and NEVER reads .txt sidecars when native bridge is unlinked', () async {
      final dir = await Directory.systemTemp.createTemp('tally_doctr_test_');
      addTearDown(() => dir.delete(recursive: true));

      final det = File('${dir.path}/det.onnx')..writeAsBytesSync(const [1, 2]);
      final rec = File('${dir.path}/rec.onnx')..writeAsBytesSync(const [3, 4]);
      final img = File('${dir.path}/photo.jpg')
        ..writeAsBytesSync(const [0xFF, 0xD8, 0xFF, 0xD9]);
      // Sidecar file present alongside the image must NOT masquerade as DocTR inference.
      File('${img.path}.txt').writeAsStringSync('FAKE SIDECAR TEXT\nTOTAL 9.99\n');

      final engine = DocTrOcrEngine(
        detModelPath: det.path,
        recModelPath: rec.path,
      );
      expect(engine.hasLocalModelFiles, isTrue);
      expect(engine.isNativeOcrAvailable, isFalse);
      expect(engine.isModelReady, isFalse);

      await expectLater(
        () => engine.extractTextFromImage(img.path),
        throwsA(isA<OcrEngineUnavailableException>()),
      );
    });

    test('SidecarTextImportEngine explicitly imports companion .txt while reporting native OCR unavailable', () async {
      final dir = await Directory.systemTemp.createTemp('tally_sidecar_test_');
      addTearDown(() => dir.delete(recursive: true));

      final img = File('${dir.path}/photo.jpg')
        ..writeAsBytesSync(const [0xFF, 0xD8, 0xFF, 0xD9]);
      File('${img.path}.txt').writeAsStringSync('BAKERY\nTOTAL 5.00\n');

      const engine = SidecarTextImportEngine();
      expect(engine.isNativeOcrAvailable, isFalse);
      expect(engine.engineName.toLowerCase(), isNot(contains('doctr')));

      final result = await engine.extractTextFromImage(img.path);
      expect(result.rawText, contains('BAKERY'));
      expect(result.warnings, isNotEmpty);
    });

    test('DocTrOcrEngine invokes linked native runner only when both weights and runner exist', () async {
      final dir = await Directory.systemTemp.createTemp('tally_doctr_linked_');
      addTearDown(() => dir.delete(recursive: true));

      final det = File('${dir.path}/det.onnx')..writeAsBytesSync(const [1, 2]);
      final rec = File('${dir.path}/rec.onnx')..writeAsBytesSync(const [3, 4]);
      final img = File('${dir.path}/photo.jpg')
        ..writeAsBytesSync(const [0xFF, 0xD8, 0xFF, 0xD9]);

      var invoked = false;
      final engine = DocTrOcrEngine(
        detModelPath: det.path,
        recModelPath: rec.path,
        nativeRunner: (path, {required detModelPath, required recModelPath}) async {
          invoked = true;
          return const OcrResult(
            rawText: 'NATIVE RESULT\nTOTAL 12.00\n',
            confidence: 0.97,
            engineName: 'DocTR ONNX (local)',
          );
        },
      );

      expect(engine.isNativeOcrAvailable, isTrue);
      expect(engine.isModelReady, isTrue);

      final result = await engine.extractTextFromImage(img.path);
      expect(invoked, isTrue);
      expect(result.rawText, contains('NATIVE RESULT'));
    });
  });
}
