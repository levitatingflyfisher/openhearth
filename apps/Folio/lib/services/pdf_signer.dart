import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../models/signature_model.dart';
import 'pdf_parser.dart';

/// Input specification for a single page assembled by the Multi-Page Scan Assembler.
@immutable
class ScannedPageInput {
  const ScannedPageInput({
    required this.title,
    required this.bodyText,
    this.rotationQuarterTurns = 0,
    this.enhanceHighContrastBw = false,
    this.caption = '',
  });

  final String title;
  final String bodyText;

  /// Clockwise 90-degree turns (`0`, `1`, `2`, `3`).
  final int rotationQuarterTurns;

  /// Renders crisp high-contrast black-and-white archival styling.
  final bool enhanceHighContrastBw;
  final String caption;

  int get normalizedQuarterTurns => ((rotationQuarterTurns % 4) + 4) % 4;
  int get rotationDegrees => normalizedQuarterTurns * 90;
  bool get isLandscape => normalizedQuarterTurns.isOdd;
}

/// Output of [PureDartPdfSigner.signDocument] and
/// [PureDartPdfSigner.stampMultiPageDocument]: standards-compliant `%PDF-1.4`
/// bytes plus cryptographic audit hashes for verification.
@immutable
class SignedPdfResult {
  const SignedPdfResult({
    required this.pdfBytes,
    required this.pdfSha256Hex,
    required this.auditHashHex,
    required this.originalDocumentSha256Hex,
    required this.signedAtIso8601,
    required this.signerName,
    required this.strokeCount,
    this.pageCount = 1,
    this.stampCount = 1,
    this.isWatermarked = false,
  });

  final Uint8List pdfBytes;
  final String pdfSha256Hex;
  final String auditHashHex;
  final String originalDocumentSha256Hex;
  final String signedAtIso8601;
  final String signerName;
  final int strokeCount;
  final int pageCount;
  final int stampCount;
  final bool isWatermarked;
}

/// Internal page payload handed to the multi-page `%PDF-1.4` assembler.
class _PdfPageSpec {
  const _PdfPageSpec({
    required this.widthPoints,
    required this.heightPoints,
    required this.contentStreamAscii,
  });

  final double widthPoints;
  final double heightPoints;
  final String contentStreamAscii;
}

/// Pure-Dart PDF 1.4 generator, multi-page scan assembler, vector ink stamper,
/// and diagonal verification watermark exporter.
///
/// Emits valid `%PDF-1.4` files with exact 10-digit byte-offset `xref` tables,
/// Standard-14 Type1 fonts (`/Helvetica`, `/Helvetica-Bold`, `/Courier`),
/// vector handwritten signature strokes (`m`/`l`/`S` path operators), exact
/// `(pageIndex, x, y, scale)` form stamps, optional diagonal verification
/// watermarks with metadata stripping, and a tamper-evident SHA-256 audit footer.
class PureDartPdfSigner {
  const PureDartPdfSigner();

  static const double _pageWidth = 612.0; // US Letter 8.5 in @ 72 pt
  static const double _pageHeight = 792.0; // US Letter 11 in @ 72 pt

  /// Generates a certified single-page signed `%PDF-1.4` document containing
  /// document metadata, optional body/OCR excerpt, vector handwritten ink
  /// strokes, printed signer name, ISO-8601 date stamp, and SHA-256 audit footer.
  SignedPdfResult signDocument({
    required String documentTitle,
    required String documentId,
    required String categoryLabel,
    required Uint8List originalBytes,
    required String signerName,
    required List<SignatureStroke> strokes,
    required DateTime signedAt,
    String bodyExcerpt = '',
    String inkHex = '#1F2937',
  }) {
    final cleanSigner = signerName.trim();
    if (cleanSigner.isEmpty) {
      throw ArgumentError('Signer name must not be empty');
    }
    final validStrokes = strokes.where((s) => s.points.isNotEmpty).toList();
    if (validStrokes.isEmpty) {
      throw ArgumentError('At least one ink stroke is required to sign');
    }

    final signedIso = signedAt.toUtc().toIso8601String();
    final originalHash = sha256.convert(originalBytes).toString();
    final strokeCanonical = jsonEncode(
      [for (final s in validStrokes) s.toJson()],
    );
    final auditMaterial =
        'folio.sig.v1|$documentId|$originalHash|$cleanSigner|$signedIso|$strokeCanonical';
    final auditHash = sha256.convert(utf8.encode(auditMaterial)).toString();

    final contentStream = _buildCertifiedSignPageStream(
      documentTitle: documentTitle,
      documentId: documentId,
      categoryLabel: categoryLabel,
      originalByteLength: originalBytes.length,
      originalHash: originalHash,
      bodyExcerpt: bodyExcerpt,
      signerName: cleanSigner,
      signedIso: signedIso,
      auditHash: auditHash,
      strokes: validStrokes,
      inkRgb: _parseHexRgb(inkHex),
    );

    final pdfBytes = _assembleMultiPagePdf14(
      pages: [
        _PdfPageSpec(
          widthPoints: _pageWidth,
          heightPoints: _pageHeight,
          contentStreamAscii: contentStream,
        ),
      ],
      title: documentTitle,
      author: cleanSigner,
      stripMetadata: false,
    );

    final pdfSha = sha256.convert(pdfBytes).toString();
    return SignedPdfResult(
      pdfBytes: pdfBytes,
      pdfSha256Hex: pdfSha,
      auditHashHex: auditHash,
      originalDocumentSha256Hex: originalHash,
      signedAtIso8601: signedIso,
      signerName: cleanSigner,
      strokeCount: validStrokes.length,
      pageCount: 1,
      stampCount: 1,
    );
  }

