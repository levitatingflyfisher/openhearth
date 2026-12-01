/* Starloom - Astronomical Sky Dome, Interactive Constellation Loom & Pocket Atlas */
(function () {
 'use strict';
 const Catalog = window.StarloomCatalog;
 const Audio = window.StarloomAudio;
 const STARS = Catalog.STARS;
 const STAR_MAP = Catalog.STAR_MAP;
 const CONSTELLATIONS = Catalog.CONSTELLATIONS;
 const MILKY_WAY = Catalog.MILKY_WAY_SPLINE;
 const STORAGE_KEY = 'starloom_v1_state';
 const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
 const MONTH_NAMES = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December'
 ];
 const DEFAULT_LAT = 40.5; /* Northern mid-latitude default (Utah / US highway sky) */
 /* Persistent state */
 const state = {
  mode: 'weave', /* 'weave' | 'explore' */
  conIndex: 0,
  wovenSet: {}, /* { constellationId: true } */
  redVision: false,
  muted: false,
  showNames: true,
  showLines: true,
  showArt: true,
  /* Explore sky clock */
  month: new Date().getMonth() + 1,
  nightOffsetHours: 4.0, /* 0 = 18:00, 4 = 22:00, 12 = 06:00 */
  domeRotationDeg: 0,
  /* Weave interaction */
  linkedEdges: {}, /* { 'a|b': true } for current constellation */
  selectedStarId: null,
  dragging: false,
  pointerX: 0,
  pointerY: 0,
  hintEdgeKey: null,
  hintTimer: 0,
  bloomProgress: 0, /* 0..1 completion animation */
  justCompletedAt: 0,
  pulseEffects: [], /* { a, b, t } */
  /* Explore interaction */
  exploreSelectedStar: null,
  exploreDragStartX: 0,
  exploreDragStartRot: 0,
  exploreDragging: false,
  exploreMoved: false
 };
 /* Background faint dust stars (deterministic PRNG, zero runtime allocation) */
 const DUST_STARS = (function () {
  let seed = 42197;
  function rand() {
   seed = (seed * 1664525 + 1013904223) >>> 0;
   return seed / 4294967296;
  }
  const list = [];
  for (let i = 0; i < 240; i++) {
   const ra = rand() * 24;
   const u = rand() * 1.82 - 0.82;
   const dec = Math.asin(Math.max(-1, Math.min(1, u))) * (180 / Math.PI);
   list.push({
    ra: ra,
    dec: dec,
    r: 0.55 + rand() * 0.9,
    alpha: 0.16 + rand() * 0.34,
    phase: rand() * Math.PI * 2
   });
  }
  return list;
 })();
 /* DOM refs */
 const el = {
  canvas: document.getElementById('sky-canvas'),
  wovenCount: document.getElementById('woven-count'),
  btnModeWeave: document.getElementById('btn-mode-weave'),
  btnModeExplore: document.getElementById('btn-mode-explore'),
  btnSound: document.getElementById('btn-sound'),
  btnRedVision: document.getElementById('btn-red-vision'),
  btnJournal: document.getElementById('btn-journal'),
  weaveHud: document.getElementById('weave-hud'),
  exploreHud: document.getElementById('explore-hud'),
  weaveDock: document.getElementById('weave-dock'),
  exploreDock: document.getElementById('explore-dock'),
  btnPrevCon: document.getElementById('btn-prev-con'),
  btnNextCon: document.getElementById('btn-next-con'),
  conSeasonTag: document.getElementById('con-season-tag'),
  conName: document.getElementById('con-name'),
  conSubtitle: document.getElementById('con-subtitle'),
  weaveStatus: document.getElementById('weave-status'),
  btnHint: document.getElementById('btn-hint'),
  btnResetCon: document.getElementById('btn-reset-con'),
  btnOpenStory: document.getElementById('btn-open-story'),
  conStrip: document.getElementById('con-strip'),
  sliderTime: document.getElementById('slider-time'),
  sliderMonth: document.getElementById('slider-month'),
  valTime: document.getElementById('val-time'),
  valMonth: document.getElementById('val-month'),
  skyDateLabel: document.getElementById('sky-date-label'),
  skyTimeLabel: document.getElementById('sky-time-label'),
  starInfoPill: document.getElementById('star-info-pill'),
  infoStarName: document.getElementById('info-star-name'),
  infoStarMeta: document.getElementById('info-star-meta'),
  btnInfoWeave: document.getElementById('btn-info-weave'),
  toggleNames: document.getElementById('toggle-names'),
  toggleLines: document.getElementById('toggle-lines'),
  toggleArt: document.getElementById('toggle-art'),
  toggleRedDock: document.getElementById('toggle-red-dock'),
  storySheet: document.getElementById('story-sheet'),
  storyBackdrop: document.getElementById('story-backdrop'),
  btnCloseStory: document.getElementById('btn-close-story'),
  storyKicker: document.getElementById('story-kicker'),
  storyTitle: document.getElementById('story-title'),
  storyLatin: document.getElementById('story-latin'),
  factStar: document.getElementById('fact-star'),
  factTemp: document.getElementById('fact-temp'),
  factDistance: document.getElementById('fact-distance'),
  factMag: document.getElementById('fact-mag'),
  storyHop: document.getElementById('story-hop'),
  storyMyth: document.getElementById('story-myth'),
  btnStoryExplore: document.getElementById('btn-story-explore'),
  btnStoryNext: document.getElementById('btn-story-next'),
  journalSheet: document.getElementById('journal-sheet'),
  journalBackdrop: document.getElementById('journal-backdrop'),
  btnCloseJournal: document.getElementById('btn-close-journal'),
  journalSummary: document.getElementById('journal-summary'),
  journalGrid: document.getElementById('journal-grid')
 };
 const ctx = el.canvas.getContext('2d');
 let viewW = 390;
 let viewH = 700;
 let dpr = 1;
 let screenStars = []; /* cached projected star positions for hit-testing */
 /* Helpers */
 function edgeKey(a, b) {
  return a < b ? a + '|' + b : b + '|' + a;
 }
 function currentCon() {
  return CONSTELLATIONS[state.conIndex];
 }
 function loadStorage() {
  try {
   const raw = window.localStorage.getItem(STORAGE_KEY);
   if (!raw) return;
   const saved = JSON.parse(raw);
   if (saved && typeof saved === 'object') {
    if (saved.wovenSet && typeof saved.wovenSet === 'object') {
     state.wovenSet = saved.wovenSet;
    }
    if (typeof saved.redVision === 'boolean') state.redVision = saved.redVision;
    if (typeof saved.muted === 'boolean') state.muted = saved.muted;
    if (typeof saved.showNames === 'boolean') state.showNames = saved.showNames;
    if (typeof saved.showLines === 'boolean') state.showLines = saved.showLines;
    if (typeof saved.showArt === 'boolean') state.showArt = saved.showArt;
   }
  } catch (_e) {
   /* ignore storage access errors */
  }
 }
 function saveStorage() {
  try {
   window.localStorage.setItem(STORAGE_KEY, JSON.stringify({
    wovenSet: state.wovenSet,
    redVision: state.redVision,
    muted: state.muted,
    showNames: state.showNames,
    showLines: state.showLines,
    showArt: state.showArt
   }));
  } catch (_e) {
   /* ignore storage access errors */
  }
 }
 /* B-V color index to starlight RGB */
 function starRgb(bv, redMode) {
  if (redMode) {
   if (bv > 1.2) return [255, 84, 70];
   if (bv > 0.4) return [245, 110, 96];
   return [255, 145, 134];
  }
  if (bv < -0.1) return [176, 212, 255];
  if (bv < 0.15) return [236, 243, 255];
  if (bv < 0.55) return [255, 247, 224];
  if (bv < 1.1) return [255, 222, 168];
  return [255, 174, 118];
 }
 /* Convert Equatorial (ra hours, dec deg) to 3D unit vector */
 function eqToVec(raH, decD) {
  const ra = raH * (Math.PI / 12);
  const dec = decD * (Math.PI / 180);
  const cd = Math.cos(dec);
  return [cd * Math.cos(ra), cd * Math.sin(ra), Math.sin(dec)];
 }
 /* Compute tangent-plane frame for a constellation (North up, East left as seen looking up) */
 function computeConFrame(con) {
  const ids = {};
  con.edges.forEach(function (e) {
   ids[e[0]] = true;
   ids[e[1]] = true;
  });
  const list = Object.keys(ids).map(function (id) { return STAR_MAP[id]; }).filter(Boolean);
  let sx = 0, sy = 0, sz = 0;
  list.forEach(function (st) {
   const v = eqToVec(st.ra, st.dec);
   sx += v[0]; sy += v[1]; sz += v[2];
  });
  const norm = Math.hypot(sx, sy, sz) || 1;
  const c = [sx / norm, sy / norm, sz / norm];
  /* North tangent vector: projection of (0,0,1) perpendicular to c */
  let nx = -c[2] * c[0];
  let ny = -c[2] * c[1];
  let nz = 1 - c[2] * c[2];
  let nn = Math.hypot(nx, ny, nz);
  if (nn < 1e-4) {
   nx = 1; ny = 0; nz = 0; nn = 1;
  }
  const north = [nx / nn, ny / nn, nz / nn];
  /* West tangent vector (right on sky chart when looking up): north x c */
  const right = [
   north[1] * c[2] - north[2] * c[1],
   north[2] * c[0] - north[0] * c[2],
   north[0] * c[1] - north[1] * c[0]
  ];
  /* Project constellation stars to find bounding radius */
  let minX = Infinity, maxX = -Infinity, minY = Infinity, maxY = -Infinity;
  list.forEach(function (st) {
   const p = projectTangent(st.ra, st.dec, c, right, north);
   if (p) {
    if (p.u < minX) minX = p.u;
    if (p.u > maxX) maxX = p.u;
    if (p.v < minY) minY = p.v;
    if (p.v > maxY) maxY = p.v;
   }
  });
  return {
   center: c,
   right: right,
   north: north,
   midU: (minX + maxX) * 0.5,
   midV: (minY + maxY) * 0.5,
   spanU: Math.max(0.14, maxX - minX),
   spanV: Math.max(0.14, maxY - minY),
   starIds: ids
  };
 }
 function projectTangent(raH, decD, center, right, north) {
  const v = eqToVec(raH, decD);
  const dot = v[0] * center[0] + v[1] * center[1] + v[2] * center[2];
  if (dot <= 0.08) return null;
  const u = (v[0] * right[0] + v[1] * right[1] + v[2] * right[2]) / dot;
  const w = (v[0] * north[0] + v[1] * north[1] + v[2] * north[2]) / dot;
  return { u: u, v: w, dot: dot };
 }
 /* Local Sidereal Time (hours) for given month (1..12) and local hour (0..24) */
 function computeLST(month, localHour) {
  /* Vernal equinox (~Mar 21, day 80) has Sun at RA 0h, so LST = 12h at local midnight */
  const dayOfYear = (month - 1) * 30.44 + 15;
  const daysSinceVernal = dayOfYear - 80;
  const lstAtMidnight = (12 + daysSinceVernal * (24 / 365.25)) % 24;
  let lst = (lstAtMidnight + localHour) % 24;
  if (lst < 0) lst += 24;
  return lst;
 }
 /* Project Equatorial (raH, decD) to Azimuthal Equidistant Sky Dome */
 function projectDome(raH, decD, lstHours, latDeg, rotDeg, cx, cy, radius) {
  const ha = (lstHours - raH) * (Math.PI / 12);
  const dec = decD * (Math.PI / 180);
  const lat = latDeg * (Math.PI / 180);
  const sinAlt = Math.sin(dec) * Math.sin(lat) + Math.cos(dec) * Math.cos(lat) * Math.cos(ha);
  const alt = Math.asin(Math.max(-1, Math.min(1, sinAlt)));
  if (alt < -0.06) return null;
  const cosAlt = Math.cos(alt) || 1e-6;
  const sinAz = (-Math.cos(dec) * Math.sin(ha)) / cosAlt;
  const cosAz = (Math.sin(dec) - Math.sin(lat) * sinAlt) / (Math.cos(lat) * cosAlt);
  const az = Math.atan2(sinAz, cosAz) + (rotDeg * Math.PI / 180);
  const r = radius * ((Math.PI / 2 - alt) / (Math.PI / 2));
  /* Sky map looking UP: North is top, East is left, West is right */
  const x = cx - r * Math.sin(az);
  const y = cy - r * Math.cos(az);
  return { x: x, y: y, alt: alt, r: r };
 }
 /* Select a constellation in Weave mode */
 function selectConstellation(idx, keepWovenState) {
  state.conIndex = (idx + CONSTELLATIONS.length) % CONSTELLATIONS.length;
  const con = currentCon();
  state.linkedEdges = {};
  state.selectedStarId = null;
  state.dragging = false;
  state.hintEdgeKey = null;
  state.hintTimer = 0;
  if (keepWovenState && state.wovenSet[con.id]) {
   con.edges.forEach(function (e) {
    state.linkedEdges[edgeKey(e[0], e[1])] = true;
   });
   state.bloomProgress = 1;
  } else {
   state.bloomProgress = 0;
  }
  updateWeaveHud();
  renderStrip();
 }
 function countLinkedEdges(con) {
  let n = 0;
  con.edges.forEach(function (e) {
   if (state.linkedEdges[edgeKey(e[0], e[1])]) n++;
  });
  return n;
 }
 function updateWovenCounter() {
  const count = Object.keys(state.wovenSet).filter(function (k) { return state.wovenSet[k]; }).length;
  el.wovenCount.textContent = count + ' / ' + CONSTELLATIONS.length + ' woven';
  el.journalSummary.textContent = count + ' of ' + CONSTELLATIONS.length + ' constellations woven';
 }
 function updateWeaveHud() {
  const con = currentCon();
  const done = countLinkedEdges(con);
  const total = con.edges.length;
  el.conSeasonTag.textContent = con.season;
  el.conName.textContent = con.name;
  el.conSubtitle.textContent = con.meaning;
  if (done >= total) {
   el.weaveStatus.textContent = 'Constellation woven! Tap Campfire Story to read its lore.';
   el.weaveStatus.classList.add('is-complete');
  } else if (state.selectedStarId && STAR_MAP[state.selectedStarId]) {
   el.weaveStatus.textContent = 'Thread anchored on ' + STAR_MAP[state.selectedStarId].name + ' (' + done + ' / ' + total + ')';
   el.weaveStatus.classList.remove('is-complete');
  } else {
   el.weaveStatus.textContent = 'Tap or drag star to star to weave golden threads (' + done + ' / ' + total + ')';
   el.weaveStatus.classList.remove('is-complete');
  }
  updateWovenCounter();
 }
 function renderStrip() {
  el.conStrip.innerHTML = '';
  CONSTELLATIONS.forEach(function (con, i) {
   const btn = document.createElement('button');
   btn.type = 'button';
   btn.className = 'con-chip' +
    (i === state.conIndex ? ' is-current' : '') +
    (state.wovenSet[con.id] ? ' is-woven' : '');
   btn.setAttribute('role', 'option');
   btn.setAttribute('aria-selected', i === state.conIndex ? 'true' : 'false');
   const starMark = document.createElement('span');
   starMark.className = 'chip-star';
   starMark.textContent = state.wovenSet[con.id] ? '\u2605' : '\u2727';
   const label = document.createElement('span');
   label.textContent = con.name;
   btn.appendChild(starMark);
   btn.appendChild(label);
   btn.addEventListener('click', function () {
    Audio.playSelect();
    selectConstellation(i, true);
   });
   el.conStrip.appendChild(btn);
  });
  const activeChip = el.conStrip.children[state.conIndex];
  if (activeChip && activeChip.scrollIntoView) {
   activeChip.scrollIntoView({ behavior: 'smooth', inline: 'center', block: 'nearest' });
  }
 }
 /* Attempt to link starA and starB in active constellation */
 function tryLinkStars(idA, idB) {
  if (!idA || !idB || idA === idB) return false;
  const con = currentCon();
  const key = edgeKey(idA, idB);
  const isValidEdge = con.edges.some(function (e) {
   return edgeKey(e[0], e[1]) === key;
  });
  if (!isValidEdge) {
   return false;
  }
  if (state.linkedEdges[key]) {
   return false;
  }
  state.linkedEdges[key] = true;
  state.hintEdgeKey = null;
  const done = countLinkedEdges(con);
  state.pulseEffects.push({ a: idA, b: idB, t: 0 });
  if (done >= con.edges.length) {
   state.wovenSet[con.id] = true;
   state.justCompletedAt = performance.now();
   saveStorage();
   Audio.playComplete();
   renderStrip();
  } else {
   Audio.playLink(done - 1);
  }
  updateWeaveHud();
  return true;
 }
 function showHint() {
  const con = currentCon();
  const remaining = con.edges.filter(function (e) {
   return !state.linkedEdges[edgeKey(e[0], e[1])];
  });
  if (remaining.length === 0) {
   openStorySheet(con);
   return;
  }
  const nextEdge = remaining[0];
  state.hintEdgeKey = edgeKey(nextEdge[0], nextEdge[1]);
  state.hintTimer = 3.2;
  state.selectedStarId = nextEdge[0];
  Audio.playSelect();
  updateWeaveHud();
 }
 /* Story Sheet & Journal Sheet */
 function openStorySheet(con) {
  const target = con || currentCon();
  el.storyKicker.textContent = state.wovenSet[target.id] ? 'Constellation Woven' : 'Field Guide Preview';
  el.storyTitle.textContent = target.name;
  el.storyLatin.textContent = target.meaning + ' \u00B7 Best in ' + target.bestMonth;
  el.factStar.textContent = target.brightest.name;
  el.factTemp.textContent = target.brightest.color + ' \u00B7 ' + target.brightest.temp;
  el.factDistance.textContent = target.brightest.ly;
  el.factMag.textContent = 'Apparent mag ' + target.brightest.mag;
  el.storyHop.textContent = target.hop;
  el.storyMyth.textContent = target.myth;
  el.storySheet.classList.remove('is-hidden');
 }
 function closeStorySheet() {
  el.storySheet.classList.add('is-hidden');
 }
 function openJournalSheet() {
  updateWovenCounter();
  el.journalGrid.innerHTML = '';
  CONSTELLATIONS.forEach(function (con, idx) {
   const done = Boolean(state.wovenSet[con.id]);
   const card = document.createElement('button');
   card.type = 'button';
   card.className = 'journal-item' + (done ? ' is-woven' : '');
   const top = document.createElement('div');
   top.className = 'journal-item-top';
   const title = document.createElement('strong');
   title.textContent = con.name;
   const badge = document.createElement('span');
   badge.className = 'journal-badge';
   badge.textContent = done ? '\u2605 Woven' : con.bestMonth;
   top.appendChild(title);
   top.appendChild(badge);
   const sub = document.createElement('span');
   sub.textContent = con.meaning + ' (' + con.brightest.name + ')';
   card.appendChild(top);
   card.appendChild(sub);
   card.addEventListener('click', function () {
    closeJournalSheet();
    setMode('weave');
    selectConstellation(idx, true);
    if (done) openStorySheet(con);
   });
   el.journalGrid.appendChild(card);
  });
  el.journalSheet.classList.remove('is-hidden');
 }
 function closeJournalSheet() {
  el.journalSheet.classList.add('is-hidden');
 }
 /* Mode & Visual Toggles */
 function setMode(mode) {
  state.mode = mode;
  const isWeave = mode === 'weave';
  el.btnModeWeave.classList.toggle('is-active', isWeave);
  el.btnModeWeave.setAttribute('aria-pressed', isWeave ? 'true' : 'false');
  el.btnModeExplore.classList.toggle('is-active', !isWeave);
  el.btnModeExplore.setAttribute('aria-pressed', !isWeave ? 'true' : 'false');
  el.weaveHud.classList.toggle('is-hidden', !isWeave);
  el.weaveDock.classList.toggle('is-hidden', !isWeave);
  el.exploreHud.classList.toggle('is-hidden', isWeave);
  el.exploreDock.classList.toggle('is-hidden', isWeave);
  el.starInfoPill.classList.add('is-hidden');
 }
 function applyRedVision() {
  document.body.classList.toggle('red-vision', state.redVision);
  el.btnRedVision.classList.toggle('is-active', state.redVision);
  el.btnRedVision.setAttribute('aria-pressed', state.redVision ? 'true' : 'false');
  el.toggleRedDock.classList.toggle('is-on', state.redVision);
  el.toggleRedDock.setAttribute('aria-pressed', state.redVision ? 'true' : 'false');
  const metaTheme = document.querySelector('meta[name="theme-color"]');
  if (metaTheme) metaTheme.setAttribute('content', state.redVision ? '#070102' : '#060a16');
 }
 function applySoundUI() {
  Audio.setMuted(state.muted);
  el.btnSound.classList.toggle('is-muted', state.muted);
  el.btnSound.setAttribute('aria-pressed', state.muted ? 'false' : 'true');
 }
 function formatClock(offsetHours) {
  const h24 = (18 + offsetHours) % 24;
  const wholeH = Math.floor(h24);
  const mins = Math.round((h24 - wholeH) * 60);
  const mm = mins < 10 ? '0' + mins : String(mins);
  const hh24 = wholeH < 10 ? '0' + wholeH : String(wholeH);
  const ampm = wholeH >= 12 ? 'PM' : 'AM';
  const h12 = wholeH % 12 === 0 ? 12 : wholeH % 12;
  return {
   short24: hh24 + ':' + mm,
   nice12: h12 + ':' + mm + ' ' + ampm,
   hourDecimal: h24
  };
 }
 function updateExploreLabels() {
  const clk = formatClock(state.nightOffsetHours);
  el.valTime.textContent = clk.short24;
  el.valMonth.textContent = MONTHS[state.month - 1];
  el.skyDateLabel.textContent = MONTH_NAMES[state.month - 1] + ' Sky';
  el.skyTimeLabel.textContent = clk.nice12;
 }
 /* Canvas Resize */
 function resizeCanvas() {
  const rect = el.canvas.getBoundingClientRect();
  viewW = Math.max(280, rect.width);
  viewH = Math.max(300, rect.height);
  dpr = Math.min(window.devicePixelRatio || 1, 2);
  el.canvas.width = Math.round(viewW * dpr);
  el.canvas.height = Math.round(viewH * dpr);
 }
 /* Draw a twinkling star with warm halo */
 function drawStarPoint(x, y, mag, bv, twinkle, isActive, isSelected) {
  const rgb = starRgb(bv, state.redVision);
  const baseR = Math.max(1.4, (4.3 - mag * 0.72));
  const r = (isActive ? Math.max(3.6, baseR * 1.15) : baseR * 0.78) * (0.94 + 0.08 * twinkle);
  /* Outer glow */
  const glowR = r * (isSelected ? 5.2 : isActive ? 3.8 : 2.5);
  const grad = ctx.createRadialGradient(x, y, 0, x, y, glowR);
  grad.addColorStop(0, 'rgba(' + rgb[0] + ',' + rgb[1] + ',' + rgb[2] + ',' + (isActive ? 0.92 : 0.65) + ')');
  grad.addColorStop(0.35, 'rgba(' + rgb[0] + ',' + rgb[1] + ',' + rgb[2] + ',' + (isActive ? 0.28 : 0.14) + ')');
  grad.addColorStop(1, 'rgba(' + rgb[0] + ',' + rgb[1] + ',' + rgb[2] + ',0)');
  ctx.fillStyle = grad;
  ctx.beginPath();
  ctx.arc(x, y, glowR, 0, Math.PI * 2);
  ctx.fill();
  /* Crisp bright core */
  ctx.fillStyle = state.redVision ? '#ffb0a8' : '#ffffff';
  ctx.beginPath();
  ctx.arc(x, y, Math.max(1.2, r * 0.58), 0, Math.PI * 2);
  ctx.fill();
  /* Diffraction spikes for bright or active stars */
  if (isActive || mag < 1.2) {
   const spike = r * (isActive ? 2.6 : 2.0);
   ctx.strokeStyle = 'rgba(' + rgb[0] + ',' + rgb[1] + ',' + rgb[2] + ',0.38)';
   ctx.lineWidth = 0.8;
   ctx.beginPath();
   ctx.moveTo(x - spike, y);
   ctx.lineTo(x + spike, y);
   ctx.moveTo(x, y - spike);
   ctx.lineTo(x, y + spike);
   ctx.stroke();
  }
  /* Interactive gold selection halo */
  if (isSelected) {
   ctx.strokeStyle = state.redVision ? 'rgba(255, 110, 96, 0.9)' : 'rgba(250, 227, 168, 0.92)';
   ctx.lineWidth = 1.6;
   ctx.beginPath();
   ctx.arc(x, y, Math.max(13, r * 2.5), 0, Math.PI * 2);
   ctx.stroke();
  }
 }
 /* Render Weave (Puzzle) Mode */
 function renderWeave(nowSec, dt) {
  const con = currentCon();
  const frame = computeConFrame(con);
  /* Safe framing box avoiding top HUD and bottom dock */
  const topPad = viewW < 600 ? 114 : 118;
  const bottomPad = viewW < 600 ? 128 : 136;
  const sidePad = Math.max(36, viewW * 0.1);
  const boxW = Math.max(180, viewW - sidePad * 2);
  const boxH = Math.max(180, viewH - topPad - bottomPad);
  const scale = Math.min(boxW / frame.spanU, boxH / frame.spanV) * 0.78;
  const centerX = viewW * 0.5;
  const centerY = topPad + boxH * 0.5;
  function toScreen(raH, decD) {
   const p = projectTangent(raH, decD, frame.center, frame.right, frame.north);
   if (!p) return null;
   return {
    x: centerX + (p.u - frame.midU) * scale,
    y: centerY - (p.v - frame.midV) * scale
   };
  }
  /* Subtle astrolabe brass-ink rings behind the puzzle */
  const ringR = Math.min(boxW, boxH) * 0.52;
  ctx.save();
  ctx.strokeStyle = state.redVision ? 'rgba(230, 69, 58, 0.14)' : 'rgba(232, 194, 114, 0.12)';
  ctx.lineWidth = 1;
  ctx.beginPath();
  ctx.arc(centerX, centerY, ringR, 0, Math.PI * 2);
  ctx.stroke();
  ctx.setLineDash([3, 7]);
  ctx.beginPath();
  ctx.arc(centerX, centerY, ringR * 0.72, 0, Math.PI * 2);
  ctx.stroke();
  ctx.setLineDash([]);
  ctx.restore();
  /* Background dust stars in tangent view */
  for (let i = 0; i < DUST_STARS.length; i++) {
   const ds = DUST_STARS[i];
   const pt = toScreen(ds.ra, ds.dec);
   if (!pt || pt.x < -10 || pt.x > viewW + 10 || pt.y < -10 || pt.y > viewH + 10) continue;
   const tw = 0.65 + 0.35 * Math.sin(nowSec * 1.4 + ds.phase);
   ctx.fillStyle = state.redVision
    ? 'rgba(230, 82, 74,' + (ds.alpha * tw).toFixed(3) + ')'
    : 'rgba(218, 228, 255,' + (ds.alpha * tw).toFixed(3) + ')';
   ctx.beginPath();
   ctx.arc(pt.x, pt.y, ds.r, 0, Math.PI * 2);
   ctx.fill();
  }
  /* Update bloom animation if completed */
  const done = countLinkedEdges(con);
  const isComplete = done >= con.edges.length;
  if (isComplete && state.bloomProgress < 1) {
   state.bloomProgress = Math.min(1, state.bloomProgress + dt * 1.1);
  }
  /* Bespoke Ink-and-Gold Celestial Filigree Art (blooms upon completion!) */
  if (state.bloomProgress > 0.01 && con.art) {
   ctx.save();
   const artAlpha = 0.68 * state.bloomProgress;
   ctx.strokeStyle = state.redVision
    ? 'rgba(255, 118, 108,' + artAlpha.toFixed(3) + ')'
    : 'rgba(245, 214, 146,' + artAlpha.toFixed(3) + ')';
   ctx.lineWidth = 2.0;
   ctx.lineCap = 'round';
   ctx.lineJoin = 'round';
   ctx.setLineDash([6, 4]);
   con.art.forEach(function (curve) {
    const pts = curve.map(function (c) { return toScreen(c[0], c[1]); }).filter(Boolean);
    if (pts.length < 2) return;
    ctx.beginPath();
    ctx.moveTo(pts[0].x, pts[0].y);
    for (let k = 1; k < pts.length - 1; k++) {
     const mx = (pts[k].x + pts[k + 1].x) * 0.5;
     const my = (pts[k].y + pts[k + 1].y) * 0.5;
     ctx.quadraticCurveTo(pts[k].x, pts[k].y, mx, my);
    }
    ctx.lineTo(pts[pts.length - 1].x, pts[pts.length - 1].y);
    ctx.stroke();
   });
   ctx.setLineDash([]);
   ctx.restore();
  }
  /* Draw constellation edges (faint guide threads vs woven gold threads) */
  const posById = {};
  Object.keys(frame.starIds).forEach(function (id) {
   const st = STAR_MAP[id];
   const pt = toScreen(st.ra, st.dec);
   if (pt) posById[id] = pt;
  });
  if (state.hintTimer > 0) {
   state.hintTimer = Math.max(0, state.hintTimer - dt);
   if (state.hintTimer === 0) state.hintEdgeKey = null;
  }
  con.edges.forEach(function (e) {
   const pA = posById[e[0]];
   const pB = posById[e[1]];
   if (!pA || !pB) return;
   const key = edgeKey(e[0], e[1]);
   const woven = Boolean(state.linkedEdges[key]);
   const isHint = state.hintEdgeKey === key;
   ctx.save();
   if (woven) {
    /* Luminous woven golden thread */
    ctx.shadowColor = state.redVision ? '#ff4d42' : '#f5d27a';
    ctx.shadowBlur = 12;
    ctx.strokeStyle = state.redVision ? '#ff7d73' : '#f6dc9c';
    ctx.lineWidth = 2.6;
    ctx.beginPath();
    ctx.moveTo(pA.x, pA.y);
    ctx.lineTo(pB.x, pB.y);
    ctx.stroke();
   } else {
    /* Soft dotted starlight blueprint hint */
    const pulse = isHint ? (0.45 + 0.45 * Math.sin(nowSec * 7)) : 0.22;
    ctx.strokeStyle = state.redVision
     ? 'rgba(255, 92, 82,' + pulse.toFixed(3) + ')'
     : 'rgba(232, 194, 114,' + pulse.toFixed(3) + ')';
    ctx.lineWidth = isHint ? 2.4 : 1.25;
    ctx.setLineDash(isHint ? [6, 5] : [3, 7]);
    ctx.beginPath();
    ctx.moveTo(pA.x, pA.y);
    ctx.lineTo(pB.x, pB.y);
    ctx.stroke();
    ctx.setLineDash([]);
   }
   ctx.restore();
  });
  /* Animated golden light pulses along freshly woven threads */
  for (let i = state.pulseEffects.length - 1; i >= 0; i--) {
   const fx = state.pulseEffects[i];
   fx.t += dt * 1.9;
   if (fx.t >= 1) {
    state.pulseEffects.splice(i, 1);
    continue;
   }
   const pA = posById[fx.a];
   const pB = posById[fx.b];
   if (!pA || !pB) continue;
   const px = pA.x + (pB.x - pA.x) * fx.t;
   const py = pA.y + (pB.y - pA.y) * fx.t;
   ctx.fillStyle = state.redVision ? '#ff9d96' : '#fff4d2';
   ctx.beginPath();
   ctx.arc(px, py, 4.5 * (1 - fx.t * 0.5), 0, Math.PI * 2);
   ctx.fill();
  }
  /* Active drag rubber-band thread */
  if (state.dragging && state.selectedStarId && posById[state.selectedStarId]) {
   const anchor = posById[state.selectedStarId];
   ctx.save();
   ctx.strokeStyle = state.redVision ? 'rgba(255, 110, 100, 0.8)' : 'rgba(250, 227, 168, 0.85)';
   ctx.lineWidth = 2.0;
   ctx.setLineDash([5, 4]);
   ctx.beginPath();
   ctx.moveTo(anchor.x, anchor.y);
   ctx.lineTo(state.pointerX, state.pointerY);
   ctx.stroke();
   ctx.setLineDash([]);
   ctx.restore();
  }
  /* Project and draw real field stars + constellation pattern stars */
  screenStars = [];
  for (let i = 0; i < STARS.length; i++) {
   const st = STARS[i];
   const pt = toScreen(st.ra, st.dec);
   if (!pt || pt.x < -20 || pt.x > viewW + 20 || pt.y < -20 || pt.y > viewH + 20) continue;
   const isPattern = Boolean(frame.starIds[st.id]);
   const twinkle = Math.sin(nowSec * 2.1 + i * 1.7);
   const isSel = isPattern && state.selectedStarId === st.id;
   if (isPattern) {
    /* Subtle pulsing target ring for unwoven pattern stars */
    const hasOpenEdge = con.edges.some(function (e) {
     return (e[0] === st.id || e[1] === st.id) && !state.linkedEdges[edgeKey(e[0], e[1])];
    });
    if (hasOpenEdge) {
     const ringAlpha = 0.24 + 0.16 * Math.sin(nowSec * 2.8 + i);
     ctx.strokeStyle = state.redVision
      ? 'rgba(255, 92, 82,' + ringAlpha.toFixed(3) + ')'
      : 'rgba(232, 194, 114,' + ringAlpha.toFixed(3) + ')';
     ctx.lineWidth = 1.1;
     ctx.beginPath();
     ctx.arc(pt.x, pt.y, 12.5, 0, Math.PI * 2);
     ctx.stroke();
    }
    screenStars.push({ star: st, x: pt.x, y: pt.y, isPattern: true });
   }
   drawStarPoint(pt.x, pt.y, st.mag, st.bv, twinkle, isPattern, isSel);
   /* Star name label for pattern stars */
   if (isPattern) {
    ctx.font = '600 11px ' + getComputedStyle(document.body).getPropertyValue('--font-sans');
    ctx.fillStyle = state.redVision ? 'rgba(245, 148, 140, 0.88)' : 'rgba(243, 238, 223, 0.88)';
    ctx.textAlign = 'left';
    ctx.textBaseline = 'middle';
    ctx.fillText(st.name, pt.x + 11, pt.y - 8);
   }
  }
 }
 /* Render Explore (Live Pocket Sky Dome) Mode */
 function renderExplore(nowSec) {
  const clk = formatClock(state.nightOffsetHours);
  const lst = computeLST(state.month, clk.hourDecimal);
  const topPad = viewW < 600 ? 74 : 78;
  const bottomPad = viewW < 600 ? 132 : 138;
  const availW = viewW - 28;
  const availH = viewH - topPad - bottomPad;
  const radius = Math.max(115, Math.min(availW, availH) * 0.485);
  const cx = viewW * 0.5;
  const cy = topPad + availH * 0.5;
  /* Celestial horizon disk */
  ctx.save();
  const skyGrad = ctx.createRadialGradient(cx, cy, radius * 0.1, cx, cy, radius);
  if (state.redVision) {
   skyGrad.addColorStop(0, '#160305');
   skyGrad.addColorStop(0.85, '#0c0203');
   skyGrad.addColorStop(1, '#26070a');
  } else {
   skyGrad.addColorStop(0, '#0c1630');
   skyGrad.addColorStop(0.82, '#070e20');
   skyGrad.addColorStop(1, '#152242');
  }
  ctx.fillStyle = skyGrad;
  ctx.beginPath();
  ctx.arc(cx, cy, radius, 0, Math.PI * 2);
  ctx.fill();
  /* Clip interior to sky dome */
  ctx.save();
  ctx.beginPath();
  ctx.arc(cx, cy, radius, 0, Math.PI * 2);
  ctx.clip();
  /* Subtle altitude circles (30 deg & 60 deg) */
  ctx.strokeStyle = state.redVision ? 'rgba(230, 69, 58, 0.12)' : 'rgba(232, 194, 114, 0.1)';
  ctx.lineWidth = 0.85;
  [0.33, 0.67].forEach(function (frac) {
   ctx.beginPath();
   ctx.arc(cx, cy, radius * frac, 0, Math.PI * 2);
   ctx.stroke();
  });
  /* Subtle Milky Way ribbon */
  const mwPts = MILKY_WAY.map(function (p) {
   return projectDome(p[0], p[1], lst, DEFAULT_LAT, state.domeRotationDeg, cx, cy, radius);
  }).filter(Boolean);
  if (mwPts.length > 2) {
   ctx.save();
   ctx.strokeStyle = state.redVision ? 'rgba(180, 42, 36, 0.11)' : 'rgba(148, 178, 240, 0.09)';
   ctx.lineWidth = radius * 0.18;
   ctx.lineCap = 'round';
   ctx.lineJoin = 'round';
   ctx.beginPath();
   ctx.moveTo(mwPts[0].x, mwPts[0].y);
   for (let i = 1; i < mwPts.length; i++) {
    const d = Math.hypot(mwPts[i].x - mwPts[i - 1].x, mwPts[i].y - mwPts[i - 1].y);
    if (d < radius * 0.65) ctx.lineTo(mwPts[i].x, mwPts[i].y);
    else ctx.moveTo(mwPts[i].x, mwPts[i].y);
   }
   ctx.stroke();
   ctx.restore();
  }
  /* Faint dust stars on dome */
  for (let i = 0; i < DUST_STARS.length; i++) {
   const ds = DUST_STARS[i];
   const pt = projectDome(ds.ra, ds.dec, lst, DEFAULT_LAT, state.domeRotationDeg, cx, cy, radius);
   if (!pt || pt.alt < 0.02) continue;
   ctx.fillStyle = state.redVision
    ? 'rgba(220, 74, 68,' + (ds.alpha * 0.75).toFixed(3) + ')'
    : 'rgba(210, 224, 255,' + (ds.alpha * 0.8).toFixed(3) + ')';
   ctx.beginPath();
   ctx.arc(pt.x, pt.y, ds.r * 0.85, 0, Math.PI * 2);
   ctx.fill();
  }
  /* Project all catalog stars */
  const domePos = {};
  screenStars = [];
  for (let i = 0; i < STARS.length; i++) {
   const st = STARS[i];
   const pt = projectDome(st.ra, st.dec, lst, DEFAULT_LAT, state.domeRotationDeg, cx, cy, radius);
   if (pt && pt.alt >= 0) {
    domePos[st.id] = pt;
    screenStars.push({ star: st, x: pt.x, y: pt.y, isPattern: false });
   }
  }
  /* Constellation myth lines & celestial art */
  CONSTELLATIONS.forEach(function (con) {
   const isWoven = Boolean(state.wovenSet[con.id]);
   let sumX = 0, sumY = 0, visCount = 0;
   if (state.showArt && con.art) {
    ctx.save();
    ctx.strokeStyle = state.redVision
     ? 'rgba(230, 74, 66,' + (isWoven ? '0.32' : '0.16') + ')'
     : 'rgba(232, 194, 114,' + (isWoven ? '0.34' : '0.16') + ')';
    ctx.lineWidth = 1.25;
    ctx.setLineDash([4, 4]);
    con.art.forEach(function (curve) {
     const pts = curve.map(function (c) {
      return projectDome(c[0], c[1], lst, DEFAULT_LAT, state.domeRotationDeg, cx, cy, radius);
     }).filter(function (p) { return p && p.alt > 0.02; });
     if (pts.length < 2) return;
     ctx.beginPath();
     ctx.moveTo(pts[0].x, pts[0].y);
     for (let k = 1; k < pts.length; k++) {
      ctx.lineTo(pts[k].x, pts[k].y);
     }
     ctx.stroke();
    });
    ctx.setLineDash([]);
    ctx.restore();
   }
   if (state.showLines) {
    ctx.save();
    ctx.strokeStyle = state.redVision
     ? (isWoven ? 'rgba(255, 112, 102, 0.72)' : 'rgba(220, 72, 66, 0.36)')
     : (isWoven ? 'rgba(246, 218, 146, 0.72)' : 'rgba(154, 180, 232, 0.36)');
    ctx.lineWidth = isWoven ? 1.7 : 1.05;
    con.edges.forEach(function (e) {
     const pA = domePos[e[0]];
     const pB = domePos[e[1]];
     if (!pA || !pB) return;
     ctx.beginPath();
     ctx.moveTo(pA.x, pA.y);
     ctx.lineTo(pB.x, pB.y);
     ctx.stroke();
     sumX += pA.x + pB.x;
     sumY += pA.y + pB.y;
     visCount += 2;
    });
    ctx.restore();
   }
   if (state.showNames && visCount >= 4) {
    const lx = sumX / visCount;
    const rawY = sumY / visCount;
    const ly = rawY < cy - radius * 0.72 ? rawY + 14 : rawY - 10;
    ctx.font = '600 10px Georgia, serif';
    ctx.textAlign = 'center';
    ctx.lineWidth = 3;
    ctx.strokeStyle = state.redVision ? 'rgba(14, 2, 4, 0.88)' : 'rgba(7, 13, 30, 0.88)';
    ctx.strokeText(con.name.toUpperCase(), lx, ly);
    ctx.fillStyle = state.redVision
     ? (isWoven ? 'rgba(255, 134, 124, 0.92)' : 'rgba(215, 96, 88, 0.72)')
     : (isWoven ? 'rgba(250, 227, 168, 0.92)' : 'rgba(176, 196, 232, 0.74)');
    ctx.fillText(con.name.toUpperCase(), lx, ly);
   }
  });
  /* Draw visible stars */
  for (let i = 0; i < screenStars.length; i++) {
   const item = screenStars[i];
   const st = item.star;
   const isSel = state.exploreSelectedStar && state.exploreSelectedStar.id === st.id;
   const tw = Math.sin(nowSec * 1.8 + i);
   drawStarPoint(item.x, item.y, st.mag, st.bv, tw, st.mag < 1.8, isSel);
   if (state.showNames && (st.mag < 1.35 || st.id === 'polaris')) {
    const alignRight = item.x > cx + radius * 0.58;
    const tx = alignRight ? item.x - 8 : item.x + 8;
    const ty = item.y + 4;
    ctx.font = '500 10px -apple-system, BlinkMacSystemFont, sans-serif';
    ctx.textAlign = alignRight ? 'right' : 'left';
    ctx.lineWidth = 3;
    ctx.strokeStyle = state.redVision ? 'rgba(14, 2, 4, 0.9)' : 'rgba(7, 13, 30, 0.9)';
    ctx.strokeText(st.name, tx, ty);
    ctx.fillStyle = state.redVision ? 'rgba(255, 162, 152, 0.92)' : 'rgba(245, 240, 226, 0.9)';
    ctx.fillText(st.name, tx, ty);
   }
  }
  ctx.restore(); /* end dome clip */
  /* Gold horizon rim & compass points */
  ctx.strokeStyle = state.redVision ? 'rgba(230, 69, 58, 0.62)' : 'rgba(232, 194, 114, 0.52)';
  ctx.lineWidth = 1.6;
  ctx.beginPath();
  ctx.arc(cx, cy, radius, 0, Math.PI * 2);
  ctx.stroke();
  const cardinals = [
   { label: 'N', az: 0 },
   { label: 'E', az: Math.PI * 0.5 },
   { label: 'S', az: Math.PI },
   { label: 'W', az: Math.PI * 1.5 }
  ];
  ctx.font = '700 11px -apple-system, BlinkMacSystemFont, sans-serif';
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  cardinals.forEach(function (c) {
   const a = c.az + (state.domeRotationDeg * Math.PI / 180);
   const lx = cx - (radius + 13) * Math.sin(a);
   const ly = cy - (radius + 13) * Math.cos(a);
   ctx.fillStyle = c.label === 'N'
    ? (state.redVision ? '#ff7c72' : '#fae3a8')
    : (state.redVision ? '#b85650' : '#a6b1ca');
   ctx.fillText(c.label, lx, ly);
  });
  ctx.restore();
 }
 /* Main animation loop */
 let lastTime = performance.now();
 function frameLoop(now) {
  const dt = Math.min(0.05, (now - lastTime) / 1000);
  lastTime = now;
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, viewW, viewH);
  if (state.mode === 'weave') {
   renderWeave(now / 1000, dt);
  } else {
   renderExplore(now / 1000);
  }
  window.requestAnimationFrame(frameLoop);
 }
 /* Hit-testing helper */
 function findNearestStar(x, y, maxDist) {
  let best = null;
  let bestD = maxDist;
  for (let i = 0; i < screenStars.length; i++) {
   const s = screenStars[i];
   const d = Math.hypot(s.x - x, s.y - y);
   if (d < bestD) {
    bestD = d;
    best = s;
   }
  }
  return best;
 }
 function findConstellationForStar(star) {
  for (let i = 0; i < CONSTELLATIONS.length; i++) {
   const con = CONSTELLATIONS[i];
   const match = con.edges.some(function (e) {
    return e[0] === star.id || e[1] === star.id;
   });
   if (match) return i;
  }
  return -1;
 }
 /* Pointer Events on Canvas */
 function getCanvasCoords(ev) {
  const rect = el.canvas.getBoundingClientRect();
  return {
   x: ev.clientX - rect.left,
   y: ev.clientY - rect.top
  };
 }
 el.canvas.addEventListener('pointerdown', function (ev) {
  const pt = getCanvasCoords(ev);
  state.pointerX = pt.x;
  state.pointerY = pt.y;
  if (state.mode === 'weave') {
   const hit = findNearestStar(pt.x, pt.y, 34);
   if (!hit) {
    state.selectedStarId = null;
    state.dragging = false;
    updateWeaveHud();
    return;
   }
   if (state.selectedStarId && state.selectedStarId !== hit.star.id) {
    const linked = tryLinkStars(state.selectedStarId, hit.star.id);
    if (linked) {
     state.selectedStarId = hit.star.id;
    } else {
     Audio.playSelect();
     state.selectedStarId = hit.star.id;
     updateWeaveHud();
    }
   } else {
    Audio.playSelect();
    state.selectedStarId = hit.star.id;
    updateWeaveHud();
   }
   state.dragging = true;
   if (el.canvas.setPointerCapture) {
    try { el.canvas.setPointerCapture(ev.pointerId); } catch (_e) {}
   }
  } else {
   state.exploreDragging = true;
   state.exploreMoved = false;
   state.exploreDragStartX = pt.x;
   state.exploreDragStartRot = state.domeRotationDeg;
  }
 });
 el.canvas.addEventListener('pointermove', function (ev) {
  const pt = getCanvasCoords(ev);
  state.pointerX = pt.x;
  state.pointerY = pt.y;
  if (state.mode === 'weave' && state.dragging && state.selectedStarId) {
   const hit = findNearestStar(pt.x, pt.y, 28);
   if (hit && hit.star.id !== state.selectedStarId) {
    if (tryLinkStars(state.selectedStarId, hit.star.id)) {
     state.selectedStarId = hit.star.id;
     updateWeaveHud();
    }
   }
  } else if (state.mode === 'explore' && state.exploreDragging) {
   const dx = pt.x - state.exploreDragStartX;
   if (Math.abs(dx) > 5) state.exploreMoved = true;
   state.domeRotationDeg = state.exploreDragStartRot + dx * 0.45;
  }
 });
 function endPointer(ev) {
  if (state.mode === 'weave') {
   state.dragging = false;
  } else if (state.mode === 'explore' && state.exploreDragging) {
   state.exploreDragging = false;
   if (!state.exploreMoved) {
    const pt = getCanvasCoords(ev);
    const hit = findNearestStar(pt.x, pt.y, 28);
    if (hit) {
     Audio.playSelect();
     state.exploreSelectedStar = hit.star;
     const conIdx = findConstellationForStar(hit.star);
     el.infoStarName.textContent = hit.star.name;
     el.infoStarMeta.textContent =
      (conIdx >= 0 ? CONSTELLATIONS[conIdx].name : hit.star.con) +
      ' \u00B7 Mag ' + hit.star.mag.toFixed(1) +
      ' \u00B7 ' + hit.star.ly + ' ly';
     el.btnInfoWeave.dataset.conIndex = String(conIdx);
     el.btnInfoWeave.classList.toggle('is-hidden', conIdx < 0);
     el.starInfoPill.classList.remove('is-hidden');
    } else {
     state.exploreSelectedStar = null;
     el.starInfoPill.classList.add('is-hidden');
    }
   }
  }
 }
 el.canvas.addEventListener('pointerup', endPointer);
 el.canvas.addEventListener('pointercancel', function () {
  state.dragging = false;
  state.exploreDragging = false;
 });
 /* UI Event Bindings */
 el.btnModeWeave.addEventListener('click', function () {
  Audio.playSelect();
  setMode('weave');
 });
 el.btnModeExplore.addEventListener('click', function () {
  Audio.playSelect();
  setMode('explore');
 });
 el.btnSound.addEventListener('click', function () {
  state.muted = !state.muted;
  applySoundUI();
  saveStorage();
  if (!state.muted) Audio.playSelect();
 });
 function toggleRedVision() {
  state.redVision = !state.redVision;
  applyRedVision();
  saveStorage();
 }
 el.btnRedVision.addEventListener('click', toggleRedVision);
 el.toggleRedDock.addEventListener('click', toggleRedVision);
 el.btnJournal.addEventListener('click', openJournalSheet);
 el.btnCloseJournal.addEventListener('click', closeJournalSheet);
 el.journalBackdrop.addEventListener('click', closeJournalSheet);
 el.btnPrevCon.addEventListener('click', function () {
  Audio.playSelect();
  selectConstellation(state.conIndex - 1, true);
 });
 el.btnNextCon.addEventListener('click', function () {
  Audio.playSelect();
  selectConstellation(state.conIndex + 1, true);
 });
 el.btnHint.addEventListener('click', showHint);
 el.btnResetCon.addEventListener('click', function () {
  const con = currentCon();
  state.linkedEdges = {};
  state.selectedStarId = null;
  state.bloomProgress = 0;
  delete state.wovenSet[con.id];
  saveStorage();
  updateWeaveHud();
  renderStrip();
  Audio.playSoftNudge();
 });
 el.btnOpenStory.addEventListener('click', function () {
  Audio.playSelect();
  openStorySheet(currentCon());
 });
 el.btnCloseStory.addEventListener('click', closeStorySheet);
 el.storyBackdrop.addEventListener('click', closeStorySheet);
 el.btnStoryNext.addEventListener('click', function () {
  closeStorySheet();
  selectConstellation(state.conIndex + 1, true);
  Audio.playSelect();
 });
 el.btnStoryExplore.addEventListener('click', function () {
  const con = currentCon();
  closeStorySheet();
  state.month = con.bestMonthNum;
  el.sliderMonth.value = String(state.month);
  state.nightOffsetHours = 4.0;
  el.sliderTime.value = '4';
  updateExploreLabels();
  setMode('explore');
 });
 el.btnInfoWeave.addEventListener('click', function () {
  const idx = parseInt(el.btnInfoWeave.dataset.conIndex || '-1', 10);
  if (idx >= 0) {
   setMode('weave');
   selectConstellation(idx, true);
  }
 });
 el.sliderTime.addEventListener('input', function () {
  state.nightOffsetHours = parseFloat(el.sliderTime.value);
  updateExploreLabels();
 });
 el.sliderMonth.addEventListener('input', function () {
  state.month = parseInt(el.sliderMonth.value, 10);
  updateExploreLabels();
 });
 el.toggleNames.addEventListener('click', function () {
  state.showNames = !state.showNames;
  el.toggleNames.classList.toggle('is-on', state.showNames);
  el.toggleNames.setAttribute('aria-pressed', state.showNames ? 'true' : 'false');
  saveStorage();
 });
 el.toggleLines.addEventListener('click', function () {
  state.showLines = !state.showLines;
  el.toggleLines.classList.toggle('is-on', state.showLines);
  el.toggleLines.setAttribute('aria-pressed', state.showLines ? 'true' : 'false');
  saveStorage();
 });
 el.toggleArt.addEventListener('click', function () {
  state.showArt = !state.showArt;
  el.toggleArt.classList.toggle('is-on', state.showArt);
  el.toggleArt.setAttribute('aria-pressed', state.showArt ? 'true' : 'false');
  saveStorage();
 });
 window.addEventListener('keydown', function (ev) {
  if (ev.key === 'Escape') {
   closeStorySheet();
   closeJournalSheet();
  }
 });
 window.addEventListener('resize', resizeCanvas);
 /* Expose lightweight inspection hook for automated QA */
 window.StarloomDebug = {
  getState: function () {
   return {
    mode: state.mode,
    conId: currentCon().id,
    linkedCount: countLinkedEdges(currentCon()),
    totalEdges: currentCon().edges.length,
    wovenCount: Object.keys(state.wovenSet).filter(function (k) { return state.wovenSet[k]; }).length,
    redVision: state.redVision,
    starCount: STARS.length,
    constellationCount: CONSTELLATIONS.length
   };
  },
  getScreenStars: function () {
   return screenStars.map(function (s) {
    return { id: s.star.id, name: s.star.name, x: Math.round(s.x), y: Math.round(s.y), isPattern: s.isPattern };
   });
  },
  getCurrentEdges: function () {
   return currentCon().edges.slice();
  }
 };
 /* Initialize */
 loadStorage();
 applyRedVision();
 applySoundUI();
 el.toggleNames.classList.toggle('is-on', state.showNames);
 el.toggleLines.classList.toggle('is-on', state.showLines);
 el.toggleArt.classList.toggle('is-on', state.showArt);
 el.sliderMonth.value = String(state.month);
 el.sliderTime.value = String(state.nightOffsetHours);
 updateExploreLabels();
 resizeCanvas();
 selectConstellation(0, true);
 setMode('weave');
 /* Register offline service worker */
 if ('serviceWorker' in navigator) {
  window.addEventListener('load', function () {
   navigator.serviceWorker.register('./sw.js').catch(function () {});
  });
 }
 window.requestAnimationFrame(frameLoop);
})();
