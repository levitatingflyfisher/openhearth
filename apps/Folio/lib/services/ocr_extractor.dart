import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/vault_document.dart';
import 'pdf_parser.dart';

/// Honest capability state for on-device image OCR.
enum OcrCapabilityStatus {
  /// A local image OCR runtime/delegate is connected and ready.
  available,

  /// No native image OCR runtime is linked in this build.
  unavailable,
}

/// Contract for offline text extraction and OCR hooks inside Folio.
///
/// Implementations run strictly on-device with zero network calls.
abstract class OcrExtractor {
  /// Human-readable engine name shown in diagnostics and settings.
  String get engineName;

  /// Whether an on-device neural OCR model is currently loaded and ready.
  bool get supportsImageOcr;

  /// Structured capability state for image OCR.
  OcrCapabilityStatus get imageOcrCapability;

  /// Honest human-readable summary of what extraction works in this build.
  String get capabilityStatusMessage;

  /// Extracts searchable plain text from [bytes] given its [mimeType].
  Future<String> extractText(
    Uint8List bytes, {
    required String mimeType,
    String? fileName,
  });
}

/// Optional callback hook for a local DocTR / Tesseract-5 ONNX Runtime bridge.
typedef DocTrOcrDelegate = Future<String> Function(
  Uint8List imageBytes, {
  required String mimeType,
});

/// Pluggable offline extractor combining plain-text/multi-page PDF extraction
/// (including FlateDecode streams) with an optional DocTR / Tesseract-5 delegate.
class LocalOcrExtractor implements OcrExtractor {
  const LocalOcrExtractor({
    this.docTrOcrDelegate,
    this.pdfParser = const PureDartPdfParser(),
  });

  /// When provided by a native DocTR / Tesseract-5 runner, images are OCR'd locally.
  final DocTrOcrDelegate? docTrOcrDelegate;
  final PureDartPdfParser pdfParser;

  @override
  String get engineName => docTrOcrDelegate != null
      ? 'DocTR / Tesseract-5 (local)'
      : 'PDF & Plain-Text Extractor (Image OCR unavailable: no native OCR runtime linked)';

  @override
  bool get supportsImageOcr => docTrOcrDelegate != null;

  @override
  OcrCapabilityStatus get imageOcrCapability => docTrOcrDelegate != null
      ? OcrCapabilityStatus.available
      : OcrCapabilityStatus.unavailable;

  @override
  String get capabilityStatusMessage => docTrOcrDelegate != null
      ? 'Local image OCR runtime connected alongside built-in PDF and text extraction.'
      : 'Image OCR is unavailable in this build (no native OCR runtime linked). '
          'Text-based PDFs and plain-text files still extract locally.';

  @override
  Future<String> extractText(
    Uint8List bytes, {
    required String mimeType,
    String? fileName,
  }) async {
    if (bytes.isEmpty) return '';
    final lowerMime = mimeType.toLowerCase();
    final lowerName = (fileName ?? '').toLowerCase();

    if (lowerMime.startsWith('text/') ||
        lowerMime == 'application/json' ||
        lowerName.endsWith('.txt') ||
        lowerName.endsWith('.md') ||
        lowerName.endsWith('.csv') ||
        lowerName.endsWith('.json')) {
      return utf8.decode(bytes, allowMalformed: true).trim();
    }

    if (lowerMime == 'application/pdf' ||
        lowerName.endsWith('.pdf') ||
        PureDartPdfParser.isPdfBytes(bytes)) {
      final parsed = pdfParser.parse(bytes, fallbackTitle: fileName ?? '');
      return parsed.fullText.trim();
    }

    if (lowerMime.startsWith('image/') && docTrOcrDelegate != null) {
      return (await docTrOcrDelegate!(bytes, mimeType: mimeType)).trim();
    }

    return '';
  }
}

/// Auto-suggested vault metadata derived purely offline from OCR text.
@immutable
class OcrAutoSuggestion {
  const OcrAutoSuggestion({
    this.title,
    this.category,
    this.expiresAt,
    this.vitalNumber,
    this.suggestPinVital = false,
  });

  final String? title;
  final DocumentCategory? category;
  final DateTime? expiresAt;
  final String? vitalNumber;
  final bool suggestPinVital;

