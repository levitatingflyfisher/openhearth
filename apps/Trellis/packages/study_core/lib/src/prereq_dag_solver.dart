// Deterministic Prerequisite DAG Reconstructor (Stages 1 to 3) matching
// `TrellisPrereq-DAG` (`trellis_prereq_dag_int8.onnx`, Apache-2.0):
//   Stage 1: Antisymmetric edge scoring & thresholding
//   Stage 2: Tarjan SCC + minimum-weight Feedback Arc Set cycle breaker
//   Stage 3: Hasse Transitive Reduction + Kahn topological sort + in-degree cap
//
// Guarantees 100% acyclic course DAGs whether edge probabilities come from
// the on-device MiniLM ONNX cross-encoder or the pure-Dart lexical fallback.

import 'dart:math' as math;

import 'package:study_core/src/models.dart';

/// Calibrated 3-class probabilities from a directional `(A, B)` pair check.
class PrereqPairProbs {
  const PrereqPairProbs({
    required this.none,
    required this.aBeforeB,
    required this.bBeforeA,
  });

  /// Probability of no direct prerequisite edge.
  final double none;

  /// Probability that A is a prerequisite of B (`A -> B`).
  final double aBeforeB;

  /// Probability that B is a prerequisite of A (`B -> A`).
  final double bBeforeA;
}

/// One directed prerequisite edge `from -> to` with confidence weight.
class PrereqEdge {
  const PrereqEdge({
    required this.from,
    required this.to,
    required this.confidence,
  });

  final int from;
  final int to;
  final double confidence;

  @override
  bool operator ==(Object other) =>
      other is PrereqEdge &&
      other.from == from &&
      other.to == to &&
      (other.confidence - confidence).abs() < 1e-9;

  @override
  int get hashCode => Object.hash(from, to, confidence.toStringAsFixed(6));

  @override
  String toString() => 'PrereqEdge($from -> $to, ${confidence.toStringAsFixed(4)})';
}

/// Complete output of the 3-stage prerequisite DAG reconstruction pipeline.
class PrereqDagResult {
  const PrereqDagResult({
    required this.rawEdges,
    required this.removedCycleEdges,
    required this.prunedTransitiveEdges,
    required this.hasseEdges,
    required this.topoOrder,
    required this.isAcyclic,
    required this.usedNeuralModel,
  });

  final List<PrereqEdge> rawEdges;
  final List<PrereqEdge> removedCycleEdges;
  final List<PrereqEdge> prunedTransitiveEdges;
  final List<PrereqEdge> hasseEdges;
  final List<int> topoOrder;
  final bool isAcyclic;
  final bool usedNeuralModel;
}

/// Computes strongly connected components via Tarjan's algorithm.
List<List<int>> tarjanScc(int nodeCount, Map<(int, int), double> edges) {
  final adj = List<List<int>>.generate(nodeCount, (_) => <int>[]);
  for (final key in edges.keys) {
    adj[key.$1].add(key.$2);
  }
  for (final list in adj) {
    list.sort();
  }

  var indexCounter = 0;
  final indices = <int, int>{};
  final lowlink = <int, int>{};
  final stack = <int>[];
  final onStack = <int>{};
  final sccs = <List<int>>[];

  void strongConnect(int v) {
    indices[v] = indexCounter;
    lowlink[v] = indexCounter;
    indexCounter++;
    stack.add(v);
    onStack.add(v);

    for (final w in adj[v]) {
      if (!indices.containsKey(w)) {
        strongConnect(w);
        lowlink[v] = math.min(lowlink[v]!, lowlink[w]!);
      } else if (onStack.contains(w)) {
        lowlink[v] = math.min(lowlink[v]!, indices[w]!);
      }
    }

    if (lowlink[v] == indices[v]) {
      final comp = <int>[];
      while (true) {
        final w = stack.removeLast();
        onStack.remove(w);
        comp.add(w);
        if (w == v) break;
      }
      sccs.add(comp);
    }
  }

  for (var v = 0; v < nodeCount; v++) {
    if (!indices.containsKey(v)) {
      strongConnect(v);
    }
  }
  return sccs;
}

