import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:openhearth_design/openhearth_design.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/receipt.dart';
import '../services/hledger_exporter.dart';
import '../services/ocr_engine.dart';
import '../services/receipt_parser.dart';
import '../services/receipt_repository.dart';

/// Result from picking a receipt capture file via the platform file picker.
class PickedReceiptFile {
  const PickedReceiptFile({
    required this.name,
    this.path,
    this.textContent,
  });

  final String name;
  final String? path;
  final String? textContent;
}

/// Pluggable phone-first file picker abstraction so widget tests can exercise
/// receipt file import deterministically without platform channels.
typedef ReceiptFilePicker = Future<PickedReceiptFile?> Function();

Future<PickedReceiptFile?> _defaultReceiptFilePicker({
  required bool allowImages,
}) async {
  final result = await FilePicker.platform.pickFiles(
    withData: true,
    type: FileType.custom,
    allowedExtensions: allowImages
        ? const ['txt', 'ocr', 'jpg', 'jpeg', 'png']
        : const ['txt', 'ocr'],
  );
  if (result == null || result.files.isEmpty) return null;
  final file = result.files.first;
  final lower = file.name.toLowerCase();
  String? textContent;
  if (lower.endsWith('.txt') || lower.endsWith('.ocr')) {
    if (file.bytes != null) {
      textContent = utf8.decode(file.bytes!, allowMalformed: true);
    } else if (file.path != null) {
      textContent = await File(file.path!).readAsString();
    }
  }
  return PickedReceiptFile(
    name: file.name,
    path: file.path,
    textContent: textContent,
  );
}

/// Filter status for the home receipt ledger.
enum ExportStatusFilter {
  all,
  unexported,
  exported,
  mathMismatch;

  String get label => switch (this) {
        ExportStatusFilter.all => 'All',
        ExportStatusFilter.unexported => 'To export',
        ExportStatusFilter.exported => 'Exported',
        ExportStatusFilter.mathMismatch => 'Math check',
      };
}

/// Active search and filter state on the home screen.
class ReceiptFilterState {
  const ReceiptFilterState({
    this.query = '',
    this.category,
    this.exportFilter = ExportStatusFilter.all,
  });

  final String query;
  final String? category;
  final ExportStatusFilter exportFilter;

  ReceiptFilterState copyWith({
    String? query,
    String? category,
    bool clearCategory = false,
    ExportStatusFilter? exportFilter,
  }) {
    return ReceiptFilterState(
      query: query ?? this.query,
      category: clearCategory ? null : (category ?? this.category),
      exportFilter: exportFilter ?? this.exportFilter,
    );
  }
}

/// Monthly spend and health summary for the home header.
class MonthlySpendSummary {
  const MonthlySpendSummary({
    required this.monthLabel,
    required this.totalSpendCents,
    required this.receiptCount,
    required this.unexportedCount,
    required this.mismatchCount,
    required this.spendByCategory,
    required this.currency,
  });

  final String monthLabel;
  final int totalSpendCents;
  final int receiptCount;
  final int unexportedCount;
  final int mismatchCount;
  final Map<String, int> spendByCategory;
  final String currency;
}

final sharedPreferencesProvider = Provider<SharedPreferences>(
  (_) => throw UnimplementedError(
    'sharedPreferencesProvider must be overridden at the root ProviderScope.',
  ),
);

/// Injectable directory for atomic file-backed receipt storage (`receipts.jsonl`).
///
/// Overridden in `main()` with `<appDocumentsDirectory>/tally_ledger` on native
/// platforms and overridable with a temp directory in unit/widget tests.
final receiptStorageDirectoryProvider = Provider<Directory?>(
  (_) => null,
);

final receiptRepositoryProvider = Provider<ReceiptRepository>(
  (ref) => ReceiptRepository(
    ref.watch(sharedPreferencesProvider),
    storageDirectory: ref.watch(receiptStorageDirectoryProvider),
  ),
);

