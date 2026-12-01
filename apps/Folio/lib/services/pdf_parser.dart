import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Positioned text fragment extracted from a PDF page content stream.
@immutable
class PdfTextRun {
  const PdfTextRun({
    required this.text,
    required this.x,
    required this.y,
    required this.fontSize,
    this.isBold = false,
  });

  final String text;

  /// Normalized horizontal origin in `[0.0, 1.0]` from the left page edge.
  final double x;

  /// Normalized vertical origin in `[0.0, 1.0]` from the top page edge.
  final double y;

  /// Font size in PDF points (1/72 in).
  final double fontSize;
  final bool isBold;
}

/// One parsed page of a PDF or paginated plain-text document.
@immutable
class ParsedPdfPage {
  const ParsedPdfPage({
    required this.pageIndex,
    required this.widthPoints,
    required this.heightPoints,
    required this.plainText,
    required this.lines,
    this.textRuns = const [],
    this.rotationDegrees = 0,
  });

  final int pageIndex;
  final double widthPoints;
  final double heightPoints;
  final String plainText;
  final List<String> lines;
  final List<PdfTextRun> textRuns;
  final int rotationDegrees;

  double get aspectRatio =>
      heightPoints > 0 ? (widthPoints / heightPoints) : (612.0 / 792.0);
}

/// A single in-document text search match across pages.
@immutable
class PdfSearchMatch {
  const PdfSearchMatch({
    required this.pageIndex,
    required this.matchIndexOnPage,
    required this.startOffset,
    required this.endOffset,
    required this.snippet,
  });

  final int pageIndex;
  final int matchIndexOnPage;
  final int startOffset;
  final int endOffset;
  final String snippet;
}

/// Metadata extracted from a PDF `/Info` dictionary.
@immutable
class PdfMetadata {
  const PdfMetadata({
    this.title = '',
    this.author = '',
    this.producer = '',
    this.subject = '',
    this.creationDate = '',
  });

  final String title;
  final String author;
  final String producer;
  final String subject;
  final String creationDate;

  bool get isEmpty =>
      title.isEmpty &&
      author.isEmpty &&
      producer.isEmpty &&
      subject.isEmpty &&
      creationDate.isEmpty;
}

/// Parsed multi-page PDF document ready for reading, searching, and stamping.
@immutable
class ParsedPdfDocument {
  const ParsedPdfDocument({
    required this.pages,
    required this.metadata,
    required this.isNativePdf,
    this.pdfVersion = '',
  });

  final List<ParsedPdfPage> pages;
  final PdfMetadata metadata;
  final bool isNativePdf;
  final String pdfVersion;

  int get pageCount => pages.length;

  /// Concatenated plain text across every page.
  String get fullText => [
        for (final page in pages)
          if (page.plainText.trim().isNotEmpty) page.plainText.trim(),
      ].join('\n\n');

  /// Finds all case-insensitive occurrences of [query] across all pages.
  List<PdfSearchMatch> search(String query) {
    final clean = query.trim().toLowerCase();
    if (clean.isEmpty) return const [];

    final matches = <PdfSearchMatch>[];
    for (final page in pages) {
      final source = page.plainText;
      if (source.isEmpty) continue;
      final lower = source.toLowerCase();
      var searchFrom = 0;
      var pageMatchIndex = 0;
      while (true) {
        final idx = lower.indexOf(clean, searchFrom);
        if (idx < 0) break;
        final end = idx + clean.length;
        final snippetStart = math.max(0, idx - 28);
        final snippetEnd = math.min(source.length, end + 44);
        final prefix = snippetStart > 0 ? '...' : '';
        final suffix = snippetEnd < source.length ? '...' : '';
        final rawSnippet =
            source.substring(snippetStart, snippetEnd).replaceAll(RegExp(r'\s+'), ' ');
        matches.add(
          PdfSearchMatch(
            pageIndex: page.pageIndex,
            matchIndexOnPage: pageMatchIndex,
            startOffset: idx,
            endOffset: end,
            snippet: '$prefix${rawSnippet.trim()}$suffix',
          ),
        );
        pageMatchIndex++;
        searchFrom = end;
      }
    }
    return matches;
  }

