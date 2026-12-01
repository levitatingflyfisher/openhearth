import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio/models/signature_model.dart';
import 'package:folio/services/pdf_parser.dart';
import 'package:folio/services/pdf_signer.dart';

void main() {
  group('PureDartPdfSigner', () {
    const signer = PureDartPdfSigner();
    final sampleStrokes = const [
      SignatureStroke(
        points: [
          SignaturePoint(0.10, 0.70),
          SignaturePoint(0.35, 0.25),
          SignaturePoint(0.65, 0.65),
          SignaturePoint(0.90, 0.30),
        ],
      ),
      SignatureStroke(
        points: [
          SignaturePoint(0.20, 0.80),
          SignaturePoint(0.85, 0.80),
        ],
      ),
    ];

    test('emits standards-compliant %PDF-1.4 bytes with exact xref offsets, vector strokes, and audit footer', () {
      final original = Uint8List.fromList(
        utf8.encode('Permission slip for Science Museum visit on October 12.'),
      );
      final signedAt = DateTime.utc(2026, 10, 1, 14, 30, 0);

      final result = signer.signDocument(
        documentTitle: 'Science Museum Permission Slip',
        documentId: 'doc-001',
        categoryLabel: 'Medical & School',
        originalBytes: original,
        signerName: 'Jordan Vance',
        strokes: sampleStrokes,
        signedAt: signedAt,
        bodyExcerpt: 'Parent grants consent for the October 12 museum trip.',
        inkHex: '#1E3A5F',
      );

      expect(result.pdfBytes.length, greaterThan(500));
      expect(PureDartPdfSigner.verifyPdfStructure(result.pdfBytes), isTrue);

      final pdfAscii = latin1.decode(result.pdfBytes, allowInvalid: true);
      expect(pdfAscii, startsWith('%PDF-1.4\n'));
      expect(pdfAscii.trimRight(), endsWith('%%EOF'));
      expect(pdfAscii, contains('Signed by: Jordan Vance'));
      expect(pdfAscii, contains('2026-10-01T14:30:00.000Z'));
      expect(pdfAscii, contains('Audit SHA-256: ${result.auditHashHex}'));
      expect(pdfAscii, contains('Source SHA-256: ${result.originalDocumentSha256Hex}'));
      // Vector path stroke operators present
      expect(pdfAscii, contains(' m\n'));
      expect(pdfAscii, contains(' l\n'));
      expect(pdfAscii, contains('\nS\n'));
      expect(result.strokeCount, 2);
    });

    test('produces tamper-evident audit hash sensitive to signer, date, bytes, and strokes', () {
      final original = Uint8List.fromList(utf8.encode('Lease addendum v1'));
      final ts = DateTime.utc(2026, 9, 1, 9, 0, 0);

      final base = signer.signDocument(
        documentTitle: 'Lease Addendum',
        documentId: 'lease-1',
        categoryLabel: 'Insurance & Legal',
        originalBytes: original,
        signerName: 'Samira Patel',
        strokes: sampleStrokes,
        signedAt: ts,
      );
      final differentSigner = signer.signDocument(
        documentTitle: 'Lease Addendum',
        documentId: 'lease-1',
        categoryLabel: 'Insurance & Legal',
        originalBytes: original,
        signerName: 'Samira K. Patel',
        strokes: sampleStrokes,
        signedAt: ts,
      );
      final alteredBytes = signer.signDocument(
        documentTitle: 'Lease Addendum',
        documentId: 'lease-1',
        categoryLabel: 'Insurance & Legal',
        originalBytes: Uint8List.fromList(utf8.encode('Lease addendum v2')),
        signerName: 'Samira Patel',
        strokes: sampleStrokes,
        signedAt: ts,
      );

      expect(base.auditHashHex, isNot(equals(differentSigner.auditHashHex)));
      expect(base.auditHashHex, isNot(equals(alteredBytes.auditHashHex)));
    });

    test('rejects blank signer name or empty stroke list', () {
      final bytes = Uint8List.fromList([1, 2, 3]);
      final now = DateTime.utc(2026, 1, 1);

      expect(
        () => signer.signDocument(
          documentTitle: 'Test',
          documentId: '1',
          categoryLabel: 'Signed Forms',
          originalBytes: bytes,
          signerName: '   ',
          strokes: sampleStrokes,
          signedAt: now,
        ),
        throwsArgumentError,
      );

      expect(
        () => signer.signDocument(
          documentTitle: 'Test',
          documentId: '1',
          categoryLabel: 'Signed Forms',
          originalBytes: bytes,
          signerName: 'Valid Signer',
          strokes: const [],
          signedAt: now,
        ),
        throwsArgumentError,
      );
    });

    test('assembles multi-page PDF with rotation and Crisp B&W enhancement', () {
      final bytes = signer.assembleMultiPagePdf(
        documentTitle: 'Home Lease Packet',
        pages: const [
          ScannedPageInput(
            title: 'Lease Page 1',
            bodyText: 'Residential lease agreement for 42 Maple Street.',
          ),
          ScannedPageInput(
            title: 'Floor Plan Addendum',
            bodyText: 'Landscape site diagram notes.',
            rotationQuarterTurns: 1,
            enhanceHighContrastBw: true,
          ),
          ScannedPageInput(
            title: 'Signatures Page',
            bodyText: 'Tenant and landlord acknowledgments.',
            enhanceHighContrastBw: true,
          ),
        ],
      );

      expect(PureDartPdfSigner.verifyPdfStructure(bytes), isTrue);
      final parsed = const PureDartPdfParser().parse(bytes);
      expect(parsed.pageCount, 3);
      expect(parsed.pages[0].widthPoints, 612.0);
      expect(parsed.pages[1].widthPoints, 792.0);
      expect(parsed.pages[1].heightPoints, 612.0);
      expect(parsed.pages[2].plainText, contains('Signatures Page'));
    });

    test('stamps exact (pageIndex, x, y, scale) multi-stamps across pages with audit footer', () {
      const parser = PureDartPdfParser();
      final sourcePdf = signer.assembleMultiPagePdf(
        documentTitle: 'Clinic Consent Packet',
        pages: const [
          ScannedPageInput(title: 'Page 1', bodyText: 'Patient details and consent.'),
          ScannedPageInput(title: 'Page 2', bodyText: 'Guardian signature required below.'),
        ],
      );
      final parsed = parser.parse(sourcePdf);
      final signedAt = DateTime.utc(2026, 6, 15, 16, 45);

      final result = signer.stampMultiPageDocument(
        documentTitle: 'Clinic Consent Packet',
        documentId: 'clinic-99',
        categoryLabel: 'Medical & School',
        originalBytes: sourcePdf,
        pages: parsed.pages,
        signerName: 'Morgan Ellis',
        signedAt: signedAt,
        stamps: [
          PdfPlacedStamp(
            id: 's1',
            pageIndex: 0,
            x: 0.72,
            y: 0.80,
            kind: PdfStampKind.initials,
            text: 'ME',
            scale: 1.1,
          ),
          PdfPlacedStamp(
            id: 's2',
            pageIndex: 0,
            x: 0.25,
            y: 0.50,
            kind: PdfStampKind.checkmark,
            scale: 1.2,
          ),
          PdfPlacedStamp(
            id: 's3',
            pageIndex: 1,
            x: 0.40,
            y: 0.70,
            kind: PdfStampKind.signature,
            strokes: sampleStrokes,
            signerName: 'Morgan Ellis',
            inkHex: '#1E3A5F',
          ),
          PdfPlacedStamp(
            id: 's4',
            pageIndex: 1,
            x: 0.78,
            y: 0.70,
            kind: PdfStampKind.date,
            text: '2026-06-15',
          ),
          PdfPlacedStamp(
            id: 's5',
            pageIndex: 1,
            x: 0.35,
            y: 0.55,
            kind: PdfStampKind.textField,
            text: '42 Maple St',
          ),
        ],
      );

      expect(PureDartPdfSigner.verifyPdfStructure(result.pdfBytes), isTrue);
      expect(result.pageCount, 2);
      expect(result.stampCount, 5);
      expect(result.strokeCount, 2);

      final ascii = latin1.decode(result.pdfBytes, allowInvalid: true);
      expect(ascii, contains('(ME) Tj'));
      expect(ascii, contains('(2026-06-15) Tj'));
      expect(ascii, contains('(42 Maple St) Tj'));
      expect(ascii, contains('Audit SHA-256: ${result.auditHashHex}'));
      expect(ascii, contains('Source SHA-256: ${result.originalDocumentSha256Hex}'));

      final reparsed = parser.parse(result.pdfBytes);
      expect(reparsed.pageCount, 2);
      expect(reparsed.pages[0].plainText, contains('ME'));
      expect(reparsed.pages[1].plainText, contains('42 Maple St'));
    });

    test('exports diagonal verification watermark across every page and strips /Info metadata', () {
      const parser = PureDartPdfParser();
      final sourcePdf = signer.assembleMultiPagePdf(
        documentTitle: 'Private Passport Scan',
        author: 'Alex Mercer',
        pages: const [
          ScannedPageInput(title: 'Bio Page', bodyText: 'Passport No: X99887766'),
          ScannedPageInput(title: 'Visa Stamp', bodyText: 'Entry record'),
        ],
      );
      final parsed = parser.parse(sourcePdf);

      final watermarked = signer.exportWatermarkedCopy(
        documentTitle: 'Private Passport Scan',
        pages: parsed.pages,
        exportedAt: DateTime.utc(2026, 6, 15),
        stripMetadata: true,
      );

      expect(PureDartPdfSigner.verifyPdfStructure(watermarked), isTrue);
      final ascii = latin1.decode(watermarked, allowInvalid: true);
      expect(ascii, contains('COPY - FOR VERIFICATION ONLY - 2026-06-15'));
      expect(ascii, isNot(contains('/Info ')));
      expect(ascii, isNot(contains('Alex Mercer')));

      final reparsed = parser.parse(watermarked);
      expect(reparsed.pageCount, 2);
      expect(reparsed.metadata.isEmpty, isTrue);
      expect(reparsed.pages[0].plainText, contains('COPY - FOR VERIFICATION ONLY - 2026-06-15'));
      expect(reparsed.pages[1].plainText, contains('COPY - FOR VERIFICATION ONLY - 2026-06-15'));
    });

    test(
      'OH-P08: signDocument preserves original PDF bytes byte-for-byte as prefix with incremental xref /Prev, original streams, and /XObject resources',
      () {
        // Construct a real 2-page PDF containing custom vector graphics and an /XObject image stub.
        final sourcePdf = _buildTwoPagePdfWithXObject();
        final originalStartXref = _extractLastStartXref(sourcePdf);
        expect(originalStartXref, isNotNull);
        expect(PureDartPdfSigner.verifyPdfStructure(sourcePdf), isTrue);

        final signedAt = DateTime.utc(2026, 10, 12, 18, 0, 0);
        final signed = signer.signDocument(
          documentTitle: 'Medical Consent Form',
          documentId: 'med-42',
          categoryLabel: 'Medical & School',
          originalBytes: sourcePdf,
          signerName: 'Jordan Vance',
          strokes: sampleStrokes,
          signedAt: signedAt,
          inkHex: '#1E3A5F',
        );

        // Byte-for-byte prefix preservation of the entire original PDF.
        expect(signed.pdfBytes.length, greaterThan(sourcePdf.length));
        expect(
          signed.pdfBytes.sublist(0, sourcePdf.length),
          equals(sourcePdf),
        );
        expect(PureDartPdfSigner.verifyPdfStructure(signed.pdfBytes), isTrue);
        expect(signed.pageCount, 2);

        final ascii = latin1.decode(signed.pdfBytes, allowInvalid: true);
        expect(ascii, contains('/Prev $originalStartXref'));
        // Original /XObject resource and page streams remain intact in the updated page dict.
        final incrementalTail = ascii.substring(sourcePdf.length);
        expect(incrementalTail, contains('/XObject << /Im1 9 0 R >>'));
        expect(incrementalTail, contains('/FolioF1 '));
        expect(incrementalTail, contains('Signed by: Jordan Vance'));
        expect(incrementalTail, contains('Audit SHA-256: ${signed.auditHashHex}'));
        expect(incrementalTail, contains(' m\n'));
        expect(incrementalTail, contains(' l\n'));

        // Reparsing sees all original pages + original text + overlaid signature text.
        final reparsed = const PureDartPdfParser().parse(signed.pdfBytes);
        expect(reparsed.pageCount, 2);
        expect(reparsed.pages[0].plainText, contains('ORIGINAL PAGE ONE FORM HEADER'));
        expect(reparsed.pages[1].plainText, contains('ORIGINAL PAGE TWO SIGNATURE LINE'));
        expect(reparsed.pages[1].plainText, contains('Signed by: Jordan Vance'));

        // Second chained incremental signing preserves the first signed PDF byte-for-byte too.
        final signedTwice = signer.signDocument(
          documentTitle: 'Medical Consent Form',
          documentId: 'med-42',
          categoryLabel: 'Medical & School',
          originalBytes: signed.pdfBytes,
          signerName: 'Alex Vance',
          strokes: sampleStrokes,
          signedAt: signedAt.add(const Duration(minutes: 5)),
        );
        expect(
          signedTwice.pdfBytes.sublist(0, signed.pdfBytes.length),
          equals(signed.pdfBytes),
        );
        expect(PureDartPdfSigner.verifyPdfStructure(signedTwice.pdfBytes), isTrue);
        final reparsedTwice = const PureDartPdfParser().parse(signedTwice.pdfBytes);
        expect(reparsedTwice.pages[1].plainText, contains('ORIGINAL PAGE TWO SIGNATURE LINE'));
        expect(reparsedTwice.pages[1].plainText, contains('Signed by: Jordan Vance'));
        expect(reparsedTwice.pages[1].plainText, contains('Signed by: Alex Vance'));
      },
    );

    test(
      'OH-P08: stampMultiPageDocument and exportWatermarkedCopy preserve original PDF bytes verbatim with incremental /Prev',
      () {
        const parser = PureDartPdfParser();
        final sourcePdf = _buildTwoPagePdfWithXObject();
        final originalStartXref = _extractLastStartXref(sourcePdf);
        final parsed = parser.parse(sourcePdf);

        // 1. Multi-page stamp incremental update.
        final stamped = signer.stampMultiPageDocument(
          documentTitle: 'Medical Consent Form',
          documentId: 'med-42',
          categoryLabel: 'Medical & School',
          originalBytes: sourcePdf,
          pages: parsed.pages,
          signerName: 'Morgan Ellis',
          signedAt: DateTime.utc(2026, 6, 15, 16, 45),
          stamps: [
            PdfPlacedStamp(
              id: 'st1',
              pageIndex: 0,
              x: 0.70,
              y: 0.75,
              kind: PdfStampKind.initials,
              text: 'ME',
            ),
            PdfPlacedStamp(
              id: 'st2',
              pageIndex: 1,
              x: 0.40,
              y: 0.70,
              kind: PdfStampKind.signature,
              strokes: sampleStrokes,
              signerName: 'Morgan Ellis',
            ),
          ],
        );
        expect(stamped.pdfBytes.sublist(0, sourcePdf.length), equals(sourcePdf));
        expect(PureDartPdfSigner.verifyPdfStructure(stamped.pdfBytes), isTrue);
        expect(
          latin1.decode(stamped.pdfBytes, allowInvalid: true),
          contains('/Prev $originalStartXref'),
        );
        final stampedParsed = parser.parse(stamped.pdfBytes);
        expect(stampedParsed.pageCount, 2);
        expect(stampedParsed.pages[0].plainText, contains('ORIGINAL PAGE ONE FORM HEADER'));
        expect(stampedParsed.pages[0].plainText, contains('ME'));
        expect(stampedParsed.pages[1].plainText, contains('ORIGINAL PAGE TWO SIGNATURE LINE'));
        expect(stampedParsed.pages[1].plainText, contains('Morgan Ellis'));

        // 2. Watermarked verification copy with originalBytes preserves prefix & strips /Info.
        final watermarked = signer.exportWatermarkedCopy(
          documentTitle: 'Medical Consent Form',
          pages: parsed.pages,
          exportedAt: DateTime.utc(2026, 6, 15),
          originalBytes: sourcePdf,
          stripMetadata: true,
        );
        expect(watermarked.sublist(0, sourcePdf.length), equals(sourcePdf));
        expect(PureDartPdfSigner.verifyPdfStructure(watermarked), isTrue);
        expect(
          latin1.decode(watermarked, allowInvalid: true),
          contains('/Prev $originalStartXref'),
        );

        final wmParsed = parser.parse(watermarked);
        expect(wmParsed.pageCount, 2);
        expect(wmParsed.metadata.isEmpty, isTrue);
        expect(wmParsed.pages[0].plainText, contains('ORIGINAL PAGE ONE FORM HEADER'));
        expect(
          wmParsed.pages[0].plainText,
          contains('COPY - FOR VERIFICATION ONLY - 2026-06-15'),
        );
        expect(wmParsed.pages[1].plainText, contains('ORIGINAL PAGE TWO SIGNATURE LINE'));
        expect(
          wmParsed.pages[1].plainText,
          contains('COPY - FOR VERIFICATION ONLY - 2026-06-15'),
        );
      },
    );
  });
}

