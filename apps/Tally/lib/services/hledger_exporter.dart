import 'package:flutter/foundation.dart';

import '../models/receipt.dart';

/// A single double-entry posting produced by [HledgerExporter.buildBalancedPostings].
@immutable
class HledgerPosting {
  const HledgerPosting({
    required this.account,
    required this.amountCents,
    this.comment,
  });

  final String account;
  final int amountCents;
  final String? comment;

  /// Canonical JSON map shape expected by `HledgerCrdtStore` `glean.tx` ops.
  Map<String, Object?> toCourierMap() => {
        'account': account,
        'amount_cents': amountCents,
      };

  @override
  bool operator ==(Object other) {
    return other is HledgerPosting &&
        other.account == account &&
        other.amountCents == amountCents &&
        other.comment == comment;
  }

  @override
  int get hashCode => Object.hash(account, amountCents, comment);
}

/// Configuration options for Glean / hledger `.journal` output.
class HledgerExportOptions {
  const HledgerExportOptions({
    this.allocateTaxProportionally = true,
    this.includeItemizedComments = true,
    this.statusMarker = '*',
  });

  /// When true, sales tax is distributed proportionally across expense
  /// categories using exact largest-remainder cent allocation so the sum of
  /// allocated tax cents equals [Receipt.taxCents] exactly.
  /// When false, tax is emitted as its own `expenses:taxes:sales` posting.
  final bool allocateTaxProportionally;

  /// Appends item names in a `;` comment on each category posting.
  final bool includeItemizedComments;

  /// hledger transaction status marker: `*` (cleared), `!` (pending), or `""`.
  final String statusMarker;
}

/// Result of parsing and verifying an hledger journal string.
class HledgerVerificationResult {
  const HledgerVerificationResult({
    required this.transactionCount,
    required this.errors,
  });

  final int transactionCount;
  final List<String> errors;

  bool get isValid => errors.isEmpty && transactionCount > 0;
}

/// Deterministic plain-text hledger / Glean `.journal` exporter.
///
/// Guarantees double-entry balance to the exact cent: every exported
/// transaction's postings sum to 0 cents.
class HledgerExporter {
  const HledgerExporter({
    this.options = const HledgerExportOptions(),
  });

  final HledgerExportOptions options;

  /// Exports a single [Receipt] as a valid hledger transaction block.
  String exportReceipt(Receipt receipt) {
    final buf = StringBuffer();
    final dateStr = _formatIsoDate(receipt.date);
    final marker =
        options.statusMarker.isEmpty ? '' : '${options.statusMarker} ';
    final payee = _sanitizePayee(receipt.merchant);
    final shortId = receipt.id.replaceAll(RegExp(r'[\r\n,;]'), '');

    buf.writeln('$dateStr $marker$payee  ; tally-id:$shortId, source:tally');

    final postings = buildBalancedPostings(receipt, options: options);
    for (final posting in postings) {
      final amountStr =
          formatCents(posting.amountCents, currency: receipt.currency);
      final paddedAccount = posting.account.padRight(34);
      final alignedAmount = amountStr.padLeft(12);
      if (posting.comment != null && posting.comment!.isNotEmpty) {
        buf.writeln('    $paddedAccount$alignedAmount  ; ${posting.comment}');
      } else {
        buf.writeln('    $paddedAccount$alignedAmount');
      }
    }

    return buf.toString();
  }

  /// Exports multiple receipts as a deterministic, chronologically sorted
  /// `.journal` document suitable for direct inclusion in Glean.
  String exportBatch(List<Receipt> receipts) {
    final active = receipts.where((r) => !r.isDeleted).toList()
      ..sort((a, b) {
        final cmp = a.date.compareTo(b.date);
        if (cmp != 0) return cmp;
        return a.id.compareTo(b.id);
      });

    final buf = StringBuffer();
    buf.writeln('; OpenHearth Tally Receipt Scanner - Glean hledger export');
    buf.writeln('; Entries: ${active.length}');
    buf.writeln();

    for (var i = 0; i < active.length; i++) {
      buf.write(exportReceipt(active[i]));
      if (i + 1 < active.length) {
        buf.writeln();
      }
    }

    return buf.toString();
  }

