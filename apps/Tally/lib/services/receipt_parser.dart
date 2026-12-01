import '../models/receipt.dart';

/// Deterministic, strictly offline parser that turns raw thermal receipt OCR
/// text into a structured [Receipt] with inferred categories, tax/tip totals,
/// payment account, confidence score, and arithmetic mismatch diagnostics.
class ReceiptParser {
  ReceiptParser({
    DateTime Function()? clock,
    String Function()? idGenerator,
  })  : _clock = clock ?? DateTime.now,
        _idGenerator = idGenerator ?? _defaultIdGenerator;

  final DateTime Function() _clock;
  final String Function() _idGenerator;

  static int _idCounter = 0;

  static String _defaultIdGenerator() {
    _idCounter += 1;
    final ts = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    return 'rcpt-$ts-$_idCounter';
  }

  /// Parses [rawText] into a [Receipt].
  Receipt parse(
    String rawText, {
    String defaultPaymentAccount = PaymentAccounts.creditCard,
    String? imagePath,
    String? receiptId,
  }) {
    final normalized = rawText.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final rawLines = normalized
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();

    final warnings = <String>[];
    final now = _clock();

    if (rawLines.isEmpty) {
      warnings.add('Receipt text is empty.');
      return Receipt(
        id: receiptId ?? _idGenerator(),
        merchant: 'Unknown Merchant',
        date: DateTime(now.year, now.month, now.day),
        currency: r'$',
        lineItems: const [],
        subtotalCents: 0,
        taxCents: 0,
        tipCents: 0,
        totalCents: 0,
        paymentAccount: defaultPaymentAccount,
        rawOcrText: rawText,
        imagePath: imagePath,
        parseConfidence: 0.0,
        warnings: warnings,
        createdAt: now.toUtc(),
      );
    }

    final currency = _detectCurrency(normalized);
    final merchantResult = _extractMerchant(rawLines);
    final merchant = merchantResult.name;
    final dateResult = _extractDate(rawLines);
    final date = dateResult ?? DateTime(now.year, now.month, now.day);
    if (dateResult == null) {
      warnings.add('Receipt date not found; defaulted to today.');
    }

    final paymentAccount = _detectPaymentAccount(
      normalized,
      fallback: defaultPaymentAccount,
    );

    final merchantDefaultCategory = _inferCategoryFromMerchant(merchant);

    int? subtotalCents;
    int taxCents = 0;
    bool foundTax = false;
    int tipCents = 0;
    int? totalCents;

    final lineItems = <ReceiptLineItem>[];
    final repairedItemIndices = <int>{};
    var itemIndex = 0;

    // Track whether we have passed the summary/totals block so payment lines
    // like "VISA 42.10" or "CHANGE 7.90" never become line items.
    var inFooter = false;

    for (var i = 0; i < rawLines.length; i++) {
      final line = rawLines[i];

      if (_isDividerOrNoise(line)) continue;
      if (_isSavingsOrCountLine(line)) continue;

      // Summary keyword checks first.
      final summary = _parseSummaryLine(line);
      if (summary != null) {
        switch (summary.kind) {
          case _SummaryKind.subtotal:
            subtotalCents = summary.cents;
            inFooter = true;
          case _SummaryKind.tax:
            taxCents += summary.cents;
            foundTax = true;
            inFooter = true;
          case _SummaryKind.tip:
            tipCents += summary.cents;
            inFooter = true;
          case _SummaryKind.total:
            // Prefer the last explicit TOTAL line (e.g., TOTAL after TIP).
            totalCents = summary.cents;
            inFooter = true;
        }
        continue;
      }

      if (inFooter) {
        // After totals start, ignore payment/tender/change/loyalty lines.
        continue;
      }

      if (i == merchantResult.lineIndex) continue;
      if (_isHeaderMetadataLine(line)) continue;

      // Look ahead for multi-line weight/quantity pricing:
      //   HONEYCRISP APPLES
      //   1.50 lb @ $2.99/lb    4.49
      if (i + 1 < rawLines.length && !_endsWithPrice(line)) {
        final nextLine = rawLines[i + 1];
        final qtyPrice = _parseQuantityPriceLine(nextLine);
        if (qtyPrice != null && !_isHeaderMetadataLine(line)) {
          itemIndex += 1;
          final desc = _cleanDescription(line);
          if (desc.isNotEmpty) {
            lineItems.add(
              ReceiptLineItem(
                id: 'item-$itemIndex',
                description: desc,
                quantity: qtyPrice.quantity,
                unitPriceCents: qtyPrice.unitPriceCents,
                totalCents: qtyPrice.totalCents,
                category: inferCategory(
                  desc,
                  merchantFallback: merchantDefaultCategory,
                ),
                taxable: qtyPrice.taxable,
              ),
            );
            if (qtyPrice.hadOcrRepair) {
              repairedItemIndices.add(lineItems.length - 1);
            }
            i += 1; // Consume the quantity/price line.
            continue;
          }
        }
      }

      // Single-line item parsing.
      final parsedItem = _parseSingleLineItem(
        line,
        itemIndex: itemIndex + 1,
        merchantFallback: merchantDefaultCategory,
      );
      if (parsedItem != null) {
        itemIndex += 1;
        lineItems.add(parsedItem.item);
        if (parsedItem.hadOcrRepair) {
          repairedItemIndices.add(lineItems.length - 1);
        }
      }
    }

    var lineSum = lineItems.fold<int>(0, (acc, item) => acc + item.totalCents);

    // Exact-penny constraint check over OCR-repaired tokens only: if an
    // explicit subtotal exists and a single OCR-repaired item has a common
    // digit-confusion offset, reconcile without ever altering clean digits.
    if (subtotalCents != null &&
        lineSum != subtotalCents &&
        repairedItemIndices.isNotEmpty) {
      final delta = subtotalCents - lineSum;
      const validOffsets = {1, 2, 3, 5, 10, 20, 30, 50, 100, 200, 300, 500};
      if (validOffsets.contains(delta.abs())) {
        for (final idx in repairedItemIndices) {
          final candidate = lineItems[idx];
          final adjusted = candidate.totalCents + delta;
          if (adjusted > 0) {
            final unit = candidate.quantity > 0
                ? (adjusted / candidate.quantity).round()
                : adjusted;
            lineItems[idx] = candidate.copyWith(
              totalCents: adjusted,
              unitPriceCents: unit,
            );
            lineSum = lineItems.fold<int>(0, (acc, item) => acc + item.totalCents);
            break;
          }
        }
      }
    }

    final resolvedSubtotal = subtotalCents ?? lineSum;
    int resolvedTotal;
    bool totalWasExplicit = totalCents != null;
    if (totalCents != null) {
      resolvedTotal = totalCents;
    } else if (lineItems.isNotEmpty || resolvedSubtotal > 0) {
      resolvedTotal = resolvedSubtotal + taxCents + tipCents;
      warnings.add(
        'Total line not found; calculated ${formatCents(resolvedTotal, currency: currency)} from items, tax, and tip.',
      );
    } else {
      resolvedTotal = 0;
      warnings.add('Could not detect receipt total.');
    }

    if (lineItems.isEmpty) {
      warnings.add(
        'No individual line items detected; add splits manually before exporting if needed.',
      );
    } else {
      final expected = lineSum + taxCents + tipCents;
      final diff = resolvedTotal - expected;
      if (diff != 0) {
        warnings.add(
          'Math mismatch: line items (${formatCents(lineSum, currency: currency)}) + '
          'tax (${formatCents(taxCents, currency: currency)})'
          '${tipCents != 0 ? ' + tip (${formatCents(tipCents, currency: currency)})' : ''} '
          '= ${formatCents(expected, currency: currency)}, '
          'but receipt total is ${formatCents(resolvedTotal, currency: currency)} '
          '(difference ${formatCents(diff, currency: currency)}).',
        );
      }
    }

    // Score parse confidence deterministically.
    var confidence = 0.0;
    if (merchant != 'Unknown Merchant') confidence += 0.20;
    if (dateResult != null) confidence += 0.15;
    if (totalWasExplicit) confidence += 0.20;
    if (lineItems.isNotEmpty) confidence += 0.25;
    if (lineItems.isNotEmpty &&
        (lineSum + taxCents + tipCents) == resolvedTotal) {
      confidence += 0.20;
    } else if (foundTax || subtotalCents != null) {
      confidence += 0.05;
    }
    confidence = confidence.clamp(0.0, 1.0);

    return Receipt(
      id: receiptId ?? _idGenerator(),
      merchant: merchant,
      date: date,
      currency: currency,
      lineItems: lineItems,
      subtotalCents: resolvedSubtotal,
      taxCents: taxCents,
      tipCents: tipCents,
      totalCents: resolvedTotal,
      paymentAccount: paymentAccount,
      rawOcrText: rawText,
      imagePath: imagePath,
      parseConfidence: double.parse(confidence.toStringAsFixed(2)),
      warnings: warnings,
      createdAt: now.toUtc(),
    );
  }

