// Chess: full legal-move generation, pure logic (no DOM). The board is a flat
// 64-array, index = rank*8 + file, with index 0 = a8 (top-left). White starts at
// the bottom (rows 6-7) and advances UPWARD toward row 0; Black starts at the top
// (rows 0-1) and advances DOWNWARD toward row 7. Pieces are single chars: white
// PNBRQK (upper-case), black pnbrqk (lower-case), null for an empty square.
//
// A `state` carries everything a position needs:
//   { board:[64], turn:'w'|'b', castling:{K,Q,k,q}, ep:index|null }
// where castling flags are white-kingside/queenside + black-kingside/queenside and
// `ep` is the square a pawn may capture onto en passant (the square the double-
// pushed pawn skipped over), or null.

// ---- geometry helpers ----------------------------------------------------
const inb = (r, c) => r >= 0 && r < 8 && c >= 0 && c < 8;
const idx = (r, c) => (inb(r, c) ? r * 8 + c : -1); // -1 = off the board
const mirror = (i) => (7 - (i >> 3)) * 8 + (i & 7); // vertical flip (for black PST)
const isUpper = (p) => p < 'a'; // pieces are letters; upper-case = white
const colorOf = (p) => (p == null ? null : isUpper(p) ? 'w' : 'b');
const enemyOf = (c) => (c === 'w' ? 'b' : 'w');

const KNIGHT = [[-2, -1], [-2, 1], [-1, -2], [-1, 2], [1, -2], [1, 2], [2, -1], [2, 1]];
const KING_D = [[-1, -1], [-1, 0], [-1, 1], [0, -1], [0, 1], [1, -1], [1, 0], [1, 1]];
const ROOK_D = [[-1, 0], [1, 0], [0, -1], [0, 1]];
const BISHOP_D = [[-1, -1], [-1, 1], [1, -1], [1, 1]];
const ALL_D = ROOK_D.concat(BISHOP_D);

// ---- starting position ---------------------------------------------------
export function initialBoard() {
  const b = Array(64).fill(null);
  const back = ['r', 'n', 'b', 'q', 'k', 'b', 'n', 'r'];
  for (let c = 0; c < 8; c++) {
    b[c] = back[c]; // row 0: black back rank
    b[8 + c] = 'p'; // row 1: black pawns
    b[48 + c] = 'P'; // row 6: white pawns
    b[56 + c] = back[c].toUpperCase(); // row 7: white back rank
  }
  return b;
}

export function newGame() {
  return { board: initialBoard(), turn: 'w', castling: { K: true, Q: true, k: true, q: true }, ep: null };
}

// ---- attack detection ----------------------------------------------------
// True when square `sq` is attacked by ANY piece of colour `by` on `board`.
function isAttacked(board, sq, by) {
  const r = sq >> 3;
  const c = sq & 7;
  const N = by === 'w' ? 'N' : 'n';
  for (const [dr, dc] of KNIGHT) {
    const t = idx(r + dr, c + dc);
    if (t >= 0 && board[t] === N) return true;
  }
  const K = by === 'w' ? 'K' : 'k';
  for (const [dr, dc] of KING_D) {
    const t = idx(r + dr, c + dc);
    if (t >= 0 && board[t] === K) return true;
  }
  // Pawns: a white pawn sits one row BELOW the square it attacks (it moves up);
  // a black pawn sits one row ABOVE.
  const prow = by === 'w' ? r + 1 : r - 1;
  const P = by === 'w' ? 'P' : 'p';
  for (const dc of [-1, 1]) {
    const t = idx(prow, c + dc);
    if (t >= 0 && board[t] === P) return true;
  }
  const R = by === 'w' ? 'R' : 'r';
  const B = by === 'w' ? 'B' : 'b';
  const Q = by === 'w' ? 'Q' : 'q';
  for (const [dr, dc] of ROOK_D) {
    let rr = r + dr;
    let cc = c + dc;
    while (inb(rr, cc)) {
      const p = board[rr * 8 + cc];
      if (p) { if (p === R || p === Q) return true; break; }
      rr += dr; cc += dc;
    }
  }
  for (const [dr, dc] of BISHOP_D) {
    let rr = r + dr;
    let cc = c + dc;
    while (inb(rr, cc)) {
      const p = board[rr * 8 + cc];
      if (p) { if (p === B || p === Q) return true; break; }
      rr += dr; cc += dc;
    }
  }
  return false;
}

/// True when `color`'s king is under attack in `state`.
export function inCheck(state, color) {
  const k = color === 'w' ? 'K' : 'k';
  const sq = state.board.indexOf(k);
  if (sq < 0) return false;
  return isAttacked(state.board, sq, enemyOf(color));
}

// ---- pseudo-legal generation --------------------------------------------
// Adds the castling moves available to `color` (rights set, squares empty, rook
// present, king not in/through/into check). The b1/b8 square only needs to be
// empty for queenside, not unattacked.
function addCastling(state, color, from, moves) {
  const b = state.board;
  const opp = enemyOf(color);
  if (color === 'w') {
    if (from !== 60) return;
    if (state.castling.K && b[61] == null && b[62] == null && b[63] === 'R'
      && !isAttacked(b, 60, opp) && !isAttacked(b, 61, opp) && !isAttacked(b, 62, opp)) {
      moves.push({ from: 60, to: 62 });
    }
    if (state.castling.Q && b[59] == null && b[58] == null && b[57] == null && b[56] === 'R'
      && !isAttacked(b, 60, opp) && !isAttacked(b, 59, opp) && !isAttacked(b, 58, opp)) {
      moves.push({ from: 60, to: 58 });
    }
  } else {
    if (from !== 4) return;
    if (state.castling.k && b[5] == null && b[6] == null && b[7] === 'r'
      && !isAttacked(b, 4, opp) && !isAttacked(b, 5, opp) && !isAttacked(b, 6, opp)) {
      moves.push({ from: 4, to: 6 });
    }
    if (state.castling.q && b[3] == null && b[2] == null && b[1] == null && b[0] === 'r'
      && !isAttacked(b, 4, opp) && !isAttacked(b, 3, opp) && !isAttacked(b, 2, opp)) {
      moves.push({ from: 4, to: 2 });
    }
  }
}

