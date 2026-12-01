/* Skyvale 2.0: Isles of the Wind - Main Game Loop, Input & HUD Orchestrator */
(function (global) {
  'use strict';

  const SAVE_KEY = 'skyvale_v2_save';

  function loadSave() {
    try {
      const raw = localStorage.getItem(SAVE_KEY);
      return raw ? JSON.parse(raw) : null;
    } catch (_) {
      return null;
    }
  }

  function writeSave(data) {
    try {
      localStorage.setItem(SAVE_KEY, JSON.stringify(data));
    } catch (_) {}
  }

  function makeHeartSVG(fillState) {
    // fillState: 2 = full, 1 = half, 0 = empty
    const col = fillState === 2 ? '#FF5978' : (fillState === 1 ? 'url(#halfHeart)' : 'rgba(255,255,255,0.2)');
    if (fillState === 1) {
      return '<svg class="heart-svg" viewBox="0 0 20 20"><defs><linearGradient id="halfHeart" x1="0" x2="1" y1="0" y2="0"><stop offset="50%" stop-color="#FF5978"/><stop offset="50%" stop-color="rgba(255,255,255,0.22)"/></linearGradient></defs><path d="M10 17.5L8.7 16.3C4.1 12.1 1.5 9.7 1.5 6.6C1.5 4.2 3.4 2.4 5.8 2.4C7.2 2.4 8.6 3.1 10 4.3C11.4 3.1 12.8 2.4 14.2 2.4C16.6 2.4 18.5 4.2 18.5 6.6C18.5 9.7 15.9 12.1 11.3 16.3L10 17.5Z" fill="' + col + '" stroke="#2B1422" stroke-width="1.4"/></svg>';
    }
    return '<svg class="heart-svg" viewBox="0 0 20 20"><path d="M10 17.5L8.7 16.3C4.1 12.1 1.5 9.7 1.5 6.6C1.5 4.2 3.4 2.4 5.8 2.4C7.2 2.4 8.6 3.1 10 4.3C11.4 3.1 12.8 2.4 14.2 2.4C16.6 2.4 18.5 4.2 18.5 6.6C18.5 9.7 15.9 12.1 11.3 16.3L10 17.5Z" fill="' + col + '" stroke="#2B1422" stroke-width="1.4"/></svg>';
  }

  function boot() {
    // 1. Procedurally bake ALL stacked-voxel 3D sprite sheets (<60ms!)
    global.SkyvaleVoxels.init();

    const canvas = document.getElementById('game-canvas');
    const renderer = new global.SkyvaleRenderer.VoxelRenderer(canvas);
    const saved = loadSave();

    const world = global.SkyvaleWorld.createWorld();
    const pets = new global.SkyvalePets.PetSystem(saved && saved.pets);
    const puzzles = new global.SkyvalePuzzles.PuzzleSystem(saved && saved.puzzles);
    const combat = new global.SkyvaleCombat.CombatSystem(saved && saved.combat);

    const hero = {
      x: saved && saved.hero ? saved.hero.x : 0,
      y: saved && saved.hero ? saved.hero.y : 42,
      z: saved && saved.hero ? saved.hero.z : 0,
      groundZ: 0,
      vx: 0,
      vy: 0,
      vz: 0,
      yaw: 0,
      grounded: true,
      gliding: false,
      plunging: false,
      moving: false,
      hp: saved && saved.hero ? saved.hero.hp : 10,
      maxHp: 10,
      stamina: 100,
      maxStamina: 100,
      berries: saved && saved.hero ? saved.hero.berries : 5,
      shards: saved && saved.hero ? saved.hero.shards : 0,
      element: 'wind',
      comboStep: 0,
      comboReset: 0,
      attackCd: 0,
      skillCd: 0,
      skillMaxCd: 2.2,
      dodgeCd: 0,
      iFrames: 0,
      hurtFlash: 0,
      islandName: 'Sunmeadow Sanctuary'
    };

    const cam = {
      x: hero.x,
      y: hero.y,
      z: hero.z,
      yaw: 0.35,
      targetYaw: 0.35,
      cosY: Math.cos(0.35),
      sinY: Math.sin(0.35),
      zoom: 1.04,
      shakeMag: 0,
      shakeX: 0,
      shakeY: 0
    };

    const state = {
      started: false,
      paused: false,
      vivariumOpen: false,
      time: 0,
      lightIndex: 0,
      fps: 60,
      world,
      pets,
      puzzles,
      combat,
      hero,
      cam,
      particles: [],
      contextTarget: null,
      toastTimer: 0,

      shake(mag) {
        cam.shakeMag = Math.max(cam.shakeMag, mag);
      },

      spawnBurst(x, y, z, col, count) {
        for (let i = 0; i < count; i++) {
          const a = Math.random() * Math.PI * 2;
          const sp = 28 + Math.random() * 88;
          this.particles.push({
            x, y, z,
            vx: Math.cos(a) * sp,
            vy: Math.sin(a) * sp,
            vz: 24 + Math.random() * 68,
            size: 3 + Math.random() * 3.5,
            col,
            life: 0.38 + Math.random() * 0.35,
            maxLife: 0.72
          });
        }
      },

      toast(msg) {
        const el = document.getElementById('toast-banner');
        el.textContent = msg;
        el.classList.remove('hidden');
        this.toastTimer = 3.2;
      },

      save() {
        writeSave({
          hero: {
            x: Math.round(hero.x),
            y: Math.round(hero.y),
            z: Math.round(hero.z),
            hp: hero.hp,
            berries: hero.berries,
            shards: hero.shards
          },
          pets: pets.serialize(),
          puzzles: puzzles.serialize(),
          combat: combat.serialize()
        });
      },

      syncHud() {
        // Hearts
        const heartsEl = document.getElementById('hearts-row');
        let html = '';
        for (let i = 0; i < 5; i++) {
          const rem = hero.hp - i * 2;
          html += makeHeartSVG(rem >= 2 ? 2 : (rem === 1 ? 1 : 0));
        }
        heartsEl.innerHTML = html;
        document.getElementById('btn-heal-hearts').classList.toggle('low-hp', hero.hp <= 3);

        document.getElementById('hud-berries').textContent = String(hero.berries);
        document.getElementById('hud-shards').textContent = String(hero.shards);
        document.getElementById('hud-puzzles').textContent = `${puzzles.solved.size}/8`;
        document.getElementById('hud-pet-count').textContent = `${pets.countBefriended()}/12`;
        document.getElementById('island-banner').textContent = hero.islandName;

        // Element button styling
        const meta = global.SkyvaleCombat.ELEM_META[hero.element];
        const skillBtn = document.getElementById('btn-skill');
        const cycleBtn = document.getElementById('btn-elem-cycle');
        skillBtn.classList.remove('elem-wind', 'elem-ember', 'elem-frost');
        cycleBtn.classList.remove('elem-wind', 'elem-ember', 'elem-frost');
        skillBtn.classList.add('elem-' + hero.element);
        cycleBtn.classList.add('elem-' + hero.element);
        document.getElementById('skill-label').textContent = meta.label;
        document.getElementById('kb-elem').textContent = meta.name;
        const glyphs = {
          wind: '<svg class="act-svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round"><path d="M3 8h11a3 3 0 1 0-3-3"/><path d="M2 13h16a3 3 0 1 1-3 3"/><path d="M5 18h7a2.5 2.5 0 1 1-2.5 2.5"/></svg>',
          ember: '<svg class="act-svg" viewBox="0 0 24 24" fill="currentColor"><path d="M12.8 2.5c.3 3.4-1.8 5.2-1.8 7.5 0 1.3.9 2.2 2 2.2 1.3 0 2.3-1.2 2.5-2.8 2.4 1.8 3.7 4.4 3.7 7.1 0 3.6-2.9 6-7.2 6s-7.2-2.6-7.2-6.3c0-4.2 3.1-7.4 8-13.7z"/></svg>',
          frost: '<svg class="act-svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><path d="M12 2v20M2 12h20M5 5l14 14M19 5L5 19"/></svg>'
        };
        document.getElementById('skill-icon').innerHTML = glyphs[hero.element];

        // Glide & Attack dynamic labels
        const glideBtn = document.getElementById('btn-glide');
        glideBtn.classList.toggle('gliding', hero.gliding);
        document.getElementById('glide-label').textContent = hero.gliding ? 'STOW' : (hero.grounded ? 'JUMP' : 'GLIDE');
        document.getElementById('attack-label').textContent = (!hero.grounded && hero.z > hero.groundZ + 14) ? 'PLUNGE' : 'SLASH';

        // Companion mini chip
        const act = pets.getActive();
        document.getElementById('companion-chip-name').textContent = act.customName;
        document.getElementById('companion-chip-perk').textContent = act.perkShort;
        global.SkyvaleVoxels.renderPreview(document.getElementById('companion-mini-canvas'), act.model, 0.55, 0.72, 2);

        // Boss bar
        const bossBar = document.getElementById('boss-bar');
        if (combat.activeBoss && !combat.activeBoss.dead) {
          bossBar.classList.remove('hidden');
          document.getElementById('boss-name').textContent = combat.activeBoss.name;
          document.getElementById('boss-state').textContent = combat.activeBoss.stunTimer > 0 ? 'STUNNED!' : 'GUARDIAN';
          document.getElementById('boss-fill').style.width = `${Math.max(0, (combat.activeBoss.hp / combat.activeBoss.maxHp) * 100)}%`;
        } else {
          bossBar.classList.add('hidden');
        }
      },

      openVivarium() {
        this.vivariumOpen = true;
        this.paused = true;
        document.getElementById('vivarium-modal').classList.remove('hidden');
        refreshVivariumUI();
      },

      closeVivarium() {
        this.vivariumOpen = false;
        this.paused = false;
        document.getElementById('vivarium-modal').classList.add('hidden');
        this.syncHud();
      }
    };

    // Vivarium UI Builder
    function refreshVivariumUI() {
      const sel = pets.getSelected();
      document.getElementById('viv-count').textContent = String(pets.countBefriended());
      document.getElementById('viv-berries').textContent = String(hero.berries);
      document.getElementById('viv-name-input').value = sel.customName;
      document.getElementById('viv-name-input').disabled = !sel.befriended;
      document.getElementById('viv-species').textContent = `${sel.name} - ${sel.island}`;
      document.getElementById('viv-perk').textContent = sel.befriended
        ? sel.perkDesc
        : `Undiscovered! Explore ${sel.island} and tap Interact nearby to befriend.`;
      document.getElementById('viv-mood-pill').textContent = sel.befriended
        ? `Bond Lv. ${Math.max(1, Math.floor(sel.bond / 25) + 1)}`
        : 'Wild';
      document.getElementById('viv-bond-fill').style.width = `${sel.bond}%`;
      document.getElementById('viv-bond-text').textContent = sel.befriended ? `Bond ${sel.bond} / 100` : 'Not Befriended';

      const activeBtn = document.getElementById('btn-viv-active');
      activeBtn.disabled = !sel.befriended;
      activeBtn.textContent = sel.id === pets.activeId ? 'Active Partner' : 'Bring With Me';
      document.getElementById('btn-viv-pet').disabled = !sel.befriended;
      document.getElementById('btn-viv-feed').disabled = !sel.befriended;
      document.getElementById('btn-viv-fetch').disabled = !sel.befriended;

      const rosterEl = document.getElementById('viv-roster');
      rosterEl.innerHTML = '';
      for (const p of pets.pets) {
        const tile = document.createElement('button');
        tile.type = 'button';
        tile.className = 'pet-tile' +
          (p.id === pets.selectedId ? ' selected' : '') +
          (p.id === pets.activeId ? ' active-partner' : '') +
          (!p.befriended ? ' locked' : '');
        const cv = document.createElement('canvas');
        cv.width = 48;
        cv.height = 48;
        global.SkyvaleVoxels.renderPreview(cv, p.model, 0.55, 0.92, 4);
        tile.appendChild(cv);

        const nm = document.createElement('div');
        nm.className = 'pet-tile-name';
        nm.textContent = p.befriended ? p.customName : '???';
        tile.appendChild(nm);

        const loc = document.createElement('div');
        loc.className = 'pet-tile-loc';
        loc.textContent = p.island.split(' ')[0];
        tile.appendChild(loc);

        tile.addEventListener('click', () => {
          pets.selectedId = p.id;
          global.SkyvaleAudio.petChirp();
          refreshVivariumUI();
        });
        rosterEl.appendChild(tile);
      }
    }

    // Input State
    const keys = {};
    const joy = { active: false, id: null, cx: 0, cy: 0, dx: 0, dy: 0 };
    let holdRotDir = 0;

    function cycleElement() {
      const elems = global.SkyvaleCombat.ELEMENTS;
      const idx = (elems.indexOf(hero.element) + 1) % elems.length;
      hero.element = elems[idx];
      global.SkyvaleAudio.chime(idx + 1);
      state.combat.addPopup(hero.x, hero.y, hero.z + 22, global.SkyvaleCombat.ELEM_META[hero.element].name.toUpperCase() + '!', global.SkyvaleCombat.ELEM_META[hero.element].col, false);
      state.syncHud();
    }

    function eatMoonberry() {
      if (hero.berries <= 0) {
        state.toast('No Moonberries left! Defeat slimes or open chests.');
        return;
      }
      if (hero.hp >= hero.maxHp) {
        state.toast('Hearts are already full!');
        return;
      }
      hero.berries--;
      hero.hp = Math.min(hero.maxHp, hero.hp + 4); // +2 full hearts!
      global.SkyvaleAudio.heal();
      state.spawnBurst(hero.x, hero.y, hero.z + 14, '#88F5A8', 16);
      state.combat.addPopup(hero.x, hero.y, hero.z + 22, '+2 HEARTS', '#8AF7AE', true);
      state.syncHud();
      state.save();
    }

    function jumpOrGlide() {
      if (hero.grounded) {
        hero.grounded = false;
        hero.vz = 152;
        global.SkyvaleAudio.jump();
        state.spawnBurst(hero.x, hero.y, hero.z + 2, '#E6F5FF', 7);
      } else if (!hero.gliding && hero.stamina > 8) {
        hero.gliding = true;
        hero.plunging = false;
        hero.vz = Math.max(hero.vz, -10);
        global.SkyvaleAudio.glideOpen();
      } else if (hero.gliding) {
        hero.gliding = false;
      }
      state.syncHud();
    }

    function triggerInteract() {
      if (state.contextTarget) {
        puzzles.interact(state.contextTarget, state);
      } else if (hero.hp < hero.maxHp && hero.berries > 0) {
        eatMoonberry();
      } else {
        // Gentle whistle to pet!
        global.SkyvaleAudio.petChirp();
        state.combat.addPopup(hero.x, hero.y, hero.z + 20, '\u266A', '#FFE87A', false);
      }
    }

    // Bind UI Controls
    if (saved) {
      document.getElementById('btn-play').textContent = 'Continue Sky Journey';
      document.getElementById('btn-new-game').classList.remove('hidden');
    }

    document.getElementById('btn-play').addEventListener('click', () => {
      global.SkyvaleAudio.unlock();
      state.started = true;
      document.getElementById('title-screen').classList.add('hidden');
      document.getElementById('hud').classList.remove('hidden');
      global.SkyvaleAudio.puzzleSolve();
      state.syncHud();
      state.toast('Welcome to Sunmeadow Sanctuary! Spin 3D with Q/R or top arrows.');
    });

    document.getElementById('btn-new-game').addEventListener('click', () => {
      try { localStorage.removeItem(SAVE_KEY); } catch (_) {}
      location.reload();
    });

    // 3D Camera Rotation buttons (tap = 45 deg crisp spin, hold = smooth orbit!)
    function bindRotBtn(id, dir) {
      const btn = document.getElementById(id);
      btn.addEventListener('pointerdown', (e) => {
        e.preventDefault();
        global.SkyvaleAudio.unlock();
        cam.targetYaw += dir * (Math.PI / 4);
        holdRotDir = dir;
      });
      const stop = () => { if (holdRotDir === dir) holdRotDir = 0; };
      btn.addEventListener('pointerup', stop);
      btn.addEventListener('pointercancel', stop);
      btn.addEventListener('pointerleave', stop);
    }
    bindRotBtn('btn-rot-left', -1);
    bindRotBtn('btn-rot-right', 1);

    document.getElementById('btn-sanctuary').addEventListener('click', () => {
      global.SkyvaleAudio.unlock();
      state.openVivarium();
    });
    document.getElementById('companion-chip').addEventListener('click', () => {
      global.SkyvaleAudio.unlock();
      state.openVivarium();
    });
    document.getElementById('btn-close-vivarium').addEventListener('click', () => state.closeVivarium());

    document.getElementById('btn-time').addEventListener('click', () => {
      global.SkyvaleAudio.unlock();
      state.lightIndex = (state.lightIndex + 1) % global.SkyvaleRenderer.LIGHTING_MODES.length;
      const mode = global.SkyvaleRenderer.LIGHTING_MODES[state.lightIndex].name;
      state.toast(`Sky Lighting: ${mode}`);
    });

    document.getElementById('btn-audio').addEventListener('click', () => {
      global.SkyvaleAudio.unlock();
      const muted = global.SkyvaleAudio.toggleMute();
      document.getElementById('btn-audio').style.opacity = muted ? '0.48' : '1';
      state.toast(muted ? 'Audio Muted' : 'Skyvale Audio On');
    });

    document.getElementById('btn-heal-hearts').addEventListener('click', eatMoonberry);
    document.getElementById('btn-berry-chip').addEventListener('click', eatMoonberry);

    // Touch Action Arc Buttons
    function bindAction(id, fn) {
      const btn = document.getElementById(id);
      btn.addEventListener('pointerdown', (e) => {
        e.preventDefault();
        global.SkyvaleAudio.unlock();
        btn.classList.add('pressed');
        fn();
      });
      const rel = () => btn.classList.remove('pressed');
      btn.addEventListener('pointerup', rel);
      btn.addEventListener('pointercancel', rel);
      btn.addEventListener('pointerleave', rel);
    }

    bindAction('btn-attack', () => combat.starbladeAttack(state));
    bindAction('btn-skill', () => combat.castElementalSkill(state));
    bindAction('btn-elem-cycle', cycleElement);
    bindAction('btn-dodge', () => combat.dodgeDash(state));
    bindAction('btn-glide', jumpOrGlide);
    bindAction('btn-interact', triggerInteract);

    // Vivarium Buttons
    document.getElementById('btn-viv-pet').addEventListener('click', () => {
      pets.petBrush(state);
      refreshVivariumUI();
    });
    document.getElementById('btn-viv-feed').addEventListener('click', () => {
      pets.feedBerry(state);
      refreshVivariumUI();
    });
    document.getElementById('btn-viv-fetch').addEventListener('click', () => {
      pets.skyFetch(state);
      refreshVivariumUI();
    });
    document.getElementById('btn-viv-active').addEventListener('click', () => {
      const sel = pets.getSelected();
      if (sel.befriended) {
        pets.activeId = sel.id;
        global.SkyvaleAudio.petChirp();
        state.save();
        state.syncHud();
        refreshVivariumUI();
      }
    });
    document.getElementById('btn-viv-rename').addEventListener('click', () => {
      const sel = pets.getSelected();
      const val = document.getElementById('viv-name-input').value.trim();
      if (sel.befriended && val) {
        sel.customName = val.slice(0, 18);
        global.SkyvaleAudio.petChirp();
        state.save();
        state.syncHud();
        refreshVivariumUI();
      }
    });

    // Floating Virtual Joystick (left thumb)
    const joyZone = document.getElementById('joy-zone');
    const joyKnob = document.getElementById('joy-knob');
    const MAX_R = 42;

    function updateJoy(px, py) {
      const rx = px - joy.cx;
      const ry = py - joy.cy;
      const d = Math.hypot(rx, ry);
      const clamped = Math.min(d, MAX_R);
      const ang = Math.atan2(ry, rx);
      const kx = Math.cos(ang) * clamped;
      const ky = Math.sin(ang) * clamped;
      joyKnob.style.transform = `translate(${kx.toFixed(1)}px, ${ky.toFixed(1)}px)`;
      if (d > 8) {
        joy.dx = kx / MAX_R;
        joy.dy = ky / MAX_R;
      } else {
        joy.dx = 0;
        joy.dy = 0;
      }
    }

    joyZone.addEventListener('pointerdown', (e) => {
      e.preventDefault();
      global.SkyvaleAudio.unlock();
      const rect = joyZone.getBoundingClientRect();
      joy.active = true;
      joy.id = e.pointerId;
      joy.cx = rect.left + rect.width * 0.5;
      joy.cy = rect.top + rect.height * 0.5;
      try { joyZone.setPointerCapture(e.pointerId); } catch (_) {}
      updateJoy(e.clientX, e.clientY);
    });

    joyZone.addEventListener('pointermove', (e) => {
      if (!joy.active || e.pointerId !== joy.id) return;
      e.preventDefault();
      updateJoy(e.clientX, e.clientY);
    });

    function releaseJoy(e) {
      if (!joy.active || (e && e.pointerId !== joy.id)) return;
      joy.active = false;
      joy.dx = 0;
      joy.dy = 0;
      joyKnob.style.transform = 'translate(0px, 0px)';
    }
    joyZone.addEventListener('pointerup', releaseJoy);
    joyZone.addEventListener('pointercancel', releaseJoy);

    // iOS Safari strict touch guards on canvas
    canvas.addEventListener('touchstart', (e) => {
      global.SkyvaleAudio.unlock();
      e.preventDefault();
    }, { passive: false });
    canvas.addEventListener('touchmove', (e) => e.preventDefault(), { passive: false });

    // Mouse left-click on canvas = Starblade Attack on desktop!
    canvas.addEventListener('mousedown', (e) => {
      if (e.button === 0 && state.started && !state.paused) {
        global.SkyvaleAudio.unlock();
        combat.starbladeAttack(state);
      }
    });

    // Keyboard Controls
    window.addEventListener('keydown', (e) => {
      if (document.activeElement && document.activeElement.tagName === 'INPUT') return;
      const code = e.code;
      keys[code] = true;
      global.SkyvaleAudio.unlock();

      if (!state.started) {
        if (code === 'Enter' || code === 'Space') document.getElementById('btn-play').click();
        return;
      }
      if (code === 'Escape' && state.vivariumOpen) {
        state.closeVivarium();
        return;
      }
      if (code === 'KeyP') {
        if (state.vivariumOpen) state.closeVivarium();
        else state.openVivarium();
        return;
      }
      if (state.paused) return;

      if (code === 'KeyJ') combat.starbladeAttack(state);
      else if (code === 'KeyK') combat.castElementalSkill(state);
      else if (code === 'KeyL' || code === 'ShiftLeft' || code === 'ShiftRight') combat.dodgeDash(state);
      else if (code === 'Space') { e.preventDefault(); jumpOrGlide(); }
      else if (code === 'KeyE') triggerInteract();
      else if (code === 'Tab') { e.preventDefault(); cycleElement(); }
      else if (code === 'Digit1') { hero.element = 'wind'; state.syncHud(); }
      else if (code === 'Digit2') { hero.element = 'ember'; state.syncHud(); }
      else if (code === 'Digit3') { hero.element = 'frost'; state.syncHud(); }
      else if (code === 'KeyQ') cam.targetYaw -= Math.PI / 4;
      else if (code === 'KeyR') cam.targetYaw += Math.PI / 4;
      else if (code === 'KeyT') document.getElementById('btn-time').click();
      else if (code === 'KeyM') document.getElementById('btn-audio').click();
      else if (code === 'KeyH') eatMoonberry();
    });

    window.addEventListener('keyup', (e) => {
      keys[e.code] = false;
    });

    window.addEventListener('resize', () => renderer.resize());
    document.addEventListener('visibilitychange', () => {
      global.SkyvaleAudio.setPaused(document.hidden);
    });

    // Main Physics & Simulation Step
    function updateHero(dt) {
      if (hero.attackCd > 0) hero.attackCd = Math.max(0, hero.attackCd - dt);
      if (hero.skillCd > 0) hero.skillCd = Math.max(0, hero.skillCd - dt);
      if (hero.dodgeCd > 0) hero.dodgeCd = Math.max(0, hero.dodgeCd - dt);
      if (hero.iFrames > 0) hero.iFrames = Math.max(0, hero.iFrames - dt);
      if (hero.hurtFlash > 0) hero.hurtFlash = Math.max(0, hero.hurtFlash - dt);
      if (hero.comboReset > 0) {
        hero.comboReset -= dt;
        if (hero.comboReset <= 0) hero.comboStep = 0;
      }

      // Skill cooldown curtain visual
      const cdEl = document.getElementById('skill-cd');
      cdEl.style.transform = `scaleY(${hero.skillCd > 0 ? (hero.skillCd / hero.skillMaxCd).toFixed(3) : 0})`;

      // Read directional input (keyboard + floating virtual joystick) in camera-relative space!
      let ix = joy.dx, iy = joy.dy;
      if (keys.KeyA || keys.ArrowLeft) ix -= 1;
      if (keys.KeyD || keys.ArrowRight) ix += 1;
      if (keys.KeyW || keys.ArrowUp) iy -= 1;
      if (keys.KeyS || keys.ArrowDown) iy += 1;
      const mag = Math.hypot(ix, iy);
      hero.moving = mag > 0.08;

      if (hero.moving) {
        const nx = ix / Math.max(1, mag);
        const ny = iy / Math.max(1, mag);
        // Rotate screen input by cam.yaw into world space!
        const wx = nx * cam.cosY + ny * cam.sinY;
        const wy = -nx * cam.sinY + ny * cam.cosY;
        const activePet = pets.getActive();
        const speedMul = activePet && activePet.id === 'gale_corgi' ? 1.15 : 1.0;
        const speed = (hero.gliding ? 168 : 148) * speedMul;
        hero.vx += (wx * speed - hero.vx) * Math.min(1, dt * 11);
        hero.vy += (wy * speed - hero.vy) * Math.min(1, dt * 11);
        hero.yaw = Math.atan2(wy, wx) - Math.PI * 0.5;
      } else {
        hero.vx *= Math.pow(0.004, dt);
        hero.vy *= Math.pow(0.004, dt);
      }

      hero.x += hero.vx * dt;
      hero.y += hero.vy * dt;

      // Soft prop collisions
      for (let i = 0; i < world.props.length; i++) {
        const pr = world.props[i];
        if (!pr.collR || Math.abs(hero.z - pr.z) > 22) continue;
        const dx = hero.x - pr.x, dy = hero.y - pr.y;
        const d = Math.hypot(dx, dy);
        const minD = pr.collR + 10;
        if (d < minD && d > 0.01) {
          hero.x = pr.x + (dx / d) * minD;
          hero.y = pr.y + (dy / d) * minD;
        }
      }

      // Check Updraft Geysers!
      const updraft = world.getUpdraftAt(hero.x, hero.y, hero.z);
      if (updraft) {
        const boost = pets.getActive().id === 'cloud_fox' ? 1.25 : 1.0;
        if (hero.gliding || !hero.grounded) {
          hero.gliding = true;
          hero.plunging = false;
          hero.vz = Math.min(145 * boost, hero.vz + updraft.power * boost * dt * 2.2);
          hero.stamina = Math.min(hero.maxStamina, hero.stamina + 35 * dt);
        } else if (hero.moving && Math.hypot(hero.x - updraft.x, hero.y - updraft.y) < 18) {
          // Stepping right onto center of updraft launches gently!
          hero.grounded = false;
          hero.gliding = true;
          hero.vz = 138 * boost;
          global.SkyvaleAudio.updraft();
          state.syncHud();
        }
      }

      // Vertical physics (Gravity vs Paragliding vs Plunge)
      const ground = world.getGroundAt(hero.x, hero.y, hero.z, combat.icePads);
      hero.groundZ = ground.supported ? ground.z : -180;

      if (hero.gliding) {
        const drain = pets.getActive().id === 'sunbeam_griffin' ? 6 : 12;
        hero.stamina = Math.max(0, hero.stamina - drain * dt);
        if (hero.stamina <= 0) hero.gliding = false;
        hero.vz = Math.max(-28, hero.vz - 95 * dt);
      } else if (!hero.grounded) {
        hero.vz -= 430 * dt;
      }

      hero.z += hero.vz * dt;

      if (ground.supported && hero.z <= ground.z && hero.vz <= 0) {
        const wasPlunging = hero.plunging;
        hero.z = ground.z;
        hero.vz = 0;
        hero.grounded = true;
        hero.gliding = false;
        if (wasPlunging) combat.onPlungeLand(state);
        hero.stamina = Math.min(hero.maxStamina, hero.stamina + 48 * dt);
        if (ground.island && ground.island.name !== hero.islandName) {
          hero.islandName = ground.island.name;
          state.syncHud();
        }
      } else if (!ground.supported || hero.z > ground.z + 2) {
        hero.grounded = false;
      }

      // Cozy sky-wind rescue if player falls far below the islands
      if (hero.z < -135) {
        const sp = world.getNearestSpawn(hero.x, hero.y);
        hero.x = sp.x;
        hero.y = sp.y;
        hero.z = sp.z + 36;
        hero.vz = 20;
        hero.gliding = true;
        hero.stamina = hero.maxStamina;
        global.SkyvaleAudio.updraft();
        state.toast(`Warm updraft carried you back to ${sp.name}!`);
      }

      // Context Interact Target
      const prevKind = state.contextTarget ? state.contextTarget.kind : null;
      state.contextTarget = puzzles.findInteractable(hero.x, hero.y, hero.z, pets);
      const pill = document.getElementById('context-pill');
      const actBtn = document.getElementById('btn-interact');
      if (state.contextTarget) {
        pill.textContent = `[E] ${state.contextTarget.label}`;
        pill.classList.remove('hidden');
        actBtn.classList.add('ready');
      } else if (prevKind) {
        pill.classList.add('hidden');
        actBtn.classList.remove('ready');
      }
    }

    // Main 60fps Loop
    let lastTs = performance.now();
    let fpsFrames = 0;
    let fpsClock = 0;

    function frame(ts) {
      const rawDt = (ts - lastTs) / 1000;
      lastTs = ts;
      const dt = Math.min(0.05, Math.max(0.001, rawDt));

      fpsFrames++;
      fpsClock += rawDt;
      if (fpsClock >= 0.5) {
        state.fps = Math.round(fpsFrames / fpsClock);
        fpsFrames = 0;
        fpsClock = 0;
      }

      if (!document.hidden) {
        state.time += dt;

        if (!state.started) {
          // Title screen: majestic live rotating 3D stacked-voxel archipelago orbit!
          cam.targetYaw += dt * 0.24;
          cam.yaw = cam.targetYaw;
          cam.x = 18;
          cam.y = 12;
          cam.z = 8;
          cam.zoom = renderer.viewW < 520 ? 0.96 : 1.1;
          pets.update(dt, state);
        } else if (!state.paused) {
          if (holdRotDir !== 0) cam.targetYaw += holdRotDir * dt * 1.4;
          cam.yaw += (cam.targetYaw - cam.yaw) * Math.min(1, dt * 8);

          updateHero(dt);
          combat.update(dt, state);
          puzzles.update(dt, state);
          pets.update(dt, state);
          global.SkyvaleAudio.tickMusic(dt);

          // Dynamic smooth camera follow & zoom (zooms out cleanly while gliding or fighting boss!)
          cam.x += (hero.x - cam.x) * Math.min(1, dt * 7);
          cam.y += (hero.y - cam.y) * Math.min(1, dt * 7);
          cam.z += (hero.z - cam.z) * Math.min(1, dt * 6);
          const baseZ = renderer.viewW < 520 ? 0.94 : (renderer.viewH < 460 ? 0.88 : 1.12);
          const targetZoom = hero.gliding ? baseZ * 0.82 : (combat.activeBoss ? baseZ * 0.88 : baseZ);
          cam.zoom += (targetZoom - cam.zoom) * Math.min(1, dt * 4);

          if (state.toastTimer > 0) {
            state.toastTimer -= dt;
            if (state.toastTimer <= 0) document.getElementById('toast-banner').classList.add('hidden');
          }

          // Update boss bar live if fighting
          if (combat.activeBoss) state.syncHud();
        }

        // Camera shake decay
        if (cam.shakeMag > 0.1) {
          cam.shakeX = (Math.random() - 0.5) * cam.shakeMag * 2;
          cam.shakeY = (Math.random() - 0.5) * cam.shakeMag * 2;
          cam.shakeMag *= Math.pow(0.001, dt);
        } else {
          cam.shakeX = 0;
          cam.shakeY = 0;
        }
        cam.cosY = Math.cos(cam.yaw);
        cam.sinY = Math.sin(cam.yaw);

        // Update particles
        for (let i = state.particles.length - 1; i >= 0; i--) {
          const p = state.particles[i];
          p.x += p.vx * dt;
          p.y += p.vy * dt;
          p.z += p.vz * dt;
          p.vz -= 120 * dt;
          p.life -= dt;
          if (p.life <= 0) state.particles.splice(i, 1);
        }

        // Ambient drifting petals/fireflies around camera
        if (state.particles.length < 48 && Math.random() < 0.25) {
          state.particles.push({
            x: cam.x + (Math.random() - 0.5) * 420,
            y: cam.y + (Math.random() - 0.5) * 340,
            z: cam.z + 55 + Math.random() * 55,
            vx: 12 + Math.random() * 14,
            vy: 6 + Math.random() * 8,
            vz: -14,
            size: 3.2,
            col: state.lightIndex >= 2 ? '#FFE978' : '#FFC4DF',
            life: 2.2,
            maxLife: 2.2
          });
        }

        renderer.render(state);

        if (state.vivariumOpen) {
          pets.renderVivarium(document.getElementById('vivarium-canvas'), dt);
        }
      }

      requestAnimationFrame(frame);
    }

    // Expose clean telemetry handle for automated QA & debugging
    global.__SKYVALE__ = {
      state,
      readyPromise: renderer.readyPromise,
      get assetSummary() { return renderer.assetSummary; },
      get bakeMs() { return global.SkyvaleVoxels.bakeMs; },
      get fps() { return state.fps; },
      get camYaw() { return cam.yaw; },
      get hero() { return hero; }
    };

    if (renderer.onAssetsReady) {
      renderer.onAssetsReady(() => {
        state.syncHud();
        if (state.vivariumOpen) refreshVivariumUI();
      });
    }

    state.syncHud();
    requestAnimationFrame(frame);

    // Register Cloudflare-Safe Offline Service Worker
    if ('serviceWorker' in navigator) {
      window.addEventListener('load', () => {
        navigator.serviceWorker.register('./sw.js', { scope: './' }).catch(() => {});
      });
    }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', boot);
  } else {
    boot();
  }
})(window);