  /// Creates a paginated preview document from plain text or OCR text when
  /// the stored vault item is not itself a native PDF file.
  factory ParsedPdfDocument.fromPlainText({
    required String title,
    required String text,
    int linesPerPage = 32,
  }) {
    final clean = text.trim();
    final rawLines = clean.isEmpty
        ? <String>[
            title,
            '',
            'No extracted text is attached to this document yet.',
          ]
        : clean.split(RegExp(r'\r?\n'));

    final wrapped = <String>[];
    for (final line in rawLines) {
      if (line.length <= 76) {
        wrapped.add(line);
      } else {
        var remaining = line;
        while (remaining.length > 76) {
          var splitAt = remaining.lastIndexOf(' ', 76);
          if (splitAt < 24) splitAt = 76;
          wrapped.add(remaining.substring(0, splitAt).trimRight());
          remaining = remaining.substring(splitAt).trimLeft();
        }
        if (remaining.isNotEmpty) wrapped.add(remaining);
      }
    }

    final pages = <ParsedPdfPage>[];
    final safePerPage = math.max(8, linesPerPage);
    for (var start = 0; start < wrapped.length; start += safePerPage) {
      final end = math.min(wrapped.length, start + safePerPage);
      final chunk = wrapped.sublist(start, end);
      final pageIndex = pages.length;
      final runs = <PdfTextRun>[];
      for (var i = 0; i < chunk.length; i++) {
        if (chunk[i].trim().isEmpty) continue;
        runs.add(
          PdfTextRun(
            text: chunk[i],
            x: 0.08,
            y: (0.09 + i * 0.025).clamp(0.05, 0.94),
            fontSize: i == 0 && pageIndex == 0 ? 14.0 : 10.5,
            isBold: i == 0 && pageIndex == 0,
          ),
        );
      }
      pages.add(
        ParsedPdfPage(
          pageIndex: pageIndex,
          widthPoints: 612.0,
          heightPoints: 792.0,
          plainText: chunk.join('\n'),
          lines: List.unmodifiable(chunk),
          textRuns: List.unmodifiable(runs),
        ),
      );
    }

    if (pages.isEmpty) {
      pages.add(
        ParsedPdfPage(
          pageIndex: 0,
          widthPoints: 612.0,
          heightPoints: 792.0,
          plainText: title,
          lines: [title],
        ),
      );
    }

    return ParsedPdfDocument(
      pages: List.unmodifiable(pages),
      metadata: PdfMetadata(title: title),
      isNativePdf: false,
    );
  }
}

/// Pure-Dart PDF 1.4+ parser reading real PDF bytes with zero native plugins.
///
/// Extracts multi-page `/Type /Page` trees, inherited `/MediaBox` dimensions,
/// `/Rotate` angles, literal and hex text operators (`Tj`, `TJ`, `'`, `"`),
/// `/FlateDecode` compressed content streams via `dart:io` [zlib], and `/Info`
/// document metadata.
class PureDartPdfParser {
  const PureDartPdfParser();

  static const double _defaultWidth = 612.0;
  static const double _defaultHeight = 792.0;

  /// Returns true when [bytes] starts with a standard `%PDF-` header.
  static bool isPdfBytes(Uint8List bytes) {
    if (bytes.length < 5) return false;
    // Allow small leading whitespace/BOM if present within first 64 bytes.
    final scanLimit = math.min(bytes.length - 5, 64);
    for (var i = 0; i <= scanLimit; i++) {
      if (bytes[i] == 0x25 && // %
          bytes[i + 1] == 0x50 && // P
          bytes[i + 2] == 0x44 && // D
          bytes[i + 3] == 0x46 && // F
          bytes[i + 4] == 0x2D) {
        return true;
      }
    }
    return false;
  }