  bool get hasAny =>
      (title != null && title!.isNotEmpty) ||
      category != null ||
      expiresAt != null ||
      (vitalNumber != null && vitalNumber!.isNotEmpty);
}

/// Deterministic offline heuristic analyzer that inspects OCR text to suggest
/// a document title, vault category, expiration date, and vital card number.
class OcrAutoSuggester {
  const OcrAutoSuggester();

  static const Map<String, int> _monthNames = {
    'jan': 1,
    'january': 1,
    'feb': 2,
    'february': 2,
    'mar': 3,
    'march': 3,
    'apr': 4,
    'april': 4,
    'may': 5,
    'jun': 6,
    'june': 6,
    'jul': 7,
    'july': 7,
    'aug': 8,
    'august': 8,
    'sep': 9,
    'sept': 9,
    'september': 9,
    'oct': 10,
    'october': 10,
    'nov': 11,
    'november': 11,
    'dec': 12,
    'december': 12,
  };

  /// Analyzes [ocrText] (and optional [fileName]) and returns suggested metadata.
  static OcrAutoSuggestion analyze(String ocrText, {String? fileName}) {
    final cleaned = ocrText.trim();
    if (cleaned.isEmpty) {
      return const OcrAutoSuggestion();
    }

    final lower = cleaned.toLowerCase();
    final category = _inferCategory(lower);
    final expiresAt = _extractExpiryDate(cleaned);
    final vitalNumber = _extractVitalNumber(cleaned);
    final title = _inferTitle(cleaned, lower, fileName: fileName);
    final suggestPin = _looksLikeVitalWalletCard(lower);

    return OcrAutoSuggestion(
      title: title,
      category: category,
      expiresAt: expiresAt,
      vitalNumber: vitalNumber,
      suggestPinVital: suggestPin,
    );
  }

  static DocumentCategory? _inferCategory(String lower) {
    if (_hasAny(lower, const [
      'passport',
      'driver license',
      "driver's license",
      'identification card',
      'birth certificate',
      'social security',
      'national id',
    ])) {
      return DocumentCategory.identityPassports;
    }
    if (_hasAny(lower, const [
      'policy #',
      'policy number',
      'policy no',
      'auto insurance',
      'health insurance',
      'homeowners insurance',
      'coverage',
      'deductible',
      'lease agreement',
      'power of attorney',
      'insurance card',
    ])) {
      return DocumentCategory.insuranceLegal;
    }
    if (_hasAny(lower, const [
      'form 1040',
      'w-2',
      'tax return',
      'irs',
      'adjusted gross income',
      'property tax',
      'statement balance',
      '1099',
    ])) {
      return DocumentCategory.taxFinance;
    }
    if (_hasAny(lower, const [
      'immunization',
      'vaccine',
      'pediatric',
      'clinic',
      'prescription',
      'permission slip',
      'field trip',
      'school district',
      'medical record',
      'dental',
    ])) {
      return DocumentCategory.medicalSchool;
    }
    if (_hasAny(lower, const [
      'warranty',
      'serial number',
      'appliance',
      'roofing',
      'hvac',
      'mortgage',
      'home inspection',
      'deed',
    ])) {
      return DocumentCategory.homeWarranties;
    }
    if (_hasAny(lower, const [
      'signed by',
      'signature',
      'consent form',
      'waiver',
      'authorization',
    ])) {
      return DocumentCategory.signedForms;
    }
    return null;
  }

  static bool _looksLikeVitalWalletCard(String lower) {
    return _hasAny(lower, const [
      'passport',
      'driver license',
      "driver's license",
      'health insurance',
      'auto insurance',
      'member id',
      'policy #',
      'policy number',
    ]);
  }