final receiptParserProvider = Provider<ReceiptParser>(
  (_) => ReceiptParser(),
);

final ocrEngineProvider = Provider<ReceiptOcrEngine>(
  (_) => const LocalTextFileOcrEngine(),
);

/// Honest capability flag reporting whether a native on-device image OCR
/// runtime and model weights are actually linked and ready in this build.
final nativeOcrAvailableProvider = Provider<bool>(
  (ref) => ref.watch(ocrEngineProvider).isNativeOcrAvailable,
);

final receiptFilePickerProvider = Provider<ReceiptFilePicker>(
  (ref) {
    final allowImages = ref.watch(nativeOcrAvailableProvider);
    return () => _defaultReceiptFilePicker(allowImages: allowImages);
  },
);

final journalFileWriterProvider = Provider<JournalFileWriter>(
  (_) => const LocalJournalFileWriter(),
);

final hledgerExporterProvider = Provider<HledgerExporter>((ref) {
  final settings = ref.watch(tallySettingsProvider);
  return HledgerExporter(
    options: HledgerExportOptions(
      allocateTaxProportionally: settings.allocateTaxProportionally,
      includeItemizedComments: settings.includeItemizedComments,
    ),
  );
});

class ThemeModeNotifier extends Notifier<OhThemeModePreference> {
  @override
  OhThemeModePreference build() {
    final repo = ref.watch(receiptRepositoryProvider);
    return OhThemeModePreference.fromStorage(repo.loadThemePreference());
  }

  Future<void> setPreference(OhThemeModePreference pref) async {
    state = pref;
    await ref.read(receiptRepositoryProvider).saveThemePreference(
          pref.storageValue,
        );
  }
}

final themeModePreferenceProvider =
    NotifierProvider<ThemeModeNotifier, OhThemeModePreference>(
  ThemeModeNotifier.new,
);

class TallySettingsNotifier extends Notifier<TallySettings> {
  @override
  TallySettings build() {
    return ref.watch(receiptRepositoryProvider).loadSettings();
  }

  Future<void> update(TallySettings next) async {
    state = next;
    await ref.read(receiptRepositoryProvider).saveSettings(next);
  }

  void reloadFromStorage() {
    state = ref.read(receiptRepositoryProvider).loadSettings();
  }
}

final tallySettingsProvider =
    NotifierProvider<TallySettingsNotifier, TallySettings>(
  TallySettingsNotifier.new,
);

class ReceiptsNotifier extends Notifier<List<Receipt>> {
  @override
  List<Receipt> build() {
    try {
      return ref.watch(receiptRepositoryProvider).loadReceipts();
    } on ReceiptStorageCorruptionException {
      // Repository has quarantined the corrupt ledger and locked writes.
      // Surface the error via receiptStorageCorruptionProvider rather than
      // crashing the root widget tree or wiping quarantined data.
      return const [];
    }
  }

  Future<void> addReceipt(Receipt receipt) async {
    final updated = [receipt, ...state.where((r) => r.id != receipt.id)];
    state = updated;
    await ref.read(receiptRepositoryProvider).saveReceipts(updated);
  }

  Future<void> updateReceipt(Receipt receipt) async {
    final updated = [
      for (final r in state)
        if (r.id == receipt.id) receipt else r,
    ];
    state = updated;
    await ref.read(receiptRepositoryProvider).saveReceipts(updated);
  }

  Future<void> softDeleteReceipt(String id, {DateTime? now}) async {
    final stamp = (now ?? DateTime.now()).toUtc();
    final updated = [
      for (final r in state)
        if (r.id == id) r.copyWith(deletedAt: stamp) else r,
    ];
    state = updated;
    await ref.read(receiptRepositoryProvider).saveReceipts(updated);
  }

  Future<void> restoreDeletedReceipt(String id) async {
    final updated = [
      for (final r in state)
        if (r.id == id) r.copyWith(clearDeletedAt: true) else r,
    ];
    state = updated;
    await ref.read(receiptRepositoryProvider).saveReceipts(updated);
  }