// All pseudo-legal moves from `from` for the side to move (own-king safety NOT yet
// enforced). Promotions are emitted as a single auto-queen move (promo:'q').
function genPseudo(state, from) {
  const board = state.board;
  const p = board[from];
  if (!p) return [];
  const color = colorOf(p);
  if (color !== state.turn) return [];
  const moves = [];
  const r = from >> 3;
  const c = from & 7;
  const lower = p.toLowerCase();
  const empty = (t) => board[t] == null;
  const enemy = (t) => board[t] != null && colorOf(board[t]) !== color;
  const push = (to, promo) => moves.push(promo ? { from, to, promo } : { from, to });

  if (lower === 'p') {
    const dir = color === 'w' ? -1 : 1;
    const startRow = color === 'w' ? 6 : 1;
    const promoRow = color === 'w' ? 0 : 7;
    const one = idx(r + dir, c);
    if (one >= 0 && empty(one)) {
      if (r + dir === promoRow) push(one, 'q'); else push(one);
      const two = idx(r + 2 * dir, c);
      if (r === startRow && two >= 0 && empty(two)) push(two);
    }
    for (const dc of [-1, 1]) {
      const t = idx(r + dir, c + dc);
      if (t < 0) continue;
      if (enemy(t)) { if (r + dir === promoRow) push(t, 'q'); else push(t); }
      else if (t === state.ep && empty(t)) push(t); // en passant
    }
  } else if (lower === 'n') {
    for (const [dr, dc] of KNIGHT) {
      const t = idx(r + dr, c + dc);
      if (t >= 0 && (empty(t) || enemy(t))) push(t);
    }
  } else if (lower === 'k') {
    for (const [dr, dc] of KING_D) {
      const t = idx(r + dr, c + dc);
      if (t >= 0 && (empty(t) || enemy(t))) push(t);
    }
    addCastling(state, color, from, moves);
  } else {
    const dirs = lower === 'r' ? ROOK_D : lower === 'b' ? BISHOP_D : ALL_D;
    for (const [dr, dc] of dirs) {
      let rr = r + dr;
      let cc = c + dc;
      while (inb(rr, cc)) {
        const t = rr * 8 + cc;
        if (empty(t)) { push(t); }
        else { if (enemy(t)) push(t); break; }
        rr += dr; cc += dc;
      }
    }
  }
  return moves;
}

// ---- legal moves & application ------------------------------------------
/// Every legal move from `from` as { from, to, promo? }. A move is legal when it
/// does not leave the mover's own king in check (castling path-safety is enforced
/// during generation). Returns [] for an empty square or an enemy piece.
export function legalMoves(state, from) {
  const out = [];
  for (const m of genPseudo(state, from)) {
    const ns = applyMove(state, m.from, m.to, m.promo);
    if (!inCheck(ns, state.turn)) out.push(m);
  }
  return out;
}

/// Returns a NEW state with the move applied: piece relocated, en-passant capture
/// resolved, promotion done (defaults to queen), castling rook shifted, castling
/// rights and the en-passant target updated, and the side to move flipped. The
/// input state and its board are not mutated.
export function applyMove(state, from, to, promo) {
  const board = state.board.slice();
  const piece = board[from];
  const color = colorOf(piece);
  const lower = piece.toLowerCase();
  const fr = from >> 3;
  const fc = from & 7;
  const tr = to >> 3;
  const tc = to & 7;
  let ep = null;

  board[from] = null;

  // En passant: a pawn moving diagonally onto the (empty) ep target removes the
  // pawn that sits beside the origin (same row as `from`, same file as `to`).
  if (lower === 'p' && to === state.ep && board[to] == null && fc !== tc) {
    board[fr * 8 + tc] = null;
  }

  // Place the piece, promoting on the last rank.
  let placed = piece;
  if (lower === 'p' && (tr === 0 || tr === 7)) {
    const pr = promo || 'q';
    placed = color === 'w' ? pr.toUpperCase() : pr.toLowerCase();
  }
  board[to] = placed;

  // A two-square pawn push exposes an en-passant target on the skipped square.
  if (lower === 'p' && Math.abs(tr - fr) === 2) ep = ((fr + tr) >> 1) * 8 + fc;

  // Castling: the king moved two files, so shuttle the rook to the king's far side.
  if (lower === 'k' && Math.abs(tc - fc) === 2) {
    if (tc === 6) { board[fr * 8 + 5] = board[fr * 8 + 7]; board[fr * 8 + 7] = null; }
    else { board[fr * 8 + 3] = board[fr * 8 + 0]; board[fr * 8 + 0] = null; }
  }

  // Castling rights: lose both on a king move; lose one when its rook leaves or is
  // captured on its home square (56=a1,63=h1,0=a8,7=h8).
  const cst = { K: state.castling.K, Q: state.castling.Q, k: state.castling.k, q: state.castling.q };
  if (piece === 'K') { cst.K = false; cst.Q = false; }
  if (piece === 'k') { cst.k = false; cst.q = false; }
  if (from === 56 || to === 56) cst.Q = false;
  if (from === 63 || to === 63) cst.K = false;
  if (from === 0 || to === 0) cst.q = false;
  if (from === 7 || to === 7) cst.k = false;

  return { board, turn: enemyOf(color), castling: cst, ep };
}

/// Every legal move for the side to move, flattened across the whole board.
export function allMoves(state) {
  const out = [];
  for (let i = 0; i < 64; i++) {
    const p = state.board[i];
    if (p && colorOf(p) === state.turn) {
      const ms = legalMoves(state, i);
      for (const m of ms) out.push(m);
    }
  }
  return out;
}