  /// Parses [bytes] into a [ParsedPdfDocument].
  ///
  /// When [bytes] is not a valid PDF or contains no readable page objects,
  /// falls back cleanly to [ParsedPdfDocument.fromPlainText] using [fallbackText].
  ParsedPdfDocument parse(
    Uint8List bytes, {
    String fallbackTitle = 'Document',
    String fallbackText = '',
  }) {
    if (!isPdfBytes(bytes)) {
      final decodedText = fallbackText.trim().isNotEmpty
          ? fallbackText
          : utf8.decode(bytes, allowMalformed: true);
      return ParsedPdfDocument.fromPlainText(
        title: fallbackTitle,
        text: decodedText,
      );
    }

    final latin = latin1.decode(bytes, allowInvalid: true);
    final versionMatch = RegExp(r'%PDF-(\d+\.\d+)').firstMatch(latin);
    final pdfVersion = versionMatch?.group(1) ?? '1.4';

    final objects = _parseObjects(bytes, latin);
    final metadata = _parseMetadata(latin, objects);

    // Locate page tree via /Type /Catalog -> /Pages -> /Kids
    final pageIds = _resolvePageOrder(objects);

    final parsedPages = <ParsedPdfPage>[];
    for (var i = 0; i < pageIds.length; i++) {
      final objId = pageIds[i];
      final obj = objects[objId];
      if (obj == null) continue;

      final dims = _resolveMediaBox(obj, objects);
      final rotation = _resolveRotation(obj, objects);
      final effectiveWidth = (rotation % 180 == 90) ? dims.height : dims.width;
      final effectiveHeight = (rotation % 180 == 90) ? dims.width : dims.height;

      final contentStrings = _extractPageContentStreams(obj, objects);
      final runs = <PdfTextRun>[];
      final lines = <String>[];

      for (final streamText in contentStrings) {
        final extracted = _extractTextFromStream(
          streamText,
          pageWidth: effectiveWidth,
          pageHeight: effectiveHeight,
        );
        runs.addAll(extracted.runs);
        lines.addAll(extracted.lines);
      }

      final plainText = lines.join('\n').trim();
      parsedPages.add(
        ParsedPdfPage(
          pageIndex: i,
          widthPoints: effectiveWidth,
          heightPoints: effectiveHeight,
          plainText: plainText,
          lines: List.unmodifiable(lines),
          textRuns: List.unmodifiable(runs),
          rotationDegrees: rotation,
        ),
      );
    }

    if (parsedPages.isEmpty) {
      final looseLines = _extractLooseStrings(latin);
      if (looseLines.isNotEmpty) {
        return ParsedPdfDocument(
          pages: [
            ParsedPdfPage(
              pageIndex: 0,
              widthPoints: _defaultWidth,
              heightPoints: _defaultHeight,
              plainText: looseLines.join('\n').trim(),
              lines: List.unmodifiable(looseLines),
            ),
          ],
          metadata: metadata,
          isNativePdf: true,
          pdfVersion: pdfVersion,
        );
      }
      return ParsedPdfDocument.fromPlainText(
        title: metadata.title.isNotEmpty ? metadata.title : fallbackTitle,
        text: fallbackText,
      );
    }

    return ParsedPdfDocument(
      pages: List.unmodifiable(parsedPages),
      metadata: metadata,
      isNativePdf: true,
      pdfVersion: pdfVersion,
    );
  }

