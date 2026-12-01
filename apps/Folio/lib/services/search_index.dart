import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../models/vault_document.dart';

/// A single ranked search result returned by [VaultSearchIndex].
@immutable
class SearchHit {
  const SearchHit({
    required this.document,
    required this.score,
    required this.snippet,
    required this.matchedFields,
  });

  final VaultDocument document;
  final double score;
  final String snippet;
  final Set<String> matchedFields;
}

/// Fast local inverted BM25 search index over titles, tags, notes, and OCR text.
///
/// Runs completely in memory with zero external database dependencies and
/// supports prefix matching for instant type-as-you-go household search.
class VaultSearchIndex {
  static const double _k1 = 1.2;
  static const double _b = 0.75;

  static const double _titleWeight = 3.2;
  static const double _tagsWeight = 2.5;
  static const double _notesWeight = 1.6;
  static const double _ocrWeight = 1.0;

  final Map<String, VaultDocument> _docs = <String, VaultDocument>{};
  final Map<String, _IndexedDoc> _indexed = <String, _IndexedDoc>{};
  final Map<String, Set<String>> _inverted = <String, Set<String>>{};
  double _avgDocLength = 1.0;

  int get documentCount => _docs.length;

  /// Rebuilds the index from active (non-deleted) [documents].
  void rebuild(Iterable<VaultDocument> documents) {
    _docs.clear();
    _indexed.clear();
    _inverted.clear();

    var totalLen = 0;
    for (final doc in documents) {
      if (doc.isDeleted) continue;
      _docs[doc.id] = doc;
      final entry = _indexDocument(doc);
      _indexed[doc.id] = entry;
      totalLen += entry.totalLength;
      for (final term in entry.allTerms) {
        (_inverted[term] ??= <String>{}).add(doc.id);
      }
    }
    _avgDocLength = _docs.isEmpty ? 1.0 : math.max(1.0, totalLen / _docs.length);
  }