/// Runs Stage 1 (antisymmetric averaging + thresholding), Stage 2 (Tarjan SCC
/// minimum-weight cycle breaking), and Stage 3 (Kahn topological sort + Hasse
/// transitive reduction + optional max in-degree cap).
PrereqDagResult reconstructPrereqDag({
  required int nodeCount,
  required Map<(int, int), PrereqPairProbs> pairProbs,
  double tauEdge = 0.50,
  double tauMargin = 0.15,
  int maxInDegree = 3,
  bool usedNeuralModel = false,
}) {
  final edgesRaw = <(int, int), double>{};

  for (var i = 0; i < nodeCount; i++) {
    for (var j = i + 1; j < nodeCount; j++) {
      final pij = pairProbs[(i, j)];
      final pji = pairProbs[(j, i)];
      if (pij == null && pji == null) continue;
      final scoreIJ = pij != null && pji != null
          ? 0.5 * (pij.aBeforeB + pji.bBeforeA)
          : (pij?.aBeforeB ?? pji!.bBeforeA);
      final scoreJI = pij != null && pji != null
          ? 0.5 * (pij.bBeforeA + pji.aBeforeB)
          : (pij?.bBeforeA ?? pji!.aBeforeB);

      if (scoreIJ >= tauEdge && (scoreIJ - scoreJI) >= tauMargin) {
        edgesRaw[(i, j)] = scoreIJ;
      } else if (scoreJI >= tauEdge && (scoreJI - scoreIJ) >= tauMargin) {
        edgesRaw[(j, i)] = scoreJI;
      }
    }
  }

  // Stage 2: break cycles by dropping the lowest-confidence edge in each SCC.
  final edgesAcyclic = Map<(int, int), double>.from(edgesRaw);
  final removedCycle = <PrereqEdge>[];
  while (true) {
    final sccs = tarjanScc(nodeCount, edgesAcyclic)
        .where((c) => c.length > 1)
        .toList();
    if (sccs.isEmpty) break;
    final sccNodes = sccs.first.toSet();
    PrereqEdge? weakest;
    for (final entry in edgesAcyclic.entries) {
      final (u, v) = entry.key;
      if (sccNodes.contains(u) && sccNodes.contains(v)) {
        final cand = PrereqEdge(from: u, to: v, confidence: entry.value);
        if (weakest == null ||
            cand.confidence < weakest.confidence ||
            (cand.confidence == weakest.confidence &&
                (cand.from < weakest.from ||
                    (cand.from == weakest.from && cand.to < weakest.to)))) {
          weakest = cand;
        }
      }
    }
    if (weakest == null) break;
    edgesAcyclic.remove((weakest.from, weakest.to));
    removedCycle.add(weakest);
  }

  // Kahn topological sort.
  final adj = List<Set<int>>.generate(nodeCount, (_) => <int>{});
  final indeg = List<int>.filled(nodeCount, 0);
  for (final key in edgesAcyclic.keys) {
    adj[key.$1].add(key.$2);
    indeg[key.$2]++;
  }

  final ready = <int>[
    for (var i = 0; i < nodeCount; i++)
      if (indeg[i] == 0) i,
  ]..sort();
  final topo = <int>[];
  final indegTmp = List<int>.from(indeg);
  while (ready.isNotEmpty) {
    final u = ready.removeAt(0);
    topo.add(u);
    final neighbors = adj[u].toList()..sort();
    for (final v in neighbors) {
      indegTmp[v]--;
      if (indegTmp[v] == 0) {
        ready.add(v);
      }
    }
    ready.sort();
  }
  final isAcyclic = topo.length == nodeCount;

  // Stage 3: Hasse transitive reduction.
  final reach = List<Set<int>>.generate(nodeCount, (_) => <int>{});
  for (final u in topo.reversed) {
    for (final v in adj[u]) {
      reach[u].add(v);
      reach[u].addAll(reach[v]);
    }
  }

  final sortedAcyclicKeys = edgesAcyclic.keys.toList()
    ..sort((a, b) {
      final cmp = a.$1.compareTo(b.$1);
      return cmp != 0 ? cmp : a.$2.compareTo(b.$2);
    });

  final hasseMap = <(int, int), double>{};
  final prunedTransitive = <PrereqEdge>[];
  for (final key in sortedAcyclicKeys) {
    final (u, v) = key;
    final w = edgesAcyclic[key]!;
    final isTransitive = adj[u].any((k) => k != v && reach[k].contains(v));
    if (isTransitive) {
      prunedTransitive.add(PrereqEdge(from: u, to: v, confidence: w));
    } else {
      hasseMap[key] = w;
    }
  }

  if (maxInDegree > 0) {
    final byTarget = <int, List<PrereqEdge>>{};
    for (final entry in hasseMap.entries) {
      byTarget
          .putIfAbsent(entry.key.$2, () => <PrereqEdge>[])
          .add(PrereqEdge(
            from: entry.key.$1,
            to: entry.key.$2,
            confidence: entry.value,
          ));
    }
    for (final parents in byTarget.values) {
      if (parents.length > maxInDegree) {
        parents.sort((a, b) => b.confidence.compareTo(a.confidence));
        for (final drop in parents.skip(maxInDegree)) {
          hasseMap.remove((drop.from, drop.to));
        }
      }
    }
  }

  List<PrereqEdge> mapToSortedEdges(Map<(int, int), double> m) {
    final keys = m.keys.toList()
      ..sort((a, b) {
        final cmp = a.$1.compareTo(b.$1);
        return cmp != 0 ? cmp : a.$2.compareTo(b.$2);
      });
    return [
      for (final k in keys) PrereqEdge(from: k.$1, to: k.$2, confidence: m[k]!),
    ];
  }

  return PrereqDagResult(
    rawEdges: mapToSortedEdges(edgesRaw),
    removedCycleEdges: List<PrereqEdge>.unmodifiable(removedCycle),
    prunedTransitiveEdges: List<PrereqEdge>.unmodifiable(prunedTransitive),
    hasseEdges: List<PrereqEdge>.unmodifiable(mapToSortedEdges(hasseMap)),
    topoOrder: List<int>.unmodifiable(topo),
    isAcyclic: isAcyclic,
    usedNeuralModel: usedNeuralModel,
  );
}