  /// Infers a Glean expense account from a line item description and optional
  /// merchant-level fallback.
  static String inferCategory(
    String description, {
    String? merchantFallback,
  }) {
    final lower = description.toLowerCase();

    if (_matchesAny(lower, _pharmacyKeywords)) {
      return ExpenseCategories.pharmacy;
    }
    if (_matchesAny(lower, _householdKeywords)) {
      return ExpenseCategories.household;
    }
    if (_matchesAny(lower, _fuelKeywords)) {
      return ExpenseCategories.fuel;
    }
    if (_matchesAny(lower, _hardwareKeywords)) {
      return ExpenseCategories.hardware;
    }
    if (_matchesAny(lower, _diningKeywords)) {
      return ExpenseCategories.dining;
    }
    if (_matchesAny(lower, _groceryKeywords)) {
      return ExpenseCategories.groceries;
    }
    if (_matchesAny(lower, _personalKeywords)) {
      return ExpenseCategories.personal;
    }

    return merchantFallback ?? ExpenseCategories.other;
  }

  static String? _inferCategoryFromMerchant(String merchant) {
    final lower = merchant.toLowerCase();
    if (_matchesAny(lower, const [
      'walgreens',
      'cvs',
      'rite aid',
      'pharmacy',
      'apothecary',
      'drugstore',
      'boots',
    ])) {
      return ExpenseCategories.pharmacy;
    }
    if (_matchesAny(lower, const [
      'trader joe',
      'whole foods',
      'kroger',
      'safeway',
      'aldi',
      'lidl',
      'publix',
      'wegmans',
      'sprouts',
      'market',
      'grocery',
      'grocer',
      'costco',
      'heb',
      'meijer',
      'winco',
      'food lion',
    ])) {
      return ExpenseCategories.groceries;
    }
    if (_matchesAny(lower, const [
      'cafe',
      'coffee',
      'bistro',
      'grill',
      'pizza',
      'kitchen',
      'diner',
      'bakery',
      'taqueria',
      'sushi',
      'ramen',
      'restaurant',
      'tavern',
      'pub',
      'bar',
      'burger',
      'noodle',
      'roasters',
    ])) {
      return ExpenseCategories.dining;
    }
    if (_matchesAny(lower, const [
      'shell',
      'chevron',
      'exxon',
      'mobil',
      'bp ',
      'texaco',
      'sunoco',
      'valero',
      'speedway',
      'fuel',
      'gas',
    ])) {
      return ExpenseCategories.fuel;
    }
    if (_matchesAny(lower, const [
      'home depot',
      'lowe',
      'ace hardware',
      'hardware',
      'menards',
      'lumber',
    ])) {
      return ExpenseCategories.hardware;
    }
    return null;
  }

