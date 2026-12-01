/* Starloom - Pure WebAudio Pentatonic Harp & Bell Chime Synthesizer */
(function () {
  'use strict';

  /* Lush D-major pentatonic night-sky frequencies (Hz) */
  const SCALE = [
    293.66, /* D4 */
    329.63, /* E4 */
    369.99, /* F#4 */
    440.00, /* A4 */
    493.88, /* B4 */
    587.33, /* D5 */
    659.25, /* E5 */
    739.99, /* F#5 */
    880.00, /* A5 */
    987.77, /* B5 */
    1174.66 /* D6 */
  ];

  let ctx = null;
  let muted = false;

  function ensureContext() {
    if (muted) return null;
    if (!ctx) {
      const AudioCtx = window.AudioContext || window.webkitAudioContext;
      if (!AudioCtx) return null;
      ctx = new AudioCtx();
    }
    if (ctx.state === 'suspended') {
      ctx.resume().catch(function () {});
    }
    return ctx;
  }

  function playTone(freq, delaySec, durationSec, peakGain) {
    const ac = ensureContext();
    if (!ac) return;
    const now = ac.currentTime + (delaySec || 0);

    const master = ac.createGain();
    master.gain.setValueAtTime(0.0001, now);
    master.gain.linearRampToValueAtTime(peakGain, now + 0.015);
    master.gain.exponentialRampToValueAtTime(0.0001, now + durationSec);
    master.connect(ac.destination);

    /* Warm bell fundamental */
    const osc1 = ac.createOscillator();
    osc1.type = 'sine';
    osc1.frequency.setValueAtTime(freq, now);
    osc1.connect(master);

    /* Subtle harp shimmer overtone (octave) */
    const overGain = ac.createGain();
    overGain.gain.setValueAtTime(0.22, now);
    overGain.gain.exponentialRampToValueAtTime(0.001, now + durationSec * 0.55);
    overGain.connect(master);

    const osc2 = ac.createOscillator();
    osc2.type = 'triangle';
    osc2.frequency.setValueAtTime(freq * 2, now);
    osc2.connect(overGain);

    osc1.start(now);
    osc2.start(now);
    osc1.stop(now + durationSec + 0.04);
    osc2.stop(now + durationSec + 0.04);
  }

  window.StarloomAudio = {
    setMuted: function (flag) {
      muted = Boolean(flag);
    },
    isMuted: function () {
      return muted;
    },
    playSelect: function () {
      playTone(SCALE[2], 0, 0.35, 0.07);
    },
    playLink: function (stepIndex) {
      const idx = Math.max(0, Math.min(SCALE.length - 1, stepIndex % SCALE.length));
      playTone(SCALE[idx], 0, 0.95, 0.13);
      if (idx + 2 < SCALE.length) {
        playTone(SCALE[idx + 2], 0.055, 0.7, 0.045);
      }
    },
    playComplete: function () {
      const chord = [SCALE[0], SCALE[2], SCALE[3], SCALE[5], SCALE[7], SCALE[10]];
      chord.forEach(function (freq, i) {
        playTone(freq, i * 0.085, 1.85, 0.11);
      });
    },
    playSoftNudge: function () {
      playTone(196.0, 0, 0.18, 0.045);
    }
  };
})();
