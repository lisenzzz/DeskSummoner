/* SummonPing 简化版 · motion primitives for the selection layer.
 * - Every animation is rAF/WAAPI driven and interruptible; a flight re-reads its target rect each frame,
 *   so tray re-flows during a flight are followed instead of landing on a stale spot.
 * - Icons only translate / rotate / scale uniformly / brighten / fade. No stretch, no particle break-up.
 * - M.scale multiplies every duration (viewer slow motion). M.reduced swaps flights and bounces for short fades.
 * Coordinates are local to a "layer" element (the motion layer that covers the stage), so the same code works
 * when the stage is CSS-scaled. */
(function () {
  const M = { scale: 1, reduced: false, active: new Set() };
  M.d = ms => ms * M.scale;
  const bez = (x1, y1, x2, y2) => t => {
    let x = t;
    for (let i = 0; i < 8; i++) {
      const cx = 3 * x1 * x * (1 - x) ** 2 + 3 * x2 * x * x * (1 - x) + x ** 3 - t;
      const dx = 3 * x1 * (1 - x) ** 2 + 6 * (x2 - x1) * x * (1 - x) + 3 * (1 - x2) * x * x;
      if (Math.abs(cx) < 1e-5) break; x -= cx / (dx || 1e-6); x = Math.min(1, Math.max(0, x));
    }
    return 3 * y1 * x * (1 - x) ** 2 + 3 * y2 * x * x * (1 - x) + x ** 3;
  };
  M.ease = {
    out: bez(.2, .8, .2, 1), fly: bez(.3, 0, .2, 1), inOut: bez(.45, 0, .25, 1), in: bez(.4, 0, 1, 1),
    back: t => { const c = 1.25; return 1 + (c + 1) * Math.pow(t - 1, 3) + c * Math.pow(t - 1, 2); },
  };
  M.css = { out: 'cubic-bezier(.2,.8,.2,1)', back: 'cubic-bezier(.3,1.35,.6,1)', in: 'cubic-bezier(.4,0,1,1)', fly: 'cubic-bezier(.3,0,.2,1)' };

  M.tween = (dur, update, ease = M.ease.out) => {
    let raf, done = false, res; const t0 = performance.now(), D = M.d(dur);
    const p = new Promise(r => { res = r; });
    const f = now => { const k = D <= 0 ? 1 : Math.min(1, (now - t0) / D); update(ease(k), k); if (k < 1) raf = requestAnimationFrame(f); else { done = true; res(true); } };
    update(ease(0), 0); raf = requestAnimationFrame(f);
    return { p, cancel() { cancelAnimationFrame(raf); if (!done) { done = true; res(false); } } };
  };
  M.wait = ms => new Promise(r => setTimeout(r, M.d(ms)));

  /* rect of an element in layer coordinates */
  M.local = (el, layer) => {
    const lr = layer.getBoundingClientRect(), k = lr.width / (layer.offsetWidth || lr.width || 1);
    const r = el.getBoundingClientRect ? el.getBoundingClientRect() : el;
    return { x: (r.left - lr.left) / k, y: (r.top - lr.top) / k, w: r.width / k, h: r.height / k };
  };
  M.layerScale = layer => { const lr = layer.getBoundingClientRect(); return lr.width / (layer.offsetWidth || 1); };
  const cx = r => r.x + r.w / 2, cy = r => r.y + r.h / 2;

  /* ---------- light trail: one shared canvas per layer; thin, short (≈120ms), fades by age ---------- */
  const trails = new WeakMap();
  function trailFor(layer) {
    let T = trails.get(layer);
    if (T) return T;
    const cv = document.createElement('canvas'); cv.className = 'm-trail'; layer.appendChild(cv);
    T = { cv, ctx: cv.getContext('2d'), paths: new Set(), raf: 0 };
    const draw = () => {
      const W = layer.offsetWidth, H = layer.offsetHeight, dpr = Math.min(2, window.devicePixelRatio || 1);
      if (cv.width !== W * dpr) { cv.width = W * dpr; cv.height = H * dpr; cv.style.width = W + 'px'; cv.style.height = H + 'px'; }
      const c = T.ctx; c.setTransform(dpr, 0, 0, dpr, 0, 0); c.clearRect(0, 0, W, H);
      const now = performance.now(), life = M.d(130);
      for (const P of T.paths) {
        P.pts = P.pts.filter(p => now - p.t < life);
        if (!P.pts.length && P.dead) { T.paths.delete(P); continue; }
        for (let i = 1; i < P.pts.length; i++) {
          const a = P.pts[i - 1], b = P.pts[i], age = 1 - (now - b.t) / life;
          c.strokeStyle = P.color.replace('A', (0.55 * age * age).toFixed(3)); c.lineWidth = 0.6 + 2.2 * age; c.lineCap = 'round';
          c.beginPath(); c.moveTo(a.x, a.y); c.lineTo(b.x, b.y); c.stroke();
        }
      }
      T.raf = T.paths.size ? requestAnimationFrame(draw) : 0;
      if (!T.paths.size) c.clearRect(0, 0, W, H);
    };
    T.kick = () => { if (!T.raf) T.raf = requestAnimationFrame(draw); };
    trails.set(layer, T); return T;
  }

  /* ---------- flight: icon copy along a short arc to a live target ----------
   * o: { layer, src, from: rect, to: () => rect, dur, ease, arc, swell, tilt, delay, fade, badge, keep, trail, trailColor, onLand }
   * redirect(fn, {dur, fade}) continues from the current position (used when an item is removed mid-flight). */
  M.fly = o => {
    const { layer, src } = o;
    const el = document.createElement('div'); el.className = 'm-fly ' + (o.cls || '');
    el.innerHTML = `<img alt="" src="${src}" draggable="false">${o.badge ? `<b class="m-badge">${o.badge}</b>` : ''}`;
    layer.appendChild(el);
    const from = o.from, size0 = o.size0 || from.w;
    let getTo = o.to, tw = null, pending = null, killed = false;
    const T = o.trail === false || M.reduced ? null : trailFor(layer);
    const P = T ? { pts: [], color: o.trailColor || 'rgba(255,240,210,A)', dead: false } : null;
    if (P) T.paths.add(P);
    const h = { el, landed: false };
    M.active.add(h);
    const place = (x, y, s, rot, op, bright) => {
      el.style.transform = `translate(${x - s / 2}px, ${y - s / 2}px) rotate(${rot}deg)`;
      el.style.width = el.style.height = s + 'px'; el.style.opacity = op;
      el.style.filter = bright ? `brightness(${1 + bright})` : '';
    };
    let cur = { x: cx(from), y: cy(from), s: size0 };
    place(cur.x, cur.y, cur.s, 0, 1, 0);
    const leg = (dur, ease, fadeOut, first) => new Promise(resolve => {
      const sx = cur.x, sy = cur.y, ss = cur.s;
      tw = M.tween(dur, (e, k) => {
        const to = getTo(); const x1 = cx(to), y1 = cy(to);
        const dist = Math.hypot(x1 - sx, y1 - sy);
        const lift = first ? (o.arc != null ? o.arc : Math.min(70, 18 + dist * 0.22)) : 8;
        const mx = (sx + x1) / 2, my = Math.min(sy, y1) - lift;
        const u = 1 - e, x = u * u * sx + 2 * u * e * mx + e * e * x1, y = u * u * sy + 2 * u * e * my + e * e * y1;
        const s = ss + (to.w - ss) * e + (first ? Math.sin(Math.PI * e) * (o.swell == null ? 4 : o.swell) : 0);
        const rot = first ? Math.sin(Math.PI * e) * (o.tilt == null ? (x1 > sx ? 6 : -6) : o.tilt) : 0;
        place(x, y, s, rot, fadeOut ? Math.max(0, 1 - k * 1.15) : 1, first ? Math.sin(Math.PI * e) * 0.18 : 0);
        cur = { x, y, s };
        if (P) { P.pts.push({ x, y, t: performance.now() }); T.kick(); }
      }, ease);
      tw.p.then(resolve);
    });
    h.p = (async () => {
      if (o.delay) await M.wait(o.delay);
      if (killed) return h;
      let ok;
      if (M.reduced) { const to = getTo(); place(cx(to), cy(to), to.w, 0, 0, 0); ok = true; }
      else ok = await leg(o.dur || 320, o.ease || M.ease.fly, !!o.fade, true);
      while (!ok && pending && !killed) { const r = pending; pending = null; ok = await leg(r.dur, M.ease.out, r.fade, false); h.redirected = true; }
      if (P) P.dead = true;
      M.active.delete(h);
      if (killed) return h;
      h.landed = true;
      if (!o.keep || h.redirected) el.remove();
      if (!h.redirected) o.onLand && o.onLand(h);
      return h;
    })();
    h.redirect = (fn, opts = {}) => { if (h.landed || killed) return; getTo = fn; pending = { dur: opts.dur || 220, fade: !!opts.fade }; if (tw) tw.cancel(); };
    h.cancel = () => { killed = true; if (tw) tw.cancel(); if (P) P.dead = true; el.remove(); M.active.delete(h); };
    return h;
  };

  /* small converging light at a landing point (≈220ms, shrinks into the icon) */
  M.spark = (layer, r, color) => {
    if (M.reduced) return;
    const s = document.createElement('div'); s.className = 'm-spark';
    s.style.left = cx(r) + 'px'; s.style.top = cy(r) + 'px';
    if (color) s.style.setProperty('--c', color);
    layer.appendChild(s);
    const a = s.animate([{ transform: 'translate(-50%,-50%) scale(1.5)', opacity: 0.0 }, { transform: 'translate(-50%,-50%) scale(1.0)', opacity: 0.85, offset: 0.25 }, { transform: 'translate(-50%,-50%) scale(0.2)', opacity: 0 }], { duration: M.d(240), easing: 'ease-out' });
    a.onfinish = () => s.remove();
  };
  /* settle: 1.08 → 1 with a slight overshoot (reduced: fade in) */
  M.pop = (el, from = 0.86) => {
    if (M.reduced) return el.animate([{ opacity: 0 }, { opacity: 1 }], { duration: M.d(140), easing: 'linear' });
    return el.animate([{ transform: `scale(${from})` }, { transform: 'scale(1.08)', offset: 0.55 }, { transform: 'scale(1)' }], { duration: M.d(220), easing: 'cubic-bezier(.2,.8,.2,1)' });
  };
  M.pulse = (el) => el.animate([{ transform: 'scale(1)', filter: 'brightness(1)' }, { transform: 'scale(1.1)', filter: 'brightness(1.35)', offset: 0.35 }, { transform: 'scale(1)', filter: 'brightness(1)' }], { duration: M.d(M.reduced ? 160 : 300), easing: 'ease-out' });
  M.press = (el) => M.reduced ? null : el.animate([{ transform: 'scale(1)' }, { transform: 'scale(.94)' }, { transform: 'scale(1)' }], { duration: M.d(160), easing: 'ease-out' });

  /* FLIP: animate siblings from their old to new positions after a DOM mutation */
  M.flip = (els, mutate, dur = 180) => {
    const first = new Map(); els.forEach(e => first.set(e, e.getBoundingClientRect()));
    mutate();
    if (M.reduced) return;
    els.forEach(e => {
      if (!e.isConnected) return;
      const a = first.get(e), b = e.getBoundingClientRect();
      const k = b.width / (e.offsetWidth || b.width || 1) || 1;
      const dx = (a.left - b.left) / k, dy = (a.top - b.top) / k;
      if (Math.abs(dx) < 0.5 && Math.abs(dy) < 0.5) return;
      e.animate([{ transform: `translate(${dx}px,${dy}px)` }, { transform: 'translate(0,0)' }], { duration: M.d(dur), easing: M.css.out });
    });
  };
  window.SPM = M;
})();
