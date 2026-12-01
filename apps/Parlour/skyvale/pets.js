/* Skyvale 2.0 - 12 Stacked-Voxel Companion Pets & Cozy Sky Sanctuary Vivarium */
(function (global) {
  'use strict';

  const PET_CATALOG = [
    {
      id: 'cloud_fox', name: 'Cloud Fox', model: 'pet_cloud_fox',
      island: 'Sunmeadow Sanctuary', x: -30, y: 20, z: 0,
      perkShort: 'Gale Boost + Swirl',
      perkDesc: 'Boosts updraft lift by 25% and casts Gale Swirl orbs beside you in combat.',
      assistElem: 'wind', starter: true
    },
    {
      id: 'gale_corgi', name: 'Gale Corgi', model: 'pet_gale_corgi',
      island: 'Sunmeadow Sanctuary', x: -138, y: -14, z: 0,
      perkShort: '+15% Dash & Sprint',
      perkDesc: 'Puts wind at your heels: faster running speed and quicker dodge recharge.',
      assistElem: 'wind'
    },
    {
      id: 'petal_bunny', name: 'Petal Bunny', model: 'pet_petal_bunny',
      island: 'Whispering Cherry Shrine', x: -655, y: -435, z: 22,
      perkShort: 'Blossom Heal Pulse',
      perkDesc: 'Periodically shares cozy blossom petals that mend half a heart in battle.',
      assistElem: 'heal'
    },
    {
      id: 'lantern_owl', name: 'Lantern Owl', model: 'pet_lantern_owl',
      island: 'Whispering Cherry Shrine', x: -745, y: -515, z: 22,
      perkShort: 'Radiant Blade Crit',
      perkDesc: 'Swoops overhead to empower your Starblade finisher with golden light.',
      assistElem: 'ember'
    },
    {
      id: 'dewdrop_otter', name: 'Dewdrop Otter', model: 'pet_dewdrop_otter',
      island: 'Sapphire Falls', x: -610, y: 455, z: -12,
      perkShort: 'Hydro Splash Setup',
      perkDesc: 'Splashes Dew onto foes so your Ember or Frost skills trigger instant reactions!',
      assistElem: 'dew'
    },
    {
      id: 'moss_turtle', name: 'Moss Turtle', model: 'pet_moss_turtle',
      island: 'Sapphire Falls', x: -725, y: 505, z: -12,
      perkShort: 'Cozy Leaf Shield',
      perkDesc: 'Woven moss barrier absorbs an incoming hit every 18 seconds.',
      assistElem: 'shield'
    },
    {
      id: 'ember_finch', name: 'Ember Finch', model: 'pet_ember_finch',
      island: 'Windmill Ridge', x: 655, y: -175, z: 32,
      perkShort: 'Starfire Sparks',
      perkDesc: 'Fires cheerful Ember sparks that ignite foes and trigger Vaporize/Melt!',
      assistElem: 'ember'
    },
    {
      id: 'sunbeam_griffin', name: 'Sunbeam Griffin', model: 'pet_sunbeam_griffin',
      island: 'Windmill Ridge', x: 785, y: -65, z: 32,
      perkShort: 'Featherlight Glide',
      perkDesc: 'Cuts paraglider stamina drain in half for effortless cross-sky flights.',
      assistElem: 'wind'
    },
    {
      id: 'starlight_cat', name: 'Starlight Cat', model: 'pet_starlight_cat',
      island: 'Starlight Observatory', x: -32, y: -815, z: 54,
      perkShort: 'Astral Star Bolts',
      perkDesc: 'Zaps nearby foes with luminous star-bolts every few seconds.',
      assistElem: 'wind'
    },
    {
      id: 'crystal_fawn', name: 'Crystal Fawn', model: 'pet_crystal_fawn',
      island: 'Starlight Observatory', x: 118, y: -875, z: 54,
      perkShort: '-25% Skill Cooldown',
      perkDesc: 'Harmonizes elemental energy so your skills recharge 25% faster.',
      assistElem: 'frost'
    },
    {
      id: 'frost_moth', name: 'Frost Moth', model: 'pet_frost_moth',
      island: 'Cloudcrown Peak', x: 635, y: 520, z: 72,
      perkShort: 'Cryo Frost Dust',
      perkDesc: 'Scatters sparkling frost dust that chills and freezes nearby slimes.',
      assistElem: 'frost'
    },
    {
      id: 'nimbus_dragon', name: 'Nimbus Dragon', model: 'pet_nimbus_dragon',
      island: 'Cloudcrown Peak', x: 735, y: 590, z: 72,
      perkShort: 'Skyfire Dragon Breath',
      perkDesc: 'Breathes golden skyfire and amplifies all elemental reaction damage by 25%!',
      assistElem: 'ember'
    }
  ];

  class PetSystem {
    constructor(saved) {
      this.pets = PET_CATALOG.map((p) => {
        const sv = saved && saved.pets ? saved.pets[p.id] : null;
        return {
          ...p,
          customName: sv && sv.customName ? sv.customName : p.name,
          befriended: sv ? !!sv.befriended : !!p.starter,
          bond: sv ? (sv.bond || 20) : (p.starter ? 25 : 0),
          homeX: p.x,
          homeY: p.y,
          homeZ: p.z,
          wx: p.x,
          wy: p.y,
          wz: p.z,
          yaw: 0
        };
      });
      this.activeId = (saved && saved.activeId) ? saved.activeId : 'cloud_fox';
      this.selectedId = this.activeId;
      this.assistTimer = 3.2;
      this.shieldReady = true;
      this.shieldTimer = 0;

      // Vivarium interactive animation state
      this.vivYaw = 0.6;
      this.vivHop = 0;
      this.vivHearts = [];
      this.vivBall = null;
    }

    serialize() {
      const map = {};
      for (const p of this.pets) {
        map[p.id] = { customName: p.customName, befriended: p.befriended, bond: p.bond };
      }
      return { activeId: this.activeId, pets: map };
    }

    getActive() {
      return this.pets.find((p) => p.id === this.activeId) || this.pets[0];
    }

    getSelected() {
      return this.pets.find((p) => p.id === this.selectedId) || this.getActive();
    }

    countBefriended() {
      let c = 0;
      for (const p of this.pets) if (p.befriended) c++;
      return c;
    }

    findNearbyWild(hx, hy, hz) {
      let best = null, bestD = 68;
      for (const p of this.pets) {
        if (p.befriended) continue;
        const d = Math.hypot(p.wx - hx, p.wy - hy);
        if (d < bestD && Math.abs(p.wz - hz) < 42) {
          bestD = d;
          best = p;
        }
      }
      return best;
    }

    befriend(pet, state) {
      pet.befriended = true;
      pet.bond = Math.max(25, pet.bond);
      this.activeId = pet.id;
      this.selectedId = pet.id;
      global.SkyvaleAudio.puzzleSolve();
      state.spawnBurst(pet.wx, pet.wy, pet.wz + 12, '#FF8CC4', 18);
      state.combat.addPopup(pet.wx, pet.wy, pet.wz + 14, `${pet.customName} Joined!`, '#FFE875', true);
      state.toast(`Befriended ${pet.customName}! (${this.countBefriended()}/12)`);
      state.syncHud();
      state.save();
    }

    update(dt, state) {
      const hero = state.hero;
      const active = this.getActive();

      // Moss Turtle regenerating shield
      if (active.id === 'moss_turtle' && !this.shieldReady) {
        this.shieldTimer -= dt;
        if (this.shieldTimer <= 0) {
          this.shieldReady = true;
          state.combat.addPopup(hero.x, hero.y, hero.z + 16, 'LEAF SHIELD!', '#8BF2A0', false);
        }
      }

      // Active companion follows hero smoothly in 3D!
      const targetX = hero.x - Math.cos(hero.yaw) * 32 - Math.sin(hero.yaw) * 14;
      const targetY = hero.y - Math.sin(hero.yaw) * 32 + Math.cos(hero.yaw) * 14;
      const dx = targetX - active.wx;
      const dy = targetY - active.wy;
      const dist = Math.hypot(dx, dy);
      if (dist > 280) {
        active.wx = targetX;
        active.wy = targetY;
        active.wz = hero.z;
      } else if (dist > 4) {
        const sp = Math.min(260, dist * 4.5);
        active.wx += (dx / dist) * sp * dt;
        active.wy += (dy / dist) * sp * dt;
        active.yaw = Math.atan2(dy, dx) - Math.PI * 0.5;
      }
      const g = state.world.getGroundAt(active.wx, active.wy, active.wz, state.combat.icePads);
      const targetZ = hero.gliding ? hero.z + 4 : (g.supported ? g.z : hero.z);
      active.wz += (targetZ - active.wz) * Math.min(1, dt * 8);

      // Wild pets gently idle near their island spot
      for (const p of this.pets) {
        if (p.befriended) continue;
        p.wx = p.homeX + Math.cos(state.time * 0.9 + p.homeX) * 14;
        p.wy = p.homeY + Math.sin(state.time * 0.7 + p.homeY) * 14;
        p.yaw = state.time * 0.8 + p.homeX;
      }

      // Active Companion Combat Assist!
      this.assistTimer -= dt;
      if (this.assistTimer <= 0 && !state.paused && state.started) {
        this.assistTimer = 4.2;
        if (active.assistElem === 'heal' && hero.hp < hero.maxHp) {
          hero.hp = Math.min(hero.maxHp, hero.hp + 1);
          state.combat.addPopup(hero.x, hero.y, hero.z + 14, '+1/2 HEART', '#85F5A8', false);
          global.SkyvaleAudio.heal();
          state.syncHud();
        } else if (active.assistElem !== 'shield') {
          const foe = state.combat.findNearestEnemy(hero.x, hero.y, hero.z, 210);
          if (foe) {
            state.combat.companionStrike(active, foe);
          }
        }
      }
    }

    getRenderables(time) {
      const out = [];
      const active = this.getActive();
      for (const p of this.pets) {
        if (p.id === active.id) {
          const bob = Math.abs(Math.sin(time * 6)) * 3.5;
          out.push({
            kind: 'active_pet',
            model: p.model,
            x: p.wx,
            y: p.wy,
            z: p.wz + bob,
            zGround: p.wz,
            yaw: p.yaw,
            shadowR: 10
          });
        } else if (!p.befriended) {
          const bob = Math.abs(Math.sin(time * 4 + p.homeX)) * 3;
          out.push({
            kind: 'wild_pet',
            model: p.model,
            x: p.wx,
            y: p.wy,
            z: p.wz + bob,
            zGround: p.wz,
            yaw: p.yaw,
            shadowR: 10
          });
        }
      }
      return out;
    }

    // Vivarium interactions
    petBrush(state) {
      const p = this.getSelected();
      if (!p.befriended) return;
      p.bond = Math.min(100, p.bond + 8);
      this.vivHop = 1.0;
      for (let i = 0; i < 6; i++) {
        this.vivHearts.push({ x: 130 + (Math.random() - 0.5) * 60, y: 120, vy: -32 - Math.random() * 20, life: 1.1 });
      }
      global.SkyvaleAudio.petChirp();
      state.save();
    }

    feedBerry(state) {
      const p = this.getSelected();
      if (!p.befriended) return false;
      if (state.hero.berries <= 0) {
        state.toast('Gather more Moonberries from bushes & chests!');
        return false;
      }
      state.hero.berries--;
      p.bond = Math.min(100, p.bond + 18);
      this.vivHop = 1.3;
      for (let i = 0; i < 9; i++) {
        this.vivHearts.push({ x: 130 + (Math.random() - 0.5) * 70, y: 118, vy: -38 - Math.random() * 25, life: 1.25 });
      }
      global.SkyvaleAudio.heal();
      state.syncHud();
      state.save();
      return true;
    }

    skyFetch(state) {
      const p = this.getSelected();
      if (!p.befriended) return;
      p.bond = Math.min(100, p.bond + 10);
      this.vivBall = { x: 45, y: 145, vx: 135, vy: -140, bounces: 0 };
      this.vivHop = 1.15;
      global.SkyvaleAudio.petChirp();
      state.save();
    }

    renderVivarium(canvas, dt) {
      const p = this.getSelected();
      const ctx = canvas.getContext('2d');
      ctx.setTransform(1, 0, 0, 1, 0, 0);
      ctx.clearRect(0, 0, canvas.width, canvas.height);

      // Cozy floating meadow vignette inside Vivarium stage
      ctx.fillStyle = '#4B9ED8';
      ctx.fillRect(0, 0, canvas.width, 96);
      ctx.fillStyle = '#86D6F2';
      ctx.fillRect(0, 96, canvas.width, 36);
      ctx.fillStyle = '#5EB860';
      ctx.fillRect(0, 132, canvas.width, canvas.height - 132);
      ctx.fillStyle = '#48984C';
      ctx.fillRect(0, 190, canvas.width, canvas.height - 190);
      // Soft drifting clouds
      ctx.fillStyle = 'rgba(255, 255, 255, 0.72)';
      const clX = ((this.vivYaw * 16) % (canvas.width + 60)) - 30;
      ctx.fillRect(Math.round(clX), 26, 44, 10);
      ctx.fillRect(Math.round(clX + 8), 20, 26, 8);
      ctx.fillRect(Math.round((clX + 145) % (canvas.width + 40) - 20), 48, 36, 9);
      // Floating mini-island pedestal
      ctx.fillStyle = '#8B654B';
      ctx.beginPath();
      ctx.ellipse(130, 166, 78, 26, 0, 0, Math.PI * 2);
      ctx.fill();
      ctx.fillStyle = '#6AD06A';
      ctx.beginPath();
      ctx.ellipse(130, 152, 84, 27, 0, 0, Math.PI * 2);
      ctx.fill();

      this.vivYaw += dt * 0.95;
      if (this.vivHop > 0) this.vivHop = Math.max(0, this.vivHop - dt * 2.8);
      const hopY = Math.sin(this.vivHop * Math.PI) * 26;

      // Ground shadow
      ctx.fillStyle = 'rgba(18, 32, 48, 0.3)';
      ctx.beginPath();
      ctx.ellipse(130, 156, 28, 15, 0, 0, Math.PI * 2);
      ctx.fill();

      // Render true 3D rotating stacked-voxel companion!
      global.SkyvaleVoxels.drawStack(ctx, p.model, 130, 150 - hopY, this.vivYaw, 2.35, {
        dpr: 1,
        pitch: 0.64,
        alpha: p.befriended ? 1 : 0.42
      });

      // Sky-Fetch glowing ball animation
      if (this.vivBall) {
        const b = this.vivBall;
        b.x += b.vx * dt;
        b.y += b.vy * dt;
        b.vy += 380 * dt;
        if (b.y > 154) {
          b.y = 154;
          b.vy = -b.vy * 0.62;
          b.vx *= 0.72;
          b.bounces++;
          if (b.bounces > 3) this.vivBall = null;
        }
        if (this.vivBall) {
          ctx.fillStyle = '#FFE46E';
          ctx.beginPath();
          ctx.arc(b.x, b.y, 7, 0, Math.PI * 2);
          ctx.fill();
          ctx.strokeStyle = '#FFFFFF';
          ctx.lineWidth = 2;
          ctx.stroke();
        }
      }

      // Floating love hearts
      ctx.font = 'bold 16px sans-serif';
      ctx.textAlign = 'center';
      for (let i = this.vivHearts.length - 1; i >= 0; i--) {
        const h = this.vivHearts[i];
        h.y += h.vy * dt;
        h.life -= dt;
        if (h.life <= 0) {
          this.vivHearts.splice(i, 1);
          continue;
        }
        ctx.globalAlpha = Math.min(1, h.life);
        ctx.fillStyle = '#FF6BA8';
        ctx.fillText('\u2665', h.x, h.y);
      }
      ctx.globalAlpha = 1;
    }
  }

  global.SkyvalePets = { PetSystem, PET_CATALOG };
})(window);
