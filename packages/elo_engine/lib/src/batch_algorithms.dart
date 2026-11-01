import 'dart:collection';
import 'dart:typed_data';
import 'pairwise_matrix.dart';

// ──────────────────────────────────────────────────────────────────────────────
// Borda Count (derived from pairwise wins)
// ──────────────────────────────────────────────────────────────────────────────

/// Borda ranking: score = total wins. Higher wins -> ranked first.
List<String> bordaRanking(PairwiseMatrix matrix) {
  final n = matrix.n;
  final scores = Int32List(n);
  for (var i = 0; i < n; i++) {
    final row = matrix.wins[i];
    var sum = 0;
    for (var j = 0; j < n; j++) {
      sum += row[j];
    }
    scores[i] = sum;
  }
  final indexed = List.generate(n, (i) => i)
    ..sort((a, b) => scores[b].compareTo(scores[a]));
  return indexed.map((i) => matrix.ids[i]).toList();
}

// ──────────────────────────────────────────────────────────────────────────────
// Copeland's Method
// ──────────────────────────────────────────────────────────────────────────────

/// Copeland ranking: score = (head-to-head wins) - (head-to-head losses) over all pairs.
/// Finds the Condorcet winner when one exists; degrades gracefully through cycles.
List<String> copelandRanking(PairwiseMatrix matrix) {
  final n = matrix.n;
  final scores = Int32List(n);
  for (var i = 0; i < n; i++) {
    final winsI = matrix.wins[i];
    for (var j = i + 1; j < n; j++) {
      final wij = winsI[j];
      final wji = matrix.wins[j][i];
      if (wij > wji) {
        scores[i]++;
        scores[j]--;
      } else if (wji > wij) {
        scores[i]--;
        scores[j]++;
      }
    }
  }
  final indexed = List.generate(n, (i) => i)
    ..sort((a, b) => scores[b].compareTo(scores[a]));
  return indexed.map((i) => matrix.ids[i]).toList();
}

// ──────────────────────────────────────────────────────────────────────────────
// PageRank
// ──────────────────────────────────────────────────────────────────────────────

/// PageRank on the win graph: each win is a directed edge from loser to winner,
/// weighted by win count. Items beaten by highly-ranked items rank higher.
/// Damping factor 0.85 (standard for convergence in sparse graphs).
List<String> pageRankRanking(
  PairwiseMatrix matrix, {
  double dampingFactor = 0.85,
  int iterations = 100,
}) {
  final n = matrix.n;
  if (n == 0) return [];
  var ranks = Float64List(n)..fillRange(0, n, 1.0 / n);
  var newRanks = Float64List(n);

  // outWeights[j] = total losses of j = sum_i wins[i][j].
  // Store sparse non-zero win edges in flat arrays for cache-friendly SpMV.
  final outWeights = Float64List(n);
  final rowPtr = Int32List(n + 1);
  var nnz = 0;
  for (var i = 0; i < n; i++) {
    final row = matrix.wins[i];
    for (var j = 0; j < n; j++) {
      final w = row[j];
      if (w > 0) {
        outWeights[j] += w;
        nnz++;
      }
    }
    rowPtr[i + 1] = nnz;
  }
  final colIdx = Int32List(nnz);
  final edgeWeight = Float64List(nnz);
  var k = 0;
  for (var i = 0; i < n; i++) {
    final row = matrix.wins[i];
    for (var j = 0; j < n; j++) {
      final w = row[j];
      if (w > 0) {
        colIdx[k] = j;
        edgeWeight[k] = dampingFactor * w / outWeights[j];
        k++;
      }
    }
  }

  final danglingIdx = <int>[];
  for (var j = 0; j < n; j++) {
    if (outWeights[j] == 0.0) danglingIdx.add(j);
  }
  final baseTeleport = (1.0 - dampingFactor) / n;
  final danglingScale = dampingFactor / n;

  for (var iter = 0; iter < iterations; iter++) {
    var danglingSum = 0.0;
    for (var d = 0; d < danglingIdx.length; d++) {
      danglingSum += ranks[danglingIdx[d]];
    }
    final base = baseTeleport + danglingScale * danglingSum;

    for (var i = 0; i < n; i++) {
      var acc = base;
      final start = rowPtr[i];
      final end = rowPtr[i + 1];
      for (var p = start; p < end; p++) {
        acc += ranks[colIdx[p]] * edgeWeight[p];
      }
      newRanks[i] = acc;
    }

    final tmp = ranks;
    ranks = newRanks;
    newRanks = tmp;
  }

  final indexed = List.generate(n, (i) => i)
    ..sort((a, b) => ranks[b].compareTo(ranks[a]));
  return indexed.map((i) => matrix.ids[i]).toList();
}