  static String _detectCurrency(String text) {
    if (text.contains('€') || RegExp(r'\bEUR\b').hasMatch(text)) {
      return '€';
    }
    if (text.contains('£') || RegExp(r'\bGBP\b').hasMatch(text)) {
      return '£';
    }
    if (RegExp(r'\bCAD\b').hasMatch(text)) {
      return 'CAD';
    }
    return r'$';
  }

  static String _detectPaymentAccount(
    String text, {
    required String fallback,
  }) {
    final upper = text.toUpperCase();
    if (RegExp(r'\b(VISA|MASTERCARD|AMEX|DISCOVER|CREDIT\s+CARD|CREDIT\s+TENDER)\b')
        .hasMatch(upper)) {
      return PaymentAccounts.creditCard;
    }
    if (RegExp(r'\b(DEBIT\s+CARD|DEBIT\s+TENDER|CHECKING|INTERAC)\b')
        .hasMatch(upper)) {
      return PaymentAccounts.checking;
    }
    if (RegExp(r'\b(CASH\s+TENDER|CASH\s+PAID|CHANGE\s+DUE|^CASH\s+[\$€£]?\d)',
            multiLine: true)
        .hasMatch(upper)) {
      return PaymentAccounts.cash;
    }
    return fallback;
  }

  static ({String name, int lineIndex}) _extractMerchant(List<String> lines) {
    final scanLimit = lines.length < 6 ? lines.length : 6;
    for (var i = 0; i < scanLimit; i++) {
      final raw = lines[i];
      if (_isDividerOrNoise(raw)) continue;
      if (_isHeaderMetadataLine(raw)) continue;
      if (_endsWithPrice(raw)) continue;
      if (_extractDateFromLine(raw) != null &&
          raw.replaceAll(RegExp(r'[\d/\-:\sAPMapm]'), '').length < 3) {
        continue;
      }

      // Clean store number suffixes like "TRADER JOE'S #142" or "WALGREENS STORE 04219".
      var cleaned = raw
          .replaceAll(RegExp(r'^[*=\-#\s]+|[*=\-#\s]+$'), '')
          .replaceFirst(RegExp(r'^WELCOME\s+TO\s+', caseSensitive: false), '')
          .replaceAll(
            RegExp(r'\s*(?:STORE|STR|LOC|UNIT)?\s*#\s*\d+.*$',
                caseSensitive: false),
            '',
          )
          .replaceAll(RegExp(r'\s{2,}'), ' ')
          .trim();

      if (cleaned.length < 2) continue;
      if (RegExp(r'^\d+$').hasMatch(cleaned)) continue;

      return (name: _smartTitleCase(cleaned), lineIndex: i);
    }
    return (name: 'Unknown Merchant', lineIndex: -1);
  }