  /// Assembles multiple staged scanned pages into a single valid multi-page
  /// `%PDF-1.4` document with exact `xref` table, page rotation support, and
  /// optional high-contrast monochrome B&W document enhancement.
  Uint8List assembleMultiPagePdf({
    required String documentTitle,
    required List<ScannedPageInput> pages,
    String author = 'OpenHearth Folio',
  }) {
    if (pages.isEmpty) {
      throw ArgumentError('At least one page is required to assemble a PDF');
    }

    final specs = <_PdfPageSpec>[];
    for (var i = 0; i < pages.length; i++) {
      final page = pages[i];
      final width = page.isLandscape ? _pageHeight : _pageWidth;
      final height = page.isLandscape ? _pageWidth : _pageHeight;
      final stream = _buildScannedPageStream(
        documentTitle: documentTitle,
        pageNumber: i + 1,
        totalPages: pages.length,
        page: page,
        width: width,
        height: height,
      );
      specs.add(
        _PdfPageSpec(
          widthPoints: width,
          heightPoints: height,
          contentStreamAscii: stream,
        ),
      );
    }

    return _assembleMultiPagePdf14(
      pages: specs,
      title: documentTitle,
      author: author,
      stripMetadata: false,
    );
  }

  /// Burns exact `(pageIndex, x, y, scale)` interactive stamps (signatures,
  /// initials, dates, checkmarks, custom form text fields) onto a multi-page
  /// document and appends a tamper-evident SHA-256 audit footer on the final page.
  SignedPdfResult stampMultiPageDocument({
    required String documentTitle,
    required String documentId,
    required String categoryLabel,
    required Uint8List originalBytes,
    required List<ParsedPdfPage> pages,
    required List<PdfPlacedStamp> stamps,
    required String signerName,
    required DateTime signedAt,
    String? watermarkText,
    bool stripMetadata = false,
  }) {
    final cleanSigner = signerName.trim();
    if (cleanSigner.isEmpty) {
      throw ArgumentError('Signer name must not be empty');
    }
    if (pages.isEmpty) {
      throw ArgumentError('At least one document page is required');
    }
    if (stamps.isEmpty) {
      throw ArgumentError('At least one placed stamp is required');
    }

    final signedIso = signedAt.toUtc().toIso8601String();
    final originalHash = sha256.convert(originalBytes).toString();
    final stampsCanonical = jsonEncode([for (final s in stamps) s.toJson()]);
    final auditMaterial =
        'folio.multistamp.v1|$documentId|$originalHash|$cleanSigner|$signedIso|$stampsCanonical';
    final auditHash = sha256.convert(utf8.encode(auditMaterial)).toString();

    var totalStrokes = 0;
    for (final s in stamps) {
      totalStrokes += s.strokes.where((st) => st.points.isNotEmpty).length;
    }

    final specs = <_PdfPageSpec>[];
    for (var idx = 0; idx < pages.length; idx++) {
      final page = pages[idx];
      final width = page.widthPoints > 100 ? page.widthPoints : _pageWidth;
      final height = page.heightPoints > 100 ? page.heightPoints : _pageHeight;
      final pageStamps = stamps.where((s) => s.pageIndex == idx).toList();
      final isFinalPage = idx == pages.length - 1;

      final buf = StringBuffer();
      _writeParsedPageBaseContent(
        buf,
        page: page,
        width: width,
        height: height,
        documentTitle: documentTitle,
        pageNumber: idx + 1,
        totalPages: pages.length,
        reserveFooterSpace: isFinalPage,
      );

      for (final stamp in pageStamps) {
        _writePlacedStamp(
          buf,
          stamp: stamp,
          pageWidth: width,
          pageHeight: height,
        );
      }

      if (watermarkText != null && watermarkText.trim().isNotEmpty) {
        _writeDiagonalWatermark(
          buf,
          text: watermarkText.trim(),
          pageWidth: width,
          pageHeight: height,
        );
      }

      if (isFinalPage) {
        _writeCompactAuditFooter(
          buf,
          pageWidth: width,
          signerName: cleanSigner,
          signedIso: signedIso,
          auditHash: auditHash,
          originalHash: originalHash,
          stampCount: stamps.length,
        );
      }

      specs.add(
        _PdfPageSpec(
          widthPoints: width,
          heightPoints: height,
          contentStreamAscii: buf.toString(),
        ),
      );
    }

    final pdfBytes = _assembleMultiPagePdf14(
      pages: specs,
      title: documentTitle,
      author: cleanSigner,
      stripMetadata: stripMetadata,
    );

    return SignedPdfResult(
      pdfBytes: pdfBytes,
      pdfSha256Hex: sha256.convert(pdfBytes).toString(),
      auditHashHex: auditHash,
      originalDocumentSha256Hex: originalHash,
      signedAtIso8601: signedIso,
      signerName: cleanSigner,
      strokeCount: totalStrokes,
      pageCount: specs.length,
      stampCount: stamps.length,
      isWatermarked: watermarkText != null && watermarkText.trim().isNotEmpty,
    );
  }

  /// Exports a verification copy of [pages] with a diagonal watermark burned
  /// across every page and optional `/Info` metadata stripping for safe sharing
  /// with schools, clinics, or landlords.
  Uint8List exportWatermarkedCopy({
    required String documentTitle,
    required List<ParsedPdfPage> pages,
    required DateTime exportedAt,
    String? customWatermarkText,
    bool stripMetadata = true,
  }) {
    if (pages.isEmpty) {
      throw ArgumentError('At least one page is required for watermarked export');
    }

    final utc = exportedAt.toUtc();
    final dateStr =
        '${utc.year.toString().padLeft(4, '0')}-${utc.month.toString().padLeft(2, '0')}-${utc.day.toString().padLeft(2, '0')}';
    final watermark = (customWatermarkText != null &&
            customWatermarkText.trim().isNotEmpty)
        ? customWatermarkText.trim()
        : 'COPY - FOR VERIFICATION ONLY - $dateStr';

    final specs = <_PdfPageSpec>[];
    for (var i = 0; i < pages.length; i++) {
      final page = pages[i];
      final width = page.widthPoints > 100 ? page.widthPoints : _pageWidth;
      final height = page.heightPoints > 100 ? page.heightPoints : _pageHeight;
      final buf = StringBuffer();

      _writeParsedPageBaseContent(
        buf,
        page: page,
        width: width,
        height: height,
        documentTitle: stripMetadata ? 'Verification Copy' : documentTitle,
        pageNumber: i + 1,
        totalPages: pages.length,
        reserveFooterSpace: false,
      );

      _writeDiagonalWatermark(
        buf,
        text: watermark,
        pageWidth: width,
        pageHeight: height,
      );

      specs.add(
        _PdfPageSpec(
          widthPoints: width,
          heightPoints: height,
          contentStreamAscii: buf.toString(),
        ),
      );
    }

    return _assembleMultiPagePdf14(
      pages: specs,
      title: documentTitle,
      author: 'OpenHearth Folio',
      stripMetadata: stripMetadata,
    );
  }

