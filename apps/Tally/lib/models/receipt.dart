import 'package:flutter/foundation.dart';

/// Standard Glean / hledger expense categories supported by Tally.
abstract final class ExpenseCategories {
  static const String groceries = 'expenses:groceries';
  static const String household = 'expenses:household';
  static const String pharmacy = 'expenses:pharmacy';
  static const String dining = 'expenses:dining';
  static const String fuel = 'expenses:fuel';
  static const String hardware = 'expenses:hardware';
  static const String personal = 'expenses:personal';
  static const String other = 'expenses:other';
  static const String unitemized = 'expenses:unitemized';
  static const String salesTax = 'expenses:taxes:sales';

  static const List<String> selectable = [
    groceries,
    household,
    pharmacy,
    dining,
    fuel,
    hardware,
    personal,
    other,
  ];

  static String shortLabel(String account) {
    final parts = account.split(':');
    if (parts.isEmpty) return account;
    final tail = parts.last;
    if (tail.isEmpty) return account;
    return tail[0].toUpperCase() + tail.substring(1);
  }
}

/// Common payment accounts in Glean / hledger.
abstract final class PaymentAccounts {
  static const String creditCard = 'liabilities:credit-card';
  static const String checking = 'assets:checking';
  static const String cash = 'assets:cash';

  static const List<String> presets = [
    creditCard,
    checking,
    cash,
  ];
}

/// Formats integer cents into a deterministic currency string.
///
/// Prefix symbols (`$`, `€`, `£`) are rendered as `$12.34` or `-$12.34`.
/// ISO codes (`USD`, `CAD`, `EUR`, `GBP`) are rendered as `12.34 USD` or
/// `-12.34 USD`, matching standard hledger syntax.
String formatCents(int cents, {String currency = r'$'}) {
  final isNegative = cents < 0;
  final absCents = cents.abs();
  final whole = absCents ~/ 100;
  final frac = (absCents % 100).toString().padLeft(2, '0');
  final sign = isNegative ? '-' : '';
  final isSymbol = currency == r'$' || currency == '€' || currency == '£';
  if (isSymbol) {
    return '$sign$currency$whole.$frac';
  }
  return '$sign$whole.$frac $currency';
}

/// Formats a decimal string like `"12.34"`, `"-1.50"`, `"€2,40"`, `"4.50CR"`,
/// or `"4. 99"` into exact integer cents.
/// Returns null if the string cannot be parsed cleanly.
int? parseDecimalToCents(String raw) {
  return _parseCentsCore(raw, repairOcrGlyphs: false).cents;
}

/// Parses a monetary token allowing deterministic thermal-OCR glyph repairs
/// (`O/o -> 0`, `l/I/| -> 1`, `S/s -> 5`, `B -> 8`), returning both integer
/// cents and whether an OCR glyph swap was repaired.
({int? cents, bool hadOcrRepair}) parseFuzzyOcrDecimalToCents(String raw) {
  return _parseCentsCore(raw, repairOcrGlyphs: true);
}

