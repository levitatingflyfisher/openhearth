import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/receipt.dart';

/// Thrown when persisted receipt storage cannot be parsed cleanly.
///
/// Instead of silently returning an empty list and wiping receipt history on
/// the next save, [ReceiptRepository] moves the unreadable file aside to
/// [quarantinedPath] (`*.corrupt.<timestamp>`) and fails closed until the user
/// restores a backup or explicitly acknowledges recovery.
class ReceiptStorageCorruptionException implements Exception {
  const ReceiptStorageCorruptionException(
    this.message, {
    this.quarantinedPath,
    this.cause,
  });

  final String message;
  final String? quarantinedPath;
  final Object? cause;

  @override
  String toString() => quarantinedPath == null
      ? 'ReceiptStorageCorruptionException: $message'
      : 'ReceiptStorageCorruptionException: $message (quarantined: $quarantinedPath)';
}

/// Persisted user preferences for Tally.
@immutable
class TallySettings {
  const TallySettings({
    this.defaultPaymentAccount = PaymentAccounts.creditCard,
    this.allocateTaxProportionally = true,
    this.includeItemizedComments = true,
    this.gleanJournalFileName = 'tally-receipts.journal',
  });

  final String defaultPaymentAccount;
  final bool allocateTaxProportionally;
  final bool includeItemizedComments;
  final String gleanJournalFileName;

  TallySettings copyWith({
    String? defaultPaymentAccount,
    bool? allocateTaxProportionally,
    bool? includeItemizedComments,
    String? gleanJournalFileName,
  }) {
    return TallySettings(
      defaultPaymentAccount:
          defaultPaymentAccount ?? this.defaultPaymentAccount,
      allocateTaxProportionally:
          allocateTaxProportionally ?? this.allocateTaxProportionally,
      includeItemizedComments:
          includeItemizedComments ?? this.includeItemizedComments,
      gleanJournalFileName: gleanJournalFileName ?? this.gleanJournalFileName,
    );
  }

  Map<String, Object?> toJson() => {
        'defaultPaymentAccount': defaultPaymentAccount,
        'allocateTaxProportionally': allocateTaxProportionally,
        'includeItemizedComments': includeItemizedComments,
        'gleanJournalFileName': gleanJournalFileName,
      };

  static TallySettings fromJson(Map<String, dynamic> json) {
    return TallySettings(
      defaultPaymentAccount:
          json['defaultPaymentAccount'] as String? ?? PaymentAccounts.creditCard,
      allocateTaxProportionally:
          json['allocateTaxProportionally'] as bool? ?? true,
      includeItemizedComments:
          json['includeItemizedComments'] as bool? ?? true,
      gleanJournalFileName:
          json['gleanJournalFileName'] as String? ?? 'tally-receipts.journal',
    );
  }
}

/// Local on-device repository for receipts and settings.
///
/// Receipts are persisted in a durable, atomic JSONL ledger file
/// (`receipts.jsonl`) inside [storageDirectory] (with atomic `.tmp` + rename
/// writes) rather than a single monolithic `SharedPreferences` string.
/// Existing `tally_receipts_v1` entries in `SharedPreferences` are migrated
/// automatically in a one-shot pass on first load.
///
/// Any unreadable or corrupt ledger fails closed: the corrupt payload is
/// quarantined to `*.corrupt.<timestamp>`, further blind writes are blocked,
/// and [ReceiptStorageCorruptionException] is thrown.
class ReceiptRepository {
  ReceiptRepository(
    this._prefs, {
    Directory? storageDirectory,
    DateTime Function()? clock,
  })  : _storageDirectory = storageDirectory ?? _defaultStorageDirectory(),
        _clock = clock ?? DateTime.now;

  final SharedPreferences _prefs;
  final Directory? _storageDirectory;
  final DateTime Function() _clock;

  static const String receiptsKey = 'tally_receipts_v1';
  static const String settingsKey = 'tally_settings_v1';
  static const String themeKey = 'tally_theme_mode_v1';
  static const String ledgerFileName = 'receipts.jsonl';

  static int _writeSeq = 0;

  bool _corruptLockActive = false;
  ReceiptStorageCorruptionException? _lastCorruption;