/// 'checkmate' | 'stalemate' | 'check' | 'ongoing' for the side to move.
export function status(state) {
  const moves = allMoves(state);
  const chk = inCheck(state, state.turn);
  if (moves.length === 0) return chk ? 'checkmate' : 'stalemate';
  return chk ? 'check' : 'ongoing';
}

// ---- fast search engine (Int8Array make/unmake, MVV-LVA, Zobrist TT) -----
// Piece encoding: 0 = empty; 1..6 = White P,N,B,R,Q,K; 9..14 = Black p,n,b,r,q,k.
// Bit 3 (8) is color (0 = white, 8 = black); bits 0..2 (7) are piece type 1..6.
const EMPTY = 0;
const WP = 1, WN = 2, WB = 3, WR = 4, WQ = 5, WK = 6;
const BP = 9, BN = 10, BB = 11, BR = 12, BQ = 13, BK = 14;

const CHAR_TO_PIECE = {
  P: WP, N: WN, B: WB, R: WR, Q: WQ, K: WK,
  p: BP, n: BN, b: BB, r: BR, q: BQ, k: BK,
};

const VAL = [0, 100, 320, 330, 500, 900, 20000];
const MATE = 10000000;
const MATE_BOUND = MATE - 1000;

// Piece-square tables (Michniewski "simplified evaluation"), written rank-8-first
// so they line up with this board's index 0 = a8. Used directly for white pieces
// and via vertical mirror for black.
const PST_RAW = [
  null,
  [ // P
    0, 0, 0, 0, 0, 0, 0, 0,
    50, 50, 50, 50, 50, 50, 50, 50,
    10, 10, 20, 30, 30, 20, 10, 10,
    5, 5, 10, 25, 25, 10, 5, 5,
    0, 0, 0, 20, 20, 0, 0, 0,
    5, -5, -10, 0, 0, -10, -5, 5,
    5, 10, 10, -20, -20, 10, 10, 5,
    0, 0, 0, 0, 0, 0, 0, 0,
  ],
  [ // N
    -50, -40, -30, -30, -30, -30, -40, -50,
    -40, -20, 0, 0, 0, 0, -20, -40,
    -30, 0, 10, 15, 15, 10, 0, -30,
    -30, 5, 15, 20, 20, 15, 5, -30,
    -30, 0, 15, 20, 20, 15, 0, -30,
    -30, 5, 10, 15, 15, 10, 5, -30,
    -40, -20, 0, 5, 5, 0, -20, -40,
    -50, -40, -30, -30, -30, -30, -40, -50,
  ],
  [ // B
    -20, -10, -10, -10, -10, -10, -10, -20,
    -10, 0, 0, 0, 0, 0, 0, -10,
    -10, 0, 5, 10, 10, 5, 0, -10,
    -10, 5, 5, 10, 10, 5, 5, -10,
    -10, 0, 10, 10, 10, 10, 0, -10,
    -10, 10, 10, 10, 10, 10, 10, -10,
    -10, 5, 0, 0, 0, 0, 5, -10,
    -20, -10, -10, -10, -10, -10, -10, -20,
  ],
  [ // R
    0, 0, 0, 0, 0, 0, 0, 0,
    5, 10, 10, 10, 10, 10, 10, 5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    -5, 0, 0, 0, 0, 0, 0, -5,
    0, 0, 0, 5, 5, 0, 0, 0,
  ],
  [ // Q
    -20, -10, -10, -5, -5, -10, -10, -20,
    -10, 0, 0, 0, 0, 0, 0, -10,
    -10, 0, 5, 5, 5, 5, 0, -10,
    -5, 0, 5, 5, 5, 5, 0, -5,
    0, 0, 5, 5, 5, 5, 0, -5,
    -10, 5, 5, 5, 5, 5, 0, -10,
    -10, 0, 5, 0, 0, 0, 0, -10,
    -20, -10, -10, -5, -5, -10, -10, -20,
  ],
  [ // K
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -20, -30, -30, -40, -40, -30, -30, -20,
    -10, -20, -20, -20, -20, -20, -20, -10,
    20, 20, 0, 0, 0, 0, 20, 20,
    20, 30, 10, 0, 0, 10, 30, 20,
  ],
];

// Flat signed evaluation table indexed by (piece << 6) | sq, White perspective.
const PST_FLAT = new Int32Array(16 * 64);
for (let t = 1; t <= 6; t++) {
  const tbl = PST_RAW[t];
  const v = VAL[t];
  for (let sq = 0; sq < 64; sq++) {
    PST_FLAT[(t << 6) | sq] = v + tbl[sq];
    PST_FLAT[((t | 8) << 6) | sq] = -(v + tbl[mirror(sq)]);
  }
}

// Precomputed step tables: knight jumps, king steps, and slider ray lengths.
const KNIGHT_DEST = new Int8Array(64 * 8);
const KNIGHT_CNT = new Uint8Array(64);
const KING_DEST = new Int8Array(64 * 8);
const KING_CNT = new Uint8Array(64);
// 8 ray directions: 0..3 orthogonal (N, S, W, E), 4..7 diagonal (NW, NE, SW, SE).
const RAY_DELTA = new Int8Array([-8, 8, -1, 1, -9, -7, 7, 9]);
const RAY_LEN = new Uint8Array(64 * 8);