({int? cents, bool hadOcrRepair}) _parseCentsCore(
  String raw, {
  required bool repairOcrGlyphs,
}) {
  var working = raw.trim();
  if (working.isEmpty) return (cents: null, hadOcrRepair: false);

  var negative = false;
  if (working.toUpperCase().endsWith('CR')) {
    negative = true;
    working = working.substring(0, working.length - 2).trim();
  }
  if (working.startsWith('(') && working.endsWith(')')) {
    negative = true;
    working = working.substring(1, working.length - 1).trim();
  }

  working = working
      .replaceAll(r'$', '')
      .replaceAll('€', '')
      .replaceAll('£', '')
      .trim();

  if (working.startsWith('-')) {
    negative = true;
    working = working.substring(1).trim();
  } else if (working.endsWith('-')) {
    negative = true;
    working = working.substring(0, working.length - 1).trim();
  } else if (working.startsWith('+')) {
    working = working.substring(1).trim();
  }

  // Collapse thermal OCR spaces around the decimal separator ("4. 99", "11 .25").
  working = working.replaceAllMapped(
    RegExp(r'\s*([.,])\s*'),
    (m) => m.group(1)!,
  );

  var hadRepair = false;
  if (repairOcrGlyphs) {
    final repaired = _repairOcrDigits(working);
    hadRepair = repaired != working;
    working = repaired;
  }

  // Treat trailing ",dd" as European decimal comma ("2,40" -> "2.40").
  if (RegExp(r'^\d+,\d{2}$').hasMatch(working)) {
    working = working.replaceAll(',', '.');
  } else {
    working = working.replaceAll(',', '');
  }

  final match = RegExp(r'^(\d+)(?:\.(\d{1,2}))?$').firstMatch(working);
  if (match == null) return (cents: null, hadOcrRepair: hadRepair);

  final whole = int.parse(match.group(1)!);
  final fracStr = match.group(2);
  final frac = fracStr == null
      ? 0
      : (fracStr.length == 1 ? int.parse(fracStr) * 10 : int.parse(fracStr));
  final cents = whole * 100 + frac;
  return (cents: negative ? -cents : cents, hadOcrRepair: hadRepair);
}

String _repairOcrDigits(String input) {
  final buf = StringBuffer();
  for (var i = 0; i < input.length; i++) {
    final ch = input[i];
    switch (ch) {
      case 'O':
      case 'o':
        buf.write('0');
      case 'l':
      case 'I':
      case '|':
        buf.write('1');
      case 'S':
      case 's':
        buf.write('5');
      case 'B':
        buf.write('8');
      default:
        buf.write(ch);
    }
  }
  return buf.toString();
}

/// One line item on a scanned receipt.
@immutable
class ReceiptLineItem {
  const ReceiptLineItem({
    required this.id,
    required this.description,
    this.quantity = 1.0,
    required this.unitPriceCents,
    required this.totalCents,
    this.category = ExpenseCategories.groceries,
    this.taxable = false,
  });

  final String id;
  final String description;
  final double quantity;
  final int unitPriceCents;
  final int totalCents;
  final String category;
  final bool taxable;