  /// Canonical balanced posting builder shared by plain-text `.journal` export
  /// and encrypted Courier CRDT bundle export.
  ///
  /// Guarantees that the sum of all returned [HledgerPosting.amountCents]
  /// equals exact 0 cents.
  static List<HledgerPosting> buildBalancedPostings(
    Receipt receipt, {
    HledgerExportOptions options = const HledgerExportOptions(),
  }) {
    final postings = <HledgerPosting>[];

    // Edge case: receipt has no itemized lines, only a total.
    if (receipt.lineItems.isEmpty) {
      final category = receipt.primaryCategory;
      final base = receipt.totalCents - receipt.taxCents - receipt.tipCents;
      if (!options.allocateTaxProportionally && receipt.taxCents != 0) {
        if (base != 0) {
          postings.add(HledgerPosting(account: category, amountCents: base));
        }
        postings.add(
          HledgerPosting(
            account: ExpenseCategories.salesTax,
            amountCents: receipt.taxCents,
            comment: 'sales tax',
          ),
        );
        if (receipt.tipCents != 0) {
          postings.add(
            HledgerPosting(
              account: category,
              amountCents: receipt.tipCents,
              comment: 'tip',
            ),
          );
        }
      } else {
        postings.add(
          HledgerPosting(account: category, amountCents: receipt.totalCents),
        );
      }
      postings.add(
        HledgerPosting(
          account: receipt.paymentAccount,
          amountCents: -receipt.totalCents,
        ),
      );
      return postings;
    }

    // Group line items deterministically by category in sorted order.
    final centsByCategory = <String, int>{};
    final itemsByCategory = <String, List<String>>{};
    for (final item in receipt.lineItems) {
      centsByCategory.update(
        item.category,
        (prev) => prev + item.totalCents,
        ifAbsent: () => item.totalCents,
      );
      itemsByCategory
          .putIfAbsent(item.category, () => <String>[])
          .add(item.description);
    }

    final sortedCategories = centsByCategory.keys.toList()..sort();

    // Allocate tax proportionally across positive-sum categories using
    // Hamilton / largest-remainder method so allocated tax sums to exact taxCents.
    final taxAllocation = options.allocateTaxProportionally &&
            receipt.taxCents != 0
        ? _allocateProportionally(receipt.taxCents, centsByCategory, sortedCategories)
        : const <String, int>{};

    var runningDebits = 0;

    for (final category in sortedCategories) {
      final baseCents = centsByCategory[category]!;
      final taxShare = taxAllocation[category] ?? 0;
      final combined = baseCents + taxShare;
      runningDebits += combined;

      final commentParts = <String>[];
      if (options.includeItemizedComments) {
        final names = itemsByCategory[category] ?? const [];
        if (names.isNotEmpty) {
          final preview = names.length <= 4
              ? names.join(', ')
              : '${names.take(4).join(', ')} (+${names.length - 4} more)';
          commentParts.add(_sanitizeComment(preview));
        }
      }
      if (taxShare != 0) {
        commentParts.add(
          'incl. ${formatCents(taxShare, currency: receipt.currency)} tax',
        );
      }

      postings.add(
        HledgerPosting(
          account: category,
          amountCents: combined,
          comment: commentParts.isEmpty ? null : commentParts.join('; '),
        ),
      );
    }

    // Separate tax posting if proportional allocation is off.
    if (!options.allocateTaxProportionally && receipt.taxCents != 0) {
      runningDebits += receipt.taxCents;
      postings.add(
        HledgerPosting(
          account: ExpenseCategories.salesTax,
          amountCents: receipt.taxCents,
          comment: 'sales tax',
        ),
      );
    }

    // Tip posting (attributed to dominant category, typically expenses:dining).
    if (receipt.tipCents != 0) {
      runningDebits += receipt.tipCents;
      postings.add(
        HledgerPosting(
          account: receipt.primaryCategory,
          amountCents: receipt.tipCents,
          comment: 'tip',
        ),
      );
    }

    // If the receipt has an unresolved math discrepancy between sum(lines)+tax+tip
    // and totalCents, emit an explicit unitemized balancing line so hledger never
    // rejects the journal and the user can immediately spot the difference.
    final discrepancy = receipt.totalCents - runningDebits;
    if (discrepancy != 0) {
      runningDebits += discrepancy;
      postings.add(
        HledgerPosting(
          account: ExpenseCategories.unitemized,
          amountCents: discrepancy,
          comment: 'math discrepancy adjustment',
        ),
      );
    }

    // Balancing credit posting on the payment account.
    postings.add(
      HledgerPosting(
        account: receipt.paymentAccount,
        amountCents: -runningDebits,
      ),
    );
    return postings;
  }