// ──────────────────────────────────────────────────────────────────────────────
// Markov Chain Stationary Distribution
// ──────────────────────────────────────────────────────────────────────────────

/// Markov ranking: random walk on the win graph without teleportation.
/// Transition from j to i proportional to wins[i][j] (how many times i beat j).
/// Stationary distribution = ranking. Maximum-entropy ranking consistent
/// with pairwise data.
List<String> markovRanking(PairwiseMatrix matrix, {int iterations = 500}) {
  final n = matrix.n;
  if (n == 0) return [];
  var ranks = Float64List(n)..fillRange(0, n, 1.0 / n);
  var newRanks = Float64List(n);

  final outWeights = Float64List(n);
  final rowPtr = Int32List(n + 1);
  var nnz = 0;
  for (var i = 0; i < n; i++) {
    final row = matrix.wins[i];
    for (var j = 0; j < n; j++) {
      final w = row[j];
      if (w > 0) {
        outWeights[j] += w;
        nnz++;
      }
    }
    rowPtr[i + 1] = nnz;
  }
  final colIdx = Int32List(nnz);
  final edgeWeight = Float64List(nnz);
  var k = 0;
  for (var i = 0; i < n; i++) {
    final row = matrix.wins[i];
    for (var j = 0; j < n; j++) {
      final w = row[j];
      if (w > 0) {
        colIdx[k] = j;
        edgeWeight[k] = w / outWeights[j];
        k++;
      }
    }
  }

  final danglingIdx = <int>[];
  for (var j = 0; j < n; j++) {
    if (outWeights[j] == 0.0) danglingIdx.add(j);
  }
  final invN = 1.0 / n;

  for (var iter = 0; iter < iterations; iter++) {
    var danglingSum = 0.0;
    for (var d = 0; d < danglingIdx.length; d++) {
      danglingSum += ranks[danglingIdx[d]];
    }
    final base = danglingSum * invN;

    var sum = 0.0;
    for (var i = 0; i < n; i++) {
      var acc = base;
      final start = rowPtr[i];
      final end = rowPtr[i + 1];
      for (var p = start; p < end; p++) {
        acc += ranks[colIdx[p]] * edgeWeight[p];
      }
      newRanks[i] = acc;
      sum += acc;
    }

    if (sum > 0.0) {
      final invSum = 1.0 / sum;
      for (var i = 0; i < n; i++) {
        ranks[i] = newRanks[i] * invSum;
      }
    }
  }

  final indexed = List.generate(n, (i) => i)
    ..sort((a, b) => ranks[b].compareTo(ranks[a]));
  return indexed.map((i) => matrix.ids[i]).toList();
}

// ──────────────────────────────────────────────────────────────────────────────
// Schulze Method (Beatpath)
// ──────────────────────────────────────────────────────────────────────────────

/// Schulze ranking: finds the strongest pairwise beatpath between all items
/// using Floyd-Warshall. Handles cyclic preferences gracefully.
/// Score = number of items this item beats on its strongest beatpath.
List<String> schulzeRanking(PairwiseMatrix matrix) {
  final n = matrix.n;
  if (n == 0) return [];

  // Flat Int32List beatpath matrix p[i * n + j].
  final p = Int32List(n * n);
  for (var i = 0; i < n; i++) {
    final rowOff = i * n;
    final winsI = matrix.wins[i];
    for (var j = 0; j < n; j++) {
      final diff = winsI[j] - matrix.wins[j][i];
      if (diff > 0) p[rowOff + j] = diff;
    }
  }

  // Floyd-Warshall with zero-skip on p[i, k] == 0.
  for (var k = 0; k < n; k++) {
    final kOff = k * n;
    for (var i = 0; i < n; i++) {
      if (i == k) continue;
      final iOff = i * n;
      final pik = p[iOff + k];
      if (pik == 0) continue;
      for (var j = 0; j < n; j++) {
        if (i == j) continue;
        final pkj = p[kOff + j];
        final cand = pik < pkj ? pik : pkj;
        if (cand > p[iOff + j]) p[iOff + j] = cand;
      }
    }
  }

  // Score = number of items j where p[i, j] > p[j, i].
  final scores = Int32List(n);
  for (var i = 0; i < n; i++) {
    final iOff = i * n;
    for (var j = i + 1; j < n; j++) {
      final pij = p[iOff + j];
      final pji = p[j * n + i];
      if (pij > pji) {
        scores[i]++;
      } else if (pji > pij) {
        scores[j]++;
      }
    }
  }

  final indexed = List.generate(n, (i) => i)
    ..sort((a, b) => scores[b].compareTo(scores[a]));
  return indexed.map((i) => matrix.ids[i]).toList();
}

