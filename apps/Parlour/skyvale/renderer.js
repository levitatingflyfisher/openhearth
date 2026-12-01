/* Skyvale 2.0 - Canopy-Style Painted Isometric Diorama Renderer */
(function (global) {
  'use strict';

  const LIGHTING_MODES = [
    {
      name: 'Noon',
      skyTop: '#246CB8',
      skyMid: '#58ADE4',
      skyBot: '#CFEFFF',
      skyTexAlpha: 0.95,
      sunbeamAlpha: 0.16,
      cloudTop: '#FFFBF2',
      cloudMid: '#EBF4FC',
      cloudShade: '#B6D3EA',
      sunCol: '#FFF4C2',
      hazeCol: 'rgba(225, 244, 255, 0.24)',
      tint: null,
      stars: 0,
      lanternGlow: 0.42
    },
    {
      name: 'Golden Hour',
      skyTop: '#3B4D8A',
      skyMid: '#D87D56',
      skyBot: '#FFD992',
      skyTexAlpha: 0.58,
      sunbeamAlpha: 0.24,
      cloudTop: '#FFF0CE',
      cloudMid: '#F5C496',
      cloudShade: '#BA7E78',
      sunCol: '#FFE084',
      hazeCol: 'rgba(255, 210, 146, 0.26)',
      tint: 'rgba(255, 158, 66, 0.12)',
      stars: 0.14,
      lanternGlow: 0.72
    },
    {
      name: 'Twilight',
      skyTop: '#1E2558',
      skyMid: '#604D8E',
      skyBot: '#DC88A0',
      skyTexAlpha: 0.28,
      sunbeamAlpha: 0.08,
      cloudTop: '#E5C6E0',
      cloudMid: '#B18FC0',
      cloudShade: '#69558B',
      sunCol: '#FFC4D4',
      hazeCol: 'rgba(182, 134, 188, 0.22)',
      tint: 'rgba(78, 52, 138, 0.16)',
      stars: 0.62,
      lanternGlow: 0.92
    },
    {
      name: 'Starlight',
      skyTop: '#0B132C',
      skyMid: '#1C3060',
      skyBot: '#395A90',
      skyTexAlpha: 0.15,
      sunbeamAlpha: 0.05,
      cloudTop: '#88A6D4',
      cloudMid: '#5876A8',
      cloudShade: '#2F4670',
      sunCol: '#EAF4FF',
      hazeCol: 'rgba(64, 98, 154, 0.24)',
      tint: 'rgba(18, 36, 84, 0.22)',
      stars: 1.0,
      lanternGlow: 1.0
    }
  ];

  const PITCH = 0.62;
  const Z_SCALE = 1.06;

  // Calibrated diorama heights (CSS px at zoom = 1.0) & default facing (-1 = left, 1 = right, 0 = static)
  const SPRITE_SPECS = {
    cottage:          { h: 108, face: 0 },
    windmill_tower:   { h: 112, face: 0 },
    observatory_dome: { h: 116, face: 0 },
    shrine_arch:      { h: 102, face: 0 },
    shrine_pillar:    { h: 72,  face: 0 },
    pine_tree:        { h: 96,  face: 0, sway: 0.032 },
    sakura_tree:      { h: 98,  face: 0, sway: 0.036 },
    autumn_tree:      { h: 96,  face: 0, sway: 0.034 },
    boss_golem:       { h: 106, face: -1, breathe: true },
    hero:             { h: 62,  face: -1 },
    pet_cloud_fox:    { h: 44,  face: -1 },
    pet_gale_corgi:   { h: 44,  face: 1 },
    slime_dew:        { h: 36,  face: 0, squash: true },
    slime_ember:      { h: 36,  face: 0, squash: true },
    bramble_imp:      { h: 46,  face: -1 },
    chest_closed:     { h: 44,  face: 0 },
    chest_open:       { h: 44,  face: 0 },
    brazier_lit:      { h: 46,  face: 0, fireGlow: true },
    brazier_unlit:    { h: 46,  face: 0 },
    lantern_post:     { h: 68,  face: 0, lanternGlow: true },
    berry_bush:       { h: 46,  face: 0 },
    boulder:          { h: 46,  face: 0 },
    glider_wing:      { h: 74,  face: 0 }
  };

  // Biome color harmonization washes over tex_meadow.webp
  const BIOME_HARMONY = {
    sunmeadow:   { wash: 'rgba(104, 178, 54, 0.13)', rim: '#3D7E3C', hi: '#C2F08E', cliffTint: 'rgba(186, 134, 84, 0.14)', vineBloom: '#FFF4A8' },
    cherry:      { wash: 'rgba(238, 162, 192, 0.22)', rim: '#4A8258', hi: '#FFD6E6', cliffTint: 'rgba(154, 118, 122, 0.18)', vineBloom: '#FFC2DC' },
    sapphire:    { wash: 'rgba(32, 158, 156, 0.22)', rim: '#2C7B68', hi: '#9AEED4', cliffTint: 'rgba(98, 126, 148, 0.24)', vineBloom: '#B6F2FF' },
    windmill:    { wash: 'rgba(226, 176, 52, 0.23)', rim: '#688435', hi: '#F4DF86', cliffTint: 'rgba(196, 138, 78, 0.18)', vineBloom: '#FFE278' },
    observatory: { wash: 'rgba(78, 116, 188, 0.30)', rim: '#3D5D88', hi: '#B4D6F6', cliffTint: 'rgba(96, 108, 154, 0.28)', vineBloom: '#D4E4FF' },
    cloudcrown:  { wash: 'rgba(106, 212, 178, 0.21)', rim: '#448B70', hi: '#C8FCE4', cliffTint: 'rgba(138, 156, 176, 0.20)', vineBloom: '#FFF6BA' }
  };

  // Sampled cubic/polyline garden footpaths per island
  function samplePath(pts, stepDist) {
    const out = [];
    for (let i = 0; i < pts.length - 1; i++) {
      const a = pts[i], b = pts[i + 1];
      const d = Math.hypot(b.x - a.x, b.y - a.y);
      const count = Math.max(1, Math.round(d / stepDist));
      const ang = Math.atan2(b.y - a.y, b.x - a.x);
      for (let k = 0; k < count; k++) {
        const t = k / count;
        out.push({
          x: a.x + (b.x - a.x) * t,
          y: a.y + (b.y - a.y) * t,
          ang,
          variant: (out.length % 2 === 0) ? 'path_flagstone_a' : 'path_flagstone_b',
          scale: 0.92 + ((out.length * 19) % 10) * 0.018
        });
      }
    }
    return out;
  }

  const ISLAND_PATHS = {
    sunmeadow: [
      ...samplePath([
        { x: -102, y: -46 },
        { x: -64, y: -12 },
        { x: -24, y: 20 },
        { x: 0, y: 42 }
      ], 34),
      ...samplePath([
        { x: 0, y: 42 },
        { x: 46, y: 8 },
        { x: 88, y: -38 },
        { x: 130, y: -78 },
        { x: 174, y: -48 },
        { x: 210, y: -22 }
      ], 34),
      ...samplePath([
        { x: -34, y: 12 },
        { x: -106, y: -40 },
        { x: -172, y: -100 },
        { x: -226, y: -146 }
      ], 36),
      ...samplePath([
        { x: -18, y: 54 },
        { x: -84, y: 92 },
        { x: -150, y: 130 },
        { x: -214, y: 164 }
      ], 36),
      ...samplePath([
        { x: 248, y: -22 },
        { x: 282, y: -34 }
      ], 34)
    ],
    cherry: [
      ...samplePath([
        { x: -462, y: -308 },
        { x: -535, y: -355 },
        { x: -600, y: -395 },
        { x: -640, y: -420 },
        { x: -640, y: -494 }
      ], 36)
    ],
    windmill: [
      ...samplePath([
        { x: 472, y: -80 },
        { x: 548, y: -90 },
        { x: 632, y: -94 },
        { x: 695, y: -95 }
      ], 36)
    ]
  };

  // =========================================================================
  // ASSET ATLAS LOADER (Zero external CDNs, exposes readyPromise & summary)
  // =========================================================================
  const Atlas = {
    manifest: null,
    images: {},
    patterns: { meadow: null, cliff: null },
    summary: { loaded: 0, failed: 0, total: 0 },
    ready: false,
    readyPromise: null,
    _onReadyCallbacks: [],

    onReady(fn) {
      if (this.ready) fn();
      else this._onReadyCallbacks.push(fn);
    },

    preload() {
      if (this.readyPromise) return this.readyPromise;
      this.readyPromise = fetch('./assets/manifest.json')
        .then((res) => {
          if (!res.ok) throw new Error('manifest HTTP ' + res.status);
          return res.json();
        })
        .then((manifest) => {
          this.manifest = manifest;
          const keys = Object.keys(manifest);
          this.summary.total = keys.length;
          return Promise.all(keys.map((key) => new Promise((resolve) => {
            const entry = manifest[key];
            const img = new Image();
            img.decoding = 'async';
            img.onload = () => {
              this.images[key] = img;
              this.summary.loaded++;
              resolve();
            };
            img.onerror = () => {
              this.summary.failed++;
              resolve();
            };
            img.src = './assets/' + entry.file;
          })));
        })
        .catch(() => {
          this.summary.failed++;
        })
        .finally(() => {
          this.ready = true;
          for (const cb of this._onReadyCallbacks) {
            try { cb(); } catch (_) {}
          }
          this._onReadyCallbacks.length = 0;
        });
      return this.readyPromise;
    },

    ensurePatterns(ctx) {
      if (!this.patterns.meadow && this.images.tex_meadow) {
        this.patterns.meadow = ctx.createPattern(this.images.tex_meadow, 'repeat');
      }
      if (!this.patterns.cliff && this.images.tex_cliff) {
        this.patterns.cliff = ctx.createPattern(this.images.tex_cliff, 'repeat');
      }
    }
  };

  // =========================================================================
  // PAINTERLY CANVAS ILLUSTRATIONS FOR SECONDARY MODELS & COMPANIONS
  // =========================================================================
  function drawPainterlyPet(ctx, modelName, sx, sy, scale, time, flip) {
    const s = scale;
    ctx.save();
    ctx.translate(sx, sy);
    ctx.scale(flip || 1, 1);
    ctx.lineJoin = 'round';
    ctx.lineCap = 'round';

    const styles = {
      pet_moss_turtle:     { kind: 'turtle',  body: '#5FB864', shell: '#448D4B', belly: '#D8E8A4', accent: '#FFE066' },
      pet_petal_bunny:     { kind: 'bunny',   body: '#FFD0E4', accent: '#EE88B4', belly: '#FFF6FA', ear: '#F7A8C8' },
      pet_lantern_owl:     { kind: 'owl',     body: '#B57B4C', accent: '#7B4C2A', belly: '#F9E1A4', eye: '#FFD452' },
      pet_dewdrop_otter:   { kind: 'otter',   body: '#55A8C8', accent: '#2E6E92', belly: '#DAF4FF', scarf: '#88F0DC' },
      pet_crystal_fawn:    { kind: 'fawn',    body: '#CBBDF6', accent: '#7CE4F4', belly: '#F6F2FF', horn: '#9AF2FF' },
      pet_starlight_cat:   { kind: 'cat',     body: '#3C467A', accent: '#F8D45C', belly: '#6874AC', eye: '#FFE478' },
      pet_ember_finch:     { kind: 'bird',    body: '#EB583C', accent: '#FFA63D', belly: '#FFE394', eye: '#241816' },
      pet_frost_moth:      { kind: 'moth',    body: '#EAF8FF', accent: '#76D4F8', belly: '#FFFFFF', wing: '#B4ECFF' },
      pet_sunbeam_griffin: { kind: 'griffin', body: '#EEB446', accent: '#FFF2B8', belly: '#FFF8E0', wing: '#F6CA64' },
      pet_nimbus_dragon:   { kind: 'dragon',  body: '#4DA6E6', accent: '#9CE4FF', belly: '#FFF5CA', horn: '#F7D05E' }
    };
    const st = styles[modelName] || styles.pet_petal_bunny;
    const ink = 'rgba(66, 46, 36, 0.56)';
    const lw = Math.max(0.9, 1.15 * s);

    if (st.kind === 'turtle') {
      // Cute mossy dome turtle with tiny golden flower
      ctx.fillStyle = st.belly;
      ctx.strokeStyle = ink;
      ctx.lineWidth = lw;
      for (const lx of [-9, -3.5, 4.5, 9.5]) {
        ctx.beginPath();
        ctx.ellipse(lx * s, -3 * s, 3.2 * s, 2.8 * s, 0, 0, Math.PI * 2);
        ctx.fill();
        ctx.stroke();
      }
      ctx.beginPath();
      ctx.ellipse(-12.5 * s, -8.5 * s, 5.2 * s, 4.5 * s, -0.1, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      const g = ctx.createRadialGradient(-3 * s, -16 * s, 2 * s, 0, -10.5 * s, 14 * s);
      g.addColorStop(0, '#9BE686');
      g.addColorStop(0.55, st.body);
      g.addColorStop(1, st.shell);
      ctx.fillStyle = g;
      ctx.beginPath();
      ctx.ellipse(1 * s, -10.5 * s, 12.5 * s, 9.2 * s, 0, Math.PI, Math.PI * 2);
      ctx.lineTo(13.5 * s, -5.8 * s);
      ctx.quadraticCurveTo(1 * s, -3 * s, -11.5 * s, -5.8 * s);
      ctx.closePath();
      ctx.fill();
      ctx.stroke();
      ctx.fillStyle = st.accent;
      ctx.beginPath();
      ctx.arc(0, -20 * s, 3.1 * s, 0, Math.PI * 2);
      ctx.fill();
      ctx.fillStyle = '#38251C';
      ctx.beginPath();
      ctx.arc(-14.5 * s, -9.2 * s, 1.3 * s, 0, Math.PI * 2);
      ctx.fill();
    } else if (st.kind === 'owl' || st.kind === 'bird' || st.kind === 'moth') {
      const flap = Math.sin((time || 0) * 6.5) * 2.5 * s;
      ctx.strokeStyle = ink;
      ctx.lineWidth = lw;
      const wg = ctx.createRadialGradient(-10 * s, -16 * s, 1 * s, -10 * s, -14 * s, 9 * s);
      wg.addColorStop(0, '#FFFFFF');
      wg.addColorStop(0.5, st.wing || st.accent);
      wg.addColorStop(1, st.accent);
      ctx.fillStyle = wg;
      ctx.beginPath();
      ctx.ellipse(-10.5 * s, -13.5 * s - flap * 0.4, 7.2 * s, 4.8 * s, -0.4, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      ctx.beginPath();
      ctx.ellipse(10.5 * s, -13.5 * s - flap * 0.4, 7.2 * s, 4.8 * s, 0.4, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      const bg = ctx.createRadialGradient(-3.5 * s, -18 * s, 1.8 * s, 0, -12.5 * s, 13 * s);
      bg.addColorStop(0, '#FFFDF8');
      bg.addColorStop(0.45, st.body);
      bg.addColorStop(1, st.accent);
      ctx.fillStyle = bg;
      ctx.beginPath();
      ctx.ellipse(0, -12.5 * s, 10 * s, 10.8 * s, 0, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      ctx.fillStyle = st.belly;
      ctx.globalAlpha = 0.85;
      ctx.beginPath();
      ctx.ellipse(-1.2 * s, -9.5 * s, 5.8 * s, 6.2 * s, 0, 0, Math.PI * 2);
      ctx.fill();
      ctx.globalAlpha = 1;
      ctx.fillStyle = '#2E1F18';
      ctx.beginPath();
      ctx.arc(-4.2 * s, -15.5 * s, 1.6 * s, 0, Math.PI * 2);
      ctx.arc(1.5 * s, -15.5 * s, 1.6 * s, 0, Math.PI * 2);
      ctx.fill();
      ctx.fillStyle = '#FFFFFF';
      ctx.beginPath();
      ctx.arc(-4.7 * s, -16.1 * s, 0.6 * s, 0, Math.PI * 2);
      ctx.arc(1.0 * s, -16.1 * s, 0.6 * s, 0, Math.PI * 2);
      ctx.fill();
      if (st.kind !== 'moth') {
        ctx.fillStyle = '#F2AE34';
        ctx.beginPath();
        ctx.moveTo(-2.4 * s, -13.6 * s);
        ctx.lineTo(-0.4 * s, -13.6 * s);
        ctx.lineTo(-1.4 * s, -10.8 * s);
        ctx.closePath();
        ctx.fill();
      } else {
        ctx.strokeStyle = 'rgba(104, 182, 224, 0.78)';
        ctx.lineWidth = lw;
        ctx.beginPath();
        ctx.moveTo(-2.5 * s, -22 * s);
        ctx.quadraticCurveTo(-6.5 * s, -27.5 * s, -9.2 * s, -25.8 * s);
        ctx.moveTo(2 * s, -22 * s);
        ctx.quadraticCurveTo(6 * s, -27.5 * s, 8.8 * s, -25.8 * s);
        ctx.stroke();
      }
    } else {
      ctx.strokeStyle = ink;
      ctx.lineWidth = lw;
      const tg = ctx.createRadialGradient(9 * s, -13 * s, 1 * s, 10.5 * s, -10.5 * s, 7 * s);
      tg.addColorStop(0, '#FFFDF8');
      tg.addColorStop(0.55, st.belly);
      tg.addColorStop(1, st.accent);
      ctx.fillStyle = tg;
      ctx.beginPath();
      ctx.ellipse(10.5 * s, -10.5 * s, 6 * s, 5 * s, -0.35, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      if (st.kind === 'griffin' || st.kind === 'dragon') {
        ctx.fillStyle = st.wing || st.accent;
        ctx.beginPath();
        ctx.ellipse(5 * s, -16.5 * s, 8 * s, 4.4 * s, -0.45, 0, Math.PI * 2);
        ctx.fill();
        ctx.stroke();
      }
      const bg = ctx.createRadialGradient(-3 * s, -13 * s, 1.5 * s, 1 * s, -9 * s, 13 * s);
      bg.addColorStop(0, '#FFFDF8');
      bg.addColorStop(0.45, st.body);
      bg.addColorStop(1, st.accent);
      ctx.fillStyle = bg;
      ctx.beginPath();
      ctx.ellipse(1 * s, -9.2 * s, 10 * s, 6.8 * s, 0, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      ctx.fillStyle = st.belly;
      for (const px of [-5.5, -1, 4.8, 7.8]) {
        ctx.beginPath();
        ctx.ellipse(px * s, -2.5 * s, 2.4 * s, 2.3 * s, 0, 0, Math.PI * 2);
        ctx.fill();
        ctx.stroke();
      }
      const earH = st.kind === 'bunny' ? 10.5 : 6.2;
      ctx.fillStyle = st.ear || st.body;
      ctx.beginPath();
      ctx.ellipse(-8.5 * s, (-19.5 - earH * 0.42) * s, 2.6 * s, earH * 0.52 * s, -0.22, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      ctx.beginPath();
      ctx.ellipse(-2 * s, (-19.5 - earH * 0.42) * s, 2.6 * s, earH * 0.52 * s, 0.2, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      const hg = ctx.createRadialGradient(-7.5 * s, -19 * s, 1.5 * s, -5.2 * s, -16 * s, 9 * s);
      hg.addColorStop(0, '#FFFDF8');
      hg.addColorStop(0.5, st.body);
      hg.addColorStop(1, st.accent);
      ctx.fillStyle = hg;
      ctx.beginPath();
      ctx.ellipse(-5.2 * s, -16 * s, 7.2 * s, 6.4 * s, 0, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      if (st.horn) {
        ctx.fillStyle = st.horn;
        ctx.beginPath();
        ctx.moveTo(-6.8 * s, -21.5 * s);
        ctx.lineTo(-8.8 * s, -27 * s);
        ctx.lineTo(-4.4 * s, -22.5 * s);
        ctx.closePath();
        ctx.fill();
        ctx.stroke();
      }
      ctx.fillStyle = st.eye || '#2E1F18';
      ctx.beginPath();
      ctx.arc(-8.6 * s, -16.5 * s, 1.5 * s, 0, Math.PI * 2);
      ctx.arc(-3.2 * s, -16.5 * s, 1.5 * s, 0, Math.PI * 2);
      ctx.fill();
      ctx.fillStyle = '#FFFFFF';
      ctx.beginPath();
      ctx.arc(-9.1 * s, -17.1 * s, 0.58 * s, 0, Math.PI * 2);
      ctx.arc(-3.7 * s, -17.1 * s, 0.58 * s, 0, Math.PI * 2);
      ctx.fill();
      ctx.fillStyle = 'rgba(244, 134, 162, 0.36)';
      ctx.beginPath();
      ctx.ellipse(-10 * s, -14.4 * s, 1.7 * s, 1.0 * s, 0, 0, Math.PI * 2);
      ctx.ellipse(-1.8 * s, -14.4 * s, 1.7 * s, 1.0 * s, 0, 0, Math.PI * 2);
      ctx.fill();
    }
    ctx.restore();
  }

  function drawPainterlySecondary(ctx, modelName, sx, sy, rot, zoom, time, alpha) {
    ctx.save();
    if (alpha !== undefined && alpha < 1) ctx.globalAlpha = alpha;
    ctx.lineJoin = 'round';
    ctx.lineCap = 'round';
    const z = zoom;

    if (modelName === 'updraft_vent') {
      // Carved mossy circular stone wind-well with glowing turquoise spiral rune
      const rx = 19 * z, ry = rx * PITCH;
      ctx.fillStyle = 'rgba(52, 68, 42, 0.42)';
      ctx.beginPath();
      ctx.ellipse(sx + 1.5 * z, sy + 3 * z, rx * 1.12, ry * 1.12, 0, 0, Math.PI * 2);
      ctx.fill();

      ctx.fillStyle = '#8B8170';
      ctx.strokeStyle = 'rgba(66, 54, 40, 0.65)';
      ctx.lineWidth = Math.max(1.0, 1.3 * z);
      ctx.beginPath();
      ctx.ellipse(sx, sy + 2.2 * z, rx, ry, 0, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();

      const rimG = ctx.createLinearGradient(sx - rx, sy - ry, sx + rx, sy + ry);
      rimG.addColorStop(0, '#E6DEC9');
      rimG.addColorStop(1, '#A69C86');
      ctx.fillStyle = rimG;
      ctx.beginPath();
      ctx.ellipse(sx, sy, rx, ry, 0, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();

      ctx.fillStyle = '#5D9B50';
      ctx.beginPath();
      ctx.ellipse(sx - rx * 0.72, sy - ry * 0.32, 3.8 * z, 2.2 * z, -0.3, 0, Math.PI * 2);
      ctx.ellipse(sx + rx * 0.68, sy + ry * 0.36, 4.2 * z, 2.4 * z, 0.3, 0, Math.PI * 2);
      ctx.fill();

      const coreG = ctx.createRadialGradient(sx, sy, 1 * z, sx, sy, rx * 0.68);
      coreG.addColorStop(0, '#DCFFF8');
      coreG.addColorStop(0.55, '#52DEC8');
      coreG.addColorStop(1, '#268488');
      ctx.fillStyle = coreG;
      ctx.beginPath();
      ctx.ellipse(sx, sy, rx * 0.64, ry * 0.64, 0, 0, Math.PI * 2);
      ctx.fill();

      const a0 = (time || 0) * 2.4;
      ctx.strokeStyle = 'rgba(240, 255, 252, 0.84)';
      ctx.lineWidth = Math.max(1.1, 1.6 * z);
      ctx.beginPath();
      ctx.ellipse(sx, sy, rx * 0.4, ry * 0.4, 0, a0, a0 + Math.PI * 1.25);
      ctx.stroke();
    } else if (modelName === 'crystal_spire') {
      // Faceted luminous cyan-violet crystal cluster on mossy stone base
      const pulse = 0.82 + 0.18 * Math.sin((time || 0) * 2.6 + sx * 0.03);
      const glow = ctx.createRadialGradient(sx, sy - 26 * z, 2 * z, sx, sy - 26 * z, 34 * z);
      glow.addColorStop(0, `rgba(124, 232, 255, ${(0.36 * pulse).toFixed(2)})`);
      glow.addColorStop(1, 'rgba(124, 232, 255, 0)');
      ctx.fillStyle = glow;
      ctx.beginPath();
      ctx.arc(sx, sy - 26 * z, 34 * z, 0, Math.PI * 2);
      ctx.fill();

      // Mossy stone base
      ctx.fillStyle = '#8B877A';
      ctx.strokeStyle = '#38342E';
      ctx.lineWidth = Math.max(1.2, 1.5 * z);
      ctx.beginPath();
      ctx.ellipse(sx, sy - 2 * z, 14 * z, 8 * z, 0, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();

      // Side shards & main spire
      const shards = [
        { ox: -9, oy: -4, w: 7, h: 28, tilt: -0.25, c1: '#A8EEFF', c2: '#569CE0' },
        { ox: 9,  oy: -3, w: 6.5, h: 25, tilt: 0.28, c1: '#C4C8FF', c2: '#6B7CD6' },
        { ox: 0,  oy: -4, w: 10, h: 52, tilt: 0.03, c1: '#D8FAFF', c2: '#5BB6EC' }
      ];
      for (const sh of shards) {
        ctx.save();
        ctx.translate(sx + sh.ox * z, sy + sh.oy * z);
        ctx.rotate(sh.tilt);
        const cg = ctx.createLinearGradient(-sh.w * z, -sh.h * z, sh.w * z, 0);
        cg.addColorStop(0, '#FFFFFF');
        cg.addColorStop(0.35, sh.c1);
        cg.addColorStop(1, sh.c2);
        ctx.fillStyle = cg;
        ctx.beginPath();
        ctx.moveTo(0, -sh.h * z);
        ctx.lineTo(sh.w * z, -sh.h * 0.25 * z);
        ctx.lineTo(sh.w * 0.65 * z, 0);
        ctx.lineTo(-sh.w * 0.65 * z, 0);
        ctx.lineTo(-sh.w * z, -sh.h * 0.28 * z);
        ctx.closePath();
        ctx.fill();
        ctx.strokeStyle = '#2B4C72';
        ctx.lineWidth = Math.max(1, 1.4 * z);
        ctx.stroke();
        // Specular facet ridge
        ctx.strokeStyle = 'rgba(255, 255, 255, 0.72)';
        ctx.beginPath();
        ctx.moveTo(0, -sh.h * z);
        ctx.lineTo(-sh.w * 0.15 * z, -sh.h * 0.1 * z);
        ctx.stroke();
        ctx.restore();
      }
    } else if (modelName === 'sun_mirror') {
      // Carved stone pedestal + brushed brass directional mirror
      ctx.fillStyle = '#C9BFA8';
      ctx.strokeStyle = '#4A3E30';
      ctx.lineWidth = Math.max(1.2, 1.6 * z);
      ctx.beginPath();
      ctx.ellipse(sx, sy - 2 * z, 15 * z, 8.5 * z, 0, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      ctx.fillRect(sx - 6 * z, sy - 24 * z, 12 * z, 22 * z);
      ctx.strokeRect(sx - 6 * z, sy - 24 * z, 12 * z, 22 * z);

      // Rotating brass mirror frame
      const fx = Math.cos(rot) * 14 * z;
      ctx.fillStyle = '#DFA842';
      ctx.beginPath();
      ctx.ellipse(sx, sy - 32 * z, Math.max(4 * z, Math.abs(fx)), 14 * z, 0, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      ctx.fillStyle = '#FFF6C4';
      ctx.beginPath();
      ctx.ellipse(sx, sy - 32 * z, Math.max(2.5 * z, Math.abs(fx) * 0.72), 10 * z, 0, 0, Math.PI * 2);
      ctx.fill();
      // Pointer nub
      const px = sx + Math.sin(rot) * 14 * z;
      const py = sy - 32 * z + Math.cos(rot) * 8 * z;
      ctx.fillStyle = '#FFE478';
      ctx.beginPath();
      ctx.arc(px, py, 3.2 * z, 0, Math.PI * 2);
      ctx.fill();
    } else if (modelName === 'prism_crystal' || modelName === 'prism_crystal_lit') {
      const lit = modelName === 'prism_crystal_lit';
      const bob = Math.sin((time || 0) * 3.2) * 3 * z;
      if (lit) {
        const g = ctx.createRadialGradient(sx, sy - 28 * z, 2 * z, sx, sy - 28 * z, 34 * z);
        g.addColorStop(0, 'rgba(255, 236, 134, 0.58)');
        g.addColorStop(1, 'rgba(255, 236, 134, 0)');
        ctx.fillStyle = g;
        ctx.beginPath();
        ctx.arc(sx, sy - 28 * z, 34 * z, 0, Math.PI * 2);
        ctx.fill();
      }
      ctx.fillStyle = '#B8B09E';
      ctx.strokeStyle = '#3E382E';
      ctx.lineWidth = Math.max(1.2, 1.5 * z);
      ctx.beginPath();
      ctx.ellipse(sx, sy - 2 * z, 13 * z, 7.5 * z, 0, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      // Floating octahedron prism
      ctx.fillStyle = lit ? '#FFF094' : '#8CE2FA';
      ctx.beginPath();
      ctx.moveTo(sx, sy - 46 * z + bob);
      ctx.lineTo(sx + 11 * z, sy - 28 * z + bob);
      ctx.lineTo(sx, sy - 12 * z + bob);
      ctx.lineTo(sx - 11 * z, sy - 28 * z + bob);
      ctx.closePath();
      ctx.fill();
      ctx.stroke();
    } else if (modelName === 'chime_pillar' || modelName === 'chime_pillar_lit') {
      const lit = modelName === 'chime_pillar_lit';
      if (lit) {
        const g = ctx.createRadialGradient(sx, sy - 30 * z, 2 * z, sx, sy - 30 * z, 28 * z);
        g.addColorStop(0, 'rgba(130, 248, 224, 0.52)');
        g.addColorStop(1, 'rgba(130, 248, 224, 0)');
        ctx.fillStyle = g;
        ctx.beginPath();
        ctx.arc(sx, sy - 30 * z, 28 * z, 0, Math.PI * 2);
        ctx.fill();
      }
      // Carved timber arch frame
      ctx.strokeStyle = '#4A2C1A';
      ctx.fillStyle = '#8F5834';
      ctx.lineWidth = Math.max(1.2, 1.6 * z);
      ctx.fillRect(sx - 13 * z, sy - 42 * z, 4 * z, 42 * z);
      ctx.strokeRect(sx - 13 * z, sy - 42 * z, 4 * z, 42 * z);
      ctx.fillRect(sx + 9 * z, sy - 42 * z, 4 * z, 42 * z);
      ctx.strokeRect(sx + 9 * z, sy - 42 * z, 4 * z, 42 * z);
      ctx.fillStyle = '#A86A3E';
      ctx.fillRect(sx - 17 * z, sy - 46 * z, 34 * z, 5 * z);
      ctx.strokeRect(sx - 17 * z, sy - 46 * z, 34 * z, 5 * z);
      // Hanging brass chimes
      const sw = Math.sin((time || 0) * 3.5 + sx) * 2 * z;
      ctx.fillStyle = lit ? '#88FCE0' : '#E8C268';
      for (const ox of [-5, 0, 5]) {
        ctx.fillRect(sx + ox * z - 1.5 * z + sw * 0.4, sy - 41 * z, 3 * z, (18 + Math.abs(ox)) * z);
      }
    } else if (modelName === 'clockwork_sentry') {
      // Painterly ancient weathered-bronze & moss guardian orb with feathered brass wing-vanes
      const bob = Math.sin((time || 0) * 3.8) * 3 * z;
      const cy = sy - 23 * z + bob;
      const wingFlap = Math.sin((time || 0) * 6.2) * 0.14;

      // Soft warm amber lens aura
      const aura = ctx.createRadialGradient(sx, cy, 2 * z, sx, cy, 24 * z);
      aura.addColorStop(0, 'rgba(255, 224, 134, 0.36)');
      aura.addColorStop(1, 'rgba(255, 224, 134, 0)');
      ctx.fillStyle = aura;
      ctx.beginPath();
      ctx.arc(sx, cy, 24 * z, 0, Math.PI * 2);
      ctx.fill();

      // Articulated brushed-gold layered feather-vane wings (left & right)
      for (const side of [-1, 1]) {
        ctx.save();
        ctx.translate(sx + side * 10.5 * z, cy - 1 * z);
        ctx.rotate(side * (-0.18 + wingFlap));
        for (let b = 0; b < 3; b++) {
          const blen = (14.5 - b * 2.4) * z;
          const by = (b - 1) * 3.1 * z;
          const vg = ctx.createLinearGradient(0, by - 2.5 * z, side * blen, by + 3 * z);
          vg.addColorStop(0, '#FBE294');
          vg.addColorStop(0.55, '#D49A42');
          vg.addColorStop(1, '#8C5C24');
          ctx.fillStyle = vg;
          ctx.beginPath();
          ctx.moveTo(0, by - 2.1 * z);
          ctx.quadraticCurveTo(side * blen * 0.6, by - 3.6 * z, side * blen, by - 0.5 * z);
          ctx.quadraticCurveTo(side * blen * 0.58, by + 2.4 * z, 0, by + 1.8 * z);
          ctx.closePath();
          ctx.fill();
          // Warm sunlit top edge highlight
          ctx.strokeStyle = 'rgba(255, 248, 212, 0.55)';
          ctx.lineWidth = Math.max(0.7, 0.9 * z);
          ctx.beginPath();
          ctx.moveTo(side * 1 * z, by - 1.6 * z);
          ctx.quadraticCurveTo(side * blen * 0.55, by - 2.9 * z, side * blen * 0.92, by - 0.6 * z);
          ctx.stroke();
        }
        ctx.restore();
      }

      // Sculpted weathered bronze-and-limestone core sphere
      const og = ctx.createRadialGradient(sx - 4.5 * z, cy - 5.5 * z, 1.5 * z, sx, cy, 13.5 * z);
      og.addColorStop(0, '#DDD0B4');
      og.addColorStop(0.35, '#969E9E');
      og.addColorStop(0.72, '#5F6E7C');
      og.addColorStop(1, '#374252');
      ctx.fillStyle = og;
      ctx.beginPath();
      ctx.arc(sx, cy, 12.8 * z, 0, Math.PI * 2);
      ctx.fill();

      // Subtle warm-bronze equatorial trim band & verdigris patina
      ctx.strokeStyle = 'rgba(222, 184, 108, 0.62)';
      ctx.lineWidth = Math.max(1.0, 1.6 * z);
      ctx.beginPath();
      ctx.ellipse(sx, cy + 0.8 * z, 12.2 * z, 4.2 * z, 0, 0.12, Math.PI - 0.12);
      ctx.stroke();

      // Soft mossy patch tucked on top-left crown
      ctx.fillStyle = '#5B984E';
      ctx.beginPath();
      ctx.ellipse(sx - 4.2 * z, cy - 9.8 * z, 5.2 * z, 2.7 * z, -0.35, 0, Math.PI * 2);
      ctx.fill();
      ctx.fillStyle = '#8CD26A';
      ctx.beginPath();
      ctx.ellipse(sx - 5.2 * z, cy - 10.6 * z, 2.8 * z, 1.4 * z, -0.35, 0, Math.PI * 2);
      ctx.fill();

      // Recessed brushed-brass eye bezel + luminous amber lens
      ctx.fillStyle = '#6A4C2C';
      ctx.beginPath();
      ctx.arc(sx, cy + 0.5 * z, 5.8 * z, 0, Math.PI * 2);
      ctx.fill();
      const lg = ctx.createRadialGradient(sx - 1.2 * z, cy - 0.8 * z, 0.6 * z, sx, cy + 0.5 * z, 4.8 * z);
      lg.addColorStop(0, '#FFFDF0');
      lg.addColorStop(0.45, '#FFD862');
      lg.addColorStop(1, '#DF7E28');
      ctx.fillStyle = lg;
      ctx.beginPath();
      ctx.arc(sx, cy + 0.5 * z, 4.5 * z, 0, Math.PI * 2);
      ctx.fill();
      ctx.fillStyle = '#FFFFFF';
      ctx.beginPath();
      ctx.arc(sx - 1.5 * z, cy - 1.0 * z, 1.3 * z, 0, Math.PI * 2);
      ctx.fill();
    } else if (modelName === 'boss_harpy' || modelName === 'boss_warden') {
      const isHarpy = modelName === 'boss_harpy';
      const bob = Math.sin((time || 0) * 3.0) * 4.5 * z;
      const flap = Math.sin((time || 0) * 5.6) * 6.5 * z;
      const cy = sy - 42 * z + bob;

      // Soft atmospheric guardian aura
      const aura = ctx.createRadialGradient(sx, cy, 4 * z, sx, cy, 52 * z);
      aura.addColorStop(0, isHarpy ? 'rgba(255, 224, 152, 0.34)' : 'rgba(148, 198, 255, 0.38)');
      aura.addColorStop(1, 'rgba(0, 0, 0, 0)');
      ctx.fillStyle = aura;
      ctx.beginPath();
      ctx.arc(sx, cy, 52 * z, 0, Math.PI * 2);
      ctx.fill();

      if (isHarpy) {
        // Painterly Tempest Harpy Matriarch: layered feathered wings, warm cream-gold plumage & turquoise crest
        // 1. Fanning russet-gold tail plumage behind torso
        for (let tf = -2; tf <= 2; tf++) {
          ctx.save();
          ctx.translate(sx + tf * 3.8 * z, cy + 16 * z);
          ctx.rotate(tf * 0.16);
          const tg = ctx.createLinearGradient(0, 0, 0, 18 * z);
          tg.addColorStop(0, '#E6A04C');
          tg.addColorStop(0.65, '#B85432');
          tg.addColorStop(1, '#783424');
          ctx.fillStyle = tg;
          ctx.beginPath();
          ctx.ellipse(0, 9 * z, 4.2 * z, 11 * z, 0, 0, Math.PI * 2);
          ctx.fill();
          ctx.restore();
        }

        // 2. Layered multi-feather wings (no rigid outlines!)
        for (const side of [-1, 1]) {
          ctx.save();
          ctx.translate(sx + side * 11 * z, cy - 6 * z);
          ctx.rotate(side * (-0.08 + flap * 0.015));

          // Back primary flight feathers (5 individual sculpted blades)
          for (let f = 0; f < 5; f++) {
            const ang = side * (-0.52 + f * 0.24);
            const flen = (38 - f * 3.6) * z;
            const fw = (5.6 - f * 0.35) * z;
            ctx.save();
            ctx.rotate(ang);
            const fg = ctx.createLinearGradient(0, 0, side * flen, 0);
            fg.addColorStop(0, '#F4BD60');
            fg.addColorStop(0.52, '#D86C3A');
            fg.addColorStop(1, '#843426');
            ctx.fillStyle = fg;
            ctx.beginPath();
            ctx.moveTo(0, -fw * 0.65);
            ctx.quadraticCurveTo(side * flen * 0.65, -fw * 1.05, side * flen, -fw * 0.12);
            ctx.quadraticCurveTo(side * flen * 0.62, fw * 0.95, 0, fw * 0.62);
            ctx.closePath();
            ctx.fill();
            // Sunlit quill highlight along upper edge
            ctx.strokeStyle = 'rgba(255, 240, 194, 0.45)';
            ctx.lineWidth = Math.max(0.7, 1.0 * z);
            ctx.beginPath();
            ctx.moveTo(side * 2 * z, -fw * 0.35);
            ctx.quadraticCurveTo(side * flen * 0.58, -fw * 0.68, side * flen * 0.9, -fw * 0.12);
            ctx.stroke();
            ctx.restore();
          }

          // Middle secondary covert feathers
          const mg = ctx.createLinearGradient(0, -14 * z, side * 26 * z, 10 * z);
          mg.addColorStop(0, '#FFEAB2');
          mg.addColorStop(0.55, '#ECA24A');
          mg.addColorStop(1, '#C46036');
          ctx.fillStyle = mg;
          ctx.beginPath();
          ctx.moveTo(0, -8 * z);
          ctx.quadraticCurveTo(side * 20 * z, -18 * z - flap * 0.45, side * 27 * z, -2 * z + flap * 0.25);
          ctx.quadraticCurveTo(side * 16 * z, 9 * z, 0, 7 * z);
          ctx.closePath();
          ctx.fill();

          // Sunlit warm cream shoulder covert
          const sg = ctx.createRadialGradient(side * 6 * z, -6 * z, 1 * z, side * 8 * z, -2 * z, 15 * z);
          sg.addColorStop(0, '#FFF8DF');
          sg.addColorStop(0.65, '#F2C066');
          sg.addColorStop(1, '#D6863E');
          ctx.fillStyle = sg;
          ctx.beginPath();
          ctx.ellipse(side * 8.5 * z, -3 * z, 11.5 * z, 6.2 * z, side * -0.25, 0, Math.PI * 2);
          ctx.fill();
          ctx.restore();
        }

        // 3. Sculpted warm feathered torso & cream breast plumage
        const bg = ctx.createRadialGradient(sx - 5 * z, cy - 7 * z, 2 * z, sx, cy + 2 * z, 21 * z);
        bg.addColorStop(0, '#FFF9E2');
        bg.addColorStop(0.45, '#F2C46C');
        bg.addColorStop(0.82, '#CB8238');
        bg.addColorStop(1, '#8E4E26');
        ctx.fillStyle = bg;
        ctx.beginPath();
        ctx.ellipse(sx, cy + 2 * z, 14.5 * z, 18.5 * z, 0, 0, Math.PI * 2);
        ctx.fill();

        // Soft scalloped cream chest plumage
        ctx.fillStyle = 'rgba(255, 250, 230, 0.78)';
        ctx.beginPath();
        ctx.ellipse(sx - 1 * z, cy + 3.5 * z, 9.5 * z, 12.2 * z, 0, 0, Math.PI * 2);
        ctx.fill();
        ctx.strokeStyle = 'rgba(182, 118, 56, 0.34)';
        ctx.lineWidth = Math.max(0.8, 1.1 * z);
        for (let row = 0; row < 3; row++) {
          const ry = cy + (-1 + row * 4.2) * z;
          for (let col = -1; col <= 1; col++) {
            ctx.beginPath();
            ctx.arc(sx + col * 3.8 * z, ry, 2.4 * z, 0.15, Math.PI - 0.15);
            ctx.stroke();
          }
        }

        // Turquoise-and-gold wind shrine chest mantle tying her into Skyvale's palette
        const mantleG = ctx.createLinearGradient(sx - 13 * z, cy - 11 * z, sx + 13 * z, cy - 2 * z);
        mantleG.addColorStop(0, '#7CE6DC');
        mantleG.addColorStop(0.55, '#3CA8B0');
        mantleG.addColorStop(1, '#256E80');
        ctx.fillStyle = mantleG;
        ctx.beginPath();
        ctx.moveTo(sx - 12.5 * z, cy - 10 * z);
        ctx.quadraticCurveTo(sx, cy - 2 * z, sx + 12.5 * z, cy - 10 * z);
        ctx.quadraticCurveTo(sx, cy - 13.5 * z, sx - 12.5 * z, cy - 10 * z);
        ctx.closePath();
        ctx.fill();
        ctx.fillStyle = '#FFE488';
        ctx.beginPath();
        ctx.arc(sx, cy - 6.8 * z, 2.6 * z, 0, Math.PI * 2);
        ctx.fill();

        // 4. Swept layered turquoise-and-gold crest plumes (graceful curved feathers)
        for (const pDef of [
          { ox: -4.5, oy: -20, rot: -0.58, len: 14, col1: '#9CF5EC', col2: '#3BA8B8' },
          { ox: 4.5,  oy: -20, rot: 0.58,  len: 14, col1: '#9CF5EC', col2: '#3BA8B8' },
          { ox: -1.8, oy: -22, rot: -0.22, len: 16, col1: '#FFF5C2', col2: '#54C6CA' },
          { ox: 1.8,  oy: -22, rot: 0.22,  len: 16, col1: '#FFF5C2', col2: '#54C6CA' },
          { ox: 0,    oy: -23, rot: 0,     len: 17.5, col1: '#FFFDF0', col2: '#48B6C8' }
        ]) {
          ctx.save();
          ctx.translate(sx + pDef.ox * z, cy + pDef.oy * z);
          ctx.rotate(pDef.rot);
          const pg = ctx.createLinearGradient(0, 0, 0, -pDef.len * z);
          pg.addColorStop(0, pDef.col2);
          pg.addColorStop(1, pDef.col1);
          ctx.fillStyle = pg;
          ctx.beginPath();
          ctx.moveTo(-2.4 * z, 1 * z);
          ctx.quadraticCurveTo(-3.2 * z, -pDef.len * 0.55 * z, 0, -pDef.len * z);
          ctx.quadraticCurveTo(3.2 * z, -pDef.len * 0.55 * z, 2.4 * z, 1 * z);
          ctx.closePath();
          ctx.fill();
          ctx.restore();
        }

        // 5. Noble owl-hawk head, warm eyes & ivory-gold beak
        const hg = ctx.createRadialGradient(sx - 3 * z, cy - 19 * z, 1.5 * z, sx, cy - 15.5 * z, 11.5 * z);
        hg.addColorStop(0, '#FFFDF4');
        hg.addColorStop(0.55, '#F5D084');
        hg.addColorStop(1, '#C47C38');
        ctx.fillStyle = hg;
        ctx.beginPath();
        ctx.ellipse(sx, cy - 15.5 * z, 10.5 * z, 9.2 * z, 0, 0, Math.PI * 2);
        ctx.fill();

        // Warm amber eyes with specular catchlight
        for (const ex of [-4.2, 4.2]) {
          ctx.fillStyle = '#3B2216';
          ctx.beginPath();
          ctx.ellipse(sx + ex * z, cy - 15.8 * z, 2.1 * z, 2.3 * z, 0, 0, Math.PI * 2);
          ctx.fill();
          ctx.fillStyle = '#FFCE54';
          ctx.beginPath();
          ctx.arc(sx + ex * z, cy - 15.6 * z, 1.15 * z, 0, Math.PI * 2);
          ctx.fill();
          ctx.fillStyle = '#FFFFFF';
          ctx.beginPath();
          ctx.arc(sx + (ex - 0.6) * z, cy - 16.5 * z, 0.72 * z, 0, Math.PI * 2);
          ctx.fill();
        }
        // Sculpted curved ivory-gold beak
        ctx.fillStyle = '#E8A838';
        ctx.beginPath();
        ctx.moveTo(sx - 2.4 * z, cy - 13.6 * z);
        ctx.quadraticCurveTo(sx, cy - 14.8 * z, sx + 2.4 * z, cy - 13.6 * z);
        ctx.lineTo(sx, cy - 9.4 * z);
        ctx.closePath();
        ctx.fill();

        // Subtle sunlit wind-wisp ribbon swirling past wingtips
        ctx.strokeStyle = 'rgba(218, 255, 248, 0.48)';
        ctx.lineWidth = Math.max(1.1, 1.6 * z);
        const wOff = Math.sin((time || 0) * 3.8) * 4 * z;
        ctx.beginPath();
        ctx.moveTo(sx - 34 * z, cy + 6 * z + wOff);
        ctx.quadraticCurveTo(sx, cy + 20 * z, sx + 34 * z, cy + 4 * z - wOff);
        ctx.stroke();
      } else {
        // Painterly Astral Ruin Warden: carved alabaster/indigo stone core & 3D beveled gold armillary rings
        const ringA = (time || 0) * 0.72;
        const ringB = -(time || 0) * 0.48;

        // Back halves of beveled brushed-gold armillary rings
        ctx.save();
        ctx.strokeStyle = '#9C7332';
        ctx.lineWidth = 3.2 * z;
        ctx.beginPath();
        ctx.ellipse(sx, cy, 35 * z, 14 * z, ringA, Math.PI, Math.PI * 2);
        ctx.stroke();
        ctx.strokeStyle = '#846848';
        ctx.lineWidth = 2.6 * z;
        ctx.beginPath();
        ctx.ellipse(sx, cy, 26 * z, 26 * z, ringB, Math.PI * 0.9, Math.PI * 1.9);
        ctx.stroke();
        ctx.restore();

        // Floating rune-etched stone shoulder pauldrons
        for (const side of [-1, 1]) {
          const px = sx + side * 22 * z;
          const py = cy - 4 * z + Math.sin((time || 0) * 2.6 + side) * 2.5 * z;
          const pg = ctx.createLinearGradient(px - 6 * z, py - 10 * z, px + 6 * z, py + 10 * z);
          pg.addColorStop(0, '#E4E2D8');
          pg.addColorStop(0.55, '#8A92AC');
          pg.addColorStop(1, '#495070');
          ctx.fillStyle = pg;
          ctx.beginPath();
          ctx.moveTo(px, py - 11 * z);
          ctx.lineTo(px + side * 6.5 * z, py - 3 * z);
          ctx.lineTo(px + side * 4 * z, py + 9 * z);
          ctx.lineTo(px - side * 5.5 * z, py + 5 * z);
          ctx.closePath();
          ctx.fill();
          ctx.fillStyle = '#8CEEFF';
          ctx.beginPath();
          ctx.arc(px, py - 1 * z, 2.0 * z, 0, Math.PI * 2);
          ctx.fill();
        }

        // Sculpted carved alabaster-and-indigo celestial core
        const wg = ctx.createRadialGradient(sx - 6 * z, cy - 8 * z, 2 * z, sx, cy, 20 * z);
        wg.addColorStop(0, '#F8F4E8');
        wg.addColorStop(0.42, '#9BAAD2');
        wg.addColorStop(0.78, '#4E5C92');
        wg.addColorStop(1, '#2B335E');
        ctx.fillStyle = wg;
        ctx.beginPath();
        ctx.arc(sx, cy, 17.5 * z, 0, Math.PI * 2);
        ctx.fill();

        // Luminous faceted starlight sapphire heart crystal
        const cg = ctx.createRadialGradient(sx - 2 * z, cy - 3 * z, 1 * z, sx, cy, 9 * z);
        cg.addColorStop(0, '#FFFFFF');
        cg.addColorStop(0.45, '#9CEEFF');
        cg.addColorStop(1, '#4B7EE8');
        ctx.fillStyle = cg;
        ctx.beginPath();
        ctx.moveTo(sx, cy - 9.5 * z);
        ctx.lineTo(sx + 6.5 * z, cy);
        ctx.lineTo(sx, cy + 9.5 * z);
        ctx.lineTo(sx - 6.5 * z, cy);
        ctx.closePath();
        ctx.fill();

        // Front halves of sunlit brushed-gold armillary rings
        ctx.save();
        ctx.strokeStyle = '#F6D478';
        ctx.lineWidth = 3.2 * z;
        ctx.beginPath();
        ctx.ellipse(sx, cy, 35 * z, 14 * z, ringA, 0, Math.PI);
        ctx.stroke();
        ctx.strokeStyle = '#FFF6C8';
        ctx.lineWidth = 1.2 * z;
        ctx.beginPath();
        ctx.ellipse(sx, cy - 0.6 * z, 35 * z, 14 * z, ringA, 0.25, Math.PI - 0.25);
        ctx.stroke();
        ctx.strokeStyle = '#E8C26A';
        ctx.lineWidth = 2.4 * z;
        ctx.beginPath();
        ctx.ellipse(sx, cy, 26 * z, 26 * z, ringB, -0.1, Math.PI * 0.9);
        ctx.stroke();
        ctx.restore();
      }
    } else if (modelName && modelName.startsWith('pet_')) {
      drawPainterlyPet(ctx, modelName, sx, sy, zoom * 1.18, time, 1);
    }

    ctx.restore();
  }

  // Draw any model (WebP sprite OR painterly illustration) centered on ground contact (sx, sy)
  function drawDioramaModel(ctx, modelName, sx, sy, opts) {
    const o = opts || {};
    const zoom = o.zoom || 1;
    const scaleMul = o.scaleMul || 1;
    const time = o.time || 0;
    const alpha = o.alpha !== undefined ? o.alpha : 1;
    const flip = o.flip || 1;
    const spec = SPRITE_SPECS[modelName];
    const img = Atlas.images[modelName];
    const meta = Atlas.manifest && Atlas.manifest[modelName];

    if (img && meta && spec) {
      const targetH = spec.h * scaleMul * zoom;
      const aspect = meta.w / meta.h;
      const targetW = targetH * aspect;
      const ax = meta.ax !== undefined ? meta.ax : 0.5;
      const ay = meta.ay !== undefined ? meta.ay : 0.92;

      ctx.save();
      ctx.imageSmoothingEnabled = true;
      ctx.imageSmoothingQuality = 'high';
      if (alpha < 1) ctx.globalAlpha = alpha;

      // Ambient firelight / lantern halo BEHIND or AROUND sprite
      if (spec.fireGlow) {
        const flk = 0.88 + 0.12 * Math.sin(time * 13 + sx);
        const r = 42 * zoom * flk;
        const g = ctx.createRadialGradient(sx, sy - targetH * 0.58, 2 * zoom, sx, sy - targetH * 0.58, r);
        g.addColorStop(0, 'rgba(255, 224, 128, 0.54)');
        g.addColorStop(0.5, 'rgba(255, 136, 48, 0.24)');
        g.addColorStop(1, 'rgba(255, 110, 30, 0)');
        ctx.fillStyle = g;
        ctx.beginPath();
        ctx.arc(sx, sy - targetH * 0.58, r, 0, Math.PI * 2);
        ctx.fill();
      } else if (spec.lanternGlow) {
        const gMul = o.lanternGlow !== undefined ? o.lanternGlow : 0.55;
        const flk = 0.94 + 0.06 * Math.sin(time * 5.2 + sx * 0.1);
        const r = 46 * zoom * flk;
        const lx = sx - targetW * 0.14;
        const ly = sy - targetH * 0.72;
        const g = ctx.createRadialGradient(lx, ly, 2 * zoom, lx, ly, r);
        g.addColorStop(0, `rgba(255, 232, 148, ${(0.52 * gMul).toFixed(2)})`);
        g.addColorStop(0.55, `rgba(255, 186, 86, ${(0.20 * gMul).toFixed(2)})`);
        g.addColorStop(1, 'rgba(255, 170, 68, 0)');
        ctx.fillStyle = g;
        ctx.beginPath();
        ctx.arc(lx, ly, r, 0, Math.PI * 2);
        ctx.fill();
      }

      ctx.translate(sx, sy);

      // Gentle canopy breeze sway for trees
      if (spec.sway) {
        const sway = Math.sin(time * 1.55 + (o.seed || sx * 0.02)) * spec.sway;
        ctx.transform(1, 0, sway, 1, 0, 0);
      }

      // Squash-and-stretch for slimes, gentle breathing for boss golem, subtle run bounce
      let sxScale = flip;
      let syScale = o.squashZ || 1;
      if (spec.squash && o.hopFrac !== undefined) {
        const stretch = 1 + (o.hopFrac - 0.35) * 0.16;
        sxScale *= (1 / Math.sqrt(stretch));
        syScale *= stretch;
      } else if (spec.breathe) {
        const br = 1 + Math.sin(time * 2.4) * 0.024;
        syScale *= br;
        sxScale *= (1 / Math.sqrt(br));
      }

      if (sxScale !== 1 || syScale !== 1) {
        ctx.scale(sxScale, syScale);
      }

      ctx.drawImage(img, -ax * targetW, -ay * targetH, targetW, targetH);

      // Subtle warm hit-flash tint
      if (o.hitFlash) {
        ctx.globalCompositeOperation = 'source-atop';
        ctx.fillStyle = 'rgba(255, 245, 220, 0.45)';
        ctx.fillRect(-ax * targetW, -ay * targetH, targetW, targetH);
      }

      ctx.restore();
      return { w: targetW, h: targetH };
    }

    // Painterly fallback for secondary models & the 10 companion species without WebPs
    drawPainterlySecondary(ctx, modelName, sx, sy, o.rot || 0, zoom * scaleMul, time, alpha);
    return { w: 48 * zoom, h: 48 * zoom };
  }

  // Painted rotating 4-blade timber-and-canvas windmill sails mounted on windmill_tower hub
  function drawWindmillSails(ctx, sx, sy, zoom, angle) {
    ctx.save();
    ctx.translate(sx, sy);
    // Subtle isometric foreshortening so sails align with tower's warm front-left face
    ctx.scale(0.92, 0.98);
    ctx.rotate(angle);

    const bladeLen = 46 * zoom;
    const sailW = 13 * zoom;

    for (let i = 0; i < 4; i++) {
      ctx.save();
      ctx.rotate(i * (Math.PI * 0.5));
      // Warm cream canvas sailcloth
      ctx.fillStyle = '#FBF0D6';
      ctx.strokeStyle = '#6B4222';
      ctx.lineWidth = Math.max(1.1, 1.5 * zoom);
      ctx.beginPath();
      ctx.moveTo(2 * zoom, -10 * zoom);
      ctx.lineTo(sailW, -12 * zoom);
      ctx.lineTo(sailW * 0.88, -bladeLen);
      ctx.lineTo(1.5 * zoom, -bladeLen);
      ctx.closePath();
      ctx.fill();
      ctx.stroke();

      // Timber lattice crossbars on sail
      ctx.strokeStyle = 'rgba(128, 82, 42, 0.58)';
      ctx.lineWidth = Math.max(0.8, 1.1 * zoom);
      for (let r = 1; r <= 4; r++) {
        const y = -(12 + (bladeLen - 14) * (r / 4.3)) * zoom / zoom;
        ctx.beginPath();
        ctx.moveTo(1.5 * zoom, y);
        ctx.lineTo(sailW * 0.92, y);
        ctx.stroke();
      }

      // Main cedar spar
      ctx.fillStyle = '#8F5830';
      ctx.strokeStyle = '#4A2B16';
      ctx.lineWidth = Math.max(1, 1.3 * zoom);
      ctx.fillRect(-1.8 * zoom, -bladeLen - 2 * zoom, 3.6 * zoom, bladeLen + 2 * zoom);
      ctx.strokeRect(-1.8 * zoom, -bladeLen - 2 * zoom, 3.6 * zoom, bladeLen + 2 * zoom);
      ctx.restore();
    }

    // Brushed-brass & oak central hub cap
    ctx.fillStyle = '#7C4B26';
    ctx.strokeStyle = '#3C2210';
    ctx.lineWidth = Math.max(1.2, 1.6 * zoom);
    ctx.beginPath();
    ctx.arc(0, 0, 5.5 * zoom, 0, Math.PI * 2);
    ctx.fill();
    ctx.stroke();
    ctx.fillStyle = '#F2C96B';
    ctx.beginPath();
    ctx.arc(-0.8 * zoom, -0.8 * zoom, 2.4 * zoom, 0, Math.PI * 2);
    ctx.fill();

    ctx.restore();
  }

  // Expose helper for VoxelLibrary preview & Vivarium integration!
  global.SkyvaleDioramaSprites = {
    atlas: Atlas,
    drawModel: drawDioramaModel,
    drawPreview(canvas, modelName, time) {
      const ctx = canvas.getContext('2d');
      ctx.setTransform(1, 0, 0, 1, 0, 0);
      ctx.clearRect(0, 0, canvas.width, canvas.height);
      ctx.imageSmoothingEnabled = true;
      ctx.imageSmoothingQuality = 'high';
      const cx = canvas.width * 0.5;
      const cy = canvas.height * 0.86;
      const targetZoom = (canvas.height * 0.72) / 44;

      // Soft warm contact shadow
      ctx.fillStyle = 'rgba(34, 24, 16, 0.24)';
      ctx.beginPath();
      ctx.ellipse(cx, cy + 1, canvas.width * 0.28, canvas.height * 0.09, 0, 0, Math.PI * 2);
      ctx.fill();

      drawDioramaModel(ctx, modelName, cx, cy, {
        zoom: targetZoom,
        scaleMul: 1,
        time: time || 0,
        flip: 1
      });
    },
    drawVivariumPet(ctx, modelName, cx, cy, hopY, time, alpha) {
      const targetZoom = 1.95;
      drawDioramaModel(ctx, modelName, cx, cy - hopY, {
        zoom: targetZoom,
        scaleMul: 1,
        time: time || 0,
        alpha: alpha !== undefined ? alpha : 1,
        flip: 1
      });
    }
  };

  // =========================================================================
  // MAIN PAINTED ISOMETRIC DIORAMA RENDERER
  // =========================================================================
  class VoxelRenderer {
    constructor(canvas) {
      this.canvas = canvas;
      this.ctx = canvas.getContext('2d', { alpha: false });
      this.dpr = 1;
      this.viewW = 390;
      this.viewH = 844;
      this.clouds = [];
      this.stars = [];
      this.birds = [];

      // Start preloading painted WebP diorama pack immediately
      this.readyPromise = Atlas.preload();
      this.assetSummary = Atlas.summary;

      // Volumetric cloud-sea banks far below the floating islands
      for (let i = 0; i < 28; i++) {
        this.clouds.push({
          x: ((i * 293) % 2600) - 1300,
          y: ((i * 419) % 2400) - 1200,
          z: -165 - (i % 3) * 28,
          r: 52 + (i % 5) * 22,
          speed: 4 + (i % 4) * 2.6,
          seed: i * 1.7
        });
      }

      for (let i = 0; i < 56; i++) {
        this.stars.push({
          x: ((i * 73) % 1000) / 1000,
          y: ((i * 197) % 580) / 1000,
          s: (i % 3 === 0) ? 2.4 : 1.4,
          phase: i * 1.13
        });
      }

      // Graceful distant sky-birds soaring lazily across the open sky
      for (let i = 0; i < 9; i++) {
        this.birds.push({
          baseX: ((i * 173) % 1000) / 1000,
          baseY: 0.08 + ((i * 89) % 240) / 1000,
          speed: 0.011 + (i % 4) * 0.004,
          size: 4.5 + (i % 3) * 1.8,
          phase: i * 1.6
        });
      }

      this.resize();
    }

    onAssetsReady(fn) {
      Atlas.onReady(fn);
    }

    resize() {
      const rect = this.canvas.getBoundingClientRect();
      this.viewW = Math.max(320, Math.round(rect.width || window.innerWidth));
      this.viewH = Math.max(320, Math.round(rect.height || window.innerHeight));
      this.dpr = Math.min(window.devicePixelRatio || 1, 1.5);
      this.canvas.width = Math.round(this.viewW * this.dpr);
      this.canvas.height = Math.round(this.viewH * this.dpr);
    }

    project(wx, wy, wz, cam) {
      const dx = wx - cam.x;
      const dy = wy - cam.y;
      const rx = dx * cam.cosY - dy * cam.sinY;
      const ry = dx * cam.sinY + dy * cam.cosY;
      const sx = this.viewW * 0.5 + rx * cam.zoom + cam.shakeX;
      const sy = this.viewH * 0.52 + ry * PITCH * cam.zoom - (wz - cam.z * 0.55) * Z_SCALE * cam.zoom + cam.shakeY;
      return { sx, sy, rx, ry };
    }

    drawBackdrop(ctx, state, cam, light) {
      const w = this.viewW, h = this.viewH;

      // 1. Base time-of-day sky gradient
      const grad = ctx.createLinearGradient(0, 0, 0, h);
      grad.addColorStop(0, light.skyTop);
      grad.addColorStop(0.56, light.skyMid);
      grad.addColorStop(1, light.skyBot);
      ctx.fillStyle = grad;
      ctx.fillRect(0, 0, w, h);

      // 2. Blended Canopy painted sky vista (tex_sky.webp) with gentle camera-yaw pan
      const skyImg = Atlas.images.tex_sky;
      if (skyImg) {
        const overscan = 1.18;
        const scale = Math.max((w * overscan) / skyImg.width, (h * 1.04) / skyImg.height);
        const dw = skyImg.width * scale;
        const dh = skyImg.height * scale;
        const panX = Math.sin(cam.yaw * 0.45) * (dw - w) * 0.38;
        const dx = (w - dw) * 0.5 + panX;
        const dy = (h - dh) * 0.32;
        ctx.save();
        ctx.globalAlpha = light.skyTexAlpha;
        ctx.drawImage(skyImg, dx, dy, dw, dh);
        ctx.restore();
      }

      // 3. Twinkling stars at Twilight / Starlight
      if (light.stars > 0) {
        ctx.save();
        ctx.fillStyle = '#FFFDF4';
        for (let i = 0; i < this.stars.length; i++) {
          const st = this.stars[i];
          const tw = 0.5 + 0.5 * Math.sin(state.time * 2.1 + st.phase);
          ctx.globalAlpha = light.stars * (0.3 + 0.7 * tw);
          ctx.beginPath();
          ctx.arc(st.x * w, st.y * h, st.s * 0.6, 0, Math.PI * 2);
          ctx.fill();
        }
        ctx.restore();
      }

      // 4. Warm top-left sunlight bloom & gentle diagonal god-rays
      const sunX = w * 0.14;
      const sunY = h * 0.11;
      const sunGlow = ctx.createRadialGradient(sunX, sunY, 8, sunX, sunY, Math.max(w, h) * 0.46);
      sunGlow.addColorStop(0, light.sunCol);
      sunGlow.addColorStop(0.32, 'rgba(255, 240, 188, 0.18)');
      sunGlow.addColorStop(1, 'rgba(255, 240, 188, 0)');
      ctx.save();
      ctx.globalAlpha = light.stars > 0.5 ? 0.35 : 0.72;
      ctx.fillStyle = sunGlow;
      ctx.fillRect(0, 0, w, h);

      if (light.sunbeamAlpha > 0.04) {
        ctx.globalAlpha = light.sunbeamAlpha;
        for (let r = 0; r < 4; r++) {
          const drift = Math.sin(state.time * 0.35 + r * 1.4) * 26;
          const x0 = w * (0.04 + r * 0.11) + drift;
          const beamW = 54 + (r % 2) * 34;
          const bg = ctx.createLinearGradient(x0, 0, x0 + h * 0.65, h * 0.85);
          bg.addColorStop(0, 'rgba(255, 248, 210, 0.9)');
          bg.addColorStop(0.65, 'rgba(255, 244, 200, 0.28)');
          bg.addColorStop(1, 'rgba(255, 244, 200, 0)');
          ctx.fillStyle = bg;
          ctx.beginPath();
          ctx.moveTo(x0, 0);
          ctx.lineTo(x0 + beamW, 0);
          ctx.lineTo(x0 + beamW + h * 0.72, h * 0.92);
          ctx.lineTo(x0 + h * 0.56, h * 0.92);
          ctx.closePath();
          ctx.fill();
        }
      }
      ctx.restore();

      // 5. Graceful soaring sky-birds in upper atmosphere
      ctx.save();
      ctx.strokeStyle = light.stars > 0.5 ? 'rgba(220, 236, 255, 0.48)' : 'rgba(56, 86, 126, 0.48)';
      ctx.lineWidth = 1.6;
      ctx.lineCap = 'round';
      for (let i = 0; i < this.birds.length; i++) {
        const bd = this.birds[i];
        const bx = ((bd.baseX + state.time * bd.speed) % 1.16 - 0.08) * w;
        const by = bd.baseY * h + Math.sin(state.time * 0.9 + bd.phase) * 14;
        const flap = Math.sin(state.time * 4.8 + bd.phase) * bd.size * 0.55;
        ctx.beginPath();
        ctx.moveTo(bx - bd.size, by - flap);
        ctx.quadraticCurveTo(bx - bd.size * 0.35, by - bd.size * 0.55, bx, by);
        ctx.quadraticCurveTo(bx + bd.size * 0.35, by - bd.size * 0.55, bx + bd.size, by - flap);
        ctx.stroke();
      }
      ctx.restore();

      // 6. Soft painted warm atmospheric horizon mist bands (zero geometric cloud ovals!)
      const haze = ctx.createLinearGradient(0, h * 0.58, 0, h);
      haze.addColorStop(0, 'rgba(255, 250, 240, 0)');
      haze.addColorStop(0.65, light.hazeCol);
      haze.addColorStop(1, light.hazeCol);
      ctx.fillStyle = haze;
      ctx.fillRect(0, h * 0.58, w, h * 0.42);
    }

    drawIslandPaths(ctx, isl, cam) {
      const samples = ISLAND_PATHS[isl.id];
      if (!samples || !samples.length) return;
      for (let i = 0; i < samples.length; i++) {
        const sp = samples[i];
        const img = Atlas.images[sp.variant];
        if (!img) continue;
        const p = this.project(sp.x, sp.y, isl.z + 0.4, cam);
        const w = 44 * sp.scale * cam.zoom;
        const h = w * 0.78;
        ctx.save();
        ctx.translate(p.sx, p.sy);
        ctx.globalAlpha = 0.92;
        ctx.drawImage(img, -w * 0.5, -h * 0.5, w, h);
        ctx.restore();
      }
    }

    traceSmoothClosed(ctx, pts, yOff) {
      const n = pts.length;
      const oy = yOff || 0;
      const firstMx = (pts[n - 1].sx + pts[0].sx) * 0.5;
      const firstMy = (pts[n - 1].sy + pts[0].sy) * 0.5 + oy;
      ctx.beginPath();
      ctx.moveTo(firstMx, firstMy);
      for (let i = 0; i < n; i++) {
        const next = pts[(i + 1) % n];
        const mx = (pts[i].sx + next.sx) * 0.5;
        const my = (pts[i].sy + next.sy) * 0.5 + oy;
        ctx.quadraticCurveTo(pts[i].sx, pts[i].sy + oy, mx, my);
      }
      ctx.closePath();
    }

    drawIsland(ctx, isl, cam, state) {
      const poly = isl.poly;
      const n = poly.length;
      const depth = (isl.cliffDepth || 68) * 1.32;
      const harmony = BIOME_HARMONY[isl.id] || BIOME_HARMONY.sunmeadow;

      // Quick frustum cull
      const cp = this.project(isl.x, isl.y, isl.z, cam);
      const maxR = (isl.radius + 140) * cam.zoom;
      if (cp.sx + maxR < -80 || cp.sx - maxR > this.viewW + 80 || cp.sy + maxR < -140 || cp.sy - maxR > this.viewH + 190) {
        return;
      }

      Atlas.ensurePatterns(ctx);
      const cliffPat = Atlas.patterns.cliff;
      const meadowPat = Atlas.patterns.meadow;

      if (cliffPat && typeof DOMMatrix !== 'undefined') {
        const sc = cam.zoom * 0.34;
        cliffPat.setTransform(new DOMMatrix().translate(cp.sx, cp.sy).scale(sc, sc));
      }

      const topPts = new Array(n);
      const midPts = new Array(n);
      const botPts = new Array(n);
      for (let i = 0; i < n; i++) {
        const vx = poly[i].x;
        const vy = poly[i].y;
        topPts[i] = this.project(vx, vy, isl.z, cam);
        const mx = isl.x + (vx - isl.x) * 0.87;
        const my = isl.y + (vy - isl.y) * 0.87;
        midPts[i] = this.project(mx, my, isl.z - depth * 0.45, cam);
        const bx = isl.x + (vx - isl.x) * 0.56;
        const by = isl.y + (vy - isl.y) * 0.56;
        botPts[i] = this.project(bx, by, isl.z - depth * 0.98, cam);
      }

      // 1. Stepped underside rock strata keel (clipped with tex_cliff + deep underside AO shadow)
      const strataTiers = [
        { frac: 1.0,  scale: 0.40, shade: 'rgba(26, 30, 56, 0.68)' },
        { frac: 0.80, scale: 0.62, shade: 'rgba(34, 34, 62, 0.50)' },
        { frac: 0.56, scale: 0.80, shade: 'rgba(42, 36, 58, 0.30)' }
      ];
      for (let t = 0; t < strataTiers.length; t++) {
        const tier = strataTiers[t];
        const zLayer = isl.z - tier.frac * depth;
        ctx.save();
        ctx.beginPath();
        for (let i = 0; i < n; i++) {
          const vx = isl.x + (poly[i].x - isl.x) * tier.scale;
          const vy = isl.y + (poly[i].y - isl.y) * tier.scale;
          const p = this.project(vx, vy, zLayer, cam);
          if (i === 0) ctx.moveTo(p.sx, p.sy);
          else ctx.lineTo(p.sx, p.sy);
        }
        ctx.closePath();
        ctx.fillStyle = cliffPat || isl.cliffDark;
        ctx.fill();
        ctx.fillStyle = harmony.cliffTint;
        ctx.fill();
        ctx.fillStyle = tier.shade;
        ctx.fill();
        ctx.strokeStyle = 'rgba(28, 22, 24, 0.34)';
        ctx.lineWidth = Math.max(1, 1.3 * cam.zoom);
        ctx.stroke();
        ctx.restore();
      }

      // 2. Front-facing sculpted multi-faceted 3D cliff wall panels (upper + lower strata!)
      for (let i = 0; i < n; i++) {
        const j = (i + 1) % n;
        const a = topPts[i], b = topPts[j];
        if ((a.ry + b.ry) * 0.5 <= cp.ry - 14) continue;

        const ma = midPts[i], mb = midPts[j];
        const ba = botPts[i], bb = botPts[j];

        const ex = b.sx - a.sx;
        const ey = b.sy - a.sy;
        const elen = Math.hypot(ex, ey) || 1;
        const nx = -ey / elen;
        const ny = ex / elen;
        const sunDot = nx * -0.78 + ny * -0.45;
        const isLit = sunDot > 0.05;

        ctx.save();
        ctx.beginPath();
        ctx.moveTo(ma.sx, ma.sy);
        ctx.lineTo(mb.sx, mb.sy);
        ctx.lineTo(bb.sx, bb.sy);
        ctx.lineTo(ba.sx, ba.sy);
        ctx.closePath();
        ctx.fillStyle = cliffPat || isl.cliffDark;
        ctx.fill();
        ctx.fillStyle = harmony.cliffTint;
        ctx.fill();
        ctx.fillStyle = isLit ? 'rgba(42, 46, 74, 0.24)' : 'rgba(28, 38, 68, 0.46)';
        ctx.fill();
        ctx.strokeStyle = 'rgba(34, 24, 20, 0.26)';
        ctx.lineWidth = Math.max(0.8, 1.1 * cam.zoom);
        ctx.stroke();
        ctx.restore();

        ctx.save();
        ctx.beginPath();
        ctx.moveTo(a.sx, a.sy);
        ctx.lineTo(b.sx, b.sy);
        ctx.lineTo(mb.sx, mb.sy);
        ctx.lineTo(ma.sx, ma.sy);
        ctx.closePath();
        ctx.fillStyle = cliffPat || isl.cliffLight;
        ctx.fill();
        ctx.fillStyle = harmony.cliffTint;
        ctx.fill();
        ctx.fillStyle = isLit
          ? 'rgba(255, 228, 174, 0.22)'
          : 'rgba(38, 54, 92, 0.34)';
        ctx.fill();
        const lipGrad = ctx.createLinearGradient(0, Math.min(a.sy, b.sy), 0, Math.max(a.sy, b.sy) + 14 * cam.zoom);
        lipGrad.addColorStop(0, 'rgba(22, 30, 18, 0.42)');
        lipGrad.addColorStop(1, 'rgba(22, 30, 18, 0)');
        ctx.fillStyle = lipGrad;
        ctx.fill();

        ctx.strokeStyle = 'rgba(42, 28, 18, 0.24)';
        ctx.lineWidth = Math.max(0.8, 1.1 * cam.zoom);
        ctx.stroke();
        ctx.restore();

        // Lush ivy-like flowering vines cascading down the rock face
        if ((i + isl.seed) % 2 === 0) {
          const mx = (a.sx + b.sx) * 0.5;
          const my = (a.sy + b.sy) * 0.5 + 4 * cam.zoom;
          const cliffSpan = Math.max(14 * cam.zoom, Math.min(34 * cam.zoom, ((ma.sy + mb.sy) * 0.5 - my) * 0.85));
          const sway = Math.sin(state.time * 1.8 + i * 1.3 + isl.seed) * 2.2 * cam.zoom;

          ctx.save();
          ctx.strokeStyle = '#336E3E';
          ctx.lineWidth = Math.max(1.4, 2.0 * cam.zoom);
          ctx.lineCap = 'round';
          ctx.beginPath();
          ctx.moveTo(mx, my);
          ctx.bezierCurveTo(mx - 3 * cam.zoom, my + cliffSpan * 0.35, mx + sway + 2 * cam.zoom, my + cliffSpan * 0.7, mx + sway, my + cliffSpan);
          ctx.stroke();

          for (let lf = 0; lf <= 4; lf++) {
            const ft = lf / 4.2;
            const lx = mx + sway * ft + Math.sin(lf * 1.8) * 1.8 * cam.zoom;
            const ly = my + cliffSpan * ft;
            const lSz = (3.4 - ft * 1.2) * cam.zoom;
            ctx.fillStyle = lf % 2 === 0 ? '#4B964E' : '#72C25E';
            ctx.beginPath();
            ctx.ellipse(lx - lSz * 0.65, ly, lSz, lSz * 0.62, -0.45, 0, Math.PI * 2);
            ctx.ellipse(lx + lSz * 0.65, ly + lSz * 0.25, lSz * 0.9, lSz * 0.58, 0.45, 0, Math.PI * 2);
            ctx.fill();
          }

          if ((i + isl.seed) % 4 === 0) {
            ctx.fillStyle = harmony.vineBloom;
            ctx.beginPath();
            ctx.arc(mx + sway * 0.55 - 2 * cam.zoom, my + cliffSpan * 0.52, 2.0 * cam.zoom, 0, Math.PI * 2);
            ctx.arc(mx + sway * 0.82 + 1.5 * cam.zoom, my + cliffSpan * 0.78, 1.8 * cam.zoom, 0, Math.PI * 2);
            ctx.fill();
          }
          ctx.restore();
        }
      }

      // 3. Organic smoothed beveled overhang grass lip hugging the cliff edge
      ctx.save();
      this.traceSmoothClosed(ctx, topPts, 6.0 * cam.zoom);
      ctx.fillStyle = harmony.rim;
      ctx.fill();
      ctx.strokeStyle = 'rgba(26, 48, 22, 0.44)';
      ctx.lineWidth = Math.max(1, 1.4 * cam.zoom);
      ctx.stroke();
      ctx.restore();

      // 4. World-locked painted tex_meadow.webp top plateau + biome harmonization + sunlit glow!
      ctx.save();
      this.traceSmoothClosed(ctx, topPts, 0);
      ctx.clip();

      if (meadowPat && typeof DOMMatrix !== 'undefined') {
        const orig = this.project(0, 0, isl.z, cam);
        const texScale = 0.42;
        const m = new DOMMatrix([
          cam.cosY * cam.zoom * texScale,
          cam.sinY * PITCH * cam.zoom * texScale,
          -cam.sinY * cam.zoom * texScale,
          cam.cosY * PITCH * cam.zoom * texScale,
          orig.sx,
          orig.sy
        ]);
        meadowPat.setTransform(m);
        ctx.fillStyle = meadowPat;
        ctx.fillRect(cp.sx - maxR, cp.sy - maxR, maxR * 2, maxR * 2);
      } else {
        ctx.fillStyle = isl.grassTop;
        ctx.fill();
      }

      // Gentle biome color wash
      ctx.fillStyle = harmony.wash;
      ctx.fillRect(cp.sx - maxR, cp.sy - maxR, maxR * 2, maxR * 2);

      // Warm top-left sunlight bloom across the meadow surface
      const sunRad = isl.radius * 1.15 * cam.zoom;
      const sunGrad = ctx.createRadialGradient(
        cp.sx - sunRad * 0.38, cp.sy - sunRad * 0.30, sunRad * 0.05,
        cp.sx, cp.sy, sunRad
      );
      sunGrad.addColorStop(0, 'rgba(255, 248, 198, 0.22)');
      sunGrad.addColorStop(0.65, 'rgba(255, 244, 190, 0.02)');
      sunGrad.addColorStop(1, 'rgba(22, 54, 42, 0.20)');
      ctx.fillStyle = sunGrad;
      ctx.fillRect(cp.sx - maxR, cp.sy - maxR, maxR * 2, maxR * 2);

      // 5. Flagstone garden footpaths on top of meadow (clipped cleanly inside island!)
      this.drawIslandPaths(ctx, isl, cam);

      // 6. Sculpted Flagstone Boss & Shrine Plazas
      if (isl.plaza) {
        const pp = this.project(isl.plaza.x, isl.plaza.y, isl.z + 0.5, cam);
        const rx = isl.plaza.r * cam.zoom;
        const ry = rx * PITCH;

        // Soft mossy outer curb shadow
        ctx.fillStyle = 'rgba(34, 52, 28, 0.34)';
        ctx.beginPath();
        ctx.ellipse(pp.sx + 2 * cam.zoom, pp.sy + 3 * cam.zoom, rx * 1.05, ry * 1.05, 0, 0, Math.PI * 2);
        ctx.fill();

        // Carved limestone medallion base
        ctx.save();
        ctx.beginPath();
        ctx.ellipse(pp.sx, pp.sy, rx, ry, 0, 0, Math.PI * 2);
        ctx.clip();
        ctx.fillStyle = cliffPat || '#DCD3BE';
        ctx.fill();
        ctx.fillStyle = 'rgba(244, 236, 214, 0.62)';
        ctx.fill();

        // Subtle radial flagstone joint lines
        ctx.strokeStyle = 'rgba(110, 96, 78, 0.32)';
        ctx.lineWidth = Math.max(1, 1.3 * cam.zoom);
        for (let s = 0; s < 12; s++) {
          const a = (s / 12) * Math.PI * 2 - cam.yaw;
          ctx.beginPath();
          ctx.moveTo(pp.sx + Math.cos(a) * rx * 0.36, pp.sy + Math.sin(a) * ry * 0.36);
          ctx.lineTo(pp.sx + Math.cos(a) * rx * 0.98, pp.sy + Math.sin(a) * ry * 0.98);
          ctx.stroke();
        }
        ctx.restore();

        // Carved stone outer rim ring
        ctx.strokeStyle = '#9D927D';
        ctx.lineWidth = Math.max(1.8, 2.8 * cam.zoom);
        ctx.beginPath();
        ctx.ellipse(pp.sx, pp.sy, rx, ry, 0, 0, Math.PI * 2);
        ctx.stroke();

        // Inner sculpted border groove
        ctx.strokeStyle = 'rgba(128, 114, 92, 0.52)';
        ctx.lineWidth = Math.max(1.2, 1.8 * cam.zoom);
        ctx.beginPath();
        ctx.ellipse(pp.sx, pp.sy, rx * 0.84, ry * 0.84, 0, 0, Math.PI * 2);
        ctx.stroke();

        // Subtle glowing turquoise wind-rune circle
        const runePulse = 0.55 + 0.22 * Math.sin(state.time * 2.4 + isl.seed);
        ctx.strokeStyle = `rgba(74, 220, 206, ${runePulse.toFixed(2)})`;
        ctx.lineWidth = Math.max(1.6, 2.4 * cam.zoom);
        ctx.beginPath();
        ctx.ellipse(pp.sx, pp.sy, rx * 0.66, ry * 0.66, 0, 0, Math.PI * 2);
        ctx.stroke();

        // Delicate rune ticks around circle
        ctx.strokeStyle = `rgba(176, 255, 246, ${(runePulse * 0.85).toFixed(2)})`;
        ctx.lineWidth = Math.max(1, 1.4 * cam.zoom);
        for (let k = 0; k < 8; k++) {
          const a = (k / 8) * Math.PI * 2 + state.time * 0.12 - cam.yaw;
          ctx.beginPath();
          ctx.moveTo(pp.sx + Math.cos(a) * rx * 0.58, pp.sy + Math.sin(a) * ry * 0.58);
          ctx.lineTo(pp.sx + Math.cos(a) * rx * 0.72, pp.sy + Math.sin(a) * ry * 0.72);
          ctx.stroke();
        }
      }

      // 7. Organic Irregular Spring Pools connected directly to Cliff-Edge Outlet Creeks!
      if (isl.ponds) {
        const wfs = state.world && state.world.waterfalls ? state.world.waterfalls : [];
        for (let k = 0; k < isl.ponds.length; k++) {
          const pond = isl.ponds[k];
          const pp = this.project(pond.x, pond.y, isl.z + 0.5, cam);
          const rx = pond.r * cam.zoom;
          const ry = rx * PITCH;
          const pSeed = isl.seed * 3.1 + k * 2.3;

          // Pair pond with its nearby waterfall lip on this island (if any)
          let linkedWf = null;
          let bestWfD = pond.r + 78;
          for (let w = 0; w < wfs.length; w++) {
            const wf = wfs[w];
            if (state.world.islands[wf.islIdx || 0] !== isl) continue;
            const d = Math.hypot(wf.x - pond.x, wf.y - pond.y);
            if (d < bestWfD) {
              bestWfD = d;
              linkedWf = wf;
            }
          }

          const outAng = linkedWf ? Math.atan2(linkedWf.y - pond.y, linkedWf.x - pond.x) : null;

          // Build organic irregular world-space contour points (rotates naturally in 3D!)
          const segs = 22;
          const outerBankPts = new Array(segs);
          const innerBankPts = new Array(segs);
          const waterPts = new Array(segs);
          for (let s = 0; s < segs; s++) {
            const a = (s / segs) * Math.PI * 2;
            let wob = 1.0
              + 0.11 * Math.sin(a * 2 + pSeed)
              + 0.08 * Math.cos(a * 3 - pSeed * 1.4)
              + 0.045 * Math.sin(a * 5 + pSeed * 0.7);
            if (outAng !== null) {
              // Gentle outward taper toward the outlet creek & tidy inward cove on opposite shore
              const align = Math.cos(a - outAng);
              if (align > 0.35) wob += 0.14 * Math.pow((align - 0.35) / 0.65, 2);
              else if (align < -0.25) wob -= 0.07 * Math.pow((-align - 0.25) / 0.75, 2);
            }
            const rW = pond.r * wob;
            const ca = Math.cos(a), sa = Math.sin(a);
            outerBankPts[s] = this.project(pond.x + ca * (rW + 9.5), pond.y + sa * (rW + 9.5), isl.z + 0.5, cam);
            innerBankPts[s] = this.project(pond.x + ca * (rW + 4.2), pond.y + sa * (rW + 4.2), isl.z + 0.5, cam);
            waterPts[s] = this.project(pond.x + ca * rW, pond.y + sa * rW, isl.z + 0.5, cam);
          }

          // 7a. Soft damp-moss outer bank halo & warm earthy shoreline collar
          ctx.save();
          this.traceSmoothClosed(ctx, outerBankPts, 1.2 * cam.zoom);
          ctx.fillStyle = 'rgba(66, 108, 52, 0.36)';
          ctx.fill();
          this.traceSmoothClosed(ctx, innerBankPts, 0.6 * cam.zoom);
          ctx.fillStyle = '#558B47';
          ctx.fill();
          ctx.restore();

          // 7b. Flowing mossy outlet creek bed connecting pond smoothly to waterfall lip!
          let creekLeft = null;
          let creekRight = null;
          let creekMid = null;
          if (linkedWf) {
            const dx = linkedWf.x - pond.x;
            const dy = linkedWf.y - pond.y;
            const dLen = Math.hypot(dx, dy) || 1;
            const ux = dx / dLen, uy = dy / dLen;
            const nx = -uy, ny = ux;
            const steps = 6;
            creekLeft = [];
            creekRight = [];
            creekMid = [];
            const creekBankLeft = [];
            const creekBankRight = [];
            for (let st = 0; st <= steps; st++) {
              const t = st / steps;
              // Start deep inside pond mouth and curve smoothly to waterfall cliff lip + slight lip spill
              const dist = pond.r * 0.42 + (dLen + 11 - pond.r * 0.42) * t;
              const bend = Math.sin(t * Math.PI) * 7.5 * (k % 2 === 0 ? 1 : -1);
              const mx = pond.x + ux * dist + nx * bend;
              const my = pond.y + uy * dist + ny * bend;
              const halfW = (linkedWf.width * 0.54) * (1.18 - t * 0.24);
              const bankW = halfW + 6.5;
              creekMid.push(this.project(mx, my, isl.z + 0.5, cam));
              creekLeft.push(this.project(mx - nx * halfW, my - ny * halfW, isl.z + 0.5, cam));
              creekRight.push(this.project(mx + nx * halfW, my + ny * halfW, isl.z + 0.5, cam));
              creekBankLeft.push(this.project(mx - nx * bankW, my - ny * bankW, isl.z + 0.5, cam));
              creekBankRight.push(this.project(mx + nx * bankW, my + ny * bankW, isl.z + 0.5, cam));
            }

            // Mossy earth channel bed flanking the outlet creek
            ctx.save();
            ctx.beginPath();
            ctx.moveTo(creekBankLeft[0].sx, creekBankLeft[0].sy);
            for (let st = 1; st <= steps; st++) ctx.lineTo(creekBankLeft[st].sx, creekBankLeft[st].sy);
            for (let st = steps; st >= 0; st--) ctx.lineTo(creekBankRight[st].sx, creekBankRight[st].sy);
            ctx.closePath();
            ctx.fillStyle = '#558B47';
            ctx.fill();

            // Painted river pebbles along both mossy creek banks
            for (let st = 1; st < steps; st++) {
              for (const bPt of [creekBankLeft[st], creekBankRight[st]]) {
                const pr = (3.4 + ((st + k) % 2) * 1.4) * cam.zoom;
                ctx.fillStyle = st % 2 === 0 ? '#7D725B' : '#A69B84';
                ctx.beginPath();
                ctx.ellipse(bPt.sx, bPt.sy, pr, pr * 0.64, st * 0.5, 0, Math.PI * 2);
                ctx.fill();
                ctx.fillStyle = '#558B47';
                ctx.beginPath();
                ctx.ellipse(bPt.sx - pr * 0.15, bPt.sy - pr * 0.26, pr * 0.65, pr * 0.34, 0, 0, Math.PI * 2);
                ctx.fill();
              }
            }
            ctx.restore();
          }

          // 7c. Soft damp-earth stone bedding under outer rim (foreground stones & reeds drawn after water!)
          // 7d. Clip and paint sunlit aquamarine-to-cerulean spring pool + connected creek water!
          ctx.save();
          ctx.beginPath();
          // Trace smooth organic pond contour
          const firstMx = (waterPts[segs - 1].sx + waterPts[0].sx) * 0.5;
          const firstMy = (waterPts[segs - 1].sy + waterPts[0].sy) * 0.5;
          ctx.moveTo(firstMx, firstMy);
          for (let s = 0; s < segs; s++) {
            const next = waterPts[(s + 1) % segs];
            ctx.quadraticCurveTo(waterPts[s].sx, waterPts[s].sy, (waterPts[s].sx + next.sx) * 0.5, (waterPts[s].sy + next.sy) * 0.5);
          }
          ctx.closePath();

          // Deep sunlit cerulean heart fading softly into shallow aquamarine shoreline
          const wg = ctx.createRadialGradient(
            pp.sx + rx * 0.06, pp.sy + ry * 0.08, rx * 0.08,
            pp.sx, pp.sy, rx * 1.08
          );
          wg.addColorStop(0, '#185D95');
          wg.addColorStop(0.50, '#2993C6');
          wg.addColorStop(0.84, '#5CD4C4');
          wg.addColorStop(1, '#8BE8D2');
          ctx.fillStyle = wg;
          ctx.fill();

          ctx.save();
          ctx.clip();

          // Subtle shallow-water inner shoreline glow
          ctx.strokeStyle = 'rgba(168, 244, 224, 0.36)';
          ctx.lineWidth = Math.max(1.8, 2.8 * cam.zoom);
          ctx.stroke();

          // Gentle top-left sky reflection bloom
          const skyRef = ctx.createRadialGradient(
            pp.sx - rx * 0.32, pp.sy - ry * 0.28, rx * 0.05,
            pp.sx - rx * 0.22, pp.sy - ry * 0.2, rx * 0.62
          );
          skyRef.addColorStop(0, 'rgba(232, 252, 255, 0.34)');
          skyRef.addColorStop(1, 'rgba(232, 252, 255, 0)');
          ctx.fillStyle = skyRef;
          ctx.fillRect(pp.sx - rx * 1.4, pp.sy - ry * 1.4, rx * 2.8, ry * 2.8);

          // Animated concentric water ripples inside spring pool
          for (let rp = 0; rp < 2; rp++) {
            const frac = (state.time * 0.42 + rp * 0.5 + k * 0.3) % 1;
            ctx.strokeStyle = `rgba(228, 253, 255, ${(0.44 * (1 - frac)).toFixed(2)})`;
            ctx.lineWidth = Math.max(1, 1.4 * cam.zoom);
            ctx.beginPath();
            ctx.ellipse(
              pp.sx - rx * 0.08, pp.sy - ry * 0.06,
              rx * (0.18 + frac * 0.52), ry * (0.18 + frac * 0.52),
              0, 0, Math.PI * 2
            );
            ctx.stroke();
          }

          // Floating emerald lily pads with shadows & pink/cream blossoms
          const pads = [
            { ox: -0.40, oy: 0.20, r: 0.16, bloom: '#FFAED0' },
            { ox: 0.32,  oy: -0.22, r: 0.15, bloom: '#FFF5D2' },
            { ox: -0.14, oy: -0.32, r: 0.12, bloom: null }
          ];
          for (let lp = 0; lp < pads.length; lp++) {
            const pd = pads[lp];
            const drift = Math.sin(state.time * 1.4 + lp * 2 + k) * 1.5 * cam.zoom;
            const lx = pp.sx + pd.ox * rx + drift;
            const ly = pp.sy + pd.oy * ry;
            const lr = rx * pd.r;
            // Soft water drop shadow under pad
            ctx.fillStyle = 'rgba(18, 56, 82, 0.28)';
            ctx.beginPath();
            ctx.ellipse(lx + 1.2 * cam.zoom, ly + 1.4 * cam.zoom, lr, lr * PITCH, 0, 0, Math.PI * 2);
            ctx.fill();
            // Sunlit emerald pad
            const lpg = ctx.createRadialGradient(lx - lr * 0.25, ly - lr * 0.2, lr * 0.08, lx, ly, lr);
            lpg.addColorStop(0, '#72CA68');
            lpg.addColorStop(1, '#3D8E46');
            ctx.fillStyle = lpg;
            ctx.beginPath();
            ctx.moveTo(lx, ly);
            ctx.ellipse(lx, ly, lr, lr * PITCH, 0, 0.32, Math.PI * 2 - 0.16);
            ctx.closePath();
            ctx.fill();
            if (pd.bloom) {
              ctx.fillStyle = pd.bloom;
              for (let ptA = 0; ptA < 5; ptA++) {
                const ba = (ptA / 5) * Math.PI * 2;
                ctx.beginPath();
                ctx.ellipse(
                  lx + lr * 0.08 + Math.cos(ba) * lr * 0.2,
                  ly - lr * 0.12 + Math.sin(ba) * lr * 0.14,
                  lr * 0.22, lr * 0.13, ba, 0, Math.PI * 2
                );
                ctx.fill();
              }
              ctx.fillStyle = '#FFE478';
              ctx.beginPath();
              ctx.arc(lx + lr * 0.08, ly - lr * 0.12, lr * 0.13, 0, Math.PI * 2);
              ctx.fill();
            }
          }

          // Sunlit water glints
          ctx.fillStyle = 'rgba(255, 253, 236, 0.72)';
          const sh = Math.sin(state.time * 2.8 + k) * 3.2 * cam.zoom;
          ctx.beginPath();
          ctx.ellipse(pp.sx - rx * 0.24 + sh, pp.sy - ry * 0.24, rx * 0.14, 1.7 * cam.zoom, 0, 0, Math.PI * 2);
          ctx.ellipse(pp.sx + rx * 0.14 - sh, pp.sy + ry * 0.20, rx * 0.10, 1.4 * cam.zoom, 0, 0, Math.PI * 2);
          ctx.fill();
          ctx.restore();
          ctx.restore();

          // 7e. Paint flowing aquamarine-cerulean water & animated foam ribbons down the outlet creek!
          if (creekLeft && creekRight && creekMid) {
            const steps = creekMid.length - 1;
            ctx.save();
            const cGrad = ctx.createLinearGradient(
              creekMid[0].sx, creekMid[0].sy,
              creekMid[steps].sx, creekMid[steps].sy
            );
            cGrad.addColorStop(0, 'rgba(42, 150, 200, 0)');
            cGrad.addColorStop(0.28, '#3CAFD4');
            cGrad.addColorStop(0.72, '#58CCE2');
            cGrad.addColorStop(1, '#A6F2FA');
            ctx.fillStyle = cGrad;
            ctx.beginPath();
            ctx.moveTo(creekLeft[0].sx, creekLeft[0].sy);
            for (let st = 1; st <= steps; st++) ctx.lineTo(creekLeft[st].sx, creekLeft[st].sy);
            for (let st = steps; st >= 0; st--) ctx.lineTo(creekRight[st].sx, creekRight[st].sy);
            ctx.closePath();
            ctx.fill();

            // Soft shallow foam edge along outer creek banks (starting past pond mouth!)
            ctx.strokeStyle = 'rgba(220, 253, 255, 0.56)';
            ctx.lineWidth = Math.max(1.0, 1.6 * cam.zoom);
            ctx.beginPath();
            for (let st = 2; st <= steps; st++) {
              if (st === 2) ctx.moveTo(creekLeft[st].sx, creekLeft[st].sy);
              else ctx.lineTo(creekLeft[st].sx, creekLeft[st].sy);
            }
            ctx.stroke();
            ctx.beginPath();
            for (let st = 2; st <= steps; st++) {
              if (st === 2) ctx.moveTo(creekRight[st].sx, creekRight[st].sy);
              else ctx.lineTo(creekRight[st].sx, creekRight[st].sy);
            }
            ctx.stroke();

            // Animated sparkling white flow streaks streaming into the waterfall lip
            ctx.strokeStyle = 'rgba(248, 254, 255, 0.86)';
            ctx.lineCap = 'round';
            ctx.lineWidth = Math.max(1.2, 2.0 * cam.zoom);
            for (let fl = 0; fl < 3; fl++) {
              const frac = (state.time * 1.15 + fl * 0.33 + k * 0.2) % 1;
              const startStep = 1;
              const span = steps - startStep;
              const idx0 = Math.min(steps - 1, startStep + Math.floor(frac * span));
              const sub = frac * span - Math.floor(frac * span);
              const fx0 = creekMid[idx0].sx + (creekMid[idx0 + 1].sx - creekMid[idx0].sx) * sub;
              const fy0 = creekMid[idx0].sy + (creekMid[idx0 + 1].sy - creekMid[idx0].sy) * sub;
              const idx1 = Math.min(steps, idx0 + 1);
              const off = (fl - 1) * 2.5 * cam.zoom;
              ctx.globalAlpha = 0.82 * Math.sin(frac * Math.PI);
              ctx.beginPath();
              ctx.moveTo(fx0 + off, fy0);
              ctx.lineTo(creekMid[idx1].sx + off, creekMid[idx1].sy);
              ctx.stroke();
            }
            ctx.restore();
          }

          // 7f. Painted mossy shoreline pebbles, reeds & wildflower tufts nestled on the natural bank rim
          for (let pb = 0; pb < segs; pb++) {
            const a = (pb / segs) * Math.PI * 2;
            if (outAng !== null) {
              const diff = Math.atan2(Math.sin(a - outAng), Math.cos(a - outAng));
              if (Math.abs(diff) < 0.48) continue; // Keep outlet creek mouth open!
            }
            const pt = innerBankPts[pb];
            const pr = (3.4 + ((pb * 7 + k * 3) % 4) * 1.25) * cam.zoom;
            // Warm weathered river stone (#7D725B / #A99E88)
            ctx.fillStyle = pb % 3 === 0 ? '#7D725B' : (pb % 3 === 1 ? '#A99E88' : '#8C816A');
            ctx.beginPath();
            ctx.ellipse(pt.sx, pt.sy, pr * 1.14, pr * 0.68, a * 0.35, 0, Math.PI * 2);
            ctx.fill();
            // Mossy cap (#558B47) or warm sunlit stone top highlight
            ctx.fillStyle = pb % 2 === 0 ? '#558B47' : 'rgba(232, 224, 200, 0.56)';
            ctx.beginPath();
            ctx.ellipse(pt.sx - pr * 0.2, pt.sy - pr * 0.24, pr * 0.68, pr * 0.36, a * 0.2, 0, Math.PI * 2);
            ctx.fill();

            // Delicate painted shoreline reeds & tiny wildflower tufts on select clusters
            if ((pb + k) % 4 === 0) {
              const opt = outerBankPts[pb];
              ctx.save();
              ctx.strokeStyle = '#3C7840';
              ctx.lineWidth = Math.max(1.1, 1.55 * cam.zoom);
              ctx.lineCap = 'round';
              for (let rd = -1; rd <= 1; rd++) {
                const sway = Math.sin(state.time * 2.1 + pb + rd) * 1.4 * cam.zoom;
                const rh = (8.0 + (rd === 0 ? 3.4 : 0)) * cam.zoom;
                ctx.beginPath();
                ctx.moveTo(opt.sx + rd * 2.2 * cam.zoom, opt.sy);
                ctx.quadraticCurveTo(opt.sx + rd * 3.6 * cam.zoom + sway, opt.sy - rh * 0.6, opt.sx + rd * 4.5 * cam.zoom + sway, opt.sy - rh);
                ctx.stroke();
              }
              // Tiny cream/pink bank wildflower tufts
              ctx.fillStyle = pb % 2 === 0 ? '#FFF2A6' : '#FFB8D4';
              ctx.beginPath();
              ctx.arc(opt.sx - 3.2 * cam.zoom, opt.sy - 2.2 * cam.zoom, 1.8 * cam.zoom, 0, Math.PI * 2);
              ctx.arc(opt.sx + 2.8 * cam.zoom, opt.sy - 1.4 * cam.zoom, 1.6 * cam.zoom, 0, Math.PI * 2);
              ctx.fill();
              ctx.restore();
            }
          }
        }
      }

      // 8. Delicate painted wildflower tufts
      if (isl.decals) {
        for (let d = 0; d < isl.decals.length; d++) {
          const dc = isl.decals[d];
          const dp = this.project(dc.x, dc.y, isl.z + 0.5, cam);
          const r = dc.s * 0.42 * cam.zoom;
          ctx.fillStyle = 'rgba(42, 92, 42, 0.5)';
          ctx.beginPath();
          ctx.ellipse(dp.sx, dp.sy + r * 0.6, r * 1.35, r * 0.6, 0, 0, Math.PI * 2);
          ctx.fill();
          ctx.fillStyle = dc.col;
          ctx.beginPath();
          ctx.arc(dp.sx - r * 0.55, dp.sy, r * 0.62, 0, Math.PI * 2);
          ctx.arc(dp.sx + r * 0.55, dp.sy - r * 0.2, r * 0.58, 0, Math.PI * 2);
          ctx.arc(dp.sx, dp.sy - r * 0.6, r * 0.55, 0, Math.PI * 2);
          ctx.fill();
        }
      }

      ctx.restore();

      // 9. Crisp sunlit grass highlight along the organic top perimeter edge
      ctx.save();
      this.traceSmoothClosed(ctx, topPts, 0);
      ctx.strokeStyle = harmony.hi;
      ctx.globalAlpha = 0.58;
      ctx.lineWidth = Math.max(1.4, 2.1 * cam.zoom);
      ctx.stroke();
      ctx.restore();
    }

    drawBridge(ctx, br, cam) {
      const steps = 18;
      const dx = br.x2 - br.x1;
      const dy = br.y2 - br.y1;
      const len = Math.hypot(dx, dy) || 1;
      // Horizontal unit normal perpendicular to bridge axis in world XY
      const nx = -dy / len;
      const ny = dx / len;
      const halfW = (br.width || 32) * 0.48;

      const leftDeck = [];
      const rightDeck = [];
      const leftRail = [];
      const rightRail = [];

      for (let i = 0; i <= steps; i++) {
        const t = i / steps;
        const cx = br.x1 + dx * t;
        const cy = br.y1 + dy * t;
        const cz = br.z1 + (br.z2 - br.z1) * t + Math.sin(t * Math.PI) * 9;
        // Catenary rope height sagging gracefully between tall stone end-posts
        const postH = 19;
        const sag = Math.sin(t * Math.PI) * 7.5;
        const rz = cz + postH - sag;

        leftDeck.push(this.project(cx - nx * halfW, cy - ny * halfW, cz, cam));
        rightDeck.push(this.project(cx + nx * halfW, cy + ny * halfW, cz, cam));
        leftRail.push(this.project(cx - nx * halfW, cy - ny * halfW, rz, cam));
        rightRail.push(this.project(cx + nx * halfW, cy + ny * halfW, rz, cam));
      }

      ctx.save();
      ctx.lineJoin = 'round';
      ctx.lineCap = 'round';

      // 1. Dark underside timber support beams
      const beamDrop = 5.5 * cam.zoom;
      ctx.fillStyle = '#5B3D24';
      ctx.beginPath();
      ctx.moveTo(leftDeck[0].sx, leftDeck[0].sy + beamDrop);
      for (let i = 1; i <= steps; i++) ctx.lineTo(leftDeck[i].sx, leftDeck[i].sy + beamDrop);
      for (let i = steps; i >= 0; i--) ctx.lineTo(rightDeck[i].sx, rightDeck[i].sy + beamDrop);
      ctx.closePath();
      ctx.fill();

      // 2. Continuous arched timber planks (shaded individually with warm cedar/oak hues)
      for (let i = 0; i < steps; i++) {
        const l0 = leftDeck[i], l1 = leftDeck[i + 1];
        const r0 = rightDeck[i], r1 = rightDeck[i + 1];
        ctx.fillStyle = i % 3 === 0 ? '#D4A870' : (i % 3 === 1 ? '#C6975E' : '#BE8E54');
        ctx.beginPath();
        ctx.moveTo(l0.sx, l0.sy);
        ctx.lineTo(l1.sx, l1.sy);
        ctx.lineTo(r1.sx, r1.sy);
        ctx.lineTo(r0.sx, r0.sy);
        ctx.closePath();
        ctx.fill();
        ctx.strokeStyle = 'rgba(72, 44, 22, 0.42)';
        ctx.lineWidth = Math.max(0.9, 1.15 * cam.zoom);
        ctx.stroke();
      }

      // 3. Warm wooden side curbs
      ctx.strokeStyle = '#7A4D28';
      ctx.lineWidth = Math.max(1.8, 2.8 * cam.zoom);
      ctx.beginPath();
      for (let i = 0; i <= steps; i++) {
        if (i === 0) ctx.moveTo(leftDeck[i].sx, leftDeck[i].sy);
        else ctx.lineTo(leftDeck[i].sx, leftDeck[i].sy);
      }
      ctx.stroke();
      ctx.beginPath();
      for (let i = 0; i <= steps; i++) {
        if (i === 0) ctx.moveTo(rightDeck[i].sx, rightDeck[i].sy);
        else ctx.lineTo(rightDeck[i].sx, rightDeck[i].sy);
      }
      ctx.stroke();

      // 4. Vertical rope stanchions & twin catenary suspension ropes
      const drawSideRope = (deckPts, railPts) => {
        ctx.strokeStyle = 'rgba(138, 102, 62, 0.78)';
        ctx.lineWidth = Math.max(1, 1.3 * cam.zoom);
        for (let i = 2; i < steps; i += 3) {
          ctx.beginPath();
          ctx.moveTo(deckPts[i].sx, deckPts[i].sy);
          ctx.lineTo(railPts[i].sx, railPts[i].sy);
          ctx.stroke();
        }
        // Main catenary rope
        ctx.strokeStyle = '#E3C388';
        ctx.lineWidth = Math.max(1.6, 2.4 * cam.zoom);
        ctx.beginPath();
        for (let i = 0; i <= steps; i++) {
          if (i === 0) ctx.moveTo(railPts[i].sx, railPts[i].sy);
          else ctx.lineTo(railPts[i].sx, railPts[i].sy);
        }
        ctx.stroke();
        // Rope shadow underline
        ctx.strokeStyle = 'rgba(74, 48, 24, 0.45)';
        ctx.lineWidth = Math.max(0.8, 1.1 * cam.zoom);
        ctx.beginPath();
        for (let i = 0; i <= steps; i++) {
          if (i === 0) ctx.moveTo(railPts[i].sx, railPts[i].sy + 1.4 * cam.zoom);
          else ctx.lineTo(railPts[i].sx, railPts[i].sy + 1.4 * cam.zoom);
        }
        ctx.stroke();
      };
      drawSideRope(leftDeck, leftRail);
      drawSideRope(rightDeck, rightRail);

      // 5. Four carved stone end-posts anchored at both ends
      const postPairs = [
        { b: leftDeck[0], t: leftRail[0] },
        { b: rightDeck[0], t: rightRail[0] },
        { b: leftDeck[steps], t: leftRail[steps] },
        { b: rightDeck[steps], t: rightRail[steps] }
      ];
      for (const ps of postPairs) {
        const pw = 5.5 * cam.zoom;
        ctx.fillStyle = '#B8AF9C';
        ctx.strokeStyle = '#4B4135';
        ctx.lineWidth = Math.max(1, 1.4 * cam.zoom);
        ctx.beginPath();
        ctx.moveTo(ps.b.sx - pw * 0.55, ps.b.sy + 2 * cam.zoom);
        ctx.lineTo(ps.b.sx + pw * 0.55, ps.b.sy + 2 * cam.zoom);
        ctx.lineTo(ps.t.sx + pw * 0.45, ps.t.sy - 2 * cam.zoom);
        ctx.lineTo(ps.t.sx - pw * 0.45, ps.t.sy - 2 * cam.zoom);
        ctx.closePath();
        ctx.fill();
        ctx.stroke();
        // Warm stone & brass cap finial
        ctx.fillStyle = '#E9C46A';
        ctx.beginPath();
        ctx.arc(ps.t.sx, ps.t.sy - 3 * cam.zoom, pw * 0.46, 0, Math.PI * 2);
        ctx.fill();
        ctx.stroke();
      }

      ctx.restore();
    }

    drawWaterfalls(ctx, world, cam, state) {
      for (let i = 0; i < world.waterfalls.length; i++) {
        const wf = world.waterfalls[i];
        const isl = world.islands[wf.islIdx || 0];
        const cp = this.project(isl.x, isl.y, isl.z, cam);
        const top = this.project(wf.x, wf.y, wf.z, cam);
        if (top.ry < cp.ry - 14) continue;
        const bot = this.project(wf.x, wf.y, wf.z - wf.height, cam);
        const rw = wf.width * cam.zoom;
        const h = bot.sy - top.sy;
        const z = cam.zoom;

        ctx.save();

        // Helper to trace an organic undulating liquid water ribbon (zero rigid straight edges!)
        const traceWaterRibbon = (xOffFrac, wTopFrac, wBotFrac, phase, amp, yStartOff) => {
          const steps = 11;
          const left = [];
          const right = [];
          const y0 = top.sy + (yStartOff || 0) * z;
          for (let s = 0; s <= steps; s++) {
            const t = s / steps;
            const y = y0 + (bot.sy - y0) * t;
            const cx = top.sx + xOffFrac * rw + Math.sin(t * 5.2 - state.time * 3.8 + phase) * amp * z * (0.25 + t * 0.75);
            const hw = rw * (wTopFrac + (wBotFrac - wTopFrac) * t) * (1 + 0.09 * Math.sin(t * 8.4 - state.time * 5.2 + phase * 1.4));
            const edgeWave = Math.sin(t * 9.5 - state.time * 6.0 + phase) * 1.3 * z;
            left.push({ x: cx - hw + edgeWave, y });
            right.push({ x: cx + hw - edgeWave * 0.7, y });
          }
          ctx.beginPath();
          ctx.moveTo(left[0].x, left[0].y);
          for (let s = 1; s <= steps; s++) ctx.lineTo(left[s].x, left[s].y);
          for (let s = steps; s >= 0; s--) ctx.lineTo(right[s].x, right[s].y);
          ctx.closePath();
        };

        // 1. Primary wide sunlit cerulean-aqua undulating curtain
        const wg = ctx.createLinearGradient(top.sx, top.sy, top.sx, bot.sy);
        wg.addColorStop(0, 'rgba(138, 236, 255, 0.94)');
        wg.addColorStop(0.32, 'rgba(56, 178, 230, 0.86)');
        wg.addColorStop(0.75, 'rgba(98, 212, 246, 0.66)');
        wg.addColorStop(1, 'rgba(232, 250, 255, 0)');
        ctx.fillStyle = wg;
        traceWaterRibbon(0, 0.56, 0.44, i * 1.7, 2.2, -1.5);
        ctx.fill();

        // 2. Layered secondary split ribbons for organic multi-stream volume
        const rg1 = ctx.createLinearGradient(top.sx, top.sy, top.sx, bot.sy);
        rg1.addColorStop(0, 'rgba(196, 248, 255, 0.82)');
        rg1.addColorStop(0.5, 'rgba(110, 224, 248, 0.68)');
        rg1.addColorStop(1, 'rgba(236, 252, 255, 0)');
        ctx.fillStyle = rg1;
        traceWaterRibbon(-0.22, 0.24, 0.16, i * 2.3 + 1.1, 2.5, 0);
        ctx.fill();
        traceWaterRibbon(0.24, 0.22, 0.15, i * 2.9 + 2.4, 2.6, 1.5);
        ctx.fill();

        // 3. Bright sunlit foam-cream central veil
        const fg = ctx.createLinearGradient(top.sx, top.sy, top.sx, bot.sy);
        fg.addColorStop(0, 'rgba(255, 253, 244, 0.88)');
        fg.addColorStop(0.42, 'rgba(234, 252, 255, 0.64)');
        fg.addColorStop(0.88, 'rgba(244, 253, 255, 0.22)');
        fg.addColorStop(1, 'rgba(255, 255, 255, 0)');
        ctx.fillStyle = fg;
        traceWaterRibbon(0.02, 0.24, 0.16, i * 1.3 + 0.5, 1.8, -2);
        ctx.fill();

        // 4. Painted weathered mossy boulders framing both shoulders of the cliff spill lip
        for (const side of [-1, 1]) {
          const rx = top.sx + side * rw * 0.62;
          const ry = top.sy - 1.5 * z;
          const rockG = ctx.createRadialGradient(rx - 2 * z, ry - 2 * z, 1 * z, rx, ry, 8.5 * z);
          rockG.addColorStop(0, '#B8AF98');
          rockG.addColorStop(0.6, '#7D725B');
          rockG.addColorStop(1, '#584E3E');
          ctx.fillStyle = rockG;
          ctx.beginPath();
          ctx.ellipse(rx, ry, 7.6 * z, 4.8 * z, side * 0.22, 0, Math.PI * 2);
          ctx.fill();
          ctx.fillStyle = '#558B47';
          ctx.beginPath();
          ctx.ellipse(rx - side * 0.8 * z, ry - 2.3 * z, 5.4 * z, 2.6 * z, side * 0.2, 0, Math.PI * 2);
          ctx.fill();
          ctx.fillStyle = '#84C668';
          ctx.beginPath();
          ctx.ellipse(rx - 1.5 * z, ry - 3.0 * z, 2.8 * z, 1.3 * z, 0, 0, Math.PI * 2);
          ctx.fill();
        }

        // 5. Frothy sunlit white-cream tumbling crest arching over the mossy cliff lip
        for (let c = -3; c <= 3; c++) {
          const frac = c / 3;
          const cx = top.sx + frac * rw * 0.44;
          const arch = (1 - frac * frac) * 3.2 * z;
          const bob = Math.sin(state.time * 5.2 + c * 1.3 + i) * 1.3 * z;
          const pr = rw * (0.22 - Math.abs(frac) * 0.05);
          const cg = ctx.createRadialGradient(cx, top.sy - arch - 1 * z + bob, 0.5 * z, cx, top.sy - arch + bob, pr);
          cg.addColorStop(0, '#FFFDF6');
          cg.addColorStop(0.65, 'rgba(232, 252, 255, 0.90)');
          cg.addColorStop(1, 'rgba(180, 240, 255, 0)');
          ctx.fillStyle = cg;
          ctx.beginPath();
          ctx.ellipse(cx, top.sy - arch + bob, pr * 1.12, 5.6 * z, 0, 0, Math.PI * 2);
          ctx.fill();
        }

        // 6. Animated cascading foam streaks & dancing sunlit spray droplets
        ctx.strokeStyle = 'rgba(252, 254, 255, 0.88)';
        ctx.lineCap = 'round';
        ctx.lineWidth = Math.max(1.4, 2.2 * z);
        for (let s = 0; s < 8; s++) {
          const frac = ((state.time * 1.32 + s * 0.135 + i * 0.17) % 1);
          const sy = top.sy + frac * h * 0.88;
          const lane = ((s % 5) - 2) * 0.18;
          const sx = top.sx + lane * rw + Math.sin(frac * 6 + s) * 1.8 * z;
          ctx.globalAlpha = 0.86 * (1 - frac * 0.62);
          ctx.beginPath();
          ctx.moveTo(sx, sy);
          ctx.quadraticCurveTo(sx + Math.sin(s) * 1.5 * z, sy + 6 * z, sx, sy + (11 + (s % 3) * 4) * z);
          ctx.stroke();
        }
        // Sparkling spray droplets near lower half
        ctx.fillStyle = '#FFFDF8';
        for (let dr = 0; dr < 6; dr++) {
          const df = ((state.time * 1.1 + dr * 0.19 + i * 0.3) % 1);
          const dx = bot.sx + (dr % 2 === 0 ? -1 : 1) * rw * (0.34 + df * 0.38);
          const dy = top.sy + h * (0.55 + df * 0.42);
          ctx.globalAlpha = 0.72 * Math.sin(df * Math.PI);
          ctx.beginPath();
          ctx.arc(dx, dy, (1.5 + (dr % 2) * 0.9) * z, 0, Math.PI * 2);
          ctx.fill();
        }
        ctx.globalAlpha = 1;

        // 7. Faint prism rainbow glow arching through the sunlit base spray
        const mistR = rw * (1.18 + 0.12 * Math.sin(state.time * 3.1 + i));
        const rainbowBands = [
          { col: 'rgba(255, 174, 148, 0.25)', rad: 0.96, w: 3.0 },
          { col: 'rgba(255, 232, 142, 0.24)', rad: 0.86, w: 2.8 },
          { col: 'rgba(138, 240, 224, 0.25)', rad: 0.76, w: 2.6 }
        ];
        for (const rb of rainbowBands) {
          ctx.strokeStyle = rb.col;
          ctx.lineWidth = rb.w * z;
          ctx.beginPath();
          ctx.arc(bot.sx + rw * 0.1, bot.sy + 1 * z, mistR * rb.rad, Math.PI * 1.08, Math.PI * 1.92);
          ctx.stroke();
        }

        // 8. Fuller billowing painted mist clouds swirling at the waterfall base
        const mistPuffs = [
          { ox: -0.78, oy: 2,  r: 0.62, a: 0.62 },
          { ox: 0.76,  oy: 3,  r: 0.60, a: 0.60 },
          { ox: -0.40, oy: -2, r: 0.78, a: 0.76 },
          { ox: 0.42,  oy: -1, r: 0.76, a: 0.74 },
          { ox: 0.0,   oy: -4, r: 0.92, a: 0.84 },
          { ox: -0.18, oy: 5,  r: 0.68, a: 0.66 },
          { ox: 0.22,  oy: 6,  r: 0.64, a: 0.64 }
        ];
        for (let m = 0; m < mistPuffs.length; m++) {
          const mp = mistPuffs[m];
          const mx = bot.sx + mp.ox * rw * 0.78 + Math.sin(state.time * 2.2 + m * 1.4 + i) * 3.5 * z;
          const my = bot.sy + mp.oy * z + Math.cos(state.time * 1.9 + m + i) * 1.8 * z;
          const pr = mistR * mp.r;
          const mg = ctx.createRadialGradient(mx - pr * 0.15, my - pr * 0.2, 1 * z, mx, my, pr);
          mg.addColorStop(0, `rgba(255, 253, 248, ${mp.a})`);
          mg.addColorStop(0.55, `rgba(228, 248, 255, ${(mp.a * 0.58).toFixed(2)})`);
          mg.addColorStop(1, 'rgba(228, 248, 255, 0)');
          ctx.fillStyle = mg;
          ctx.beginPath();
          ctx.ellipse(mx, my, pr * 1.08, pr * 0.56, 0, 0, Math.PI * 2);
          ctx.fill();
        }

        ctx.restore();
      }
    }

    drawGroundShadow(ctx, wx, wy, wzGround, alt, radius, cam) {
      // Top-left warm sunlight casts soft warm-umber contact shadow slightly down-right!
      const p = this.project(wx, wy, wzGround + 0.6, cam);
      const shrink = Math.max(0.32, 1 - alt / 155);
      const rx = radius * 1.16 * shrink * cam.zoom;
      const ry = rx * PITCH * 0.88;
      const sx = p.sx + 5.5 * cam.zoom;
      const sy = p.sy + 3.2 * cam.zoom;

      const grad = ctx.createRadialGradient(sx, sy, rx * 0.12, sx, sy, rx);
      grad.addColorStop(0, `rgba(26, 36, 28, ${(0.38 * shrink).toFixed(2)})`);
      grad.addColorStop(0.62, `rgba(26, 36, 28, ${(0.22 * shrink).toFixed(2)})`);
      grad.addColorStop(1, 'rgba(26, 36, 28, 0)');
      ctx.fillStyle = grad;
      ctx.beginPath();
      ctx.ellipse(sx, sy, rx, ry, 0, 0, Math.PI * 2);
      ctx.fill();
    }

    drawIcePads(ctx, icePads, cam) {
      for (let i = 0; i < icePads.length; i++) {
        const pad = icePads[i];
        const p = this.project(pad.x, pad.y, pad.z + 1, cam);
        const rx = pad.r * cam.zoom;
        const ry = rx * PITCH;
        const ig = ctx.createRadialGradient(p.sx - rx * 0.2, p.sy - ry * 0.2, 2, p.sx, p.sy, rx);
        ig.addColorStop(0, 'rgba(235, 252, 255, 0.94)');
        ig.addColorStop(0.7, 'rgba(154, 232, 255, 0.86)');
        ig.addColorStop(1, 'rgba(104, 204, 246, 0.88)');
        ctx.fillStyle = ig;
        ctx.strokeStyle = '#FFFFFF';
        ctx.lineWidth = 2 * cam.zoom;
        ctx.beginPath();
        ctx.ellipse(p.sx, p.sy, rx, ry, 0, 0, Math.PI * 2);
        ctx.fill();
        ctx.stroke();
      }
    }

    drawTelegraphs(ctx, telegraphs, cam) {
      for (let i = 0; i < telegraphs.length; i++) {
        const tg = telegraphs[i];
        const p = this.project(tg.x, tg.y, tg.z + 1, cam);
        const frac = Math.min(1, tg.elapsed / tg.duration);
        const rx = tg.r * cam.zoom;
        const ry = rx * PITCH;
        ctx.fillStyle = tg.fill || 'rgba(244, 72, 84, 0.22)';
        ctx.strokeStyle = tg.stroke || 'rgba(255, 118, 112, 0.92)';
        ctx.lineWidth = 2 * cam.zoom;
        ctx.beginPath();
        ctx.ellipse(p.sx, p.sy, rx, ry, 0, 0, Math.PI * 2);
        ctx.fill();
        ctx.stroke();

        ctx.fillStyle = 'rgba(255, 92, 92, 0.36)';
        ctx.beginPath();
        ctx.ellipse(p.sx, p.sy, rx * frac, ry * frac, 0, 0, Math.PI * 2);
        ctx.fill();
      }
    }

    drawSunBeams(ctx, beams, cam) {
      for (let i = 0; i < beams.length; i++) {
        const b = beams[i];
        const p1 = this.project(b.x1, b.y1, b.z1 + 22, cam);
        const p2 = this.project(b.x2, b.y2, b.z2 + 22, cam);
        ctx.save();
        ctx.lineCap = 'round';
        ctx.strokeStyle = 'rgba(255, 214, 72, 0.36)';
        ctx.lineWidth = 11 * cam.zoom;
        ctx.beginPath();
        ctx.moveTo(p1.sx, p1.sy);
        ctx.lineTo(p2.sx, p2.sy);
        ctx.stroke();
        ctx.strokeStyle = '#FFF7C2';
        ctx.lineWidth = 3.6 * cam.zoom;
        ctx.beginPath();
        ctx.moveTo(p1.sx, p1.sy);
        ctx.lineTo(p2.sx, p2.sy);
        ctx.stroke();
        ctx.restore();
      }
    }

    drawUpdraftFX(ctx, world, cam, state) {
      ctx.save();
      for (let i = 0; i < world.updrafts.length; i++) {
        const u = world.updrafts[i];
        const base = this.project(u.x, u.y, u.z, cam);
        if (base.sx < -90 || base.sx > this.viewW + 90 || base.sy < -170 || base.sy > this.viewH + 170) continue;
        for (let r = 0; r < 3; r++) {
          const frac = ((state.time * 0.85 + r * 0.33 + i * 0.17) % 1);
          const wz = u.z + frac * (u.height || 135);
          const p = this.project(u.x, u.y, wz, cam);
          const rad = (u.r * (0.62 + frac * 0.44)) * cam.zoom;
          ctx.strokeStyle = `rgba(196, 255, 244, ${(0.55 * (1 - frac)).toFixed(2)})`;
          ctx.lineWidth = 2.1 * cam.zoom;
          ctx.lineCap = 'round';
          ctx.beginPath();
          const a0 = state.time * 3.3 + r * 2.1;
          ctx.ellipse(p.sx, p.sy, rad, rad * PITCH, 0, a0, a0 + Math.PI * 1.25);
          ctx.stroke();
        }
      }
      ctx.restore();
    }

    drawSkyRings(ctx, puzzles, cam, state) {
      for (let i = 0; i < puzzles.skyRings.length; i++) {
        const ring = puzzles.skyRings[i];
        if (ring.collected) continue;
        const p = this.project(ring.x, ring.y, ring.z, cam);
        const rad = 24 * cam.zoom;
        const pulse = 1 + 0.08 * Math.sin(state.time * 4 + i);
        ctx.save();
        ctx.strokeStyle = ring.active ? '#FFE678' : 'rgba(140, 236, 255, 0.76)';
        ctx.lineWidth = (ring.active ? 5 : 3.5) * cam.zoom;
        ctx.beginPath();
        ctx.ellipse(p.sx, p.sy, rad * pulse, rad * 0.78 * pulse, 0, 0, Math.PI * 2);
        ctx.stroke();
        ctx.strokeStyle = '#FFFDF4';
        ctx.lineWidth = 1.6 * cam.zoom;
        ctx.beginPath();
        ctx.ellipse(p.sx, p.sy, rad * 0.8 * pulse, rad * 0.62 * pulse, 0, 0, Math.PI * 2);
        ctx.stroke();
        ctx.restore();
      }
    }

    drawSlashArcs(ctx, slashFX, cam) {
      for (let i = 0; i < slashFX.length; i++) {
        const s = slashFX[i];
        const frac = s.t / s.dur;
        const p = this.project(s.x, s.y, s.z + 16, cam);
        const r = s.r * cam.zoom;
        const aMid = s.angle - cam.yaw;
        ctx.save();
        ctx.translate(p.sx, p.sy);
        ctx.scale(1, PITCH);
        ctx.strokeStyle = s.col || '#FFE882';
        ctx.globalAlpha = Math.max(0, 1 - frac);
        ctx.lineWidth = (s.width || 11) * cam.zoom * (1 - frac * 0.45);
        ctx.lineCap = 'round';
        ctx.beginPath();
        ctx.arc(0, 0, r, aMid - s.arc * 0.5, aMid + s.arc * 0.5);
        ctx.stroke();
        ctx.strokeStyle = '#FFFDF5';
        ctx.lineWidth = 3 * cam.zoom;
        ctx.beginPath();
        ctx.arc(0, 0, r * 0.94, aMid - s.arc * 0.42, aMid + s.arc * 0.42);
        ctx.stroke();
        ctx.restore();
      }
    }

    drawShockwaves(ctx, waves, cam) {
      for (let i = 0; i < waves.length; i++) {
        const w = waves[i];
        const frac = w.t / w.dur;
        const p = this.project(w.x, w.y, w.z + 4, cam);
        const r = (w.r0 + (w.r1 - w.r0) * frac) * cam.zoom;
        ctx.save();
        ctx.globalAlpha = Math.max(0, 1 - frac);
        ctx.strokeStyle = w.col;
        ctx.lineWidth = (w.thick || 6) * cam.zoom * (1 - frac * 0.5);
        ctx.beginPath();
        ctx.ellipse(p.sx, p.sy, r, r * PITCH, 0, 0, Math.PI * 2);
        ctx.stroke();
        ctx.strokeStyle = 'rgba(255, 255, 255, 0.72)';
        ctx.lineWidth = Math.max(1.2, 2.0 * cam.zoom * (1 - frac));
        ctx.beginPath();
        ctx.ellipse(p.sx, p.sy, r * 0.88, r * 0.88 * PITCH, 0, 0, Math.PI * 2);
        ctx.stroke();
        ctx.restore();
      }
    }

    drawParticles(ctx, particles, cam) {
      ctx.save();
      for (let i = 0; i < particles.length; i++) {
        const pt = particles[i];
        const p = this.project(pt.x, pt.y, pt.z, cam);
        const rad = pt.size * 0.58 * cam.zoom;
        ctx.globalAlpha = Math.max(0, Math.min(1, pt.life / pt.maxLife));
        ctx.fillStyle = pt.col;
        ctx.beginPath();
        ctx.ellipse(p.sx, p.sy, rad * 1.15, rad * 0.82, pt.x * 0.05, 0, Math.PI * 2);
        ctx.fill();
      }
      ctx.restore();
    }

    drawPopups(ctx, popups, cam) {
      if (!popups.length) return;
      ctx.save();
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';

      // Build measured entries with elevated spawn height (+38 base, +12 extra for big callouts)
      const items = [];
      for (let i = 0; i < popups.length; i++) {
        const pop = popups[i];
        const frac = Math.min(1, pop.t / pop.dur);
        const lift = 42 * (1 - Math.pow(1 - frac, 3));
        const baseZ = pop.z + 44 + (pop.big ? 12 : 0) + lift;
        const p = this.project(pop.x, pop.y, baseZ, cam);
        const fontPx = Math.round(pop.big ? 17 : 14);
        ctx.font = `800 ${fontPx}px -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif`;
        const w = ctx.measureText(pop.text).width + 18;
        const h = fontPx + 10;
        items.push({ pop, frac, sx: p.sx, sy: p.sy, fontPx, w, h, idx: i });
      }

      // Place smaller popups first, then lift larger headline callouts cleanly above them
      items.sort((a, b) => (a.pop.big === b.pop.big ? a.sy - b.sy : (a.pop.big ? 1 : -1)));

      const placed = [];
      for (let i = 0; i < items.length; i++) {
        const it = items[i];
        let drawX = it.sx;
        let drawY = it.sy;
        let staggerDir = (it.idx % 2 === 0) ? 1 : -1;

        for (let tries = 0; tries < 10; tries++) {
          let collided = false;
          for (let j = 0; j < placed.length; j++) {
            const prev = placed[j];
            const minX = (it.w + prev.w) * 0.5;
            const minY = (it.h + prev.h) * 0.5 + 3;
            if (Math.abs(drawX - prev.x) < minX && Math.abs(drawY - prev.y) < minY) {
              drawY = prev.y - minY;
              if (tries < 3 && Math.abs(drawX - prev.x) < 26) {
                drawX += staggerDir * 18;
                staggerDir = -staggerDir;
              }
              collided = true;
              break;
            }
          }
          if (!collided) break;
        }
        placed.push({ x: drawX, y: drawY, w: it.w, h: it.h });

        // Stay 100% crisp until final 22% of duration, then ease out cleanly without muddy ghosting
        const fadeT = it.frac > 0.78 ? (it.frac - 0.78) / 0.22 : 0;
        const alpha = fadeT > 0 ? Math.max(0, 1 - Math.pow(fadeT, 2.4)) : 1;
        if (alpha < 0.24) continue;

        ctx.save();
        ctx.globalAlpha = alpha;
        ctx.font = `800 ${it.fontPx}px -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif`;
        ctx.lineJoin = 'round';
        ctx.lineCap = 'round';
        ctx.lineWidth = it.pop.big ? 5.2 : 4.4;
        ctx.strokeStyle = '#1A120B';
        ctx.shadowColor = 'rgba(18, 12, 8, 0.78)';
        ctx.shadowBlur = 4;
        ctx.shadowOffsetX = 0;
        ctx.shadowOffsetY = 2;
        ctx.strokeText(it.pop.text, drawX, drawY);
        ctx.shadowColor = 'transparent';
        ctx.fillStyle = it.pop.col || '#FFF9E8';
        ctx.fillText(it.pop.text, drawX, drawY);
        ctx.restore();
      }
      ctx.restore();
    }

    drawStaminaRing(ctx, hero, cam) {
      if (hero.stamina >= hero.maxStamina - 0.01 && !hero.gliding) return;
      const p = this.project(hero.x, hero.y, hero.z + 40, cam);
      const rx = p.sx + 34 * cam.zoom;
      const ry = p.sy - 12 * cam.zoom;
      const frac = Math.max(0, hero.stamina / hero.maxStamina);
      ctx.save();
      ctx.strokeStyle = 'rgba(38, 24, 15, 0.78)';
      ctx.lineWidth = 6;
      ctx.beginPath();
      ctx.arc(rx, ry, 11, 0, Math.PI * 2);
      ctx.stroke();
      ctx.strokeStyle = frac < 0.28 ? '#F86B5E' : '#64EAB4';
      ctx.lineWidth = 3.5;
      ctx.beginPath();
      ctx.arc(rx, ry, 11, -Math.PI * 0.5, -Math.PI * 0.5 + Math.PI * 2 * frac);
      ctx.stroke();
      ctx.restore();
    }

    render(state) {
      const ctx = this.ctx;
      const dpr = this.dpr;
      const cam = state.cam;
      const light = LIGHTING_MODES[state.lightIndex % LIGHTING_MODES.length];

      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.imageSmoothingEnabled = true;
      ctx.imageSmoothingQuality = 'high';

      // 1. Sky vista, sunbeams, birds, atmospheric mist & drifting cloud-sea
      this.drawBackdrop(ctx, state, cam, light);

      // 2. Sort Floating Islands back-to-front by camera-rotated Y
      const sortedIslands = state.world.islands.slice().sort((a, b) => {
        const ra = (a.x - cam.x) * cam.sinY + (a.y - cam.y) * cam.cosY;
        const rb = (b.x - cam.x) * cam.sinY + (b.y - cam.y) * cam.cosY;
        return ra - rb;
      });

      // Draw Arched Timber-and-Rope Sky-Bridges
      for (let i = 0; i < state.world.bridges.length; i++) {
        this.drawBridge(ctx, state.world.bridges[i], cam);
      }

      for (let i = 0; i < sortedIslands.length; i++) {
        this.drawIsland(ctx, sortedIslands[i], cam, state);
      }

      this.drawWaterfalls(ctx, state.world, cam, state);
      this.drawIcePads(ctx, state.combat.icePads, cam);
      this.drawTelegraphs(ctx, state.combat.telegraphs, cam);
      this.drawUpdraftFX(ctx, state.world, cam, state);
      this.drawSunBeams(ctx, state.puzzles.activeBeams, cam);

      // 3. Collect ALL diorama drawables for exact depth sorting (y_rot)
      const list = [];
      const pushEnt = (obj) => {
        const p = this.project(obj.x, obj.y, obj.z, cam);
        if (p.sx < -160 || p.sx > this.viewW + 160 || p.sy < -190 || p.sy > this.viewH + 190) return;
        obj.sx = p.sx;
        obj.sy = p.sy;
        obj.depth = p.ry + (obj.depthBias || 0);
        list.push(obj);
      };

      // World static & animated props
      const props = state.world.props;
      for (let i = 0; i < props.length; i++) {
        const pr = props[i];
        pushEnt({
          kind: 'prop',
          model: pr.model,
          x: pr.x,
          y: pr.y,
          z: pr.z,
          zGround: pr.z,
          yaw: pr.yaw || 0,
          shadowR: pr.model === 'updraft_vent' ? 0 : (pr.shadowR || 15),
          scaleMul: pr.scaleMul || 1,
          extraRotor: pr.isWindmill,
          seed: i * 1.37
        });
      }

      // Puzzle objects (braziers, mirrors, crystals, chimes, chests)
      const pObjs = state.puzzles.getRenderables();
      for (let i = 0; i < pObjs.length; i++) {
        pushEnt(pObjs[i]);
      }

      // Wild & active companion pets
      const petEnts = state.pets.getRenderables(state.time);
      for (let i = 0; i < petEnts.length; i++) {
        pushEnt(petEnts[i]);
      }

      // Enemies & Mini-Bosses
      const enemies = state.combat.enemies;
      for (let i = 0; i < enemies.length; i++) {
        const e = enemies[i];
        if (e.dead) continue;
        const isSlime = e.kind === 'slime_dew' || e.kind === 'slime_ember';
        const hopSin = isSlime ? Math.abs(Math.sin(state.time * 4.5 + e.seed)) : 0;
        const hop = isSlime
          ? hopSin * 8
          : (e.kind === 'boss_harpy' || e.kind === 'clockwork_sentry' || e.kind === 'boss_warden'
            ? 14 + Math.sin(state.time * 3 + e.seed) * 5
            : 0);
        pushEnt({
          kind: 'enemy',
          ref: e,
          model: e.model,
          x: e.x,
          y: e.y,
          z: e.z + hop,
          zGround: e.z,
          yaw: e.yaw,
          shadowR: e.isBoss ? 32 : 14,
          scaleMul: e.scaleMul || 1,
          squashZ: e.hitFlash > 0 ? 1.12 : 1,
          hitFlash: e.hitFlash > 0,
          hopFrac: hopSin
        });
      }

      // Dodge Ghost Afterimages
      for (let i = 0; i < state.combat.ghosts.length; i++) {
        const g = state.combat.ghosts[i];
        pushEnt({
          kind: 'ghost',
          model: 'hero',
          x: g.x,
          y: g.y,
          z: g.z,
          zGround: g.z,
          yaw: g.yaw,
          shadowR: 0,
          alpha: (g.life / g.maxLife) * 0.42
        });
      }

      // Hero!
      const h = state.hero;
      const runBob = (!h.gliding && h.grounded && h.moving) ? Math.abs(Math.sin(state.time * 14)) * 4 : 0;
      pushEnt({
        kind: 'hero',
        model: 'hero',
        x: h.x,
        y: h.y,
        z: h.z + runBob,
        zGround: h.groundZ,
        yaw: h.yaw,
        shadowR: h.gliding ? 22 : 14,
        scaleMul: 1,
        gliding: h.gliding,
        hurtFlash: h.hurtFlash > 0
      });

      // Depth sort back-to-front!
      list.sort((a, b) => a.depth - b.depth);

      // 4. Draw Grounded Contact Shadows first so shadows never cover entities
      for (let i = 0; i < list.length; i++) {
        const it = list[i];
        if (it.shadowR > 0) {
          this.drawGroundShadow(ctx, it.x, it.y, it.zGround, Math.max(0, it.z - it.zGround), it.shadowR, cam);
        }
      }

      // 5. Draw Painted Isometric Diorama Entities in exact depth order
      for (let i = 0; i < list.length; i++) {
        const it = list[i];
        const rot = (it.yaw || 0) - cam.yaw;

        // Aura ring under enemy/boss if elemental aura active
        if (it.kind === 'enemy' && it.ref.aura) {
          const ap = this.project(it.x, it.y, it.zGround + 1.5, cam);
          const auraCols = { wind: '#5CF5CA', ember: '#FF7043', frost: '#7CE4FF', dew: '#38B6FF' };
          ctx.strokeStyle = auraCols[it.ref.aura] || '#FFFFFF';
          ctx.lineWidth = 2.5 * cam.zoom;
          ctx.beginPath();
          ctx.ellipse(ap.sx, ap.sy, it.shadowR * 1.18 * cam.zoom, it.shadowR * 1.18 * PITCH * cam.zoom, 0, 0, Math.PI * 2);
          ctx.stroke();
        }

        // Compute screen-space horizontal facing flip for characters/pets
        let flip = 1;
        const spec = SPRITE_SPECS[it.model];
        if (spec && spec.face !== 0) {
          const screenFx = -Math.sin((it.yaw || 0) + cam.yaw);
          if (spec.face === -1 && screenFx > 0.08) flip = -1;
          else if (spec.face === 1 && screenFx < -0.08) flip = -1;
        }

        const drawn = drawDioramaModel(ctx, it.model, it.sx, it.sy, {
          zoom: cam.zoom,
          scaleMul: it.scaleMul || 1,
          squashZ: it.squashZ || 1,
          alpha: it.hurtFlash ? 0.58 : (it.alpha !== undefined ? it.alpha : 1),
          time: state.time,
          rot,
          flip,
          seed: it.seed,
          hitFlash: it.hitFlash,
          hopFrac: it.hopFrac,
          lanternGlow: light.lanternGlow
        });

        // Smooth animated rotating 4-blade timber-and-canvas sails on Windmill Tower upper front hub!
        if (it.extraRotor) {
          const hubX = it.sx - drawn.w * 0.04;
          const hubY = it.sy - drawn.h * 0.48;
          drawWindmillSails(ctx, hubX, hubY, cam.zoom * (it.scaleMul || 1), state.time * 1.15);
        }

        // Hero's Golden Painted Paraglider Wing overhead when gliding!
        if (it.kind === 'hero' && it.gliding) {
          const wp = this.project(it.x, it.y, it.z + 34, cam);
          drawDioramaModel(ctx, 'glider_wing', wp.sx, wp.sy, {
            zoom: cam.zoom,
            scaleMul: 1,
            time: state.time,
            flip
          });
        }

        // Enemy HP micro-bar & Frozen ice prism overlay
        if (it.kind === 'enemy') {
          const e = it.ref;
          if (e.frozenTimer > 0) {
            ctx.save();
            ctx.fillStyle = 'rgba(136, 234, 255, 0.36)';
            ctx.strokeStyle = '#E8FCFF';
            ctx.lineWidth = 2;
            const bw = (e.isBoss ? 56 : 28) * cam.zoom;
            const bh = (e.isBoss ? 72 : 34) * cam.zoom;
            ctx.beginPath();
            ctx.roundRect(it.sx - bw * 0.5, it.sy - bh, bw, bh, 6 * cam.zoom);
            ctx.fill();
            ctx.stroke();
            ctx.restore();
          }
          if (!e.isBoss && e.hp < e.maxHp) {
            const bw = 32 * cam.zoom;
            const bx = it.sx - bw * 0.5;
            const by = it.sy - (drawn.h + 10 * cam.zoom);
            ctx.fillStyle = 'rgba(32, 20, 14, 0.84)';
            ctx.fillRect(bx - 1, by - 1, bw + 2, 6);
            ctx.fillStyle = '#F05B4E';
            ctx.fillRect(bx, by, bw * Math.max(0, e.hp / e.maxHp), 4);
          }
        }

        // Wild pet friendly heart beacon
        if (it.kind === 'wild_pet') {
          const bob = Math.sin(state.time * 4) * 3;
          ctx.fillStyle = '#FF7EB6';
          ctx.font = 'bold 14px sans-serif';
          ctx.textAlign = 'center';
          ctx.fillText('\u2665', it.sx, it.sy - 46 * cam.zoom + bob);
        }
      }

      // 6. Combat & World VFX Overlays
      this.drawSkyRings(ctx, state.puzzles, cam, state);
      this.drawShockwaves(ctx, state.combat.shockwaves, cam);
      this.drawSlashArcs(ctx, state.combat.slashes, cam);
      this.drawParticles(ctx, state.particles, cam);
      this.drawStaminaRing(ctx, state.hero, cam);
      this.drawPopups(ctx, state.combat.popups, cam);

      // 7. Subtle Time-of-Day atmosphere tint
      if (light.tint) {
        ctx.fillStyle = light.tint;
        ctx.fillRect(0, 0, this.viewW, this.viewH);
      }

      // 8. Flurry Spark slow-mo gold vignette
      if (state.combat.slowMoTimer > 0) {
        ctx.strokeStyle = 'rgba(255, 224, 118, 0.55)';
        ctx.lineWidth = 10;
        ctx.strokeRect(5, 5, this.viewW - 10, this.viewH - 10);
      }
    }
  }

  global.SkyvaleRenderer = {
    VoxelRenderer,
    LIGHTING_MODES,
    PITCH,
    Z_SCALE
  };
})(window);
