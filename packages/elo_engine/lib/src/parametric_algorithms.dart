import 'dart:math';
import 'dart:typed_data';
import 'pairwise_matrix.dart';

// ── Bradley-Terry ─────────────────────────────────────────────────────────────

/// Bradley-Terry maximum-likelihood ranking via Zermelo's iterative algorithm.
///
/// Treats each tie as 0.5 wins for each side. Items with no wins receive
/// parameter value 0 and rank last. Converges in <= 1000 iterations.
List<String> bradleyTerryRanking(PairwiseMatrix matrix) {
  final n = matrix.n;
  if (n == 0) return [];
  if (n == 1) return List.of(matrix.ids);

  // w[i] = total wins for item i (ties count 0.5 each)
  final wins = Float64List(n);
  var totalWins = 0.0;
  final rowPtr = Int32List(n + 1);
  var nnz = 0;
  for (var i = 0; i < n; i++) {
    final wRow = matrix.wins[i];
    final tRow = matrix.ties[i];
    var wi = 0.0;
    for (var j = 0; j < n; j++) {
      if (i == j) continue;
      final wij = wRow[j];
      final tij = tRow[j];
      wi += wij + 0.5 * tij;
      if (wij + matrix.wins[j][i] + tij > 0) nnz++;
    }
    wins[i] = wi;
    totalWins += wi;
    rowPtr[i + 1] = nnz;
  }

  // If no non-skip matches exist, return ids in original order.
  if (totalWins == 0.0) return List.of(matrix.ids);

  // Compact CSR storage of observed pair counts n_ij > 0.
  final colIdx = Int32List(nnz);
  final pairCounts = Float64List(nnz);
  var k = 0;
  for (var i = 0; i < n; i++) {
    final wRow = matrix.wins[i];
    final tRow = matrix.ties[i];
    for (var j = 0; j < n; j++) {
      if (i == j) continue;
      final m = wRow[j] + matrix.wins[j][i] + tRow[j];
      if (m > 0) {
        colIdx[k] = j;
        pairCounts[k] = m.toDouble();
        k++;
      }
    }
  }

  // Zermelo iterative MLE: p_i <- w_i / sum_j n_ij/(p_i + p_j)
  var params = Float64List(n)..fillRange(0, n, 1.0);
  var newParams = Float64List(n);

  for (var iter = 0; iter < 1000; iter++) {
    var total = 0.0;
    for (var i = 0; i < n; i++) {
      final pi = params[i];
      var denom = 0.0;
      final start = rowPtr[i];
      final end = rowPtr[i + 1];
      for (var p = start; p < end; p++) {
        denom += pairCounts[p] / (pi + params[colIdx[p]]);
      }
      final val = denom == 0.0 ? 0.0 : wins[i] / denom;
      newParams[i] = val;
      total += val;
    }

    // Normalize so parameters sum to 1 (prevents scale drift).
    if (total > 0.0) {
      final invTotal = 1.0 / total;
      for (var i = 0; i < n; i++) {
        newParams[i] *= invTotal;
      }
    }

    // Check convergence.
    var maxChange = 0.0;
    for (var i = 0; i < n; i++) {
      final diff = (newParams[i] - params[i]).abs();
      if (diff > maxChange) maxChange = diff;
    }
    final tmp = params;
    params = newParams;
    newParams = tmp;
    if (maxChange < 1e-6) break;
  }

  final indexed = List.generate(n, (i) => i);
  indexed.sort((a, b) => params[b].compareTo(params[a]));
  return indexed.map((i) => matrix.ids[i]).toList();
}

// ── Thurstone Case V ──────────────────────────────────────────────────────────

