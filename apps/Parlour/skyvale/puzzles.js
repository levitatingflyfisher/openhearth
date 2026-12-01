/* Skyvale 2.0 - 8 Tactile Zelda/Hogwarts Puzzles & 12 Treasure Chests */
(function (global) {
  'use strict';

  class PuzzleSystem {
    constructor(saved) {
      this.solved = new Set(saved && saved.solved ? saved.solved : []);
      this.openedChests = new Set(saved && saved.openedChests ? saved.openedChests : []);
      this.activeBeams = [];

      // 2 Brazier Shrines (P1 Sunmeadow, P4 Sapphire Falls)
      this.braziers = [
        // P1: Sunmeadow Brazier Shrine (one pre-lit so Wind Swirl OR Ember Bolt solves!)
        { id: 'b1a', puzzle: 'p1_sun_braziers', x: -135, y: 78, z: 0, lit: true },
        { id: 'b1b', puzzle: 'p1_sun_braziers', x: -82, y: 108, z: 0, lit: this.solved.has('p1_sun_braziers') },
        { id: 'b1c', puzzle: 'p1_sun_braziers', x: -130, y: 145, z: 0, lit: this.solved.has('p1_sun_braziers') },
        // P4: Sapphire Falls Brazier Shrine
        { id: 'b4a', puzzle: 'p4_falls_braziers', x: -575, y: 410, z: -12, lit: this.solved.has('p4_falls_braziers') },
        { id: 'b4b', puzzle: 'p4_falls_braziers', x: -645, y: 380, z: -12, lit: this.solved.has('p4_falls_braziers') },
        { id: 'b4c', puzzle: 'p4_falls_braziers', x: -690, y: 430, z: -12, lit: this.solved.has('p4_falls_braziers') }
      ];

      // 2 Sun-Prism Mirror Beam Shrines (P2 Cherry Shrine, P7 Starlight Observatory)
      this.mirrors = [
        // P2: Cherry Shrine (source mirror at -695,-395 -> mirror2 at -605,-395 -> crystal at -605,-475)
        { id: 'm2a', puzzle: 'p2_sakura_mirrors', x: -695, y: -395, z: 22, source: true, step: this.solved.has('p2_sakura_mirrors') ? 0 : 2 },
        { id: 'm2b', puzzle: 'p2_sakura_mirrors', x: -605, y: -395, z: 22, source: false, step: this.solved.has('p2_sakura_mirrors') ? 6 : 4 },
        // P7: Observatory Mirror Beam
        { id: 'm7a', puzzle: 'p7_astral_mirrors', x: -60, y: -740, z: 54, source: true, step: this.solved.has('p7_astral_mirrors') ? 0 : 1 },
        { id: 'm7b', puzzle: 'p7_astral_mirrors', x: 110, y: -740, z: 54, source: false, step: this.solved.has('p7_astral_mirrors') ? 6 : 2 }
      ];

      this.crystals = [
        { id: 'c2', puzzle: 'p2_sakura_mirrors', x: -605, y: -475, z: 22, lit: this.solved.has('p2_sakura_mirrors') },
        { id: 'c7', puzzle: 'p7_astral_mirrors', x: 110, y: -825, z: 54, lit: this.solved.has('p7_astral_mirrors') }
      ];

      // 2 Wind-Chime Resonance Pillars (P3 Cherry Chimes, P8 Starlight Chimes)
      this.chimes = [
        { id: 'ch3_1', puzzle: 'p3_cherry_chimes', order: 0, x: -720, y: -440, z: 22, lit: this.solved.has('p3_cherry_chimes') },
        { id: 'ch3_2', puzzle: 'p3_cherry_chimes', order: 1, x: -675, y: -490, z: 22, lit: this.solved.has('p3_cherry_chimes') },
        { id: 'ch3_3', puzzle: 'p3_cherry_chimes', order: 2, x: -575, y: -485, z: 22, lit: this.solved.has('p3_cherry_chimes') },

        { id: 'ch8_1', puzzle: 'p8_starlight_chimes', order: 0, x: -85, y: -810, z: 54, lit: this.solved.has('p8_starlight_chimes') },
        { id: 'ch8_2', puzzle: 'p8_starlight_chimes', order: 1, x: -20, y: -840, z: 54, lit: this.solved.has('p8_starlight_chimes') },
        { id: 'ch8_3', puzzle: 'p8_starlight_chimes', order: 2, x: 80, y: -840, z: 54, lit: this.solved.has('p8_starlight_chimes') },
        { id: 'ch8_4', puzzle: 'p8_starlight_chimes', order: 3, x: 135, y: -790, z: 54, lit: this.solved.has('p8_starlight_chimes') }
      ];
      this.chimeProgress = { p3_cherry_chimes: 0, p8_starlight_chimes: 0 };

      // 2 Sky-Ring Glider Courses (P5 Sapphire Glide, P6 Windmill Ridge Glide)
      this.skyRings = [
        // P5: Sapphire Falls -> Sunmeadow glide arc
        { id: 'r5_1', puzzle: 'p5_sapphire_rings', idx: 0, x: -455, y: 365, z: 52, collected: this.solved.has('p5_sapphire_rings'), active: true },
        { id: 'r5_2', puzzle: 'p5_sapphire_rings', idx: 1, x: -375, y: 290, z: 68, collected: this.solved.has('p5_sapphire_rings'), active: false },
        { id: 'r5_3', puzzle: 'p5_sapphire_rings', idx: 2, x: -290, y: 215, z: 72, collected: this.solved.has('p5_sapphire_rings'), active: false },
        { id: 'r5_4', puzzle: 'p5_sapphire_rings', idx: 3, x: -195, y: 155, z: 64, collected: this.solved.has('p5_sapphire_rings'), active: false },
        { id: 'r5_5', puzzle: 'p5_sapphire_rings', idx: 4, x: -105, y: 115, z: 50, collected: this.solved.has('p5_sapphire_rings'), active: false },

        // P6: Windmill Ridge -> Cloudcrown Peak glide arc
        { id: 'r6_1', puzzle: 'p6_ridge_rings', idx: 0, x: 725, y: 55, z: 92, collected: this.solved.has('p6_ridge_rings'), active: true },
        { id: 'r6_2', puzzle: 'p6_ridge_rings', idx: 1, x: 640, y: 145, z: 108, collected: this.solved.has('p6_ridge_rings'), active: false },
        { id: 'r6_3', puzzle: 'p6_ridge_rings', idx: 2, x: 545, y: 235, z: 116, collected: this.solved.has('p6_ridge_rings'), active: false },
        { id: 'r6_4', puzzle: 'p6_ridge_rings', idx: 3, x: 485, y: 325, z: 118, collected: this.solved.has('p6_ridge_rings'), active: false },
        { id: 'r6_5', puzzle: 'p6_ridge_rings', idx: 4, x: 550, y: 410, z: 114, collected: this.solved.has('p6_ridge_rings'), active: false }
      ];

      // 12 Treasure Chests (Moonberries + Starlight Shards!)
      this.chests = [
        { id: 'ch_1', x: -45, y: -110, z: 0, berries: 3, shards: 1 },
        { id: 'ch_2', x: 255, y: 15, z: 0, berries: 3, shards: 2 },
        { id: 'ch_3', x: -330, y: -265, z: 12, berries: 2, shards: 1 },
        { id: 'ch_4', x: -755, y: -450, z: 22, berries: 3, shards: 2 },
        { id: 'ch_5', x: -555, y: -460, z: 22, berries: 2, shards: 1 },
        { id: 'ch_6', x: -620, y: 520, z: -12, berries: 3, shards: 2 },
        { id: 'ch_7', x: 575, y: -185, z: 32, berries: 3, shards: 2 },
        { id: 'ch_8', x: 825, y: -120, z: 32, berries: 4, shards: 2 },
        { id: 'ch_9', x: 20, y: -468, z: 30, berries: 2, shards: 1 },
        { id: 'ch_10', x: 30, y: -790, z: 54, berries: 4, shards: 3 },
        { id: 'ch_11', x: 420, y: 235, z: 46, berries: 3, shards: 1 },
        { id: 'ch_12', x: 650, y: 490, z: 72, berries: 5, shards: 5 }
      ];

      this.recomputeBeams(null);
    }

    serialize() {
      return {
        solved: Array.from(this.solved),
        openedChests: Array.from(this.openedChests)
      };
    }

    completePuzzle(puzzleId, title, x, y, z, state) {
      if (this.solved.has(puzzleId)) return;
      this.solved.add(puzzleId);
      if (state) {
        state.hero.shards += 2;
        state.hero.berries += 2;
        global.SkyvaleAudio.puzzleSolve();
        state.spawnBurst(x, y, z + 20, '#FFE870', 24);
        state.combat.addPopup(x, y, z + 20, 'SHRINE SOLVED!', '#FFE870', true);
        state.toast(`${title} Solved! +2 Starlight Shards`);
        state.syncHud();
        state.save();
      }
    }

    igniteBrazier(b, state) {
      if (b.lit) return false;
      b.lit = true;
      global.SkyvaleAudio.ember();
      state.spawnBurst(b.x, b.y, b.z + 18, '#FF883A', 14);
      state.combat.addPopup(b.x, b.y, b.z + 16, 'IGNITED!', '#FFB054', false);
      const group = this.braziers.filter((x) => x.puzzle === b.puzzle);
      if (group.every((x) => x.lit)) {
        const label = b.puzzle === 'p1_sun_braziers' ? 'Sunmeadow Brazier Shrine' : 'Sapphire Falls Brazier Shrine';
        this.completePuzzle(b.puzzle, label, b.x, b.y, b.z, state);
      }
      return true;
    }

    onElementSkill(elem, x, y, z, radius, state) {
      if (elem === 'ember') {
        for (const b of this.braziers) {
          if (!b.lit && Math.hypot(b.x - x, b.y - y) <= radius + 36) {
            this.igniteBrazier(b, state);
          }
        }
      } else if (elem === 'wind') {
        // Swirl spreads fire from any lit brazier within range to nearby unlit braziers!
        const litNear = this.braziers.find((b) => b.lit && Math.hypot(b.x - x, b.y - y) <= radius + 40);
        if (litNear) {
          for (const b of this.braziers) {
            if (!b.lit && Math.hypot(b.x - litNear.x, b.y - litNear.y) <= 130) {
              this.igniteBrazier(b, state);
            }
          }
        }
      }
    }

    recomputeBeams(state) {
      this.activeBeams = [];
      for (const c of this.crystals) c.lit = this.solved.has(c.puzzle);

      const puzzles = ['p2_sakura_mirrors', 'p7_astral_mirrors'];
      for (const pid of puzzles) {
        const src = this.mirrors.find((m) => m.puzzle === pid && m.source);
        const rel = this.mirrors.find((m) => m.puzzle === pid && !m.source);
        const crys = this.crystals.find((c) => c.puzzle === pid);
        if (!src || !rel || !crys) continue;

        const a1 = (src.step % 8) * (Math.PI / 4);
        const dx1 = Math.cos(a1), dy1 = Math.sin(a1);
        // Check if beam 1 hits relay mirror
        const toRelX = rel.x - src.x, toRelY = rel.y - src.y;
        const dist1 = Math.hypot(toRelX, toRelY);
        const dot1 = (toRelX * dx1 + toRelY * dy1) / (dist1 || 1);
        if (dot1 > 0.92) {
          this.activeBeams.push({ x1: src.x, y1: src.y, z1: src.z, x2: rel.x, y2: rel.y, z2: rel.z });
          const a2 = (rel.step % 8) * (Math.PI / 4);
          const dx2 = Math.cos(a2), dy2 = Math.sin(a2);
          const toCryX = crys.x - rel.x, toCryY = crys.y - rel.y;
          const dist2 = Math.hypot(toCryX, toCryY);
          const dot2 = (toCryX * dx2 + toCryY * dy2) / (dist2 || 1);
          if (dot2 > 0.92) {
            this.activeBeams.push({ x1: rel.x, y1: rel.y, z1: rel.z, x2: crys.x, y2: crys.y, z2: crys.z });
            crys.lit = true;
            const title = pid === 'p2_sakura_mirrors' ? 'Sakura Sun-Mirror Shrine' : 'Astral Observatory Mirror Shrine';
            this.completePuzzle(pid, title, crys.x, crys.y, crys.z, state);
          } else {
            this.activeBeams.push({ x1: rel.x, y1: rel.y, z1: rel.z, x2: rel.x + dx2 * 130, y2: rel.y + dy2 * 130, z2: rel.z });
          }
        } else {
          this.activeBeams.push({ x1: src.x, y1: src.y, z1: src.z, x2: src.x + dx1 * 130, y2: src.y + dy1 * 130, z2: src.z });
        }
      }
    }

    ringChime(ch, state) {
      if (this.solved.has(ch.puzzle)) {
        global.SkyvaleAudio.chime(ch.order);
        return;
      }
      const expected = this.chimeProgress[ch.puzzle] || 0;
      global.SkyvaleAudio.chime(ch.order);
      state.spawnBurst(ch.x, ch.y, ch.z + 24, '#8CF5DC', 10);
      if (ch.order === expected) {
        ch.lit = true;
        this.chimeProgress[ch.puzzle] = expected + 1;
        state.combat.addPopup(ch.x, ch.y, ch.z + 22, `NOTE ${ch.order + 1}!`, '#9CF5DD', false);
        const group = this.chimes.filter((c) => c.puzzle === ch.puzzle);
        if (group.every((c) => c.lit)) {
          const title = ch.puzzle === 'p3_cherry_chimes' ? 'Cherry Wind-Chime Shrine' : 'Starlight Chime Sanctuary';
          this.completePuzzle(ch.puzzle, title, ch.x, ch.y, ch.z, state);
        }
      } else {
        // Reset sequence gently with hint!
        this.chimeProgress[ch.puzzle] = 0;
        for (const c of this.chimes) if (c.puzzle === ch.puzzle) c.lit = false;
        state.combat.addPopup(ch.x, ch.y, ch.z + 22, `Start at Chime 1`, '#FFD884', false);
      }
    }

    findInteractable(hx, hy, hz, pets) {
      // 1. Wild pet nearby?
      const wild = pets.findNearbyWild(hx, hy, hz);
      if (wild) return { kind: 'wild_pet', ref: wild, label: `Befriend ${wild.name}` };

      // 2. Unopened chest
      for (const ch of this.chests) {
        if (!this.openedChests.has(ch.id) && Math.hypot(ch.x - hx, ch.y - hy) < 56 && Math.abs(ch.z - hz) < 34) {
          return { kind: 'chest', ref: ch, label: 'Open Treasure Chest' };
        }
      }

      // 3. Sun-Mirror
      for (const m of this.mirrors) {
        if (Math.hypot(m.x - hx, m.y - hy) < 56 && Math.abs(m.z - hz) < 34) {
          return { kind: 'mirror', ref: m, label: 'Rotate Brass Mirror' };
        }
      }

      // 4. Wind-Chime Pillar
      for (const c of this.chimes) {
        if (Math.hypot(c.x - hx, c.y - hy) < 56 && Math.abs(c.z - hz) < 34) {
          return { kind: 'chime', ref: c, label: `Ring Chime #${c.order + 1}` };
        }
      }

      // 5. Unlit Brazier
      for (const b of this.braziers) {
        if (!b.lit && Math.hypot(b.x - hx, b.y - hy) < 58 && Math.abs(b.z - hz) < 34) {
          return { kind: 'brazier', ref: b, label: 'Light Brazier (Ember)' };
        }
      }

      // 6. Sanctuary Cottage door
      if (Math.hypot(-112 - hx, -52 - hy) < 62 && Math.abs(hz) < 30) {
        return { kind: 'sanctuary', label: 'Enter Pet Sanctuary' };
      }

      return null;
    }

    interact(target, state) {
      if (!target) return false;
      if (target.kind === 'wild_pet') {
        state.pets.befriend(target.ref, state);
        return true;
      }
      if (target.kind === 'chest') {
        const ch = target.ref;
        this.openedChests.add(ch.id);
        state.hero.berries += ch.berries;
        state.hero.shards += ch.shards;
        global.SkyvaleAudio.chestOpen();
        state.spawnBurst(ch.x, ch.y, ch.z + 14, '#FFE26E', 18);
        state.combat.addPopup(ch.x, ch.y, ch.z + 18, `+${ch.berries} Berries  +${ch.shards} Shards`, '#FFE97D', true);
        state.syncHud();
        state.save();
        return true;
      }
      if (target.kind === 'mirror') {
        target.ref.step = (target.ref.step + 1) % 8;
        global.SkyvaleAudio.chime(2);
        this.recomputeBeams(state);
        return true;
      }
      if (target.kind === 'chime') {
        this.ringChime(target.ref, state);
        return true;
      }
      if (target.kind === 'brazier') {
        this.igniteBrazier(target.ref, state);
        return true;
      }
      if (target.kind === 'sanctuary') {
        state.openVivarium();
        return true;
      }
      return false;
    }

    update(dt, state) {
      const h = state.hero;
      for (const r of this.skyRings) {
        if (r.collected) continue;
        if (Math.hypot(r.x - h.x, r.y - h.y) < 36 && Math.abs(r.z - h.z) < 38) {
          r.collected = true;
          h.stamina = Math.min(h.maxStamina, h.stamina + 35);
          h.vz = Math.max(h.vz, 58);
          global.SkyvaleAudio.chime(r.idx + 1);
          state.spawnBurst(r.x, r.y, r.z, '#FFE875', 14);
          state.combat.addPopup(r.x, r.y, r.z + 12, `RING ${r.idx + 1}/5!`, '#FFE97A', false);
          const group = this.skyRings.filter((k) => k.puzzle === r.puzzle);
          const next = group.find((k) => !k.collected);
          if (next) next.active = true;
          else {
            const title = r.puzzle === 'p5_sapphire_rings' ? 'Sapphire Sky-Ring Course' : 'Windmill Ridge Sky-Ring Course';
            this.completePuzzle(r.puzzle, title, r.x, r.y, r.z, state);
          }
        }
      }
    }

    getRenderables() {
      const out = [];
      for (const b of this.braziers) {
        out.push({
          kind: 'brazier',
          model: b.lit ? 'brazier_lit' : 'brazier_unlit',
          x: b.x, y: b.y, z: b.z, zGround: b.z, yaw: 0, shadowR: 12
        });
      }
      for (const m of this.mirrors) {
        out.push({
          kind: 'mirror',
          model: 'sun_mirror',
          x: m.x, y: m.y, z: m.z, zGround: m.z,
          yaw: (m.step % 8) * (Math.PI / 4) - Math.PI * 0.5,
          shadowR: 13
        });
      }
      for (const c of this.crystals) {
        out.push({
          kind: 'crystal',
          model: c.lit ? 'prism_crystal_lit' : 'prism_crystal',
          x: c.x, y: c.y, z: c.z, zGround: c.z, yaw: 0, shadowR: 12
        });
      }
      for (const ch of this.chimes) {
        out.push({
          kind: 'chime',
          model: ch.lit ? 'chime_pillar_lit' : 'chime_pillar',
          x: ch.x, y: ch.y, z: ch.z, zGround: ch.z, yaw: 0, shadowR: 12
        });
      }
      for (const t of this.chests) {
        out.push({
          kind: 'chest',
          model: this.openedChests.has(t.id) ? 'chest_open' : 'chest_closed',
          x: t.x, y: t.y, z: t.z, zGround: t.z, yaw: 0, shadowR: 13
        });
      }
      return out;
    }
  }

  global.SkyvalePuzzles = { PuzzleSystem };
})(window);