  Future<void> markExported(Iterable<String> ids, {DateTime? now}) async {
    final idSet = ids.toSet();
    final stamp = (now ?? DateTime.now()).toUtc();
    final updated = [
      for (final r in state)
        if (idSet.contains(r.id))
          r.copyWith(exportedToGlean: true, exportedAt: stamp)
        else
          r,
    ];
    state = updated;
    await ref.read(receiptRepositoryProvider).saveReceipts(updated);
  }

  /// Removes all tagged or legacy sample receipts without touching user data.
  /// Returns the removed receipts so the caller can wire 1-tap Undo.
  Future<List<Receipt>> removeExampleReceipts() async {
    final removed = <Receipt>[];
    final kept = <Receipt>[];
    for (final r in state) {
      if (!r.isDeleted && r.isExampleOrLegacySample) {
        removed.add(r);
      } else {
        kept.add(r);
      }
    }
    if (removed.isEmpty) return const [];
    state = kept;
    await ref.read(receiptRepositoryProvider).saveReceipts(kept);
    return removed;
  }

  Future<void> restoreReceipts(List<Receipt> receipts) async {
    if (receipts.isEmpty) return;
    final existingIds = state.map((r) => r.id).toSet();
    final updated = [
      ...receipts.where((r) => !existingIds.contains(r.id)),
      ...state,
    ];
    state = updated;
    await ref.read(receiptRepositoryProvider).saveReceipts(updated);
  }

  void reloadFromStorage() {
    try {
      state = ref.read(receiptRepositoryProvider).loadReceipts();
    } on ReceiptStorageCorruptionException {
      state = const [];
    }
    ref.read(_receiptStorageRevisionProvider.notifier).bump();
  }

  Future<void> acknowledgeCorruptionAndReset() async {
    await ref.read(receiptRepositoryProvider).acknowledgeCorruptionAndReset();
    state = const [];
    ref.read(_receiptStorageRevisionProvider.notifier).bump();
  }
}

class _ReceiptStorageRevisionNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state = state + 1;
}

final _receiptStorageRevisionProvider =
    NotifierProvider<_ReceiptStorageRevisionNotifier, int>(
  _ReceiptStorageRevisionNotifier.new,
);

final receiptsProvider = NotifierProvider<ReceiptsNotifier, List<Receipt>>(
  ReceiptsNotifier.new,
);

/// Active storage corruption error if the local receipt ledger failed to parse
/// and was quarantined on disk.
final receiptStorageCorruptionProvider =
    Provider<ReceiptStorageCorruptionException?>((ref) {
  ref.watch(receiptsProvider);
  ref.watch(_receiptStorageRevisionProvider);
  return ref.watch(receiptRepositoryProvider).activeCorruption;
});

class ReceiptFilterNotifier extends Notifier<ReceiptFilterState> {
  @override
  ReceiptFilterState build() => const ReceiptFilterState();

  void setQuery(String query) => state = state.copyWith(query: query);

  void setCategory(String? category) {
    if (category == null) {
      state = state.copyWith(clearCategory: true);
    } else {
      state = state.copyWith(category: category);
    }
  }

  void setExportFilter(ExportStatusFilter filter) {
    state = state.copyWith(exportFilter: filter);
  }

  void clearAll() => state = const ReceiptFilterState();
}

final receiptFilterProvider =
    NotifierProvider<ReceiptFilterNotifier, ReceiptFilterState>(
  ReceiptFilterNotifier.new,
);

/// Pure helper to return non-deleted receipts sorted newest-first.
List<Receipt> computeActiveReceipts(List<Receipt> all) {
  final active = all.where((r) => !r.isDeleted).toList()
    ..sort((a, b) {
      final dateCmp = b.date.compareTo(a.date);
      if (dateCmp != 0) return dateCmp;
      return b.createdAt.compareTo(a.createdAt);
    });
  return active;
}