  static DateTime? _extractDate(List<String> lines) {
    for (final line in lines) {
      final found = _extractDateFromLine(line);
      if (found != null) return found;
    }
    return null;
  }

  static DateTime? _extractDateFromLine(String line) {
    // 1. ISO YYYY-MM-DD or YYYY/MM/DD
    final iso = RegExp(r'\b(20\d{2})[-/](0?[1-9]|1[0-2])[-/](0?[1-9]|[12]\d|3[01])\b')
        .firstMatch(line);
    if (iso != null) {
      return _safeDate(
        int.parse(iso.group(1)!),
        int.parse(iso.group(2)!),
        int.parse(iso.group(3)!),
      );
    }

    // 2. Named month: "Nov 14, 2026" or "14 Nov 2026"
    const months = {
      'jan': 1,
      'feb': 2,
      'mar': 3,
      'apr': 4,
      'may': 5,
      'jun': 6,
      'jul': 7,
      'aug': 8,
      'sep': 9,
      'oct': 10,
      'nov': 11,
      'dec': 12,
    };

    final mdyNamed = RegExp(
      r'\b(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.?\s+(\d{1,2}),?\s+(20\d{2})\b',
      caseSensitive: false,
    ).firstMatch(line);
    if (mdyNamed != null) {
      final month = months[mdyNamed.group(1)!.toLowerCase().substring(0, 3)]!;
      final day = int.parse(mdyNamed.group(2)!);
      final year = int.parse(mdyNamed.group(3)!);
      return _safeDate(year, month, day);
    }

    final dmyNamed = RegExp(
      r'\b(\d{1,2})\s+(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.?,?\s+(20\d{2})\b',
      caseSensitive: false,
    ).firstMatch(line);
    if (dmyNamed != null) {
      final day = int.parse(dmyNamed.group(1)!);
      final month = months[dmyNamed.group(2)!.toLowerCase().substring(0, 3)]!;
      final year = int.parse(dmyNamed.group(3)!);
      return _safeDate(year, month, day);
    }

    // 3. Numeric MM/DD/YYYY or MM/DD/YY (or DD/MM/YYYY if first > 12).
    final numeric = RegExp(r'\b(\d{1,2})[/-](\d{1,2})[/-](20\d{2}|\d{2})\b')
        .firstMatch(line);
    if (numeric != null) {
      final a = int.parse(numeric.group(1)!);
      final b = int.parse(numeric.group(2)!);
      var year = int.parse(numeric.group(3)!);
      if (year < 100) year += 2000;
      if (a > 12 && b <= 12) {
        return _safeDate(year, b, a);
      }
      if (a >= 1 && a <= 12 && b >= 1 && b <= 31) {
        return _safeDate(year, a, b);
      }
    }

    return null;
  }