  Map<int, _PdfObject> _parseObjects(Uint8List bytes, String latin) {
    final objects = <int, _PdfObject>{};
    final headerPattern = RegExp(r'(?:^|[\r\n])(\d+)\s+(\d+)\s+obj\b');
    final matches = headerPattern.allMatches(latin).toList();

    for (var i = 0; i < matches.length; i++) {
      final m = matches[i];
      final objId = int.tryParse(m.group(1)!);
      if (objId == null) continue;

      final bodyStart = m.end;
      final nextObjStart = i + 1 < matches.length ? matches[i + 1].start : latin.length;
      final endObjIdx = latin.indexOf('endobj', bodyStart);
      final bodyEnd = (endObjIdx >= 0 && endObjIdx < nextObjStart)
          ? endObjIdx
          : nextObjStart;
      if (bodyEnd <= bodyStart) continue;

      final bodyText = latin.substring(bodyStart, bodyEnd);
      Uint8List? streamBytes;
      String dictText = bodyText;

      final streamMarkerIdx = bodyText.indexOf('stream');
      if (streamMarkerIdx >= 0) {
        dictText = bodyText.substring(0, streamMarkerIdx);
        var rawStart = bodyStart + streamMarkerIdx + 'stream'.length;
        // Skip single EOL after "stream" (\r\n or \n or \r)
        if (rawStart < bytes.length && bytes[rawStart] == 0x0D) {
          rawStart++;
          if (rawStart < bytes.length && bytes[rawStart] == 0x0A) {
            rawStart++;
          }
        } else if (rawStart < bytes.length && bytes[rawStart] == 0x0A) {
          rawStart++;
        }

        final endStreamRel = bodyText.lastIndexOf('endstream');
        var rawEnd = endStreamRel >= 0 ? bodyStart + endStreamRel : bodyEnd;
        // Trim trailing EOL directly preceding endstream
        while (rawEnd > rawStart &&
            (bytes[rawEnd - 1] == 0x0A || bytes[rawEnd - 1] == 0x0D)) {
          rawEnd--;
        }
        if (rawEnd >= rawStart && rawEnd <= bytes.length) {
          streamBytes = Uint8List.sublistView(bytes, rawStart, rawEnd);
        }
      }

      objects[objId] = _PdfObject(
        id: objId,
        dictText: dictText,
        rawStreamBytes: streamBytes,
      );
    }
    return objects;
  }

  List<int> _resolvePageOrder(Map<int, _PdfObject> objects) {
    // 1. Try Catalog -> Pages -> recursive Kids walk
    _PdfObject? catalog;
    for (final obj in objects.values) {
      if (RegExp(r'/Type\s*/Catalog\b').hasMatch(obj.dictText)) {
        catalog = obj;
        break;
      }
    }

    final visited = <int>{};
    final result = <int>[];

    void walkNode(int objId) {
      if (!visited.add(objId)) return;
      final obj = objects[objId];
      if (obj == null) return;
      if (RegExp(r'/Type\s*/Pages\b').hasMatch(obj.dictText)) {
        final kidsMatch = RegExp(r'/Kids\s*\[([^\]]*)\]').firstMatch(obj.dictText);
        if (kidsMatch != null) {
          final refs = RegExp(r'(\d+)\s+\d+\s+R').allMatches(kidsMatch.group(1)!);
          for (final ref in refs) {
            final childId = int.tryParse(ref.group(1)!);
            if (childId != null) walkNode(childId);
          }
        }
      } else if (RegExp(r'/Type\s*/Page\b').hasMatch(obj.dictText)) {
        result.add(objId);
      }
    }

    if (catalog != null) {
      final pagesRef =
          RegExp(r'/Pages\s+(\d+)\s+\d+\s+R').firstMatch(catalog.dictText);
      if (pagesRef != null) {
        final pagesRootId = int.tryParse(pagesRef.group(1)!);
        if (pagesRootId != null) {
          walkNode(pagesRootId);
        }
      }
    }

    if (result.isNotEmpty) return result;

    // 2. Fallback: collect all /Type /Page objects sorted by object id
    final fallbackIds = <int>[];
    for (final obj in objects.values) {
      if (RegExp(r'/Type\s*/Page\b(?!s)').hasMatch(obj.dictText)) {
        fallbackIds.add(obj.id);
      }
    }
    fallbackIds.sort();
    return fallbackIds;
  }