  static DateTime? _extractExpiryDate(String text) {
    // 1. Keyword + ISO YYYY-MM-DD (e.g. "Expires: 2028-06-15", "Exp 2028/06/15")
    final isoMatch = RegExp(
      r'(?:expires?|expiration(?:\s+date)?|exp(?:\s+date)?|valid\s+(?:until|thru|through)|renewal(?:\s+date)?)\s*[:#-]?\s*(\d{4})[-/](\d{1,2})[-/](\d{1,2})',
      caseSensitive: false,
    ).firstMatch(text);
    if (isoMatch != null) {
      return _safeUtcDate(
        int.parse(isoMatch.group(1)!),
        int.parse(isoMatch.group(2)!),
        int.parse(isoMatch.group(3)!),
      );
    }

    // 2. Keyword + US MM/DD/YYYY or MM-DD-YYYY
    final usMatch = RegExp(
      r'(?:expires?|expiration(?:\s+date)?|exp(?:\s+date)?|valid\s+(?:until|thru|through)|renewal(?:\s+date)?)\s*[:#-]?\s*(\d{1,2})[-/](\d{1,2})[-/](\d{4})',
      caseSensitive: false,
    ).firstMatch(text);
    if (usMatch != null) {
      return _safeUtcDate(
        int.parse(usMatch.group(3)!),
        int.parse(usMatch.group(1)!),
        int.parse(usMatch.group(2)!),
      );
    }

    // 3. Keyword + Month DD, YYYY (e.g. "Expires: June 15, 2028")
    final namedMonthMatch = RegExp(
      r'(?:expires?|expiration(?:\s+date)?|exp(?:\s+date)?|valid\s+(?:until|thru|through)|renewal(?:\s+date)?)\s*[:#-]?\s*([A-Za-z]{3,9})\s+(\d{1,2}),?\s+(\d{4})',
      caseSensitive: false,
    ).firstMatch(text);
    if (namedMonthMatch != null) {
      final month = _monthNames[namedMonthMatch.group(1)!.toLowerCase()];
      if (month != null) {
        return _safeUtcDate(
          int.parse(namedMonthMatch.group(3)!),
          month,
          int.parse(namedMonthMatch.group(2)!),
        );
      }
    }

    return null;
  }

  static String? _extractVitalNumber(String text) {
    final pattern = RegExp(
      r'(?:policy\s*(?:#|no\.?|number)|member\s*(?:id|#|no\.?)|passport\s*(?:#|no\.?|number)|license\s*(?:#|no\.?|number)|id\s*(?:#|no\.?|number))\s*[:#-]?\s*([A-Za-z0-9][A-Za-z0-9-]{3,24})',
      caseSensitive: false,
    );
    final match = pattern.firstMatch(text);
    if (match != null) {
      return match.group(1)!.trim();
    }
    return null;
  }

  static String? _inferTitle(String text, String lower, {String? fileName}) {
    // Check explicit labeled document headings first
    final lines = text
        .split(RegExp(r'\r?\n'))
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();

    for (final line in lines.take(4)) {
      final isMetaLine = RegExp(
        r'^(?:expires?|expiration|policy\s*#|member\s*id|date|page\s+\d+)\b',
        caseSensitive: false,
      ).hasMatch(line);
      if (!isMetaLine && line.length >= 4 && line.length <= 64) {
        return line;
      }
    }

    if (lower.contains('passport')) return 'Passport Record';
    if (lower.contains('driver') && lower.contains('license')) {
      return "Driver's License";
    }
    if (lower.contains('auto insurance')) return 'Auto Insurance Policy';
    if (lower.contains('health insurance')) return 'Health Insurance Card';
    if (lower.contains('policy #') || lower.contains('policy number')) {
      return 'Insurance Policy';
    }
    if (lower.contains('form 1040') || lower.contains('tax return')) {
      return 'Tax Return';
    }
    if (lower.contains('warranty')) return 'Home Warranty';

    if (fileName != null && fileName.trim().isNotEmpty) {
      final dot = fileName.lastIndexOf('.');
      return dot > 0 ? fileName.substring(0, dot) : fileName;
    }
    return null;
  }

  static DateTime? _safeUtcDate(int year, int month, int day) {
    if (year < 1950 || year > 2150) return null;
    if (month < 1 || month > 12) return null;
    if (day < 1 || day > 31) return null;
    final candidate = DateTime.utc(year, month, day);
    if (candidate.year != year ||
        candidate.month != month ||
        candidate.day != day) {
      return null;
    }
    return candidate;
  }

  static bool _hasAny(String haystack, List<String> needles) {
    for (final n in needles) {
      if (haystack.contains(n)) return true;
    }
    return false;
  }
}
