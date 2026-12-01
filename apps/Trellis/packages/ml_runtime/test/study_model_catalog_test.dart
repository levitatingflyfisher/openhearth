import 'package:ml_runtime/ml_runtime.dart';
import 'package:test/test.dart';

void main() {
  group('StudyModelCatalog pinned INT8 ONNX manifest', () {
    test('pins all three verified canonical study models with exact hashes and sizes', () {
      expect(StudyModelCatalog.all.length, 3);

      final fsrs = StudyModelCatalog.neuroFsrsV6;
      expect(fsrs.id, 'neuro-fsrs-v6-int8');
      expect(fsrs.isBundledAsset, isTrue);
      expect(fsrs.modelFile.bundledAssetPath, 'assets/models/neuro_fsrs_v6_int8.onnx');
      expect(fsrs.modelFile.bytes, 140601);
      expect(
        fsrs.modelFile.sha256,
        '9a134642d0611149f9b726f7a6ad27a9ef416b42f47db02f4198d8cd308db5cb',
      );
      expect(fsrs.licenses, ['MIT']);
      expect(fsrs.inputNames, ['input_x', 'prev_h', 'prev_s', 'prev_d', 'user_u']);
      expect(fsrs.outputNames, ['next_s', 'next_d', 'next_alpha', 'next_h']);

      final grader = StudyModelCatalog.trellisGraderTinyV1;
      expect(grader.id, 'trellis-grader-tiny-v1-int8');
      expect(grader.isBundledAsset, isFalse);
      expect(grader.modelFile.bytes, 24418934);
      expect(
        grader.modelFile.sha256,
        '44da0fc15dfedee9463ac7bbef0a1ca9f774f5227e848553a67ec68d2e360964',
      );
      expect(grader.tokenizerFile?.bytes, 3583228);
      expect(
        grader.tokenizerFile?.sha256,
        '6c8aaa9a542084f2457eab775d4eeb51f92a70c0fd9de28d5edb0ddec3c08d30',
      );

      final prereq = StudyModelCatalog.trellisPrereqDag;
      expect(prereq.id, 'trellis-prereq-dag-int8');
      expect(prereq.isBundledAsset, isFalse);
      expect(prereq.modelFile.bytes, 23718236);
      expect(
        prereq.modelFile.sha256,
        '4721b7486220368ebd51e19431955c88ba86fd945a0685433ef1ad9f99337419',
      );
      expect(prereq.tokenizerFile?.bytes, 711396);
      expect(
        prereq.tokenizerFile?.sha256,
        'd241a60d5e8f04cc1b2b3e9ef7a4921b27bf526d9f6050ab90f9267a1f9e5c66',
      );
    });

    test('every pinned file converts cleanly to a pinned ModelFile', () {
      for (final spec in StudyModelCatalog.all) {
        expect(StudyModelCatalog.byId(spec.id)?.id, spec.id);
        expect(StudyModelCatalog.forKind(spec.kind).id, spec.id);
        for (final f in spec.allFiles) {
          final mf = f.toModelFile();
          expect(mf.isPinned, isTrue);
          expect(mf.bytes, f.bytes);
          expect(mf.sha256, f.sha256);
        }
      }
    });
  });
}
