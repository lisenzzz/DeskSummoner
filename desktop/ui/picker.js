/* Card-mark fan (mode pick) + tiny hint pill.
 * Fan: 8 mini type cards dealt from the cursor on a shallow arc (above the cursor, or below near the top edge).
 * One click / 1–8 / ←→ + Enter picks; the chosen card shrinks into the pill's type mark, the rest fold back
 * into the cursor. Pill: "融合 · 2 · 发动 ⏎" next to the last click; the launch button is hidden at 0. */
(function () {
  const D = window.SPD, G = window.SPG, M = window.SPM;
  const W = window.SP_VIEWPORT?.width || 1440, H = window.SP_VIEWPORT?.height || 900;
  const T = { deal: 240, dealStagger: 16, hover: 120, pickFlash: 90, pickFly: 220, retreat: 160, pill: 160, glide: 180 };

  class Picker {
    constructor(o) { this.layer = o.layer; this.onPick = o.onPick; this.onHover = o.onHover || (() => {}); this.cards = []; this.focus = 0; this.open = false; }
    layout(at) {
      const R = 260, span = 40, n = D.ORDER.length, below = at.y < 200, lift = 70;
      const half = R * Math.sin(span * Math.PI / 180) + 30;
      const piv = { x: Math.max(16 + half, Math.min(W - 16 - half, at.x)), y: below ? at.y - R + lift : at.y + R - lift };
      return D.ORDER.map((t, i) => {
        const a = (-span + (2 * span) * i / (n - 1)) * Math.PI / 180;
        const x = piv.x + R * Math.sin(a), y = below ? piv.y + R * Math.cos(a) : piv.y - R * Math.cos(a);
        return { t, x, y: Math.min(H - 110, Math.max(25 + 40, y)), rot: (below ? -1 : 1) * a * 180 / Math.PI * 0.85 };
      });
    }
    show(at, focusType = 'fusion') {
      this.close(true);
      this.open = true; this.at = at;
      const box = this.box = document.createElement('div'); box.className = 'spk'; this.layer.appendChild(box);
      const pos = this.pos = this.layout(at);
      this.dealtAt = performance.now() + M.d(T.deal + T.dealStagger * 8);
      this.cards = pos.map((p, i) => {
        const c = document.createElement('button'); c.className = 'spk-card'; c.dataset.t = p.t; c.type = 'button';
        c.setAttribute('aria-label', `${D.TYPES[p.t].name}召唤（${i + 1}）`);
        c.innerHTML = `<span class="k">${i + 1}</span>${G[p.t]}<span class="nm">${D.TYPES[p.t].name}</span>`;
        const fin = `translate(${p.x}px,${p.y}px) rotate(${p.rot}deg)`;
        c.style.transform = fin; box.appendChild(c);
        c._fin = fin;
        if (M.reduced) c.animate([{ opacity: 0 }, { opacity: 1 }], { duration: M.d(120), fill: 'backwards' });
        else c.animate([{ transform: `translate(${at.x}px,${at.y}px) rotate(0deg) scale(.3)`, opacity: 0 }, { opacity: 1, offset: 0.4 }, { transform: fin, opacity: 1 }], { duration: M.d(T.deal), delay: M.d(i * T.dealStagger), easing: 'cubic-bezier(.3,1.35,.6,1)', fill: 'backwards' });
        c.addEventListener('pointermove', () => { if (performance.now() > this.dealtAt && this.focus !== i) this.setFocus(i, true); });   // cards sweeping under a still cursor while dealing don't steal focus
        c.addEventListener('pointerdown', e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0) this.pick(p.t); });
        return c;
      });
      this.setFocus(Math.max(0, D.ORDER.indexOf(focusType)));
    }
    setFocus(i, fromHover) {
      if (!this.open) return;
      this.focus = (i + this.cards.length) % this.cards.length;
      this.cards.forEach((c, k) => {
        const on = k === this.focus; if (on === c.classList.contains('hot')) return;
        c.classList.toggle('hot', on);
        const lift = on ? ` translateY(-7px) scale(1.08)` : '';
        c.animate([{ transform: c.style.transform }, { transform: c._fin + lift }], { duration: M.d(T.hover), easing: 'cubic-bezier(.2,.8,.2,1)', fill: 'forwards' });
        c.style.transform = c._fin + lift;
      });
      this.onHover(D.ORDER[this.focus], fromHover);
    }
    key(e) {
      if (!this.open) return false;
      if (/^[1-8]$/.test(e.key)) { this.pick(D.ORDER[+e.key - 1]); return true; }
      if (e.key === 'ArrowLeft' || e.key === 'ArrowUp') { this.setFocus(this.focus - 1); return true; }
      if (e.key === 'ArrowRight' || e.key === 'ArrowDown' || e.key === 'Tab') { this.setFocus(this.focus + 1); return true; }
      if (e.key === 'Enter' || e.key === ' ') { this.pick(D.ORDER[this.focus]); return true; }
      return false;
    }
    /* chosen card → pill type mark; others fold back into the cursor */
    pick(type) {
      if (!this.open) return; this.open = false;
      const i = D.ORDER.indexOf(type), chosen = this.cards[i];
      const dest = this.onPick(type) || { x: this.at.x, y: this.at.y, w: 18, h: 18 };
      this.cards.forEach((c, k) => {
        c.style.pointerEvents = 'none';
        if (k === i) return;
        const far = Math.abs(k - i);
        c.animate([{ transform: c.style.transform, opacity: 1 }, { transform: `translate(${this.at.x}px,${this.at.y}px) rotate(0deg) scale(.25)`, opacity: 0 }], { duration: M.d(M.reduced ? 100 : T.retreat), delay: M.d(M.reduced ? 0 : (7 - far) * 10), easing: 'cubic-bezier(.4,0,1,1)', fill: 'forwards' });
      });
      const k = 18 / 46, tx = dest.x + dest.w / 2, ty = dest.y + dest.h / 2;
      const fin = M.reduced
        ? chosen.animate([{ opacity: 1 }, { opacity: 0 }], { duration: M.d(120), fill: 'forwards' })
        : chosen.animate([
          { transform: chosen.style.transform, filter: 'brightness(1)', offset: 0 },
          { transform: chosen.style.transform + ' scale(1.12)', filter: 'brightness(1.6)', offset: T.pickFlash / (T.pickFlash + T.pickFly) },
          { transform: `translate(${tx}px,${ty}px) rotate(0deg) scale(${k})`, filter: 'brightness(1.2)', opacity: 1, offset: 0.92 },
          { transform: `translate(${tx}px,${ty}px) rotate(0deg) scale(${k})`, filter: 'brightness(1)', opacity: 0 },
        ], { duration: M.d(T.pickFlash + T.pickFly), easing: 'cubic-bezier(.3,0,.2,1)', fill: 'forwards' });
      const box = this.box;
      this.done = new Promise(r => { fin.onfinish = () => { box.remove(); r(); }; });
      return this.done;
    }
    close(instant) {
      this.open = false; const box = this.box; if (!box) return; this.box = null;
      if (instant) { box.remove(); return; }
      this.cards.forEach(c => { c.style.pointerEvents = 'none'; c.animate([{ transform: c.style.transform, opacity: 1 }, { transform: `translate(${this.at.x}px,${this.at.y}px) scale(.25)`, opacity: 0 }], { duration: M.d(M.reduced ? 100 : T.retreat), easing: 'cubic-bezier(.4,0,1,1)', fill: 'forwards' }); });
      setTimeout(() => box.remove(), M.d(T.retreat + 40));
    }
  }

  class Hint {
    constructor(o) { this.layer = o.layer; this.onGo = o.onGo; this.el = null; }
    show(type, at) {
      this.remove(true);
      const el = this.el = document.createElement('div'); el.className = 'sph'; el.dataset.t = type;
      el.innerHTML = `<span class="mk">${G[type]}</span><span class="tx"></span><button class="go" type="button" hidden>发动 <kbd>⏎</kbd></button>`;
      el.querySelector('.go').addEventListener('pointerdown', e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0 && this.onGo) this.onGo(e); });
      el.addEventListener('pointerdown', e => e.stopPropagation());
      this.layer.appendChild(el);
      this.type = type; this.n = 0; this.render();
      this.place(at, true);
      el.querySelector('.mk').style.opacity = '0';
      el.animate([{ opacity: 0, transform: el.style.transform + ' scale(.92)' }, { opacity: 1, transform: el.style.transform }], { duration: M.d(T.pill), easing: 'cubic-bezier(.2,.8,.2,1)' });
      return this.mkRect();
    }
    revealMark() { if (this.el) { const mk = this.el.querySelector('.mk'); mk.style.opacity = ''; if (!M.reduced) mk.animate([{ transform: 'scale(1.35)', filter: 'brightness(1.6)' }, { transform: 'scale(1)', filter: 'brightness(1)' }], { duration: M.d(180), easing: 'cubic-bezier(.2,.8,.2,1)' }); } }
    mkRect() { const r = { x: this.x + 6, y: this.y + 4, w: 18, h: 18 }; return r; }
    setType(t) { if (!this.el) return; this.type = t; this.el.dataset.t = t; this.el.querySelector('.mk').innerHTML = G[t]; this.render(); }
    set(n) { if (!this.el) return; const ch = n !== this.n; this.n = n; this.render(); if (ch && !M.reduced) { const s = this.el.querySelector('.n'); s && s.animate([{ transform: 'translateY(-3px)', opacity: 0.2 }, { transform: 'none', opacity: 1 }], { duration: M.d(140), easing: 'cubic-bezier(.2,.8,.2,1)' }); } }
    render() {
      const nm = D.TYPES[this.type].name, el = this.el;
      el.querySelector('.tx').innerHTML = this.n ? `${nm} · <span class="n">${this.n}</span>` : `${nm} <em>· 点选窗口或 Dock</em>`;
      el.querySelector('.go').hidden = !this.n; el.classList.toggle('pad-r', !this.n);
      if (this.x != null) this.place({ x: this.ax, y: this.ay }, true);
    }
    /* anchored next to the last click (below-right, flipped near edges); glides between anchors */
    place(at, instant) {
      if (!this.el) return;
      this.ax = at.x; this.ay = at.y;
      const w = this.el.offsetWidth || 150, h = 26;
      let x = at.x + 16, y = at.y + 20;
      if (x + w > W - 12) x = at.x - 16 - w;
      if (at.y > H - 92) y = H - 92 - 10 - h;          // clicked in the Dock: sit just above it
      else if (y + h > H - 86) y = at.y - 20 - h;
      x = Math.max(12, x); y = Math.max(31, y);
      const moved = this.x != null && (Math.abs(x - this.x) > 1 || Math.abs(y - this.y) > 1);
      const from = this.el.style.transform;
      this.x = x; this.y = y; this.el.style.transform = `translate(${x}px,${y}px)`;
      if (moved && !instant && !M.reduced) this.el.animate([{ transform: from }, { transform: this.el.style.transform }], { duration: M.d(T.glide), easing: 'cubic-bezier(.2,.8,.2,1)' });
    }
    goRect() { const g = this.el && this.el.querySelector('.go'); if (!g || g.hidden) return null; return { x: this.x + g.offsetLeft, y: this.y + g.offsetTop, w: g.offsetWidth, h: g.offsetHeight }; }
    remove(instant) {
      const el = this.el; if (!el) return; this.el = null; this.x = null;
      if (instant) { el.remove(); return; }
      el.style.pointerEvents = 'none';
      el.animate([{ opacity: 1 }, { opacity: 0, transform: el.style.transform + ' scale(.94)' }], { duration: M.d(120), easing: 'cubic-bezier(.4,0,1,1)', fill: 'forwards' }).onfinish = () => el.remove();
    }
  }
  window.SPPicker = Picker; window.SPHint = Hint; window.SPPickerT = T;
})();