  ReceiptLineItem copyWith({
    String? id,
    String? description,
    double? quantity,
    int? unitPriceCents,
    int? totalCents,
    String? category,
    bool? taxable,
  }) {
    return ReceiptLineItem(
      id: id ?? this.id,
      description: description ?? this.description,
      quantity: quantity ?? this.quantity,
      unitPriceCents: unitPriceCents ?? this.unitPriceCents,
      totalCents: totalCents ?? this.totalCents,
      category: category ?? this.category,
      taxable: taxable ?? this.taxable,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'description': description,
        'quantity': quantity,
        'unitPriceCents': unitPriceCents,
        'totalCents': totalCents,
        'category': category,
        'taxable': taxable,
      };

  static ReceiptLineItem fromJson(Map<String, dynamic> json) {
    return ReceiptLineItem(
      id: json['id'] as String,
      description: json['description'] as String,
      quantity: (json['quantity'] as num?)?.toDouble() ?? 1.0,
      unitPriceCents: (json['unitPriceCents'] as num).toInt(),
      totalCents: (json['totalCents'] as num).toInt(),
      category: json['category'] as String? ?? ExpenseCategories.other,
      taxable: json['taxable'] as bool? ?? false,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ReceiptLineItem &&
        other.id == id &&
        other.description == description &&
        other.quantity == quantity &&
        other.unitPriceCents == unitPriceCents &&
        other.totalCents == totalCents &&
        other.category == category &&
        other.taxable == taxable;
  }

  @override
  int get hashCode => Object.hash(
        id,
        description,
        quantity,
        unitPriceCents,
        totalCents,
        category,
        taxable,
      );
}

/// Arithmetic verification of a receipt's line items, tax, tip, and total.
@immutable
class MathCheckResult {
  const MathCheckResult({
    required this.lineItemsSumCents,
    required this.taxCents,
    required this.tipCents,
    required this.recordedTotalCents,
  });

  final int lineItemsSumCents;
  final int taxCents;
  final int tipCents;
  final int recordedTotalCents;

  int get expectedTotalCents => lineItemsSumCents + taxCents + tipCents;

  /// Positive means the receipt total is higher than sum(lines)+tax+tip.
  /// Negative means line items + tax + tip exceed the receipt total.
  int get discrepancyCents => recordedTotalCents - expectedTotalCents;

  bool get isBalanced => discrepancyCents == 0;
}

/// A scanned receipt stored locally in OpenHearth Tally.
@immutable
class Receipt {
  const Receipt({
    required this.id,
    required this.merchant,
    required this.date,
    this.currency = r'$',
    required this.lineItems,
    required this.subtotalCents,
    required this.taxCents,
    this.tipCents = 0,
    required this.totalCents,
    this.paymentAccount = PaymentAccounts.creditCard,
    this.rawOcrText = '',
    this.imagePath,
    this.parseConfidence = 1.0,
    this.warnings = const [],
    this.exportedToGlean = false,
    this.exportedAt,
    required this.createdAt,
    this.deletedAt,
    this.isExample = false,
  });

  final String id;
  final String merchant;
  final DateTime date;
  final String currency;
  final List<ReceiptLineItem> lineItems;
  final int subtotalCents;
  final int taxCents;
  final int tipCents;
  final int totalCents;
  final String paymentAccount;
  final String rawOcrText;
  final String? imagePath;
  final double parseConfidence;
  final List<String> warnings;
  final bool exportedToGlean;
  final DateTime? exportedAt;
  final DateTime createdAt;
  final DateTime? deletedAt;
  final bool isExample;

  bool get isDeleted => deletedAt != null;

  /// True for tagged example receipts and legacy saved Trader Joe's sample
  /// receipts created before example tagging existed.
  bool get isExampleOrLegacySample =>
      isExample ||
      (merchant == "Trader Joe's" &&
          totalCents == 2719 &&
          rawOcrText.contains("TRADER JOE'S #142"));

  MathCheckResult get mathCheck {
    final sum = lineItems.fold<int>(0, (acc, item) => acc + item.totalCents);
    return MathCheckResult(
      lineItemsSumCents: sum,
      taxCents: taxCents,
      tipCents: tipCents,
      recordedTotalCents: totalCents,
    );
  }

  /// True when line items exist and sum(lines) + tax + tip != total.
  bool get hasMathDiscrepancy => lineItems.isNotEmpty && !mathCheck.isBalanced;

  /// Dominant category by total spend across line items.
  String get primaryCategory {
    if (lineItems.isEmpty) return ExpenseCategories.other;
    final totalsByCategory = <String, int>{};
    for (final item in lineItems) {
      totalsByCategory.update(
        item.category,
        (prev) => prev + item.totalCents,
        ifAbsent: () => item.totalCents,
      );
    }
    String best = ExpenseCategories.other;
    int bestAmount = -1 << 30;
    for (final entry in totalsByCategory.entries) {
      if (entry.value > bestAmount) {
        best = entry.key;
        bestAmount = entry.value;
      }
    }
    return best;
  }

  /// All distinct expense categories present on this receipt.
  Set<String> get categories => {
        for (final item in lineItems) item.category,
        if (lineItems.isEmpty) ExpenseCategories.other,
      };

  Receipt copyWith({
    String? id,
    String? merchant,
    DateTime? date,
    String? currency,
    List<ReceiptLineItem>? lineItems,
    int? subtotalCents,
    int? taxCents,
    int? tipCents,
    int? totalCents,
    String? paymentAccount,
    String? rawOcrText,
    String? imagePath,
    bool clearImagePath = false,
    double? parseConfidence,
    List<String>? warnings,
    bool? exportedToGlean,
    DateTime? exportedAt,
    bool clearExportedAt = false,
    DateTime? createdAt,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
    bool? isExample,
  }) {
    return Receipt(
      id: id ?? this.id,
      merchant: merchant ?? this.merchant,
      date: date ?? this.date,
      currency: currency ?? this.currency,
      lineItems: lineItems ?? this.lineItems,
      subtotalCents: subtotalCents ?? this.subtotalCents,
      taxCents: taxCents ?? this.taxCents,
      tipCents: tipCents ?? this.tipCents,
      totalCents: totalCents ?? this.totalCents,
      paymentAccount: paymentAccount ?? this.paymentAccount,
      rawOcrText: rawOcrText ?? this.rawOcrText,
      imagePath: clearImagePath ? null : (imagePath ?? this.imagePath),
      parseConfidence: parseConfidence ?? this.parseConfidence,
      warnings: warnings ?? this.warnings,
      exportedToGlean: exportedToGlean ?? this.exportedToGlean,
      exportedAt: clearExportedAt ? null : (exportedAt ?? this.exportedAt),
      createdAt: createdAt ?? this.createdAt,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
      isExample: isExample ?? this.isExample,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'merchant': merchant,
        'date': _isoDate(date),
        'currency': currency,
        'lineItems': [for (final item in lineItems) item.toJson()],
        'subtotalCents': subtotalCents,
        'taxCents': taxCents,
        'tipCents': tipCents,
        'totalCents': totalCents,
        'paymentAccount': paymentAccount,
        'rawOcrText': rawOcrText,
        'imagePath': imagePath,
        'parseConfidence': parseConfidence,
        'warnings': warnings,
        'exportedToGlean': exportedToGlean,
        'exportedAt': exportedAt?.toUtc().toIso8601String(),
        'createdAt': createdAt.toUtc().toIso8601String(),
        'deletedAt': deletedAt?.toUtc().toIso8601String(),
        'isExample': isExample,
      };

  static Receipt fromJson(Map<String, dynamic> json) {
    final rawItems = (json['lineItems'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(ReceiptLineItem.fromJson)
        .toList();
    final rawWarnings = (json['warnings'] as List<dynamic>? ?? const [])
        .whereType<String>()
        .toList();
    final dateStr = json['date'] as String? ?? '1970-01-01';
    final parsedDate = DateTime.tryParse(dateStr) ?? DateTime(1970, 1, 1);

    return Receipt(
      id: json['id'] as String,
      merchant: json['merchant'] as String,
      date: DateTime(parsedDate.year, parsedDate.month, parsedDate.day),
      currency: json['currency'] as String? ?? r'$',
      lineItems: rawItems,
      subtotalCents: (json['subtotalCents'] as num?)?.toInt() ?? 0,
      taxCents: (json['taxCents'] as num?)?.toInt() ?? 0,
      tipCents: (json['tipCents'] as num?)?.toInt() ?? 0,
      totalCents: (json['totalCents'] as num?)?.toInt() ?? 0,
      paymentAccount:
          json['paymentAccount'] as String? ?? PaymentAccounts.creditCard,
      rawOcrText: json['rawOcrText'] as String? ?? '',
      imagePath: json['imagePath'] as String?,
      parseConfidence: (json['parseConfidence'] as num?)?.toDouble() ?? 1.0,
      warnings: rawWarnings,
      exportedToGlean: json['exportedToGlean'] as bool? ?? false,
      exportedAt: _parseOptionalDateTime(json['exportedAt']),
      createdAt: _parseOptionalDateTime(json['createdAt']) ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      deletedAt: _parseOptionalDateTime(json['deletedAt']),
      isExample: json['isExample'] as bool? ?? false,
    );
  }

  static String _isoDate(DateTime d) {
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }

  static DateTime? _parseOptionalDateTime(Object? value) {
    if (value is! String || value.isEmpty) return null;
    return DateTime.tryParse(value)?.toUtc();
  }
}