/// Deterministic zero-model heuristic pair scorer over [KnowledgeNode] titles
/// and body text. Used as fallback when `trellis_prereq_dag_int8.onnx` is not
/// installed on device: if concept B's summary/intake explicitly mentions A's
/// title (and not vice versa), assigns a directional prerequisite signal.
Map<(int, int), PrereqPairProbs> scorePrereqPairsHeuristic(
  List<KnowledgeNode> nodes,
) {
  final result = <(int, int), PrereqPairProbs>{};
  final titles = [
    for (final n in nodes) n.title.toLowerCase().trim(),
  ];
  final bodies = [
    for (final n in nodes) '${n.summary} ${n.intake}'.toLowerCase(),
  ];

  bool mentions(int bodyIdx, int titleIdx) {
    final t = titles[titleIdx];
    if (t.length < 3) return false;
    return bodies[bodyIdx].contains(t);
  }

  for (var i = 0; i < nodes.length; i++) {
    for (var j = 0; j < nodes.length; j++) {
      if (i == j) continue;
      final declaredIJ = nodes[j].prereqs.contains(nodes[i].id);
      final declaredJI = nodes[i].prereqs.contains(nodes[j].id);
      if (declaredIJ && !declaredJI) {
        result[(i, j)] = const PrereqPairProbs(
          none: 0.05,
          aBeforeB: 0.90,
          bBeforeA: 0.05,
        );
        continue;
      }
      if (declaredJI && !declaredIJ) {
        result[(i, j)] = const PrereqPairProbs(
          none: 0.05,
          aBeforeB: 0.05,
          bBeforeA: 0.90,
        );
        continue;
      }
      final bMentionsA = mentions(j, i);
      final aMentionsB = mentions(i, j);
      if (bMentionsA && !aMentionsB) {
        result[(i, j)] = const PrereqPairProbs(
          none: 0.25,
          aBeforeB: 0.65,
          bBeforeA: 0.10,
        );
      } else if (aMentionsB && !bMentionsA) {
        result[(i, j)] = const PrereqPairProbs(
          none: 0.25,
          aBeforeB: 0.10,
          bBeforeA: 0.65,
        );
      } else {
        result[(i, j)] = const PrereqPairProbs(
          none: 0.80,
          aBeforeB: 0.10,
          bBeforeA: 0.10,
        );
      }
    }
  }
  return result;
}