  /// Verifies basic structural integrity of a generated `%PDF-1.4` byte buffer,
  /// checking header, `xref`, `startxref`, `%%EOF`, and exact object offsets.
  static bool verifyPdfStructure(Uint8List bytes) {
    final text = latin1.decode(bytes, allowInvalid: true);
    if (!text.startsWith('%PDF-1.4\n')) return false;
    if (!text.trimRight().endsWith('%%EOF')) return false;

    final startXrefMatch = RegExp(r'startxref\n(\d+)\n%%EOF').firstMatch(text);
    if (startXrefMatch == null) return false;
    final xrefOffset = int.tryParse(startXrefMatch.group(1)!);
    if (xrefOffset == null || xrefOffset <= 0 || xrefOffset >= bytes.length) {
      return false;
    }
    final tail = text.substring(xrefOffset);
    if (!tail.startsWith('xref\n')) return false;

    final entryMatches = RegExp(r'^(\d{10}) 00000 n $', multiLine: true)
        .allMatches(tail)
        .toList();
    if (entryMatches.isEmpty) return false;

    for (var i = 0; i < entryMatches.length; i++) {
      final offset = int.parse(entryMatches[i].group(1)!);
      if (offset <= 0 || offset >= bytes.length) return false;
      final expectedHeader = '${i + 1} 0 obj';
      if (!text.startsWith(expectedHeader, offset)) return false;
    }
    return true;
  }

  static String _buildScannedPageStream({
    required String documentTitle,
    required int pageNumber,
    required int totalPages,
    required ScannedPageInput page,
    required double width,
    required double height,
  }) {
    final buf = StringBuffer();
    final bw = page.enhanceHighContrastBw;

    // Page background and clean archival or Crisp B&W framing
    buf.writeln('q');
    if (bw) {
      buf.writeln('1.0 1.0 1.0 rg');
      buf.writeln('0 0 ${width.toStringAsFixed(1)} ${height.toStringAsFixed(1)} re f');
      buf.writeln('0.0 0.0 0.0 RG');
      buf.writeln('1.2 w');
      buf.writeln(
        '36 36 ${(width - 72).toStringAsFixed(1)} ${(height - 72).toStringAsFixed(1)} re S',
      );
    } else {
      buf.writeln('0.961 0.937 0.902 rg');
      buf.writeln('44 ${(height - 86).toStringAsFixed(1)} ${(width - 88).toStringAsFixed(1)} 42 re f');
      buf.writeln('0.620 0.302 0.173 rg');
      buf.writeln('44 ${(height - 86).toStringAsFixed(1)} 5 42 re f');
    }
    buf.writeln('Q');

    // Header
    final headerTextColor = bw ? '0.0 0.0 0.0 rg' : '0.173 0.094 0.063 rg';
    final subTextColor = bw ? '0.15 0.15 0.15 rg' : '0.35 0.28 0.22 rg';
    buf.writeln('BT');
    buf.writeln(headerTextColor);
    buf.writeln('/F2 15 Tf');
    buf.writeln('1 0 0 1 56 ${(height - 62).toStringAsFixed(1)} Tm');
    final heading = page.title.trim().isNotEmpty ? page.title.trim() : documentTitle;
    buf.writeln('(${_escapePdfText(_truncate(heading, 62))}) Tj');
    buf.writeln(subTextColor);
    buf.writeln('/F1 9 Tf');
    buf.writeln('1 0 0 1 56 ${(height - 78).toStringAsFixed(1)} Tm');
    final modeTag = bw ? 'Crisp B&W Enhanced' : 'Standard Archival Scan';
    final rotTag = page.rotationDegrees == 0 ? '' : ' | Rotated ${page.rotationDegrees} deg';
    buf.writeln(
      '(${_escapePdfText('$documentTitle | Page $pageNumber of $totalPages | $modeTag$rotTag')}) Tj',
    );
    buf.writeln('ET');

    // Divider
    buf.writeln('q');
    buf.writeln(bw ? '0.0 0.0 0.0 RG' : '0.80 0.75 0.68 RG');
    buf.writeln(bw ? '1.0 w' : '0.75 w');
    buf.writeln('44 ${(height - 96).toStringAsFixed(1)} m ${(width - 44).toStringAsFixed(1)} ${(height - 96).toStringAsFixed(1)} l S');
    buf.writeln('Q');

    // Body text
    final charsPerLine = page.isLandscape ? 104 : 80;
    final maxLines = page.isLandscape ? 28 : 40;
    final body = page.bodyText.trim().isEmpty
        ? 'Scanned page $pageNumber captured offline by OpenHearth Folio.'
        : page.bodyText.trim();
    final lines = _wrapMultilineText(
      body,
      maxCharsPerLine: charsPerLine,
      maxLines: maxLines,
    );

    var cursorY = height - 120.0;
    buf.writeln('BT');
    buf.writeln(bw ? '0.0 0.0 0.0 rg' : '0.15 0.12 0.10 rg');
    buf.writeln('/F1 10.5 Tf');
    for (final line in lines) {
      if (cursorY < 62) break;
      buf.writeln('1 0 0 1 52 ${cursorY.toStringAsFixed(1)} Tm');
      buf.writeln('(${_escapePdfText(line)}) Tj');
      cursorY -= 15.0;
    }
    buf.writeln('ET');

    // Footer caption / page number
    buf.writeln('BT');
    buf.writeln(subTextColor);
    buf.writeln('/F3 8.5 Tf');
    buf.writeln('1 0 0 1 52 46 Tm');
    final footerText = page.caption.trim().isNotEmpty
        ? '${page.caption.trim()}  |  Page $pageNumber/$totalPages'
        : 'OpenHearth Folio Multi-Page Scan  |  Page $pageNumber of $totalPages';
    buf.writeln('(${_escapePdfText(_truncate(footerText, 88))}) Tj');
    buf.writeln('ET');

    return buf.toString();
  }

