import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart'
    show ByteData, CachingAssetBundle, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:ml_runtime/ml_runtime.dart';
import 'package:study_core/study_core.dart';
import 'package:trellis/features/study/ml/study_ml.dart';

class _FakeBundle extends CachingAssetBundle {
  _FakeBundle(this._data);
  final Map<String, Uint8List> _data;

  @override
  Future<ByteData> load(String key) async {
    final bytes = _data[key];
    if (bytes == null) throw StateError('missing asset $key');
    return ByteData.sublistView(bytes);
  }
}

class _GoldenFsrsSession implements StudyOnnxSession {
  final List<Map<String, StudyTensor>> recordedFeeds = [];
  bool closed = false;

  @override
  Future<Map<String, StudyTensor>> run(Map<String, StudyTensor> feeds) async {
    recordedFeeds.add(feeds);
    final x = feeds['input_x']!.float32Data!;
    final prevS = feeds['prev_s']!.float32Data!.first;

    // Exact golden outputs verified against neuro_fsrs_v6_int8.onnx in CPU ORT.
    if (prevS <= 0.0) {
      return {
        'next_s': StudyTensor.float32(Float32List.fromList([1.982602]), [1, 1]),
        'next_d': StudyTensor.float32(Float32List.fromList([1.0]), [1, 1]),
        'next_alpha':
            StudyTensor.float32(Float32List.fromList([0.698209]), [1, 1]),
        'next_h': StudyTensor.float32(
          Float32List.fromList(List<double>.filled(96, 0.399698)),
          [1, 96],
        ),
      };
    }

    // Step 1 (4 days later): return exact grade-ordered golden outputs.
    final (s, d) = x[4] > 0.5
        ? (0.464819, 7.371039)
        : x[5] > 0.5
            ? (5.530861, 4.396864)
            : x[6] > 0.5
                ? (10.205731, 1.422690)
                : (18.493034, 1.0);
    return {
      'next_s': StudyTensor.float32(Float32List.fromList([s]), [1, 1]),
      'next_d': StudyTensor.float32(Float32List.fromList([d]), [1, 1]),
      'next_alpha':
          StudyTensor.float32(Float32List.fromList([0.422221]), [1, 1]),
      'next_h': StudyTensor.float32(
        Float32List.fromList(List<double>.filled(96, 0.25)),
        [1, 96],
      ),
    };
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

class _FakeGraderSession implements StudyOnnxSession {
  _FakeGraderSession({
    required this.gradeProbs,
    required this.contraProb,
    required this.coverage,
  });

  final List<double> gradeProbs;
  final double contraProb;
  final double coverage;
  Map<String, StudyTensor>? lastFeeds;

  @override
  Future<Map<String, StudyTensor>> run(Map<String, StudyTensor> feeds) async {
    lastFeeds = feeds;
    final seqLen = feeds['input_ids']!.int64Data!.length;
    final spanFlat = Float32List(seqLen * 3);
    for (var i = 0; i < seqLen; i++) {
      // Tag every rubric token as COVERED (class 0) by default.
      spanFlat[i * 3] = 0.90;
      spanFlat[i * 3 + 1] = 0.07;
      spanFlat[i * 3 + 2] = 0.03;
    }
    return {
      'grade_probs': StudyTensor.float32(
        Float32List.fromList(gradeProbs),
        [1, 3],
      ),
      'span_probs': StudyTensor.float32(spanFlat, [1, seqLen, 3]),
      'contra_prob':
          StudyTensor.float32(Float32List.fromList([contraProb]), [1]),
      'coverage': StudyTensor.float32(Float32List.fromList([coverage]), [1]),
    };
  }

  @override
  Future<void> close() async {}
}

class _FakePrereqSession implements StudyOnnxSession {
  int callCount = 0;

  @override
  Future<Map<String, StudyTensor>> run(Map<String, StudyTensor> feeds) async {
    callCount++;
    final ids = feeds['input_ids']!.int64Data!;
    final maskA = feeds['mask_a']!.float32Data!;
    final maskB = feeds['mask_b']!.float32Data!;

    int firstTokenFor(Float32List mask) {
      for (var i = 0; i < mask.length; i++) {
        if (mask[i] > 0.5) return ids[i];
      }
      return -1;
    }

    // Token ids encode chain rank: 10=Limits, 11=Derivatives, 12=Chain,
    // 13=Backprop, 14=Transformers.
    final tokA = firstTokenFor(maskA);
    final tokB = firstTokenFor(maskB);
    final List<double> probs;
    if (tokB == tokA + 1) {
      probs = [0.05, 0.90, 0.05];
    } else if (tokA == tokB + 1) {
      probs = [0.05, 0.05, 0.90];
    } else if (tokB > tokA + 1) {
      // Transitive shortcut that Hasse reduction must prune.
      probs = [0.25, 0.70, 0.05];
    } else if (tokA > tokB + 1) {
      probs = [0.25, 0.05, 0.70];
    } else {
      probs = [0.92, 0.04, 0.04];
    }
    return {
      'probs': StudyTensor.float32(Float32List.fromList(probs), [1, 3]),
    };
  }

  @override
  Future<void> close() async {}
}

String _miniTokenizerJson({required bool wordPiece}) => jsonEncode({
      'model': {
        'type': wordPiece ? 'WordPiece' : 'BPE',
        'vocab': {
          '[PAD]': 0,
          '[UNK]': 1,
          '[CLS]': 2,
          '[SEP]': 3,
          'limits': 10,
          'derivatives': 11,
          'chain': 12,
          'backpropagation': 13,
          'transformers': 14,
          'taylor': 20,
          'jacobian': 21,
          'linear': 22,
          'kalman': 23,
          'filter': 24,
        },
      },
      'normalizer': {'lowercase': true},
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Bundled NeuroFSRS-v6+ INT8 ONNX verification and inference', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('trellis-study-ml-');
    });

    tearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    test('bundled asset loads, matches exact 140,601 bytes and pinned SHA-256',
        () async {
      final locator = StudyModelLocator(cacheDir: tmpDir, bundle: rootBundle);
      final verified =
          await locator.resolveVerified(StudyModelCatalog.neuroFsrsV6);

      expect(verified, isNotNull);
      expect(verified!.spec.id, 'neuro-fsrs-v6-int8');
      expect(
        verified.modelSha256,
        '9a134642d0611149f9b726f7a6ad27a9ef416b42f47db02f4198d8cd308db5cb',
      );
      final file = File(verified.modelPath);
      expect(file.existsSync(), isTrue);
      expect(file.lengthSync(), 140601);
    });

    test('tampered bundled bytes fail closed with StudyModelVerificationException',
        () async {
      final badBytes = Uint8List(140601)..fillRange(0, 140601, 0x55);
      final bundle = _FakeBundle({
        'assets/models/neuro_fsrs_v6_int8.onnx': badBytes,
      });
      final locator = StudyModelLocator(cacheDir: tmpDir, bundle: bundle);
      await expectLater(
        locator.resolveVerified(StudyModelCatalog.neuroFsrsV6),
        throwsA(isA<StudyModelVerificationException>()),
      );
    });

    test('NeuroFsrsEngine runs golden ONNX step pipeline and enforces Laws 1-4',
        () async {
      final session = _GoldenFsrsSession();
      final engine = NeuroFsrsEngine(
        locator: StudyModelLocator(cacheDir: tmpDir, bundle: rootBundle),
        sessionFactory: (path) async {
          expect(File(path).lengthSync(), 140601);
          return session;
        },
      );

      final initial = NeuroFsrsCardState.initial('kalman-1', 20000);
      final step0 = await engine.schedule(
        state: initial,
        grade: Grade.good,
        todayEpochDay: 20000,
        rung: 2,
        itemType: ItemType.qa,
      );

      expect(engine.hasLiveOnnxSession, isTrue);
      expect(step0.usedNeuralModel, isTrue);
      expect(step0.nextState.stability, closeTo(1.982602, 1e-5));
      expect(step0.nextState.difficulty, closeTo(1.0, 1e-5));
      expect(step0.nextState.alpha, closeTo(0.698209, 1e-5));
      expect(step0.nextState.reps, 1);

      final step1ByGrade = <NeuroFsrsStepResult>[];
      for (final g in Grade.values) {
        step1ByGrade.add(await engine.schedule(
          state: step0.nextState,
          grade: g,
          todayEpochDay: 20004,
          durationSeconds: 5.0,
          prereqAvgRetrievability: 0.9,
        ));
      }

      // Exact golden outputs and strict grade ordering:
      expect(step1ByGrade[0].nextState.stability, closeTo(0.464819, 1e-5));
      expect(step1ByGrade[1].nextState.stability, closeTo(5.530861, 1e-5));
      expect(step1ByGrade[2].nextState.stability, closeTo(10.205731, 1e-5));
      expect(step1ByGrade[3].nextState.stability, closeTo(18.493034, 1e-5));
      expect(
        step1ByGrade[0].nextState.stability,
        lessThanOrEqualTo(step0.nextState.stability),
      );
      expect(step1ByGrade[1].intervalDays, greaterThanOrEqualTo(step0.intervalDays + 1));

      await engine.dispose();
      expect(session.closed, isTrue);
    });

    test('NeuroFsrsEngine degrades deterministically to FSRS-6 fallback when headless',
        () async {
      final engine = NeuroFsrsEngine(
        locator: StudyModelLocator(cacheDir: tmpDir, bundle: rootBundle),
      );
      await engine.initialize();
      expect(engine.verifiedPaths, isNotNull);
      expect(engine.hasLiveOnnxSession, isFalse);

      final s0 = NeuroFsrsCardState.initial('card-1', 20000);
      final r1 = await engine.schedule(
        state: s0,
        grade: Grade.good,
        todayEpochDay: 20000,
      );
      expect(r1.usedNeuralModel, isFalse);
      expect(r1.nextState.reps, 1);
      expect(r1.intervalDays, greaterThanOrEqualTo(1));
      await engine.dispose();
    });
  });

  group('Optional TrellisGrader-Tiny and TrellisPrereq-DAG engines', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('trellis-opt-ml-');
    });

    tearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    test('RecallGraderEngine falls back to keyword coverage when optional files are absent',
        () async {
      final engine = RecallGraderEngine(
        locator: StudyModelLocator(modelsBaseDir: tmpDir),
      );
      final out = await engine.gradeRecall(
        prompt: 'Why does the EKF diverge?',
        rubric: 'Linearizes via first-order Taylor Jacobian around estimate.',
        recall: 'It uses a Taylor Jacobian linear approximation.',
        acceptableAnchors: const ['taylor', 'jacobian', 'linear'],
      );
      expect(engine.hasLiveOnnxSession, isFalse);
      expect(out.usedNeuralModel, isFalse);
      expect(out.coverage, 1.0);
      expect(out.suggestedGrade, Grade.easy);
      await engine.dispose();
    });

    test('RecallGraderEngine fails closed when on-device grader bytes fail SHA-256',
        () async {
      final modelDir = Directory(
        '${tmpDir.path}/${StudyModelCatalog.trellisGraderTinyV1.id}',
      )..createSync(recursive: true);
      File('${modelDir.path}/trellis_grader_int8.onnx')
          .writeAsBytesSync(const [1, 2, 3, 4]);
      final engine = RecallGraderEngine(
        locator: StudyModelLocator(modelsBaseDir: tmpDir),
      );
      await expectLater(
        engine.initialize(),
        throwsA(isA<StudyModelVerificationException>()),
      );
    });

    test('packGraderTriplet and neural session emit calibrated spans and abstention',
        () async {
      final tok = StudyHfTokenizer.fromJsonString(
        _miniTokenizerJson(wordPiece: false),
      );
      final packed = packGraderTriplet(
        tokenizer: tok,
        prompt: 'Kalman filter',
        rubric: 'Taylor Jacobian linear',
        recall: 'Taylor Jacobian',
      );
      expect(packed.inputIds.first, tok.clsId);
      expect(packed.inputIds.last, tok.sepId);
      expect(packed.rubricMask.where((v) => v > 0.5).length, 3);
      expect(packed.recallMask.where((v) => v > 0.5).length, 2);

      // Verify fake session output mapping directly via StudyOnnxSession contract.
      final session = _FakeGraderSession(
        gradeProbs: const [0.02, 0.04, 0.94],
        contraProb: 0.01,
        coverage: 0.96,
      );
      final raw = await session.run({
        'input_ids':
            StudyTensor.int64(packed.inputIds, [1, packed.inputIds.length]),
        'attention_mask': StudyTensor.int64(
            packed.attentionMask, [1, packed.attentionMask.length]),
        'rubric_mask': StudyTensor.float32(
            packed.rubricMask, [1, packed.rubricMask.length]),
        'recall_mask': StudyTensor.float32(
            packed.recallMask, [1, packed.recallMask.length]),
      });
      final mapped = mapGraderProbsToSuggestion(
        gradeProbs: raw['grade_probs']!.asDoubleList(),
        contraProb: raw['contra_prob']!.asDoubleList().first,
        coverage: raw['coverage']!.asDoubleList().first,
      );
      expect(mapped.suggestedGrade, Grade.easy);
      expect(mapped.abstained, isFalse);
    });

    test('PrereqDagEngine falls back cleanly and reconstructs acyclic DAG',
        () async {
      final engine = PrereqDagEngine(
        locator: StudyModelLocator(modelsBaseDir: tmpDir),
      );
      const nodes = [
        KnowledgeNode(
          id: 'b',
          title: 'Derivatives',
          summary: 'Built on Limits of quotients.',
          intake: 'Rates of change.',
          items: [],
        ),
        KnowledgeNode(
          id: 'a',
          title: 'Limits',
          summary: 'Behavior near a point.',
          intake: 'Foundation.',
          items: [],
        ),
      ];
      final dag = await engine.inferDag(nodes);
      expect(dag.usedNeuralModel, isFalse);
      expect(dag.isAcyclic, isTrue);
      expect(dag.topoOrder, [1, 0]);
      await engine.dispose();
    });

    test('packPrereqPair and neural session reconstruct 5-concept chain with Hasse pruning',
        () async {
      final tok = StudyHfTokenizer.fromJsonString(
        _miniTokenizerJson(wordPiece: true),
      );
      final session = _FakePrereqSession();
      final concepts = const [
        'Backpropagation',
        'Limits',
        'Transformers',
        'Derivatives',
        'Chain',
      ];
      final pairProbs = <(int, int), PrereqPairProbs>{};
      for (var i = 0; i < concepts.length; i++) {
        for (var j = 0; j < concepts.length; j++) {
          if (i == j) continue;
          final packed = packPrereqPair(
            tokenizer: tok,
            conceptA: concepts[i],
            conceptB: concepts[j],
          );
          final out = await session.run({
            'input_ids':
                StudyTensor.int64(packed.inputIds, [1, packed.inputIds.length]),
            'attention_mask': StudyTensor.int64(
                packed.attentionMask, [1, packed.attentionMask.length]),
            'mask_a':
                StudyTensor.float32(packed.maskA, [1, packed.maskA.length]),
            'mask_b':
                StudyTensor.float32(packed.maskB, [1, packed.maskB.length]),
          });
          final p = out['probs']!.asDoubleList();
          pairProbs[(i, j)] = PrereqPairProbs(
            none: p[0],
            aBeforeB: p[1],
            bBeforeA: p[2],
          );
        }
      }
      expect(session.callCount, 20);
      final dag = reconstructPrereqDag(
        nodeCount: 5,
        pairProbs: pairProbs,
        usedNeuralModel: true,
      );
      expect(dag.isAcyclic, isTrue);
      expect(dag.topoOrder, [1, 3, 4, 0, 2]);
      expect(
        dag.hasseEdges.map((e) => (e.from, e.to)).toSet(),
        {(1, 3), (3, 4), (4, 0), (0, 2)},
      );
      expect(dag.prunedTransitiveEdges, isNotEmpty);
    });
  });
}