  static DateTime? _safeDate(int year, int month, int day) {
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    final dt = DateTime(year, month, day);
    if (dt.year != year || dt.month != month || dt.day != day) return null;
    return dt;
  }

  static final RegExp _fuzzyPriceTailRe = RegExp(
    r'(?:^|\s)(\(?-?[\$€£]?\s*[0-9OolI|SB]{1,6}(?:,[0-9OolI|SB]{3})*\s*[.,]\s*[0-9OolI|SB]{2}(?:-|CR)?\)?)\s*([A-Z*]{0,2})$',
    caseSensitive: false,
  );

  static String _normalizeSummaryKeyword(String rawLabel) {
    var u = rawLabel.toUpperCase();
    u = u.replaceAll(RegExp(r'\bSUB[\s-]?T[0O]TAL\b'), 'SUBTOTAL');
    u = u.replaceAll(RegExp(r'\bGRAND\s+T[0O]TAL\b'), 'GRAND TOTAL');
    u = u.replaceAll(RegExp(r'\bT[0O]TAL\b'), 'TOTAL');
    return u.replaceAll(RegExp(r'[:\s]+$'), '').trim();
  }

  static _SummaryMatch? _parseSummaryLine(String line) {
    // Never confuse savings, item counts, or suggested tip guides with totals.
    if (_isSavingsOrCountLine(line)) return null;

    final priceMatch = _fuzzyPriceTailRe.firstMatch(line);
    if (priceMatch == null) return null;

    final parsed = parseFuzzyOcrDecimalToCents(priceMatch.group(1)!);
    final cents = parsed.cents;
    if (cents == null) return null;

    final labelPart = _normalizeSummaryKeyword(
      line.substring(0, priceMatch.start),
    );
    if (labelPart.isEmpty) return null;

    if (RegExp(r'\b(SUB[\s-]?TOTAL|MERCHANDISE\s+TOTAL|NET\s+TOTAL|ITEMS?\s+TOTAL)\b')
        .hasMatch(labelPart)) {
      return _SummaryMatch(_SummaryKind.subtotal, cents);
    }

    if (RegExp(
          r'\b(SALES\s+TAX|STATE\s+TAX|CITY\s+TAX|LOCAL\s+TAX|COUNTY\s+TAX|FOOD\s+TAX|NON-FOOD\s+TAX|GST|HST|PST|VAT|TAX(?:\s*\d+)?(?:\s*\(?[\d.]+%\)?)?)\b',
        ).hasMatch(labelPart) &&
        !labelPart.contains('PRE-TAX') &&
        !labelPart.contains('BEFORE TAX')) {
      return _SummaryMatch(_SummaryKind.tax, cents);
    }

    if (RegExp(r'\b(ADDL\s+TIP|AUTO\s+GRATUITY|GRATUITY|SERVICE\s+CHARGE|TIP)\b')
        .hasMatch(labelPart)) {
      return _SummaryMatch(_SummaryKind.tip, cents);
    }

    if (RegExp(
      r'^(GRAND\s+)?TOTAL(\s+DUE|\s+USD|\s+CAD|\s+EUR|\s+GBP|\s+SALE|\s+AMOUNT)?$|\b(BALANCE\s+DUE|AMOUNT\s+DUE|AMOUNT\s+CHARGED|ORDER\s+TOTAL|TOTAL\s+DUE|TOTAL\s+TO\s+PAY|TOTAL\s+SALE)\b',
    ).hasMatch(labelPart)) {
      return _SummaryMatch(_SummaryKind.total, cents);
    }

    return null;
  }

