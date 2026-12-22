/* Recording-demo plan shared by the native page and Node tests. No DOM, no actions. */
(function (root) {
  const ORDER = ['fusion', 'synchro', 'xyz', 'ritual', 'link', 'normal', 'tribute', 'revive'];
  const SLOTS = { fusion: 2, synchro: 3, xyz: 3, ritual: 2, link: 3, normal: 1, tribute: 2, revive: 1 };
  const ICONS = {
    fusion: ['safari', 'notes'],
    synchro: ['notes', 'safari', 'code'],
    xyz: ['safari', 'code', 'notes'],
    ritual: ['notes', 'safari'],
    link: ['notes', 'safari', 'code'],
    normal: ['claude'],
    tribute: ['video', 'chat'],
    revive: ['video']
  };
  const SCENE_WINDOWS = {
    fusion: ['plan', 'notes'],
    synchro: ['notes', 'plan', 'code'],
    xyz: ['plan', 'code', 'notes'],
    ritual: ['notes', 'plan'],
    link: ['notes', 'plan', 'code'],
    normal: ['memo'],
    tribute: ['board', 'chat'],
    revive: ['board']
  };
  const GEO = { W: 600, H: 620, cx: 300, cy: 250 };
  const INTRO_MS = 1000;
  const GAP_MS = 400;
  const OBSERVE_MS = 1150;
  const POINTER_MS = 550;
  const CLICK_MS = 280;
  const PREFERRED = 1.30;
  const MIN_PREFERRED = 1.25;
  const MAX_SCALE = 1.35;
  const MARGIN = 16;
  const ICON = 56;

  function scaleFor(safeWidth, safeHeight) {
    const fitW = Math.max(0, safeWidth - MARGIN * 2) / GEO.W;
    const fitH = Math.max(0, safeHeight - MARGIN * 2) / GEO.H;
    const fit = Math.min(fitW, fitH);
    if (fit >= MAX_SCALE) return MAX_SCALE;
    if (fit >= MIN_PREFERRED) return Math.min(PREFERRED, fit);
    return Math.max(0.72, Math.min(fit, MAX_SCALE));
  }

  function centreFor(safe, scale) {
    const inset = { x: safe.x + MARGIN, y: safe.y + MARGIN, w: safe.w - MARGIN * 2, h: safe.h - MARGIN * 2 };
    const boxW = GEO.W * scale, boxH = GEO.H * scale;
    let originX = inset.x + inset.w / 2 - boxW / 2;
    let originY = inset.y + inset.h / 2 - boxH / 2;
    if (boxW <= inset.w) originX = Math.min(Math.max(originX, inset.x), inset.x + inset.w - boxW);
    if (boxH <= inset.h) originY = Math.min(Math.max(originY, inset.y), inset.y + inset.h - boxH);
    return { x: originX + GEO.cx * scale, y: originY + GEO.cy * scale };
  }

  function scaledBounds(centre, scale) {
    return {
      x: centre.x - GEO.cx * scale,
      y: centre.y - GEO.cy * scale,
      w: GEO.W * scale,
      h: GEO.H * scale
    };
  }

  function flightOrigins(count, centre, safe, iconSize) {
    const size = iconSize || ICON;
    if (!(count > 0)) return [];
    const radius = Math.min(safe.w, safe.h) * 0.22;
    const out = [];
    for (let i = 0; i < count; i++) {
      const t = count === 1 ? 0.5 : i / (count - 1);
      const angle = Math.PI * 0.18 + Math.PI * 0.64 * t;
      const x = centre.x + Math.cos(angle) * radius;
      const y = centre.y + Math.sin(angle) * radius * 0.72;
      const cx = Math.min(Math.max(x, safe.x + MARGIN + size / 2), safe.x + safe.w - MARGIN - size / 2);
      const cy = Math.min(Math.max(y, safe.y + MARGIN + size / 2), safe.y + safe.h - MARGIN - size / 2);
      out.push({ x: cx - size / 2, y: cy - size / 2, w: size, h: size });
    }
    return out;
  }

  function createSequence() {
    let session = 0, nextStep = 1, active = false;
    const seen = new Set();
    return {
      begin(id) { session = id; nextStep = 1; active = true; seen.clear(); },
      cancel() { active = false; seen.clear(); },
      accept(id, step, kind, scene) {
        if (!active || id !== session || step !== nextStep || seen.has(step)) return false;
        const index = Math.floor((step - 1) / 2);
        if (index < 0 || index >= ORDER.length) return false;
        const expectedKind = step % 2 === 1 ? 'prepare' : 'execute';
        if (scene !== ORDER[index] || kind !== expectedKind) return false;
        seen.add(step);
        nextStep += 1;
        return true;
      }
    };
  }

  function createGate() {
    let generation = 0, running = false;
    return {
      start() {
        if (running) return null;
        running = true;
        generation += 1;
        return generation;
      },
      cancel() { generation += 1; running = false; },
      alive(token) { return running && token === generation; },
      finish(token) { if (token === generation) running = false; },
      get running() { return running; },
      get generation() { return generation; }
    };
  }

  const api = {
    ORDER, SLOTS, ICONS, SCENE_WINDOWS, GEO, INTRO_MS, GAP_MS, OBSERVE_MS, POINTER_MS, CLICK_MS,
    PREFERRED, MIN_PREFERRED, MAX_SCALE, MARGIN, ICON,
    scaleFor, centreFor, scaledBounds, flightOrigins, createGate, createSequence
  };
  root.SPDemoPlan = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})(typeof globalThis !== 'undefined' ? globalThis : this);
