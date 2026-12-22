/* Original selection feedback: a tactile transient and damped resonances, not music or voice.
 * Native desktop supplies its own preloaded bank (including user-imported cues); web previews
 * generate equivalent standalone cues once per AudioContext, and never play both banks. */
(function () {
  let ctx = null;
  const buffers = new Map();
  const S = { on: true, gain: 0.18, nativeSink: null };
  // [duration, relative peak, noise strike, [delay, frequency, bend, decay, weight]...]
  const profiles = {
    select: [0.132, 1, 0.20, [[0, 995, 70, 0.033, 0.82], [0, 2070, 80, 0.020, 0.34], [0.007, 1470, 260, 0.041, 0.63], [0.014, 3260, 90, 0.017, 0.24], [0.033, 1820, 35, 0.025, 0.21]]],
    cancel: [0.105, 0.77, 0.27, [[0, 1240, -380, 0.018, 0.44], [0.005, 810, -260, 0.026, 0.82], [0.009, 1910, -290, 0.012, 0.23], [0.020, 490, -65, 0.029, 0.53]]],
    mode: [0.125, 0.68, 0.11, [[0, 760, 30, 0.017, 0.62], [0, 1660, -40, 0.011, 0.22], [0.038, 1280, 80, 0.025, 0.64], [0.042, 2510, 30, 0.014, 0.20]]],
    merge: [0.089, 0.64, 0.23, [[0, 1700, -140, 0.016, 0.52], [0.008, 1080, 190, 0.025, 0.76], [0.008, 2780, -55, 0.010, 0.26]]]
  };
  function context() {
    if (!ctx) {
      const C = window.AudioContext || window.webkitAudioContext;
      if (!C) return null;
      ctx = new C();
      for (const [kind, profile] of Object.entries(profiles)) buffers.set(kind, synth(ctx, profile));
    }
    if (ctx.state === 'suspended') ctx.resume().catch(() => {});
    return ctx;
  }
  function synth(c, [duration, peak, strike, resonators]) {
    const n = Math.floor(duration * c.sampleRate), buffer = c.createBuffer(1, n, c.sampleRate), d = buffer.getChannelData(0);
    let seed = 0xa351c97d, fast = 0, slow = 0, highest = 0.001;
    for (let i = 0; i < n; i++) {
      const t = i / c.sampleRate;
      let sample = 0;
      for (const [start, hz, bend, decay, weight] of resonators) {
        if (t < start) continue;
        const u = t - start, attack = Math.min(1, u / 0.0016);
        const phase = 2 * Math.PI * (hz * u + bend * (u - 0.016 * (1 - Math.exp(-u / 0.016))));
        sample += Math.sin(phase) * attack * Math.exp(-u / decay) * weight;
      }
      seed = (Math.imul(1664525, seed) + 1013904223) >>> 0;
      const noise = seed / 0xffffffff * 2 - 1;
      fast += (noise - fast) * 0.57; slow += (noise - slow) * 0.10;
      sample += (fast - slow) * strike * Math.min(1, t / 0.0006) * Math.exp(-t / 0.0034);
      const tail = Math.min(1, Math.max(0, (duration - t) / 0.016));
      d[i] = sample * (0.5 - 0.5 * Math.cos(Math.PI * tail));
      highest = Math.max(highest, Math.abs(d[i]));
    }
    for (let i = 0; i < n; i++) d[i] *= peak / highest;
    return buffer;
  }
  function webPlay(kind) {
    const c = context(); if (!c || !buffers.has(kind)) return;
    const node = c.createBufferSource(), level = c.createGain();
    node.buffer = buffers.get(kind); level.gain.value = S.gain;
    node.connect(level); level.connect(c.destination);
    node.onended = () => { node.disconnect(); level.disconnect(); };
    node.start(c.currentTime + 0.002);
  }
  S.play = kind => {
    if (!S.on || !Object.prototype.hasOwnProperty.call(profiles, kind)) return;
    try {
      // Bridge presence is authoritative. Never fall back to web audio in a native session.
      if (typeof S.nativeSink === 'function') S.nativeSink(kind);
      else webPlay(kind);
    } catch (e) {}
    S.last = kind; S.count = (S.count || 0) + 1;
  };
  S.label = '默认交互短音效';
  window.SPClick = S;
})();