/// Thurstone Case V ranking: mean of probit-transformed win rates.
///
/// For each observed pair (i, j), computes z_ij = Phi^-1(p_ij) where
/// p_ij = (wins[i][j] + 0.5*ties[i][j]) / totalComparisons(i,j),
/// clipped to [0.001, 0.999] to avoid infinite probit values.
/// Score for item i = mean z_ij over all opponents j with shared comparisons.
/// Items with no comparisons score 0 and sort to the middle.
List<String> thurstoneRanking(PairwiseMatrix matrix) {
  final n = matrix.n;
  if (n == 0) return [];
  if (n == 1) return List.of(matrix.ids);

  final scores = Float64List(n);
  final counts = Int32List(n);

  for (var i = 0; i < n; i++) {
    final wRow = matrix.wins[i];
    final tRow = matrix.ties[i];
    for (var j = 0; j < n; j++) {
      if (i == j) continue;
      final nij = wRow[j] + matrix.wins[j][i] + tRow[j];
      if (nij == 0) continue;
      final pij = ((wRow[j] + 0.5 * tRow[j]) / nij).clamp(0.001, 0.999);
      scores[i] += _probit(pij);
      counts[i]++;
    }
  }

  for (var i = 0; i < n; i++) {
    if (counts[i] > 0) scores[i] /= counts[i];
  }

  final indexed = List.generate(n, (i) => i);
  indexed.sort((a, b) => scores[b].compareTo(scores[a]));
  return indexed.map((i) => matrix.ids[i]).toList();
}

/// Inverse normal CDF (probit) via rational approximation.
/// Abramowitz & Stegun 26.2.23. Max |error| < 4.5x10^-4 for all p in (0, 1).
double _probit(double p) {
  if (p <= 0.0 || p >= 1.0) {
    throw ArgumentError.value(p, 'p', 'must be strictly between 0 and 1');
  }
  const c0 = 2.515517, c1 = 0.802853, c2 = 0.010328;
  const d1 = 1.432788, d2 = 0.189269, d3 = 0.001308;
  final pClamped = p < 0.5 ? p : 1.0 - p;
  final t = sqrt(-2.0 * log(pClamped));
  final result = t -
      (c0 + c1 * t + c2 * t * t) /
          (1.0 + d1 * t + d2 * t * t + d3 * t * t * t);
  return p < 0.5 ? -result : result;
}

// ── SpringRank ────────────────────────────────────────────────────────────────

/// SpringRank physics model: items are nodes on a 1D axis; each comparison is
/// a spring with rest length 1. Equilibrium positions minimise total spring
/// tension (De Bacco et al. 2018).
///
/// Solves the graph-Laplacian system (L + alpha*I)*s = b via Gaussian elimination,
/// where alpha = 0.001 regularisation ensures a unique solution even for isolated
/// nodes. Sort by score descending.
List<String> springRankRanking(PairwiseMatrix matrix) {
  final n = matrix.n;
  if (n == 0) return [];
  if (n == 1) return List.of(matrix.ids);

  const alpha = 0.001; // regularisation prevents singular Laplacian

  // Flat augmented matrix [L | b] of stride (n + 1).
  final stride = n + 1;
  final aug = Float64List(n * stride);

  for (var i = 0; i < n; i++) {
    final rowOff = i * stride;
    final wRow = matrix.wins[i];
    final tRow = matrix.ties[i];
    var diag = alpha;
    var bi = 0.0;
    for (var j = 0; j < n; j++) {
      if (i == j) continue;
      final cij = wRow[j] + 0.5 * tRow[j];
      final cji = matrix.wins[j][i] + 0.5 * matrix.ties[j][i];
      final s = cij + cji;
      if (s != 0.0) {
        diag += s;
        aug[rowOff + j] = -s;
        bi += cij - cji;
      }
    }
    aug[rowOff + i] = diag;
    aug[rowOff + n] = bi;
  }

  final s = _solveAugmentedFlat(aug, n);

  final indexed = List.generate(n, (i) => i);
  indexed.sort((i, j) => s[j].compareTo(s[i]));
  return indexed.map((i) => matrix.ids[i]).toList();
}

