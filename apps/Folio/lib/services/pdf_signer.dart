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

class _RawPdfObject {
  const _RawPdfObject({
    required this.id,
    required this.gen,
    required this.offset,
    required this.bodyText,
  });

  final int id;
  final int gen;
  final int offset;
  final String bodyText;
}

class _IncrementalPdfContext {
  const _IncrementalPdfContext({
    required this.objects,
    required this.pageObjIds,
    required this.pageBoxes,
    required this.rootRef,
    required this.prevXrefOffset,
    required this.originalSize,
    required this.nextObjId,
    this.infoRef,
    this.infoObjId,
    this.idEntry,
  });

  final Map<int, _RawPdfObject> objects;
  final List<int> pageObjIds;
  final List<({double x0, double y0, double width, double height})> pageBoxes;
  final String rootRef;
  final int? prevXrefOffset;
  final int originalSize;
  final int nextObjId;
  final String? infoRef;
  final int? infoObjId;
  final String? idEntry;
}

class _DictSpan {
  const _DictSpan({
    required this.start,
    required this.end,
    required this.valueStart,
    required this.valueEnd,
    required this.valueText,
  });

  final int start;
  final int end;
  final int valueStart;
  final int valueEnd;
  final String valueText;
}

/// Pure-Dart PDF 1.4+ incremental updater, multi-page scan assembler, vector
/// ink stamper, and diagonal verification watermark exporter.
///
/// When given a valid `%PDF-` input, [signDocument], [stampMultiPageDocument],
/// and [exportWatermarkedCopy] preserve the entire original PDF byte stream
/// intact as the prefix and append an ISO 32000-1 incremental update section
/// (overlay content streams, collision-free `/FolioF1`/`/FolioF2`/`/FolioF3`
/// Standard-14 font resources, updated `/Page` dictionaries, incremental
/// `xref` subsections, and `/Prev` trailer pointing to the original
/// `startxref`). Non-PDF inputs fall back cleanly to generating a standalone
/// `%PDF-1.4` certificate.
class PureDartPdfSigner {
  const PureDartPdfSigner();

  static const double _pageWidth = 612.0; // US Letter 8.5 in @ 72 pt
  static const double _pageHeight = 792.0; // US Letter 11 in @ 72 pt
  static const String _overlayFontPrefix = 'FolioF';

  /// Signs [originalBytes] with handwritten vector ink [strokes], printed
  /// signer name, ISO-8601 date stamp, and tamper-evident SHA-256 audit footer.
  ///
  /// When [originalBytes] is a valid `%PDF-` document, preserves the original
  /// PDF bytes intact and appends an incremental visual signature overlay onto
  /// the final page. For non-PDF inputs, emits a certified 1-page `%PDF-1.4`.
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
    final inkRgb = _parseHexRgb(inkHex);

    // True PDF incremental update when input is a real PDF.
    final pdfContext = _inspectPdfForIncrementalUpdate(originalBytes);
    if (pdfContext != null) {
      final finalPageIdx = pdfContext.pageObjIds.length - 1;
      final box = pdfContext.pageBoxes[finalPageIdx];
      final overlayBuf = StringBuffer();
      if (box.x0 != 0.0 || box.y0 != 0.0) {
        overlayBuf.writeln(
          '1 0 0 1 ${box.x0.toStringAsFixed(2)} ${box.y0.toStringAsFixed(2)} cm',
        );
      }
      _writeIncrementalSignatureOverlay(
        overlayBuf,
        pageWidth: box.width,
        pageHeight: box.height,
        signerName: cleanSigner,
        signedIso: signedIso,
        auditHash: auditHash,
        originalHash: originalHash,
        strokes: validStrokes,
        inkRgb: inkRgb,
        fontPrefix: _overlayFontPrefix,
      );

      final pdfBytes = _applyIncrementalOverlays(
        originalBytes: originalBytes,
        context: pdfContext,
        pageOverlays: <int, String>{finalPageIdx: overlayBuf.toString()},
        stripMetadata: false,
      );

      return SignedPdfResult(
        pdfBytes: pdfBytes,
        pdfSha256Hex: sha256.convert(pdfBytes).toString(),
        auditHashHex: auditHash,
        originalDocumentSha256Hex: originalHash,
        signedAtIso8601: signedIso,
        signerName: cleanSigner,
        strokeCount: validStrokes.length,
        pageCount: pdfContext.pageObjIds.length,
        stampCount: 1,
      );
    }

    // Clean standalone fallback for non-PDF inputs (plain text, notes, etc.).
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
      inkRgb: inkRgb,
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
  ///
  /// When [originalBytes] is a valid `%PDF-` document, preserves the original
  /// PDF bytes, pages, images, forms, and fonts byte-for-byte as the prefix
  /// and appends stamps as true incremental overlay streams.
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

    final hasWatermark =
        watermarkText != null && watermarkText.trim().isNotEmpty;