for (let sq = 0; sq < 64; sq++) {
  const r = sq >> 3;
  const c = sq & 7;
  let kCnt = 0;
  for (let i = 0; i < 8; i++) {
    const nr = r + KNIGHT[i][0];
    const nc = c + KNIGHT[i][1];
    if (nr >= 0 && nr < 8 && nc >= 0 && nc < 8) {
      KNIGHT_DEST[(sq << 3) | kCnt++] = (nr << 3) | nc;
    }
  }
  KNIGHT_CNT[sq] = kCnt;

  let gCnt = 0;
  for (let i = 0; i < 8; i++) {
    const gr = r + KING_D[i][0];
    const gc = c + KING_D[i][1];
    if (gr >= 0 && gr < 8 && gc >= 0 && gc < 8) {
      KING_DEST[(sq << 3) | gCnt++] = (gr << 3) | gc;
    }
  }
  KING_CNT[sq] = gCnt;

  const base = sq << 3;
  RAY_LEN[base + 0] = r;                   // N (-8)
  RAY_LEN[base + 1] = 7 - r;               // S (+8)
  RAY_LEN[base + 2] = c;                   // W (-1)
  RAY_LEN[base + 3] = 7 - c;               // E (+1)
  RAY_LEN[base + 4] = r < c ? r : c;       // NW (-9)
  RAY_LEN[base + 5] = r < 7 - c ? r : 7 - c; // NE (-7)
  RAY_LEN[base + 6] = 7 - r < c ? 7 - r : c; // SW (+7)
  RAY_LEN[base + 7] = 7 - r < 7 - c ? 7 - r : 7 - c; // SE (+9)
}

// Castling rights mask per square (1=K, 2=Q, 4=k, 8=q).
const CASTLE_MASK = new Uint8Array(64).fill(15);
CASTLE_MASK[60] &= ~3;
CASTLE_MASK[63] &= ~1;
CASTLE_MASK[56] &= ~2;
CASTLE_MASK[4] &= ~12;
CASTLE_MASK[7] &= ~4;
CASTLE_MASK[0] &= ~8;

// Deterministic 64-bit (split lo/hi 32-bit) Zobrist tables (zero BigInt allocs).
const Z_PIECE_LO = new Uint32Array(16 * 64);
const Z_PIECE_HI = new Uint32Array(16 * 64);
const Z_CASTLE_LO = new Uint32Array(16);
const Z_CASTLE_HI = new Uint32Array(16);
const Z_EP_LO = new Uint32Array(65); // index = ep + 1 (0 => no ep => 0)
const Z_EP_HI = new Uint32Array(65);
let Z_TURN_LO = 0;
let Z_TURN_HI = 0;
{
  let seed = 0x9e3779b9;
  const next32 = () => {
    seed ^= seed << 13;
    seed ^= seed >>> 17;
    seed ^= seed << 5;
    return seed >>> 0;
  };
  for (let p = 1; p < 16; p++) {
    if ((p & 7) === 0 || (p & 7) > 6) continue;
    for (let sq = 0; sq < 64; sq++) {
      Z_PIECE_LO[(p << 6) | sq] = next32();
      Z_PIECE_HI[(p << 6) | sq] = next32();
    }
  }
  for (let i = 0; i < 16; i++) {
    Z_CASTLE_LO[i] = next32();
    Z_CASTLE_HI[i] = next32();
  }
  for (let i = 1; i < 65; i++) {
    Z_EP_LO[i] = next32();
    Z_EP_HI[i] = next32();
  }
  Z_TURN_LO = next32();
  Z_TURN_HI = next32();
}

// Move flags packed into bits 12..14 of 32-bit move integer:
// move = from | (to << 6) | (flag << 12)
const FL_NONE = 0;
const FL_PROMO = 1;
const FL_EP = 2;
const FL_DOUBLE = 3;
const FL_CASTLE_K = 4;
const FL_CASTLE_Q = 5;

// Transposition table (65536 slots, generation-tagged so every bestMove starts fresh).
const TT_BITS = 16;
const TT_SIZE = 1 << TT_BITS;
const TT_MASK = TT_SIZE - 1;
const TT_EXACT = 1;
const TT_LOWER = 2;
const TT_UPPER = 3;

const ttKeyLo = new Uint32Array(TT_SIZE);
const ttKeyHi = new Uint32Array(TT_SIZE);
const ttMove = new Int32Array(TT_SIZE);
const ttScore = new Int32Array(TT_SIZE);
const ttDepth = new Int8Array(TT_SIZE);
const ttFlag = new Uint8Array(TT_SIZE);
const ttGen = new Uint8Array(TT_SIZE);
let curGen = 0;

// Reusable search workspace (zero per-node heap allocations).
const MAX_PLY = 64;
const MAX_MOVES_PER_PLY = 256;
const sBoard = new Int8Array(64);
const moveBuf = new Int32Array(MAX_PLY * MAX_MOVES_PER_PLY);
const scoreBuf = new Int32Array(MAX_PLY * MAX_MOVES_PER_PLY);
const undoCap = new Int8Array(MAX_PLY);
const undoCastle = new Uint8Array(MAX_PLY);
const undoEp = new Int8Array(MAX_PLY);
const undoEval = new Int32Array(MAX_PLY);
const undoHLo = new Uint32Array(MAX_PLY);
const undoHHi = new Uint32Array(MAX_PLY);
const undoWKing = new Int8Array(MAX_PLY);
const undoBKing = new Int8Array(MAX_PLY);
const killer1 = new Int32Array(MAX_PLY);
const killer2 = new Int32Array(MAX_PLY);
const history = new Int32Array(16 * 64);

let sTurn = 0; // 0 = white, 8 = black
let sCastle = 0;
let sEp = -1;
let sEval = 0;
let sHLo = 0;
let sHHi = 0;
let sWKing = -1;
let sBKing = -1;