/// Gaussian elimination with partial pivoting on a flat row-major augmented
/// matrix [A | b] of size n x (n + 1).
Float64List _solveAugmentedFlat(Float64List aug, int n) {
  final stride = n + 1;

  for (var col = 0; col < n; col++) {
    // Partial pivoting: find the row with largest absolute value in col.
    var maxRow = col;
    var maxVal = aug[col * stride + col].abs();
    for (var row = col + 1; row < n; row++) {
      final v = aug[row * stride + col].abs();
      if (v > maxVal) {
        maxVal = v;
        maxRow = row;
      }
    }
    if (maxRow != col) {
      final cOff = col * stride;
      final mOff = maxRow * stride;
      for (var k = col; k <= n; k++) {
        final tmp = aug[cOff + k];
        aug[cOff + k] = aug[mOff + k];
        aug[mOff + k] = tmp;
      }
    }

    final cOff = col * stride;
    final pivot = aug[cOff + col];
    if (pivot.abs() < 1e-12) continue;

    final invPivot = 1.0 / pivot;
    for (var row = col + 1; row < n; row++) {
      final rOff = row * stride;
      final entry = aug[rOff + col];
      if (entry == 0.0) continue;
      final factor = entry * invPivot;
      aug[rOff + col] = 0.0;
      for (var k = col + 1; k <= n; k++) {
        aug[rOff + k] -= factor * aug[cOff + k];
      }
    }
  }

  // Back-substitution.
  final x = Float64List(n);
  for (var i = n - 1; i >= 0; i--) {
    final iOff = i * stride;
    var sum = aug[iOff + n];
    for (var j = i + 1; j < n; j++) {
      sum -= aug[iOff + j] * x[j];
    }
    final diag = aug[iOff + i];
    x[i] = diag.abs() < 1e-12 ? 0.0 : sum / diag;
  }
  return x;
}

// ── HodgeRank ─────────────────────────────────────────────────────────────────

/// HodgeRank: Helmholtz-Hodge decomposition of pairwise comparison flow.
///
/// Models comparison outcomes as a flow on the comparison graph. Finds the
/// gradient component (a consistent ranking) that best explains the observed
/// flow via weighted least squares on the graph Laplacian with uniform edge
/// weights (1 per observed pair).
///
/// Returns:
///   ranking: items sorted by gradient score descending.
///   cyclicMagnitude: in [0,1]; fraction of flow energy unexplained by ranking.
///                    0 = perfectly consistent; 1 = pure cyclic flow.
///   harmonicMagnitude: in [0,1]; fraction of item pairs not yet compared.
///                      0 = all pairs compared; 1 = no comparisons.
({List<String> ranking, double cyclicMagnitude, double harmonicMagnitude})
    hodgeRanking(PairwiseMatrix matrix) {
  final n = matrix.n;
  if (n == 0) {
    return (ranking: [], cyclicMagnitude: 0.0, harmonicMagnitude: 0.0);
  }
  if (n == 1) {
    return (
      ranking: List.of(matrix.ids),
      cyclicMagnitude: 0.0,
      harmonicMagnitude: 0.0,
    );
  }

  const alpha = 0.001;
  final stride = n + 1;
  final aug = Float64List(n * stride);

  // Uniform-weight Laplacian: L[i,i] = degree + alpha; L[i,j] = -1 if compared.
  // b[i] = sum_j (W[i,j] - 0.5) over observed pairs.
  for (var i = 0; i < n; i++) {
    final rowOff = i * stride;
    final wRow = matrix.wins[i];
    final tRow = matrix.ties[i];
    var diag = alpha;
    var bi = 0.0;
    for (var j = 0; j < n; j++) {
      if (i == j) continue;
      final total = wRow[j] + matrix.wins[j][i] + tRow[j];
      if (total > 0) {
        diag += 1.0;
        aug[rowOff + j] = -1.0;
        bi += (wRow[j] + 0.5 * tRow[j]) / total - 0.5;
      }
    }
    aug[rowOff + i] = diag;
    aug[rowOff + n] = bi;
  }

  final s = _solveAugmentedFlat(aug, n);

  // Cyclic and harmonic magnitudes over observed upper-triangle pairs.
  var flowSumSq = 0.0;
  var residualSumSq = 0.0;
  var pairsCompared = 0;
  for (var i = 0; i < n - 1; i++) {
    final wRow = matrix.wins[i];
    final tRow = matrix.ties[i];
    final si = s[i];
    for (var j = i + 1; j < n; j++) {
      final total = wRow[j] + matrix.wins[j][i] + tRow[j];
      if (total == 0) continue;
      pairsCompared++;
      final fij = (wRow[j] + 0.5 * tRow[j]) / total - 0.5;
      final rij = fij - (si - s[j]);
      flowSumSq += fij * fij;
      residualSumSq += rij * rij;
    }
  }
  final cyclicMagnitude = flowSumSq < 1e-12
      ? 0.0
      : sqrt(residualSumSq / flowSumSq).clamp(0.0, 1.0);

  final totalPairs = n * (n - 1) ~/ 2;
  final harmonicMagnitude =
      totalPairs == 0 ? 0.0 : 1.0 - pairsCompared / totalPairs;

  final indexed = List.generate(n, (i) => i)
    ..sort((i, j) => s[j].compareTo(s[i]));
  return (
    ranking: indexed.map((i) => matrix.ids[i]).toList(),
    cyclicMagnitude: cyclicMagnitude,
    harmonicMagnitude: harmonicMagnitude,
  );
}