  /// The directory holding `receipts.jsonl` on native/VM targets, or `null` on
  /// web targets without `dart:io` filesystem storage.
  Directory? get storageDirectory => _storageDirectory;

  /// The last corruption exception encountered on this repository instance,
  /// if any unacknowledged corruption is active.
  ReceiptStorageCorruptionException? get activeCorruption => _lastCorruption;

  static Directory? _defaultStorageDirectory() {
    if (kIsWeb) return null;
    return Directory.systemTemp.createTempSync('tally_ledger_');
  }

  /// Loads all persisted receipts.
  ///
  /// Performs a one-shot migration from legacy `SharedPreferences`
  /// (`tally_receipts_v1`) when `receipts.jsonl` does not exist yet.
  ///
  /// Throws [ReceiptStorageCorruptionException] and quarantines the corrupt
  /// file if stored data cannot be parsed. Never silently returns `const []`
  /// on corruption.
  List<Receipt> loadReceipts() {
    if (_corruptLockActive && _lastCorruption != null) {
      throw _lastCorruption!;
    }

    final dir = _storageDirectory;
    if (dir == null) {
      return _loadWebFallbackReceipts();
    }

    if (dir.existsSync()) {
      _cleanupOrphanedTempFiles(dir);
    }

    final ledgerFile = _ledgerFile(dir);
    if (ledgerFile.existsSync()) {
      return _readLedgerFileStrict(ledgerFile, dir);
    }

    // One-shot migration from legacy SharedPreferences single-string storage.
    final legacyRaw = _prefs.getString(receiptsKey);
    if (legacyRaw != null && legacyRaw.isNotEmpty) {
      return _migrateLegacyPrefsSync(legacyRaw, dir);
    }

    // If no active ledger file exists yet, check whether a prior run already
    // quarantined a corrupt ledger that has not been recovered/acknowledged.
    final existingQuarantine = _latestQuarantinedFile(dir);
    if (existingQuarantine != null) {
      final ex = ReceiptStorageCorruptionException(
        'Previously quarantined corrupt receipt ledger has not been recovered.',
        quarantinedPath: existingQuarantine.path,
      );
      _corruptLockActive = true;
      _lastCorruption = ex;
      throw ex;
    }

    return const [];
  }

  /// Runs one-shot legacy migration from `SharedPreferences` to
  /// `receipts.jsonl` and awaits removal of the legacy key.
  Future<List<Receipt>> migrateLegacyIfNeeded() async {
    final receipts = loadReceipts();
    if (_storageDirectory != null && _prefs.containsKey(receiptsKey)) {
      await _prefs.remove(receiptsKey);
    }
    return receipts;
  }

  /// Atomically persists [receipts] to `receipts.jsonl` via a same-directory
  /// `.tmp` file flushed to disk and renamed into place.
  ///
  /// Fails closed with [ReceiptStorageCorruptionException] if an unacknowledged
  /// corrupt ledger is quarantined, unless [allowAfterCorruptionRecovery] is
  /// explicitly set (for example, during encrypted `.ohbk` backup restore).
  Future<void> saveReceipts(
    List<Receipt> receipts, {
    bool allowAfterCorruptionRecovery = false,
  }) async {
    final dir = _storageDirectory;
    if (!allowAfterCorruptionRecovery) {
      if (_corruptLockActive) {
        throw _lastCorruption ??
            const ReceiptStorageCorruptionException(
              'Receipt storage is quarantined after corruption. Restore a backup or acknowledge recovery before saving.',
            );
      }
      if (dir != null &&
          !_ledgerFile(dir).existsSync() &&
          _latestQuarantinedFile(dir) != null) {
        final quarantine = _latestQuarantinedFile(dir)!;
        final ex = ReceiptStorageCorruptionException(
          'Receipt storage is quarantined after corruption. Restore a backup or acknowledge recovery before saving.',
          quarantinedPath: quarantine.path,
        );
        _corruptLockActive = true;
        _lastCorruption = ex;
        throw ex;
      }
    }

    if (dir == null) {
      final encoded = jsonEncode([for (final r in receipts) r.toJson()]);
      await _prefs.setString(receiptsKey, encoded);
      _corruptLockActive = false;
      _lastCorruption = null;
      return;
    }

    _writeLedgerAtomicSync(dir, receipts);
    _corruptLockActive = false;
    _lastCorruption = null;
    if (_prefs.containsKey(receiptsKey)) {
      await _prefs.remove(receiptsKey);
    }
  }

