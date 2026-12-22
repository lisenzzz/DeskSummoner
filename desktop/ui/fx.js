/* SummonPing · desktop selection effects (one 2D canvas over the whole desktop, additive light).
 * Everything is a pure function of time so interrupted transitions stay continuous:
 * every marker keeps (p0, target, t0) and its visible progress is re-evaluated each frame.
 * Effects stay on the pointer landing spot and on the target itself — no full-screen masks or HUD. */
(function () {
  const TAU = Math.PI * 2;
  const clamp = (v, a = 0, b = 1) => Math.max(a, Math.min(b, v));
  const easeOut = k => 1 - Math.pow(1 - k, 3);
  const easeBack = k => { const c = 1.6; return 1 + (c + 1) * Math.pow(k - 1, 3) + c * Math.pow(k - 1, 2); };
  const hexA = (hex, a) => { const n = parseInt(hex.slice(1), 16); return `rgba(${n >> 16 & 255},${n >> 8 & 255},${n & 255},${clamp(a).toFixed(3)})`; };
  const rnd = (a, b) => a + Math.random() * (b - a);

  /* actual timings (ms, before slow-motion scale) — mirrored in handoff/interaction-spec.md */
  const T = {
    hoverIn: 120, hoverOut: 100,
    flash: 70, ring: 220, glint: 210, glintDelay: 30, sparkLife: [200, 340], grow: 200, growDelay: 50,
    breath: 2600, mote: 1900,
    out: 180, relight: 240, thread: 280, collapse: 200,
    reducedFade: 120,
  };

  class SelectFX {
    constructor(canvas, o = {}) {
      this.cv = canvas; this.ctx = canvas.getContext('2d', { willReadFrequently: true });   // CPU-backed: small strokes, and no stale GPU frames
      this.W = o.w || 1440; this.H = o.h || 900; this.dpr = Math.min(2, o.dpr || window.devicePixelRatio || 1);
      canvas.width = this.W * this.dpr; canvas.height = this.H * this.dpr; canvas.style.width = this.W + 'px'; canvas.style.height = this.H + 'px';
      this.scale = 1; this.reduced = false; this.type = 'fusion';
      this.markers = new Map(); this.hov = null; this.bursts = []; this.sparks = []; this.glints = []; this.threads = []; this.trails = []; this.dots = [];
      this.raf = 0; this.active = false;
    }
    now() { return performance.now(); }
    d(ms) { return ms * this.scale; }
    get C() { return window.SPD.TYPES[this.type]; }
    setType(t) { this.type = t; for (const m of this.markers.values()) if (!m.dying) { m.C = this.C; m.flash = this.now(); } this.kick(); }
    glint(target) { if (!this.reduced) { this.glints.push({ target, t0: this.now(), C: this.C }); this.kick(); } }
    setActive(on) { this.active = on; this.kick(); }
    kick() { if (!this.raf) this.raf = requestAnimationFrame(() => this.frame()); }

    /* ---------- state changes ---------- */
    hover(target) {
      const t = this.now();
      if (this.hov && target && this.hov.target.id === target.id) { this.hov.target = target; return; }
      if (this.hov) { this.hov.out = t; this.dots.push(this.hov); }
      this.hov = target ? { target, t0: t } : null;
      this.kick();
    }
    hit(target, pt) {
      const t = this.now(), C = this.C;
      this.bursts.push({ x: pt.x, y: pt.y, t0: t, C });
      if (!this.reduced) {
        const dock = target.kind === 'dock';
        const n = dock ? 9 : 12;
        for (let i = 0; i < n; i++) {
          // directional sparks: windows spray outward in a fan biased away from the window centre; Dock sprays upward
          let ang;
          if (dock) ang = -Math.PI / 2 + rnd(-0.75, 0.75);
          else { const r = target.rect, cx = r.x + r.w / 2, cy = r.y + r.h / 2; const base = Math.atan2(pt.y - cy, pt.x - cx); ang = base + rnd(-1.25, 1.25); }
          const sp = rnd(200, 380), life = rnd(T.sparkLife[0], T.sparkLife[1]);
          this.sparks.push({ x: pt.x, y: pt.y, vx: Math.cos(ang) * sp, vy: Math.sin(ang) * sp, t0: t, life, w: rnd(1.1, 2.0), C });
        }
        this.glints.push({ target, t0: t + this.d(T.glintDelay), C });
      }
      this.kick();
    }
    select(target, o = {}) {
      const t = this.now(), m = this.markers.get(target.id);
      const p = m ? this.prog(m, t) : 0;
      this.markers.set(target.id, { target, p0: p, to: 1, t0: t + (m ? 0 : this.d(o.delay != null ? o.delay : T.growDelay)), dur: T.grow, born: t, C: this.C });
      this.kick();
    }
    deselect(id) {
      const t = this.now(), m = this.markers.get(id); if (!m) return;
      const p = this.prog(m, t);
      Object.assign(m, { p0: p, to: 0, t0: t, dur: this.reduced ? T.reducedFade : T.out, dying: true });
      this.kick();
    }
    relight(id) { const m = this.markers.get(id); if (m) { m.flash = this.now(); this.kick(); } }
    /* a comet from a Dock icon to the window it stands for */
    thread(from, toFn, cb) {
      if (this.reduced) { cb && cb(); return; }
      this.threads.push({ from, toFn, t0: this.now(), cb, C: this.C, pts: [] }); this.kick();
    }
    /* launch: markers converge into the icon each copy will lift from */
    collapse() {
      const t = this.now();
      for (const m of this.markers.values()) { m.collapse = t; m.cdur = this.reduced ? T.reducedFade : T.collapse; }
      this.kick();
      return new Promise(r => setTimeout(r, this.d(this.reduced ? T.reducedFade : T.collapse)));
    }
    /* trail for an in-flight copy (positions pushed by the launcher) */
    trailPoint(id, x, y, C) { let tr = this.trails.find(q => q.id === id); if (!tr) { tr = { id, pts: [], C: C || this.C }; this.trails.push(tr); } tr.pts.push({ x, y, t: this.now() }); this.kick(); }
    endTrail(id) { const tr = this.trails.find(q => q.id === id); if (tr) tr.dead = true; }
    clear(fade = true) {
      const t = this.now();
      for (const [id, m] of this.markers) { if (fade) Object.assign(m, { p0: this.prog(m, t), to: 0, t0: t, dur: T.out, dying: true }); else this.markers.delete(id); }
      if (this.hov) { this.hov.out = t; this.dots.push(this.hov); this.hov = null; }
      this.kick();
    }
    prog(m, t) { const k = clamp((t - m.t0) / this.d(m.dur)); const e = m.to > m.p0 ? (this.reduced ? k : easeBack(k)) : easeOut(k); return m.p0 + (m.to - m.p0) * e; }
    busy() { return this.markers.size || this.hov || this.dots.length || this.bursts.length || this.sparks.length || this.glints.length || this.threads.length || this.trails.length; }

    /* ---------- drawing ---------- */
    frame() {
      this.raf = 0;
      const c = this.ctx, t = this.now();
      if (!this.busy()) {
        // nothing alive: hard-reset the bitmap once (a clearRect-only frame was observed to leave the last
        // painted frame on screen in Chromium/SwiftShader), then idle until the next effect
        if (!this.empty) { this.cv.width = this.cv.width; this.cv.style.visibility = 'hidden'; this.empty = true; }
        return;
      }
      if (this.empty) { this.empty = false; this.cv.style.visibility = ''; }
      c.setTransform(this.dpr, 0, 0, this.dpr, 0, 0); c.clearRect(0, 0, this.W, this.H);
      // hover (fading-out hovers kept in this.dots)
      this.dots = this.dots.filter(h => t - h.out < this.d(T.hoverOut));
      for (const h of this.dots) this.drawHover(h.target, (1 - (t - h.out) / this.d(T.hoverOut)) * clamp((h.out - h.t0) / this.d(T.hoverIn)));
      if (this.hov && !this.markers.has(this.hov.target.id)) this.drawHover(this.hov.target, clamp((t - this.hov.t0) / this.d(T.hoverIn)));
      // glints
      this.glints = this.glints.filter(g => t - g.t0 < this.d(T.glint));
      for (const g of this.glints) if (t >= g.t0) this.drawGlint(g, (t - g.t0) / this.d(T.glint));
      // markers
      for (const [id, m] of this.markers) {
        const p = this.prog(m, t);
        if (m.dying && t - m.t0 >= this.d(m.dur)) { this.markers.delete(id); continue; }
        if (m.collapse && t - m.collapse >= this.d(m.cdur)) { this.markers.delete(id); continue; }
        const ck = m.collapse ? clamp((t - m.collapse) / this.d(m.cdur)) : 0;
        const fl = m.flash ? clamp(1 - (t - m.flash) / this.d(T.relight)) : 0;
        if (m.target.kind === 'dock') this.drawDock(m, p, t, ck, fl); else this.drawWin(m, p, t, ck, fl);
      }
      // threads
      this.threads = this.threads.filter(th => {
        const k = clamp((t - th.t0) / this.d(T.thread));
        const to = th.toFn(), f = th.from, e = easeOut(k);
        const mx = (f.x + to.x) / 2, my = Math.min(f.y, to.y) - 60;
        const x = (1 - e) * (1 - e) * f.x + 2 * (1 - e) * e * mx + e * e * to.x, y = (1 - e) * (1 - e) * f.y + 2 * (1 - e) * e * my + e * e * to.y;
        th.pts.push({ x, y, t });
        this.drawTrail(th.pts, th.C, t, 120, 2.4);
        this.glow(x, y, 5, th.C.core, 0.95); this.glow(x, y, 14, th.C.edge, 0.35);
        if (k >= 1 && !th.done) { th.done = true; th.end = t; th.cb && th.cb(); }
        return !th.done || t - th.end < this.d(120);
      });
      // flight trails
      this.trails = this.trails.filter(tr => { this.drawTrail(tr.pts, tr.C, t, 140, 2.6); tr.pts = tr.pts.filter(q => t - q.t < this.d(140)); return !(tr.dead && !tr.pts.length); });
      // bursts (flash + ring)
      this.bursts = this.bursts.filter(b => t - b.t0 < this.d(T.ring));
      for (const b of this.bursts) this.drawBurst(b, t - b.t0);
      // sparks
      this.sparks = this.sparks.filter(s => t - s.t0 < this.d(s.life));
      for (const s of this.sparks) this.drawSpark(s, t);
      // keep running while anything is alive; one extra frame after the last effect so nothing stays painted
      this.raf = requestAnimationFrame(() => this.frame());   // next frame either draws or resets once and stops
    }
    glow(x, y, r, col, a) {
      const c = this.ctx; c.save(); c.globalCompositeOperation = 'lighter';
      const g = c.createRadialGradient(x, y, 0, x, y, r); g.addColorStop(0, hexA(col, a)); g.addColorStop(1, hexA(col, 0));
      c.fillStyle = g; c.beginPath(); c.arc(x, y, r, 0, TAU); c.fill(); c.restore();
    }
    bracketPath(x, y, sx, sy, L, rad) {
      // corner at (x,y); arms extend in directions sx, sy (±1)
      const c = this.ctx; const R = Math.min(rad, L);
      c.moveTo(x, y + sy * L); c.lineTo(x, y + sy * R);
      c.arcTo(x, y, x + sx * R, y, R); c.lineTo(x + sx * L, y);
    }
    strokeLayered(build, C, a, w = 1) {
      const c = this.ctx;
      c.save(); c.lineCap = 'round'; c.lineJoin = 'round';
      // contrast underlay (keeps it legible on light / busy wallpapers)
      c.globalCompositeOperation = 'source-over'; c.strokeStyle = hexA(C.deep, 0.55 * a); c.lineWidth = 3.4 * w; c.beginPath(); build(); c.stroke();
      c.globalCompositeOperation = 'lighter';
      c.strokeStyle = hexA(C.edge, 0.16 * a); c.lineWidth = 8 * w; c.beginPath(); build(); c.stroke();
      c.strokeStyle = hexA(C.edge, 0.55 * a); c.lineWidth = 3 * w; c.beginPath(); build(); c.stroke();
      c.strokeStyle = hexA(C.core, 0.95 * a); c.lineWidth = 1.3 * w; c.beginPath(); build(); c.stroke();
      c.restore();
    }
    winGeom(r, ck, icon) {
      // collapse: the rectangle shrinks towards the title-bar icon
      if (!ck) return { x: r.x - 3, y: r.y - 3, w: r.w + 6, h: r.h + 6 };
      const e = easeOut(ck), ix = icon.x, iy = icon.y;
      const x = r.x - 3 + (ix - 10 - (r.x - 3)) * e, y = r.y - 3 + (iy - 10 - (r.y - 3)) * e;
      const x2 = r.x + r.w + 3 + (ix + 10 - (r.x + r.w + 3)) * e, y2 = r.y + r.h + 3 + (iy + 10 - (r.y + r.h + 3)) * e;
      return { x, y, w: x2 - x, h: y2 - y };
    }
    drawHover(tg, a) {
      if (a <= 0) return;
      const C = this.C;
      if (tg.kind === 'dock') { this.drawDockBase(tg.rect, C, 0.55 * a, 0.75, 0); return; }
      const g = this.winGeom(tg.rect, 0), L = 12;
      this.strokeLayered(() => { this.bracketPath(g.x, g.y, 1, 1, L, 8); this.bracketPath(g.x + g.w, g.y, -1, 1, L, 8); this.bracketPath(g.x, g.y + g.h, 1, -1, L, 8); this.bracketPath(g.x + g.w, g.y + g.h, -1, -1, L, 8); }, C, 0.65 * a, 0.8);
    }
    drawWin(m, p, t, ck, fl) {
      const C = m.C, tg = m.target;
      const breath = this.reduced ? 1 : 0.84 + 0.16 * Math.sin(TAU * (t - m.born) / this.d(T.breath));
      const a = clamp(p) * breath * (1 - ck) + fl * 0.5;
      if (a <= 0.001 && p <= 0.001) return;
      const g = this.winGeom(tg.rect, ck, tg.icon);
      const L = Math.max(0, Math.min(Math.min(g.w, g.h) / 2 - 4, 20 * Math.max(0, p) * (1 - ck * 0.6)));
      const corners = [[g.x, g.y, 1, 1], [g.x + g.w, g.y, -1, 1], [g.x, g.y + g.h, 1, -1], [g.x + g.w, g.y + g.h, -1, -1]];
      // faint full outline so the selected extent is readable
      const c = this.ctx;
      if (!ck) { c.save(); c.globalCompositeOperation = 'lighter'; c.strokeStyle = hexA(C.edge, 0.16 * a); c.lineWidth = 1; c.beginPath(); c.roundRect ? c.roundRect(g.x, g.y, g.w, g.h, 12) : c.rect(g.x, g.y, g.w, g.h); c.stroke(); c.restore(); }
      this.strokeLayered(() => corners.forEach(([x, y, sx, sy]) => this.bracketPath(x, y, sx, sy, L, 8)), C, clamp(a + fl * 0.4), 1 + fl * 0.4);
      // slow motes gliding along each bracket
      if (!this.reduced && !ck && L > 6) {
        corners.forEach(([x, y, sx, sy], i) => {
          const ph = ((t - m.born) / this.d(T.mote) + i * 0.25) % 1;
          const s = Math.sin(Math.PI * ph);
          const u = ph < 0.5 ? (1 - ph * 2) : (ph * 2 - 1);
          const along = u * L; const horiz = ph < 0.5;
          const px = horiz ? x + sx * along : x, py = horiz ? y : y + sy * along;
          this.dot(px, py, 1.6, C, 0.9 * s * a);
        });
      }
      if (fl > 0) corners.forEach(([x, y]) => this.glow(x, y, 16 * fl, C.core, 0.5 * fl));
    }
    drawDockBase(r, C, a, sc, t) {
      // base light: a short bright bar under the icon (with a deep underlay so it reads on light Docks) + soft glow
      const c = this.ctx, cx = r.x + r.w / 2, by = r.y + r.h + 3;
      const rx = 34 * sc, ry = 9 * sc, bw = 30 * sc;
      if (rx <= 0.5) return;
      c.save();
      c.lineCap = 'round';
      c.globalCompositeOperation = 'source-over';
      c.strokeStyle = hexA(C.deep, 0.7 * a); c.lineWidth = 5; c.beginPath(); c.moveTo(cx - bw / 2, by); c.lineTo(cx + bw / 2, by); c.stroke();
      c.globalCompositeOperation = 'lighter';
      const g = c.createRadialGradient(cx, by, 0, cx, by, rx); g.addColorStop(0, hexA(C.core, 0.8 * a)); g.addColorStop(0.35, hexA(C.edge, 0.45 * a)); g.addColorStop(1, hexA(C.edge, 0));
      c.fillStyle = g; c.save(); c.translate(cx, by); c.scale(1, ry / rx); c.beginPath(); c.arc(0, 0, rx, 0, TAU); c.fill(); c.restore();
      c.strokeStyle = hexA(C.edge, 0.9 * a); c.lineWidth = 3; c.beginPath(); c.moveTo(cx - bw / 2, by); c.lineTo(cx + bw / 2, by); c.stroke();
      c.strokeStyle = hexA(C.core, a); c.lineWidth = 1.4; c.beginPath(); c.moveTo(cx - bw / 2 + 2, by); c.lineTo(cx + bw / 2 - 2, by); c.stroke();
      c.restore();
    }
    drawDock(m, p, t, ck, fl) {
      const C = m.C, r = m.target.rect;
      const breath = this.reduced ? 1 : 0.85 + 0.15 * Math.sin(TAU * (t - m.born) / this.d(T.breath));
      const a = clamp(p) * breath * (1 - ck) + fl * 0.4;
      if (a <= 0.001) return;
      const sc = Math.max(0, p) * (1 - ck) + ck * 0.2;
      // collapse pulls the glow up into the icon
      const rr = ck ? { x: r.x, y: r.y - 26 * easeOut(ck), w: r.w, h: r.h } : r;
      this.drawDockBase(rr, C, clamp(a), sc + fl * 0.25, t);
      if (!this.reduced && !ck) for (let i = 0; i < 2; i++) {
        const ph = ((t - m.born) / this.d(T.mote * 1.3) + i * 0.5) % 1;
        const x = r.x + r.w / 2 + (i ? 9 : -11) * (1 - ph * 0.4), y = r.y + r.h + 2 - ph * 26;
        this.glow(x, y, 3.6, C.core, 0.7 * Math.sin(Math.PI * ph) * a);
      }
      if (fl > 0) this.glow(r.x + r.w / 2, r.y + r.h / 2, 30 * fl, C.core, 0.35 * fl);
    }
    drawGlint(g, k) {
      const c = this.ctx, tg = g.target, C = g.C;
      const r = tg.kind === 'dock' ? { x: tg.rect.x, y: tg.rect.y, w: tg.rect.w, h: tg.rect.h } : tg.rect;
      const band = tg.kind === 'dock' ? 22 : 80, a = (tg.kind === 'dock' ? 0.42 : 0.2) * Math.sin(Math.PI * k);
      const diag = r.w + r.h, pos = -band + (diag + band * 2) * easeOut(k);
      c.save(); c.beginPath(); c.roundRect ? c.roundRect(r.x, r.y, r.w, r.h, tg.kind === 'dock' ? 11 : 10) : c.rect(r.x, r.y, r.w, r.h); c.clip();
      c.globalCompositeOperation = 'lighter';
      c.translate(r.x, r.y);
      const gr = c.createLinearGradient(pos - band, 0, pos + band, 0);
      gr.addColorStop(0, hexA(C.core, 0)); gr.addColorStop(0.45, hexA(C.edge, a * 0.6)); gr.addColorStop(0.5, hexA(C.core, a)); gr.addColorStop(0.55, hexA(C.edge, a * 0.6)); gr.addColorStop(1, hexA(C.core, 0));
      c.setTransform(this.dpr, 0, 0, this.dpr, 0, 0); c.translate(r.x, r.y); c.transform(1, 0, -0.6, 1, 0, 0);
      c.fillStyle = gr; c.fillRect(-r.h, 0, diag + r.h * 2, r.h);
      c.globalCompositeOperation = 'source-over';
      const g2 = c.createLinearGradient(pos - band * 0.6, 0, pos + band * 0.6, 0);
      g2.addColorStop(0, hexA(C.edge, 0)); g2.addColorStop(0.5, hexA(C.edge, a * 0.55)); g2.addColorStop(1, hexA(C.edge, 0));
      c.fillStyle = g2; c.fillRect(-r.h, 0, diag + r.h * 2, r.h);
      c.restore();
    }
    /* every light element has two layers: a thin type-colour body (source-over, reads on white windows and light
       wallpapers) and an additive glow (reads on dark). Neither covers more than the click spot. */
    dot(x, y, r, C, a) {
      if (a <= 0 || r <= 0) return;
      const c = this.ctx; c.save();
      c.globalCompositeOperation = 'source-over'; c.fillStyle = hexA(C.edge, 0.85 * a); c.beginPath(); c.arc(x, y, r, 0, TAU); c.fill();
      c.fillStyle = hexA(C.core, a); c.beginPath(); c.arc(x, y, r * 0.55, 0, TAU); c.fill();
      c.restore();
      this.glow(x, y, r * 3.2, C.edge, 0.55 * a);
    }
    drawBurst(b, dt) {
      const C = b.C, kF = dt / this.d(T.flash), kR = dt / this.d(T.ring);
      if (kF < 1) { this.dot(b.x, b.y, 2.5 + 3 * (1 - kF), C, 1 - kF * kF); this.glow(b.x, b.y, 6 + 16 * kF, C.core, 0.9 * (1 - kF)); }
      const c = this.ctx, e = easeOut(clamp(kR)), rr = 4 + (this.reduced ? 14 : 26) * e, a = 1 - kR;
      c.save();
      c.globalCompositeOperation = 'source-over'; c.strokeStyle = hexA(C.deep, 0.45 * a); c.lineWidth = 1 + 2.2 * a; c.beginPath(); c.arc(b.x, b.y, rr + 0.8, 0, TAU); c.stroke();
      c.strokeStyle = hexA(C.edge, 0.9 * a); c.lineWidth = 0.6 + 1.6 * a; c.beginPath(); c.arc(b.x, b.y, rr, 0, TAU); c.stroke();
      c.globalCompositeOperation = 'lighter'; c.strokeStyle = hexA(C.core, 0.7 * a); c.lineWidth = 0.6 + a; c.beginPath(); c.arc(b.x, b.y, rr, 0, TAU); c.stroke();
      c.restore();
    }
    drawSpark(s, t) {
      const dt = (t - s.t0) / 1000 / this.scale, k = (t - s.t0) / this.d(s.life);
      const drag = Math.exp(-dt * 6);
      const dist = (1 - drag) / 6;
      const x = s.x + s.vx * dist, y = s.y + s.vy * dist + 40 * dt * dt;
      const vx = s.vx * drag, vy = s.vy * drag;
      const len = 0.035, c = this.ctx, a = (1 - k) * (1 - k);
      c.save(); c.lineCap = 'round';
      c.globalCompositeOperation = 'source-over';
      c.strokeStyle = hexA(s.C.deep, 0.35 * a); c.lineWidth = s.w * 1.9; c.beginPath(); c.moveTo(x, y); c.lineTo(x - vx * len, y - vy * len); c.stroke();
      c.strokeStyle = hexA(s.C.edge, 0.95 * a); c.lineWidth = s.w * 1.1; c.beginPath(); c.moveTo(x, y); c.lineTo(x - vx * len, y - vy * len); c.stroke();
      c.globalCompositeOperation = 'lighter';
      c.strokeStyle = hexA(s.C.edge, 0.4 * a); c.lineWidth = s.w * 3; c.beginPath(); c.moveTo(x, y); c.lineTo(x - vx * len, y - vy * len); c.stroke();
      c.strokeStyle = hexA(s.C.core, 0.95 * a); c.lineWidth = s.w * 0.7; c.beginPath(); c.moveTo(x, y); c.lineTo(x - vx * len * 0.7, y - vy * len * 0.7); c.stroke();
      c.restore();
    }
    drawTrail(pts, C, t, life, w) {
      const c = this.ctx; c.save(); c.globalCompositeOperation = 'lighter'; c.lineCap = 'round';
      for (let i = 1; i < pts.length; i++) {
        const age = 1 - (t - pts[i].t) / this.d(life); if (age <= 0) continue;
        c.strokeStyle = hexA(C.edge, 0.5 * age * age); c.lineWidth = 0.6 + w * age;
        c.beginPath(); c.moveTo(pts[i - 1].x, pts[i - 1].y); c.lineTo(pts[i].x, pts[i].y); c.stroke();
      }
      c.restore();
    }
  }
  SelectFX.T = T;
  window.SelectFX = SelectFX;
})();