// ── SerialRank ────────────────────────────────────────────────────────────────

/// SerialRank: ranks items by average win rate across all opponents.
///
/// Uses [PairwiseMatrix.winRateMatrix] which returns 0.5 for unobserved pairs,
/// pulling items toward the midpoint when they have few comparisons.
///
/// score[i] = (sum_{j!=i} W[i][j]) / (n - 1)
///
/// Rankability in [0,1] = fraction of observed pairs where the higher-ranked
/// item actually wins more often. 1.0 = perfectly consistent; lower values
/// indicate cyclic or multi-dimensional preferences.
({List<String> ranking, double rankability}) serialRanking(
    PairwiseMatrix matrix) {
  final n = matrix.n;
  if (n == 0) return (ranking: [], rankability: 1.0);
  if (n == 1) return (ranking: List.of(matrix.ids), rankability: 1.0);

  final scores = Float64List(n);
  final invNm1 = 1.0 / (n - 1);
  for (var i = 0; i < n; i++) {
    final wRow = matrix.wins[i];
    final tRow = matrix.ties[i];
    var sum = 0.0;
    for (var j = 0; j < n; j++) {
      if (i == j) continue;
      final total = wRow[j] + matrix.wins[j][i] + tRow[j];
      sum += total == 0 ? 0.5 : (wRow[j] + 0.5 * tRow[j]) / total;
    }
    scores[i] = sum * invNm1;
  }

  final indexed = List.generate(n, (i) => i)
    ..sort((a, b) => scores[b].compareTo(scores[a]));
  final ranking = indexed.map((i) => matrix.ids[i]).toList();

  // rank[i] = 0-indexed position of item i in the sorted ranking (0 = best).
  final rank = Int32List(n);
  for (var pos = 0; pos < n; pos++) {
    rank[indexed[pos]] = pos;
  }

  // Rankability = concordant observed pairs / total observed pairs.
  var concordant = 0;
  var observed = 0;
  for (var i = 0; i < n - 1; i++) {
    final wRow = matrix.wins[i];
    final tRow = matrix.ties[i];
    final ri = rank[i];
    for (var j = i + 1; j < n; j++) {
      final total = wRow[j] + matrix.wins[j][i] + tRow[j];
      if (total == 0) continue;
      observed++;
      final wij = (wRow[j] + 0.5 * tRow[j]) / total;
      if ((ri < rank[j] && wij > 0.5) || (ri > rank[j] && wij < 0.5)) {
        concordant++;
      }
    }
  }

  return (
    ranking: ranking,
    rankability: observed == 0 ? 1.0 : concordant / observed,
  );
}

// ── Matrix Factorization ───────────────────────────────────────────────────────