  static void _writeParsedPageBaseContent(
    StringBuffer buf, {
    required ParsedPdfPage page,
    required double width,
    required double height,
    required String documentTitle,
    required int pageNumber,
    required int totalPages,
    required bool reserveFooterSpace,
  }) {
    final minY = reserveFooterSpace ? 116.0 : 54.0;

    // Subtle page header rule
    buf.writeln('BT');
    buf.writeln('0.42 0.36 0.30 rg');
    buf.writeln('/F1 8.5 Tf');
    buf.writeln('1 0 0 1 48 ${(height - 34).toStringAsFixed(1)} Tm');
    buf.writeln(
      '(${_escapePdfText(_truncate('$documentTitle  |  Page $pageNumber of $totalPages', 84))}) Tj',
    );
    buf.writeln('ET');

    buf.writeln('q');
    buf.writeln('0.85 0.81 0.76 RG');
    buf.writeln('0.6 w');
    buf.writeln('48 ${(height - 42).toStringAsFixed(1)} m ${(width - 48).toStringAsFixed(1)} ${(height - 42).toStringAsFixed(1)} l S');
    buf.writeln('Q');

    // Render page text lines cleanly
    final lines = page.lines.isNotEmpty
        ? page.lines
        : _wrapMultilineText(
            page.plainText,
            maxCharsPerLine: width > 650 ? 96 : 78,
            maxLines: 44,
          );

    var cursorY = height - 66.0;
    buf.writeln('BT');
    buf.writeln('0.14 0.11 0.09 rg');
    for (var i = 0; i < lines.length; i++) {
      if (cursorY < minY) break;
      final line = lines[i];
      if (line.trim().isEmpty) {
        cursorY -= 10.0;
        continue;
      }
      final isLead = i == 0 && pageNumber == 1;
      buf.writeln(isLead ? '/F2 12 Tf' : '/F1 10 Tf');
      buf.writeln('1 0 0 1 52 ${cursorY.toStringAsFixed(1)} Tm');
      buf.writeln('(${_escapePdfText(_truncate(line, 88))}) Tj');
      cursorY -= isLead ? 18.0 : 14.0;
    }
    buf.writeln('ET');
  }