  ({double width, double height}) _resolveMediaBox(
    _PdfObject pageObj,
    Map<int, _PdfObject> objects,
  ) {
    _PdfObject? current = pageObj;
    final seen = <int>{};
    while (current != null && seen.add(current.id)) {
      final match = RegExp(
        r'/MediaBox\s*\[\s*(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s*\]',
      ).firstMatch(current.dictText);
      if (match != null) {
        final x0 = double.tryParse(match.group(1)!) ?? 0.0;
        final y0 = double.tryParse(match.group(2)!) ?? 0.0;
        final x1 = double.tryParse(match.group(3)!) ?? _defaultWidth;
        final y1 = double.tryParse(match.group(4)!) ?? _defaultHeight;
        final w = (x1 - x0).abs();
        final h = (y1 - y0).abs();
        if (w > 20 && h > 20) {
          return (width: w, height: h);
        }
      }
      final parentRef =
          RegExp(r'/Parent\s+(\d+)\s+\d+\s+R').firstMatch(current.dictText);
      if (parentRef == null) break;
      final parentId = int.tryParse(parentRef.group(1)!);
      current = parentId == null ? null : objects[parentId];
    }
    return (width: _defaultWidth, height: _defaultHeight);
  }

  int _resolveRotation(
    _PdfObject pageObj,
    Map<int, _PdfObject> objects,
  ) {
    _PdfObject? current = pageObj;
    final seen = <int>{};
    while (current != null && seen.add(current.id)) {
      final match = RegExp(r'/Rotate\s+(-?\d+)').firstMatch(current.dictText);
      if (match != null) {
        final raw = int.tryParse(match.group(1)!) ?? 0;
        return ((raw % 360) + 360) % 360;
      }
      final parentRef =
          RegExp(r'/Parent\s+(\d+)\s+\d+\s+R').firstMatch(current.dictText);
      if (parentRef == null) break;
      final parentId = int.tryParse(parentRef.group(1)!);
      current = parentId == null ? null : objects[parentId];
    }
    return 0;
  }

  List<String> _extractPageContentStreams(
    _PdfObject pageObj,
    Map<int, _PdfObject> objects,
  ) {
    final streams = <String>[];

    // Array of content references: /Contents [7 0 R 8 0 R]
    final arrayMatch =
        RegExp(r'/Contents\s*\[([^\]]*)\]').firstMatch(pageObj.dictText);
    if (arrayMatch != null) {
      final refs = RegExp(r'(\d+)\s+\d+\s+R').allMatches(arrayMatch.group(1)!);
      for (final ref in refs) {
        final id = int.tryParse(ref.group(1)!);
        final target = id == null ? null : objects[id];
        final decoded = target == null ? null : _decodeStream(target);
        if (decoded != null && decoded.isNotEmpty) {
          streams.add(decoded);
        }
      }
      return streams;
    }

    // Single indirect reference: /Contents 7 0 R
    final singleMatch =
        RegExp(r'/Contents\s+(\d+)\s+\d+\s+R').firstMatch(pageObj.dictText);
    if (singleMatch != null) {
      final id = int.tryParse(singleMatch.group(1)!);
      final target = id == null ? null : objects[id];
      final decoded = target == null ? null : _decodeStream(target);
      if (decoded != null && decoded.isNotEmpty) {
        streams.add(decoded);
      }
      return streams;
    }

    // Inline stream directly on page object (rare)
    final inline = _decodeStream(pageObj);
    if (inline != null && inline.isNotEmpty) {
      streams.add(inline);
    }
    return streams;
  }

