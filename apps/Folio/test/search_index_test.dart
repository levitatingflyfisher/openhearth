import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:folio/models/vault_document.dart';
import 'package:folio/services/ocr_extractor.dart';
import 'package:folio/services/search_index.dart';

void main() {
  final t0 = DateTime.utc(2026, 5, 1);

  VaultDocument makeDoc({
    required String id,
    required String title,
    required DocumentCategory category,
    List<String> tags = const [],
    String notes = '',
    String ocrText = '',
    DateTime? deletedAt,
  }) {
    return VaultDocument(
      id: id,
      title: title,
      category: category,
      fileName: '$id.pdf',
      mimeType: 'application/pdf',
      byteLength: 100,
      sha256Hex: 'abc',
      createdAt: t0,
      updatedAt: t0,
      tags: tags,
      notes: notes,
      ocrText: ocrText,
      deletedAt: deletedAt,
    );
  }

  group('VaultSearchIndex BM25 ranking & snippets', () {
    test('ranks title match above OCR body match and skips soft-deleted docs', () {
      final index = VaultSearchIndex();
      index.rebuild([
        makeDoc(
          id: 'doc-ocr',
          title: 'Annual Household Summary',
          category: DocumentCategory.taxFinance,
          ocrText: 'Included receipt for passport photo booth at town hall.',
        ),
        makeDoc(
          id: 'doc-title',
          title: 'Child Passport Renewal',
          category: DocumentCategory.identityPassports,
          tags: const ['travel', 'passport'],
          notes: 'Expires in 2030',
        ),
        makeDoc(
          id: 'doc-deleted',
          title: 'Deleted Passport Copy',
          category: DocumentCategory.identityPassports,
          deletedAt: t0,
        ),
      ]);

      expect(index.documentCount, 2);

      final hits = index.search('passport');
      expect(hits, hasLength(2));
      expect(hits.first.document.id, 'doc-title');
      expect(hits.first.score, greaterThan(hits.last.score));
      expect(hits.first.matchedFields, contains('title'));
      expect(hits.last.matchedFields, contains('ocr'));
      expect(hits.last.snippet.toLowerCase(), contains('passport'));
    });

    test('supports prefix matching and category filtering', () {
      final index = VaultSearchIndex();
      index.rebuild([
        makeDoc(
          id: 'ins-1',
          title: 'Homeowners Policy',
          category: DocumentCategory.insuranceLegal,
          notes: 'Deductible 1500 dollars umbrella endorsement',
        ),
        makeDoc(
          id: 'med-1',
          title: 'Pediatric Immunization Card',
          category: DocumentCategory.medicalSchool,
          ocrText: 'Tetanus booster administered 2025',
        ),
      ]);

      final prefixHits = index.search('immun');
      expect(prefixHits, hasLength(1));
      expect(prefixHits.first.document.id, 'med-1');

      final wrongCat = index.search('immun', category: DocumentCategory.taxFinance);
      expect(wrongCat, isEmpty);
    });
  });

  group('LocalOcrExtractor', () {
    test('extracts plain text, uncompressed PDF literal strings, and RapidOCR delegate output', () async {
      const extractor = LocalOcrExtractor();
      final txt = await extractor.extractText(
        Uint8List.fromList(utf8.encode('Policy Number 88412')),
        mimeType: 'text/plain',
      );
      expect(txt, 'Policy Number 88412');

      final fakePdf = Uint8List.fromList(
        latin1.encode('%PDF-1.4\nBT (School Field Trip Consent) Tj ET\n%%EOF'),
      );
      final pdfText = await extractor.extractText(
        fakePdf,
        mimeType: 'application/pdf',
      );
      expect(pdfText, contains('School Field Trip Consent'));

      final withRapidOcr = LocalOcrExtractor(
        rapidOcrDelegate: (bytes, {required mimeType}) async =>
            'SCANNED RECEIPT TOTAL 42.50',
      );
      expect(withRapidOcr.supportsImageOcr, isTrue);
      final ocrOut = await withRapidOcr.extractText(
        Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]),
        mimeType: 'image/png',
      );
      expect(ocrOut, 'SCANNED RECEIPT TOTAL 42.50');
    });
  });
}