  static void _writePlacedStamp(
    StringBuffer buf, {
    required PdfPlacedStamp stamp,
    required double pageWidth,
    required double pageHeight,
  }) {
    final rgb = _parseHexRgb(stamp.inkHex);
    final scale = stamp.scale.clamp(0.5, 2.2);
    final centerX = stamp.x.clamp(0.06, 0.94) * pageWidth;
    final centerY = (1.0 - stamp.y.clamp(0.06, 0.94)) * pageHeight;

    switch (stamp.kind) {
      case PdfStampKind.signature:
        final boxW = 160.0 * scale;
        final boxH = 54.0 * scale;
        final left = (centerX - boxW / 2).clamp(18.0, pageWidth - boxW - 18.0);
        final bottom = (centerY - boxH / 2).clamp(24.0, pageHeight - boxH - 24.0);

        buf.writeln('q');
        buf.writeln(
          '${rgb.r.toStringAsFixed(3)} ${rgb.g.toStringAsFixed(3)} ${rgb.b.toStringAsFixed(3)} RG',
        );
        buf.writeln('1 J');
        buf.writeln('1 j');
        for (final stroke in stamp.strokes) {
          if (stroke.points.isEmpty) continue;
          final w = (stroke.strokeWidth * scale * 0.85).clamp(1.0, 5.5);
          buf.writeln('${w.toStringAsFixed(2)} w');
          final first = stroke.points.first;
          final sx = left + first.x.clamp(0.0, 1.0) * boxW;
          final sy = bottom + 12.0 + (1.0 - first.y.clamp(0.0, 1.0)) * (boxH - 14.0);
          buf.writeln('${sx.toStringAsFixed(2)} ${sy.toStringAsFixed(2)} m');
          if (stroke.points.length == 1) {
            buf.writeln('${(sx + 0.6).toStringAsFixed(2)} ${sy.toStringAsFixed(2)} l');
          } else {
            for (var i = 1; i < stroke.points.length; i++) {
              final p = stroke.points[i];
              final px = left + p.x.clamp(0.0, 1.0) * boxW;
              final py =
                  bottom + 12.0 + (1.0 - p.y.clamp(0.0, 1.0)) * (boxH - 14.0);
              buf.writeln('${px.toStringAsFixed(2)} ${py.toStringAsFixed(2)} l');
            }
          }
          buf.writeln('S');
        }
        // Subtle signature baseline
        buf.writeln('0.65 0.60 0.54 RG');
        buf.writeln('0.6 w');
        buf.writeln('${left.toStringAsFixed(1)} ${(bottom + 11).toStringAsFixed(1)} m ${(left + boxW).toStringAsFixed(1)} ${(bottom + 11).toStringAsFixed(1)} l S');
        buf.writeln('Q');

        if (stamp.signerName.trim().isNotEmpty) {
          buf.writeln('BT');
          buf.writeln(
            '${rgb.r.toStringAsFixed(3)} ${rgb.g.toStringAsFixed(3)} ${rgb.b.toStringAsFixed(3)} rg',
          );
          buf.writeln('/F1 ${(8.0 * scale).clamp(6.5, 13.0).toStringAsFixed(1)} Tf');
          buf.writeln('1 0 0 1 ${left.toStringAsFixed(1)} ${(bottom + 1.5).toStringAsFixed(1)} Tm');
          buf.writeln('(${_escapePdfText(_truncate(stamp.signerName.trim(), 32))}) Tj');
          buf.writeln('ET');
        }

      case PdfStampKind.initials:
        final label = stamp.text.trim().isEmpty ? 'IN' : _truncate(stamp.text.trim(), 6);
        final w = 44.0 * scale;
        final h = 26.0 * scale;
        final left = (centerX - w / 2).clamp(16.0, pageWidth - w - 16.0);
        final bottom = (centerY - h / 2).clamp(20.0, pageHeight - h - 20.0);
        buf.writeln('q');
        buf.writeln(
          '${rgb.r.toStringAsFixed(3)} ${rgb.g.toStringAsFixed(3)} ${rgb.b.toStringAsFixed(3)} RG',
        );
        buf.writeln('1.1 w');
        buf.writeln('${left.toStringAsFixed(1)} ${bottom.toStringAsFixed(1)} ${w.toStringAsFixed(1)} ${h.toStringAsFixed(1)} re S');
        buf.writeln('Q');
        buf.writeln('BT');
        buf.writeln(
          '${rgb.r.toStringAsFixed(3)} ${rgb.g.toStringAsFixed(3)} ${rgb.b.toStringAsFixed(3)} rg',
        );
        buf.writeln('/F2 ${(12.0 * scale).clamp(8.0, 22.0).toStringAsFixed(1)} Tf');
        buf.writeln('1 0 0 1 ${(left + 8 * scale).toStringAsFixed(1)} ${(bottom + 8 * scale).toStringAsFixed(1)} Tm');
        buf.writeln('(${_escapePdfText(label)}) Tj');
        buf.writeln('ET');

      case PdfStampKind.date:
        final dateText = stamp.text.trim().isEmpty ? '2026-01-01' : _truncate(stamp.text.trim(), 24);
        final fontSize = (10.5 * scale).clamp(7.5, 18.0);
        final left = (centerX - 42.0 * scale).clamp(16.0, pageWidth - 90.0);
        final bottom = (centerY - 6.0 * scale).clamp(20.0, pageHeight - 24.0);
        buf.writeln('BT');
        buf.writeln(
          '${rgb.r.toStringAsFixed(3)} ${rgb.g.toStringAsFixed(3)} ${rgb.b.toStringAsFixed(3)} rg',
        );
        buf.writeln('/F3 ${fontSize.toStringAsFixed(1)} Tf');
        buf.writeln('1 0 0 1 ${left.toStringAsFixed(1)} ${bottom.toStringAsFixed(1)} Tm');
        buf.writeln('(${_escapePdfText(dateText)}) Tj');
        buf.writeln('ET');

      case PdfStampKind.checkmark:
        final size = 18.0 * scale;
        final x0 = (centerX - size * 0.45).clamp(16.0, pageWidth - size - 16.0);
        final y0 = centerY.clamp(20.0, pageHeight - size - 20.0);
        buf.writeln('q');
        buf.writeln(
          '${rgb.r.toStringAsFixed(3)} ${rgb.g.toStringAsFixed(3)} ${rgb.b.toStringAsFixed(3)} RG',
        );
        buf.writeln('${(2.4 * scale).clamp(1.4, 5.0).toStringAsFixed(2)} w');
        buf.writeln('1 J 1 j');
        buf.writeln('${x0.toStringAsFixed(2)} ${y0.toStringAsFixed(2)} m');
        buf.writeln('${(x0 + size * 0.34).toStringAsFixed(2)} ${(y0 - size * 0.38).toStringAsFixed(2)} l');
        buf.writeln('${(x0 + size).toStringAsFixed(2)} ${(y0 + size * 0.48).toStringAsFixed(2)} l');
        buf.writeln('S');
        buf.writeln('Q');

      case PdfStampKind.textField:
        final text = stamp.text.trim().isEmpty ? 'Field' : _truncate(stamp.text.trim(), 64);
        final fontSize = (10.5 * scale).clamp(7.5, 18.0);
        final left = (centerX - 48.0 * scale).clamp(16.0, pageWidth - 100.0);
        final bottom = (centerY - 6.0 * scale).clamp(20.0, pageHeight - 24.0);
        buf.writeln('BT');
        buf.writeln(
          '${rgb.r.toStringAsFixed(3)} ${rgb.g.toStringAsFixed(3)} ${rgb.b.toStringAsFixed(3)} rg',
        );
        buf.writeln('/F1 ${fontSize.toStringAsFixed(1)} Tf');
        buf.writeln('1 0 0 1 ${left.toStringAsFixed(1)} ${bottom.toStringAsFixed(1)} Tm');
        buf.writeln('(${_escapePdfText(text)}) Tj');
        buf.writeln('ET');
    }
  }

  static void _writeDiagonalWatermark(
    StringBuffer buf, {
    required String text,
    required double pageWidth,
    required double pageHeight,
  }) {
    // 35-degree diagonal watermark across the center of the page
    const angleRad = 35.0 * math.pi / 180.0;
    final cosA = math.cos(angleRad).toStringAsFixed(4);
    final sinA = math.sin(angleRad).toStringAsFixed(4);
    final negSinA = (-math.sin(angleRad)).toStringAsFixed(4);
    final tx = (pageWidth * 0.14).toStringAsFixed(1);
    final ty = (pageHeight * 0.30).toStringAsFixed(1);
    final clean = _truncate(text, 60);

    buf.writeln('q');
    buf.writeln('0.78 0.78 0.78 rg');
    buf.writeln('BT');
    buf.writeln('/F2 22 Tf');
    buf.writeln('$cosA $sinA $negSinA $cosA $tx $ty Tm');
    buf.writeln('(${_escapePdfText(clean)}) Tj');
    buf.writeln('ET');
    buf.writeln('Q');
  }