  /// Explicitly acknowledges a quarantined corrupt ledger and initializes a
  /// clean empty `receipts.jsonl` file while keeping all `*.corrupt.*` files
  /// intact on disk for manual recovery.
  Future<void> acknowledgeCorruptionAndReset() async {
    await saveReceipts(const [], allowAfterCorruptionRecovery: true);
  }

  List<Receipt> _readLedgerFileStrict(File ledgerFile, Directory dir) {
    try {
      final content = ledgerFile.readAsStringSync();
      if (content.trim().isEmpty) {
        return const [];
      }
      final receipts = <Receipt>[];
      final lines = const LineSplitter().convert(content);
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trim();
        if (line.isEmpty) continue;
        final decoded = jsonDecode(line);
        if (decoded is! Map<String, dynamic>) {
          throw FormatException(
            'Ledger line ${i + 1} is not a JSON object.',
          );
        }
        receipts.add(Receipt.fromJson(decoded));
      }
      return receipts;
    } on Object catch (err) {
      final quarantined = _quarantineFileSync(ledgerFile, dir);
      final ex = ReceiptStorageCorruptionException(
        'Receipt ledger file could not be read and was quarantined.',
        quarantinedPath: quarantined,
        cause: err,
      );
      _corruptLockActive = true;
      _lastCorruption = ex;
      throw ex;
    }
  }

  List<Receipt> _migrateLegacyPrefsSync(String legacyRaw, Directory dir) {
    try {
      final receipts = _parseLegacyJsonArrayStrict(legacyRaw);
      _writeLedgerAtomicSync(dir, receipts);
      unawaited(_prefs.remove(receiptsKey));
      return receipts;
    } on Object catch (err) {
      final ensured = _ensureDirSync(dir);
      final quarantined = _quarantineLegacyStringSync(legacyRaw, ensured);
      unawaited(_prefs.remove(receiptsKey));
      final ex = ReceiptStorageCorruptionException(
        'Legacy receipt storage could not be read and was quarantined.',
        quarantinedPath: quarantined,
        cause: err,
      );
      _corruptLockActive = true;
      _lastCorruption = ex;
      throw ex;
    }
  }

  List<Receipt> _loadWebFallbackReceipts() {
    final raw = _prefs.getString(receiptsKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      return _parseLegacyJsonArrayStrict(raw);
    } on Object catch (err) {
      final ex = ReceiptStorageCorruptionException(
        'Stored receipts could not be parsed.',
        cause: err,
      );
      _corruptLockActive = true;
      _lastCorruption = ex;
      throw ex;
    }
  }

  List<Receipt> _parseLegacyJsonArrayStrict(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      throw const FormatException('Legacy receipt payload is not a JSON list.');
    }
    final receipts = <Receipt>[];
    for (var i = 0; i < decoded.length; i++) {
      final entry = decoded[i];
      if (entry is! Map<String, dynamic>) {
        throw FormatException(
          'Legacy receipt entry $i is not a JSON object.',
        );
      }
      receipts.add(Receipt.fromJson(entry));
    }
    return receipts;
  }

  File _ledgerFile(Directory dir) => File('${dir.path}/$ledgerFileName');

  Directory _ensureDirSync(Directory dir) {
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  String _encodeJsonl(List<Receipt> receipts) {
    final buf = StringBuffer();
    for (final receipt in receipts) {
      buf.writeln(jsonEncode(receipt.toJson()));
    }
    return buf.toString();
  }

  void _writeLedgerAtomicSync(Directory dir, List<Receipt> receipts) {
    _ensureDirSync(dir);
    final payload = _encodeJsonl(receipts);
    final stamp = _clock().toUtc().microsecondsSinceEpoch;
    final tmpFile =
        File('${dir.path}/$ledgerFileName.tmp.$stamp.${_writeSeq++}');
    tmpFile.writeAsStringSync(payload, flush: true);
    tmpFile.renameSync(_ledgerFile(dir).path);
  }

  String _quarantineFileSync(File corruptFile, Directory dir) {
    _ensureDirSync(dir);
    final ts = _formatQuarantineTimestamp(_clock().toUtc());
    final baseName = corruptFile.uri.pathSegments.last;
    var candidate = File('${dir.path}/$baseName.corrupt.$ts');
    var suffix = 1;
    while (candidate.existsSync()) {
      candidate = File('${dir.path}/$baseName.corrupt.$ts.$suffix');
      suffix++;
    }
    corruptFile.renameSync(candidate.path);
    return candidate.path;
  }

  String _quarantineLegacyStringSync(String raw, Directory dir) {
    final ts = _formatQuarantineTimestamp(_clock().toUtc());
    var candidate = File('${dir.path}/$receiptsKey.corrupt.$ts');
    var suffix = 1;
    while (candidate.existsSync()) {
      candidate = File('${dir.path}/$receiptsKey.corrupt.$ts.$suffix');
      suffix++;
    }
    candidate.writeAsStringSync(raw, flush: true);
    return candidate.path;
  }

  File? _latestQuarantinedFile(Directory dir) {
    if (!dir.existsSync()) return null;
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.uri.pathSegments.last.contains('.corrupt.'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    return files.isEmpty ? null : files.last;
  }

  void _cleanupOrphanedTempFiles(Directory dir) {
    for (final entity in dir.listSync()) {
      if (entity is File &&
          entity.uri.pathSegments.last.startsWith('$ledgerFileName.tmp.')) {
        try {
          entity.deleteSync();
        } on Object {
          // Best-effort cleanup of stale temporary write artifacts.
        }
      }
    }
  }

  static String _formatQuarantineTimestamp(DateTime utc) {
    final y = utc.year.toString().padLeft(4, '0');
    final mo = utc.month.toString().padLeft(2, '0');
    final d = utc.day.toString().padLeft(2, '0');
    final h = utc.hour.toString().padLeft(2, '0');
    final mi = utc.minute.toString().padLeft(2, '0');
    final s = utc.second.toString().padLeft(2, '0');
    return '$y$mo${d}T$h$mi${s}Z';
  }

  TallySettings loadSettings() {
    final raw = _prefs.getString(settingsKey);
    if (raw == null || raw.isEmpty) return const TallySettings();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return const TallySettings();
      return TallySettings.fromJson(decoded);
    } catch (_) {
      return const TallySettings();
    }
  }

  Future<void> saveSettings(TallySettings settings) async {
    await _prefs.setString(settingsKey, jsonEncode(settings.toJson()));
  }

  String? loadThemePreference() => _prefs.getString(themeKey);

  Future<void> saveThemePreference(String value) async {
    await _prefs.setString(themeKey, value);
  }
}