/// Pure helper to filter active receipts by search query, category, and status.
List<Receipt> computeFilteredReceipts(
  List<Receipt> receipts,
  ReceiptFilterState filter,
) {
  final query = filter.query.trim().toLowerCase();
  return receipts.where((r) {
    if (query.isNotEmpty) {
      final matchesMerchant = r.merchant.toLowerCase().contains(query);
      final matchesItem = r.lineItems.any(
        (i) => i.description.toLowerCase().contains(query),
      );
      final matchesCat = r.categories.any(
        (c) => c.toLowerCase().contains(query),
      );
      if (!matchesMerchant && !matchesItem && !matchesCat) return false;
    }

    if (filter.category != null && !r.categories.contains(filter.category)) {
      return false;
    }

    switch (filter.exportFilter) {
      case ExportStatusFilter.all:
        return true;
      case ExportStatusFilter.unexported:
        return !r.exportedToGlean;
      case ExportStatusFilter.exported:
        return r.exportedToGlean;
      case ExportStatusFilter.mathMismatch:
        return r.hasMathDiscrepancy;
    }
  }).toList();
}

/// Pure helper to compute the monthly spend summary for the home header.
MonthlySpendSummary computeMonthlySpendSummary(
  List<Receipt> receipts,
  DateTime now,
) {
  const monthNames = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  final currentMonthReceipts = receipts
      .where((r) => r.date.year == now.year && r.date.month == now.month)
      .toList();

  final List<Receipt> targetReceipts;
  final int displayMonth;
  final int displayYear;
  if (currentMonthReceipts.isNotEmpty || receipts.isEmpty) {
    targetReceipts = currentMonthReceipts;
    displayMonth = now.month;
    displayYear = now.year;
  } else {
    final newest = receipts.first.date;
    displayMonth = newest.month;
    displayYear = newest.year;
    targetReceipts = receipts
        .where((r) => r.date.year == displayYear && r.date.month == displayMonth)
        .toList();
  }

  var total = 0;
  final byCategory = <String, int>{};
  for (final r in targetReceipts) {
    total += r.totalCents;
    if (r.lineItems.isEmpty) {
      byCategory.update(
        ExpenseCategories.other,
        (prev) => prev + r.totalCents,
        ifAbsent: () => r.totalCents,
      );
    } else {
      for (final item in r.lineItems) {
        byCategory.update(
          item.category,
          (prev) => prev + item.totalCents,
          ifAbsent: () => item.totalCents,
        );
      }
    }
  }

  final unexported = receipts.where((r) => !r.exportedToGlean).length;
  final mismatches = receipts.where((r) => r.hasMathDiscrepancy).length;
  final currency =
      targetReceipts.isNotEmpty ? targetReceipts.first.currency : r'$';

  return MonthlySpendSummary(
    monthLabel: '${monthNames[displayMonth - 1]} $displayYear',
    totalSpendCents: total,
    receiptCount: targetReceipts.length,
    unexportedCount: unexported,
    mismatchCount: mismatches,
    spendByCategory: byCategory,
    currency: currency,
  );
}

final activeReceiptsProvider = Provider<List<Receipt>>(
  (ref) => computeActiveReceipts(ref.watch(receiptsProvider)),
);

final filteredReceiptsProvider = Provider<List<Receipt>>(
  (ref) => computeFilteredReceipts(
    computeActiveReceipts(ref.watch(receiptsProvider)),
    ref.watch(receiptFilterProvider),
  ),
);

final clockProvider = Provider<DateTime Function()>((_) => DateTime.now);

final monthlySpendSummaryProvider = Provider<MonthlySpendSummary>(
  (ref) => computeMonthlySpendSummary(
    computeActiveReceipts(ref.watch(receiptsProvider)),
    ref.watch(clockProvider)(),
  ),
);
