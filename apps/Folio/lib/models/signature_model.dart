import 'package:flutter/foundation.dart';

/// A single sampled point along a handwritten signature stroke.
///
/// Coordinates are stored normalized to `[0.0, 1.0]` relative to the capture
/// canvas so signatures scale cleanly to any PDF box or screen size.
@immutable
class SignaturePoint {
  const SignaturePoint(this.x, this.y);

  final double x;
  final double y;

  Map<String, Object?> toJson() => {
        'x': x,
        'y': y,
      };

  factory SignaturePoint.fromJson(Map<String, dynamic> json) {
    return SignaturePoint(
      (json['x'] as num).toDouble(),
      (json['y'] as num).toDouble(),
    );
  }
}

/// One continuous pen-down to pen-up ink stroke.
@immutable
class SignatureStroke {
  const SignatureStroke({
    required this.points,
    this.strokeWidth = 2.6,
  });

  final List<SignaturePoint> points;
  final double strokeWidth;

  bool get isEmpty => points.isEmpty;

  Map<String, Object?> toJson() => {
        'strokeWidth': strokeWidth,
        'points': [for (final p in points) p.toJson()],
      };

  factory SignatureStroke.fromJson(Map<String, dynamic> json) {
    final rawPoints = (json['points'] as List?) ?? const [];
    return SignatureStroke(
      strokeWidth: (json['strokeWidth'] as num?)?.toDouble() ?? 2.6,
      points: [
        for (final item in rawPoints)
          if (item is Map<String, dynamic>) SignaturePoint.fromJson(item),
      ],
    );
  }
}

/// Reusable household signature stored encrypted inside the Folio vault.
@immutable
class SavedSignature {
  const SavedSignature({
    required this.id,
    required this.label,
    required this.signerName,
    required this.strokes,
    required this.createdAt,
    this.inkHex = '#1F2937',
  });

  final String id;
  final String label;
  final String signerName;
  final List<SignatureStroke> strokes;
  final DateTime createdAt;
  final String inkHex;

  Map<String, Object?> toJson() => {
        'id': id,
        'label': label,
        'signerName': signerName,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'inkHex': inkHex,
        'strokes': [for (final s in strokes) s.toJson()],
      };

  factory SavedSignature.fromJson(Map<String, dynamic> json) {
    final rawStrokes = (json['strokes'] as List?) ?? const [];
    return SavedSignature(
      id: json['id'] as String,
      label: json['label'] as String,
      signerName: json['signerName'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
      inkHex: (json['inkHex'] as String?) ?? '#1F2937',
      strokes: [
        for (final item in rawStrokes)
          if (item is Map<String, dynamic>) SignatureStroke.fromJson(item),
      ],
    );
  }
}

/// Interactive form and signature stamp types placeable onto any PDF page.
enum PdfStampKind {
  signature(id: 'signature', label: 'Signature'),
  initials(id: 'initials', label: 'Initials'),
  date(id: 'date', label: 'Date'),
  checkmark(id: 'checkmark', label: 'Check'),
  textField(id: 'text_field', label: 'Text');

  const PdfStampKind({required this.id, required this.label});

  final String id;
  final String label;

  static PdfStampKind fromId(String? id) {
    for (final kind in values) {
      if (kind.id == id || kind.name == id) return kind;
    }
    return PdfStampKind.signature;
  }
}

/// A single interactive annotation or signature stamp positioned on a PDF page.
///
/// [x] and [y] are normalized coordinates in `[0.0, 1.0]` relative to the top-left
/// corner of the target page canvas, and [scale] adjusts rendered size cleanly.
@immutable
class PdfPlacedStamp {
  const PdfPlacedStamp({
    required this.id,
    required this.pageIndex,
    required this.x,
    required this.y,
    required this.kind,
    this.scale = 1.0,
    this.text = '',
    this.strokes = const [],
    this.inkHex = '#1F2937',
    this.signerName = '',
  });

  final String id;
  final int pageIndex;
  final double x;
  final double y;
  final double scale;
  final PdfStampKind kind;
  final String text;
  final List<SignatureStroke> strokes;
  final String inkHex;
  final String signerName;

  PdfPlacedStamp copyWith({
    String? id,
    int? pageIndex,
    double? x,
    double? y,
    double? scale,
    PdfStampKind? kind,
    String? text,
    List<SignatureStroke>? strokes,
    String? inkHex,
    String? signerName,
  }) {
    return PdfPlacedStamp(
      id: id ?? this.id,
      pageIndex: pageIndex ?? this.pageIndex,
      x: x ?? this.x,
      y: y ?? this.y,
      scale: scale ?? this.scale,
      kind: kind ?? this.kind,
      text: text ?? this.text,
      strokes: strokes ?? this.strokes,
      inkHex: inkHex ?? this.inkHex,
      signerName: signerName ?? this.signerName,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'pageIndex': pageIndex,
        'x': x,
        'y': y,
        'scale': scale,
        'kind': kind.id,
        'text': text,
        'inkHex': inkHex,
        'signerName': signerName,
        'strokes': [for (final s in strokes) s.toJson()],
      };

  factory PdfPlacedStamp.fromJson(Map<String, dynamic> json) {
    final rawStrokes = (json['strokes'] as List?) ?? const [];
    return PdfPlacedStamp(
      id: json['id'] as String,
      pageIndex: (json['pageIndex'] as num?)?.toInt() ?? 0,
      x: (json['x'] as num?)?.toDouble() ?? 0.5,
      y: (json['y'] as num?)?.toDouble() ?? 0.5,
      scale: (json['scale'] as num?)?.toDouble() ?? 1.0,
      kind: PdfStampKind.fromId(json['kind'] as String?),
      text: (json['text'] as String?) ?? '',
      inkHex: (json['inkHex'] as String?) ?? '#1F2937',
      signerName: (json['signerName'] as String?) ?? '',
      strokes: [
        for (final item in rawStrokes)
          if (item is Map<String, dynamic>) SignatureStroke.fromJson(item),
      ],
    );
  }
}
