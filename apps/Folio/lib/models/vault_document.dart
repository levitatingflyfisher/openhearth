import 'package:flutter/material.dart';

/// Vital household document categories tracked in Folio.
enum DocumentCategory {
  identityPassports(
    id: 'identity_passports',
    label: 'Identity & Passports',
    shortLabel: 'Identity',
    icon: Icons.badge_outlined,
  ),
  taxFinance(
    id: 'tax_finance',
    label: 'Tax & Finance',
    shortLabel: 'Tax & Finance',
    icon: Icons.account_balance_outlined,
  ),
  insuranceLegal(
    id: 'insurance_legal',
    label: 'Insurance & Legal',
    shortLabel: 'Insurance',
    icon: Icons.shield_outlined,
  ),
  medicalSchool(
    id: 'medical_school',
    label: 'Medical & School',
    shortLabel: 'Medical',
    icon: Icons.medical_information_outlined,
  ),
  homeWarranties(
    id: 'home_warranties',
    label: 'Home & Warranties',
    shortLabel: 'Home',
    icon: Icons.home_work_outlined,
  ),
  signedForms(
    id: 'signed_forms',
    label: 'Signed Forms',
    shortLabel: 'Signed',
    icon: Icons.draw_outlined,
  );

  const DocumentCategory({
    required this.id,
    required this.label,
    required this.shortLabel,
    required this.icon,
  });

  final String id;
  final String label;
  final String shortLabel;
  final IconData icon;

  static DocumentCategory fromId(String? id) {
    for (final category in values) {
      if (category.id == id || category.name == id) {
        return category;
      }
    }
    return DocumentCategory.identityPassports;
  }
}

/// Urgency level for a document expiration date relative to a reference date.
enum ExpirationUrgency {
  none,
  valid,
  expiringSoon,
  expired,
}

/// Computed expiration alert for a single vault document.
@immutable
class ExpirationAlert {
  const ExpirationAlert({
    required this.document,
    required this.urgency,
    required this.daysRemaining,
  });

  final VaultDocument document;
  final ExpirationUrgency urgency;

  /// Negative when already expired, zero when expiring today, positive when future.
  final int daysRemaining;

  String get summaryLabel {
    if (daysRemaining < 0) {
      final overdue = -daysRemaining;
      return overdue == 1 ? 'Expired 1 day ago' : 'Expired $overdue days ago';
    }
    if (daysRemaining == 0) {
      return 'Expires today';
    }
    if (daysRemaining == 1) {
      return 'Expires tomorrow';
    }
    return 'Expires in $daysRemaining days';
  }
}

/// Visual 30/60/90-day expiration buckets for the household Expiration Radar.
@immutable
class ExpirationRadarSummary {
  const ExpirationRadarSummary({
    required this.expired,
    required this.within30Days,
    required this.within60Days,
    required this.within90Days,
  });

  final List<ExpirationAlert> expired;
  final List<ExpirationAlert> within30Days;
  final List<ExpirationAlert> within60Days;
  final List<ExpirationAlert> within90Days;

  int get totalCount =>
      expired.length +
      within30Days.length +
      within60Days.length +
      within90Days.length;

  bool get isEmpty => totalCount == 0;

  static ExpirationRadarSummary fromDocuments(
    Iterable<VaultDocument> documents,
    DateTime now,
  ) {
    final expired = <ExpirationAlert>[];
    final within30 = <ExpirationAlert>[];
    final within60 = <ExpirationAlert>[];
    final within90 = <ExpirationAlert>[];

    for (final doc in documents) {
      if (doc.isDeleted) continue;
      final alert = doc.expirationAlert(now, warningWindowDays: 90);
      if (alert == null) continue;
      if (alert.daysRemaining < 0) {
        expired.add(alert);
      } else if (alert.daysRemaining <= 30) {
        within30.add(alert);
      } else if (alert.daysRemaining <= 60) {
        within60.add(alert);
      } else if (alert.daysRemaining <= 90) {
        within90.add(alert);
      }
    }

    int byUrgency(ExpirationAlert a, ExpirationAlert b) =>
        a.daysRemaining.compareTo(b.daysRemaining);
    expired.sort(byUrgency);
    within30.sort(byUrgency);
    within60.sort(byUrgency);
    within90.sort(byUrgency);

    return ExpirationRadarSummary(
      expired: List.unmodifiable(expired),
      within30Days: List.unmodifiable(within30),
      within60Days: List.unmodifiable(within60),
      within90Days: List.unmodifiable(within90),
    );
  }
}

/// Immutable provenance entry for a signed revision linked to an original vault
/// document, preserving both original and signed SHA-256 hashes.
@immutable
class SignedRevision {
  const SignedRevision({
    required this.id,
    required this.revisionNumber,
    required this.blobId,
    required this.signerName,
    required this.signedAt,
    required this.pdfSha256Hex,
    required this.originalDocumentSha256Hex,
    this.auditHashHex = '',
    this.stampSummary = '',
    this.pageCount = 1,
    this.isWatermarked = false,
  });