  String? _decodeStream(_PdfObject obj) {
    final raw = obj.rawStreamBytes;
    if (raw == null || raw.isEmpty) return null;

    final isFlate = RegExp(r'/Filter\s*(?:\[\s*)?/FlateDecode\b')
        .hasMatch(obj.dictText);
    if (!isFlate) {
      return latin1.decode(raw, allowInvalid: true);
    }

    try {
      final inflated = zlib.decode(raw);
      return latin1.decode(inflated, allowInvalid: true);
    } on Object {
      // Some PDF producers emit raw deflate without zlib header.
      try {
        final inflated = ZLibDecoder(raw: true).convert(raw);
        return latin1.decode(inflated, allowInvalid: true);
      } on Object {
        return null;
      }
    }
  }

  PdfMetadata _parseMetadata(String latin, Map<int, _PdfObject> objects) {
    String? infoDict;

    // Inspect the last trailer dictionary so incremental updates that update
    // or strip /Info take precedence over earlier revisions.
    final trailerMatches =
        RegExp(r'\btrailer\s*<<([\s\S]*?)>>').allMatches(latin).toList();
    if (trailerMatches.isNotEmpty) {
      final lastTrailer = trailerMatches.last.group(1) ?? '';
      final infoRef = RegExp(r'/Info\s+(\d+)\s+\d+\s+R').firstMatch(lastTrailer);
      if (infoRef == null) {
        return const PdfMetadata();
      }
      final id = int.tryParse(infoRef.group(1)!);
      if (id != null && objects.containsKey(id)) {
        infoDict = objects[id]!.dictText;
      }
    } else {
      // Fallback for trailer-less PDFs: locate an object containing /Title or /Producer.
      for (final obj in objects.values) {
        if (obj.dictText.contains('/Title') ||
            obj.dictText.contains('/Producer')) {
          infoDict = obj.dictText;
          break;
        }
      }
    }

    if (infoDict == null) return const PdfMetadata();

    String extractField(String key) {
      final lit = RegExp('/$key\\s*\\(([^()\\\\]*(?:\\\\.[^()\\\\]*)*)\\)')
          .firstMatch(infoDict!);
      if (lit != null) {
        return _unescapePdfLiteral(lit.group(1)!).trim();
      }
      final hex = RegExp('/$key\\s*<([0-9A-Fa-f\\s]+)>').firstMatch(infoDict);
      if (hex != null) {
        return _decodePdfHexString(hex.group(1)!).trim();
      }
      return '';
    }

    return PdfMetadata(
      title: extractField('Title'),
      author: extractField('Author'),
      producer: extractField('Producer'),
      subject: extractField('Subject'),
      creationDate: extractField('CreationDate'),
    );
  }