/// Low-rank approximation of the pairwise comparison matrix via truncated SVD.
///
/// Decomposes the centred antisymmetric win-rate matrix C (C[i][j] = W[i][j]-0.5,
/// which is 0 for unobserved pairs) by computing up to 3 eigenvectors of
/// M = C^T C (positive semi-definite, symmetric) via matrix-free power iteration
/// on C^T(C v) with implicit rank-1 deflation (O(nnz) per iteration, avoiding
/// O(N^3) materialization of C^T C).
///
/// Returns:
///   ranking: items sorted by their projection onto the top singular
///            vector: score[i] = sum_j C[i][j]*v1[j].
///   bestRank: smallest k in [1, min(3, n-1)] such that the top-k
///             eigenvalues explain >= 80% of trace(M); k=min(3,n-1)
///             if no threshold is met. 1 when no comparisons.
///   explainedVariance: fraction of trace(M) explained by the top-bestRank
///                      eigenvalues. Clamped to [0,1].
({List<String> ranking, int bestRank, double explainedVariance})
    matrixFactorizationRanking(PairwiseMatrix matrix) {
  final n = matrix.n;
  if (n == 0) return (ranking: [], bestRank: 1, explainedVariance: 0.0);
  if (n == 1) {
    return (
      ranking: List.of(matrix.ids),
      bestRank: 1,
      explainedVariance: 1.0,
    );
  }

  // Build sparse CSR representation of C[i][j] = W[i][j] - 0.5 (skip zeros).
  // trace(C^T C) = ||C||_F^2 = sum_{i,j} C[i][j]^2 computed in the same pass.
  final rowPtr = Int32List(n + 1);
  var nnz = 0;
  for (var i = 0; i < n; i++) {
    final wRow = matrix.wins[i];
    final tRow = matrix.ties[i];
    for (var j = 0; j < n; j++) {
      if (i == j) continue;
      final total = wRow[j] + matrix.wins[j][i] + tRow[j];
      if (total > 0 && wRow[j] != matrix.wins[j][i]) nnz++;
    }
    rowPtr[i + 1] = nnz;
  }

  if (nnz == 0) {
    return (ranking: List.of(matrix.ids), bestRank: 1, explainedVariance: 0.0);
  }

  final colIdx = Int32List(nnz);
  final cVals = Float64List(nnz);
  var traceM = 0.0;
  var pos = 0;
  for (var i = 0; i < n; i++) {
    final wRow = matrix.wins[i];
    final tRow = matrix.ties[i];
    for (var j = 0; j < n; j++) {
      if (i == j) continue;
      final total = wRow[j] + matrix.wins[j][i] + tRow[j];
      if (total > 0 && wRow[j] != matrix.wins[j][i]) {
        final c = (wRow[j] + 0.5 * tRow[j]) / total - 0.5;
        colIdx[pos] = j;
        cVals[pos] = c;
        traceM += c * c;
        pos++;
      }
    }
  }

  if (traceM < 1e-12) {
    return (ranking: List.of(matrix.ids), bestRank: 1, explainedVariance: 0.0);
  }

  // Compute top-k eigenpairs of M = C^T C via matrix-free power iteration
  // with implicit rank-1 deflation: M_k v = C^T(C v) - sum_{r<k} lambda_r (v_r . v) v_r.
  // Because C is real skew-symmetric (C^T = -C), every non-zero eigenvector v
  // of M = -C^2 has an exact orthogonal partner w = (C v) / sqrt(lambda) with
  // the same eigenvalue lambda (M (C v) = C (M v) = lambda (C v) and v^T C v = 0).
  // That yields the second eigenpair for free and cleanly deflates the 2D subspace.
  final maxK = min(3, n - 1);
  final lambdas = <double>[];
  final vectors = <Float64List>[];
  final tmpCv = Float64List(n);
  final mv = Float64List(n);
  Float64List? firstScoreVec;

  while (lambdas.length < maxK) {
    final r = _powerIterateMatrixFree(
      n,
      rowPtr,
      colIdx,
      cVals,
      lambdas,
      vectors,
      tmpCv,
      mv,
    );
    if (r.eigenvalue < 1e-12) break;
    lambdas.add(r.eigenvalue);
    vectors.add(r.eigenvector);

    // Compute u = C * v once: reused both for consensus scores (k == 0) and
    // for the exact skew-symmetric partner eigenvector w = u / ||u||.
    final u = Float64List(n);
    var uNormSq = 0.0;
    final vec = r.eigenvector;
    for (var i = 0; i < n; i++) {
      var acc = 0.0;
      final start = rowPtr[i];
      final end = rowPtr[i + 1];
      for (var p = start; p < end; p++) {
        acc += cVals[p] * vec[colIdx[p]];
      }
      u[i] = acc;
      uNormSq += acc * acc;
    }
    firstScoreVec ??= u;

    if (lambdas.length < maxK && uNormSq > 1e-12) {
      final invNorm = 1.0 / sqrt(uNormSq);
      final partner = Float64List(n);
      for (var i = 0; i < n; i++) {
        partner[i] = u[i] * invNorm;
      }
      lambdas.add(r.eigenvalue);
      vectors.add(partner);
    }
  }

  if (lambdas.isEmpty) {
    return (ranking: List.of(matrix.ids), bestRank: 1, explainedVariance: 0.0);
  }

  // bestRank: smallest k where cumulative eigenvalues / trace >= 0.8.
  var cumulative = 0.0;
  var bestRank = maxK;
  for (var k = 0; k < lambdas.length; k++) {
    cumulative += lambdas[k] / traceM;
    if (cumulative >= 0.8) {
      bestRank = k + 1;
      break;
    }
  }
  if (bestRank > lambdas.length) bestRank = lambdas.length;
  final explainedVariance =
      (lambdas.take(bestRank).fold(0.0, (s, l) => s + l) / traceM)
          .clamp(0.0, 1.0);

  // Consensus ranking: score[i] = (C * v1)[i].
  final scoreVec = firstScoreVec!;

  final indexed = List.generate(n, (i) => i)
    ..sort((i, j) => scoreVec[j].compareTo(scoreVec[i]));
  return (
    ranking: indexed.map((i) => matrix.ids[i]).toList(),
    bestRank: bestRank,
    explainedVariance: explainedVariance,
  );
}