/// Abstraction for writing `.journal` files to local storage so export can be
/// tested deterministically without touching host directories.
abstract interface class JournalFileWriter {
  Future<String> writeJournal({
    required String fileName,
    required String content,
    bool append = false,
  });
}

/// Default local filesystem writer targeting the app documents directory.
class LocalJournalFileWriter implements JournalFileWriter {
  const LocalJournalFileWriter();

  @override
  Future<String> writeJournal({
    required String fileName,
    required String content,
    bool append = false,
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    final safeName = fileName.replaceAll(RegExp(r'[/\\]+'), '_').trim();
    final finalName =
        safeName.isEmpty ? 'tally-receipts.journal' : safeName;
    final file = File('${dir.path}/$finalName');
    final String nextContent;
    if (append && await file.exists()) {
      final existing = await file.readAsString();
      final separator = existing.endsWith('\n\n')
          ? ''
          : (existing.endsWith('\n') ? '\n' : '\n\n');
      nextContent = '$existing$separator$content';
    } else {
      nextContent = content;
    }
    final tmp = File(
      '${dir.path}/$finalName.tmp.${DateTime.now().toUtc().microsecondsSinceEpoch}',
    );
    await tmp.writeAsString(nextContent, flush: true);
    await tmp.rename(file.path);
    return file.path;
  }
}