  ({List<PdfTextRun> runs, List<String> lines}) _extractTextFromStream(
    String stream, {
    required double pageWidth,
    required double pageHeight,
  }) {
    final runs = <PdfTextRun>[];
    final lines = <String>[];

    // Parse inside BT ... ET blocks while tracking text coordinates and font size.
    final btBlocks = RegExp(r'\bBT\b(.*?)\bET\b', dotAll: true).allMatches(stream);

    if (btBlocks.isEmpty) {
      // Fallback: extract any bare literal/hex Tj tokens in the stream
      final fallback = _extractLooseStrings(stream);
      return (runs: const [], lines: fallback);
    }

    for (final block in btBlocks) {
      final body = block.group(1) ?? '';
      var currentX = 54.0;
      var currentY = pageHeight - 72.0;
      var fontSize = 11.0;
      var leading = 14.0;
      var isBold = false;

      // Tokenize sequentially so positioning operators update before text operators.
      final tokenPattern = RegExp(
        r'/([A-Za-z0-9_+-]+)\s+(\d+(?:\.\d+)?)\s+Tf'
        r'|(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+Tm'
        r'|(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(Td|TD)'
        r'|(-?\d+(?:\.\d+)?)\s+TL'
        r'|(\bT\*)'
        r'|\(([^()\\]*(?:\\.[^()\\]*)*)\)\s*(Tj|\x27|")'
        r'|<([0-9A-Fa-f\s]+)>\s*(Tj|\x27|")'
        r'|\[([^\]]*)\]\s*TJ',
        dotAll: true,
      );

      for (final m in tokenPattern.allMatches(body)) {
        if (m.group(1) != null) {
          // /Font size Tf
          final fontName = m.group(1)!.toUpperCase();
          fontSize = double.tryParse(m.group(2)!) ?? fontSize;
          isBold = fontName.contains('F2') || fontName.contains('BOLD');
        } else if (m.group(3) != null) {
          // a b c d e f Tm
          currentX = double.tryParse(m.group(7)!) ?? currentX;
          currentY = double.tryParse(m.group(8)!) ?? currentY;
        } else if (m.group(9) != null) {
          // tx ty Td|TD
          final tx = double.tryParse(m.group(9)!) ?? 0.0;
          final ty = double.tryParse(m.group(10)!) ?? 0.0;
          currentX += tx;
          currentY += ty;
          if (m.group(11) == 'TD') {
            leading = -ty;
          }
        } else if (m.group(12) != null) {
          // leading TL
          leading = double.tryParse(m.group(12)!) ?? leading;
        } else if (m.group(13) != null) {
          // T*
          currentY -= leading;
        } else if (m.group(14) != null) {
          // (...) Tj / ' / "
          if (m.group(15) == "'" || m.group(15) == '"') {
            currentY -= leading;
          }
          final text = _unescapePdfLiteral(m.group(14)!).trim();
          if (text.isNotEmpty) {
            lines.add(text);
            runs.add(
              PdfTextRun(
                text: text,
                x: (currentX / pageWidth).clamp(0.02, 0.95),
                y: (1.0 - (currentY / pageHeight)).clamp(0.02, 0.96),
                fontSize: fontSize.clamp(6.0, 36.0),
                isBold: isBold,
              ),
            );
          }
        } else if (m.group(16) != null) {
          // <HEX> Tj / ' / "
          if (m.group(17) == "'" || m.group(17) == '"') {
            currentY -= leading;
          }
          final text = _decodePdfHexString(m.group(16)!).trim();
          if (text.isNotEmpty) {
            lines.add(text);
            runs.add(
              PdfTextRun(
                text: text,
                x: (currentX / pageWidth).clamp(0.02, 0.95),
                y: (1.0 - (currentY / pageHeight)).clamp(0.02, 0.96),
                fontSize: fontSize.clamp(6.0, 36.0),
                isBold: isBold,
              ),
            );
          }
        } else if (m.group(18) != null) {
          // [...] TJ array
          final text = _decodeTjArray(m.group(18)!).trim();
          if (text.isNotEmpty) {
            lines.add(text);
            runs.add(
              PdfTextRun(
                text: text,
                x: (currentX / pageWidth).clamp(0.02, 0.95),
                y: (1.0 - (currentY / pageHeight)).clamp(0.02, 0.96),
                fontSize: fontSize.clamp(6.0, 36.0),
                isBold: isBold,
              ),
            );
          }
        }
      }
    }

    return (runs: runs, lines: lines);
  }

  List<String> _extractLooseStrings(String stream) {
    final result = <String>[];
    final pattern = RegExp(
      r'\(([^()\\]*(?:\\.[^()\\]*)*)\)\s*Tj|<([0-9A-Fa-f\s]+)>\s*Tj|\[([^\]]*)\]\s*TJ',
      dotAll: true,
    );
    for (final m in pattern.allMatches(stream)) {
      String text = '';
      if (m.group(1) != null) {
        text = _unescapePdfLiteral(m.group(1)!).trim();
      } else if (m.group(2) != null) {
        text = _decodePdfHexString(m.group(2)!).trim();
      } else if (m.group(3) != null) {
        text = _decodeTjArray(m.group(3)!).trim();
      }
      if (text.isNotEmpty) result.add(text);
    }
    return result;
  }