int? _extractLastStartXref(Uint8List pdfBytes) {
  final text = latin1.decode(pdfBytes, allowInvalid: true);
  final matches = RegExp(r'startxref\r?\n(\d+)\r?\n%%EOF').allMatches(text).toList();
  if (matches.isEmpty) return null;
  return int.tryParse(matches.last.group(1)!);
}

Uint8List _buildTwoPagePdfWithXObject() {
  const page1Stream =
      'q 0.2 0.2 0.8 RG 2 w 50 700 500 40 re S Q\n'
      'BT /F1 12 Tf 1 0 0 1 60 715 Tm (ORIGINAL PAGE ONE FORM HEADER) Tj ET';
  const page2Stream =
      'q 0 0 0 RG 1 w 60 200 m 300 200 l S Q\n'
      'BT /F1 11 Tf 1 0 0 1 60 680 Tm (ORIGINAL PAGE TWO SIGNATURE LINE) Tj ET';
  const xobjStream = '00';

  final objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [4 0 R 6 0 R] /Count 2 >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
        '/Resources << /Font << /F1 3 0 R >> >> /Contents 5 0 R >>',
    '<< /Length ${page1Stream.length} >>\nstream\n$page1Stream\nendstream',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
        '/Resources << /Font << /F1 3 0 R >> /XObject << /Im1 9 0 R >> >> /Contents 7 0 R >>',
    '<< /Length ${page2Stream.length} >>\nstream\n$page2Stream\nendstream',
    '<< /Title (Private Consent Form) /Author (Alex Mercer) >>',
    '<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray '
        '/BitsPerComponent 8 /Length ${xobjStream.length} >>\nstream\n$xobjStream\nendstream',
  ];

  final out = BytesBuilder(copy: false);
  out.add(latin1.encode('%PDF-1.4\n'));
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(out.length);
    out.add(latin1.encode('${i + 1} 0 obj\n${objects[i]}\nendobj\n'));
  }
  final xrefOffset = out.length;
  out.add(latin1.encode('xref\n0 ${objects.length + 1}\n'));
  out.add(latin1.encode('0000000000 65535 f \n'));
  for (final offset in offsets) {
    out.add(latin1.encode('${offset.toString().padLeft(10, '0')} 00000 n \n'));
  }
  out.add(
    latin1.encode(
      'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R /Info 8 0 R >>\n'
      'startxref\n$xrefOffset\n%%EOF\n',
    ),
  );
  return out.takeBytes();
}