  static _QtyPriceLine? _parseQuantityPriceLine(String line) {
    // Examples:
    //   "1.50 lb @ $2.99/lb    4.49"
    //   "2 @ 3.50              7.00 T"
    //   "3.502 gal @ $3.899/gal 13.65"
    final match = RegExp(
      r'^([0-9OolI]+(?:\.[0-9OolI]+)?)\s*(?:lb|lbs|kg|oz|ea|gal|gals|x)?\s*(?:@|x)\s*[\$€£]?\s*([0-9OolI]+\.[0-9OolI]{2,3})(?:/[a-zA-Z]+)?\s+[\$€£]?\s*([0-9OolI|SB]+\s*[.,]\s*[0-9OolI|SB]{2})\s*([A-Z*]{0,2})$',
      caseSensitive: false,
    ).firstMatch(line);
    if (match == null) return null;

    final qty = double.tryParse(match.group(1)!) ?? 1.0;
    final unitRaw = match.group(2)!;
    final unitDouble = double.tryParse(unitRaw);
    final unitCents = unitDouble != null
        ? (unitDouble * 100.0).round()
        : parseFuzzyOcrDecimalToCents(unitRaw).cents;
    final totalParsed = parseFuzzyOcrDecimalToCents(match.group(3)!);
    final totalCents = totalParsed.cents;
    if (unitCents == null || totalCents == null) return null;

    final flag = (match.group(4) ?? '').toUpperCase();
    final taxable = flag.contains('T');
    return _QtyPriceLine(
      quantity: qty,
      unitPriceCents: unitCents,
      totalCents: totalCents,
      taxable: taxable,
      hadOcrRepair: totalParsed.hadOcrRepair,
    );
  }

  static ({ReceiptLineItem item, bool hadOcrRepair})? _parseSingleLineItem(
    String line, {
    required int itemIndex,
    String? merchantFallback,
  }) {
    // Match trailing price with optional negative sign, CR credit, parentheses,
    // comma decimal, split thermal space, OCR glyph confusion, or tax code.
    final priceMatch = _fuzzyPriceTailRe.firstMatch(line);
    if (priceMatch == null) return null;

    final parsed = parseFuzzyOcrDecimalToCents(priceMatch.group(1)!);
    final cents = parsed.cents;
    if (cents == null) return null;

    final flag = (priceMatch.group(2) ?? '').toUpperCase();
    final taxable = flag == 'T' || flag == 'TX' || flag == 'TF';

    var descPart = line.substring(0, priceMatch.start).trim();
    if (descPart.isEmpty) return null;

    // Skip payment / tender / change lines if they somehow appear early.
    if (RegExp(
      r'^(VISA|MASTERCARD|MC|AMEX|DISCOVER|DEBIT|CREDIT|CASH|CHANGE|TENDERED|PAYMENT|BALANCE|AUTH|APPROVAL|CARD|ACCOUNT|AID|TC|TVR)\b',
      caseSensitive: false,
    ).hasMatch(descPart)) {
      return null;
    }

    // Parse leading quantity patterns: "2 x COFFEE", "3x EGGS", "2 @ 1.50 AVOCADO", "2 AVOCADOS"
    var quantity = 1.0;
    var unitPriceCents = cents;

    final qtyAtPrice = RegExp(
      r'^(\d+(?:\.\d+)?)\s*@\s*[\$€£]?(\d+\.\d{2})\s+(.+)$',
    ).firstMatch(descPart);
    if (qtyAtPrice != null) {
      quantity = double.tryParse(qtyAtPrice.group(1)!) ?? 1.0;
      unitPriceCents = parseDecimalToCents(qtyAtPrice.group(2)!) ?? cents;
      descPart = qtyAtPrice.group(3)!.trim();
    } else {
      final qtyX = RegExp(
        r'^(\d+(?:\.\d+)?)\s*[xX]\s+(.+)$',
      ).firstMatch(descPart);
      if (qtyX != null) {
        quantity = double.tryParse(qtyX.group(1)!) ?? 1.0;
        descPart = qtyX.group(2)!.trim();
        if (quantity > 0) {
          unitPriceCents = (cents / quantity).round();
        }
      } else {
        final leadingInt = RegExp(r'^([1-9]\d?)\s+([A-Za-z].+)$')
            .firstMatch(descPart);
        if (leadingInt != null) {
          final parsedQty = int.parse(leadingInt.group(1)!);
          // Avoid treating store SKU numbers, sizes ("12 OZ"), or promos ("2 FOR $5") as quantity.
          final remainder = leadingInt.group(2)!;
          if (!RegExp(r'^(oz|lb|lbs|pk|ct|pack|fl|ml|l|g|kg|gal|qt|pt|for)\b',
                  caseSensitive: false)
              .hasMatch(remainder)) {
            quantity = parsedQty.toDouble();
            descPart = remainder.trim();
            if (quantity > 0) {
              unitPriceCents = (cents / quantity).round();
            }
          }
        }
      }
    }

    final cleanedDesc = _cleanDescription(descPart);
    if (cleanedDesc.isEmpty) return null;

    final category = inferCategory(
      cleanedDesc,
      merchantFallback: merchantFallback,
    );

    return (
      item: ReceiptLineItem(
        id: 'item-$itemIndex',
        description: cleanedDesc,
        quantity: quantity,
        unitPriceCents: unitPriceCents,
        totalCents: cents,
        category: category,
        taxable: taxable,
      ),
      hadOcrRepair: parsed.hadOcrRepair,
    );
  }

