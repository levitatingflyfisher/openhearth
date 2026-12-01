/* Skyvale 2.0 - True 2.5D Stacked-Voxel Floating Archipelago Renderer */
(function (global) {
  'use strict';

  const LIGHTING_MODES = [
    {
      name: 'Noon',
      skyTop: '#2368B0',
      skyMid: '#58AEE6',
      skyBot: '#B4EAFF',
      cloudCol: '#F3FAFF',
      cloudShade: '#C4E2F6',
      sunCol: '#FFF4BA',
      tint: null,
      stars: 0
    },
    {
      name: 'Golden Hour',
      skyTop: '#3C4E8A',
      skyMid: '#D87B56',
      skyBot: '#FFD48C',
      cloudCol: '#FFE6BE',
      cloudShade: '#D6947A',
      sunCol: '#FFE084',
      tint: 'rgba(255, 168, 72, 0.11)',
      stars: 0.15
    },
    {
      name: 'Twilight',
      skyTop: '#1E2454',
      skyMid: '#5E4B8B',
      skyBot: '#D8829D',
      cloudCol: '#D6B6D8',
      cloudShade: '#7C629C',
      sunCol: '#FFB8C8',
      tint: 'rgba(92, 62, 148, 0.16)',
      stars: 0.55
    },
    {
      name: 'Starlight',
      skyTop: '#0B132B',
      skyMid: '#1C2D5A',
      skyBot: '#38588E',
      cloudCol: '#6482B4',
      cloudShade: '#344A75',
      sunCol: '#E6F4FF',
      tint: 'rgba(24, 46, 98, 0.24)',
      stars: 1.0
    }
  ];

  const PITCH = 0.62;
  const Z_SCALE = 1.06;

  class VoxelRenderer {
    constructor(canvas) {
      this.canvas = canvas;
      this.ctx = canvas.getContext('2d', { alpha: false });
      this.dpr = 1;
      this.viewW = 390;
      this.viewH = 844;
      this.clouds = [];
      this.stars = [];
      for (let i = 0; i < 24; i++) {
        this.clouds.push({
          x: ((i * 293) % 2400) - 1200,
          y: ((i * 419) % 2200) - 1100,
          r: 36 + (i % 5) * 16,
          speed: 5 + (i % 4) * 3
        });
      }
      for (let i = 0; i < 48; i++) {
        this.stars.push({
          x: ((i * 73) % 1000) / 1000,
          y: ((i * 197) % 620) / 1000,
          s: (i % 3 === 0) ? 2.5 : 1.5,
          phase: i * 1.1
        });
      }
      this.resize();
    }

    resize() {
      const rect = this.canvas.getBoundingClientRect();
      this.viewW = Math.max(320, Math.round(rect.width || window.innerWidth));
      this.viewH = Math.max(320, Math.round(rect.height || window.innerHeight));
      // Keep internal resolution crisp & fast on iPhone Safari and software renderers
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
      const grad = ctx.createLinearGradient(0, 0, 0, h);
      grad.addColorStop(0, light.skyTop);
      grad.addColorStop(0.55, light.skyMid);
      grad.addColorStop(1, light.skyBot);
      ctx.fillStyle = grad;
      ctx.fillRect(0, 0, w, h);

      // Stars at twilight / starlight
      if (light.stars > 0) {
        ctx.fillStyle = '#FFFFFF';
        for (let i = 0; i < this.stars.length; i++) {
          const st = this.stars[i];
          const tw = 0.5 + 0.5 * Math.sin(state.time * 2.2 + st.phase);
          ctx.globalAlpha = light.stars * (0.35 + 0.65 * tw);
          ctx.fillRect(Math.round(st.x * w), Math.round(st.y * h), st.s, st.s);
        }
        ctx.globalAlpha = 1;
      }

      // Sun / Moon orb rotating gently with camYaw
      const sunX = w * (0.76 - 0.14 * Math.sin(cam.yaw));
      const sunY = h * 0.16;
      ctx.fillStyle = light.sunCol;
      ctx.globalAlpha = 0.25;
      ctx.beginPath();
      ctx.arc(sunX, sunY, 44, 0, Math.PI * 2);
      ctx.fill();
      ctx.globalAlpha = 0.9;
      ctx.beginPath();
      ctx.arc(sunX, sunY, 20, 0, Math.PI * 2);
      ctx.fill();
      ctx.globalAlpha = 1;

      // Drifting parallax voxel cloud sea FAR below the floating islands
      for (let i = 0; i < this.clouds.length; i++) {
        const cl = this.clouds[i];
        const wx = ((cl.x + state.time * cl.speed + 1400) % 2800) - 1400;
        const p = this.project(wx, cl.y, -155, cam);
        if (p.sx < -160 || p.sx > w + 160 || p.sy < -100 || p.sy > h + 120) continue;
        const r = cl.r * cam.zoom * 0.72;
        ctx.fillStyle = light.cloudShade;
        ctx.beginPath();
        ctx.ellipse(p.sx, p.sy + r * 0.18, r * 1.35, r * 0.52, 0, 0, Math.PI * 2);
        ctx.fill();
        ctx.fillStyle = light.cloudCol;
        ctx.beginPath();
        ctx.ellipse(p.sx - r * 0.35, p.sy - r * 0.06, r * 0.85, r * 0.42, 0, 0, Math.PI * 2);
        ctx.ellipse(p.sx + r * 0.3, p.sy - r * 0.12, r * 0.95, r * 0.45, 0, 0, Math.PI * 2);
        ctx.fill();
      }
    }

    drawIsland(ctx, isl, cam, state) {
      const poly = isl.poly;
      const n = poly.length;
      const depth = isl.cliffDepth || 64;
      const bands = 7;

      // Quick frustum cull
      const cp = this.project(isl.x, isl.y, isl.z, cam);
      const maxR = (isl.radius + 90) * cam.zoom;
      if (cp.sx + maxR < -60 || cp.sx - maxR > this.viewW + 60 || cp.sy + maxR < -120 || cp.sy - maxR > this.viewH + 140) {
        return;
      }

      // 1. Stepped 3D floating cliff strata from bottom tip up to grass lip
      for (let b = bands; b >= 1; b--) {
        const frac = b / bands;
        const scale = 1 - frac * 0.34;
        const zLayer = isl.z - frac * depth;
        ctx.beginPath();
        for (let i = 0; i < n; i++) {
          const vx = isl.x + (poly[i].x - isl.x) * scale;
          const vy = isl.y + (poly[i].y - isl.y) * scale;
          const p = this.project(vx, vy, zLayer, cam);
          if (i === 0) ctx.moveTo(p.sx, p.sy);
          else ctx.lineTo(p.sx, p.sy);
        }
        ctx.closePath();
        ctx.fillStyle = b % 2 === 0 ? isl.cliffDark : isl.cliffLight;
        ctx.fill();
        ctx.strokeStyle = 'rgba(22, 24, 38, 0.28)';
        ctx.lineWidth = Math.max(1, 1.3 * cam.zoom);
        ctx.stroke();
      }

      // 2. Front-facing 3D vertical cliff wall panels (directional sun shading!)
      const topPts = new Array(n);
      const botPts = new Array(n);
      for (let i = 0; i < n; i++) {
        topPts[i] = this.project(poly[i].x, poly[i].y, isl.z, cam);
        const bx = isl.x + (poly[i].x - isl.x) * 0.72;
        const by = isl.y + (poly[i].y - isl.y) * 0.72;
        botPts[i] = this.project(bx, by, isl.z - depth * 0.82, cam);
      }

      for (let i = 0; i < n; i++) {
        const j = (i + 1) % n;
        const a = topPts[i], b = topPts[j];
        // Front-facing in screen space if average ry > center ry (or edge goes right-to-left on front rim)
        if ((a.ry + b.ry) * 0.5 > cp.ry - 12) {
          const ex = b.sx - a.sx;
          const sunLit = ex > 0;
          ctx.beginPath();
          ctx.moveTo(a.sx, a.sy);
          ctx.lineTo(b.sx, b.sy);
          ctx.lineTo(botPts[j].sx, botPts[j].sy);
          ctx.lineTo(botPts[i].sx, botPts[i].sy);
          ctx.closePath();
          ctx.fillStyle = sunLit ? isl.cliffLight : isl.cliffDark;
          ctx.fill();
          ctx.strokeStyle = 'rgba(20, 22, 34, 0.22)';
          ctx.lineWidth = 1;
          ctx.stroke();

          // Hanging voxel vines on select front edges
          if ((i + isl.seed) % 3 === 0) {
            const mx = (a.sx + b.sx) * 0.5;
            const my = (a.sy + b.sy) * 0.5;
            const sway = Math.sin(state.time * 2.1 + i) * 2.5 * cam.zoom;
            const vLen = (16 + (i % 3) * 8) * cam.zoom;
            ctx.strokeStyle = '#3C9E54';
            ctx.lineWidth = Math.max(2, 3.2 * cam.zoom);
            ctx.beginPath();
            ctx.moveTo(mx, my);
            ctx.lineTo(mx + sway, my + vLen);
            ctx.stroke();
          }
        }
      }

      // 3. Lush overhang grass rim + top plateau surface
      ctx.beginPath();
      for (let i = 0; i < n; i++) {
        if (i === 0) ctx.moveTo(topPts[i].sx, topPts[i].sy + 3 * cam.zoom);
        else ctx.lineTo(topPts[i].sx, topPts[i].sy + 3 * cam.zoom);
      }
      ctx.closePath();
      ctx.fillStyle = isl.grassRim;
      ctx.fill();

      ctx.beginPath();
      for (let i = 0; i < n; i++) {
        if (i === 0) ctx.moveTo(topPts[i].sx, topPts[i].sy);
        else ctx.lineTo(topPts[i].sx, topPts[i].sy);
      }
      ctx.closePath();
      ctx.fillStyle = isl.grassTop;
      ctx.fill();
      ctx.strokeStyle = isl.grassHighlight;
      ctx.lineWidth = Math.max(1.5, 2.2 * cam.zoom);
      ctx.stroke();

      // 4. Inner sunlit meadow highlight patch & ancient stone plaza rings
      if (isl.plaza) {
        const pp = this.project(isl.plaza.x, isl.plaza.y, isl.z + 0.5, cam);
        const rx = isl.plaza.r * cam.zoom;
        const ry = rx * PITCH;
        ctx.fillStyle = isl.plaza.col || '#D8D2C0';
        ctx.beginPath();
        ctx.ellipse(pp.sx, pp.sy, rx, ry, 0, 0, Math.PI * 2);
        ctx.fill();
        ctx.strokeStyle = 'rgba(84, 186, 178, 0.55)';
        ctx.lineWidth = Math.max(1.5, 2 * cam.zoom);
        ctx.beginPath();
        ctx.ellipse(pp.sx, pp.sy, rx * 0.78, ry * 0.78, 0, 0, Math.PI * 2);
        ctx.stroke();
      }

      // 5. Shimmering ponds (and frozen ice tiles!)
      if (isl.ponds) {
        for (let k = 0; k < isl.ponds.length; k++) {
          const pond = isl.ponds[k];
          const pp = this.project(pond.x, pond.y, isl.z + 0.5, cam);
          const rx = pond.r * cam.zoom;
          const ry = rx * PITCH;
          ctx.fillStyle = '#2B8FC4';
          ctx.beginPath();
          ctx.ellipse(pp.sx, pp.sy, rx, ry, 0, 0, Math.PI * 2);
          ctx.fill();
          ctx.fillStyle = '#55C7F2';
          ctx.beginPath();
          ctx.ellipse(pp.sx - rx * 0.08, pp.sy - ry * 0.08, rx * 0.82, ry * 0.78, 0, 0, Math.PI * 2);
          ctx.fill();
          // Shimmer bars
          ctx.fillStyle = 'rgba(255,255,255,0.45)';
          const sh = Math.sin(state.time * 3 + k) * 4 * cam.zoom;
          ctx.fillRect(pp.sx - rx * 0.3 + sh, pp.sy - ry * 0.2, rx * 0.35, 2 * cam.zoom);
          ctx.fillRect(pp.sx + rx * 0.05 - sh, pp.sy + ry * 0.18, rx * 0.28, 2 * cam.zoom);
        }
      }

      // 6. Ground flowers & cobble specks
      if (isl.decals) {
        for (let d = 0; d < isl.decals.length; d++) {
          const dc = isl.decals[d];
          const dp = this.project(dc.x, dc.y, isl.z + 0.5, cam);
          const sz = dc.s * cam.zoom;
          ctx.fillStyle = dc.col;
          ctx.fillRect(dp.sx - sz * 0.5, dp.sy - sz * 0.35, sz, sz * 0.7);
        }
      }
    }

    drawBridge(ctx, br, cam) {
      const steps = 10;
      for (let i = 0; i <= steps; i++) {
        const t = i / steps;
        const wx = br.x1 + (br.x2 - br.x1) * t;
        const wy = br.y1 + (br.y2 - br.y1) * t;
        const wz = br.z1 + (br.z2 - br.z1) * t + Math.sin(t * Math.PI) * 8;
        const p = this.project(wx, wy, wz, cam);
        const w = 22 * cam.zoom;
        const h = 12 * cam.zoom;
        // Stone underside
        ctx.fillStyle = '#73808E';
        ctx.fillRect(p.sx - w * 0.5, p.sy, w, h * 0.65);
        // Plank deck
        ctx.fillStyle = i % 2 === 0 ? '#D4B07A' : '#C29A62';
        ctx.fillRect(p.sx - w * 0.5, p.sy - h * 0.45, w, h * 0.65);
        ctx.strokeStyle = 'rgba(42, 30, 16, 0.35)';
        ctx.lineWidth = 1;
        ctx.strokeRect(p.sx - w * 0.5, p.sy - h * 0.45, w, h * 0.65);
      }
    }

    drawWaterfalls(ctx, world, cam, state) {
      for (let i = 0; i < world.waterfalls.length; i++) {
        const wf = world.waterfalls[i];
        // Only render waterfalls pouring off front-facing island rims relative to camYaw!
        const isl = world.islands[wf.islIdx || 0];
        const cp = this.project(isl.x, isl.y, isl.z, cam);
        const top = this.project(wf.x, wf.y, wf.z, cam);
        if (top.ry < cp.ry - 10) continue;
        const bot = this.project(wf.x, wf.y, wf.z - wf.height, cam);
        const rw = wf.width * cam.zoom;
        ctx.fillStyle = 'rgba(72, 198, 248, 0.85)';
        ctx.fillRect(top.sx - rw * 0.5, top.sy, rw, bot.sy - top.sy);
        // Animated cascading foam streaks
        ctx.fillStyle = 'rgba(232, 252, 255, 0.85)';
        for (let s = 0; s < 5; s++) {
          const frac = ((state.time * 1.4 + s * 0.2 + i * 0.13) % 1);
          const sy = top.sy + frac * (bot.sy - top.sy);
          const sx = top.sx + (s % 2 === 0 ? -rw * 0.22 : rw * 0.14);
          ctx.fillRect(sx, sy, rw * 0.22, 8 * cam.zoom);
        }
        // Mist puff at bottom
        const mistR = rw * (0.7 + 0.15 * Math.sin(state.time * 4 + i));
        ctx.fillStyle = 'rgba(235, 250, 255, 0.65)';
        ctx.beginPath();
        ctx.ellipse(bot.sx, bot.sy, mistR, mistR * 0.45, 0, 0, Math.PI * 2);
        ctx.fill();
      }
    }

    drawGroundShadow(ctx, wx, wy, wzGround, alt, radius, cam) {
      const p = this.project(wx + 4, wy + 4, wzGround + 0.6, cam);
      const shrink = Math.max(0.35, 1 - alt / 160);
      const rx = radius * shrink * cam.zoom;
      const ry = rx * PITCH;
      ctx.fillStyle = `rgba(14, 24, 40, ${(0.34 * shrink).toFixed(2)})`;
      ctx.beginPath();
      ctx.ellipse(p.sx, p.sy, rx, ry, 0, 0, Math.PI * 2);
      ctx.fill();
    }

    drawIcePads(ctx, icePads, cam) {
      for (let i = 0; i < icePads.length; i++) {
        const pad = icePads[i];
        const p = this.project(pad.x, pad.y, pad.z + 1, cam);
        const rx = pad.r * cam.zoom;
        const ry = rx * PITCH;
        ctx.fillStyle = 'rgba(176, 242, 255, 0.86)';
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
        ctx.fillStyle = tg.fill || 'rgba(255, 74, 88, 0.22)';
        ctx.strokeStyle = tg.stroke || 'rgba(255, 108, 108, 0.9)';
        ctx.lineWidth = 2 * cam.zoom;
        ctx.beginPath();
        ctx.ellipse(p.sx, p.sy, rx, ry, 0, 0, Math.PI * 2);
        ctx.fill();
        ctx.stroke();

        // Inner expanding fill showing exact impact timing!
        ctx.fillStyle = 'rgba(255, 92, 92, 0.38)';
        ctx.beginPath();
        ctx.ellipse(p.sx, p.sy, rx * frac, ry * frac, 0, 0, Math.PI * 2);
        ctx.fill();
      }
    }

    drawSunBeams(ctx, beams, cam) {
      for (let i = 0; i < beams.length; i++) {
        const b = beams[i];
        const p1 = this.project(b.x1, b.y1, b.z1 + 18, cam);
        const p2 = this.project(b.x2, b.y2, b.z2 + 18, cam);
        ctx.save();
        ctx.lineCap = 'round';
        ctx.strokeStyle = 'rgba(255, 214, 72, 0.35)';
        ctx.lineWidth = 10 * cam.zoom;
        ctx.beginPath();
        ctx.moveTo(p1.sx, p1.sy);
        ctx.lineTo(p2.sx, p2.sy);
        ctx.stroke();
        ctx.strokeStyle = '#FFF7B8';
        ctx.lineWidth = 3.5 * cam.zoom;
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
        if (base.sx < -80 || base.sx > this.viewW + 80 || base.sy < -160 || base.sy > this.viewH + 160) continue;
        for (let r = 0; r < 3; r++) {
          const frac = ((state.time * 0.9 + r * 0.33 + i * 0.17) % 1);
          const wz = u.z + frac * (u.height || 135);
          const p = this.project(u.x, u.y, wz, cam);
          const rad = (u.r * (0.65 + frac * 0.45)) * cam.zoom;
          ctx.strokeStyle = `rgba(176, 255, 240, ${(0.58 * (1 - frac)).toFixed(2)})`;
          ctx.lineWidth = 2.2 * cam.zoom;
          ctx.beginPath();
          const a0 = state.time * 3.5 + r * 2.1;
          ctx.ellipse(p.sx, p.sy, rad, rad * PITCH, 0, a0, a0 + Math.PI * 1.35);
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
        ctx.strokeStyle = ring.active ? '#FFE86E' : 'rgba(130, 238, 255, 0.72)';
        ctx.lineWidth = (ring.active ? 5 : 3.5) * cam.zoom;
        ctx.beginPath();
        ctx.ellipse(p.sx, p.sy, rad * pulse, rad * 0.78 * pulse, 0, 0, Math.PI * 2);
        ctx.stroke();
        ctx.strokeStyle = '#FFFFFF';
        ctx.lineWidth = 1.5 * cam.zoom;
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
        const p = this.project(s.x, s.y, s.z + 12, cam);
        const r = s.r * cam.zoom;
        const aMid = s.angle - cam.yaw;
        ctx.save();
        ctx.translate(p.sx, p.sy);
        ctx.scale(1, PITCH);
        ctx.strokeStyle = s.col || '#FFE87A';
        ctx.globalAlpha = Math.max(0, 1 - frac);
        ctx.lineWidth = (s.width || 11) * cam.zoom * (1 - frac * 0.45);
        ctx.lineCap = 'round';
        ctx.beginPath();
        ctx.arc(0, 0, r, aMid - s.arc * 0.5, aMid + s.arc * 0.5);
        ctx.stroke();
        ctx.strokeStyle = '#FFFFFF';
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
        const p = this.project(w.x, w.y, w.z + 3, cam);
        const r = (w.r0 + (w.r1 - w.r0) * frac) * cam.zoom;
        ctx.save();
        ctx.globalAlpha = Math.max(0, 1 - frac);
        ctx.strokeStyle = w.col;
        ctx.lineWidth = (w.thick || 6) * cam.zoom * (1 - frac * 0.5);
        ctx.beginPath();
        ctx.ellipse(p.sx, p.sy, r, r * PITCH, 0, 0, Math.PI * 2);
        ctx.stroke();
        ctx.restore();
      }
    }

    drawParticles(ctx, particles, cam) {
      for (let i = 0; i < particles.length; i++) {
        const pt = particles[i];
        const p = this.project(pt.x, pt.y, pt.z, cam);
        const sz = pt.size * cam.zoom;
        ctx.globalAlpha = Math.max(0, Math.min(1, pt.life / pt.maxLife));
        ctx.fillStyle = pt.col;
        ctx.fillRect(Math.round(p.sx - sz * 0.5), Math.round(p.sy - sz * 0.5), Math.ceil(sz), Math.ceil(sz));
      }
      ctx.globalAlpha = 1;
    }

    drawPopups(ctx, popups, cam) {
      ctx.save();
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      for (let i = 0; i < popups.length; i++) {
        const pop = popups[i];
        const frac = pop.t / pop.dur;
        const lift = 34 * (1 - Math.pow(1 - frac, 3));
        const p = this.project(pop.x, pop.y, pop.z + 24 + lift, cam);
        const sc = pop.big ? 1.25 : 1.0;
        ctx.font = `900 ${Math.round(14 * sc)}px -apple-system, BlinkMacSystemFont, sans-serif`;
        ctx.globalAlpha = frac > 0.72 ? Math.max(0, 1 - (frac - 0.72) / 0.28) : 1;
        ctx.lineWidth = 4;
        ctx.strokeStyle = '#12192A';
        ctx.strokeText(pop.text, p.sx, p.sy);
        ctx.fillStyle = pop.col || '#FFFFFF';
        ctx.fillText(pop.text, p.sx, p.sy);
      }
      ctx.restore();
    }

    drawStaminaRing(ctx, hero, cam) {
      if (hero.stamina >= hero.maxStamina - 0.01 && !hero.gliding) return;
      const p = this.project(hero.x, hero.y, hero.z + 30, cam);
      const rx = p.sx + 34 * cam.zoom;
      const ry = p.sy - 14 * cam.zoom;
      const frac = Math.max(0, hero.stamina / hero.maxStamina);
      ctx.save();
      ctx.strokeStyle = 'rgba(14, 24, 42, 0.75)';
      ctx.lineWidth = 6;
      ctx.beginPath();
      ctx.arc(rx, ry, 11, 0, Math.PI * 2);
      ctx.stroke();
      ctx.strokeStyle = frac < 0.28 ? '#FF6B5C' : '#6CF5B8';
      ctx.lineWidth = 3.5;
      ctx.beginPath();
      ctx.arc(rx, ry, 11, -Math.PI * 0.5, -Math.PI * 0.5 + Math.PI * 2 * frac);
      ctx.stroke();
      ctx.restore();
    }

    render(state) {
      const ctx = this.ctx;
      const dpr = this.dpr;
      const V = global.SkyvaleVoxels;
      const cam = state.cam;
      const light = LIGHTING_MODES[state.lightIndex % LIGHTING_MODES.length];

      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.imageSmoothingEnabled = false;

      // 1. Sky, Sun/Moon, Stars & Parallax Cloud Sea
      this.drawBackdrop(ctx, state, cam, light);

      // 2. Sort Floating Islands back-to-front by camera-rotated Y
      const sortedIslands = state.world.islands.slice().sort((a, b) => {
        const ra = (a.x - cam.x) * cam.sinY + (a.y - cam.y) * cam.cosY;
        const rb = (b.x - cam.x) * cam.sinY + (b.y - cam.y) * cam.cosY;
        return ra - rb;
      });

      // Draw Sky-Bridges behind foreground islands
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

      // 3. Collect ALL 3D stacked-voxel drawables for exact depth sorting (y_rot)
      const list = [];
      const pushEnt = (obj) => {
        const p = this.project(obj.x, obj.y, obj.z, cam);
        if (p.sx < -130 || p.sx > this.viewW + 130 || p.sy < -160 || p.sy > this.viewH + 170) return;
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
          shadowR: pr.shadowR || 14,
          scaleMul: pr.scaleMul || 1,
          extraRotor: pr.isWindmill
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
        const hop = e.kind === 'slime_dew' || e.kind === 'slime_ember'
          ? Math.abs(Math.sin(state.time * 4.5 + e.seed)) * 7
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
          shadowR: e.isBoss ? 28 : 13,
          scaleMul: e.scaleMul || 1,
          squashZ: e.hitFlash > 0 ? 1.15 : 1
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
          alpha: (g.life / g.maxLife) * 0.45
        });
      }

      // Hero!
      const h = state.hero;
      const runBob = (!h.gliding && h.grounded && h.moving) ? Math.abs(Math.sin(state.time * 14)) * 3.5 : 0;
      pushEnt({
        kind: 'hero',
        model: 'hero',
        x: h.x,
        y: h.y,
        z: h.z + runBob,
        zGround: h.groundZ,
        yaw: h.yaw,
        shadowR: h.gliding ? 20 : 12,
        scaleMul: 1,
        gliding: h.gliding,
        hurtFlash: h.hurtFlash > 0
      });

      // Depth sort back-to-front!
      list.sort((a, b) => a.depth - b.depth);

      // 4. Draw Ground Shadows first so shadows never cover entities
      for (let i = 0; i < list.length; i++) {
        const it = list[i];
        if (it.shadowR > 0) {
          this.drawGroundShadow(ctx, it.x, it.y, it.zGround, Math.max(0, it.z - it.zGround), it.shadowR, cam);
        }
      }

      // 5. Draw Stacked-Voxel 3D Entities in exact depth order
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
          ctx.ellipse(ap.sx, ap.sy, it.shadowR * 1.15 * cam.zoom, it.shadowR * 1.15 * PITCH * cam.zoom, 0, 0, Math.PI * 2);
          ctx.stroke();
        }

        // Draw the stacked-voxel 3D model!
        V.drawStack(ctx, it.model, it.sx, it.sy, rot, cam.zoom, {
          dpr,
          pitch: PITCH,
          scaleMul: it.scaleMul || 1,
          squashZ: it.squashZ || 1,
          alpha: it.hurtFlash ? 0.55 : (it.alpha !== undefined ? it.alpha : 1)
        });

        // Rotating 3D Windmill Blades mounted high on windmill tower
        if (it.extraRotor) {
          const rp = this.project(it.x, it.y + 10, it.z + 52, cam);
          V.drawStack(ctx, 'windmill_rotor', rp.sx, rp.sy, state.time * 1.35 - cam.yaw, cam.zoom, {
            dpr,
            pitch: PITCH
          });
        }

        // Hero's Golden 3D Paraglider Wing overhead when gliding!
        if (it.kind === 'hero' && it.gliding) {
          const wp = this.project(it.x, it.y, it.z + 32, cam);
          V.drawStack(ctx, 'glider_wing', wp.sx, wp.sy, rot, cam.zoom, {
            dpr,
            pitch: PITCH
          });
        }

        // Enemy HP micro-bar & Frozen ice prism overlay
        if (it.kind === 'enemy') {
          const e = it.ref;
          if (e.frozenTimer > 0) {
            ctx.fillStyle = 'rgba(130, 232, 255, 0.42)';
            ctx.strokeStyle = '#E6FBFF';
            ctx.lineWidth = 2;
            const bw = (e.isBoss ? 34 : 18) * cam.zoom;
            const bh = (e.isBoss ? 44 : 24) * cam.zoom;
            ctx.fillRect(it.sx - bw * 0.5, it.sy - bh, bw, bh);
            ctx.strokeRect(it.sx - bw * 0.5, it.sy - bh, bw, bh);
          }
          if (!e.isBoss && e.hp < e.maxHp) {
            const bw = 28 * cam.zoom;
            const bx = it.sx - bw * 0.5;
            const by = it.sy - 38 * cam.zoom;
            ctx.fillStyle = 'rgba(14, 22, 34, 0.78)';
            ctx.fillRect(bx - 1, by - 1, bw + 2, 6);
            ctx.fillStyle = '#FF625A';
            ctx.fillRect(bx, by, bw * Math.max(0, e.hp / e.maxHp), 4);
          }
        }

        // Wild pet friendly heart beacon
        if (it.kind === 'wild_pet') {
          const bob = Math.sin(state.time * 4) * 3;
          ctx.fillStyle = '#FF7EB6';
          ctx.font = 'bold 14px sans-serif';
          ctx.textAlign = 'center';
          ctx.fillText('\u2665', it.sx, it.sy - 28 * cam.zoom + bob);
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
