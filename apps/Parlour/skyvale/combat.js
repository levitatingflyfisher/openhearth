/* Skyvale 2.0 - Zelda/Genshin Action Combat, Elemental Reactions & 3 Mini-Bosses */
(function (global) {
  'use strict';

  const ELEMENTS = ['wind', 'ember', 'frost'];
  const ELEM_META = {
    wind: { label: 'GALE', name: 'Wind', col: '#5CF5CA', cd: 2.2 },
    ember: { label: 'FIRE', name: 'Ember', col: '#FF784E', cd: 2.0 },
    frost: { label: 'FROST', name: 'Frost', col: '#78E2FF', cd: 2.4 }
  };

  function makeEnemy(def) {
    return {
      id: def.id,
      name: def.name,
      kind: def.kind,
      model: def.kind,
      isBoss: !!def.isBoss,
      homeX: def.x,
      homeY: def.y,
      homeZ: def.z,
      x: def.x,
      y: def.y,
      z: def.z,
      vx: 0,
      vy: 0,
      yaw: 0,
      hp: def.hp,
      maxHp: def.hp,
      innateAura: def.aura || null,
      aura: def.aura || null,
      auraTimer: def.aura ? 999 : 0,
      frozenTimer: 0,
      stunTimer: 0,
      hitFlash: 0,
      atkTimer: 1.6 + Math.random() * 1.2,
      respawnTimer: 0,
      dead: false,
      seed: Math.random() * 10,
      scaleMul: def.isBoss ? 1.05 : 1.0,
      aggroR: def.isBoss ? 210 : 165,
      defeatedOnce: false
    };
  }

  class CombatSystem {
    constructor(saved) {
      this.defeatedBosses = new Set(saved && saved.defeatedBosses ? saved.defeatedBosses : []);
      this.slashes = [];
      this.shockwaves = [];
      this.telegraphs = [];
      this.projectiles = [];
      this.popups = [];
      this.ghosts = [];
      this.icePads = [];
      this.hitstopTimer = 0;
      this.slowMoTimer = 0;
      this.activeBoss = null;

      this.enemies = [
        // Sunmeadow Sanctuary (immediate fun right beside spawn!)
        makeEnemy({ id: 'e_sun_dew1', name: 'Dew Slime', kind: 'slime_dew', x: 86, y: 52, z: 0, hp: 56, aura: 'dew' }),
        makeEnemy({ id: 'e_sun_emb1', name: 'Ember Slime', kind: 'slime_ember', x: 126, y: 20, z: 0, hp: 56, aura: 'ember' }),
        makeEnemy({ id: 'e_sun_dew2', name: 'Dew Slime', kind: 'slime_dew', x: 102, y: -28, z: 0, hp: 56, aura: 'dew' }),
        makeEnemy({ id: 'boss_golem', name: 'Mossback Stone Golem', kind: 'boss_golem', x: 230, y: -15, z: 0, hp: 220, isBoss: true }),

        // Whispering Cherry Shrine
        makeEnemy({ id: 'e_ch_imp1', name: 'Bramble Imp', kind: 'bramble_imp', x: -605, y: -365, z: 22, hp: 64 }),
        makeEnemy({ id: 'e_ch_imp2', name: 'Bramble Imp', kind: 'bramble_imp', x: -705, y: -455, z: 22, hp: 64 }),
        makeEnemy({ id: 'e_ch_emb1', name: 'Ember Slime', kind: 'slime_ember', x: -570, y: -430, z: 22, hp: 58, aura: 'ember' }),

        // Sapphire Falls
        makeEnemy({ id: 'e_sf_dew1', name: 'Dew Slime', kind: 'slime_dew', x: -575, y: 450, z: -12, hp: 60, aura: 'dew' }),
        makeEnemy({ id: 'e_sf_dew2', name: 'Dew Slime', kind: 'slime_dew', x: -655, y: 430, z: -12, hp: 60, aura: 'dew' }),
        makeEnemy({ id: 'e_sf_imp1', name: 'Bramble Imp', kind: 'bramble_imp', x: -545, y: 345, z: -12, hp: 66 }),

        // Windmill Ridge
        makeEnemy({ id: 'e_wm_sen1', name: 'Clockwork Sentry', kind: 'clockwork_sentry', x: 605, y: -110, z: 32, hp: 80 }),
        makeEnemy({ id: 'e_wm_sen2', name: 'Clockwork Sentry', kind: 'clockwork_sentry', x: 755, y: -150, z: 32, hp: 80 }),
        makeEnemy({ id: 'boss_harpy', name: 'Tempest Harpy Matriarch', kind: 'boss_harpy', x: 715, y: -90, z: 32, hp: 260, isBoss: true, aura: 'wind' }),

        // Starlight Observatory
        makeEnemy({ id: 'e_ob_sen1', name: 'Clockwork Sentry', kind: 'clockwork_sentry', x: -35, y: -735, z: 54, hp: 85 }),
        makeEnemy({ id: 'e_ob_sen2', name: 'Clockwork Sentry', kind: 'clockwork_sentry', x: 95, y: -735, z: 54, hp: 85 }),
        makeEnemy({ id: 'boss_warden', name: 'Astral Ruin Warden', kind: 'boss_warden', x: 30, y: -790, z: 54, hp: 300, isBoss: true }),

        // Cloudcrown Peak
        makeEnemy({ id: 'e_cc_dew1', name: 'Dew Slime', kind: 'slime_dew', x: 600, y: 470, z: 72, hp: 68, aura: 'dew' }),
        makeEnemy({ id: 'e_cc_emb1', name: 'Ember Slime', kind: 'slime_ember', x: 695, y: 480, z: 72, hp: 68, aura: 'ember' })
      ];
    }

    serialize() {
      return { defeatedBosses: Array.from(this.defeatedBosses) };
    }

    addPopup(x, y, z, text, col, big) {
      this.popups.push({ x, y, z, text, col: col || '#FFFFFF', big: !!big, t: 0, dur: big ? 1.15 : 0.85 });
    }

    addShockwave(x, y, z, r0, r1, col, dur, thick) {
      this.shockwaves.push({ x, y, z, r0, r1, col, t: 0, dur: dur || 0.34, thick: thick || 6 });
    }

    findNearestEnemy(x, y, z, maxR) {
      let best = null, bestD = maxR || 155;
      for (const e of this.enemies) {
        if (e.dead) continue;
        const d = Math.hypot(e.x - x, e.y - y);
        if (d < bestD && Math.abs(e.z - z) < 55) {
          bestD = d;
          best = e;
        }
      }
      return best;
    }

    applyElementAndDamage(enemy, baseDmg, elem, kbX, kbY, state) {
      if (enemy.dead) return;
      let dmg = baseDmg;
      const activePet = state.pets.getActive();
      const reactMult = activePet && activePet.id === 'nimbus_dragon' ? 1.25 : 1.0;

      // Frozen shatter bonus on physical blade hits!
      if (!elem && enemy.frozenTimer > 0) {
        enemy.frozenTimer = 0;
        dmg += Math.round(18 * reactMult);
        global.SkyvaleAudio.reaction('shatter');
        state.spawnBurst(enemy.x, enemy.y, enemy.z + 12, '#B2F4FF', 16);
        this.addPopup(enemy.x, enemy.y, enemy.z + 24, 'SHATTER!', '#A8F4FF', true);
      }

      // Elemental reactions!
      if (elem) {
        const cur = enemy.aura;
        if (elem === 'wind' && (cur === 'ember' || cur === 'dew' || cur === 'frost')) {
          // SWIRL AoE reaction!
          const bonus = Math.round(18 * reactMult);
          dmg += bonus;
          global.SkyvaleAudio.reaction('swirl');
          const swirlCol = cur === 'ember' ? '#FF9052' : (cur === 'frost' ? '#8CEBFF' : '#5CE6FF');
          this.addShockwave(enemy.x, enemy.y, enemy.z, 12, 105, '#5CF5CA', 0.36, 7);
          state.spawnBurst(enemy.x, enemy.y, enemy.z + 14, swirlCol, 18);
          this.addPopup(enemy.x, enemy.y, enemy.z + 28, 'SWIRL!', '#66FFDA', true);
          // Spread aura + splash damage to nearby enemies
          for (const other of this.enemies) {
            if (other !== enemy && !other.dead && Math.hypot(other.x - enemy.x, other.y - enemy.y) < 115) {
              other.hp -= Math.round(14 * reactMult);
              other.aura = cur;
              other.auraTimer = 6;
              other.hitFlash = 0.2;
              if (other.hp <= 0) this.killEnemy(other, state);
            }
          }
          if (!enemy.innateAura) enemy.aura = null;
        } else if (elem === 'ember' && (cur === 'dew' || cur === 'frost')) {
          // VAPORIZE or MELT x2 burst!
          const isMelt = cur === 'frost';
          dmg = Math.round(dmg * 2 * reactMult);
          enemy.frozenTimer = 0;
          global.SkyvaleAudio.reaction(isMelt ? 'melt' : 'vaporize');
          this.addShockwave(enemy.x, enemy.y, enemy.z, 10, 88, '#FF8B47', 0.32, 8);
          state.spawnBurst(enemy.x, enemy.y, enemy.z + 14, '#FFA447', 20);
          this.addPopup(enemy.x, enemy.y, enemy.z + 28, isMelt ? 'MELT x2!' : 'VAPORIZE x2!', '#FF9457', true);
          if (!enemy.innateAura) enemy.aura = null;
        } else if (elem === 'frost' && cur === 'dew') {
          // FROZEN!
          enemy.frozenTimer = enemy.isBoss ? 1.8 : 3.4;
          enemy.aura = 'frost';
          enemy.auraTimer = 6;
          global.SkyvaleAudio.reaction('frozen');
          state.spawnBurst(enemy.x, enemy.y, enemy.z + 14, '#B0F2FF', 16);
          this.addPopup(enemy.x, enemy.y, enemy.z + 28, 'FROZEN!', '#96ECFF', true);
        } else if (elem === 'frost' && cur === 'ember') {
          dmg = Math.round(dmg * 1.75 * reactMult);
          global.SkyvaleAudio.reaction('melt');
          this.addPopup(enemy.x, enemy.y, enemy.z + 28, 'MELT!', '#FFAD66', true);
          if (!enemy.innateAura) enemy.aura = null;
        } else {
          // Apply fresh aura
          enemy.aura = elem;
          enemy.auraTimer = 6;
          if (elem === 'frost') {
            enemy.frozenTimer = enemy.isBoss ? 1.2 : 2.6;
            this.addPopup(enemy.x, enemy.y, enemy.z + 24, 'FROZEN!', '#96ECFF', false);
          }
        }
      }

      if (enemy.stunTimer > 0) dmg = Math.round(dmg * 1.45);
      enemy.hp -= dmg;
      enemy.hitFlash = 0.18;
      if (!enemy.isBoss) {
        enemy.vx += kbX;
        enemy.vy += kbY;
      }
      this.addPopup(enemy.x + (Math.random() - 0.5) * 14, enemy.y, enemy.z + 14, `${dmg}`, elem ? ELEM_META[elem].col : '#FFF7C2', dmg >= 28);
      state.shake(dmg >= 26 ? 6.5 : 3.2);

      if (enemy.hp <= 0) {
        this.killEnemy(enemy, state);
      }
    }

    killEnemy(enemy, state) {
      enemy.dead = true;
      enemy.hp = 0;
      enemy.respawnTimer = enemy.isBoss ? 75 : 28;
      state.spawnBurst(enemy.x, enemy.y, enemy.z + 14, '#FFE884', enemy.isBoss ? 34 : 16);
      state.hero.berries += enemy.isBoss ? 4 : 1;
      if (enemy.isBoss) {
        this.defeatedBosses.add(enemy.id);
        state.hero.shards += 4;
        global.SkyvaleAudio.bossDefeat();
        this.addPopup(enemy.x, enemy.y, enemy.z + 28, 'GUARDIAN DEFEATED!', '#FFE875', true);
        state.toast(`${enemy.name} vanquished! +4 Starlight Shards & +4 Moonberries!`);
        state.save();
      } else {
        global.SkyvaleAudio.hit(true);
        this.addPopup(enemy.x, enemy.y, enemy.z + 18, '+1 Berry', '#FF9AD0', false);
      }
      state.syncHud();
    }

    starbladeAttack(state) {
      const h = state.hero;
      if (h.attackCd > 0) return;

      // Glider Plunge Attack when airborne!
      if (!h.grounded && h.z > h.groundZ + 14) {
        h.gliding = false;
        h.plunging = true;
        h.vz = -340;
        h.attackCd = 0.35;
        global.SkyvaleAudio.slash(2);
        this.addPopup(h.x, h.y, h.z + 18, 'PLUNGE!', '#FFE875', false);
        return;
      }

      // Soft-target snap toward nearest enemy within 155px!
      const lock = this.findNearestEnemy(h.x, h.y, h.z, 155);
      if (lock) {
        h.yaw = Math.atan2(lock.y - h.y, lock.x - h.x) - Math.PI * 0.5;
      }

      const step = h.comboStep % 3;
      h.comboStep = (step + 1) % 3;
      h.comboReset = 0.85;
      h.attackCd = step === 2 ? 0.36 : 0.21;

      const fx = Math.cos(h.yaw + Math.PI * 0.5);
      const fy = Math.sin(h.yaw + Math.PI * 0.5);
      h.vx += fx * (step === 2 ? 130 : 75);
      h.vy += fy * (step === 2 ? 130 : 75);

      const range = step === 2 ? 96 : 78;
      const dmg = step === 2 ? 26 : (step === 1 ? 17 : 13);
      const col = step === 2 ? '#FFE46B' : (step === 1 ? '#8CF2FF' : '#FFF7D6');

      this.slashes.push({
        x: h.x + fx * 14,
        y: h.y + fy * 14,
        z: h.z,
        angle: h.yaw + Math.PI * 0.5,
        arc: step === 2 ? Math.PI * 1.45 : Math.PI * 0.95,
        r: range * 0.72,
        width: step === 2 ? 15 : 10,
        col,
        t: 0,
        dur: step === 2 ? 0.26 : 0.17
      });

      if (step === 2) {
        this.addShockwave(h.x + fx * 18, h.y + fy * 18, h.z, 14, 92, '#FFE670', 0.28, 7);
      }

      global.SkyvaleAudio.slash(step);

      let landed = false;
      for (const e of this.enemies) {
        if (e.dead) continue;
        const dx = e.x - h.x, dy = e.y - h.y;
        const dist = Math.hypot(dx, dy);
        if (dist <= range + (e.isBoss ? 22 : 10) && Math.abs(e.z - h.z) < 42) {
          const kb = step === 2 ? 155 : 75;
          this.applyElementAndDamage(e, dmg, null, (dx / (dist || 1)) * kb, (dy / (dist || 1)) * kb, state);
          state.spawnBurst(e.x, e.y, e.z + 12, col, step === 2 ? 14 : 8);
          landed = true;
        }
      }

      if (landed) {
        global.SkyvaleAudio.hit(step === 2);
        this.hitstopTimer = step === 2 ? 0.055 : 0.036;
      }

      // Also ring Wind Chimes if struck with Starblade!
      for (const ch of state.puzzles.chimes) {
        if (Math.hypot(ch.x - h.x, ch.y - h.y) < 76 && Math.abs(ch.z - h.z) < 34) {
          state.puzzles.ringChime(ch, state);
        }
      }
    }

    onPlungeLand(state) {
      const h = state.hero;
      h.plunging = false;
      global.SkyvaleAudio.plunge();
      state.shake(8.5);
      this.addShockwave(h.x, h.y, h.z, 12, 115, '#FFE26A', 0.38, 10);
      state.spawnBurst(h.x, h.y, h.z + 8, '#FFE888', 24);
      this.addPopup(h.x, h.y, h.z + 24, 'METEOR SLAM!', '#FFE870', true);
      for (const e of this.enemies) {
        if (e.dead) continue;
        const dx = e.x - h.x, dy = e.y - h.y;
        const dist = Math.hypot(dx, dy);
        if (dist <= 120 && Math.abs(e.z - h.z) < 48) {
          e.stunTimer = Math.max(e.stunTimer, 1.5);
          this.applyElementAndDamage(e, 34, null, (dx / (dist || 1)) * 180, (dy / (dist || 1)) * 180, state);
        }
      }
      this.hitstopTimer = 0.06;
    }

    castElementalSkill(state) {
      const h = state.hero;
      if (h.skillCd > 0) return;

      const elem = h.element;
      const meta = ELEM_META[elem];
      const activePet = state.pets.getActive();
      const cdMul = activePet && activePet.id === 'crystal_fawn' ? 0.75 : 1.0;
      h.skillCd = meta.cd * cdMul;
      h.skillMaxCd = h.skillCd;

      const lock = this.findNearestEnemy(h.x, h.y, h.z, 195);
      if (lock) {
        h.yaw = Math.atan2(lock.y - h.y, lock.x - h.x) - Math.PI * 0.5;
      }
      const fx = Math.cos(h.yaw + Math.PI * 0.5);
      const fy = Math.sin(h.yaw + Math.PI * 0.5);

      if (elem === 'wind') {
        global.SkyvaleAudio.gale();
        this.addShockwave(h.x, h.y, h.z, 14, 132, '#5CF5CA', 0.36, 9);
        state.spawnBurst(h.x, h.y, h.z + 12, '#82FFE0', 22);
        state.puzzles.onElementSkill('wind', h.x, h.y, h.z, 130, state);
        for (const e of this.enemies) {
          if (e.dead) continue;
          const dx = e.x - h.x, dy = e.y - h.y;
          const dist = Math.hypot(dx, dy);
          if (dist <= 135 && Math.abs(e.z - h.z) < 55) {
            this.applyElementAndDamage(e, 16, 'wind', (dx / (dist || 1)) * 90, (dy / (dist || 1)) * 90, state);
          }
        }
      } else if (elem === 'ember') {
        global.SkyvaleAudio.ember();
        const tx = h.x + fx * 58, ty = h.y + fy * 58;
        this.addShockwave(tx, ty, h.z, 10, 96, '#FF784E', 0.32, 8);
        state.spawnBurst(tx, ty, h.z + 14, '#FFA447', 22);
        state.puzzles.onElementSkill('ember', tx, ty, h.z, 108, state);
        for (const e of this.enemies) {
          if (e.dead) continue;
          const dx = e.x - tx, dy = e.y - ty;
          const dist = Math.hypot(dx, dy);
          if (dist <= 115 && Math.abs(e.z - h.z) < 55) {
            this.applyElementAndDamage(e, 20, 'ember', fx * 90, fy * 90, state);
          }
        }
      } else if (elem === 'frost') {
        global.SkyvaleAudio.frost();
        this.addShockwave(h.x, h.y, h.z, 12, 126, '#78E2FF', 0.38, 9);
        state.spawnBurst(h.x, h.y, h.z + 12, '#C8F7FF', 22);
        // Freeze pond water into walkable Ice Pads!
        for (const isl of state.world.islands) {
          if (!isl.ponds) continue;
          for (const pond of isl.ponds) {
            if (Math.hypot(h.x - pond.x, h.y - pond.y) < pond.r + 75) {
              this.icePads.push({ x: h.x + fx * 28, y: h.y + fy * 28, z: isl.z, r: 52, island: isl, life: 6.5 });
            }
          }
        }
        for (const e of this.enemies) {
          if (e.dead) continue;
          const dx = e.x - h.x, dy = e.y - h.y;
          const dist = Math.hypot(dx, dy);
          if (dist <= 128 && Math.abs(e.z - h.z) < 55) {
            this.applyElementAndDamage(e, 16, 'frost', (dx / (dist || 1)) * 60, (dy / (dist || 1)) * 60, state);
          }
        }
      }
      state.syncHud();
    }

    dodgeDash(state) {
      const h = state.hero;
      if (h.dodgeCd > 0) return;
      const activePet = state.pets.getActive();
      h.dodgeCd = activePet && activePet.id === 'gale_corgi' ? 0.55 : 0.72;
      h.iFrames = 0.36;

      const fx = Math.cos(h.yaw + Math.PI * 0.5);
      const fy = Math.sin(h.yaw + Math.PI * 0.5);
      h.vx = fx * 320;
      h.vy = fy * 320;

      for (let i = 0; i < 4; i++) {
        this.ghosts.push({
          x: h.x - fx * i * 7,
          y: h.y - fy * i * 7,
          z: h.z,
          yaw: h.yaw,
          life: 0.28 - i * 0.04,
          maxLife: 0.28
        });
      }

      // Check for Perfect Dodge (Flurry Spark!) against imminent enemy telegraph!
      let perfect = false;
      for (const tg of this.telegraphs) {
        if (Math.hypot(tg.x - h.x, tg.y - h.y) <= tg.r + 24 && tg.elapsed / tg.duration > 0.45) {
          perfect = true;
          break;
        }
      }
      global.SkyvaleAudio.dodge(perfect);
      if (perfect) {
        this.slowMoTimer = 0.75;
        h.skillCd = 0;
        this.addShockwave(h.x, h.y, h.z, 10, 82, '#FFE878', 0.34, 7);
        this.addPopup(h.x, h.y, h.z + 26, 'PERFECT DODGE!', '#FFE978', true);
      }
    }

    companionStrike(pet, foe) {
      const elem = pet.assistElem === 'dew' ? 'frost' : (pet.assistElem === 'ember' ? 'ember' : 'wind');
      this.projectiles.push({
        friendly: true,
        elem,
        x: pet.wx,
        y: pet.wy,
        z: pet.wz + 12,
        vx: (foe.x - pet.wx) * 2.4,
        vy: (foe.y - pet.wy) * 2.4,
        col: ELEM_META[elem] ? ELEM_META[elem].col : '#FFE875',
        life: 0.75,
        dmg: 10
      });
    }

    damageHero(halfHearts, fromX, fromY, state) {
      const h = state.hero;
      if (h.iFrames > 0 || h.hurtFlash > 0) return;

      // Moss Turtle Leaf Shield!
      if (state.pets.getActive().id === 'moss_turtle' && state.pets.shieldReady) {
        state.pets.shieldReady = false;
        state.pets.shieldTimer = 18;
        h.iFrames = 0.6;
        global.SkyvaleAudio.chime(4);
        this.addShockwave(h.x, h.y, h.z, 10, 56, '#8BF2A0', 0.28, 6);
        this.addPopup(h.x, h.y, h.z + 22, 'SHIELDED!', '#8BF2A0', false);
        return;
      }

      h.hp = Math.max(0, h.hp - halfHearts);
      h.iFrames = 0.9;
      h.hurtFlash = 0.24;
      const dx = h.x - fromX, dy = h.y - fromY;
      const d = Math.hypot(dx, dy) || 1;
      h.vx += (dx / d) * 145;
      h.vy += (dy / d) * 145;
      global.SkyvaleAudio.hit(true);
      state.shake(7);
      this.addPopup(h.x, h.y, h.z + 20, `-${halfHearts * 0.5} HEART`, '#FF7A85', false);
      state.syncHud();

      if (h.hp <= 0) {
        // Cozy Starlight Rescue! Zero lost loot!
        const sp = state.world.getNearestSpawn(h.x, h.y);
        h.hp = h.maxHp;
        h.x = sp.x;
        h.y = sp.y;
        h.z = sp.z;
        h.vx = 0;
        h.vy = 0;
        h.vz = 0;
        h.gliding = false;
        h.iFrames = 1.6;
        for (const e of this.enemies) {
          if (e.isBoss && !e.dead) {
            e.hp = e.maxHp;
            e.x = e.homeX;
            e.y = e.homeY;
          }
        }
        global.SkyvaleAudio.heal();
        state.spawnBurst(h.x, h.y, h.z + 16, '#FFE884', 24);
        state.toast(`Starlight Rescue returned you safely to ${sp.name}!`);
        state.syncHud();
      }
    }

    update(dt, state) {
      if (this.hitstopTimer > 0) {
        this.hitstopTimer = Math.max(0, this.hitstopTimer - dt);
        return;
      }
      const simDt = this.slowMoTimer > 0 ? dt * 0.35 : dt;
      if (this.slowMoTimer > 0) this.slowMoTimer = Math.max(0, this.slowMoTimer - dt);

      const h = state.hero;
      let nearestBoss = null;
      let nearestBossD = 195;

      // Update enemies & 3 Mini-Boss Guardians
      for (const e of this.enemies) {
        if (e.dead) {
          e.respawnTimer -= simDt;
          if (e.respawnTimer <= 0) {
            e.dead = false;
            e.hp = e.maxHp;
            e.x = e.homeX;
            e.y = e.homeY;
            e.z = e.homeZ;
            e.aura = e.innateAura;
          }
          continue;
        }

        if (e.hitFlash > 0) e.hitFlash = Math.max(0, e.hitFlash - simDt);
        if (e.stunTimer > 0) e.stunTimer = Math.max(0, e.stunTimer - simDt);
        if (e.frozenTimer > 0) {
          e.frozenTimer = Math.max(0, e.frozenTimer - simDt);
          continue;
        }
        if (e.aura && !e.innateAura) {
          e.auraTimer -= simDt;
          if (e.auraTimer <= 0) e.aura = null;
        }

        // Knockback friction
        e.x += e.vx * simDt;
        e.y += e.vy * simDt;
        e.vx *= Math.pow(0.015, simDt);
        e.vy *= Math.pow(0.015, simDt);

        // Keep enemies on their home island bounds
        const homeDist = Math.hypot(e.x - e.homeX, e.y - e.homeY);
        if (homeDist > (e.isBoss ? 120 : 95)) {
          e.x += (e.homeX - e.x) * simDt * 1.4;
          e.y += (e.homeY - e.y) * simDt * 1.4;
        }

        const dx = h.x - e.x, dy = h.y - e.y;
        const dist = Math.hypot(dx, dy);

        if (e.isBoss && dist < nearestBossD && Math.abs(h.z - e.z) < 60) {
          nearestBossD = dist;
          nearestBoss = e;
        }

        if (e.stunTimer <= 0 && dist < e.aggroR && Math.abs(h.z - e.z) < 50 && state.started) {
          e.yaw = Math.atan2(dy, dx) - Math.PI * 0.5;
          const speed = e.isBoss ? 48 : (e.kind === 'bramble_imp' ? 56 : 42);
          if (dist > (e.isBoss ? 52 : 34)) {
            e.x += (dx / dist) * speed * simDt;
            e.y += (dy / dist) * speed * simDt;
          }

          e.atkTimer -= simDt;
          if (e.atkTimer <= 0) {
            if (e.isBoss) {
              e.atkTimer = 2.8;
              global.SkyvaleAudio.bossHorn();
              this.telegraphs.push({
                x: h.x,
                y: h.y,
                z: e.z,
                r: 58,
                elapsed: 0,
                duration: 1.05,
                dmg: 2,
                owner: e
              });
            } else if (e.kind === 'bramble_imp' || e.kind === 'clockwork_sentry') {
              e.atkTimer = 2.5;
              this.telegraphs.push({
                x: h.x,
                y: h.y,
                z: e.z,
                r: 36,
                elapsed: 0,
                duration: 0.9,
                dmg: 1,
                owner: e
              });
            } else if (dist < 44) {
              e.atkTimer = 1.9;
              this.telegraphs.push({
                x: e.x + (dx / (dist || 1)) * 18,
                y: e.y + (dy / (dist || 1)) * 18,
                z: e.z,
                r: 34,
                elapsed: 0,
                duration: 0.72,
                dmg: 1,
                owner: e
              });
            }
          }
        }
      }

      this.activeBoss = nearestBoss;

      // Update Telegraphs
      for (let i = this.telegraphs.length - 1; i >= 0; i--) {
        const tg = this.telegraphs[i];
        tg.elapsed += simDt;
        if (tg.elapsed >= tg.duration) {
          this.addShockwave(tg.x, tg.y, tg.z, 8, tg.r, '#FF685C', 0.28, 6);
          state.spawnBurst(tg.x, tg.y, tg.z + 8, '#FF8866', 12);
          if (Math.hypot(h.x - tg.x, h.y - tg.y) <= tg.r && Math.abs(h.z - tg.z) < 28) {
            this.damageHero(tg.dmg, tg.x, tg.y, state);
          }
          // Boss briefly exposes weak-point core after heavy slam!
          if (tg.owner && tg.owner.isBoss && !tg.owner.dead) {
            tg.owner.stunTimer = 1.4;
          }
          this.telegraphs.splice(i, 1);
        }
      }

      // Update Friendly Companion Projectiles
      for (let i = this.projectiles.length - 1; i >= 0; i--) {
        const p = this.projectiles[i];
        p.x += p.vx * simDt;
        p.y += p.vy * simDt;
        p.life -= simDt;
        state.particles.push({ x: p.x, y: p.y, z: p.z, vx: 0, vy: 0, vz: 6, size: 3.5, col: p.col, life: 0.22, maxLife: 0.22 });
        let hit = false;
        if (p.friendly) {
          for (const e of this.enemies) {
            if (!e.dead && Math.hypot(e.x - p.x, e.y - p.y) < 26) {
              this.applyElementAndDamage(e, p.dmg, p.elem, 0, 0, state);
              hit = true;
              break;
            }
          }
        }
        if (hit || p.life <= 0) this.projectiles.splice(i, 1);
      }

      // Update FX lifetimes
      for (let i = this.slashes.length - 1; i >= 0; i--) {
        this.slashes[i].t += dt;
        if (this.slashes[i].t >= this.slashes[i].dur) this.slashes.splice(i, 1);
      }
      for (let i = this.shockwaves.length - 1; i >= 0; i--) {
        this.shockwaves[i].t += dt;
        if (this.shockwaves[i].t >= this.shockwaves[i].dur) this.shockwaves.splice(i, 1);
      }
      for (let i = this.popups.length - 1; i >= 0; i--) {
        this.popups[i].t += dt;
        if (this.popups[i].t >= this.popups[i].dur) this.popups.splice(i, 1);
      }
      for (let i = this.ghosts.length - 1; i >= 0; i--) {
        this.ghosts[i].life -= dt;
        if (this.ghosts[i].life <= 0) this.ghosts.splice(i, 1);
      }
      for (let i = this.icePads.length - 1; i >= 0; i--) {
        this.icePads[i].life -= dt;
        if (this.icePads[i].life <= 0) this.icePads.splice(i, 1);
      }
    }
  }

  global.SkyvaleCombat = { CombatSystem, ELEMENTS, ELEM_META };
})(window);