// Fast attack check on Int8Array `sBoard`. `byBit` is 0 (white) or 8 (black).
function isAttackedFast(sq, byBit) {
  const nPiece = WN | byBit;
  const kBase = sq << 3;
  for (let i = 0, cnt = KNIGHT_CNT[sq]; i < cnt; i++) {
    if (sBoard[KNIGHT_DEST[kBase + i]] === nPiece) return true;
  }
  const kPiece = WK | byBit;
  for (let i = 0, cnt = KING_CNT[sq]; i < cnt; i++) {
    if (sBoard[KING_DEST[kBase + i]] === kPiece) return true;
  }
  // Pawn attacks
  const r = sq >> 3;
  const c = sq & 7;
  if (byBit === 0) {
    if (r < 7) {
      const pr = (r + 1) << 3;
      if (c > 0 && sBoard[pr + c - 1] === WP) return true;
      if (c < 7 && sBoard[pr + c + 1] === WP) return true;
    }
  } else if (r > 0) {
    const pr = (r - 1) << 3;
    if (c > 0 && sBoard[pr + c - 1] === BP) return true;
    if (c < 7 && sBoard[pr + c + 1] === BP) return true;
  }
  // Orthogonal sliders (R, Q)
  const rPiece = WR | byBit;
  const qPiece = WQ | byBit;
  for (let d = 0; d < 4; d++) {
    let steps = RAY_LEN[kBase + d];
    const delta = RAY_DELTA[d];
    let t = sq;
    while (steps-- > 0) {
      t += delta;
      const p = sBoard[t];
      if (p !== 0) {
        if (p === rPiece || p === qPiece) return true;
        break;
      }
    }
  }
  // Diagonal sliders (B, Q)
  const bPiece = WB | byBit;
  for (let d = 4; d < 8; d++) {
    let steps = RAY_LEN[kBase + d];
    const delta = RAY_DELTA[d];
    let t = sq;
    while (steps-- > 0) {
      t += delta;
      const p = sBoard[t];
      if (p !== 0) {
        if (p === bPiece || p === qPiece) return true;
        break;
      }
    }
  }
  return false;
}

function loadPosition(state) {
  sEval = 0;
  sHLo = 0;
  sHHi = 0;
  sWKing = -1;
  sBKing = -1;
  const board = state.board;
  for (let sq = 0; sq < 64; sq++) {
    const ch = board[sq];
    const p = ch ? CHAR_TO_PIECE[ch] : EMPTY;
    sBoard[sq] = p;
    if (p !== EMPTY) {
      const idxP = (p << 6) | sq;
      sEval += PST_FLAT[idxP];
      sHLo = (sHLo ^ Z_PIECE_LO[idxP]) >>> 0;
      sHHi = (sHHi ^ Z_PIECE_HI[idxP]) >>> 0;
      if (p === WK) sWKing = sq;
      else if (p === BK) sBKing = sq;
    }
  }
  sTurn = state.turn === 'w' ? 0 : 8;
  if (sTurn === 8) {
    sHLo = (sHLo ^ Z_TURN_LO) >>> 0;
    sHHi = (sHHi ^ Z_TURN_HI) >>> 0;
  }
  const cst = state.castling;
  sCastle = (cst.K ? 1 : 0) | (cst.Q ? 2 : 0) | (cst.k ? 4 : 0) | (cst.q ? 8 : 0);
  sHLo = (sHLo ^ Z_CASTLE_LO[sCastle]) >>> 0;
  sHHi = (sHHi ^ Z_CASTLE_HI[sCastle]) >>> 0;
  sEp = state.ep == null ? -1 : state.ep;
  if (sEp >= 0) {
    sHLo = (sHLo ^ Z_EP_LO[sEp + 1]) >>> 0;
    sHHi = (sHHi ^ Z_EP_HI[sEp + 1]) >>> 0;
  }
}