  /// Searches indexed documents using BM25 + field boosts + prefix matching.
  List<SearchHit> search(
    String query, {
    DocumentCategory? category,
    int limit = 50,
  }) {
    final queryTerms = tokenize(query);
    if (queryTerms.isEmpty) {
      final filtered = _docs.values
          .where((d) => category == null || d.category == category)
          .toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      return [
        for (final doc in filtered.take(limit))
          SearchHit(
            document: doc,
            score: 0.0,
            snippet: _defaultSnippet(doc),
            matchedFields: const {},
          ),
      ];
    }

    final n = _docs.length;
    if (n == 0) return const [];

    final candidateIds = <String>{};
    final matchedTermsByQuery = <String, List<String>>{};

    for (final qTerm in queryTerms) {
      final matchingVocab = <String>[];
      for (final vocabTerm in _inverted.keys) {
        if (vocabTerm == qTerm || vocabTerm.startsWith(qTerm)) {
          matchingVocab.add(vocabTerm);
          candidateIds.addAll(_inverted[vocabTerm]!);
        }
      }
      matchedTermsByQuery[qTerm] = matchingVocab;
    }

    final hits = <SearchHit>[];
    for (final docId in candidateIds) {
      final doc = _docs[docId]!;
      if (category != null && doc.category != category) continue;
      final entry = _indexed[docId]!;

      var score = 0.0;
      final matchedFields = <String>{};

      for (final qTerm in queryTerms) {
        final vocabMatches = matchedTermsByQuery[qTerm] ?? const <String>[];
        if (vocabMatches.isEmpty) continue;

        var bestTermScore = 0.0;
        for (final vocabTerm in vocabMatches) {
          final df = _inverted[vocabTerm]?.length ?? 0;
          if (df == 0) continue;

          final tfWeighted = entry.weightedTermFrequency(vocabTerm);
          if (tfWeighted <= 0) continue;

          final exactBonus = vocabTerm == qTerm ? 1.0 : 0.72;
          final idf = math.log(1.0 + ((n - df + 0.5) / (df + 0.5)));
          final normLen = entry.totalLength / _avgDocLength;
          final bm25 = idf *
              ((tfWeighted * (_k1 + 1.0)) /
                  (tfWeighted + _k1 * (1.0 - _b + _b * normLen)));
          final candidateScore = bm25 * exactBonus;
          if (candidateScore > bestTermScore) {
            bestTermScore = candidateScore;
          }

          if (entry.titleFreq.containsKey(vocabTerm)) matchedFields.add('title');
          if (entry.tagsFreq.containsKey(vocabTerm)) matchedFields.add('tags');
          if (entry.notesFreq.containsKey(vocabTerm)) matchedFields.add('notes');
          if (entry.ocrFreq.containsKey(vocabTerm)) matchedFields.add('ocr');
        }
        score += bestTermScore;
      }

      if (score > 0) {
        hits.add(
          SearchHit(
            document: doc,
            score: score,
            snippet: _buildSnippet(doc, queryTerms),
            matchedFields: matchedFields,
          ),
        );
      }
    }

    hits.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      if (cmp != 0) return cmp;
      return b.document.updatedAt.compareTo(a.document.updatedAt);
    });
    return hits.take(limit).toList();
  }

  /// Splits text into lowercase alphanumeric search tokens.
  static List<String> tokenize(String input) {
    final cleaned = input.toLowerCase();
    final matches = RegExp(r'[a-z0-9]+').allMatches(cleaned);
    return [for (final m in matches) m.group(0)!];
  }

  static _IndexedDoc _indexDocument(VaultDocument doc) {
    final titleTokens = tokenize('${doc.title} ${doc.category.label}');
    final tagsTokens = tokenize(doc.tags.join(' '));
    final notesTokens = tokenize(doc.notes);
    final ocrTokens = tokenize(doc.ocrText);

    final titleFreq = _count(titleTokens);
    final tagsFreq = _count(tagsTokens);
    final notesFreq = _count(notesTokens);
    final ocrFreq = _count(ocrTokens);

    final allTerms = <String>{
      ...titleFreq.keys,
      ...tagsFreq.keys,
      ...notesFreq.keys,
      ...ocrFreq.keys,
    };

    final totalLength = math.max(
      1,
      titleTokens.length +
          tagsTokens.length +
          notesTokens.length +
          ocrTokens.length,
    );

    return _IndexedDoc(
      titleFreq: titleFreq,
      tagsFreq: tagsFreq,
      notesFreq: notesFreq,
      ocrFreq: ocrFreq,
      allTerms: allTerms,
      totalLength: totalLength,
    );
  }

  static Map<String, int> _count(List<String> tokens) {
    final counts = <String, int>{};
    for (final token in tokens) {
      counts[token] = (counts[token] ?? 0) + 1;
    }
    return counts;
  }

  static String _defaultSnippet(VaultDocument doc) {
    if (doc.notes.trim().isNotEmpty) {
      return _truncate(doc.notes.trim(), 120);
    }
    if (doc.ocrText.trim().isNotEmpty) {
      return _truncate(doc.ocrText.trim(), 120);
    }
    if (doc.tags.isNotEmpty) {
      return doc.tags.map((t) => '#$t').join('  ');
    }
    return doc.fileName;
  }

  static String _buildSnippet(VaultDocument doc, List<String> queryTerms) {
    final sources = <String>[
      doc.ocrText,
      doc.notes,
      doc.tags.join(', '),
      doc.title,
    ];
    for (final source in sources) {
      final trimmed = source.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (trimmed.isEmpty) continue;
      final lower = trimmed.toLowerCase();
      for (final term in queryTerms) {
        final idx = lower.indexOf(term);
        if (idx >= 0) {
          final start = math.max(0, idx - 36);
          final end = math.min(trimmed.length, idx + term.length + 72);
          final prefix = start > 0 ? '...' : '';
          final suffix = end < trimmed.length ? '...' : '';
          return '$prefix${trimmed.substring(start, end).trim()}$suffix';
        }
      }
    }
    return _defaultSnippet(doc);
  }

  static String _truncate(String value, int maxChars) {
    final normalized = value.replaceAll(RegExp(r'\s+'), ' ');
    if (normalized.length <= maxChars) return normalized;
    return '${normalized.substring(0, maxChars - 3).trimRight()}...';
  }
}

class _IndexedDoc {
  const _IndexedDoc({
    required this.titleFreq,
    required this.tagsFreq,
    required this.notesFreq,
    required this.ocrFreq,
    required this.allTerms,
    required this.totalLength,
  });

  final Map<String, int> titleFreq;
  final Map<String, int> tagsFreq;
  final Map<String, int> notesFreq;
  final Map<String, int> ocrFreq;
  final Set<String> allTerms;
  final int totalLength;

  double weightedTermFrequency(String term) {
    return (titleFreq[term] ?? 0) * VaultSearchIndex._titleWeight +
        (tagsFreq[term] ?? 0) * VaultSearchIndex._tagsWeight +
        (notesFreq[term] ?? 0) * VaultSearchIndex._notesWeight +
        (ocrFreq[term] ?? 0) * VaultSearchIndex._ocrWeight;
  }
}