  final String id;
  final int revisionNumber;
  final String blobId;
  final String signerName;
  final DateTime signedAt;
  final String pdfSha256Hex;
  final String originalDocumentSha256Hex;
  final String auditHashHex;
  final String stampSummary;
  final int pageCount;
  final bool isWatermarked;

  Map<String, Object?> toJson() => {
        'id': id,
        'revisionNumber': revisionNumber,
        'blobId': blobId,
        'signerName': signerName,
        'signedAt': signedAt.toUtc().toIso8601String(),
        'pdfSha256Hex': pdfSha256Hex,
        'originalDocumentSha256Hex': originalDocumentSha256Hex,
        'auditHashHex': auditHashHex,
        'stampSummary': stampSummary,
        'pageCount': pageCount,
        'isWatermarked': isWatermarked,
      };

  factory SignedRevision.fromJson(Map<String, dynamic> json) {
    return SignedRevision(
      id: (json['id'] as String?) ?? '',
      revisionNumber: (json['revisionNumber'] as num?)?.toInt() ?? 1,
      blobId: (json['blobId'] as String?) ?? '',
      signerName: (json['signerName'] as String?) ?? 'Signer',
      signedAt: DateTime.parse(json['signedAt'] as String).toUtc(),
      pdfSha256Hex: (json['pdfSha256Hex'] as String?) ?? '',
      originalDocumentSha256Hex:
          (json['originalDocumentSha256Hex'] as String?) ?? '',
      auditHashHex: (json['auditHashHex'] as String?) ?? '',
      stampSummary: (json['stampSummary'] as String?) ?? '',
      pageCount: (json['pageCount'] as num?)?.toInt() ?? 1,
      isWatermarked: (json['isWatermarked'] as bool?) ?? false,
    );
  }
}

/// Masks a sensitive ID, passport, or policy number while leaving the final
/// 4 visible characters for quick household verification.
String maskSensitiveValue(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.length <= 4) {
    return List.filled(trimmed.length, '*').join();
  }
  final visibleTail = trimmed.substring(trimmed.length - 4);
  final prefix = trimmed.substring(0, trimmed.length - 4);
  final buf = StringBuffer();
  for (final code in prefix.runes) {
    if (code == 0x2D || code == 0x20) {
      buf.writeCharCode(code);
    } else {
      buf.write('*');
    }
  }
  buf.write(visibleTail);
  return buf.toString();
}

/// Metadata record for a document encrypted at rest inside the Folio vault.
@immutable
class VaultDocument {
  const VaultDocument({
    required this.id,
    required this.title,
    required this.category,
    required this.fileName,
    required this.mimeType,
    required this.byteLength,
    required this.sha256Hex,
    required this.createdAt,
    required this.updatedAt,
    this.tags = const [],
    this.notes = '',
    this.ocrText = '',
    this.expiresAt,
    this.signedAt,
    this.signerName,
    this.signedPdfSha256Hex,
    this.signedBlobId,
    this.deletedAt,
    this.isPinnedVital = false,
    this.vitalNumber = '',
    this.vitalSubtitle = '',
    this.bookmarkedPages = const [],
    this.signedRevisions = const [],
  });

  final String id;
  final String title;
  final DocumentCategory category;
  final String fileName;
  final String mimeType;
  final int byteLength;
  final String sha256Hex;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<String> tags;
  final String notes;
  final String ocrText;
  final DateTime? expiresAt;
  final DateTime? signedAt;
  final String? signerName;
  final String? signedPdfSha256Hex;
  final String? signedBlobId;
  final DateTime? deletedAt;
  final bool isPinnedVital;
  final String vitalNumber;
  final String vitalSubtitle;
  final List<int> bookmarkedPages;
  final List<SignedRevision> signedRevisions;

  bool get isSigned =>
      (signedAt != null && signedPdfSha256Hex != null) ||
      signedRevisions.isNotEmpty;
  bool get isDeleted => deletedAt != null;
  String get maskedVitalNumber => maskSensitiveValue(vitalNumber);

  /// Computes expiration status against an explicit [now] timestamp.
  ExpirationAlert? expirationAlert(
    DateTime now, {
    int warningWindowDays = 60,
  }) {
    final exp = expiresAt;
    if (exp == null) return null;
    final today = DateTime.utc(now.toUtc().year, now.toUtc().month, now.toUtc().day);
    final target = DateTime.utc(exp.toUtc().year, exp.toUtc().month, exp.toUtc().day);
    final days = target.difference(today).inDays;
    final ExpirationUrgency urgency;
    if (days < 0) {
      urgency = ExpirationUrgency.expired;
    } else if (days <= warningWindowDays) {
      urgency = ExpirationUrgency.expiringSoon;
    } else {
      urgency = ExpirationUrgency.valid;
    }
    return ExpirationAlert(
      document: this,
      urgency: urgency,
      daysRemaining: days,
    );
  }

