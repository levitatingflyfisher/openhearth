/// Local on-device ML engines for Trellis study features:
///  * [NeuroFsrsEngine] (bundled `neuro_fsrs_v6_int8.onnx` + FSRS-6 fallback)
///  * [RecallGraderEngine] (optional `trellis_grader_int8.onnx` + keyword fallback)
///  * [PrereqDagEngine] (optional `trellis_prereq_dag_int8.onnx` + Tarjan/Hasse DAG)
library;

export 'neuro_fsrs_engine.dart';
export 'prereq_dag_engine.dart';
export 'recall_grader_engine.dart';
export 'study_onnx_types.dart';