// Generate all pseudo-legal moves for `sTurn` into moveBuf[base..end]. Returns end index.
function genPseudoFast(base) {
  let n = base;
  const side = sTurn;
  const opp = side ^ 8;
  const ep = sEp;

  for (let sq = 0; sq < 64; sq++) {
    const p = sBoard[sq];
    if (p === EMPTY || (p & 8) !== side) continue;
    const type = p & 7;

    if (type === 1) { // Pawn
      const r = sq >> 3;
      const c = sq & 7;
      if (side === 0) {
        const one = sq - 8;
        if (one >= 0 && sBoard[one] === EMPTY) {
          if (r === 1) {
            moveBuf[n++] = sq | (one << 6) | (FL_PROMO << 12);
          } else {
            moveBuf[n++] = sq | (one << 6);
            if (r === 6 && sBoard[sq - 16] === EMPTY) {
              moveBuf[n++] = sq | ((sq - 16) << 6) | (FL_DOUBLE << 12);
            }
          }
        }
        if (r > 0) {
          if (c > 0) {
            const t = sq - 9;
            const tp = sBoard[t];
            if (tp !== EMPTY && (tp & 8) === 8) {
              moveBuf[n++] = sq | (t << 6) | ((r === 1 ? FL_PROMO : FL_NONE) << 12);
            } else if (t === ep && tp === EMPTY) {
              moveBuf[n++] = sq | (t << 6) | (FL_EP << 12);
            }
          }
          if (c < 7) {
            const t = sq - 7;
            const tp = sBoard[t];
            if (tp !== EMPTY && (tp & 8) === 8) {
              moveBuf[n++] = sq | (t << 6) | ((r === 1 ? FL_PROMO : FL_NONE) << 12);
            } else if (t === ep && tp === EMPTY) {
              moveBuf[n++] = sq | (t << 6) | (FL_EP << 12);
            }
          }
        }
      } else {
        const one = sq + 8;
        if (one < 64 && sBoard[one] === EMPTY) {
          if (r === 6) {
            moveBuf[n++] = sq | (one << 6) | (FL_PROMO << 12);
          } else {
            moveBuf[n++] = sq | (one << 6);
            if (r === 1 && sBoard[sq + 16] === EMPTY) {
              moveBuf[n++] = sq | ((sq + 16) << 6) | (FL_DOUBLE << 12);
            }
          }
        }
        if (r < 7) {
          if (c > 0) {
            const t = sq + 7;
            const tp = sBoard[t];
            if (tp !== EMPTY && (tp & 8) === 0) {
              moveBuf[n++] = sq | (t << 6) | ((r === 6 ? FL_PROMO : FL_NONE) << 12);
            } else if (t === ep && tp === EMPTY) {
              moveBuf[n++] = sq | (t << 6) | (FL_EP << 12);
            }
          }
          if (c < 7) {
            const t = sq + 9;
            const tp = sBoard[t];
            if (tp !== EMPTY && (tp & 8) === 0) {
              moveBuf[n++] = sq | (t << 6) | ((r === 6 ? FL_PROMO : FL_NONE) << 12);
            } else if (t === ep && tp === EMPTY) {
              moveBuf[n++] = sq | (t << 6) | (FL_EP << 12);
            }
          }
        }
      }
    } else if (type === 2) { // Knight
      const kBase = sq << 3;
      for (let i = 0, cnt = KNIGHT_CNT[sq]; i < cnt; i++) {
        const t = KNIGHT_DEST[kBase + i];
        const tp = sBoard[t];
        if (tp === EMPTY || (tp & 8) === opp) moveBuf[n++] = sq | (t << 6);
      }
    } else if (type === 6) { // King
      const kBase = sq << 3;
      for (let i = 0, cnt = KING_CNT[sq]; i < cnt; i++) {
        const t = KING_DEST[kBase + i];
        const tp = sBoard[t];
        if (tp === EMPTY || (tp & 8) === opp) moveBuf[n++] = sq | (t << 6);
      }
      if (side === 0) {
        if (sq === 60) {
          if ((sCastle & 1) && sBoard[61] === EMPTY && sBoard[62] === EMPTY && sBoard[63] === WR
            && !isAttackedFast(60, 8) && !isAttackedFast(61, 8) && !isAttackedFast(62, 8)) {
            moveBuf[n++] = 60 | (62 << 6) | (FL_CASTLE_K << 12);
          }
          if ((sCastle & 2) && sBoard[59] === EMPTY && sBoard[58] === EMPTY && sBoard[57] === EMPTY && sBoard[56] === WR
            && !isAttackedFast(60, 8) && !isAttackedFast(59, 8) && !isAttackedFast(58, 8)) {
            moveBuf[n++] = 60 | (58 << 6) | (FL_CASTLE_Q << 12);
          }
        }
      } else if (sq === 4) {
        if ((sCastle & 4) && sBoard[5] === EMPTY && sBoard[6] === EMPTY && sBoard[7] === BR
          && !isAttackedFast(4, 0) && !isAttackedFast(5, 0) && !isAttackedFast(6, 0)) {
          moveBuf[n++] = 4 | (6 << 6) | (FL_CASTLE_K << 12);
        }
        if ((sCastle & 8) && sBoard[3] === EMPTY && sBoard[2] === EMPTY && sBoard[1] === EMPTY && sBoard[0] === BR
          && !isAttackedFast(4, 0) && !isAttackedFast(3, 0) && !isAttackedFast(2, 0)) {
          moveBuf[n++] = 4 | (2 << 6) | (FL_CASTLE_Q << 12);
        }
      }
    } else { // Sliders: B (3), R (4), Q (5)
      const dStart = type === 3 ? 4 : 0;
      const dEnd = type === 4 ? 4 : 8;
      const rBase = sq << 3;
      for (let d = dStart; d < dEnd; d++) {
        let steps = RAY_LEN[rBase + d];
        const delta = RAY_DELTA[d];
        let t = sq;
        while (steps-- > 0) {
          t += delta;
          const tp = sBoard[t];
          if (tp === EMPTY) {
            moveBuf[n++] = sq | (t << 6);
          } else {
            if ((tp & 8) === opp) moveBuf[n++] = sq | (t << 6);
            break;
          }
        }
      }
    }
  }
  return n;
}