// ──────────────────────────────────────────────────────────────────────────────
// Ranked Pairs (Tideman)
// ──────────────────────────────────────────────────────────────────────────────

/// Ranked Pairs ranking: lock pairwise victories strongest-first, skipping any
/// that would create a cycle. Topological sort of the locked DAG = ranking.
///
/// Uses an incremental Uint32List bitset transitive closure (O(N^3 / 32) worst
/// case, O(1) cycle checks) instead of O(N^4) per-edge BFS.
List<String> rankedPairsRanking(PairwiseMatrix matrix) {
  final n = matrix.n;
  if (n == 0) return [];
  if (n == 1) return List.of(matrix.ids);

  // Collect all pairwise victories with their net margins.
  final victories = <({int winner, int loser, int margin})>[];
  for (var i = 0; i < n; i++) {
    final winsI = matrix.wins[i];
    for (var j = i + 1; j < n; j++) {
      final net = winsI[j] - matrix.wins[j][i];
      if (net > 0) {
        victories.add((winner: i, loser: j, margin: net));
      } else if (net < 0) {
        victories.add((winner: j, loser: i, margin: -net));
      }
    }
  }

  // Sort by margin descending (strongest victory first).
  victories.sort((a, b) => b.margin.compareTo(a.margin));

  // Bitset transitive closure: reach[u * words + (v >> 5)] bit (v & 31) is 1
  // iff v is reachable from u in the locked DAG (including u == v).
  final words = (n + 31) >> 5;
  final reach = Uint32List(n * words);
  for (var u = 0; u < n; u++) {
    reach[u * words + (u >> 5)] = 1 << (u & 31);
  }

  // locked[i] = list of j where i beats j in the locked DAG (preserves exact
  // insertion order of distinct pairs, matching LinkedHashSet iteration order).
  final locked = List<List<int>>.generate(n, (_) => <int>[]);
  final inDegree = Int32List(n);

  for (final v in victories) {
    final w = v.winner;
    final l = v.loser;
    final wWord = w >> 5;
    final wBit = 1 << (w & 31);

    // O(1) cycle check: does a path from loser back to winner already exist?
    if ((reach[l * words + wWord] & wBit) != 0) continue;

    locked[w].add(l);
    inDegree[l]++;

    // Only propagate transitive closure if l is not already reachable from w.
    final lWord = l >> 5;
    final lBit = 1 << (l & 31);
    final wBase = w * words;
    if ((reach[wBase + lWord] & lBit) == 0) {
      final lBase = l * words;
      for (var u = 0; u < n; u++) {
        final uBase = u * words;
        if ((reach[uBase + wWord] & wBit) != 0) {
          for (var k = 0; k < words; k++) {
            reach[uBase + k] |= reach[lBase + k];
          }
        }
      }
    }
  }

  // Topological sort of locked DAG: sources (in-degree 0) come first.
  final queue = Queue<int>();
  for (var i = 0; i < n; i++) {
    if (inDegree[i] == 0) queue.add(i);
  }

  final result = <String>[];
  while (queue.isNotEmpty) {
    final node = queue.removeFirst();
    result.add(matrix.ids[node]);
    final nexts = locked[node];
    for (var i = 0; i < nexts.length; i++) {
      final next = nexts[i];
      if (--inDegree[next] == 0) queue.add(next);
    }
  }

  return result;
}
