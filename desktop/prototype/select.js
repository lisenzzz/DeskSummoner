/* Selection mode controller: hotkey → card marks → click targets in place → launch → original summon → back.
 * Phases: idle → picking → selecting → launching → playing → idle.
 * While not idle, #sel (a transparent full-desktop layer) owns every pointer event, so no click reaches a window
 * or the Dock and nothing gets raised. Leaving the mode hides #sel in the same tick: normal clicks are back at once. */
(function () {
  const D = window.SPD, M = window.SPM;
  const W = window.SP_VIEWPORT?.width || 1440, H = window.SP_VIEWPORT?.height || 900;
  const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
  /* launch geometry: performance centred on the cursor, kept inside the screen (menubar, Dock, 16pt margins) */
  const CENTRE = window.SP_VIEWPORT?.centreBounds || { minX: 16 + 260, maxX: W - 16 - 260, minY: 25 + 16 + 250, maxY: H - 80 - 8 - 296 };
  const FLY = { dur: 460, stagger: 50, swell: 6, overlap: 120 };
  const DIRS = ['r', 'br', 'b', 'bl', 'l', 'tl', 't', 'tr'];

  class Ctrl {
    constructor(o) {
      Object.assign(this, o); // desk, deskEl, selEl, uiEl, mlayer, perfEl, fx, log, view
      this.phase = 'idle'; this.items = []; this.type = 'fusion'; this.pointer = { x: 720, y: 470 }; this.stats = { launches: 0, blocked: 0 };
      this.picker = new SPPicker({ layer: this.uiEl, onPick: t => this.picked(t), onHover: () => {} });
      this.hint = new SPHint({ layer: this.uiEl, onGo: () => this.launch('发动按钮') });
      const loc = e => { const r = this.deskEl.getBoundingClientRect(), k = r.width / this.deskEl.offsetWidth; return { x: (e.clientX - r.left) / k, y: (e.clientY - r.top) / k }; };
      this.deskEl.addEventListener('pointermove', e => { this.pointer = loc(e); this.onMove(); }, true);
      this.deskEl.addEventListener('pointerdown', e => { this.pointer = loc(e); }, true);
      this.selEl.addEventListener('pointerdown', e => { e.preventDefault(); if (e.button === 0) this.onClick(loc(e)); });
      this.selEl.addEventListener('contextmenu', e => e.preventDefault());
      this.selEl.addEventListener('pointerleave', () => this.fx.hover(null));
    }
    get n() { return this.items.length; }
    has(id) { return this.items.some(i => i.target.id === id); }

    /* ---------- enter / exit ---------- */
    toggle(src = '⌃⌥Space') { if (this.phase === 'idle') this.enter(src); else if (this.phase === 'picking' || this.phase === 'selecting') this.exit(src); else this.skip(src); }
    enter(src) {
      this.phase = 'picking'; this.items = []; this.at = { ...this.pointer };
      this.selEl.hidden = false; this.fx.setActive(true); this.fx.setType(this.type);
      this.picker.show(this.at, 'fusion');
      this.log('ux', `${src} · 进入点选（桌面点击已接管，不传给应用）`);
    }
    picked(type) {
      this.type = type; this.fx.setType(type); SPClick.play('mode');
      const mk = this.hint.show(type, this.at);
      this.picker.done && this.picker.done.then(() => this.hint.revealMark());
      setTimeout(() => this.hint.revealMark(), M.d(360));
      this.phase = 'selecting';
      this.log('ux', `方式：${D.TYPES[type].name}（卡标收起，只留光标旁的小提示）`);
      return mk;
    }
    setType(type) {
      if (this.phase !== 'selecting' || type === this.type) return;
      this.type = type; this.fx.setType(type); this.hint.setType(type); SPClick.play('mode');
      this.log('ux', `改为 ${D.TYPES[type].name}（保留已选 ${this.n} 个）`);
    }
    exit(src, quiet) {
      if (this.phase === 'idle') return;
      this.phase = 'idle';
      this.selEl.hidden = true;               // normal clicks restored now
      this.picker.close(); this.hint.remove(); this.fx.clear(true); this.fx.setActive(false);
      this.items = [];
      if (!quiet) this.log('ux', `${src} · 退出点选，标记消散；普通点击已恢复`);
    }

    /* ---------- pointer ---------- */
    onMove() {
      if (this.phase !== 'selecting') return;
      const h = this.desk.hit(this.pointer.x, this.pointer.y);
      this.fx.hover(h.target || null);
    }
    onClick(pt) {
      if (this.phase === 'launching' || this.phase === 'playing') { this.stats.blocked++; return; }
      if (this.phase !== 'selecting') return;     // picking: only the card marks react
      const h = this.desk.hit(pt.x, pt.y);
      if (!h.target) { this.log('mo', `点到${{ desktop: '空桌面', menubar: '菜单栏', folder: 'Dock 文件夹', trash: '废纸篓', 'dock-gap': 'Dock 空隙' }[h.none] || h.none} · 不是目标，不退出`); return; }
      const t = h.target;
      if (t.kind === 'dock' && this.desk.running(t.app)) {
        // running app: the Dock icon stands for its latest window
        const w = this.desk.winTarget(this.desk.recentWin(t.app));
        this.fx.hit(t, pt);
        const from = { x: t.icon.x, y: t.rect.y + 4 };
        if (this.has(w.id)) {
          SPClick.play('merge');
          this.fx.thread(from, () => w.icon, () => { this.fx.relight(w.id); });
          this.log('mo', `Dock ${D.APPS[t.app].name} → 最近窗口已选中：合并，只重亮，不重复计数`);
          this.hint.place(pt);
          return;
        }
        this.add(w, pt, { via: t });
        return;
      }
      if (this.has(t.id)) this.remove(t.id, pt); else this.add(t, pt);
    }
    add(t, pt, o = {}) {
      this.items.push({ target: t, via: o.via ? 'dock' : t.kind });
      SPClick.play('select');
      if (o.via) {
        this.fx.thread({ x: o.via.icon.x, y: o.via.rect.y + 4 }, () => t.icon, () => { if (this.has(t.id)) this.fx.glint(t); });
        this.fx.select(t, { delay: SelectFX.T.thread - 40 });
      } else {
        this.fx.hit(t, pt);
        this.fx.select(t);
      }
      this.hint.set(this.n); this.hint.place(pt);
      this.log('mo', `选中 ${this.label(t)}${o.via ? '（Dock → 最近窗口）' : ''} · 共 ${this.n}`);
    }
    remove(id, pt) {
      const it = this.items.find(i => i.target.id === id);
      this.items = this.items.filter(i => i !== it);
      this.fx.deselect(id); SPClick.play('cancel');
      this.hint.set(this.n); this.hint.place(pt);
      this.log('mo', `取消 ${this.label(it.target)} · 共 ${this.n}`);
    }
    label(t) { return t.kind === 'dock' ? `Dock ${D.APPS[t.app].name}` : `窗口「${D.APPS[t.app].name} — ${this.desk.win(t.id).title}」`; }

    /* ---------- launch ---------- */
    bind(type, items, c) {
      const nm = D.TYPES[type].name, names = items.map(i => D.APPS[i.target.app].name);
      const nameLine = names.length <= 3 ? names.join(' ＋ ') : names.slice(0, 3).join(' ＋ ') + ` 等 ${names.length} 个`;
      const nw = items.filter(i => i.target.kind === 'win').length, nd = items.length - nw;
      const B = { name: `${nm}召唤`, lines: [`【${nm}召唤】`, nameLine, [nw ? `窗口 ${nw}` : '', nd ? `Dock ${nd}` : ''].filter(Boolean).join(' · ')], slots: items.map(i => D.APPS[i.target.app].icon), spell: '融合' };
      if (type === 'link') {
        const arrows = [...new Set(items.map(i => { const p = this.srcPoint(i.target); return DIRS[((Math.round(Math.atan2(p.y - c.y, p.x - c.x) / (Math.PI / 4)) % 8) + 8) % 8]; }))];
        B.link = { n: arrows.length, arrows };
      }
      return B;
    }
    srcPoint(t) { const r = this.desk.iconRect(t); return { x: r.x + r.w / 2, y: r.y + r.h / 2 }; }
    async launch(src = 'Enter') {
      if (this.phase !== 'selecting') { if (this.phase === 'launching' || this.phase === 'playing') this.stats.blocked++; return; }
      if (!this.n) return;
      this.phase = 'launching'; this.stats.launches++;
      const type = this.type, items = this.items.slice(), at = { ...this.pointer };
      const c = { x: Math.round(clamp(at.x, CENTRE.minX, CENTRE.maxX)), y: Math.round(clamp(at.y, CENTRE.minY, CENTRE.maxY)) };
      const version = M.reduced ? 'reduced' : this.view.version;
      const run = this.run = { type, items, at, c, version, events: [], flights: [], t0: performance.now() };
      this.log('ux', `${src} · 发动 ${D.TYPES[type].name}（${items.length} 个目标）`);
      this.hint.remove(); this.fx.hover(null);
      const fxh = run.fxh = SPFxHost.create(type, { host: this.perfEl, bind: this.bind(type, items, c), muted: this.view.mute, version, onEvent: (e, t) => this.onFx(run, e, t) });
      fxh.setPos(c.x - SPFxHost.GEO.cx, c.y - SPFxHost.GEO.cy);
      const slots = fxh.slots().map(e => M.local(e, this.deskEl));
      run.slots = slots; run.centreShift = { dx: c.x - at.x, dy: c.y - at.y };
      if (slots.length < items.length) this.log('mo', `选了 ${items.length} 个，演出有 ${slots.length} 个素材槽：多出的 ${items.length - slots.length} 个飞向最后一槽并在落点淡出，不加角标`);
      // markers converge into the icon each copy lifts off from
      const col = this.fx.collapse();
      if (M.reduced) { await col; }
      else {
        await M.wait(SelectFX.T.collapse - FLY.overlap);
        if (run.cancelled) return;
        const C = D.TYPES[type];
        const rgb = h => { const n = parseInt(h.slice(1), 16); return `${n >> 16 & 255},${n >> 8 & 255},${n & 255}`; };
        items.forEach((it, i) => {
          const from = this.desk.iconRect(it.target), k = Math.min(i, slots.length - 1), extra = i >= slots.length;
          run.flights.push(M.fly({ layer: this.mlayer, src: D.APPS[it.target.app].icon, from, to: () => slots[k], dur: FLY.dur, delay: i * FLY.stagger, swell: FLY.swell, keep: !extra, fade: extra, trailColor: `rgba(${rgb(C.edge)},A)` }));
        });
        await Promise.all(run.flights.map(f => f.p));
      }
      if (run.cancelled) return;
      // hand-off frame: engine icons appear exactly where the copies are, copies leave in the same frame
      run.landErr = run.flights.filter(f => f.el.isConnected && f.el.style.opacity !== '0').map((f, i) => { const r = M.local(f.el, this.deskEl), s = slots[Math.min(i, slots.length - 1)]; return +Math.hypot(r.x + r.w / 2 - (s.x + s.w / 2), r.y + r.h / 2 - (s.y + s.h / 2)).toFixed(2); });
      run.visibleCopies = run.flights.filter(f => f.el.isConnected && parseFloat(f.el.style.opacity || '1') > 0.01).length;
      fxh.show();
      run.flights.forEach(f => f.el.remove());
      run.handoff = performance.now() - run.t0;
      this.phase = 'playing';
      this.log('ev', `交接 ${Math.round(run.handoff)}ms 后启动原演出时钟 · ${version === 'reduced' ? '减少动态效果' : version === 'full' ? '完整' : '精简'} · ${(type === 'fusion' ? GXFusion.VERSIONS : SP_SCENES[type].versions)[version].dur.toFixed(2)}s`);
      run.playing = fxh.play();
    }
    onFx(run, e, t) {
      if (e === 'tick') return;
      run.events.push([e, +t.toFixed(2), Math.round(performance.now() - run.t0)]);
      if (e === 'stopped') this.finish(run, e);   // V.dur already contains the voice tail; nothing is cut
    }
    finish(run, why) {
      if (run.finished) return; run.finished = true; this.lastRun = run;
      const fxh = run.fxh;
      setTimeout(() => {
        fxh.dispose();
        if (this.run === run) { this.run = null; this.exit(why === 'skip' ? 'Esc' : '演出结束', true); this.log('ux', why === 'skip' ? 'Esc · 跳过演出，清理完毕，普通点击已恢复' : '演出结束 · 卡片消散，自动回到桌面，普通点击已恢复'); }
      }, why === 'stopped' ? 120 : 0);
    }
    skip(src = 'Esc') {
      const run = this.run;
      if (!run || (this.phase !== 'launching' && this.phase !== 'playing')) return;
      run.cancelled = true;
      run.flights.forEach(f => f.cancel ? f.cancel() : f.el.remove());
      this.finish(run, 'skip');
    }
  }
  Ctrl.CENTRE = CENTRE; Ctrl.FLY = FLY;
  window.SPCtrl = Ctrl;
})();