  static String _decodeTjArray(String arrayBody) {
    final buf = StringBuffer();
    final itemPattern = RegExp(
      r'\(([^()\\]*(?:\\.[^()\\]*)*)\)|<([0-9A-Fa-f\s]+)>|(-?\d+(?:\.\d+)?)',
    );
    for (final m in itemPattern.allMatches(arrayBody)) {
      if (m.group(1) != null) {
        buf.write(_unescapePdfLiteral(m.group(1)!));
      } else if (m.group(2) != null) {
        buf.write(_decodePdfHexString(m.group(2)!));
      } else if (m.group(3) != null) {
        final kern = double.tryParse(m.group(3)!) ?? 0.0;
        // Large negative kerning offset in PDF TJ arrays represents a word space.
        if (kern <= -140 && buf.isNotEmpty && !buf.toString().endsWith(' ')) {
          buf.write(' ');
        }
      }
    }
    return buf.toString();
  }

  static String _unescapePdfLiteral(String input) {
    final buf = StringBuffer();
    var i = 0;
    while (i < input.length) {
      final ch = input.codeUnitAt(i);
      if (ch == 0x5C && i + 1 < input.length) {
        final next = input.codeUnitAt(i + 1);
        switch (next) {
          case 0x6E: // n
            buf.write('\n');
            i += 2;
          case 0x72: // r
            buf.write('\r');
            i += 2;
          case 0x74: // t
            buf.write('\t');
            i += 2;
          case 0x62: // b
            buf.write('\b');
            i += 2;
          case 0x66: // f
            buf.write('\f');
            i += 2;
          case 0x28: // (
          case 0x29: // )
          case 0x5C: // \
            buf.writeCharCode(next);
            i += 2;
          case 0x0A: // line continuation
            i += 2;
          case 0x0D:
            i += (i + 2 < input.length && input.codeUnitAt(i + 2) == 0x0A)
                ? 3
                : 2;
          default:
            // Octal escape \ddd
            if (next >= 0x30 && next <= 0x37) {
              var octEnd = i + 2;
              while (octEnd < math.min(i + 4, input.length)) {
                final d = input.codeUnitAt(octEnd);
                if (d < 0x30 || d > 0x37) break;
                octEnd++;
              }
              final code = int.tryParse(input.substring(i + 1, octEnd), radix: 8);
              if (code != null) buf.writeCharCode(code & 0xFF);
              i = octEnd;
            } else {
              buf.writeCharCode(next);
              i += 2;
            }
        }
      } else {
        buf.writeCharCode(ch);
        i++;
      }
    }
    return buf.toString();
  }

  static String _decodePdfHexString(String rawHex) {
    final cleaned = rawHex.replaceAll(RegExp(r'\s+'), '');
    if (cleaned.isEmpty) return '';
    final padded = cleaned.length.isOdd ? '${cleaned}0' : cleaned;
    final out = <int>[];
    for (var i = 0; i < padded.length; i += 2) {
      final byte = int.tryParse(padded.substring(i, i + 2), radix: 16);
      if (byte != null) out.add(byte);
    }
    if (out.length >= 2 && out[0] == 0xFE && out[1] == 0xFF) {
      // UTF-16BE string
      final codeUnits = <int>[];
      for (var i = 2; i + 1 < out.length; i += 2) {
        codeUnits.add((out[i] << 8) | out[i + 1]);
      }
      return String.fromCharCodes(codeUnits);
    }
    return latin1.decode(out, allowInvalid: true);
  }
}

class _PdfObject {
  const _PdfObject({
    required this.id,
    required this.dictText,
    required this.rawStreamBytes,
  });

  final int id;
  final String dictText;
  final Uint8List? rawStreamBytes;
}