  static bool _endsWithPrice(String line) {
    return _fuzzyPriceTailRe.hasMatch(line);
  }

  static bool _isDividerOrNoise(String line) {
    if (RegExp(r'^[\-=*_~.#\s]+$').hasMatch(line)) return true;
    if (line.length <= 1) return true;
    return false;
  }

  static bool _isSavingsOrCountLine(String line) {
    final upper = line.toUpperCase();
    return RegExp(
      r'\b(YOU\s+SAVED|TOTAL\s+SAVINGS|MEMBER\s+SAVINGS|ITEMS?\s+SOLD|ITEM\s+COUNT|NUMBER\s+OF\s+ITEMS|POINTS\s+EARNED|SUGGESTED\s+TIP|TIP\s+GUIDE|RECOMMENDED\s+TIP)\b',
    ).hasMatch(upper);
  }

  static bool _isHeaderMetadataLine(String line) {
    final upper = line.toUpperCase();
    // Phone numbers, URLs, store addresses, cashier/register/receipt IDs.
    if (RegExp(r'\b(TEL|PHONE|PH|FAX|WWW\.|HTTP|HTTPS|\.COM|\.ORG)\b')
        .hasMatch(upper)) {
      return true;
    }
    if (RegExp(r'^\(?\d{3}\)?[\s.-]\d{3}[\s.-]\d{4}\b').hasMatch(line)) {
      return true;
    }
    if (RegExp(
      r'^\d{1,5}\s+[A-Z0-9\s.]+\b(ST|STREET|AVE|AVENUE|BLVD|RD|ROAD|DR|DRIVE|LN|LANE|WAY|HWY|PKWY|PLAZA|SQ|SQUARE)\b',
    ).hasMatch(upper)) {
      return true;
    }
    if (RegExp(r'^[A-Z\s]+,\s*[A-Z]{2}\s+\d{5}(?:-\d{4})?$').hasMatch(upper)) {
      return true;
    }
    if (RegExp(
      r'^(CASHIER|REGISTER|REG|TERM|TERMINAL|LANE|SERVER|TABLE|CHECK|ORDER|INVOICE|RECEIPT|TRANS|TXN|REF|STORE|DATE|TIME|THANK\s+YOU|OPEN\s+DAILY|HOURS|QTY\s+ITEM|DESCRIPTION\s+PRICE)\b',
    ).hasMatch(upper)) {
      return true;
    }
    if (RegExp(r'^X{4,}[-*\s]*\d{4}$').hasMatch(upper)) return true;
    return false;
  }

  static String _cleanDescription(String raw) {
    // Strip leading SKU/UPC barcode codes (5+ digits followed by space).
    var s = raw.replaceFirst(RegExp(r'^\d{5,}\s+'), '');
    // Strip trailing dots/leaders used on some receipts ("Milk ...... 3.99").
    s = s.replaceAll(RegExp(r'[.·]{2,}\s*$'), '');
    s = s.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
    if (s.isEmpty) return '';
    return _smartTitleCase(s);
  }