  static void _writeCompactAuditFooter(
    StringBuffer buf, {
    required double pageWidth,
    required String signerName,
    required String signedIso,
    required String auditHash,
    required String originalHash,
    required int stampCount,
  }) {
    final boxW = pageWidth - 96.0;
    buf.writeln('q');
    buf.writeln('0.961 0.937 0.902 rg');
    buf.writeln('48 34 ${boxW.toStringAsFixed(1)} 68 re f');
    buf.writeln('0.78 0.72 0.63 RG');
    buf.writeln('0.75 w');
    buf.writeln('48 34 ${boxW.toStringAsFixed(1)} 68 re S');
    buf.writeln('Q');

    buf.writeln('BT');
    buf.writeln('0.173 0.094 0.063 rg');
    buf.writeln('/F2 8.5 Tf');
    buf.writeln('1 0 0 1 56 88 Tm');
    buf.writeln(
      '(${_escapePdfText('OPENHEARTH FOLIO SIGNED REVISION | Signer: $signerName | Stamps: $stampCount')}) Tj',
    );
    buf.writeln('/F3 7.5 Tf');
    buf.writeln('1 0 0 1 56 74 Tm');
    buf.writeln('(${_escapePdfText('Audit SHA-256: $auditHash')}) Tj');
    buf.writeln('1 0 0 1 56 61 Tm');
    buf.writeln('(${_escapePdfText('Source SHA-256: $originalHash')}) Tj');
    buf.writeln('1 0 0 1 56 48 Tm');
    buf.writeln('(${_escapePdfText('Date (UTC ISO-8601): $signedIso')}) Tj');
    buf.writeln('ET');
  }