// Make move in-place. Returns true if legal (own king not left in check).
// If illegal, caller MUST NOT call unmakeMove (this function rolls back itself).
function makeMoveFast(move, ply) {
  const from = move & 63;
  const to = (move >> 6) & 63;
  const flag = (move >> 12) & 7;
  const piece = sBoard[from];
  const captured = sBoard[to];
  const side = sTurn;

  undoCap[ply] = captured;
  undoCastle[ply] = sCastle;
  undoEp[ply] = sEp;
  undoEval[ply] = sEval;
  undoHLo[ply] = sHLo;
  undoHHi[ply] = sHHi;
  undoWKing[ply] = sWKing;
  undoBKing[ply] = sBKing;

  let hLo = sHLo;
  let hHi = sHHi;
  let ev = sEval;

  if (sEp >= 0) {
    hLo = (hLo ^ Z_EP_LO[sEp + 1]) >>> 0;
    hHi = (hHi ^ Z_EP_HI[sEp + 1]) >>> 0;
  }

  // Remove moving piece from `from`
  sBoard[from] = EMPTY;
  const fromIdx = (piece << 6) | from;
  ev -= PST_FLAT[fromIdx];
  hLo = (hLo ^ Z_PIECE_LO[fromIdx]) >>> 0;
  hHi = (hHi ^ Z_PIECE_HI[fromIdx]) >>> 0;

  // Remove captured piece at `to` (if any)
  if (captured !== EMPTY) {
    const capIdx = (captured << 6) | to;
    ev -= PST_FLAT[capIdx];
    hLo = (hLo ^ Z_PIECE_LO[capIdx]) >>> 0;
    hHi = (hHi ^ Z_PIECE_HI[capIdx]) >>> 0;
  }

  // En passant removes the pawn beside `from`
  if (flag === FL_EP) {
    const epCapSq = (from & 56) | (to & 7);
    const epPawn = sBoard[epCapSq];
    sBoard[epCapSq] = EMPTY;
    const epIdx = (epPawn << 6) | epCapSq;
    ev -= PST_FLAT[epIdx];
    hLo = (hLo ^ Z_PIECE_LO[epIdx]) >>> 0;
    hHi = (hHi ^ Z_PIECE_HI[epIdx]) >>> 0;
  }

  // Place moving (or promoted) piece at `to`
  const placed = flag === FL_PROMO ? (WQ | side) : piece;
  sBoard[to] = placed;
  const toIdx = (placed << 6) | to;
  ev += PST_FLAT[toIdx];
  hLo = (hLo ^ Z_PIECE_LO[toIdx]) >>> 0;
  hHi = (hHi ^ Z_PIECE_HI[toIdx]) >>> 0;

  // Update king square & castling rook
  if (piece === WK) sWKing = to;
  else if (piece === BK) sBKing = to;

  if (flag === FL_CASTLE_K) {
    const rFrom = from + 3;
    const rTo = from + 1;
    const rook = sBoard[rFrom];
    sBoard[rFrom] = EMPTY;
    sBoard[rTo] = rook;
    const rfIdx = (rook << 6) | rFrom;
    const rtIdx = (rook << 6) | rTo;
    ev += PST_FLAT[rtIdx] - PST_FLAT[rfIdx];
    hLo = (hLo ^ Z_PIECE_LO[rfIdx] ^ Z_PIECE_LO[rtIdx]) >>> 0;
    hHi = (hHi ^ Z_PIECE_HI[rfIdx] ^ Z_PIECE_HI[rtIdx]) >>> 0;
  } else if (flag === FL_CASTLE_Q) {
    const rFrom = from - 4;
    const rTo = from - 1;
    const rook = sBoard[rFrom];
    sBoard[rFrom] = EMPTY;
    sBoard[rTo] = rook;
    const rfIdx = (rook << 6) | rFrom;
    const rtIdx = (rook << 6) | rTo;
    ev += PST_FLAT[rtIdx] - PST_FLAT[rfIdx];
    hLo = (hLo ^ Z_PIECE_LO[rfIdx] ^ Z_PIECE_LO[rtIdx]) >>> 0;
    hHi = (hHi ^ Z_PIECE_HI[rfIdx] ^ Z_PIECE_HI[rtIdx]) >>> 0;
  }

  // Check legality: mover's own king must not be under attack.
  const ownKing = side === 0 ? sWKing : sBKing;
  if (ownKing >= 0 && isAttackedFast(ownKing, side ^ 8)) {
    // Roll back board mutations quickly
    sBoard[from] = piece;
    sBoard[to] = captured;
    if (flag === FL_EP) {
      sBoard[(from & 56) | (to & 7)] = WP | (side ^ 8);
    } else if (flag === FL_CASTLE_K) {
      sBoard[from + 3] = WR | side;
      sBoard[from + 1] = EMPTY;
    } else if (flag === FL_CASTLE_Q) {
      sBoard[from - 4] = WR | side;
      sBoard[from - 1] = EMPTY;
    }
    sWKing = undoWKing[ply];
    sBKing = undoBKing[ply];
    return false;
  }

  // Update castling rights
  let newCastle = sCastle & CASTLE_MASK[from] & CASTLE_MASK[to];
  if (piece === WK) newCastle &= ~3;
  else if (piece === BK) newCastle &= ~12;
  if (newCastle !== sCastle) {
    hLo = (hLo ^ Z_CASTLE_LO[sCastle] ^ Z_CASTLE_LO[newCastle]) >>> 0;
    hHi = (hHi ^ Z_CASTLE_HI[sCastle] ^ Z_CASTLE_HI[newCastle]) >>> 0;
    sCastle = newCastle;
  }

  // Update en passant square
  const newEp = flag === FL_DOUBLE ? ((from + to) >> 1) : -1;
  sEp = newEp;
  if (newEp >= 0) {
    hLo = (hLo ^ Z_EP_LO[newEp + 1]) >>> 0;
    hHi = (hHi ^ Z_EP_HI[newEp + 1]) >>> 0;
  }

  // Flip side to move
  sTurn = side ^ 8;
  sEval = ev;
  sHLo = (hLo ^ Z_TURN_LO) >>> 0;
  sHHi = (hHi ^ Z_TURN_HI) >>> 0;
  return true;
}

function unmakeMoveFast(move, ply) {
  const from = move & 63;
  const to = (move >> 6) & 63;
  const flag = (move >> 12) & 7;
  const prevSide = sTurn ^ 8;
  const placed = sBoard[to];
  const origPiece = flag === FL_PROMO ? (WP | prevSide) : placed;

  sBoard[from] = origPiece;
  sBoard[to] = undoCap[ply];
  if (flag === FL_EP) {
    sBoard[(from & 56) | (to & 7)] = WP | sTurn;
  } else if (flag === FL_CASTLE_K) {
    sBoard[from + 3] = WR | prevSide;
    sBoard[from + 1] = EMPTY;
  } else if (flag === FL_CASTLE_Q) {
    sBoard[from - 4] = WR | prevSide;
    sBoard[from - 1] = EMPTY;
  }

  sTurn = prevSide;
  sCastle = undoCastle[ply];
  sEp = undoEp[ply];
  sEval = undoEval[ply];
  sHLo = undoHLo[ply];
  sHHi = undoHHi[ply];
  sWKing = undoWKing[ply];
  sBKing = undoBKing[ply];
}

// Score moves for ordering: TT move first, then MVV-LVA captures & promotions, then killers.
function scoreMoves(base, end, ttBest, ply) {
  const k1 = killer1[ply];
  const k2 = killer2[ply];
  for (let i = base; i < end; i++) {
    const m = moveBuf[i];
    if (m === ttBest) {
      scoreBuf[i] = 1000000;
      continue;
    }
    const from = m & 63;
    const to = (m >> 6) & 63;
    const flag = (m >> 12) & 7;
    const victim = sBoard[to];
    let s = 0;
    if (victim !== EMPTY) {
      s = 10000 + VAL[victim & 7] * 10 - VAL[sBoard[from] & 7];
    } else if (flag === FL_EP) {
      s = 10000 + 1000 - 100;
    }
    if (flag === FL_PROMO) s += 9000;
    if (s === 0) {
      if (m === k1) s = 5000;
      else if (m === k2) s = 4000;
      else s = history[(sBoard[from] << 6) | to];
    }
    scoreBuf[i] = s;
  }
}