    // True PDF incremental update when originalBytes is a real PDF.
    final pdfContext = _inspectPdfForIncrementalUpdate(originalBytes);
    if (pdfContext != null) {
      final totalPages = pdfContext.pageObjIds.length;
      final overlays = <int, String>{};

      for (var idx = 0; idx < totalPages; idx++) {
        final box = pdfContext.pageBoxes[idx];
        final pageStamps = stamps.where((s) => s.pageIndex == idx).toList();
        final isFinalPage = idx == totalPages - 1;
        if (pageStamps.isEmpty && !hasWatermark && !isFinalPage) {
          continue;
        }

        final buf = StringBuffer();
        if (box.x0 != 0.0 || box.y0 != 0.0) {
          buf.writeln(
            '1 0 0 1 ${box.x0.toStringAsFixed(2)} ${box.y0.toStringAsFixed(2)} cm',
          );
        }
        for (final stamp in pageStamps) {
          _writePlacedStamp(
            buf,
            stamp: stamp,
            pageWidth: box.width,
            pageHeight: box.height,
            fontPrefix: _overlayFontPrefix,
          );
        }
        if (hasWatermark) {
          _writeDiagonalWatermark(
            buf,
            text: watermarkText.trim(),
            pageWidth: box.width,
            pageHeight: box.height,
            fontPrefix: _overlayFontPrefix,
          );
        }
        if (isFinalPage) {
          _writeCompactAuditFooter(
            buf,
            pageWidth: box.width,
            signerName: cleanSigner,
            signedIso: signedIso,
            auditHash: auditHash,
            originalHash: originalHash,
            stampCount: stamps.length,
            fontPrefix: _overlayFontPrefix,
          );
        }
        overlays[idx] = buf.toString();
      }

      final pdfBytes = _applyIncrementalOverlays(
        originalBytes: originalBytes,
        context: pdfContext,
        pageOverlays: overlays,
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
        pageCount: totalPages,
        stampCount: stamps.length,
        isWatermarked: hasWatermark,
      );
    }

    // Fallback for non-PDF synthetic inputs.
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