  static String _smartTitleCase(String input) {
    // Only normalize ALL-CAPS strings; preserve mixed-case input as-is.
    final letters = input.replaceAll(RegExp(r'[^A-Za-z]'), '');
    final isAllCaps = letters.isNotEmpty && letters == letters.toUpperCase();
    if (!isAllCaps) return input;

    const smallWords = {'of', 'and', 'in', 'on', 'at', 'to', 'for', 'the'};
    final words = input.split(' ');
    final result = <String>[];
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      if (w.isEmpty) continue;
      final lower = w.toLowerCase();
      if (i > 0 && smallWords.contains(lower)) {
        result.add(lower);
      } else if (lower.length <= 2 && RegExp(r'^[a-z]+$').hasMatch(lower) && i > 0) {
        result.add(lower);
      } else {
        result.add(lower[0].toUpperCase() + lower.substring(1));
      }
    }
    return result.join(' ');
  }

  static bool _matchesAny(String haystack, List<String> needles) {
    for (final needle in needles) {
      if (haystack.contains(needle)) return true;
    }
    return false;
  }

  static const _pharmacyKeywords = [
    'tylenol',
    'ibuprofen',
    'advil',
    'aspirin',
    'acetaminophen',
    'bandage',
    'band-aid',
    'vitamin',
    'prescription',
    'rx ',
    'allergy',
    'zyrtec',
    'claritin',
    'cough',
    'cold ',
    'flu ',
    'medicine',
    'ointment',
    'thermometer',
    'antiseptic',
    'first aid',
    'lozenge',
    'melatonin',
    'probiotic',
    'eye drops',
    'saline',
    'pharmacy',
  ];

  static const _householdKeywords = [
    'paper towel',
    'toilet paper',
    'bath tissue',
    'facial tissue',
    'kleenex',
    'detergent',
    'dish soap',
    'dishwash',
    'laundry',
    'sponge',
    'trash bag',
    'garbage bag',
    'aluminum foil',
    'plastic wrap',
    'parchment',
    'ziploc',
    'bleach',
    'cleaner',
    'disinfect',
    'lightbulb',
    'light bulb',
    'battery',
    'batteries',
    'candle',
    'napkin',
    'broom',
    'mop',
    'filter',
  ];

  static const _fuelKeywords = [
    'unleaded',
    'diesel',
    'gasoline',
    'regular fuel',
    'premium fuel',
    'pump ',
    'gal @',
  ];

  static const _hardwareKeywords = [
    'screw',
    'nail',
    'paint',
    'primer',
    'lumber',
    'plywood',
    'drill',
    'wrench',
    'hammer',
    'sandpaper',
    'caulk',
    'mulch',
    'potting soil',
    'pvc',
    'duct tape',
    'extension cord',
  ];

  static const _diningKeywords = [
    'latte',
    'espresso',
    'cappuccino',
    'americano',
    'macchiato',
    'cold brew',
    'croissant',
    'burger',
    'cheeseburger',
    'pizza',
    'taco',
    'burrito',
    'quesadilla',
    'sandwich',
    'panini',
    'fries',
    'entree',
    'appetizer',
    'sushi',
    'ramen',
    'pho',
    'pad thai',
    'biryani',
    'cocktail',
    'draft beer',
    'house wine',
    'brunch',
    'omelette',
    'pancake',
    'waffle',
  ];

  static const _groceryKeywords = [
    'milk',
    'bread',
    'sourdough',
    'egg',
    'banana',
    'apple',
    'orange',
    'berry',
    'berries',
    'grape',
    'lemon',
    'lime',
    'avocado',
    'spinach',
    'lettuce',
    'kale',
    'tomato',
    'onion',
    'garlic',
    'potato',
    'carrot',
    'broccoli',
    'pepper',
    'chicken',
    'beef',
    'pork',
    'turkey',
    'salmon',
    'tuna',
    'shrimp',
    'cheese',
    'yogurt',
    'butter',
    'cream',
    'coffee',
    'tea',
    'pasta',
    'rice',
    'oats',
    'oatmeal',
    'cereal',
    'flour',
    'sugar',
    'honey',
    'olive oil',
    'vinegar',
    'beans',
    'lentil',
    'almond',
    'walnut',
    'peanut',
    'juice',
    'sparkling water',
    'organic',
    'produce',
    'deli',
    'bakery',
    'bagel',
    'tortilla',
    'hummus',
    'salsa',
    'soup',
    'broth',
    'chocolate',
    'crackers',
  ];

  static const _personalKeywords = [
    'shampoo',
    'conditioner',
    'toothpaste',
    'toothbrush',
    'floss',
    'deodorant',
    'lotion',
    'sunscreen',
    'razor',
    'soap',
    'body wash',
    'lip balm',
  ];
}

enum _SummaryKind { subtotal, tax, tip, total }

class _SummaryMatch {
  const _SummaryMatch(this.kind, this.cents);

  final _SummaryKind kind;
  final int cents;
}

class _QtyPriceLine {
  const _QtyPriceLine({
    required this.quantity,
    required this.unitPriceCents,
    required this.totalCents,
    required this.taxable,
    this.hadOcrRepair = false,
  });

  final double quantity;
  final int unitPriceCents;
  final int totalCents;
  final bool taxable;
  final bool hadOcrRepair;
}