  VaultDocument copyWith({
    String? id,
    String? title,
    DocumentCategory? category,
    String? fileName,
    String? mimeType,
    int? byteLength,
    String? sha256Hex,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<String>? tags,
    String? notes,
    String? ocrText,
    DateTime? expiresAt,
    bool clearExpiresAt = false,
    DateTime? signedAt,
    String? signerName,
    String? signedPdfSha256Hex,
    String? signedBlobId,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
    bool? isPinnedVital,
    String? vitalNumber,
    String? vitalSubtitle,
    List<int>? bookmarkedPages,
    List<SignedRevision>? signedRevisions,
  }) {
    return VaultDocument(
      id: id ?? this.id,
      title: title ?? this.title,
      category: category ?? this.category,
      fileName: fileName ?? this.fileName,
      mimeType: mimeType ?? this.mimeType,
      byteLength: byteLength ?? this.byteLength,
      sha256Hex: sha256Hex ?? this.sha256Hex,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      tags: tags ?? this.tags,
      notes: notes ?? this.notes,
      ocrText: ocrText ?? this.ocrText,
      expiresAt: clearExpiresAt ? null : (expiresAt ?? this.expiresAt),
      signedAt: signedAt ?? this.signedAt,
      signerName: signerName ?? this.signerName,
      signedPdfSha256Hex: signedPdfSha256Hex ?? this.signedPdfSha256Hex,
      signedBlobId: signedBlobId ?? this.signedBlobId,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
      isPinnedVital: isPinnedVital ?? this.isPinnedVital,
      vitalNumber: vitalNumber ?? this.vitalNumber,
      vitalSubtitle: vitalSubtitle ?? this.vitalSubtitle,
      bookmarkedPages: bookmarkedPages ?? this.bookmarkedPages,
      signedRevisions: signedRevisions ?? this.signedRevisions,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'title': title,
        'category': category.id,
        'fileName': fileName,
        'mimeType': mimeType,
        'byteLength': byteLength,
        'sha256Hex': sha256Hex,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'tags': tags,
        'notes': notes,
        'ocrText': ocrText,
        'expiresAt': expiresAt?.toUtc().toIso8601String(),
        'signedAt': signedAt?.toUtc().toIso8601String(),
        'signerName': signerName,
        'signedPdfSha256Hex': signedPdfSha256Hex,
        'signedBlobId': signedBlobId,
        'deletedAt': deletedAt?.toUtc().toIso8601String(),
        'isPinnedVital': isPinnedVital,
        'vitalNumber': vitalNumber,
        'vitalSubtitle': vitalSubtitle,
        'bookmarkedPages': bookmarkedPages,
        'signedRevisions': [for (final r in signedRevisions) r.toJson()],
      };

  factory VaultDocument.fromJson(Map<String, dynamic> json) {
    final rawTags = json['tags'];
    final rawBookmarks = json['bookmarkedPages'];
    final rawRevisions = json['signedRevisions'];
    return VaultDocument(
      id: json['id'] as String,
      title: json['title'] as String,
      category: DocumentCategory.fromId(json['category'] as String?),
      fileName: (json['fileName'] as String?) ?? 'document.bin',
      mimeType: (json['mimeType'] as String?) ?? 'application/octet-stream',
      byteLength: (json['byteLength'] as num?)?.toInt() ?? 0,
      sha256Hex: (json['sha256Hex'] as String?) ?? '',
      createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
      updatedAt: DateTime.parse(json['updatedAt'] as String).toUtc(),
      tags: rawTags is List ? rawTags.whereType<String>().toList() : const [],
      notes: (json['notes'] as String?) ?? '',
      ocrText: (json['ocrText'] as String?) ?? '',
      expiresAt: _parseOptionalDate(json['expiresAt']),
      signedAt: _parseOptionalDate(json['signedAt']),
      signerName: json['signerName'] as String?,
      signedPdfSha256Hex: json['signedPdfSha256Hex'] as String?,
      signedBlobId: json['signedBlobId'] as String?,
      deletedAt: _parseOptionalDate(json['deletedAt']),
      isPinnedVital: (json['isPinnedVital'] as bool?) ?? false,
      vitalNumber: (json['vitalNumber'] as String?) ?? '',
      vitalSubtitle: (json['vitalSubtitle'] as String?) ?? '',
      bookmarkedPages: rawBookmarks is List
          ? rawBookmarks.whereType<num>().map((n) => n.toInt()).toList()
          : const [],
      signedRevisions: rawRevisions is List
          ? [
              for (final item in rawRevisions)
                if (item is Map<String, dynamic>) SignedRevision.fromJson(item),
            ]
          : const [],
    );
  }

  static DateTime? _parseOptionalDate(Object? value) {
    if (value is! String || value.isEmpty) return null;
    return DateTime.tryParse(value)?.toUtc();
  }
}