      if (hasWatermark) {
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
      isWatermarked: hasWatermark,
    );
  }

  /// Exports a verification copy of a document with a diagonal watermark burned
  /// across every page and optional `/Info` metadata stripping for safe sharing
  /// with schools, clinics, or landlords.
  ///
  /// When [originalBytes] is provided and is a valid `%PDF-` document,
  /// preserves the original PDF byte stream intact as the prefix and appends
  /// an incremental watermark overlay across every page.
  Uint8List exportWatermarkedCopy({
    required String documentTitle,
    required List<ParsedPdfPage> pages,
    required DateTime exportedAt,
    Uint8List? originalBytes,
    String? customWatermarkText,
    bool stripMetadata = true,
  }) {
    if (pages.isEmpty && (originalBytes == null || originalBytes.isEmpty)) {
      throw ArgumentError(
        'At least one page is required for watermarked export',
      );
    }

    final utc = exportedAt.toUtc();
    final dateStr =
        '${utc.year.toString().padLeft(4, '0')}-${utc.month.toString().padLeft(2, '0')}-${utc.day.toString().padLeft(2, '0')}';
    final watermark = (customWatermarkText != null &&
            customWatermarkText.trim().isNotEmpty)
        ? customWatermarkText.trim()
        : 'COPY - FOR VERIFICATION ONLY - $dateStr';

    if (originalBytes != null) {
      final pdfContext = _inspectPdfForIncrementalUpdate(originalBytes);
      if (pdfContext != null) {
        final overlays = <int, String>{};
        for (var i = 0; i < pdfContext.pageObjIds.length; i++) {
          final box = pdfContext.pageBoxes[i];
          final buf = StringBuffer();
          if (box.x0 != 0.0 || box.y0 != 0.0) {
            buf.writeln(
              '1 0 0 1 ${box.x0.toStringAsFixed(2)} ${box.y0.toStringAsFixed(2)} cm',
            );
          }
          _writeDiagonalWatermark(
            buf,
            text: watermark,
            pageWidth: box.width,
            pageHeight: box.height,
            fontPrefix: _overlayFontPrefix,
          );
          overlays[i] = buf.toString();
        }
        return _applyIncrementalOverlays(
          originalBytes: originalBytes,
          context: pdfContext,
          pageOverlays: overlays,
          stripMetadata: stripMetadata,
        );
      }
    }

    if (pages.isEmpty) {
      throw ArgumentError(
        'At least one page is required for watermarked export',
      );
    }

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

  /// Verifies structural integrity of a single-revision or incrementally
  /// updated `%PDF-` byte buffer, validating `%PDF-` header, `%%EOF`,
  /// `startxref`, all chained `/Prev` `xref` tables, subsection object headers,
  /// and exact 10-digit byte offsets for every in-use indirect object.
  static bool verifyPdfStructure(Uint8List bytes) {
    final text = latin1.decode(bytes, allowInvalid: true);
    if (!RegExp(r'^%PDF-[12]\.\d').hasMatch(text)) return false;
    if (!text.trimRight().endsWith('%%EOF')) return false;

    final startXrefMatches =
        RegExp(r'startxref\r?\n(\d+)\r?\n%%EOF').allMatches(text).toList();
    if (startXrefMatches.isEmpty) return false;

    int? currentXrefOffset = int.tryParse(startXrefMatches.last.group(1)!);
    final visitedXrefs = <int>{};
    var verifiedObjects = 0;
    var isNewestTrailer = true;

    while (currentXrefOffset != null) {
      if (currentXrefOffset <= 0 || currentXrefOffset >= bytes.length) {
        return false;
      }
      if (!visitedXrefs.add(currentXrefOffset)) {
        return false; // Cycle in /Prev chain.
      }

      final tail = text.substring(currentXrefOffset);
      final xrefHeader = RegExp(r'^xref\r?\n').firstMatch(tail);
      if (xrefHeader == null) return false;

      final trailerIdx = tail.indexOf('trailer');
      if (trailerIdx < 0) return false;

      final xrefBody = tail.substring(xrefHeader.end, trailerIdx);
      final lines = xrefBody
          .split(RegExp(r'\r?\n'))
          .where((l) => l.trim().isNotEmpty)
          .toList();
      if (lines.isEmpty) return false;

      var lineIdx = 0;
      while (lineIdx < lines.length) {
        final subHeader =
            RegExp(r'^(\d+)\s+(\d+)\s*$').firstMatch(lines[lineIdx]);
        if (subHeader == null) return false;
        final startObjId = int.parse(subHeader.group(1)!);
        final count = int.parse(subHeader.group(2)!);
        lineIdx++;
        if (lineIdx + count > lines.length) return false;

        for (var i = 0; i < count; i++) {
          final entryMatch = RegExp(r'^(\d{10}) (\d{5}) ([nf])\s*$')
              .firstMatch(lines[lineIdx + i]);
          if (entryMatch == null) return false;
          if (entryMatch.group(3) == 'n') {
            final offset = int.parse(entryMatch.group(1)!);
            final gen = int.parse(entryMatch.group(2)!);
            final objId = startObjId + i;
            if (offset <= 0 || offset >= bytes.length) return false;
            final expectedHeader = '$objId $gen obj';
            if (!text.startsWith(expectedHeader, offset)) return false;
            verifiedObjects++;
          }
        }
        lineIdx += count;
      }

      final afterTrailer = tail.substring(trailerIdx + 'trailer'.length);
      final trailerDict = _extractOuterDict(afterTrailer);
      if (trailerDict == null) return false;
      if (isNewestTrailer) {
        if (!trailerDict.text.contains('/Size') ||
            !trailerDict.text.contains('/Root')) {
          return false;
        }
        isNewestTrailer = false;
      }

      final prevMatch = RegExp(r'/Prev\s+(\d+)').firstMatch(trailerDict.text);
      if (prevMatch != null) {
        final prevOffset = int.tryParse(prevMatch.group(1)!);
        if (prevOffset == null || prevOffset >= currentXrefOffset) {
          return false;
        }
        currentXrefOffset = prevOffset;
      } else {
        currentXrefOffset = null;
      }
    }

    return verifiedObjects > 0;
  }

  /// Inspects an existing `%PDF-` byte stream so an incremental update can be
  /// appended without modifying any prefix bytes.
  static _IncrementalPdfContext? _inspectPdfForIncrementalUpdate(
    Uint8List originalBytes,
  ) {
    if (!PureDartPdfParser.isPdfBytes(originalBytes)) return null;
    final latin = latin1.decode(originalBytes, allowInvalid: true);

    final objects = <int, _RawPdfObject>{};
    var maxObjId = 0;
    final headerPattern = RegExp(r'(?:^|[\r\n])(\d+)\s+(\d+)\s+obj\b');
    final matches = headerPattern.allMatches(latin).toList();
    for (var i = 0; i < matches.length; i++) {
      final m = matches[i];
      final objId = int.tryParse(m.group(1)!);
      final gen = int.tryParse(m.group(2)!);
      if (objId == null || gen == null) continue;
      if (objId > maxObjId) maxObjId = objId;

      // Exact byte offset of "$objId $gen obj" (skipping any leading CR/LF).
      var objOffset = m.start;
      while (objOffset < m.end &&
          (latin.codeUnitAt(objOffset) == 0x0A ||
              latin.codeUnitAt(objOffset) == 0x0D)) {
        objOffset++;
      }

      final bodyStart = m.end;
      final nextObjStart =
          i + 1 < matches.length ? matches[i + 1].start : latin.length;
      final endObjIdx = latin.indexOf('endobj', bodyStart);
      final bodyEnd = (endObjIdx >= 0 && endObjIdx < nextObjStart)
          ? endObjIdx
          : nextObjStart;
      if (bodyEnd <= bodyStart) continue;

      objects[objId] = _RawPdfObject(
        id: objId,
        gen: gen,
        offset: objOffset,
        bodyText: latin.substring(bodyStart, bodyEnd),
      );
    }
    if (objects.isEmpty) return null;

    // Locate the latest startxref offset (when present).
    int? prevXrefOffset;
    final startXrefMatches =
        RegExp(r'startxref\r?\n(\d+)\r?\n%%EOF').allMatches(latin).toList();
    if (startXrefMatches.isNotEmpty) {
      final parsed = int.tryParse(startXrefMatches.last.group(1)!);
      if (parsed != null && parsed > 0 && parsed < originalBytes.length) {
        prevXrefOffset = parsed;
      }
    }

    // Locate the latest trailer dictionary (when present).
    String? rootRef;
    int? trailerSize;
    String? infoRef;
    int? infoObjId;
    String? idEntry;

    final trailerPositions = RegExp(r'\btrailer\b').allMatches(latin).toList();
    if (trailerPositions.isNotEmpty) {
      final afterLastTrailer = latin.substring(trailerPositions.last.end);
      final dict = _extractOuterDict(afterLastTrailer);
      if (dict != null) {
        final rootMatch =
            RegExp(r'/Root\s+(\d+\s+\d+\s+R)').firstMatch(dict.text);
        rootRef = rootMatch?.group(1);

        final sizeMatch = RegExp(r'/Size\s+(\d+)').firstMatch(dict.text);
        if (sizeMatch != null) {
          trailerSize = int.tryParse(sizeMatch.group(1)!);
        }

        final infoMatch =
            RegExp(r'/Info\s+((\d+)\s+\d+\s+R)').firstMatch(dict.text);
        if (infoMatch != null) {
          infoRef = infoMatch.group(1);
          infoObjId = int.tryParse(infoMatch.group(2)!);
        }

        final idMatch = RegExp(r'/ID\s*\[[^\]]*\]').firstMatch(dict.text);
        idEntry = idMatch?.group(0);
      }
    }

    // Fallback: locate /Type /Catalog if trailer was omitted or in an xref stream.
    if (rootRef == null) {
      for (final obj in objects.values) {
        if (RegExp(r'/Type\s*/Catalog\b').hasMatch(obj.bodyText)) {
          rootRef = '${obj.id} ${obj.gen} R';
          break;
        }
      }
    }
    if (rootRef == null) return null;

    final rootId = int.tryParse(rootRef.split(RegExp(r'\s+')).first);
    if (rootId == null || !objects.containsKey(rootId)) return null;

    // Walk /Catalog -> /Pages -> /Kids to obtain ordered page object IDs.
    final pageObjIds = _resolvePageObjectIds(rootId, objects);
    if (pageObjIds.isEmpty) return null;

    final pageBoxes = <({double x0, double y0, double width, double height})>[];
    for (final pageId in pageObjIds) {
      final pageObj = objects[pageId];
      if (pageObj == null) return null;
      pageBoxes.add(_resolvePageMediaBox(pageObj, objects));
    }

    final effectiveOriginalSize = math.max(trailerSize ?? 0, maxObjId + 1);
    return _IncrementalPdfContext(
      objects: objects,
      pageObjIds: pageObjIds,
      pageBoxes: pageBoxes,
      rootRef: rootRef,
      prevXrefOffset: prevXrefOffset,
      originalSize: effectiveOriginalSize,
      nextObjId: effectiveOriginalSize,
      infoRef: infoRef,
      infoObjId: infoObjId,
      idEntry: idEntry,
    );
  }

  static List<int> _resolvePageObjectIds(
    int rootId,
    Map<int, _RawPdfObject> objects,
  ) {
    final catalog = objects[rootId];
    if (catalog == null) return const [];

    final visited = <int>{};
    final result = <int>[];

    void walk(int objId) {
      if (!visited.add(objId)) return;
      final obj = objects[objId];
      if (obj == null) return;
      if (RegExp(r'/Type\s*/Pages\b').hasMatch(obj.bodyText)) {
        final kidsMatch =
            RegExp(r'/Kids\s*\[([^\]]*)\]').firstMatch(obj.bodyText);
        if (kidsMatch != null) {
          for (final ref
              in RegExp(r'(\d+)\s+\d+\s+R').allMatches(kidsMatch.group(1)!)) {
            final childId = int.tryParse(ref.group(1)!);
            if (childId != null) walk(childId);
          }
        }
      } else if (RegExp(r'/Type\s*/Page\b(?!s)').hasMatch(obj.bodyText)) {
        result.add(objId);
      }
    }

    final pagesRef =
        RegExp(r'/Pages\s+(\d+)\s+\d+\s+R').firstMatch(catalog.bodyText);
    if (pagesRef != null) {
      final pagesRootId = int.tryParse(pagesRef.group(1)!);
      if (pagesRootId != null) walk(pagesRootId);
    }
    return result;
  }

  static ({double x0, double y0, double width, double height})
      _resolvePageMediaBox(
    _RawPdfObject pageObj,
    Map<int, _RawPdfObject> objects,
  ) {
    _RawPdfObject? current = pageObj;
    final seen = <int>{};
    while (current != null && seen.add(current.id)) {
      final match = RegExp(
        r'/MediaBox\s*\[\s*(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s*\]',
      ).firstMatch(current.bodyText);
      if (match != null) {
        final x0 = double.tryParse(match.group(1)!) ?? 0.0;
        final y0 = double.tryParse(match.group(2)!) ?? 0.0;
        final x1 = double.tryParse(match.group(3)!) ?? _pageWidth;
        final y1 = double.tryParse(match.group(4)!) ?? _pageHeight;
        final width = (x1 - x0).abs();
        final height = (y1 - y0).abs();
        if (width > 20 && height > 20) {
          return (
            x0: math.min(x0, x1),
            y0: math.min(y0, y1),
            width: width,
            height: height,
          );
        }
      }
      final parentRef =
          RegExp(r'/Parent\s+(\d+)\s+\d+\s+R').firstMatch(current.bodyText);
      if (parentRef == null) break;
      final parentId = int.tryParse(parentRef.group(1)!);
      current = parentId == null ? null : objects[parentId];
    }
    return (x0: 0.0, y0: 0.0, width: _pageWidth, height: _pageHeight);
  }

  /// Appends an ISO 32000-1 incremental update to [originalBytes] preserving
  /// [originalBytes] verbatim as the prefix.
  static Uint8List _applyIncrementalOverlays({
    required Uint8List originalBytes,
    required _IncrementalPdfContext context,
    required Map<int, String> pageOverlays,
    required bool stripMetadata,
  }) {
    final out = BytesBuilder(copy: false);
    out.add(originalBytes);
    if (originalBytes.isEmpty ||
        (originalBytes.last != 0x0A && originalBytes.last != 0x0D)) {
      out.add(const [0x0A]);
    }

    var nextObjId = context.nextObjId;
    final updatedObjects = <int, String>{};

    int allocObj(String body) {
      final id = nextObjId++;
      updatedObjects[id] = body;
      return id;
    }

    // Shared collision-free Standard-14 fonts for Folio overlay content streams.
    final font1Id = allocObj(
      '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    );
    final font2Id = allocObj(
      '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>',
    );
    final font3Id = allocObj(
      '<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>',
    );

    // Shared graphics-state push stream so original page transforms cannot skew overlays.
    const qStreamContent = 'q\n';
    final qStreamBytes = latin1.encode(qStreamContent);
    final qStreamId = allocObj(
      '<< /Length ${qStreamBytes.length} >>\nstream\n$qStreamContent\nendstream',
    );

    final fontAdditions =
        '/${_overlayFontPrefix}1 $font1Id 0 R /${_overlayFontPrefix}2 $font2Id 0 R /${_overlayFontPrefix}3 $font3Id 0 R';

    final sortedPageIndices = pageOverlays.keys.toList()..sort();
    for (final pageIndex in sortedPageIndices) {
      if (pageIndex < 0 || pageIndex >= context.pageObjIds.length) continue;
      final pageObjId = context.pageObjIds[pageIndex];
      final pageObj = context.objects[pageObjId];
      if (pageObj == null) continue;

      final outerDict = _extractOuterDict(pageObj.bodyText);
      if (outerDict == null) continue;
      var updatedPageDict = outerDict.text;

      // 1. Determine existing /Contents refs and build the overlay stream.
      final contentsSpan = _findTopLevelDictEntry(updatedPageDict, 'Contents');
      final existingRefs = <String>[];
      if (contentsSpan != null) {
        final val = contentsSpan.valueText.trim();
        if (val.startsWith('[')) {
          for (final ref in RegExp(r'\d+\s+\d+\s+R').allMatches(val)) {
            existingRefs.add(ref.group(0)!);
          }
        } else {
          final single = RegExp(r'^\d+\s+\d+\s+R$').firstMatch(val);
          if (single != null) {
            existingRefs.add(single.group(0)!);
          }
        }
      }

      final overlayBody = pageOverlays[pageIndex]!;
      final wrappedOverlay = existingRefs.isNotEmpty
          ? 'Q\nq\n$overlayBody\nQ\n'
          : 'q\n$overlayBody\nQ\n';
      final overlayBytes = latin1.encode(wrappedOverlay);
      final overlayObjId = allocObj(
        '<< /Length ${overlayBytes.length} >>\nstream\n$wrappedOverlay\nendstream',
      );

      final newContentsValue = existingRefs.isNotEmpty
          ? '[$qStreamId 0 R ${existingRefs.join(' ')} $overlayObjId 0 R]'
          : '[$overlayObjId 0 R]';

      if (contentsSpan != null) {
        updatedPageDict =
            '${updatedPageDict.substring(0, contentsSpan.valueStart)}'
            '$newContentsValue'
            '${updatedPageDict.substring(contentsSpan.valueEnd)}';
      } else {
        updatedPageDict = _insertIntoDict(
          updatedPageDict,
          '/Contents $newContentsValue',
        );
      }

      // 2. Merge collision-free overlay fonts into /Resources without losing existing entries.
      updatedPageDict = _mergeOverlayFontsIntoPageDict(
        pageDict: updatedPageDict,
        pageObj: pageObj,
        objects: context.objects,
        fontAdditions: fontAdditions,
        allocObj: allocObj,
      );

      updatedObjects[pageObjId] = updatedPageDict;
    }

    // When metadata stripping is requested, shadow any original /Info object with an empty dict.
    if (stripMetadata && context.infoObjId != null) {
      updatedObjects[context.infoObjId!] = '<< >>';
    }

    // Write all updated and newly allocated objects in deterministic ID order.
    final writtenOffsets = <int, int>{};
    final writtenIds = updatedObjects.keys.toList()..sort();
    for (final objId in writtenIds) {
      writtenOffsets[objId] = out.length;
      final gen = context.objects[objId]?.gen ?? 0;
      out.add(latin1.encode('$objId $gen obj\n${updatedObjects[objId]}\nendobj\n'));
    }

    final newXrefOffset = out.length;
    final newSize = math.max(context.originalSize, nextObjId);

    if (context.prevXrefOffset != null) {
      // Standard ISO 32000-1 incremental xref table with contiguous subsections.
      out.add(latin1.encode('xref\n'));
      var i = 0;
      while (i < writtenIds.length) {
        final startId = writtenIds[i];
        var endIdx = i;
        while (endIdx + 1 < writtenIds.length &&
            writtenIds[endIdx + 1] == writtenIds[endIdx] + 1) {
          endIdx++;
        }
        final count = endIdx - i + 1;
        out.add(latin1.encode('$startId $count\n'));
        for (var k = i; k <= endIdx; k++) {
          final id = writtenIds[k];
          final gen = context.objects[id]?.gen ?? 0;
          final paddedOffset = writtenOffsets[id]!.toString().padLeft(10, '0');
          final paddedGen = gen.toString().padLeft(5, '0');
          out.add(latin1.encode('$paddedOffset $paddedGen n \n'));
        }
        i = endIdx + 1;
      }
    } else {
      // Fallback for xref-less minimal PDFs: emit a complete xref table covering all objects.
      final allOffsets = <int, ({int offset, int gen})>{
        for (final entry in context.objects.entries)
          entry.key: (offset: entry.value.offset, gen: entry.value.gen),
        for (final entry in writtenOffsets.entries)
          entry.key: (
            offset: entry.value,
            gen: context.objects[entry.key]?.gen ?? 0,
          ),
      };
      out.add(latin1.encode('xref\n0 $newSize\n'));
      out.add(latin1.encode('0000000000 65535 f \n'));
      for (var id = 1; id < newSize; id++) {
        final rec = allOffsets[id];
        if (rec == null) {
          out.add(latin1.encode('0000000000 65535 f \n'));
        } else {
          final paddedOffset = rec.offset.toString().padLeft(10, '0');
          final paddedGen = rec.gen.toString().padLeft(5, '0');
          out.add(latin1.encode('$paddedOffset $paddedGen n \n'));
        }
      }
    }

    final trailerBuf = StringBuffer('<< /Size $newSize /Root ${context.rootRef}');
    if (!stripMetadata && context.infoRef != null) {
      trailerBuf.write(' /Info ${context.infoRef}');
    }
    if (context.idEntry != null) {
      trailerBuf.write(' ${context.idEntry}');
    }
    if (context.prevXrefOffset != null) {
      trailerBuf.write(' /Prev ${context.prevXrefOffset}');
    }
    trailerBuf.write(' >>');

    out.add(
      latin1.encode(
        'trailer\n'
        '$trailerBuf\n'
        'startxref\n'
        '$newXrefOffset\n'
        '%%EOF\n',
      ),
    );
    return out.takeBytes();
  }

  static String _mergeOverlayFontsIntoPageDict({
    required String pageDict,
    required _RawPdfObject pageObj,
    required Map<int, _RawPdfObject> objects,
    required String fontAdditions,
    required int Function(String body) allocObj,
  }) {
    final resSpan = _findTopLevelDictEntry(pageDict, 'Resources');
    if (resSpan != null) {
      final resVal = resSpan.valueText.trim();
      if (resVal.startsWith('<<')) {
        final mergedRes = _mergeFontsIntoResourcesDict(
          resourcesDict: resVal,
          objects: objects,
          fontAdditions: fontAdditions,
          allocObj: allocObj,
        );
        return '${pageDict.substring(0, resSpan.valueStart)}'
            '$mergedRes'
            '${pageDict.substring(resSpan.valueEnd)}';
      }
      final refMatch = RegExp(r'^(\d+)\s+\d+\s+R$').firstMatch(resVal);
      if (refMatch != null) {
        final resId = int.tryParse(refMatch.group(1)!);
        final resObj = resId == null ? null : objects[resId];
        final resDict = resObj == null ? null : _extractOuterDict(resObj.bodyText);
        if (resDict != null) {
          final mergedRes = _mergeFontsIntoResourcesDict(
            resourcesDict: resDict.text,
            objects: objects,
            fontAdditions: fontAdditions,
            allocObj: allocObj,
          );
          final newResId = allocObj(mergedRes);
          return '${pageDict.substring(0, resSpan.valueStart)}'
              '$newResId 0 R'
              '${pageDict.substring(resSpan.valueEnd)}';
        }
      }
    }

    // Check if an ancestor /Pages node defines inherited /Resources.
    final inheritedRes = _findInheritedResourcesDict(pageObj, objects);
    if (inheritedRes != null) {
      final mergedRes = _mergeFontsIntoResourcesDict(
        resourcesDict: inheritedRes,
        objects: objects,
        fontAdditions: fontAdditions,
        allocObj: allocObj,
      );
      return _insertIntoDict(pageDict, '/Resources $mergedRes');
    }

    return _insertIntoDict(
      pageDict,
      '/Resources << /Font << $fontAdditions >> >>',
    );
  }

  static String? _findInheritedResourcesDict(
    _RawPdfObject pageObj,
    Map<int, _RawPdfObject> objects,
  ) {
    _RawPdfObject? current = pageObj;
    final seen = <int>{};
    while (current != null && seen.add(current.id)) {
      final parentRef =
          RegExp(r'/Parent\s+(\d+)\s+\d+\s+R').firstMatch(current.bodyText);
      if (parentRef == null) break;
      final parentId = int.tryParse(parentRef.group(1)!);
      current = parentId == null ? null : objects[parentId];
      if (current == null) break;
      final outer = _extractOuterDict(current.bodyText);
      if (outer == null) continue;
      final resSpan = _findTopLevelDictEntry(outer.text, 'Resources');
      if (resSpan == null) continue;
      final val = resSpan.valueText.trim();
      if (val.startsWith('<<')) return val;
      final refMatch = RegExp(r'^(\d+)\s+\d+\s+R$').firstMatch(val);
      if (refMatch != null) {
        final refId = int.tryParse(refMatch.group(1)!);
        final target = refId == null ? null : objects[refId];
        final targetDict =
            target == null ? null : _extractOuterDict(target.bodyText);
        if (targetDict != null) return targetDict.text;
      }
    }
    return null;
  }

  static String _mergeFontsIntoResourcesDict({
    required String resourcesDict,
    required Map<int, _RawPdfObject> objects,
    required String fontAdditions,
    required int Function(String body) allocObj,
  }) {
    final fontSpan = _findTopLevelDictEntry(resourcesDict, 'Font');
    if (fontSpan == null) {
      return _insertIntoDict(resourcesDict, '/Font << $fontAdditions >>');
    }

    final val = fontSpan.valueText.trim();
    if (val.startsWith('<<')) {
      final cleaned = _stripPriorOverlayFontEntries(val);
      final mergedFont = _insertIntoDict(cleaned, fontAdditions);
      return '${resourcesDict.substring(0, fontSpan.valueStart)}'
          '$mergedFont'
          '${resourcesDict.substring(fontSpan.valueEnd)}';
    }

    final refMatch = RegExp(r'^(\d+)\s+\d+\s+R$').firstMatch(val);
    if (refMatch != null) {
      final fontDictId = int.tryParse(refMatch.group(1)!);
      final fontObj = fontDictId == null ? null : objects[fontDictId];
      final fontDict =
          fontObj == null ? null : _extractOuterDict(fontObj.bodyText);
      if (fontDict != null) {
        final cleaned = _stripPriorOverlayFontEntries(fontDict.text);
        final mergedFont = _insertIntoDict(cleaned, fontAdditions);
        final newFontDictId = allocObj(mergedFont);
        return '${resourcesDict.substring(0, fontSpan.valueStart)}'
            '$newFontDictId 0 R'
            '${resourcesDict.substring(fontSpan.valueEnd)}';
      }
    }

    return _insertIntoDict(resourcesDict, '/Font << $fontAdditions >>');
  }

  static String _stripPriorOverlayFontEntries(String fontDict) {
    return fontDict.replaceAll(
      RegExp('/$_overlayFontPrefix[123]\\s+\\d+\\s+\\d+\\s+R'),
      '',
    );
  }

  static String _insertIntoDict(String dict, String entry) {
    final closeIdx = dict.lastIndexOf('>>');
    if (closeIdx < 0) return dict;
    final prefix = dict.substring(0, closeIdx).trimRight();
    return '$prefix $entry >>';
  }

  static ({int start, int end, String text})? _extractOuterDict(String source) {
    final start = source.indexOf('<<');
    if (start < 0) return null;
    final end = _scanBalancedDictEnd(source, start);
    if (end < 0) return null;
    return (start: start, end: end, text: source.substring(start, end));
  }

  static int _scanBalancedDictEnd(String s, int openIdx) {
    var depth = 0;
    var i = openIdx;
    while (i < s.length) {
      final ch = s.codeUnitAt(i);
      if (ch == 0x28) {
        // '(' literal string
        i = _scanLiteralStringEnd(s, i);
        continue;
      }
      if (ch == 0x25) {
        // '%' comment until EOL
        while (i < s.length &&
            s.codeUnitAt(i) != 0x0A &&
            s.codeUnitAt(i) != 0x0D) {
          i++;
        }
        continue;
      }
      if (ch == 0x3C && i + 1 < s.length && s.codeUnitAt(i + 1) == 0x3C) {
        depth++;
        i += 2;
        continue;
      }
      if (ch == 0x3E && i + 1 < s.length && s.codeUnitAt(i + 1) == 0x3E) {
        depth--;
        i += 2;
        if (depth == 0) return i;
        continue;
      }
      i++;
    }
    return -1;
  }

  static int _scanLiteralStringEnd(String s, int openIdx) {
    var depth = 0;
    var i = openIdx;
    while (i < s.length) {
      final ch = s.codeUnitAt(i);
      if (ch == 0x5C) {
        i += 2;
        continue;
      }
      if (ch == 0x28) {
        depth++;
      } else if (ch == 0x29) {
        depth--;
        if (depth == 0) return i + 1;
      }
      i++;
    }
    return s.length;
  }

  static int _scanBalancedArrayEnd(String s, int openIdx) {
    var depth = 0;
    var i = openIdx;
    while (i < s.length) {
      final ch = s.codeUnitAt(i);
      if (ch == 0x28) {
        i = _scanLiteralStringEnd(s, i);
        continue;
      }
      if (ch == 0x5B) {
        depth++;
      } else if (ch == 0x5D) {
        depth--;
        if (depth == 0) return i + 1;
      }
      i++;
    }
    return s.length;
  }

  static bool _isPdfWhitespace(int code) =>
      code == 0x20 ||
      code == 0x09 ||
      code == 0x0A ||
      code == 0x0D ||
      code == 0x0C ||
      code == 0x00;

  static bool _isPdfDelimiter(int code) =>
      _isPdfWhitespace(code) ||
      code == 0x28 || // (
      code == 0x29 || // )
      code == 0x3C || // <
      code == 0x3E || // >
      code == 0x5B || // [
      code == 0x5D || // ]
      code == 0x7B || // {
      code == 0x7D || // }
      code == 0x2F || // /
      code == 0x25; // %

  /// Finds a top-level `/keyName` entry inside a balanced `<< ... >>` dict.
  static _DictSpan? _findTopLevelDictEntry(String dict, String keyName) {
    if (!dict.startsWith('<<') || !dict.endsWith('>>')) return null;
    final limit = dict.length - 2;
    var i = 2;
    while (i < limit) {
      while (i < limit && _isPdfWhitespace(dict.codeUnitAt(i))) {
        i++;
      }
      if (i >= limit) break;

      if (dict.codeUnitAt(i) == 0x25) {
        while (i < limit &&
            dict.codeUnitAt(i) != 0x0A &&
            dict.codeUnitAt(i) != 0x0D) {
          i++;
        }
        continue;
      }

      if (dict.codeUnitAt(i) != 0x2F) {
        // Unexpected token at top level; advance safely.
        i = _scanPdfValueEnd(dict, i, limit);
        continue;
      }

      final keyStart = i;
      i++; // skip '/'
      final nameStart = i;
      while (i < limit && !_isPdfDelimiter(dict.codeUnitAt(i))) {
        i++;
      }
      final currentKey = dict.substring(nameStart, i);

      while (i < limit && _isPdfWhitespace(dict.codeUnitAt(i))) {
        i++;
      }
      final valueStart = i;
      final valueEnd = _scanPdfValueEnd(dict, valueStart, limit);
      if (currentKey == keyName) {
        return _DictSpan(
          start: keyStart,
          end: valueEnd,
          valueStart: valueStart,
          valueEnd: valueEnd,
          valueText: dict.substring(valueStart, valueEnd),
        );
      }
      i = valueEnd;
    }
    return null;
  }

  static int _scanPdfValueEnd(String s, int start, int limit) {
    if (start >= limit) return limit;
    final ch = s.codeUnitAt(start);
    if (ch == 0x3C && start + 1 < limit && s.codeUnitAt(start + 1) == 0x3C) {
      final end = _scanBalancedDictEnd(s, start);
      return end < 0 ? limit : math.min(end, limit);
    }
    if (ch == 0x3C) {
      final close = s.indexOf('>', start + 1);
      return close < 0 ? limit : math.min(close + 1, limit);
    }
    if (ch == 0x5B) {
      return math.min(_scanBalancedArrayEnd(s, start), limit);
    }
    if (ch == 0x28) {
      return math.min(_scanLiteralStringEnd(s, start), limit);
    }
    if (ch == 0x2F) {
      var i = start + 1;
      while (i < limit && !_isPdfDelimiter(s.codeUnitAt(i))) {
        i++;
      }
      return i;
    }

    // Check indirect reference `N G R`.
    final tail = s.substring(start, limit);
    final refMatch =
        RegExp(r'^\d+\s+\d+\s+R(?=$|[\s()\[\]<>{}/%])').firstMatch(tail);
    if (refMatch != null) {
      return start + refMatch.end;
    }

    var i = start;
    while (i < limit && !_isPdfDelimiter(s.codeUnitAt(i))) {
      i++;
    }
    return i == start ? start + 1 : i;
  }

  static void _writeIncrementalSignatureOverlay(
    StringBuffer buf, {
    required double pageWidth,
    required double pageHeight,
    required String signerName,
    required String signedIso,
    required String auditHash,
    required String originalHash,
    required List<SignatureStroke> strokes,
    required ({double r, double g, double b}) inkRgb,
    String fontPrefix = 'F',
  }) {
    final marginX = math.min(48.0, pageWidth * 0.08);
    final boxW = math.max(240.0, pageWidth - marginX * 2);
    const boxH = 112.0;
    const boxY = 30.0;
    final boxX = marginX;

    // Signature panel card at bottom of final page
    buf.writeln('q');
    buf.writeln('0.984 0.973 0.957 rg');
    buf.writeln(
      '${boxX.toStringAsFixed(1)} ${boxY.toStringAsFixed(1)} ${boxW.toStringAsFixed(1)} ${boxH.toStringAsFixed(1)} re f',
    );
    buf.writeln('0.549 0.482 0.396 RG');
    buf.writeln('0.9 w');
    buf.writeln(
      '${boxX.toStringAsFixed(1)} ${boxY.toStringAsFixed(1)} ${boxW.toStringAsFixed(1)} ${boxH.toStringAsFixed(1)} re S',
    );
    buf.writeln('Q');

    // Ink strokes on the left half of the signature card
    final inkLeft = boxX + 14.0;
    final inkBottom = boxY + 48.0;
    final inkWidth = math.min(220.0, boxW * 0.42);
    const inkHeight = 48.0;

    buf.writeln('q');
    buf.writeln(
      '${inkRgb.r.toStringAsFixed(3)} ${inkRgb.g.toStringAsFixed(3)} ${inkRgb.b.toStringAsFixed(3)} RG',
    );
    buf.writeln('1 J');
    buf.writeln('1 j');
    for (final stroke in strokes) {
      if (stroke.points.isEmpty) continue;
      final width = (stroke.strokeWidth * 0.85).clamp(1.0, 5.0);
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
    // Signature baseline
    buf.writeln('0.78 0.72 0.63 RG');
    buf.writeln('0.7 w');
    buf.writeln(
      '${inkLeft.toStringAsFixed(1)} ${(inkBottom - 2).toStringAsFixed(1)} m ${(inkLeft + inkWidth).toStringAsFixed(1)} ${(inkBottom - 2).toStringAsFixed(1)} l S',
    );
    buf.writeln('Q');

    // Signer identity + tamper-evident audit hashes
    final metaX = inkLeft + inkWidth + 16.0;
    buf.writeln('BT');
    buf.writeln('0.173 0.094 0.063 rg');
    buf.writeln('/${fontPrefix}2 9 Tf');
    buf.writeln(
      '1 0 0 1 ${inkLeft.toStringAsFixed(1)} ${(boxY + boxH - 13).toStringAsFixed(1)} Tm',
    );
    buf.writeln('(HANDWRITTEN SIGNATURE) Tj');
    buf.writeln(
      '1 0 0 1 ${metaX.toStringAsFixed(1)} ${(boxY + boxH - 22).toStringAsFixed(1)} Tm',
    );
    buf.writeln('(${_escapePdfText('Signed by: $signerName')}) Tj');
    buf.writeln('/${fontPrefix}3 7.5 Tf');
    buf.writeln(
      '1 0 0 1 ${metaX.toStringAsFixed(1)} ${(boxY + boxH - 36).toStringAsFixed(1)} Tm',
    );
    buf.writeln('(${_escapePdfText('Date (UTC ISO-8601): $signedIso')}) Tj');
    buf.writeln(
      '1 0 0 1 ${inkLeft.toStringAsFixed(1)} ${(boxY + 26).toStringAsFixed(1)} Tm',
    );
    buf.writeln('(${_escapePdfText('Audit SHA-256: $auditHash')}) Tj');
    buf.writeln(
      '1 0 0 1 ${inkLeft.toStringAsFixed(1)} ${(boxY + 13).toStringAsFixed(1)} Tm',
    );
    buf.writeln('(${_escapePdfText('Source SHA-256: $originalHash')}) Tj');
    buf.writeln('ET');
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
    String fontPrefix = 'F',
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
          buf.writeln('/${fontPrefix}1 ${(8.0 * scale).clamp(6.5, 13.0).toStringAsFixed(1)} Tf');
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
        buf.writeln('/${fontPrefix}2 ${(12.0 * scale).clamp(8.0, 22.0).toStringAsFixed(1)} Tf');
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
        buf.writeln('/${fontPrefix}3 ${fontSize.toStringAsFixed(1)} Tf');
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
        buf.writeln('/${fontPrefix}1 ${fontSize.toStringAsFixed(1)} Tf');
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
    String fontPrefix = 'F',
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
    buf.writeln('/${fontPrefix}2 22 Tf');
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
    String fontPrefix = 'F',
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
    buf.writeln('/${fontPrefix}2 8.5 Tf');
    buf.writeln('1 0 0 1 56 88 Tm');
    buf.writeln(
      '(${_escapePdfText('OPENHEARTH FOLIO SIGNED REVISION | Signer: $signerName | Stamps: $stampCount')}) Tj',
    );
    buf.writeln('/${fontPrefix}3 7.5 Tf');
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