/// Matrix-free y = (C^T C - sum_r lambda_r v_r v_r^T) * v in O(nnz + k*n).
/// Uses the exact antisymmetry C^T = -C so C^T u = -(C u), avoiding scatter writes.
void _applyDeflatedCtC(
  int n,
  Int32List rowPtr,
  Int32List colIdx,
  Float64List cVals,
  List<double> prevLambdas,
  List<Float64List> prevVectors,
  Float64List v,
  Float64List u,
  Float64List y,
) {
  // u = C * v
  for (var i = 0; i < n; i++) {
    var acc = 0.0;
    final start = rowPtr[i];
    final end = rowPtr[i + 1];
    for (var p = start; p < end; p++) {
      acc += cVals[p] * v[colIdx[p]];
    }
    u[i] = acc;
  }

  // y = C^T * u = -(C * u) since C is antisymmetric (C[i][j] == -C[j][i]).
  for (var i = 0; i < n; i++) {
    var acc = 0.0;
    final start = rowPtr[i];
    final end = rowPtr[i + 1];
    for (var p = start; p < end; p++) {
      acc += cVals[p] * u[colIdx[p]];
    }
    y[i] = -acc;
  }

  // Subtract rank-1 deflated eigenpairs: y -= sum_r lambda_r (v_r . v) v_r.
  for (var r = 0; r < prevVectors.length; r++) {
    final vr = prevVectors[r];
    var dot = 0.0;
    for (var i = 0; i < n; i++) {
      dot += vr[i] * v[i];
    }
    final scale = prevLambdas[r] * dot;
    if (scale != 0.0) {
      for (var i = 0; i < n; i++) {
        y[i] -= scale * vr[i];
      }
    }
  }
}

/// Matrix-free power iteration for the dominant eigenpair of the deflated
/// symmetric positive semi-definite operator M_k.
({double eigenvalue, Float64List eigenvector}) _powerIterateMatrixFree(
  int n,
  Int32List rowPtr,
  Int32List colIdx,
  Float64List cVals,
  List<double> prevLambdas,
  List<Float64List> prevVectors,
  Float64List tmpCv,
  Float64List mv,
) {
  final v = Float64List(n)..fillRange(0, n, 1.0 / sqrt(n.toDouble()));
  for (var iter = 0; iter < 100; iter++) {
    _applyDeflatedCtC(
      n,
      rowPtr,
      colIdx,
      cVals,
      prevLambdas,
      prevVectors,
      v,
      tmpCv,
      mv,
    );
    var normSq = 0.0;
    for (var i = 0; i < n; i++) {
      final x = mv[i];
      normSq += x * x;
    }
    final norm = sqrt(normSq);
    if (norm < 1e-12) break;
    final invNorm = 1.0 / norm;
    var diffSq = 0.0;
    for (var i = 0; i < n; i++) {
      final next = mv[i] * invNorm;
      final d = next - v[i];
      diffSq += d * d;
      v[i] = next;
    }
    if (diffSq < 1e-16) break;
  }

  // Rayleigh quotient: lambda = v^T M_k v.
  _applyDeflatedCtC(
    n,
    rowPtr,
    colIdx,
    cVals,
    prevLambdas,
    prevVectors,
    v,
    tmpCv,
    mv,
  );
  var eigenvalue = 0.0;
  for (var i = 0; i < n; i++) {
    eigenvalue += v[i] * mv[i];
  }
  return (
    eigenvalue: eigenvalue < 0.0 ? 0.0 : eigenvalue,
    eigenvector: v,
  );
}