  /// Largest-remainder proportional allocation of [totalToAllocate] across
  /// [orderedKeys] weighted by positive values in [weights].
  static Map<String, int> _allocateProportionally(
    int totalToAllocate,
    Map<String, int> weights,
    List<String> orderedKeys,
  ) {
    final eligible = [
      for (final k in orderedKeys)
        if ((weights[k] ?? 0) > 0) k,
    ];
    if (eligible.isEmpty) {
      // Fallback: put all tax on the first category.
      return orderedKeys.isEmpty ? const {} : {orderedKeys.first: totalToAllocate};
    }

    final totalWeight =
        eligible.fold<int>(0, (acc, k) => acc + (weights[k] ?? 0));
    if (totalWeight <= 0) {
      return {eligible.first: totalToAllocate};
    }

    final floors = <String, int>{};
    final remainders = <String, double>{};
    var allocated = 0;

    for (final k in eligible) {
      final exact = totalToAllocate * (weights[k]! / totalWeight);
      final floored = exact.truncate();
      floors[k] = floored;
      remainders[k] = (exact - floored).abs();
      allocated += floored;
    }

    var leftover = totalToAllocate - allocated;
    final step = leftover >= 0 ? 1 : -1;
    final byRemainder = List<String>.from(eligible)
      ..sort((a, b) {
        final cmp = remainders[b]!.compareTo(remainders[a]!);
        if (cmp != 0) return cmp;
        return a.compareTo(b);
      });

    var idx = 0;
    while (leftover != 0) {
      final key = byRemainder[idx % byRemainder.length];
      floors[key] = floors[key]! + step;
      leftover -= step;
      idx += 1;
    }

    return floors;
  }

  /// Verifies that an hledger journal string has syntactically valid
  /// transaction headers and that every transaction balances to exact 0 cents.
  static HledgerVerificationResult verifyJournal(String journalText) {
    final lines = journalText.replaceAll('\r\n', '\n').split('\n');
    final errors = <String>[];
    var txCount = 0;
    String? currentHeader;
    var currentBalance = 0;
    var currentPostings = 0;

    void finalizeTransaction() {
      if (currentHeader == null) return;
      if (currentPostings < 2) {
        errors.add('Transaction "$currentHeader" has fewer than 2 postings.');
      }
      if (currentBalance != 0) {
        errors.add(
          'Transaction "$currentHeader" is out of balance by $currentBalance cents.',
        );
      }
      currentHeader = null;
      currentBalance = 0;
      currentPostings = 0;
    }

    for (var i = 0; i < lines.length; i++) {
      final raw = lines[i];
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        finalizeTransaction();
        continue;
      }
      if (trimmed.startsWith(';') || trimmed.startsWith('#')) {
        continue;
      }

      final isIndented = raw.startsWith(' ') || raw.startsWith('\t');
      if (!isIndented) {
        finalizeTransaction();
        if (!RegExp(r'^\d{4}-\d{2}-\d{2}\s+').hasMatch(raw)) {
          errors.add('Line ${i + 1}: invalid transaction header "$trimmed".');
          continue;
        }
        txCount += 1;
        currentHeader = trimmed;
        currentBalance = 0;
        currentPostings = 0;
      } else {
        if (currentHeader == null) {
          errors.add('Line ${i + 1}: posting found outside a transaction.');
          continue;
        }
        // Strip trailing comment.
        final withoutComment = raw.split(';').first.trim();
        final match = RegExp(
          r'^([^\s]+(?:\s[^\s]+)*?)\s{2,}(-?[\$€£]?\d+\.\d{2}(?:\s+[A-Z]{3})?)$',
        ).firstMatch(withoutComment);
        if (match == null) {
          errors.add('Line ${i + 1}: malformed posting "$withoutComment".');
          continue;
        }
        final amountToken = match
            .group(2)!
            .replaceAll(RegExp(r'\s+[A-Z]{3}$'), '')
            .trim();
        final cents = parseDecimalToCents(amountToken);
        if (cents == null) {
          errors.add('Line ${i + 1}: unparseable amount "$amountToken".');
          continue;
        }
        currentBalance += cents;
        currentPostings += 1;
      }
    }

    finalizeTransaction();

    return HledgerVerificationResult(
      transactionCount: txCount,
      errors: errors,
    );
  }

  static String _formatIsoDate(DateTime d) {
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }

  static String _sanitizePayee(String merchant) {
    final cleaned = merchant.replaceAll(RegExp(r'[\r\n;]+'), ' ').trim();
    return cleaned.isEmpty ? 'Unknown Merchant' : cleaned;
  }

  static String _sanitizeComment(String comment) {
    return comment.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
  }
}
