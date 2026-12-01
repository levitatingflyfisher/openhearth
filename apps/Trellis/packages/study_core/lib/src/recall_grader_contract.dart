// TrellisGrader-Tiny v1 output contract, Honest Abstention rule, and
// deterministic keyword-coverage fallback.
//
// Suggestion-only per Trellis ADR-0003: outputs advisory grade suggestions and
// rubric span highlights; never mutates spaced-repetition scheduling without an
// explicit learner tap.

import 'dart:math' as math;

import 'package:study_core/src/grading.dart';
import 'package:study_core/src/models.dart';

/// Token/clause-level rubric span label emitted by `trellis_grader_int8.onnx`.
enum RecallSpanTag { covered, missing, contradicted }

/// One highlighted span inside the reference rubric.
class RecallRubricSpan {
  const RecallRubricSpan({
    required this.text,
    required this.start,
    required this.end,
    required this.tag,
    required this.confidence,
  });

  final String text;
  final int start;
  final int end;
  final RecallSpanTag tag;
  final double confidence;
}

/// Complete advisory output of the on-device recall grader (neural or fallback).
class RecallGraderOutput {
  const RecallGraderOutput({
    required this.gradeProbs,
    required this.contraProb,
    required this.coverage,
    required this.spans,
    required this.suggestedGrade,
    required this.abstained,
    required this.advisoryMessage,
    required this.maxProb,
    required this.normalizedEntropy,
    required this.usedNeuralModel,
  });

  /// Calibrated `[p_forgot, p_fuzzy, p_got_it]` probabilities.
  final List<double> gradeProbs;

  /// Explicit contradiction probability in `[0, 1]`.
  final double contraProb;

  /// Estimated rubric coverage fraction in `[0, 1]`.
  final double coverage;

  /// Zero-hallucination spans anchored directly into the rubric string.
  final List<RecallRubricSpan> spans;

  /// Suggested self-rating grade, or `null` when abstaining honestly.
  final Grade? suggestedGrade;

  final bool abstained;
  final String advisoryMessage;
  final double maxProb;
  final double normalizedEntropy;
  final bool usedNeuralModel;
}

/// Maps calibrated 3-class `[Forgot, Fuzzy, Got It]` probabilities from
/// `trellis_grader_int8.onnx` onto a suggestion-only [RecallGraderOutput],
/// matching `map_grader_output_to_trellis_suggestion` in training.
RecallGraderOutput mapGraderProbsToSuggestion({
  required List<double> gradeProbs,
  required double contraProb,
  required double coverage,
  List<RecallRubricSpan> spans = const [],
  bool expandedHints = false,
  bool usedNeuralModel = true,
}) {
  if (gradeProbs.length != 3) {
    throw ArgumentError('gradeProbs must have exactly 3 probabilities');
  }
  final probs = [
    for (final p in gradeProbs) p.clamp(0.0, 1.0),
  ];
  final sum = probs[0] + probs[1] + probs[2];
  final norm = sum > 0
      ? [probs[0] / sum, probs[1] / sum, probs[2] / sum]
      : [1.0 / 3.0, 1.0 / 3.0, 1.0 / 3.0];

  final maxP = math.max(norm[0], math.max(norm[1], norm[2]));
  var entropy = 0.0;
  for (final p in norm) {
    final safeP = p < 1e-12 ? 1e-12 : p;
    entropy -= p * math.log(safeP);
  }
  final normEntropy = entropy / math.log(3.0);

  if (maxP < 0.55 || normEntropy > 0.85) {
    return RecallGraderOutput(
      gradeProbs: List<double>.unmodifiable(norm),
      contraProb: contraProb.clamp(0.0, 1.0),
      coverage: coverage.clamp(0.0, 1.0),
      spans: List<RecallRubricSpan>.unmodifiable(spans),
      suggestedGrade: null,
      abstained: true,
      advisoryMessage: 'Uncertain read, rate it yourself',
      maxProb: maxP,
      normalizedEntropy: normEntropy,
      usedNeuralModel: usedNeuralModel,
    );
  }

  final missingCount =
      spans.where((s) => s.tag == RecallSpanTag.missing).length;
  var cls = 0;
  if (norm[1] > norm[cls]) cls = 1;
  if (norm[2] > norm[cls]) cls = 2;

  final Grade grade;
  final String message;
  if (cls == 0) {
    grade = Grade.again;
    message = contraProb >= 0.5
        ? 'Possible contradiction with the rubric; check your answer.'
        : 'Key ideas were missing; rate honestly.';
  } else if (cls == 1) {
    grade = Grade.hard;
    message = 'Partial recall; review the highlighted rubric points.';
  } else {
    if (norm[2] >= 0.92 &&
        missingCount == 0 &&
        contraProb < 0.05 &&
        !expandedHints) {
      grade = Grade.easy;
      message = 'Strong, complete recall.';
    } else {
      grade = Grade.good;
      message = 'Solid recall covering the main points.';
    }
  }

  return RecallGraderOutput(
    gradeProbs: List<double>.unmodifiable(norm),
    contraProb: contraProb.clamp(0.0, 1.0),
    coverage: coverage.clamp(0.0, 1.0),
    spans: List<RecallRubricSpan>.unmodifiable(spans),
    suggestedGrade: grade,
    abstained: false,
    advisoryMessage: message,
    maxProb: maxP,
    normalizedEntropy: normEntropy,
    usedNeuralModel: usedNeuralModel,
  );
}

/// Deterministic keyword-coverage fallback when `trellis_grader_int8.onnx` is
/// absent (for example before download, on web, or in headless tests).
RecallGraderOutput fallbackHeuristicRecallGrade({
  required List<String> acceptableAnchors,
  required String rubric,
  required String recall,
}) {
  final suggested = suggestFreeRecallGrade(acceptableAnchors, recall);
  final cov = acceptableAnchors.isEmpty
      ? (recall.trim().isEmpty ? 0.0 : 0.75)
      : keywordCoverage(acceptableAnchors, recall);

  final normalizedRecall = normalizeAnswer(recall);
  final spans = <RecallRubricSpan>[];
  final lowerRubric = rubric.toLowerCase();
  for (final anchor in acceptableAnchors) {
    final normAnchor = normalizeAnswer(anchor);
    if (normAnchor.isEmpty) continue;
    final idx = lowerRubric.indexOf(normAnchor);
    final hit = normalizedRecall.contains(normAnchor);
    spans.add(RecallRubricSpan(
      text: anchor,
      start: idx >= 0 ? idx : 0,
      end: idx >= 0 ? idx + normAnchor.length : anchor.length,
      tag: hit ? RecallSpanTag.covered : RecallSpanTag.missing,
      confidence: 1.0,
    ));
  }

  final List<double> probs = switch (suggested) {
    Grade.again => const [0.85, 0.10, 0.05],
    Grade.hard => const [0.15, 0.70, 0.15],
    Grade.good => const [0.05, 0.15, 0.80],
    Grade.easy => const [0.02, 0.03, 0.95],
  };

  return RecallGraderOutput(
    gradeProbs: probs,
    contraProb: 0.0,
    coverage: cov,
    spans: List<RecallRubricSpan>.unmodifiable(spans),
    suggestedGrade: suggested,
    abstained: false,
    advisoryMessage: 'Keyword check (on-device grader not installed).',
    maxProb: probs.reduce(math.max),
    normalizedEntropy: 0.35,
    usedNeuralModel: false,
  );
}