  static String _buildCertifiedSignPageStream({
    required String documentTitle,
    required String documentId,
    required String categoryLabel,
    required int originalByteLength,
    required String originalHash,
    required String bodyExcerpt,
    required String signerName,
    required String signedIso,
    required String auditHash,
    required List<SignatureStroke> strokes,
    required ({double r, double g, double b}) inkRgb,
  }) {
    final buf = StringBuffer();

    // Warm archival header band
    buf.writeln('q');
    buf.writeln('0.961 0.937 0.902 rg'); // linen100
    buf.writeln('48 704 516 52 re f');
    buf.writeln('0.620 0.302 0.173 rg'); // hearth500 accent bar
    buf.writeln('48 704 6 52 re f');
    buf.writeln('Q');

    // Header title
    buf.writeln('BT');
    buf.writeln('0.173 0.094 0.063 rg');
    buf.writeln('/F2 17 Tf');
    buf.writeln('66 734 Td');
    buf.writeln('(${_escapePdfText(_truncate(documentTitle, 56))}) Tj');
    buf.writeln('/F1 10 Tf');
    buf.writeln('0 -18 Td');
    buf.writeln(
      '(${_escapePdfText('OpenHearth Folio Signed Document  |  Category: $categoryLabel')}) Tj',
    );
    buf.writeln('ET');

    // Document metadata block
    var cursorY = 680.0;
    final metaLines = <String>[
      'Document ID: $documentId',
      'Original Size: $originalByteLength bytes',
      'Original SHA-256: $originalHash',
    ];
    buf.writeln('BT');
    buf.writeln('0.302 0.243 0.180 rg');
    buf.writeln('/F3 9 Tf');
    for (final line in metaLines) {
      buf.writeln('1 0 0 1 54 ${cursorY.toStringAsFixed(1)} Tm');
      buf.writeln('(${_escapePdfText(line)}) Tj');
      cursorY -= 14;
    }
    buf.writeln('ET');

    // Divider line
    buf.writeln('q');
    buf.writeln('0.80 0.75 0.68 RG');
    buf.writeln('0.8 w');
    buf.writeln('48 ${(cursorY - 6).toStringAsFixed(1)} m 564 ${(cursorY - 6).toStringAsFixed(1)} l S');
    buf.writeln('Q');

    // Optional excerpt / OCR text section
    cursorY -= 28;
    buf.writeln('BT');
    buf.writeln('0.173 0.094 0.063 rg');
    buf.writeln('/F2 11 Tf');
    buf.writeln('1 0 0 1 54 ${cursorY.toStringAsFixed(1)} Tm');
    buf.writeln('(Document Summary & Extracted Text) Tj');
    buf.writeln('ET');
    cursorY -= 18;

    final cleanExcerpt = bodyExcerpt.trim().isEmpty
        ? 'Encrypted vault document certified locally on device with zero network transfer.'
        : bodyExcerpt.trim();
    final wrappedLines = _wrapText(cleanExcerpt, maxCharsPerLine: 82, maxLines: 14);

    buf.writeln('BT');
    buf.writeln('0.20 0.15 0.11 rg');
    buf.writeln('/F1 10 Tf');
    for (final line in wrappedLines) {
      buf.writeln('1 0 0 1 54 ${cursorY.toStringAsFixed(1)} Tm');
      buf.writeln('(${_escapePdfText(line)}) Tj');
      cursorY -= 14;
    }
    buf.writeln('ET');

    // Signature box geometry
    const boxX = 54.0;
    const boxY = 178.0;
    const boxW = 504.0;
    const boxH = 148.0;

    // Signature panel frame
    buf.writeln('q');
    buf.writeln('0.984 0.973 0.957 rg'); // linen50
    buf.writeln('$boxX $boxY $boxW $boxH re f');
    buf.writeln('0.549 0.482 0.396 RG'); // linen500 border
    buf.writeln('1.0 w');
    buf.writeln('$boxX $boxY $boxW $boxH re S');

    // Baseline rule inside signature box
    const baselineY = boxY + 42.0;
    buf.writeln('0.78 0.72 0.63 RG');
    buf.writeln('0.75 w');
    buf.writeln('${boxX + 18} $baselineY m ${boxX + boxW - 18} $baselineY l S');
    buf.writeln('Q');

    // Box label
    buf.writeln('BT');
    buf.writeln('0.302 0.243 0.180 rg');
    buf.writeln('/F2 9 Tf');
    buf.writeln('1 0 0 1 ${(boxX + 14).toStringAsFixed(1)} ${(boxY + boxH - 18).toStringAsFixed(1)} Tm');
    buf.writeln('(HANDWRITTEN SIGNATURE) Tj');
    buf.writeln('ET');

    // Vector handwritten ink strokes mapped into signature pad sub-box
    const inkLeft = boxX + 22.0;
    const inkBottom = baselineY + 4.0;
    const inkWidth = boxW - 44.0;
    const inkHeight = boxH - 72.0;

    buf.writeln('q');
    buf.writeln(
      '${inkRgb.r.toStringAsFixed(3)} ${inkRgb.g.toStringAsFixed(3)} ${inkRgb.b.toStringAsFixed(3)} RG',
    );
    buf.writeln('1 J'); // round line cap
    buf.writeln('1 j'); // round line join

    for (final stroke in strokes) {
      if (stroke.points.isEmpty) continue;
      final width = stroke.strokeWidth.clamp(1.0, 6.0);
      buf.writeln('${width.toStringAsFixed(2)} w');

      final first = stroke.points.first;
      final sx = inkLeft + first.x.clamp(0.0, 1.0) * inkWidth;
      final sy = inkBottom + (1.0 - first.y.clamp(0.0, 1.0)) * inkHeight;
      buf.writeln('${sx.toStringAsFixed(2)} ${sy.toStringAsFixed(2)} m');

      if (stroke.points.length == 1) {
        buf.writeln('${(sx + 0.5).toStringAsFixed(2)} ${sy.toStringAsFixed(2)} l');
      } else {
        for (var i = 1; i < stroke.points.length; i++) {
          final p = stroke.points[i];
          final px = inkLeft + p.x.clamp(0.0, 1.0) * inkWidth;
          final py = inkBottom + (1.0 - p.y.clamp(0.0, 1.0)) * inkHeight;
          buf.writeln('${px.toStringAsFixed(2)} ${py.toStringAsFixed(2)} l');
        }
      }
      buf.writeln('S');
    }
    buf.writeln('Q');

    // Printed signer name & ISO-8601 timestamp inside signature box footer
    buf.writeln('BT');
    buf.writeln('0.173 0.094 0.063 rg');
    buf.writeln('/F2 10 Tf');
    buf.writeln('1 0 0 1 ${(boxX + 18).toStringAsFixed(1)} ${(boxY + 22).toStringAsFixed(1)} Tm');
    buf.writeln('(${_escapePdfText('Signed by: $signerName')}) Tj');
    buf.writeln('/F3 9 Tf');
    buf.writeln('1 0 0 1 ${(boxX + 18).toStringAsFixed(1)} ${(boxY + 9).toStringAsFixed(1)} Tm');
    buf.writeln('(${_escapePdfText('Date (UTC ISO-8601): $signedIso')}) Tj');
    buf.writeln('ET');

    // Tamper-evident SHA-256 audit footer
    buf.writeln('q');
    buf.writeln('0.961 0.937 0.902 rg');
    buf.writeln('48 56 516 92 re f');
    buf.writeln('0.78 0.72 0.63 RG');
    buf.writeln('0.75 w');
    buf.writeln('48 56 516 92 re S');
    buf.writeln('Q');

    buf.writeln('BT');
    buf.writeln('0.173 0.094 0.063 rg');
    buf.writeln('/F2 9 Tf');
    buf.writeln('1 0 0 1 58 131 Tm');
    buf.writeln('(TAMPER-EVIDENT CRYPTOGRAPHIC AUDIT FOOTER) Tj');
    buf.writeln('/F3 8 Tf');
    buf.writeln('1 0 0 1 58 114 Tm');
    buf.writeln('(${_escapePdfText('Audit SHA-256: $auditHash')}) Tj');
    buf.writeln('1 0 0 1 58 100 Tm');
    buf.writeln('(${_escapePdfText('Source SHA-256: $originalHash')}) Tj');
    buf.writeln('1 0 0 1 58 86 Tm');
    buf.writeln(
      '(${_escapePdfText('Signed offline by OpenHearth Folio | Strokes: ${strokes.length} | Timestamp: $signedIso')}) Tj',
    );
    buf.writeln('1 0 0 1 58 70 Tm');
    buf.writeln(
      '(Any alteration to content, signer identity, timestamp, or strokes invalidates the Audit SHA-256.) Tj',
    );
    buf.writeln('ET');

    return buf.toString();
  }

