/* Skyvale 2.0 - Cozy Procedural WebAudio Chiptune & Harp Synth (Zero External Files) */
(function (global) {
  'use strict';

  const PENTA = [261.63, 293.66, 329.63, 392.00, 440.00, 523.25, 587.33, 659.25, 783.99, 880.00];

  class AudioEngine {
    constructor() {
      this.ctx = null;
      this.muted = false;
      this.paused = false;
      this.bgmTimer = 0;
      this.bgmStep = 0;
    }

    unlock() {
      if (this.muted) return;
      try {
        if (!this.ctx) {
          const AC = window.AudioContext || window.webkitAudioContext;
          if (!AC) return;
          this.ctx = new AC();
        }
        if (this.ctx.state === 'suspended') {
          this.ctx.resume().catch(() => {});
        }
      } catch (_) {}
    }

    setPaused(isHidden) {
      this.paused = !!isHidden;
      if (!this.ctx) return;
      try {
        if (isHidden) this.ctx.suspend().catch(() => {});
        else if (!this.muted) this.ctx.resume().catch(() => {});
      } catch (_) {}
    }

    toggleMute() {
      this.muted = !this.muted;
      if (this.ctx) {
        try {
          if (this.muted) this.ctx.suspend().catch(() => {});
          else this.ctx.resume().catch(() => {});
        } catch (_) {}
      }
      return this.muted;
    }

    tone(freq, dur, type, vol, slideTo, delay) {
      if (this.muted || this.paused || !this.ctx || this.ctx.state !== 'running') return;
      const now = this.ctx.currentTime + (delay || 0);
      const osc = this.ctx.createOscillator();
      const gain = this.ctx.createGain();
      osc.type = type || 'triangle';
      osc.frequency.setValueAtTime(freq, now);
      if (slideTo) osc.frequency.exponentialRampToValueAtTime(Math.max(20, slideTo), now + dur);
      gain.gain.setValueAtTime(0.0001, now);
      gain.gain.linearRampToValueAtTime(vol || 0.08, now + 0.012);
      gain.gain.exponentialRampToValueAtTime(0.0001, now + dur);
      osc.connect(gain);
      gain.connect(this.ctx.destination);
      osc.start(now);
      osc.stop(now + dur + 0.02);
    }

    noise(dur, filterFreq, vol, delay) {
      if (this.muted || this.paused || !this.ctx || this.ctx.state !== 'running') return;
      const now = this.ctx.currentTime + (delay || 0);
      const len = Math.max(1, Math.floor(this.ctx.sampleRate * dur));
      const buf = this.ctx.createBuffer(1, len, this.ctx.sampleRate);
      const data = buf.getChannelData(0);
      for (let i = 0; i < len; i++) data[i] = Math.random() * 2 - 1;
      const src = this.ctx.createBufferSource();
      src.buffer = buf;
      const filt = this.ctx.createBiquadFilter();
      filt.type = 'bandpass';
      filt.frequency.setValueAtTime(filterFreq || 1100, now);
      filt.Q.setValueAtTime(1.4, now);
      const gain = this.ctx.createGain();
      gain.gain.setValueAtTime(vol || 0.06, now);
      gain.gain.exponentialRampToValueAtTime(0.0001, now + dur);
      src.connect(filt);
      filt.connect(gain);
      gain.connect(this.ctx.destination);
      src.start(now);
      src.stop(now + dur + 0.02);
    }

    tickMusic(dt) {
      if (this.muted || this.paused || !this.ctx || this.ctx.state !== 'running') return;
      this.bgmTimer -= dt;
      if (this.bgmTimer <= 0) {
        const pattern = [0, 2, 4, 5, 7, 5, 4, 2, 3, 5, 7, 9, 7, 4, 2, 0];
        const note = PENTA[pattern[this.bgmStep % pattern.length]];
        this.tone(note, 0.72, 'triangle', 0.028);
        if (this.bgmStep % 4 === 0) {
          this.tone(note * 0.5, 1.1, 'sine', 0.022);
        }
        this.bgmStep++;
        this.bgmTimer = 0.78 + (this.bgmStep % 3 === 0 ? 0.32 : 0);
      }
    }

    slash(combo) {
      const f = 420 + (combo || 0) * 140;
      this.noise(0.11, f * 2.2, 0.075);
      this.tone(f, 0.12, 'sawtooth', 0.055, f * 0.48);
      if (combo === 2) {
        this.tone(780, 0.18, 'triangle', 0.065, 1180);
      }
    }

    hit(heavy) {
      this.tone(heavy ? 140 : 195, 0.11, 'square', heavy ? 0.09 : 0.06, 62);
      this.noise(0.07, 650, heavy ? 0.08 : 0.05);
    }

    gale() {
      this.noise(0.28, 1650, 0.085);
      this.tone(523, 0.22, 'sine', 0.06, 880);
      this.tone(659, 0.24, 'triangle', 0.045, 1046, 0.04);
    }

    ember() {
      this.noise(0.24, 520, 0.09);
      this.tone(240, 0.2, 'sawtooth', 0.07, 110);
      this.tone(440, 0.14, 'triangle', 0.05, 620);
    }

    frost() {
      this.tone(1046, 0.26, 'sine', 0.065, 1318);
      this.tone(1568, 0.22, 'triangle', 0.05, 1760, 0.03);
    }

    reaction(kind) {
      if (kind === 'swirl') {
        this.noise(0.32, 2100, 0.08);
        this.tone(587, 0.26, 'triangle', 0.07, 1174);
        this.tone(880, 0.26, 'sine', 0.06, 1318, 0.04);
      } else if (kind === 'vaporize' || kind === 'melt') {
        this.tone(130, 0.24, 'sawtooth', 0.1, 48);
        this.noise(0.26, 820, 0.1);
        this.tone(523, 0.18, 'triangle', 0.06, 784, 0.05);
      } else {
        this.tone(1174, 0.18, 'square', 0.055, 1760);
        this.tone(1568, 0.24, 'sine', 0.065, 2093, 0.04);
      }
    }

    dodge(perfect) {
      this.noise(0.12, 1350, 0.06);
      this.tone(360, 0.1, 'sine', 0.05, 620);
      if (perfect) {
        this.tone(659, 0.28, 'triangle', 0.08, 987);
        this.tone(987, 0.34, 'sine', 0.07, 1318, 0.05);
      }
    }

    jump() {
      this.tone(290, 0.14, 'triangle', 0.065, 520);
    }

    glideOpen() {
      this.noise(0.18, 920, 0.06);
      this.tone(440, 0.16, 'sine', 0.045, 587);
    }

    updraft() {
      this.noise(0.22, 1800, 0.055);
      this.tone(523, 0.2, 'sine', 0.04, 784);
    }

    plunge() {
      this.tone(160, 0.25, 'square', 0.095, 52);
      this.noise(0.22, 420, 0.09);
    }

    chime(idx) {
      const f = PENTA[Math.min(PENTA.length - 1, 3 + (idx || 0))];
      this.tone(f, 0.55, 'sine', 0.09);
      this.tone(f * 2, 0.32, 'triangle', 0.04);
    }

    puzzleSolve() {
      [523.25, 659.25, 783.99, 1046.5].forEach((f, i) => {
        this.tone(f, 0.38, 'triangle', 0.085, null, i * 0.09);
      });
    }

    chestOpen() {
      [440, 554.37, 659.25, 880].forEach((f, i) => {
        this.tone(f, 0.32, 'triangle', 0.08, null, i * 0.08);
      });
    }

    bossHorn() {
      this.tone(146.8, 0.55, 'sawtooth', 0.085, 138);
      this.tone(220, 0.55, 'triangle', 0.07, 207, 0.05);
    }

    bossDefeat() {
      [392, 493.88, 587.33, 783.99, 987.77, 1174.66].forEach((f, i) => {
        this.tone(f, 0.42, 'triangle', 0.085, null, i * 0.085);
      });
    }

    heal() {
      this.tone(523.25, 0.2, 'sine', 0.075, 659.25);
      this.tone(783.99, 0.25, 'triangle', 0.07, 1046.5, 0.07);
    }

    petChirp() {
      this.tone(740, 0.11, 'sine', 0.07, 1120);
      this.tone(980, 0.14, 'triangle', 0.06, 1320, 0.09);
    }
  }

  global.SkyvaleAudio = new AudioEngine();
})(window);