// Selection-sort step: swap highest-scoring move in [idx..end) into idx.
function pickBestMove(idx, end) {
  let bestI = idx;
  let bestS = scoreBuf[idx];
  for (let j = idx + 1; j < end; j++) {
    const sc = scoreBuf[j];
    if (sc > bestS) {
      bestS = sc;
      bestI = j;
    }
  }
  if (bestI !== idx) {
    const tm = moveBuf[idx]; moveBuf[idx] = moveBuf[bestI]; moveBuf[bestI] = tm;
    const ts = scoreBuf[idx]; scoreBuf[idx] = scoreBuf[bestI]; scoreBuf[bestI] = ts;
  }
}

// Negamax with alpha-beta, TT, and incremental O(1) leaf evaluation.
function searchFast(depth, ply, alpha, beta) {
  if (depth === 0) {
    return sTurn === 0 ? sEval : -sEval;
  }

  const origAlpha = alpha;
  const ttIdx = sHLo & TT_MASK;
  let ttBest = 0;
  if (ttGen[ttIdx] === curGen && ttKeyLo[ttIdx] === sHLo && ttKeyHi[ttIdx] === sHHi) {
    ttBest = ttMove[ttIdx];
    if (ttDepth[ttIdx] >= depth) {
      let sc = ttScore[ttIdx];
      if (sc > MATE_BOUND) sc -= ply;
      else if (sc < -MATE_BOUND) sc += ply;
      const fl = ttFlag[ttIdx];
      if (fl === TT_EXACT) return sc;
      if (fl === TT_LOWER && sc > alpha) alpha = sc;
      else if (fl === TT_UPPER && sc < beta) beta = sc;
      if (alpha >= beta) return sc;
    }
  }

  const base = ply * MAX_MOVES_PER_PLY;
  const end = genPseudoFast(base);
  scoreMoves(base, end, ttBest, ply);

  let best = -20000000;
  let bestMoveFound = 0;
  let legalCount = 0;

  for (let i = base; i < end; i++) {
    pickBestMove(i, end);
    const m = moveBuf[i];
    if (!makeMoveFast(m, ply)) continue;
    legalCount++;
    let val;
    if (legalCount === 1) {
      val = -searchFast(depth - 1, ply + 1, -beta, -alpha);
    } else {
      val = -searchFast(depth - 1, ply + 1, -alpha - 1, -alpha);
      if (val > alpha && val < beta) {
        val = -searchFast(depth - 1, ply + 1, -beta, -alpha);
      }
    }
    unmakeMoveFast(m, ply);

    if (val > best) {
      best = val;
      bestMoveFound = m;
    }
    if (val > alpha) {
      alpha = val;
      if (alpha >= beta) {
        // Record non-capture killer and history heuristic
        const toSq = (m >> 6) & 63;
        if (sBoard[toSq] === EMPTY && ((m >> 12) & 7) !== FL_EP) {
          if (killer1[ply] !== m) {
            killer2[ply] = killer1[ply];
            killer1[ply] = m;
          }
          const hIdx = (sBoard[m & 63] << 6) | toSq;
          const nv = history[hIdx] + depth * depth;
          history[hIdx] = nv > 3500 ? 3500 : nv;
        }
        break;
      }
    }
  }

  if (legalCount === 0) {
    const ownKing = sTurn === 0 ? sWKing : sBKing;
    const checked = ownKing >= 0 && isAttackedFast(ownKing, sTurn ^ 8);
    return checked ? -(MATE - ply) : 0;
  }

  // Store in transposition table
  let storeScore = best;
  if (storeScore > MATE_BOUND) storeScore += ply;
  else if (storeScore < -MATE_BOUND) storeScore -= ply;

  ttKeyLo[ttIdx] = sHLo;
  ttKeyHi[ttIdx] = sHHi;
  ttMove[ttIdx] = bestMoveFound;
  ttScore[ttIdx] = storeScore;
  ttDepth[ttIdx] = depth;
  ttFlag[ttIdx] = best <= origAlpha ? TT_UPPER : best >= beta ? TT_LOWER : TT_EXACT;
  ttGen[ttIdx] = curGen;

  return best;
}

function decodeMove(m) {
  const from = m & 63;
  const to = (m >> 6) & 63;
  const flag = (m >> 12) & 7;
  return flag === FL_PROMO ? { from, to, promo: 'q' } : { from, to };
}

/// Best move for the side to move via alpha-beta (default depth 3), as
/// { from, to, promo? }, or null when there is no legal move.
export function bestMove(state, depth = 3) {
  loadPosition(state);

  curGen = (curGen + 1) & 0xff;
  if (curGen === 0) {
    ttGen.fill(0);
    curGen = 1;
  }
  killer1.fill(0);
  killer2.fill(0);
  history.fill(0);

  const end = genPseudoFast(0);
  // Filter to legal root moves once
  let nLegal = 0;
  for (let i = 0; i < end; i++) {
    const m = moveBuf[i];
    if (makeMoveFast(m, 0)) {
      unmakeMoveFast(m, 0);
      moveBuf[nLegal++] = m;
    }
  }
  if (nLegal === 0) return null;
  if (nLegal === 1) return decodeMove(moveBuf[0]);

  const maxDepth = depth < 1 ? 1 : depth > MAX_PLY - 2 ? MAX_PLY - 2 : depth;
  let bestRootMove = moveBuf[0];

  // Iterative deepening populates the TT so deeper plies search the PV first.
  for (let d = 1; d <= maxDepth; d++) {
    scoreMoves(0, nLegal, bestRootMove, 0);
    let alpha = -20000000;
    let bestV = -20000000;
    let iterBest = moveBuf[0];

    for (let i = 0; i < nLegal; i++) {
      pickBestMove(i, nLegal);
      const m = moveBuf[i];
      makeMoveFast(m, 0);
      const v = -searchFast(d - 1, 1, -20000000, -alpha);
      unmakeMoveFast(m, 0);

      if (v > bestV) {
        bestV = v;
        iterBest = m;
      }
      if (v > alpha) alpha = v;
    }
    bestRootMove = iterBest;
    if (bestV > MATE_BOUND) break; // forced mate found
  }

  return decodeMove(bestRootMove);
}