  /// Writes a valid multi-page `%PDF-1.4` file with contiguous object numbers
  /// `1..N`, shared Standard-14 font resources, exact `xref` byte offsets, and
  /// optional `/Info` metadata stripping.
  static Uint8List _assembleMultiPagePdf14({
    required List<_PdfPageSpec> pages,
    required String title,
    required String author,
    required bool stripMetadata,
  }) {
    // Object numbering layout:
    // 1: Catalog
    // 2: Pages
    // 3: Font /F1 Helvetica
    // 4: Font /F2 Helvetica-Bold
    // 5: Font /F3 Courier
    // For page i (0..k-1):
    //   pageObjId    = 6 + i * 2
    //   contentObjId = 7 + i * 2
    // Optional Info dict (when !stripMetadata):
    //   infoObjId    = 6 + k * 2
    final pageObjIds = <int>[
      for (var i = 0; i < pages.length; i++) 6 + i * 2,
    ];
    final kidsRef = pageObjIds.map((id) => '$id 0 R').join(' ');

    final objects = <String>[
      // 1: Catalog
      '<< /Type /Catalog /Pages 2 0 R >>',
      // 2: Pages
      '<< /Type /Pages /Kids [$kidsRef] /Count ${pages.length} >>',
      // 3: Helvetica
      '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
      // 4: Helvetica-Bold
      '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>',
      // 5: Courier
      '<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>',
    ];

    for (var i = 0; i < pages.length; i++) {
      final page = pages[i];
      final contentObjId = 7 + i * 2;
      final contentBytes = latin1.encode(page.contentStreamAscii);

      // Page object
      objects.add(
        '<< /Type /Page /Parent 2 0 R '
        '/MediaBox [0 0 ${page.widthPoints.round()} ${page.heightPoints.round()}] '
        '/Resources << /Font << /F1 3 0 R /F2 4 0 R /F3 5 0 R >> >> '
        '/Contents $contentObjId 0 R >>',
      );
      // Content stream object
      objects.add(
        '<< /Length ${contentBytes.length} >>\nstream\n${page.contentStreamAscii}\nendstream',
      );
    }

    int? infoObjId;
    if (!stripMetadata) {
      infoObjId = objects.length + 1;
      objects.add(
        '<< /Title (${_escapePdfText(title)}) /Author (${_escapePdfText(author)}) '
        '/Producer (OpenHearth Folio Pure-Dart PDF 1.4 Signer) >>',
      );
    }

    final out = BytesBuilder(copy: false);
    // Header + binary marker comment
    out.add(latin1.encode('%PDF-1.4\n'));
    out.add(const [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]);

    final offsets = <int>[];
    for (var i = 0; i < objects.length; i++) {
      offsets.add(out.length);
      final objNumber = i + 1;
      out.add(latin1.encode('$objNumber 0 obj\n${objects[i]}\nendobj\n'));
    }

    final xrefOffset = out.length;
    out.add(latin1.encode('xref\n0 ${objects.length + 1}\n'));
    out.add(latin1.encode('0000000000 65535 f \n'));
    for (final offset in offsets) {
      final padded = offset.toString().padLeft(10, '0');
      out.add(latin1.encode('$padded 00000 n \n'));
    }

    final infoTrailer = infoObjId == null ? '' : ' /Info $infoObjId 0 R';
    out.add(
      latin1.encode(
        'trailer\n'
        '<< /Size ${objects.length + 1} /Root 1 0 R$infoTrailer >>\n'
        'startxref\n'
        '$xrefOffset\n'
        '%%EOF\n',
      ),
    );
    return out.takeBytes();
  }

  /// Escapes PDF literal string delimiters and restricts to safe printable ASCII.
  static String _escapePdfText(String input) {
    final buf = StringBuffer();
    for (final code in input.runes) {
      if (code == 0x5C) {
        buf.write(r'\\');
      } else if (code == 0x28) {
        buf.write(r'\(');
      } else if (code == 0x29) {
        buf.write(r'\)');
      } else if (code >= 0x20 && code <= 0x7E) {
        buf.writeCharCode(code);
      } else if (code == 0x09 || code == 0x0A || code == 0x0D) {
        buf.write(' ');
      } else {
        buf.write('?');
      }
    }
    return buf.toString();
  }

  static String _truncate(String text, int maxChars) {
    final cleaned = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.length <= maxChars) return cleaned;
    return '${cleaned.substring(0, maxChars - 3).trimRight()}...';
  }

  static List<String> _wrapText(
    String text, {
    required int maxCharsPerLine,
    required int maxLines,
  }) {
    final words = text.replaceAll(RegExp(r'\s+'), ' ').trim().split(' ');
    final lines = <String>[];
    var current = StringBuffer();

    for (final word in words) {
      if (word.isEmpty) continue;
      if (current.isEmpty) {
        current.write(word);
      } else if (current.length + 1 + word.length <= maxCharsPerLine) {
        current.write(' $word');
      } else {
        lines.add(current.toString());
        if (lines.length >= maxLines) {
          lines[maxLines - 1] = _truncate(lines[maxLines - 1], maxCharsPerLine);
          return lines;
        }
        current = StringBuffer(word);
      }
    }
    if (current.isNotEmpty && lines.length < maxLines) {
      lines.add(current.toString());
    }
    return lines;
  }

  static List<String> _wrapMultilineText(
    String text, {
    required int maxCharsPerLine,
    required int maxLines,
  }) {
    final out = <String>[];
    for (final paragraph in text.split(RegExp(r'\r?\n'))) {
      if (out.length >= maxLines) break;
      final trimmed = paragraph.trim();
      if (trimmed.isEmpty) {
        if (out.isNotEmpty && out.last.isNotEmpty) {
          out.add('');
        }
        continue;
      }
      final wrapped = _wrapText(
        trimmed,
        maxCharsPerLine: maxCharsPerLine,
        maxLines: maxLines - out.length,
      );
      out.addAll(wrapped);
    }
    return out;
  }

  static ({double r, double g, double b}) _parseHexRgb(String hex) {
    final clean = hex.replaceFirst('#', '').trim();
    if (clean.length != 6) {
      return (r: 0.122, g: 0.161, b: 0.216);
    }
    final r = int.tryParse(clean.substring(0, 2), radix: 16);
    final g = int.tryParse(clean.substring(2, 4), radix: 16);
    final b = int.tryParse(clean.substring(4, 6), radix: 16);
    if (r == null || g == null || b == null) {
      return (r: 0.122, g: 0.161, b: 0.216);
    }
    return (
      r: math.min(1.0, math.max(0.0, r / 255.0)),
      g: math.min(1.0, math.max(0.0, g / 255.0)),
      b: math.min(1.0, math.max(0.0, b / 255.0)),
    );
  }
}
