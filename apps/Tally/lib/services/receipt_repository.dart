import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/receipt.dart';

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
class ReceiptRepository {
  ReceiptRepository(this._prefs);

  final SharedPreferences _prefs;

  static const String receiptsKey = 'tally_receipts_v1';
  static const String settingsKey = 'tally_settings_v1';
  static const String themeKey = 'tally_theme_mode_v1';

  List<Receipt> loadReceipts() {
    final raw = _prefs.getString(receiptsKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(Receipt.fromJson)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveReceipts(List<Receipt> receipts) async {
    final encoded = jsonEncode([for (final r in receipts) r.toJson()]);
    await _prefs.setString(receiptsKey, encoded);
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
    if (append && await file.exists()) {
      final existing = await file.readAsString();
      final separator = existing.endsWith('\n\n')
          ? ''
          : (existing.endsWith('\n') ? '\n' : '\n\n');
      await file.writeAsString('$existing$separator$content');
    } else {
      await file.writeAsString(content);
    }
    return file.path;
  }
}
