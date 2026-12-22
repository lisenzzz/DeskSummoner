/* Real target metadata comes from the native host. This page contains no simulated desktop. */
(() => {
  const $ = s => document.querySelector(s), D = window.SPD, M = window.SPM;
  const post = body => window.webkit?.messageHandlers.desktop.postMessage(body);
  const inside = (r, x, y) => x >= r.x && y >= r.y && x < r.x + r.w && y < r.y + r.h;
  const centerOf = r => ({ x: r.x + r.w / 2, y: r.y + r.h / 2 });
  const sourceFromEl = el => {
    if (!el) return null;
    const source = M.local(el, deskEl);
    if (!(source.w > 0 && source.h > 0)) return null;
    return { source, rect: { ...source }, icon: centerOf(source) };
  };

  const MULTI_TYPES = new Set(['fusion', 'synchro', 'xyz', 'ritual', 'link', 'tribute']);
  const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
  const isSafePreviewUrl = url => typeof url === 'string' && /^data:image\/(jpeg|jpg|png|webp);base64,/i.test(url);

  let ctrl, session = 0, snapshot = {}, completeMetrics = null;
  let demoActive = false, demoToken = 0, demoRun = null, demoWait = null, demoWaitResolve = null;
  const demoGate = (window.SPDemoPlan && SPDemoPlan.createGate) ? SPDemoPlan.createGate() : null;
  let closeFallback = 'minimize', precheck = null;
  let isTransitioning = false, lastHintRect = null;
  let windowListReqSeq = 0, pendingWindowListReq = null, previewScrollTimer = null;
  if (window.webkit?.messageHandlers.desktop) SPClick.nativeSink = kind => post({ action: 'selection-sound', session, kind });

  function ensureAppEntry(app) {
    if (app && !D.APPS[app]) D.APPS[app] = { name: app, icon: '' };
  }

  class DesktopModel {
    constructor() {
      this.windows = []; this.dock = []; this.backgroundApps = [];
      this.newWindowApps = []; this.graveEntries = [];
      this.foregroundApp = null;
      this.history = new Map(); this.extraWindows = new Map();
    }
    update(p) {
      Object.assign(D.APPS, p.apps || {});
      this.windows = p.windows || [];
      this.dock = p.dock || [];
      this.backgroundApps = p.backgroundApps || [];
      this.newWindowApps = p.newWindowApps || [];
      this.graveEntries = p.graveEntries || [];
      this.dockBounds = p.dockBounds;
      this.foregroundApp = p.foregroundApp || null;
      for (const w of this.windows) { ensureAppEntry(w.app); this.history.set(w.id, w); }
      for (const d of this.dock) ensureAppEntry(d.app);
      if (this.foregroundApp?.app) ensureAppEntry(this.foregroundApp.app);
    }
    rememberWin(w) { if (w && w.id) { ensureAppEntry(w.app); this.extraWindows.set(w.id, w); } }
    win(id) { return this.windows.find(w => w.id === id) || this.history.get(id) || this.extraWindows.get(id); }
    running(app) { return this.windows.some(w => w.app === app); }
    recentWin(app) { return this.windows.find(w => w.app === app); }
    winTarget(w) { return w; }
    offScreenFallbackRect(app) {
      const dockMatch = app ? this.dock.find(d => d.app === app && d.rect?.w > 0 && d.rect?.h > 0) : null;
      if (dockMatch) return { ...(dockMatch.source || dockMatch.rect) };
      const W = deskEl.offsetWidth || SP_VIEWPORT.width, H = deskEl.offsetHeight || SP_VIEWPORT.height;
      const hr = lastHintRect;
      if (hr && hr.w > 0 && hr.h > 0) {
        return {
          x: clamp(hr.x + hr.w - 14, 16, W - 44),
          y: clamp(hr.y + (hr.h - 28) / 2, 32, H - 44),
          w: 28,
          h: 28
        };
      }
      const pt = ctrl?.pointer || { x: W / 2, y: H / 2 };
      return { x: clamp(pt.x - 14, 16, W - 44), y: clamp(pt.y - 14, 32, H - 44), w: 28, h: 28 };
    }
    iconRect(t) {
      if (!t) return this.offScreenFallbackRect(null);
      if (t.kind === 'win') {
        const live = this.windows.find(w => w.id === t.id);
        if (!t.offScreen && live && Array.isArray(live.visible) && live.visible.length > 0 && live.source?.w > 0 && live.rect?.w > 0 && !live.minimized && !live.hidden && live.onScreen !== false && live.visibleOnDesktop !== false) {
          return live.source || live.rect;
        }
        return this.offScreenFallbackRect(t.app);
      }
      if (t.kind === 'dock') {
        const liveDock = this.dock.find(d => d.id === t.id && d.rect?.w > 0 && d.rect?.h > 0);
        if (!t.offScreen && liveDock) return liveDock.source || liveDock.rect;
        if (t.fromBackgroundList && (t.source || t.rect)) return t.source || t.rect;
        return this.offScreenFallbackRect(t.app);
      }
      return t.source || t.rect || this.offScreenFallbackRect(t.app);
    }
    isDockUnrunning(t) {
      if (!t || t.kind !== 'dock') return false;
      if (typeof t.running === 'boolean') return !t.running;
      return !this.running(t.app) && !this.backgroundApps.some(b => b.app === t.app);
    }
    hit(x, y) {
      const d = this.dock.find(t => inside(t.rect, x, y));
      if (d) return { target: d };
      if (this.dockBounds && inside(this.dockBounds, x, y)) return { none: 'dock-gap' };
      const w = this.windows.find(t => t.visible.some(r => inside(r, x, y)));
      return w ? { target: w } : { none: 'desktop' };
    }
  }

  const desk = new DesktopModel(), deskEl = $('#desk'), fx = new SelectFX($('#fxc'), { w: SP_VIEWPORT.width, h: SP_VIEWPORT.height });
  const view = { version: 'full', mute: false };

  let normalPicker = null, normalAnchor = null, normalFocus = null, normalActivating = false;
  let revivePicker = null, reviveAnchor = null, reviveFocus = null, reviveActivating = false;
  let windowList = null, windowListAnchor = null, windowListFocus = null, windowListData = null;
  let scopeList = null, scopeListAnchor = null, scopeListFocus = null, scopeListData = null;

  const normalMode = () => ctrl?.phase === 'selecting' && ctrl.type === 'normal';
  const reviveMode = () => ctrl?.phase === 'selecting' && ctrl.type === 'revive' && !(snapshot.effectsOnly && !(snapshot.graveEntries && snapshot.graveEntries.length));
  const multiSelectMode = () => ctrl?.phase === 'selecting' && MULTI_TYPES.has(ctrl.type) && !snapshot.effectsOnly && snapshot.intent !== 'ai';

  function isWinOnCurrentDesktop(t) {
    if (!t || t.kind !== 'win' || t.offScreen) return false;
    const live = desk.windows.find(w => w.id === t.id);
    return !!(live && Array.isArray(live.visible) && live.visible.length > 0 && live.source?.w > 0 && live.rect?.w > 0 && !live.minimized && !live.hidden && live.onScreen !== false && live.visibleOnDesktop !== false);
  }
  function isItemOffScreen(t) {
    if (!t) return false;
    if (t.offScreen) return true;
    if (t.kind === 'win') return !isWinOnCurrentDesktop(t);
    if (t.kind === 'dock') return !t.fromBackgroundList && !desk.dock.some(d => d.id === t.id && d.rect?.w > 0);
    return false;
  }
  function countOffScreenSelected() {
    if (!multiSelectMode() || !ctrl?.items?.length) return 0;
    let n = 0;
    for (const it of ctrl.items) if (isItemOffScreen(it.target)) n++;
    return n;
  }
  function captureHintRect() {
    const el = ctrl?.hint?.el;
    if (!el || !el.isConnected) return;
    const r = M.local(el, deskEl);
    if (r.w > 0 && r.h > 0) lastHintRect = r;
  }
  function releaseStripPreviews(panel) {
    if (!panel) return;
    for (const img of panel.querySelectorAll('.strip-preview-img')) {
      img.onload = null;
      img.onerror = null;
      img.removeAttribute('src');
    }
  }

  const selectionKey = (items = ctrl?.items || []) => items.map(i => `${i.target.id}\0${i.target.kind}\0${i.target.app}`).join('\n');
  function getMatchingPrecheck() {
    if (!precheck || !ctrl) return null;
    return precheck.key === selectionKey(ctrl.items) ? precheck.data : null;
  }
  let locating = false, locationFailed = false;
  const needsLocation = () => multiSelectMode() && ctrl.items.some(i => i.target.needsLocation);
  function resetPrecheck() {
    precheck = null; closeFallback = 'minimize'; locating = false; locationFailed = false;
  }

  function positionPanel(panel, anchor) {
    if (!panel || !anchor) return;
    const W = deskEl.offsetWidth || SP_VIEWPORT.width, H = deskEl.offsetHeight || SP_VIEWPORT.height;
    const w = panel.offsetWidth, h = panel.offsetHeight, p = anchor;
    let x = p.x + 16, y = p.y + 18;
    if (x + w > W - 14) x = p.x - w - 16;
    if (y + h > H - 16 && p.y - h - 16 >= 28) y = p.y - h - 16;
    panel.style.left = Math.max(12, Math.min(x, W - w - 12)) + 'px';
    panel.style.top = Math.max(28, Math.min(y, H - h - 16)) + 'px';
  }

  function closePanelNode(panel, instant) {
    if (!panel) return;
    panel.removeAttribute('id');
    panel.setAttribute('aria-hidden', 'true');
    panel.style.pointerEvents = 'none';
    for (const btn of panel.querySelectorAll('button')) {
      btn.disabled = true; btn.tabIndex = -1;
      delete btn.dataset.targetId; delete btn.dataset.app; delete btn.dataset.kind;
    }
    if (instant || M.reduced) { releaseStripPreviews(panel); panel.remove(); return; }
    panel.classList.add('is-closing');
    setTimeout(() => { releaseStripPreviews(panel); panel.remove(); }, M.d(160));
  }

  function createPanelShell({ id, themeClass, ariaLabel, markSvg, title, subtitle, listAria, emptyText, footerHTML, anchor }) {
    const panel = document.createElement('section');
    panel.id = id;
    panel.className = `normal-picker ${themeClass}` + (M.reduced ? ' is-reduced' : '');
    panel.setAttribute('aria-label', ariaLabel);
    panel.innerHTML = `<header class="normal-head"><span class="normal-mark" aria-hidden="true">${markSvg}</span><div class="normal-heading"><strong></strong><span></span></div><span class="normal-count" aria-live="polite"></span></header><div class="normal-list" role="group" aria-label="${listAria}"></div><p class="normal-empty" hidden></p><div class="picker-actions" hidden></div><footer class="normal-foot">${footerHTML}</footer>`;
    panel.querySelector('.normal-heading strong').textContent = title;
    panel.querySelector('.normal-heading > span').textContent = subtitle;
    panel.querySelector('.normal-empty').textContent = emptyText;
    // Prevent click-through and clear desktop hover while pointer is over a transient list.
    panel.addEventListener('pointerdown', e => e.stopPropagation());
    panel.addEventListener('pointermove', e => { e.stopPropagation(); if (fx.hov) fx.hover(null); });
    panel.addEventListener('click', e => e.stopPropagation());
    $('#ui').appendChild(panel);
    positionPanel(panel, anchor);
    return panel;
  }

  function setPanelFocus(panel, buttons, focusId, setFocusId, reveal = false) {
    if (!panel) return;
    const enabled = buttons.filter(b => !b.disabled);
    if (!enabled.length) { setFocusId(null); return; }
    const target = enabled.find(b => (b.dataset.targetId || b.dataset.focusId) === focusId) || enabled[0];
    const nextId = target.dataset.targetId || target.dataset.focusId || null;
    setFocusId(nextId);
    for (const b of buttons) {
      const active = b === target;
      b.classList.toggle('is-current', active);
      b.tabIndex = active ? 0 : -1;
    }
    if (reveal) target.scrollIntoView({ block: 'nearest' });
  }

  function panelActivate(btn, handler) {
    if (btn && !btn.disabled) handler(btn);
  }

  /* ---------- Normal picker (background apps + new windows + unrunning Dock) ---------- */
  const normalEntries = () => {
    const seen = new Set();
    return desk.backgroundApps.filter(t => t.kind === 'dock' && t.id === `dock:${t.app}` && D.APPS[t.app] && !seen.has(t.id) && seen.add(t.id));
  };
  const newWindowEntries = () => {
    const seen = new Set();
    return desk.newWindowApps.filter(t => t.kind === 'newWindow' && t.id === `new:${t.app}` && D.APPS[t.app] && !seen.has(t.id) && seen.add(t.id));
  };
  const normalButtons = () => normalPicker ? [...normalPicker.querySelectorAll('.normal-app, .normal-new-btn')] : [];

  function focusNormal(id, reveal = false) {
    setPanelFocus(normalPicker, normalButtons(), id, v => { normalFocus = v; }, reveal);
  }
  function normalKey(key) {
    if (!normalMode()) return false;
    const btns = normalButtons();
    if (key === 'ArrowUp' || key === 'ArrowDown') {
      const apps = [...(normalPicker?.querySelectorAll('.normal-app') || [])];
      if (apps.length) {
        const current = btns.find(b => b.dataset.targetId === normalFocus);
        const curApp = current?.closest('.normal-row')?.querySelector('.normal-app') || apps[0];
        const idx = apps.indexOf(curApp);
        const next = apps[(Math.max(0, idx) + (key === 'ArrowUp' ? -1 : 1) + apps.length) % apps.length];
        focusNormal(next.dataset.targetId, true);
      }
      return true;
    }
    if (key === 'ArrowLeft' || key === 'ArrowRight') {
      const current = btns.find(b => b.dataset.targetId === normalFocus);
      const row = current?.closest('.normal-row');
      const pair = row ? [...row.querySelectorAll('.normal-app, .normal-new-btn')] : [];
      if (pair.length > 1) {
        const next = pair[(pair.indexOf(current) + (key === 'ArrowLeft' ? -1 : 1) + pair.length) % pair.length];
        focusNormal(next.dataset.targetId, true);
      } else if (btns.length) {
        const idx = btns.indexOf(current);
        focusNormal(btns[(Math.max(0, idx) + (key === 'ArrowLeft' ? -1 : 1) + btns.length) % btns.length].dataset.targetId, true);
      }
      return true;
    }
    if (key === 'Tab') {
      if (btns.length) {
        const idx = btns.findIndex(b => b.dataset.targetId === normalFocus);
        focusNormal(btns[(Math.max(0, idx) + 1) % btns.length].dataset.targetId, true);
      }
      return true;
    }
    if (key === 'Enter' || key === ' ') {
      const btn = btns.find(b => b.dataset.targetId === normalFocus) || btns[0];
      panelActivate(btn, activateNormal);
      return true;
    }
    return false;
  }
  function activateNormal(btn) {
    if (!normalMode() || normalActivating || !normalPicker?.contains(btn)) return;
    const isNew = btn.dataset.kind === 'newWindow';
    const entry = isNew
      ? newWindowEntries().find(t => t.id === btn.dataset.targetId && t.app === btn.dataset.app)
      : normalEntries().find(t => t.id === btn.dataset.targetId && t.app === btn.dataset.app);
    const image = btn.querySelector('img') || btn.closest('.normal-row')?.querySelector('img');
    const geom = sourceFromEl(image);
    if (!entry || !geom) { renderNormalPicker(); return; }
    const target = {
      ...entry,
      ...geom,
      ...(isNew ? { fromNewWindowList: true } : { fromBackgroundList: true })
    };
    normalActivating = true;
    btn.classList.add('is-chosen');
    btn.closest('.normal-row')?.querySelector('.normal-app')?.classList.add('is-chosen');
    ctrl.pointer = { ...geom.icon };
    ctrl.add(target, geom.icon);
    ctrl.launch(isNew ? '新窗口' : '后台应用');
  }
  function closeNormalPicker(instant = false) {
    if (instant) $('#ui').querySelectorAll('.normal-picker.is-normal.is-closing').forEach(el => el.remove());
    const panel = normalPicker;
    normalPicker = null; normalAnchor = null; normalFocus = null; normalActivating = false;
    closePanelNode(panel, instant);
  }
  function renderNormalPicker() {
    if (!normalMode()) { closeNormalPicker(); return; }
    if (normalActivating) return;
    if (!normalPicker) {
      normalAnchor = { ...ctrl.pointer };
      normalPicker = createPanelShell({
        id: 'normal-picker',
        themeClass: 'is-normal',
        ariaLabel: '通常召唤 · 后台应用与新窗口',
        markSvg: window.SPG.normal,
        title: '通常召唤',
        subtitle: '打开后台应用或新窗口',
        listAria: '正在运行的后台应用与新窗口',
        emptyText: '当前没有后台应用',
        footerHTML: '<span><kbd>↑↓</kbd> 选择 <kbd>↵</kbd> 打开</span><span><kbd>Esc</kbd> 退出</span>',
        anchor: normalAnchor
      });
      normalPicker.addEventListener('keydown', e => {
        if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); ctrl.toggle('Esc'); }
        else if (/^[1-8]$/.test(e.key)) { e.preventDefault(); e.stopPropagation(); ctrl.setType(D.ORDER[+e.key - 1]); }
        else if (normalKey(e.key)) { e.preventDefault(); e.stopPropagation(); }
      });
    }
    const bgRows = normalEntries(), nwAll = newWindowEntries();
    const fgNew = nwAll.filter(nw => nw.foreground);
    const bgNewMap = new Map(nwAll.filter(nw => !nw.foreground).map(nw => [nw.app, nw]));
    const total = fgNew.length + bgRows.length;

    const list = normalPicker.querySelector('.normal-list'), empty = normalPicker.querySelector('.normal-empty');
    normalPicker.querySelector('.normal-count').textContent = `${total} 个`;
    empty.hidden = total !== 0; list.hidden = total === 0;

    const existing = new Map([...list.children].map(el => [el.dataset.rowKey, el]));
    let i = 0;

    for (const nw of fgNew) {
      const data = D.APPS[nw.app];
      let rowWrap = existing.get(nw.id);
      let btn = rowWrap?.querySelector('.normal-app');
      if (!rowWrap || !btn) {
        rowWrap = document.createElement('div'); rowWrap.className = 'normal-row'; rowWrap.dataset.rowKey = nw.id;
        btn = document.createElement('button'); btn.type = 'button'; btn.className = 'normal-app normal-new-row';
        btn.dataset.targetId = nw.id; btn.dataset.app = nw.app; btn.dataset.kind = 'newWindow';
        btn.innerHTML = '<img class="normal-app-icon" alt="" draggable="false"><span class="normal-app-name"></span><span class="normal-app-status"></span><span class="normal-open-chevron" aria-hidden="true">›</span>';
        btn.addEventListener('pointermove', () => { if (normalFocus !== btn.dataset.targetId) focusNormal(btn.dataset.targetId); });
        btn.addEventListener('focus', () => { if (normalFocus !== btn.dataset.targetId) focusNormal(btn.dataset.targetId); });
        btn.addEventListener('click', e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0) activateNormal(btn); });
        rowWrap.appendChild(btn);
      }
      const label = nw.title || '新窗口';
      btn.setAttribute('aria-label', `${data.name} ${label}`); btn.title = `${data.name} · ${label}`;
      const icon = btn.querySelector('img'); if (icon.getAttribute('src') !== data.icon) icon.src = data.icon;
      btn.querySelector('.normal-app-name').textContent = data.name;
      btn.querySelector('.normal-app-status').textContent = label;
      if (list.children[i] !== rowWrap) list.insertBefore(rowWrap, list.children[i] || null);
      existing.delete(nw.id); i++;
    }

    for (const target of bgRows) {
      const data = D.APPS[target.app], nw = bgNewMap.get(target.app);
      let rowWrap = existing.get(target.id);
      let btn = rowWrap?.querySelector('.normal-app');
      if (!rowWrap || !btn) {
        rowWrap = document.createElement('div'); rowWrap.className = 'normal-row'; rowWrap.dataset.rowKey = target.id;
        btn = document.createElement('button'); btn.type = 'button'; btn.className = 'normal-app';
        btn.dataset.targetId = target.id; btn.dataset.app = target.app; btn.dataset.kind = 'dock';
        btn.innerHTML = '<img class="normal-app-icon" alt="" draggable="false"><span class="normal-app-name"></span><span class="normal-app-status"></span><span class="normal-open-chevron" aria-hidden="true">›</span>';
        btn.addEventListener('pointermove', () => { if (normalFocus !== btn.dataset.targetId) focusNormal(btn.dataset.targetId); });
        btn.addEventListener('focus', () => { if (normalFocus !== btn.dataset.targetId) focusNormal(btn.dataset.targetId); });
        btn.addEventListener('click', e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0) activateNormal(btn); });
        rowWrap.appendChild(btn);
      }
      btn.setAttribute('aria-label', `打开 ${data.name}`); btn.title = data.name;
      const icon = btn.querySelector('img'); if (icon.getAttribute('src') !== data.icon) icon.src = data.icon;
      btn.querySelector('.normal-app-name').textContent = data.name;
      btn.querySelector('.normal-app-status').textContent = target.hidden ? '已隐藏' : '';

      let newBtn = rowWrap.querySelector('.normal-new-btn');
      if (nw) {
        if (!newBtn) {
          newBtn = document.createElement('button'); newBtn.type = 'button'; newBtn.className = 'normal-new-btn';
          newBtn.textContent = '+ 新窗口';
          newBtn.addEventListener('pointermove', () => { if (normalFocus !== newBtn.dataset.targetId) focusNormal(newBtn.dataset.targetId); });
          newBtn.addEventListener('focus', () => { if (normalFocus !== newBtn.dataset.targetId) focusNormal(newBtn.dataset.targetId); });
          newBtn.addEventListener('click', e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0) activateNormal(newBtn); });
          rowWrap.appendChild(newBtn);
        }
        newBtn.dataset.targetId = nw.id; newBtn.dataset.app = nw.app; newBtn.dataset.kind = 'newWindow';
        newBtn.setAttribute('aria-label', `${data.name} ${nw.title || '新窗口'}`);
        newBtn.title = nw.title || `${data.name} 新窗口`;
      } else {
        newBtn?.remove();
      }

      if (list.children[i] !== rowWrap) list.insertBefore(rowWrap, list.children[i] || null);
      existing.delete(target.id); i++;
    }

    for (const oldRow of existing.values()) oldRow.remove();
    focusNormal(normalFocus);
    positionPanel(normalPicker, normalAnchor);
  }

  /* ---------- Revive picker (graveEntries) ---------- */
  const graveEntries = () => (desk.graveEntries || []).filter(g => g && g.id && D.APPS[g.app]);
  const graveStatusInfo = g => {
    if (g.status === 'recoverable') return { tag: '可恢复', cls: 'is-recoverable', disabled: false };
    if (g.status === 'position') return { tag: '恢复位置', cls: 'is-position', disabled: false };
    if (g.status === 'appOnly') return { tag: '仅打开应用', cls: 'is-appOnly', disabled: !(g.openAppTarget && g.openAppTarget.id && g.openAppTarget.kind === 'graveApp') };
    return { tag: '不可恢复', cls: 'is-unavailable', disabled: true };
  };
  const reviveButtons = () => revivePicker ? [...revivePicker.querySelectorAll('.normal-app')] : [];
  function focusRevive(id, reveal = false) {
    setPanelFocus(revivePicker, reviveButtons(), id, v => { reviveFocus = v; }, reveal);
  }
  function reviveKey(key) {
    if (!reviveMode()) return false;
    const btns = reviveButtons().filter(b => !b.disabled);
    if (['ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'Tab'].includes(key)) {
      if (btns.length) {
        const here = btns.findIndex(b => b.dataset.targetId === reviveFocus);
        const delta = key === 'ArrowUp' || key === 'ArrowLeft' ? -1 : 1;
        focusRevive(btns[(Math.max(0, here) + delta + btns.length) % btns.length].dataset.targetId, true);
      }
      return true;
    }
    if (key === 'Enter' || key === ' ') {
      const btn = btns.find(b => b.dataset.targetId === reviveFocus) || btns[0];
      panelActivate(btn, activateRevive);
      return true;
    }
    return false;
  }
  function activateRevive(btn) {
    if (!reviveMode() || reviveActivating || !revivePicker?.contains(btn) || btn.disabled) return;
    const entry = graveEntries().find(g => g.id === btn.dataset.targetId);
    if (!entry) { renderRevivePicker(); return; }
    const info = graveStatusInfo(entry);
    if (info.disabled) return;
    const geom = sourceFromEl(btn.querySelector('img'));
    if (!geom) return;
    const isAppOnly = entry.status === 'appOnly';
    const target = isAppOnly
      ? { ...entry.openAppTarget, app: entry.openAppTarget.app || entry.app, title: entry.title, ...geom, fromGraveList: true }
      : { ...entry, ...geom, fromGraveList: true };
    reviveActivating = true;
    btn.classList.add('is-chosen');
    ctrl.pointer = { ...geom.icon };
    ctrl.add(target, geom.icon);
    ctrl.launch(isAppOnly ? '仅打开应用' : '苏生');
  }
  function closeRevivePicker(instant = false) {
    if (instant) $('#ui').querySelectorAll('.normal-picker.is-revive.is-closing').forEach(el => el.remove());
    const panel = revivePicker;
    revivePicker = null; reviveAnchor = null; reviveFocus = null; reviveActivating = false;
    closePanelNode(panel, instant);
  }
  function renderRevivePicker() {
    if (!reviveMode()) { closeRevivePicker(); return; }
    if (reviveActivating) return;
    if (!revivePicker) {
      reviveAnchor = { ...ctrl.pointer };
      revivePicker = createPanelShell({
        id: 'grave-picker',
        themeClass: 'is-revive',
        ariaLabel: '苏生召唤 · 最近关闭记录',
        markSvg: window.SPG.revive,
        title: '苏生召唤',
        subtitle: '最近关闭的窗口记录',
        listAria: '最近关闭记录',
        emptyText: '当前没有最近关闭记录',
        footerHTML: '<span><kbd>↑↓</kbd> 选择 <kbd>↵</kbd> 执行</span><span><kbd>Esc</kbd> 退出</span>',
        anchor: reviveAnchor
      });
      revivePicker.querySelector('.normal-mark').classList.add('revive-mark');
      revivePicker.addEventListener('keydown', e => {
        if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); ctrl.toggle('Esc'); }
        else if (/^[1-8]$/.test(e.key)) { e.preventDefault(); e.stopPropagation(); ctrl.setType(D.ORDER[+e.key - 1]); }
        else if (reviveKey(e.key)) { e.preventDefault(); e.stopPropagation(); }
      });
    }
    const entries = graveEntries();
    const list = revivePicker.querySelector('.normal-list'), empty = revivePicker.querySelector('.normal-empty');
    revivePicker.querySelector('.normal-count').textContent = `${entries.length} 条`;
    empty.hidden = entries.length !== 0; list.hidden = entries.length === 0;
    const existing = new Map([...list.children].map(el => [el.dataset.targetId, el]));
    let i = 0;
    for (const g of entries) {
      const data = D.APPS[g.app], st = graveStatusInfo(g);
      let row = existing.get(g.id);
      if (!row) {
        row = document.createElement('button'); row.type = 'button'; row.className = 'normal-app grave-row';
        row.dataset.targetId = g.id; row.dataset.app = g.app;
        row.innerHTML = '<img class="normal-app-icon" alt="" draggable="false"><span class="row-body"><span class="row-top"><span class="row-title"></span><span class="row-tag"></span></span><span class="row-sub"></span></span><span class="normal-open-chevron" aria-hidden="true">›</span>';
        row.addEventListener('pointermove', () => { if (!row.disabled && reviveFocus !== row.dataset.targetId) focusRevive(row.dataset.targetId); });
        row.addEventListener('focus', () => { if (!row.disabled && reviveFocus !== row.dataset.targetId) focusRevive(row.dataset.targetId); });
        row.addEventListener('click', e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0) activateRevive(row); });
      }
      const titleText = g.title || data.name;
      const subText = [data.name, g.detail, g.dateLabel].filter(Boolean).join(' · ');
      row.disabled = st.disabled;
      row.classList.toggle('is-disabled', st.disabled);
      row.setAttribute('aria-disabled', String(st.disabled));
      row.setAttribute('aria-label', `${titleText} · ${st.tag}`);
      row.title = subText ? `${titleText}（${subText}）` : titleText;
      const icon = row.querySelector('img'); if (icon.getAttribute('src') !== data.icon) icon.src = data.icon;
      row.querySelector('.row-title').textContent = titleText;
      const tagEl = row.querySelector('.row-tag'); tagEl.textContent = st.tag; tagEl.className = `row-tag ${st.cls}`;
      row.querySelector('.row-sub').textContent = subText;
      row.querySelector('.normal-open-chevron').style.visibility = st.disabled ? 'hidden' : '';
      if (list.children[i] !== row) list.insertBefore(row, list.children[i] || null);
      existing.delete(g.id); i++;
    }
    for (const oldRow of existing.values()) oldRow.remove();
    focusRevive(reviveFocus);
    positionPanel(revivePicker, reviveAnchor);
  }

  /* ---------- Target resolution (real desktop visible geometry first, list iconRect fallback for invisible) ---------- */
  function resolveWindowTarget(row, imgEl, markScope = false) {
    ensureAppEntry(row?.app);
    const desktopWin = desk.windows.find(w => w.id === row.id);
    if (desktopWin && desktopWin.visible?.length > 0 && desktopWin.source?.w > 0 && desktopWin.rect?.w > 0) {
      return { ...desktopWin, risk: row.risk || desktopWin.risk };
    }
    const visibleSelf = !row.minimized && !row.hidden && row.onScreen !== false && row.visibleOnDesktop === true && row.source?.w > 0 && row.rect?.w > 0;
    if (visibleSelf) {
      return { ...row, kind: 'win', icon: row.icon || centerOf(row.source), visible: row.visible || [row.rect] };
    }
    const geom = sourceFromEl(imgEl) || (() => {
      const fallback = desk.offScreenFallbackRect(row.app);
      return { source: { ...fallback }, rect: { ...fallback }, icon: centerOf(fallback) };
    })();
    return {
      ...row,
      kind: 'win',
      ...geom,
      visible: [],
      offScreen: true,
      fromWindowList: true,
      ...(markScope ? { fromScopeList: true } : {})
    };
  }

  /* ---------- Multi-select Dock window strip & Tribute other-windows list ---------- */
  const windowListButtons = () => windowList
    ? [
        ...windowList.querySelectorAll('.strip-card, .normal-app'),
        ...windowList.querySelectorAll('.strip-head-btn, .picker-action-btn')
      ]
    : [];

  function focusWindowList(id, reveal = false) {
    if (!windowList) return;
    const buttons = windowListButtons();
    const enabled = buttons.filter(b => !b.disabled);
    if (!enabled.length) { windowListFocus = null; return; }
    const target = enabled.find(b => (b.dataset.targetId || b.dataset.focusId) === id) || enabled[0];
    windowListFocus = target.dataset.targetId || target.dataset.focusId || null;
    for (const b of buttons) {
      const active = b === target;
      b.classList.toggle('is-current', active);
      b.tabIndex = active ? 0 : -1;
    }
    if (reveal) {
      target.scrollIntoView({ behavior: M.reduced ? 'auto' : 'smooth', inline: 'nearest', block: 'nearest' });
      if (windowListData?.isStrip) scheduleVisiblePreviews();
    }
  }

  function closeWindowList(instant = false) {
    if (windowListData?.isStrip && windowListData.request != null) {
      post({ action: 'close-window-list', session, request: windowListData.request });
    }
    if (previewScrollTimer) { clearTimeout(previewScrollTimer); previewScrollTimer = null; }
    pendingWindowListReq = null;
    if (windowListData) {
      windowListData.previewCards?.clear();
      windowListData.requestedPreviewIds?.clear();
      windowListData.loadedPreviewIds?.clear();
    }
    if (instant) {
      $('#ui').querySelectorAll('#window-list-picker.is-closing, .normal-picker.is-tribute.is-closing, .window-strip.is-closing').forEach(el => {
        releaseStripPreviews(el);
        el.remove();
      });
    }
    const panel = windowList;
    windowList = null; windowListAnchor = null; windowListFocus = null; windowListData = null;
    closePanelNode(panel, instant);
  }

  function requestWindowList(app, anchor, opts = {}) {
    if (ctrl.phase !== 'selecting' || !multiSelectMode() || isTransitioning) return;
    const req = ++windowListReqSeq;
    pendingWindowListReq = {
      request: req,
      app: app ?? null,
      type: ctrl.type,
      anchor: anchor ? { ...anchor } : { ...ctrl.pointer },
      dockRect: opts.dockRect ? { ...opts.dockRect } : null,
      fromShortcut: !!opts.fromShortcut
    };
    post({
      action: 'request-window-list',
      session,
      app: app ?? null,
      type: ctrl.type,
      request: req
    });
  }

  function openShortcutWindowStrip() {
    if (!multiSelectMode() || isTransitioning) return;
    const h = desk.hit(ctrl.pointer.x, ctrl.pointer.y);
    let app = null;
    if (h.target?.kind === 'win') app = h.target.app;
    else if (h.target?.kind === 'dock' && (ctrl.type === 'tribute' || !desk.isDockUnrunning(h.target))) app = h.target.app;
    else app = snapshot.foregroundApp?.app || desk.foregroundApp?.app || null;
    if (!app) return;
    if (windowList && windowListData?.isStrip && windowListData.app === app) {
      closeWindowList();
      return;
    }
    const dockTarget = desk.dock.find(d => d.app === app);
    const anchor = dockTarget ? centerOf(dockTarget.rect) : { ...ctrl.pointer };
    requestWindowList(app, anchor, { dockRect: dockTarget?.rect || null, fromShortcut: true });
  }

  function keepHintClearOfWindowList() {
    if (!windowList || !ctrl?.hint?.el) return;
    const W = deskEl.offsetWidth || SP_VIEWPORT.width, H = deskEl.offsetHeight || SP_VIEWPORT.height;
    const pr = M.local(windowList, deskEl);
    const hr = M.local(ctrl.hint.el, deskEl);
    if (!(pr.w > 0 && pr.h > 0 && hr.w > 0 && hr.h > 0)) return;
    const overlaps = hr.x < pr.x + pr.w + 8 && hr.x + hr.w > pr.x - 8 && hr.y < pr.y + pr.h + 8 && hr.y + hr.h > pr.y - 8;
    if (!overlaps) return;
    const aboveY = pr.y - hr.h - 10;
    const belowY = pr.y + pr.h + 10;
    const targetY = aboveY >= 30 ? aboveY : (belowY + hr.h <= H - 14 ? belowY : clamp(aboveY, 30, H - hr.h - 14));
    const targetX = clamp(pr.x + (pr.w - hr.w) / 2, 12, W - hr.w - 12);
    ctrl.hint.x = targetX;
    ctrl.hint.y = targetY;
    ctrl.hint.el.style.transform = `translate(${targetX}px,${targetY}px)`;
    captureHintRect();
  }

  function positionWindowStrip(panel, anchor, dockRect) {
    if (!panel) return;
    const W = deskEl.offsetWidth || SP_VIEWPORT.width, H = deskEl.offsetHeight || SP_VIEWPORT.height;
    const w = panel.offsetWidth, h = panel.offsetHeight;
    const db = desk.dockBounds;
    const p = anchor || ctrl.pointer || { x: W / 2, y: H / 2 };
    let x, y;
    if (db && db.w > 0 && db.h > 0) {
      if (db.w > db.h && db.y > H * 0.5) {
        // Bottom Dock
        const cx = dockRect ? dockRect.x + dockRect.w / 2 : p.x;
        x = cx - w / 2;
        y = db.y - h - 12;
      } else if (db.h >= db.w && db.x < W * 0.5) {
        // Left Dock
        const cy = dockRect ? dockRect.y + dockRect.h / 2 : p.y;
        x = db.x + db.w + 12;
        y = cy - h / 2;
      } else if (db.h >= db.w && db.x >= W * 0.5) {
        // Right Dock
        const cy = dockRect ? dockRect.y + dockRect.h / 2 : p.y;
        x = db.x - w - 12;
        y = cy - h / 2;
      } else {
        x = p.x - w / 2;
        y = p.y + 20;
      }
    } else {
      // Fullscreen / hidden Dock: position near pointer with comfortable vertical flip.
      x = p.x - w / 2;
      y = p.y + 22;
      if (y + h > H - 16 && p.y - h - 18 >= 30) y = p.y - h - 18;
    }
    panel.style.left = clamp(Math.round(x), 12, Math.max(12, W - w - 12)) + 'px';
    panel.style.top = clamp(Math.round(y), 30, Math.max(30, H - h - 14)) + 'px';
    keepHintClearOfWindowList();
  }

  function requestVisiblePreviews() {
    if (!windowList || !windowListData || !windowListData.isStrip) return;
    if (ctrl.phase !== 'selecting' || windowListData.type !== ctrl.type) return;
    if (windowListData.previewAccess !== 'enabled' || !windowListData.app || windowListData.request == null) return;
    const rail = windowList.querySelector('.strip-rail');
    if (!rail) return;
    const railRect = rail.getBoundingClientRect();
    const hasLayout = railRect.width > 0;
    const toRequest = [];
    for (const card of rail.querySelectorAll('.strip-card')) {
      const id = card.dataset.targetId;
      if (!id || windowListData.requestedPreviewIds.has(id) || windowListData.loadedPreviewIds.has(id)) continue;
      if (hasLayout) {
        const cr = card.getBoundingClientRect();
        if (cr.right < railRect.left - 48 || cr.left > railRect.right + 48) continue;
      } else if (toRequest.length >= 8) {
        break;
      }
      toRequest.push(id);
    }
    if (!toRequest.length) return;
    for (let i = 0; i < toRequest.length; i += 8) {
      const batch = toRequest.slice(i, i + 8);
      for (const id of batch) windowListData.requestedPreviewIds.add(id);
      post({
        action: 'request-previews',
        session,
        app: windowListData.app,
        type: ctrl.type,
        request: windowListData.request,
        ids: batch
      });
    }
  }

  function scheduleVisiblePreviews() {
    if (previewScrollTimer) clearTimeout(previewScrollTimer);
    previewScrollTimer = setTimeout(() => {
      previewScrollTimer = null;
      requestVisiblePreviews();
    }, 48);
  }

  function toggleWindowRow(rowData, rowEl) {
    if (!rowData || ctrl.phase !== 'selecting' || !multiSelectMode()) return;
    const imgEl = rowEl?.querySelector('.strip-fallback-icon, .normal-app-icon, img') || rowEl;
    const geom = sourceFromEl(imgEl);
    if (ctrl.has(rowData.id)) {
      ctrl.remove(rowData.id, geom?.icon || ctrl.pointer);
      if (rowEl && !M.reduced) M.press(rowEl);
      keepHintClearOfWindowList();
      return;
    }
    const target = resolveWindowTarget(rowData, imgEl, false);
    if (!target) return;
    desk.rememberWin(rowData);
    const clickPt = (target.kind === 'win' && isWinOnCurrentDesktop(target) && target.icon)
      ? target.icon
      : (geom?.icon || ctrl.pointer);
    ctrl.add(target, clickPt);
    if (rowEl && !M.reduced) {
      M.press(rowEl);
      const badge = rowEl.querySelector('.strip-check, .row-check');
      if (badge) M.pop(badge, 0.72);
    }
    keepHintClearOfWindowList();
  }

  function selectAllWindowRows() {
    if (!windowList || !windowListData || ctrl.phase !== 'selecting' || ctrl.type !== 'tribute') return;
    const rowNodes = [...windowList.querySelectorAll('.tribute-win-row, .strip-card')];
    for (const r of windowListData.rows) {
      if (ctrl.has(r.id)) continue;
      const rowEl = rowNodes.find(el => el.dataset.targetId === r.id);
      const target = resolveWindowTarget(r, rowEl?.querySelector('.strip-fallback-icon, .normal-app-icon, img') || rowEl, false);
      if (target) ctrl.add(target, target.icon || ctrl.pointer);
    }
    keepHintClearOfWindowList();
  }

  function syncWindowList() {
    if (!windowList || !windowListData) return;
    const orderMap = new Map();
    ctrl.items.forEach((it, idx) => orderMap.set(it.target.id, idx + 1));
    let selectedInList = 0;
    for (const row of windowList.querySelectorAll('.tribute-win-row, .strip-card')) {
      const id = row.dataset.targetId;
      const order = orderMap.get(id);
      const selected = order != null;
      if (selected) selectedInList++;
      row.classList.toggle('is-selected', selected);
      row.setAttribute('aria-pressed', String(selected));
      const orderEl = row.querySelector('.strip-check');
      if (orderEl) orderEl.textContent = selected ? String(order) : '';
    }
    if (windowListData.isStrip) {
      const countEl = windowList.querySelector('.strip-count');
      if (countEl) {
        const total = windowListData.rows.length;
        countEl.textContent = selectedInList > 0 ? `已选 ${selectedInList} / ${total}` : `${total} 个窗口`;
      }
    }
  }

  function windowListKey(key) {
    if (!windowList) return false;
    if (key === 'Enter') return false; // Never swallow Enter; caller launches directly.
    const btns = windowListButtons().filter(b => !b.disabled);
    if (['ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'Tab'].includes(key)) {
      if (btns.length) {
        const here = btns.findIndex(b => (b.dataset.targetId || b.dataset.focusId) === windowListFocus);
        const delta = key === 'ArrowUp' || key === 'ArrowLeft' ? -1 : 1;
        const next = btns[(Math.max(0, here) + delta + btns.length) % btns.length];
        focusWindowList(next.dataset.targetId || next.dataset.focusId, true);
      }
      return true;
    }
    if (key === ' ' || key === 'Space') {
      const btn = btns.find(b => (b.dataset.targetId || b.dataset.focusId) === windowListFocus) || btns[0];
      if (btn) btn.click();
      return true;
    }
    return false;
  }

  function buildStripBadges(row) {
    const list = [];
    if (row.fullScreen) list.push({ text: '全屏', cls: 'is-fullscreen' });
    if (row.minimized) list.push({ text: '最小化', cls: 'is-minimized' });
    else if (row.hidden) list.push({ text: '已隐藏', cls: 'is-hidden' });
    else if (row.onScreen === false) list.push({ text: '其他桌面', cls: 'is-other-space' });
    else if (row.visibleOnDesktop === false) list.push({ text: '被遮挡', cls: 'is-hidden' });
    if (ctrl.type === 'tribute') {
      if (row.risk === 'blocked') list.push({ text: '无法关闭', cls: 'is-blocked' });
      else if (row.risk === 'fallback') list.push({ text: '无法恢复', cls: 'is-fallback' });
    }
    return list;
  }

  function openWindowStrip(p, meta = {}) {
    closeScopeList(true);
    const rows = Array.isArray(p.rows) ? p.rows.filter(r => r && r.kind === 'win' && r.id) : [];
    const appId = p.app;
    ensureAppEntry(appId);
    const appInfo = D.APPS[appId] || { name: appId, icon: '' };
    const sameStrip = !!(windowList && windowListData?.isStrip && windowListData.app === appId && windowListData.type === ctrl.type);
    const prevFocus = sameStrip ? windowListFocus : null;
    if (windowList) closeWindowList(true);

    const dockTarget = desk.dock.find(d => d.app === appId);
    const dockRect = meta.dockRect || dockTarget?.rect || null;
    windowListAnchor = meta.anchor ? { ...meta.anchor } : (dockRect ? centerOf(dockRect) : { ...ctrl.pointer });

    const previewCards = new Map();
    windowListData = {
      ...p,
      app: appId,
      type: ctrl.type,
      rows,
      isStrip: true,
      dockRect,
      previewAccess: p.previewAccess || 'unsupported',
      previewCards,
      requestedPreviewIds: new Set(),
      loadedPreviewIds: new Set()
    };

    const panel = document.createElement('section');
    panel.id = 'window-list-picker';
    panel.dataset.t = ctrl.type;
    panel.className = `window-strip is-${ctrl.type}` + (M.reduced ? ' is-reduced' : '');
    panel.setAttribute('aria-label', `${appInfo.name} 窗口缩略图带`);
    panel.addEventListener('pointerdown', e => e.stopPropagation());
    panel.addEventListener('pointermove', e => { e.stopPropagation(); if (fx.hov) fx.hover(null); });
    panel.addEventListener('click', e => e.stopPropagation());
    panel.addEventListener('keydown', e => {
      if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); closeWindowList(); }
      else if (e.key === 'Enter') { e.preventDefault(); e.stopPropagation(); ctrl.launch('Enter'); }
      else if ((e.key === 'w' || e.key === 'W') && multiSelectMode()) { e.preventDefault(); e.stopPropagation(); openShortcutWindowStrip(); }
      else if (/^[1-8]$/.test(e.key)) { e.preventDefault(); e.stopPropagation(); ctrl.setType(D.ORDER[+e.key - 1]); }
      else if (windowListKey(e.key)) { e.preventDefault(); e.stopPropagation(); }
    });

    // Header
    const head = document.createElement('header');
    head.className = 'strip-head';
    const appWrap = document.createElement('div');
    appWrap.className = 'strip-app';
    if (appInfo.icon) {
      const appIcon = document.createElement('img');
      appIcon.className = 'strip-app-icon';
      appIcon.alt = '';
      appIcon.draggable = false;
      appIcon.src = appInfo.icon;
      appWrap.appendChild(appIcon);
    }
    const appNameEl = document.createElement('strong');
    appNameEl.className = 'strip-app-name';
    appNameEl.textContent = appInfo.name;
    appWrap.appendChild(appNameEl);

    const countEl = document.createElement('span');
    countEl.className = 'strip-count';
    countEl.setAttribute('aria-live', 'polite');
    countEl.textContent = `${rows.length} 个窗口`;
    appWrap.appendChild(countEl);
    head.appendChild(appWrap);

    const headActions = document.createElement('div');
    headActions.className = 'strip-head-actions';
    if (p.previewAccess === 'off') {
      const previewBtn = document.createElement('button');
      previewBtn.type = 'button';
      previewBtn.className = 'strip-head-btn strip-preview-btn';
      previewBtn.dataset.focusId = '__preview_access__';
      previewBtn.textContent = '开启预览';
      previewBtn.title = '申请录屏权限以显示窗口缩略图预览';
      previewBtn.addEventListener('pointermove', () => { if (windowListFocus !== previewBtn.dataset.focusId) focusWindowList(previewBtn.dataset.focusId); });
      previewBtn.addEventListener('focus', () => { if (windowListFocus !== previewBtn.dataset.focusId) focusWindowList(previewBtn.dataset.focusId); });
      previewBtn.addEventListener('click', e => {
        e.preventDefault(); e.stopPropagation();
        if (e.button === 0) post({ action: 'request-preview-access', session });
      });
      headActions.appendChild(previewBtn);
    }
    if (ctrl.type === 'tribute' && rows.length > 0) {
      const allBtn = document.createElement('button');
      allBtn.type = 'button';
      allBtn.className = 'strip-head-btn';
      allBtn.dataset.focusId = '__all__';
      allBtn.textContent = `全选 ${rows.length}`;
      allBtn.addEventListener('pointermove', () => { if (windowListFocus !== allBtn.dataset.focusId) focusWindowList(allBtn.dataset.focusId); });
      allBtn.addEventListener('focus', () => { if (windowListFocus !== allBtn.dataset.focusId) focusWindowList(allBtn.dataset.focusId); });
      allBtn.addEventListener('click', e => {
        e.preventDefault(); e.stopPropagation();
        if (e.button === 0) selectAllWindowRows();
      });
      headActions.appendChild(allBtn);
    }
    if (headActions.childElementCount > 0) head.appendChild(headActions);
    panel.appendChild(head);

    // Rail or empty state
    if (rows.length > 0) {
      const rail = document.createElement('div');
      rail.className = 'strip-rail';
      rail.setAttribute('role', 'group');
      rail.setAttribute('aria-label', `${appInfo.name} 可选窗口`);
      rail.addEventListener('wheel', e => {
        if (Math.abs(e.deltaY) > Math.abs(e.deltaX) && rail.scrollWidth > rail.clientWidth) {
          e.preventDefault();
          rail.scrollLeft += e.deltaY;
        }
      }, { passive: false });
      rail.addEventListener('scroll', () => scheduleVisiblePreviews(), { passive: true });

      for (const r of rows) {
        ensureAppEntry(r.app);
        const rowApp = D.APPS[r.app] || appInfo;
        const card = document.createElement('button');
        card.type = 'button';
        card.className = 'strip-card';
        card.dataset.targetId = r.id;
        card.dataset.app = r.app;

        const thumb = document.createElement('div');
        thumb.className = 'strip-thumb';

        const fallbackIcon = document.createElement('img');
        fallbackIcon.className = 'strip-fallback-icon';
        fallbackIcon.alt = '';
        fallbackIcon.draggable = false;
        fallbackIcon.src = rowApp.icon || appInfo.icon || '';
        thumb.appendChild(fallbackIcon);

        const previewImg = document.createElement('img');
        previewImg.className = 'strip-preview-img';
        previewImg.alt = '';
        previewImg.draggable = false;
        thumb.appendChild(previewImg);

        const badgeList = buildStripBadges(r);
        if (badgeList.length > 0) {
          const badgesWrap = document.createElement('span');
          badgesWrap.className = 'strip-badges';
          for (const b of badgeList) {
            const pill = document.createElement('span');
            pill.className = `strip-badge ${b.cls}`;
            pill.textContent = b.text;
            badgesWrap.appendChild(pill);
          }
          thumb.appendChild(badgesWrap);
        }

        const check = document.createElement('span');
        check.className = 'strip-check';
        check.setAttribute('aria-hidden', 'true');
        thumb.appendChild(check);

        const titleEl = document.createElement('span');
        titleEl.className = 'strip-title';
        const titleText = r.title || rowApp.name || appInfo.name;
        // Preserve the part that distinguishes long document and tab names.
        const label = Array.from(titleText.replace(/ - Google Chrome$/, ''));
        const start = document.createElement('span'), end = document.createElement('span');
        start.className = 'prefix'; end.className = 'suffix';
        const split = Math.max(0, label.length - 7);
        start.textContent = label.slice(0, split).join('');
        end.textContent = label.slice(split).join('');
        titleEl.append(start, end);

        card.append(thumb, titleEl);
        const statusDesc = badgeList.map(b => b.text).join(' · ') || '当前桌面';
        card.title = `${titleText}（${statusDesc}）`;
        card.setAttribute('aria-label', `${titleText} · ${statusDesc}`);

        card.addEventListener('pointermove', () => { if (windowListFocus !== card.dataset.targetId) focusWindowList(card.dataset.targetId); });
        card.addEventListener('focus', () => { if (windowListFocus !== card.dataset.targetId) focusWindowList(card.dataset.targetId); });
        card.addEventListener('click', e => {
          e.preventDefault(); e.stopPropagation();
          if (e.button === 0) toggleWindowRow(r, card);
        });

        previewCards.set(r.id, { cardEl: card, imgEl: previewImg });
        rail.appendChild(card);
      }
      panel.appendChild(rail);
    } else {
      const empty = document.createElement('p');
      empty.className = 'strip-empty';
      empty.textContent = p.detail || '当前没有可选窗口';
      panel.appendChild(empty);
    }

    // Footer
    const foot = document.createElement('footer');
    foot.className = 'strip-foot';
    const footLeft = document.createElement('span');
    footLeft.innerHTML = '<kbd>←→</kbd> 浏览 <kbd>Space</kbd> 选择 <kbd>↵</kbd> 发动';
    const footRight = document.createElement('span');
    footRight.innerHTML = '<kbd>Esc</kbd> 收起';
    foot.append(footLeft, footRight);
    panel.appendChild(foot);

    $('#ui').appendChild(panel);
    windowList = panel;

    syncWindowList();
    focusWindowList(prevFocus || rows[0]?.id || null);
    positionWindowStrip(windowList, windowListAnchor, dockRect);
    if (windowListData.previewAccess === 'enabled' && rows.length > 0) {
      requestAnimationFrame(() => requestVisiblePreviews());
    }
  }

  function openWindowList(p, meta = {}) {
    if (p.app) { openWindowStrip(p, meta); return; }
    closeScopeList(true);
    if (windowList && windowListData?.isStrip) closeWindowList(true);
    const rows = Array.isArray(p.rows) ? p.rows.filter(r => r && r.kind === 'win' && r.id) : [];
    const sameTarget = windowListData && !windowListData.isStrip && windowListData.app === null;
    windowListData = { ...p, app: null, type: ctrl.type, rows, isStrip: false };
    if (!windowList) {
      windowListAnchor = meta.anchor ? { ...meta.anchor } : { ...ctrl.pointer };
      windowList = createPanelShell({
        id: 'window-list-picker',
        themeClass: 'is-tribute',
        ariaLabel: '上级 · 选择要关闭的窗口',
        markSvg: window.SPG.tribute,
        title: '其他窗口',
        subtitle: p.detail || '点选要关闭的窗口',
        listAria: '可选窗口列表',
        emptyText: '当前没有可选窗口',
        footerHTML: '<span><kbd>↑↓</kbd> 浏览 <kbd>Space</kbd> 勾选 <kbd>↵</kbd> 发动</span><span><kbd>Esc</kbd> 收起</span>',
        anchor: windowListAnchor
      });
      windowList.addEventListener('keydown', e => {
        if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); closeWindowList(); }
        else if (e.key === 'Enter') { e.preventDefault(); e.stopPropagation(); ctrl.launch('Enter'); }
        else if ((e.key === 'w' || e.key === 'W') && multiSelectMode()) { e.preventDefault(); e.stopPropagation(); openShortcutWindowStrip(); }
        else if (/^[1-8]$/.test(e.key)) { e.preventDefault(); e.stopPropagation(); ctrl.setType(D.ORDER[+e.key - 1]); }
        else if (windowListKey(e.key)) { e.preventDefault(); e.stopPropagation(); }
      });
    } else {
      if (!sameTarget) windowListAnchor = meta.anchor ? { ...meta.anchor } : { ...ctrl.pointer };
      windowList.querySelector('.normal-heading strong').textContent = '其他窗口';
      windowList.querySelector('.normal-heading > span').textContent = p.detail || '点选要关闭的窗口';
    }
    const list = windowList.querySelector('.normal-list'), empty = windowList.querySelector('.normal-empty');
    const actions = windowList.querySelector('.picker-actions');
    windowList.querySelector('.normal-count').textContent = `${rows.length} 个`;
    empty.hidden = rows.length !== 0; list.hidden = rows.length === 0;
    list.replaceChildren();
    for (const r of rows) {
      ensureAppEntry(r.app);
      const appInfo = D.APPS[r.app] || { name: r.app, icon: '' };
      const btn = document.createElement('button');
      btn.type = 'button'; btn.className = 'normal-app tribute-win-row';
      btn.dataset.targetId = r.id; btn.dataset.app = r.app;
      const statusParts = [];
      if (r.fullScreen) statusParts.push('全屏');
      if (r.minimized) statusParts.push('已最小化');
      else if (r.hidden) statusParts.push('已隐藏');
      else if (r.onScreen === false || r.visibleOnDesktop === false) statusParts.push('其他桌面');
      else if (!r.fullScreen) statusParts.push('当前桌面');
      const subText = [appInfo.name, statusParts.join(' · ')].filter(Boolean).join(' · ');
      const riskTag = r.risk === 'blocked' ? { text: '无法自动关闭', cls: 'is-blocked' }
        : r.risk === 'fallback' ? { text: '无法自动恢复', cls: 'is-fallback' } : null;
      btn.innerHTML = `<img class="normal-app-icon" alt="" draggable="false"><span class="row-body"><span class="row-top"><span class="row-title"></span>${riskTag ? `<span class="row-tag ${riskTag.cls}"></span>` : ''}</span><span class="row-sub"></span></span><span class="row-check" aria-hidden="true">✓</span>`;
      btn.querySelector('img').src = appInfo.icon || '';
      btn.querySelector('.row-title').textContent = r.title || appInfo.name;
      if (riskTag) btn.querySelector('.row-tag').textContent = riskTag.text;
      btn.querySelector('.row-sub').textContent = subText;
      btn.addEventListener('pointermove', () => { if (windowListFocus !== btn.dataset.targetId) focusWindowList(btn.dataset.targetId); });
      btn.addEventListener('focus', () => { if (windowListFocus !== btn.dataset.targetId) focusWindowList(btn.dataset.targetId); });
      btn.addEventListener('click', e => {
        e.preventDefault(); e.stopPropagation();
        if (e.button === 0) toggleWindowRow(r, btn);
      });
      list.appendChild(btn);
    }

    actions.hidden = false;
    actions.replaceChildren();
    const allBtn = document.createElement('button');
    allBtn.type = 'button'; allBtn.className = 'picker-action-btn'; allBtn.dataset.focusId = '__all__';
    allBtn.textContent = `选中全部 ${rows.length} 个`;
    allBtn.disabled = rows.length === 0;
    allBtn.addEventListener('click', e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0) selectAllWindowRows(); });
    const doneBtn = document.createElement('button');
    doneBtn.type = 'button'; doneBtn.className = 'picker-action-btn is-primary'; doneBtn.dataset.focusId = '__done__';
    doneBtn.textContent = '完成';
    doneBtn.addEventListener('click', e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0) closeWindowList(); });
    actions.append(allBtn, doneBtn);

    syncWindowList();
    focusWindowList(windowListFocus);
    positionPanel(windowList, windowListAnchor);
    keepHintClearOfWindowList();
  }

  /* ---------- Fusion expand scope list ---------- */
  const scopeListButtons = () => scopeList ? [...scopeList.querySelectorAll('.picker-action-btn')] : [];
  function focusScopeList(id) {
    setPanelFocus(scopeList, scopeListButtons(), id, v => { scopeListFocus = v; }, false);
  }
  function closeScopeList(instant = false) {
    if (instant) $('#ui').querySelectorAll('#fusion-scope-picker.is-closing, .normal-picker.is-fusion.is-closing').forEach(el => el.remove());
    const panel = scopeList;
    scopeList = null; scopeListAnchor = null; scopeListFocus = null; scopeListData = null;
    closePanelNode(panel, instant);
  }
  function selectAllScopeRows() {
    if (!scopeList || !scopeListData || ctrl.phase !== 'selecting' || ctrl.type !== 'fusion') return;
    const scope = Array.isArray(scopeListData.scope) ? scopeListData.scope : [];
    // A Dock entry can be the user's initial intent, but never a second
    // material once the exact native window range has been confirmed.
    const ids = new Set(scope.map(s => s.id));
    for (const item of ctrl.items.slice()) {
      if (!ids.has(item.target.id) || item.target.kind !== 'win') ctrl.remove(item.target.id, ctrl.pointer);
    }
    for (const s of scope) {
      desk.rememberWin(s);
      if (ctrl.has(s.id)) continue;
      const rowEl = [...scopeList.querySelectorAll('.scope-row')].find(el => el.dataset.targetId === s.id);
      const target = resolveWindowTarget(s, rowEl?.querySelector('img'), true);
      if (target) ctrl.add(target, target.icon || ctrl.pointer);
    }
    closeScopeList();
  }
  function syncScopeList() {
    if (!scopeList || !scopeListData) return;
    for (const row of scopeList.querySelectorAll('.scope-row')) {
      const selected = ctrl.has(row.dataset.targetId);
      const tag = row.querySelector('.row-tag');
      if (tag) {
        tag.textContent = selected ? '当前已选' : '额外纳入';
        tag.className = `row-tag ${selected ? 'is-current' : 'is-extra'}`;
      }
    }
  }
  function scopeListKey(key) {
    if (!scopeList) return false;
    const btns = scopeListButtons().filter(b => !b.disabled);
    if (['ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'Tab'].includes(key)) {
      if (btns.length) {
        const here = btns.findIndex(b => b.dataset.focusId === scopeListFocus);
        const delta = key === 'ArrowUp' || key === 'ArrowLeft' ? -1 : 1;
        focusScopeList(btns[(Math.max(0, here) + delta + btns.length) % btns.length].dataset.focusId);
      }
      return true;
    }
    if (key === 'Enter' || key === ' ') {
      const btn = btns.find(b => b.dataset.focusId === scopeListFocus) || btns[0];
      if (btn) btn.click();
      return true;
    }
    return false;
  }
  function openScopeList(fusionData) {
    closeWindowList(true);
    const scope = Array.isArray(fusionData?.scope) ? fusionData.scope.filter(s => s && s.id) : [];
    const scopeCount = fusionData?.scopeCount || scope.length;
    scopeListData = { ...fusionData, scope, scopeCount };
    for (const s of scope) desk.rememberWin(s);
    if (!scopeList) {
      scopeListAnchor = { ...ctrl.pointer };
      scopeList = createPanelShell({
        id: 'fusion-scope-picker',
        themeClass: 'is-fusion',
        ariaLabel: '融合 · 合并完整范围',
        markSvg: window.SPG.fusion,
        title: `合并完整 ${scopeCount} 个`,
        subtitle: fusionData?.detail || '确认合并范围后按 Enter 提交',
        listAria: '完整合并窗口范围',
        emptyText: '没有可合并的关联窗口',
        footerHTML: '<span>选中后按 <kbd>↵</kbd> 提交</span><span><kbd>Esc</kbd> 关闭列表</span>',
        anchor: scopeListAnchor
      });
      scopeList.addEventListener('keydown', e => {
        if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); closeScopeList(); }
        else if (/^[1-8]$/.test(e.key)) { e.preventDefault(); e.stopPropagation(); ctrl.setType(D.ORDER[+e.key - 1]); }
        else if (scopeListKey(e.key)) { e.preventDefault(); e.stopPropagation(); }
      });
    } else {
      scopeList.querySelector('.normal-heading strong').textContent = `合并完整 ${scopeCount} 个`;
      scopeList.querySelector('.normal-heading > span').textContent = fusionData?.detail || '确认合并范围后按 Enter 提交';
    }
    const list = scopeList.querySelector('.normal-list'), empty = scopeList.querySelector('.normal-empty');
    const actions = scopeList.querySelector('.picker-actions');
    scopeList.querySelector('.normal-count').textContent = `${scopeCount} 个`;
    empty.hidden = scope.length !== 0; list.hidden = scope.length === 0;
    list.replaceChildren();
    for (const s of scope) {
      const appInfo = D.APPS[s.app] || { name: s.app, icon: '' };
      const row = document.createElement('div');
      row.className = 'normal-app scope-row';
      row.dataset.targetId = s.id; row.dataset.app = s.app;
      const statusText = s.minimized ? '已最小化' : s.hidden ? '已隐藏' : s.visibleOnDesktop === false ? '未在桌面显示' : '当前桌面';
      const subText = [appInfo.name, statusText].filter(Boolean).join(' · ');
      row.innerHTML = '<img class="normal-app-icon" alt="" draggable="false"><span class="row-body"><span class="row-top"><span class="row-title"></span><span class="row-tag"></span></span><span class="row-sub"></span></span>';
      row.querySelector('img').src = appInfo.icon || '';
      row.querySelector('.row-title').textContent = s.title || appInfo.name;
      row.querySelector('.row-sub').textContent = subText;
      list.appendChild(row);
    }

    actions.hidden = false;
    actions.replaceChildren();
    const cancelBtn = document.createElement('button');
    cancelBtn.type = 'button'; cancelBtn.className = 'picker-action-btn'; cancelBtn.dataset.focusId = '__cancel__';
    cancelBtn.textContent = '取消';
    cancelBtn.addEventListener('click', e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0) closeScopeList(); });
    const allBtn = document.createElement('button');
    allBtn.type = 'button'; allBtn.className = 'picker-action-btn is-primary'; allBtn.dataset.focusId = '__select_all__';
    allBtn.textContent = `选中全部 ${scopeCount} 个`;
    allBtn.disabled = scope.length === 0;
    allBtn.addEventListener('click', e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0) selectAllScopeRows(); });
    actions.append(cancelBtn, allBtn);

    syncScopeList();
    focusScopeList('__select_all__');
    positionPanel(scopeList, scopeListAnchor);
  }

  function closeAllLists(instant = false) {
    closeNormalPicker(instant);
    closeRevivePicker(instant);
    closeWindowList(instant);
    closeScopeList(instant);
  }

  /* ---------- Accessible desktop hit regions ---------- */
  function targetRegions() {
    const layer = $('#sel'), live = new Set(), existing = new Map([...layer.children].map(e => [e.dataset.region, e]));
    if (ctrl.phase === 'selecting' && !reviveMode()) {
      const targets = normalMode()
        ? desk.dock.filter(t => desk.isDockUnrunning(t))
        : [...desk.windows, ...desk.dock];
      for (const target of targets) {
        for (const [i, r] of (target.kind === 'win' ? target.visible : [target.rect]).entries()) {
          const id = target.id + ':' + i; live.add(id); let el = existing.get(id);
          if (!el) {
            el = document.createElement('button'); el.type = 'button'; el.className = 'target-region'; el.dataset.region = id;
            el.addEventListener('click', e => {
              if (e.detail === 0 && e.button === 0 && ctrl.phase === 'selecting') {
                e.preventDefault(); e.stopPropagation();
                ctrl.onClick({ x: parseFloat(el.style.left) + parseFloat(el.style.width) / 2, y: parseFloat(el.style.top) + parseFloat(el.style.height) / 2 });
              }
            });
            layer.appendChild(el);
          }
          el.setAttribute('aria-label', `点选 ${D.APPS[target.app]?.name || target.app} ${target.kind === 'win' ? '窗口' : 'Dock 应用'}`);
          el.setAttribute('aria-pressed', String(ctrl.has(target.id)));
          Object.assign(el.style, { left: r.x + 'px', top: r.y + 'px', width: r.w + 'px', height: r.h + 'px' });
        }
      }
    }
    for (const [id, el] of existing) if (!live.has(id)) el.remove();
  }

  // Clip window effects to the portions not hidden behind another real window, and suppress off-screen targets.
  for (const [method, targetOf] of [['drawWin', m => m.target], ['drawHover', t => t], ['drawGlint', g => g.target], ['drawDock', m => m.target]]) {
    const original = fx[method].bind(fx);
    fx[method] = function (...args) {
      const target = targetOf(args[0]);
      if (target?.offScreen) return;
      if (target?.kind === 'win') {
        const rects = target.visible;
        if (!Array.isArray(rects) || !rects.length) return;
        this.ctx.save(); this.ctx.beginPath();
        for (const r of rects) this.ctx.rect(r.x - 3, r.y - 3, r.w + 6, r.h + 6);
        this.ctx.clip(); original(...args); this.ctx.restore();
        return;
      }
      return original(...args);
    };
  }

  function badges() {
    const host = $('#sources'), existing = new Map([...host.children].map(e => [e.dataset.id, e]));
    const live = new Set();
    if (ctrl.phase === 'selecting' || ctrl.phase === 'launching') for (const { target: t } of ctrl.items) {
      if (t.kind !== 'win' || t.fromWindowList || t.offScreen || !isWinOnCurrentDesktop(t)) continue;
      live.add(t.id); let el = existing.get(t.id);
      if (!el) { el = document.createElement('img'); el.className = 'source-icon'; el.dataset.id = t.id; el.alt = ''; host.appendChild(el); }
      el.src = D.APPS[t.app]?.icon || '';
      Object.assign(el.style, { left: t.source.x + 'px', top: t.source.y + 'px', width: t.source.w + 'px', height: t.source.h + 'px' });
    }
    for (const [id, el] of existing) if (!live.has(id)) el.remove();
  }

  function canLaunch() {
    if (isTransitioning || !ctrl || ctrl.phase !== 'selecting' || !ctrl.n) return false;
    if (locating) return false;
    if (needsLocation()) return ctrl.type !== 'fusion' ||
      (ctrl.n >= 2 && ctrl.items.every(i => i.target.app === ctrl.items[0].target.app) &&
        ['com.google.Chrome', 'com.apple.Safari', 'com.apple.finder'].includes(ctrl.items[0].target.app));
    if (snapshot.effectsOnly) return true;
    if (ctrl.type === 'fusion') {
      if (snapshot.intent === 'ai') return true;
      return getMatchingPrecheck()?.fusion?.status === 'ready';
    }
    if (ctrl.type === 'tribute') {
      const p = getMatchingPrecheck();
      if (!p) return false;
      const risks = p.closeRisks || {};
      for (const it of ctrl.items) {
        const st = risks[it.target.id]?.status;
        if (!st || st === 'blocked') return false;
      }
      return true;
    }
    return true;
  }

  function state() {
    badges(); targetRegions();
    if (ctrl.hint.el) ctrl.hint.el.classList.toggle('normal-hint-hidden', (normalMode() || reviveMode()) && ctrl.phase !== 'picking');
    permissionHint();
    actionHint();
    renderNormalPicker();
    renderRevivePicker();
    syncWindowList();
    syncScopeList();
    post({ action: 'state', session, phase: ctrl.phase, type: ctrl.type,
      selected: ctrl.items.map(i => ({ id: i.target.id, kind: i.target.kind, app: i.target.app })),
      metrics: ctrl.phase === 'idle' ? completeMetrics : undefined });
  }

  const ACTION_HINTS = {
    normal:  ['打开后台应用', '打开', '从正在运行的后台应用、新窗口或未运行 Dock 中打开'],
    tribute: ['点选要关闭的窗口', '关闭', '多点要关闭的真实窗口；点 Dock 或「其他窗口」可从窗口列表选取'],
    revive:  ['点选最近关闭记录', '恢复', '恢复最近关闭的窗口或仅打开应用'],
    fusion:  ['点选同应用窗口', '合并', '将同一应用的原生窗口合并为标签页'],
    fusionAi:['点选内容来源，AI可最后点', '整理给 AI', '最后点选的 AI 为目标，否则用默认 AI；整理来源和选中文字，复制后需手动粘贴和发送'],
    ritual:  ['点选要保留的窗口', '保留', '保留所选窗口并暂收当前桌面的其他普通窗口；菜单栏可还原'],
    synchro: ['点选要平铺的窗口', '平铺', '平铺所选窗口；菜单栏可还原'],
    xyz:     ['点选要叠放的窗口', '叠放', '叠放并保留所选窗口；菜单栏可切换或展开'],
    link:    ['点选要保存并收起的目标', '保存并收起', '保存会话和原位置并收起所选；菜单栏可恢复']
  };

  function buildActionState(n, matched) {
    const t = ctrl.type;
    const isMulti = multiSelectMode();
    const offCount = isMulti ? countOffScreenSelected() : 0;
    const dockHidden = isMulti && desk.dock.length === 0;
    const withCommon = extra => {
      const out = [];
      if (offCount > 0) {
        out.push({ type: 'offscreen', text: `${offCount} 个未显示`, tip: `已保留被遮挡、最小化和其他桌面的选择` });
      }
      const full = Number(matched?.fullScreenCount) || 0;
      if (full > 0 && ['synchro', 'xyz', 'link'].includes(t)) {
        out.push({ type: 'prepare', text: `将退出全屏 ×${full}`, tip: '发动后只退出所选窗口的全屏状态，恢复布局时不会自动重新全屏' });
      }
      for (const item of extra) out.push(item);
      if (dockHidden) out.push({ type: 'winShortcut', text: 'W' });
      return out;
    };
    if (needsLocation()) {
      const enabled = canLaunch();
      const confirm = t === 'tribute' || t === 'ritual';
      const message = locating ? '正在定位原窗口…' : locationFailed ? '请切到对应桌面再试'
        : !enabled ? '选同一浏览器或访达的两扇窗口' : confirm ? '先核对窗口' : '将切换桌面定位';
      return {html: `${D.TYPES[t].name} · 已选 <span class="n">${n}</span> 个`, showGo: enabled, disabled: !enabled,
        verb: confirm ? '定位' : ACTION_HINTS[t][1], tip: '先定位其他桌面的原窗口并重新核验，无法确认时停止',
        extra: [{type: locationFailed ? 'blocked' : 'risk',text: message}]};
    }
    if (t === 'tribute') {
      const cfg = ACTION_HINTS.tribute;
      const baseText = n ? `上级 · 关闭 <span class="n">${n}</span> 个` : `上级 · ${cfg[0]}`;
      if (!n) return { html: baseText, showGo: false, disabled: true, verb: cfg[1], tip: cfg[2], extra: withCommon([{ type: 'otherWin' }]) };
      if (!matched) return { html: baseText, showGo: true, disabled: true, verb: cfg[1], tip: cfg[2], extra: withCommon([{ type: 'otherWin' }, { type: 'risk', text: '检查中…' }]) };
      const risks = matched.closeRisks || {};
      let blockedCount = 0, fallbackCount = 0, unknownCount = 0, blockedDetail = '';
      for (const it of ctrl.items) {
        const r = risks[it.target.id];
        if (!r || !r.status) unknownCount++;
        else if (r.status === 'blocked') { blockedCount++; if (!blockedDetail && r.detail) blockedDetail = r.detail; }
        else if (r.status === 'fallback') fallbackCount++;
      }
      if (unknownCount > 0) return { html: baseText, showGo: true, disabled: true, verb: cfg[1], tip: cfg[2], extra: withCommon([{ type: 'otherWin' }, { type: 'risk', text: '确认中…' }]) };
      if (blockedCount > 0) return { html: baseText, showGo: true, disabled: true, verb: cfg[1], tip: blockedDetail || cfg[2], extra: withCommon([{ type: 'otherWin' }, { type: 'blocked', text: `${blockedCount} 个无法自动关闭`, tip: blockedDetail }]) };
      if (fallbackCount > 0) return {
        html: baseText, showGo: true, disabled: false,
        verb: closeFallback === 'minimize' ? '收起' : '仍关闭',
        tip: cfg[2],
        extra: withCommon([{ type: 'otherWin' }, { type: 'risk', text: `${fallbackCount} 个无法自动恢复` }, { type: 'fallbackSeg' }])
      };
      return { html: baseText, showGo: true, disabled: false, verb: cfg[1], tip: cfg[2], extra: withCommon([{ type: 'otherWin' }]) };
    }
    if (t === 'fusion') {
      if (snapshot.intent === 'ai') {
        const cfg = ACTION_HINTS.fusionAi;
        return { html: n ? `融合 · 整理给 AI · <span class="n">${n}</span>` : `融合 · ${cfg[0]}`, showGo: !!n, disabled: !n, verb: cfg[1], tip: cfg[2], extra: [] };
      }
      const cfg = ACTION_HINTS.fusion;
      const baseText = n ? `融合 · 合并 <span class="n">${n}</span> 个窗口` : `融合 · ${cfg[0]}`;
      if (!n) return { html: baseText, showGo: false, disabled: true, verb: cfg[1], tip: cfg[2], extra: withCommon([]) };
      const f = matched?.fusion;
      if (!f) return { html: baseText, showGo: true, disabled: true, verb: cfg[1], tip: cfg[2], extra: withCommon([{ type: 'risk', text: '检查中…' }]) };
      const isBrowser = ctrl.items.length > 0 && ctrl.items.every(it => it.target?.app === 'com.apple.Safari' || it.target?.app === 'com.google.Chrome');
      const isSafari = ctrl.items.length > 0 && ctrl.items.every(it => it.target?.app === 'com.apple.Safari');
      if (f.status === 'ready') {
        const prepCount = Number(f.prepareCount) > 0 ? Math.floor(Number(f.prepareCount)) : 0;
        const prepExtra = prepCount > 0
          ? [{ type: 'prepare', text: `先退出全屏或展开 ${prepCount} 个`, tip: f.detail || `发动前将先退出全屏或展开 ${prepCount} 个已选窗口` }]
          : [];
        return {
          html: isSafari ? `融合 · 合并已确认全部 <span class="n">${n}</span> 个窗口`
            : isBrowser ? `融合 · 仅合并已选 <span class="n">${n}</span> 个窗口` : baseText,
          showGo: true, disabled: false, verb: cfg[1],
          tip: f.detail || (prepCount > 0 ? `发动前将先退出全屏或展开 ${prepCount} 个已选窗口` : (isBrowser ? '仅移动已选窗口的原生标签页' : cfg[2])),
          extra: withCommon(prepExtra)
        };
      }
      if (f.status === 'expand') {
        const sc = f.scopeCount || f.scope?.length || n;
        return { html: isSafari ? `融合 · Safari 需确认全部 <span class="n">${sc}</span> 个窗口` : baseText,
          showGo: false, disabled: true, verb: cfg[1], tip: f.detail || cfg[2], extra: withCommon([{ type: 'expand', text: `合并完整 ${sc} 个`, fusion: f }]) };
      }
      const blockedText = f.detail || (isBrowser ? (n < 2 ? '需至少 2 个同浏览器窗口' : '窗口不兼容或隐私/配置不明，无法合并') : '无法合并');
      return {
        html: isBrowser ? `融合 · 已选 <span class="n">${n}</span> 个窗口` : baseText,
        showGo: false, disabled: true, verb: cfg[1],
        tip: f.detail || (isBrowser ? blockedText : cfg[2]),
        extra: withCommon([{ type: 'blocked', text: blockedText }, { type: 'switch', to: 'synchro', label: '同调' }, { type: 'switch', to: 'xyz', label: '超量' }, { type: 'switch', to: 'link', label: '连接' }])
      };
    }
    const cfg = ACTION_HINTS[t];
    if (!cfg) return null;
    let html = `${D.TYPES[t].name} · ${cfg[0]}`;
    if (n) {
      if (t === 'synchro') html = `同调 · 平铺 <span class="n">${n}</span> 个`;
      else if (t === 'ritual') html = `仪式 · 保留 <span class="n">${n}</span> 个 / 暂收其他`;
      else if (t === 'xyz') html = `超量 · 叠放 <span class="n">${n}</span> 个`;
      else if (t === 'link') html = `连接 · 保存并收起 <span class="n">${n}</span> 个`;
      else html = `${D.TYPES[t].name} · <span class="n">${n}</span>`;
    }
    return { html, showGo: !!n, disabled: !n, verb: cfg[1], tip: cfg[2], extra: withCommon([]) };
  }

  function actionHint() {
    const hint = ctrl?.hint?.el;
    if (!hint || ctrl.phase !== 'selecting') return;
    if (snapshot.effectsOnly || normalMode() || reviveMode()) {
      hint.querySelector('.hint-controls')?.remove();
      captureHintRect();
      return;
    }
    const text = hint.querySelector('.tx'), go = hint.querySelector('.go');
    if (!text || !go) return;
    const plan = buildActionState(ctrl.n, getMatchingPrecheck());
    if (!plan) return;

    let changed = false;
    if (text.innerHTML !== plan.html) { text.innerHTML = plan.html; changed = true; }
    if (go.hidden !== !plan.showGo) { go.hidden = !plan.showGo; changed = true; }
    if (go.disabled !== !!plan.disabled) { go.disabled = !!plan.disabled; changed = true; }
    hint.classList.toggle('pad-r', !plan.showGo && !plan.extra.length);

    if (go.dataset.actionVerb !== plan.verb) {
      go.dataset.actionVerb = plan.verb; go.innerHTML = `${plan.verb} <kbd>⏎</kbd>`; changed = true;
    }
    go.title = plan.tip; hint.title = plan.tip;
    go.setAttribute('aria-label', `${plan.verb} · ${plan.tip}`);
    if (!go.dataset.accessibleClick) {
      go.dataset.accessibleClick = '1';
      go.addEventListener('click', e => {
        if (e.detail === 0 && e.button === 0 && canLaunch()) {
          e.preventDefault(); e.stopPropagation(); ctrl.launch('发动按钮');
        }
      });
    }

    const extraSig = JSON.stringify(plan.extra.map(x => [x.type, x.text, x.to, x.type === 'fallbackSeg' ? closeFallback : '', x.type === 'expand' ? (x.fusion?.scopeCount || x.fusion?.scope?.length || 0) : '']));
    let box = hint.querySelector('.hint-controls');
    if (!plan.extra.length) {
      if (box) { box.remove(); changed = true; }
    } else if (!box || box.dataset.sig !== extraSig) {
      if (!box) { box = document.createElement('span'); box.className = 'hint-controls'; box.style.display = 'inline-flex'; box.style.alignItems = 'center'; box.style.gap = '5px'; hint.insertBefore(box, go); }
      box.dataset.sig = extraSig;
      box.replaceChildren();
      for (const item of plan.extra) {
        if (item.type === 'offscreen') {
          const s = document.createElement('span'); s.className = 'hint-offscreen-chip'; s.textContent = item.text;
          if (item.tip) s.title = item.tip;
          box.appendChild(s);
        } else if (item.type === 'prepare') {
          const s = document.createElement('span'); s.className = 'hint-prep-chip'; s.textContent = item.text;
          if (item.tip) s.title = item.tip;
          box.appendChild(s);
        } else if (item.type === 'winShortcut') {
          const b = document.createElement('button'); b.type = 'button'; b.className = 'hint-chip-btn hint-win-shortcut';
          const lbl = document.createTextNode('窗口 ');
          const kbd = document.createElement('kbd'); kbd.textContent = 'W';
          b.append(lbl, kbd);
          b.title = '按 W 打开鼠标所在窗口或前台应用的全部窗口缩略图带';
          const fire = e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0) openShortcutWindowStrip(); };
          b.addEventListener('pointerdown', fire);
          b.addEventListener('click', e => { if (e.detail === 0) fire(e); });
          box.appendChild(b);
        } else if (item.type === 'otherWin') {
          const b = document.createElement('button'); b.type = 'button'; b.className = 'hint-chip-btn'; b.textContent = '其他窗口';
          b.title = '选择隐藏或被遮挡的窗口';
          const fire = e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0) requestWindowList(null, ctrl.pointer); };
          b.addEventListener('pointerdown', fire);
          b.addEventListener('click', e => { if (e.detail === 0) fire(e); });
          box.appendChild(b);
        } else if (item.type === 'risk') {
          const s = document.createElement('span'); s.className = 'hint-risk-chip'; s.textContent = item.text;
          box.appendChild(s);
        } else if (item.type === 'blocked') {
          const s = document.createElement('span'); s.className = 'hint-blocked'; s.textContent = item.text;
          if (item.tip) s.title = item.tip;
          box.appendChild(s);
        } else if (item.type === 'fallbackSeg') {
          const seg = document.createElement('span'); seg.className = 'hint-seg'; seg.setAttribute('role', 'group'); seg.setAttribute('aria-label', '无法自动恢复窗口的处理方式');
          for (const [val, lbl] of [['minimize', '仅收起'], ['close', '仍关闭']]) {
            const b = document.createElement('button'); b.type = 'button';
            b.className = 'hint-seg-btn' + (closeFallback === val ? ' is-active' : '');
            b.textContent = lbl; b.setAttribute('aria-pressed', String(closeFallback === val));
            const fire = e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0 && closeFallback !== val) { closeFallback = val; actionHint(); } };
            b.addEventListener('pointerdown', fire);
            b.addEventListener('click', e => { if (e.detail === 0) fire(e); });
            seg.appendChild(b);
          }
          box.appendChild(seg);
        } else if (item.type === 'expand') {
          const b = document.createElement('button'); b.type = 'button'; b.className = 'hint-expand-btn'; b.textContent = item.text;
          const fire = e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0) openScopeList(item.fusion); };
          b.addEventListener('pointerdown', fire);
          b.addEventListener('click', e => { if (e.detail === 0) fire(e); });
          box.appendChild(b);
        } else if (item.type === 'switch') {
          const b = document.createElement('button'); b.type = 'button'; b.className = 'hint-mode-chip'; b.textContent = item.label;
          b.title = `切换为${item.label}召唤（保留可见窗口）`;
          const fire = e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0) ctrl.setType(item.to); };
          b.addEventListener('pointerdown', fire);
          b.addEventListener('click', e => { if (e.detail === 0) fire(e); });
          box.appendChild(b);
        }
      }
      changed = true;
    }
    if (changed && ctrl.hint.x != null) ctrl.hint.place({ x: ctrl.hint.ax, y: ctrl.hint.ay }, true);
    if (windowList) keepHintClearOfWindowList();
    captureHintRect();
  }

  function permissionHint() {
    const hint = ctrl.hint.el;
    if (!hint) return;
    const old = hint.querySelector('.dock-access');
    if (snapshot.accessibility || ctrl.phase !== 'selecting' || normalMode() || reviveMode()) { old?.remove(); return; }
    if (!old) {
      const button = document.createElement('button'); button.type = 'button'; button.className = 'dock-access'; button.textContent = '授权窗口/Dock';
      button.addEventListener('pointerdown', e => { e.preventDefault(); e.stopPropagation(); if (e.button === 0) post({ action: 'accessibility' }); });
      hint.appendChild(button);
      ctrl.hint.place({ x: ctrl.hint.ax, y: ctrl.hint.ay }, true);
    }
  }

  ctrl = new SPCtrl({ desk, deskEl, selEl: $('#sel'), uiEl: $('#ui'), mlayer: $('#mlayer'), perfEl: $('#perf'), fx, view,
    log: () => state() });

  const picked = ctrl.picked.bind(ctrl);
  ctrl.picked = type => {
    const mark = picked(type);
    if (type === 'normal' && normalPicker) return M.local(normalPicker.querySelector('.normal-mark'), deskEl);
    if (type === 'revive' && revivePicker) return M.local(revivePicker.querySelector('.revive-mark'), deskEl);
    return mark;
  };

  ctrl.label = t => {
    if (!t) return '';
    const appName = D.APPS[t.app]?.name || t.app || '';
    if (t.kind === 'dock') return `Dock ${appName}`;
    if (t.kind === 'newWindow') return `新窗口「${appName}${t.title ? ' — ' + t.title : ''}」`;
    if (t.kind === 'grave') return `苏生「${appName}${t.title ? ' — ' + t.title : ''}」`;
    if (t.kind === 'graveApp') return `仅打开「${appName}」`;
    const w = desk.win(t.id) || t;
    return `窗口「${appName} — ${w?.title || t.title || ''}」`;
  };

  const addItem = ctrl.add.bind(ctrl), removeItem = ctrl.remove.bind(ctrl);
  ctrl.add = (t, pt, o) => {
    if (t && ctrl.has(t.id)) return;
    resetPrecheck();
    addItem(t, pt, o);
    if (t?.offScreen || (t?.kind === 'win' && !isWinOnCurrentDesktop(t))) {
      fx.markers.delete(t.id);
      fx.glints = fx.glints.filter(g => g.target?.id !== t.id);
      fx.kick();
    }
  };
  ctrl.remove = (...args) => { resetPrecheck(); removeItem(...args); };

  const setType = ctrl.setType.bind(ctrl);
  ctrl.setType = type => {
    if (ctrl.phase !== 'selecting' || type === ctrl.type) return;
    if (snapshot.intent === 'ai') return;
    closeAllLists(true);
    resetPrecheck();
    if (type === 'normal' || ctrl.type === 'normal' || type === 'revive' || ctrl.type === 'revive') {
      // Normal and Revive are single-choice list modes; switching clears selection.
      ctrl.items = []; ctrl.fx.clear(true); ctrl.hint.set(0);
    } else {
      const kept = [];
      for (const it of ctrl.items) {
        const t = it.target;
        const notVisibleNow = t.kind === 'win' && !isWinOnCurrentDesktop(t);
        const hiddenOrList = t.fromWindowList || t.fromScopeList || t.offScreen || notVisibleNow || t.kind === 'newWindow' || t.kind === 'grave' || t.kind === 'graveApp';
        const dockBlocked = type === 'tribute' && t.kind === 'dock';
        if (hiddenOrList || dockBlocked) {
          if (t.offScreen || notVisibleNow) fx.markers.delete(t.id);
          else ctrl.fx.deselect(t.id);
        } else {
          kept.push(it);
        }
      }
      if (kept.length !== ctrl.items.length) {
        ctrl.items = kept;
        ctrl.hint.set(ctrl.items.length);
        fx.kick();
      }
    }
    setType(type);
  };

  const onClick = ctrl.onClick.bind(ctrl), onMove = ctrl.onMove.bind(ctrl);
  ctrl.onClick = pt => {
    if (isTransitioning) return;
    if (reviveMode()) return;
    if (normalMode()) {
      if (normalActivating) return;
      const h = desk.hit(pt.x, pt.y);
      if (h.target && desk.isDockUnrunning(h.target)) {
        normalActivating = true;
        ctrl.pointer = { ...pt };
        ctrl.fx.hit(h.target, pt);
        ctrl.add(h.target, pt);
        ctrl.launch('未运行Dock');
      }
      return;
    }
    if (scopeList) {
      closeScopeList();
      return;
    }
    if (windowList) {
      const h = desk.hit(pt.x, pt.y);
      if (multiSelectMode() && h.target?.kind === 'dock' && (ctrl.type === 'tribute' || !desk.isDockUnrunning(h.target))) {
        if (windowListData?.isStrip && windowListData.app === h.target.app) {
          closeWindowList();
          return;
        }
        requestWindowList(h.target.app, centerOf(h.target.rect), { dockRect: h.target.rect });
        return;
      }
      closeWindowList();
      return;
    }
    if (multiSelectMode()) {
      const h = desk.hit(pt.x, pt.y);
      if (h.target?.kind === 'dock' && (ctrl.type === 'tribute' || !desk.isDockUnrunning(h.target))) {
        requestWindowList(h.target.app, centerOf(h.target.rect), { dockRect: h.target.rect });
        return;
      }
    }
    onClick(pt);
  };
  ctrl.onMove = () => {
    if (isTransitioning) { if (fx.hov) fx.hover(null); return; }
    if (reviveMode()) { if (fx.hov) fx.hover(null); return; }
    if (normalMode()) {
      const h = desk.hit(ctrl.pointer.x, ctrl.pointer.y);
      fx.hover(h.target && desk.isDockUnrunning(h.target) ? h.target : null);
      return;
    }
    onMove();
  };

  const bind = ctrl.bind.bind(ctrl);
  ctrl.bind = (type, items, c) => {
    const card = bind(type, items, c);
    if (type === 'normal') {
      if (items.some(i => i.target.kind === 'newWindow')) card.lines[2] = '新窗口';
      else if (items.some(i => i.target.fromBackgroundList)) card.lines[2] = '后台应用';
      else if (items.some(i => i.target.kind === 'dock')) card.lines[2] = '打开应用';
    } else if (type === 'revive') {
      if (items.some(i => i.target.kind === 'graveApp')) card.lines[2] = '仅打开应用';
      else if (items.some(i => i.target.status === 'position')) card.lines[2] = '恢复位置';
      else if (items.some(i => i.target.kind === 'grave')) card.lines[2] = '恢复窗口';
    } else if (type === 'tribute' && !snapshot.effectsOnly) {
      card.lines[2] = closeFallback === 'minimize' && getMatchingPrecheck() && Object.values(getMatchingPrecheck().closeRisks || {}).some(r => r?.status === 'fallback')
        ? '收起或关闭窗口' : '关闭窗口';
    } else if (type === 'fusion') {
      card.lines[2] = snapshot.intent === 'ai' ? '整理给 AI' : '合并标签';
    } else if (type === 'synchro') {
      card.lines[2] = '平铺窗口';
    } else if (type === 'ritual') {
      card.lines[2] = '保留并暂收';
    } else if (type === 'xyz') {
      card.lines[2] = '叠放窗口';
    } else if (type === 'link') {
      card.lines[2] = '保存并收起';
    }
    return card;
  };

  const exit = ctrl.exit.bind(ctrl);
  ctrl.exit = (...args) => {
    closeAllLists(true);
    resetPrecheck();
    isTransitioning = false;
    lastHintRect = null;
    exit(...args);
    state();
  };

  const onFx = ctrl.onFx.bind(ctrl);
  ctrl.onFx = (run, event, t) => {
    if (event === 'stopped') {
      completeMetrics = { ...run.fxh.api.diagnostics(), handoff_ms: Math.round(run.handoff || 0), landing_error_px: run.landErr || [], selected_count: run.items.length };
      post({ action: 'complete', session, type: run.type, metrics: completeMetrics });
    }
    onFx(run, event, t);
  };

  const launch = ctrl.launch.bind(ctrl);
  ctrl.launch = async (...args) => {
    // Commit exactly once, before the original icon flight. The native host
    // executes only after the overlay is removed; skipping the show does not
    // cancel a committed operation. Pre-commit Esc sends no action message.
    if (!canLaunch()) return;
    captureHintRect();
    closeAllLists(true);
    if (needsLocation()) {
      locating = true; locationFailed = false;
      actionHint();
      post({action: 'locate-choices', session, type: ctrl.type, ids: ctrl.items.map(i => i.target.id)});
      return;
    }
    if (!snapshot.effectsOnly && !demoActive) post({
      action: 'commit',
      session,
      type: ctrl.type,
      intent: snapshot.intent || 'summon',
      closeFallback,
      selected: ctrl.items.map(i => ({ id: i.target.id, kind: i.target.kind, app: i.target.app }))
    });
    try { await launch(...args); } catch (e) { post({ action: 'error', session, message: String(e.stack || e) }); ctrl.skip(); ctrl.exit('error', true); }
  };

  function refresh(p) {
    snapshot = p; desk.update(p);
    isTransitioning = !!p.transitioning;
    if (p.pointer && typeof p.pointer.x === 'number' && typeof p.pointer.y === 'number') {
      ctrl.pointer = { x: p.pointer.x, y: p.pointer.y };
    }
    if (p.spaceChanged) {
      closeWindowList(true);
      closeScopeList(true);
      fx.hover(null);
      fx.dots = []; fx.glints = []; fx.threads = [];
      fx.bursts = []; fx.trails = []; fx.sparks = [];
      fx.kick();
    } else if (isTransitioning) {
      fx.hover(null);
    }
    if (ctrl.phase !== 'selecting') return;
    if (normalMode()) { targetRegions(); renderNormalPicker(); return; }
    if (reviveMode()) { targetRegions(); renderRevivePicker(); return; }

    const isMulti = multiSelectMode();
    const removed = new Set(Array.isArray(p.removedWindowIDs) ? p.removedWindowIDs : []);
    const fresh = new Map([...desk.windows, ...desk.dock].map(t => [t.id, t]));
    const prevKey = selectionKey(ctrl.items);
    let fxDirty = false;

    for (const item of ctrl.items.slice()) {
      const t = item.target;
      if (removed.has(t.id)) {
        ctrl.remove(t.id, ctrl.pointer);
        continue;
      }
      const replacement = fresh.get(t.id);
      if (replacement) {
        Object.assign(t, replacement);
        if (replacement.kind === 'win') {
          if (isWinOnCurrentDesktop(replacement)) {
            delete t.offScreen;
            delete t.fromWindowList;
            delete t.fromScopeList;
            const m = fx.markers.get(t.id);
            if (!m || m.dying) {
              fx.select(t, { delay: 0 });
            } else {
              m.target = t;
            }
            fxDirty = true;
          } else {
            t.offScreen = true;
            t.visible = [];
            if (fx.markers.delete(t.id)) fxDirty = true;
            fx.glints = fx.glints.filter(g => g.target?.id !== t.id);
          }
        } else if (replacement.kind === 'dock') {
          delete t.offScreen;
          const m = fx.markers.get(t.id);
          if (!m || m.dying) fx.select(t, { delay: 0 });
          else m.target = t;
          fxDirty = true;
        }
      } else if (isMulti && t.kind === 'win') {
        // Cross-Space / fullscreen / minimized / hidden retention: keep unless explicitly in removedWindowIDs.
        desk.rememberWin(t);
        t.offScreen = true;
        t.visible = [];
        if (fx.markers.delete(t.id)) fxDirty = true;
        fx.glints = fx.glints.filter(g => g.target?.id !== t.id);
      } else if (isMulti && t.kind === 'dock' && desk.dock.length === 0) {
        // Dock hidden (e.g. fullscreen Space): preserve Dock selection without drawing ghost glow.
        t.offScreen = true;
        if (fx.markers.delete(t.id)) fxDirty = true;
      } else if (t.fromWindowList && (ctrl.type === 'tribute' || ctrl.type === 'fusion')) {
        // Preserve authorized hidden/minimized list targets across refresh; host re-verifies on commit.
        continue;
      } else {
        ctrl.remove(t.id, ctrl.pointer);
      }
    }
    if (fxDirty) fx.kick();
    if (selectionKey(ctrl.items) !== prevKey) resetPrecheck();
    if (p.spaceChanged && ctrl.hint.el) ctrl.hint.place(ctrl.pointer, true);
    badges(); targetRegions(); permissionHint(); actionHint(); syncWindowList(); syncScopeList();
    if (!p.spaceChanged && !isTransitioning) ctrl.onMove();
  }

  function updateSettings(p) {
    const cfg = p.settings ? { ...p, ...p.settings } : p;
    const wasMuted = view.mute;
    view.version = cfg.version || 'full'; view.mute = !!cfg.muted;
    SPClick.on = !view.mute && cfg.clickSoundEnabled !== false;
    if (wasMuted !== view.mute) {
      ctrl.run?.fxh?.api?.setMuted?.(view.mute);
      demoRun?.fxh?.api?.setMuted?.(true);
    }
  }

  const DIRS = ['r', 'br', 'b', 'bl', 'l', 'tl', 't', 'tr'];
  let demoWaiters = {};
  let demoStep = 0;
  let demoSceneAudio = [];
  function demoClipPlan(type, version) {
    const clips = [];
    if (type === 'fusion') {
      const V = window.GXFusion.VERSIONS[version];
      if (V?.voice) clips.push({ role: 'voice', at: V.voice.at, from: V.voice.from, to: V.voice.to, gain: 1, fadeIn: 0.015, fadeOut: 0.04 });
      for (const c of V?.sfx || []) clips.push({ role: 'sfx', at: c.at, from: c.from, to: c.to, gain: 0.85, fadeIn: c.fadeIn ?? 0.01, fadeOut: c.fadeOut ?? 0.04 });
      return clips;
    }
    const V = window.SP_SCENES[type].versions[version];
    for (const c of V.voice || []) clips.push({ role: 'voice', at: c.at, from: c.from, to: c.to, gain: c.gain ?? 1, fadeIn: c.fadeIn ?? 0.012, fadeOut: c.fadeOut ?? 0.04 });
    for (const c of V.sfx || []) clips.push({ role: 'sfx', at: c.at, from: c.from, to: c.to, gain: c.gain ?? 0.85, fadeIn: c.fadeIn ?? 0.012, fadeOut: c.fadeOut ?? 0.04 });
    return clips;
  }
  function demoAudioSnap(type, api, error) {
    let audio = {};
    try { audio = api?.diagnostics?.()?.audio || {}; } catch (e) { error = error || String(e && e.message || e); }
    const clips = Array.isArray(audio.scheduled_clips) ? audio.scheduled_clips : [];
    const peaks = audio.peaks || {};
    return {
      scene: type,
      state: audio.state || 'not initialized',
      muted: !!audio.muted,
      peaks: { sfx: Number(peaks.sfx) || 0, voice: Number(peaks.voice) || 0, mixed: Number(peaks.mixed) || 0 },
      clip_count: clips.length,
      sfx_clips: clips.filter(c => c.role === 'sfx').length,
      voice_clips: clips.filter(c => c.role === 'voice').length,
      clips_ended: clips.length > 0 && clips.every(c => c.ended),
      error: error || null
    };
  }
  function demoSafe(p) {
    const W = SP_VIEWPORT.width, H = SP_VIEWPORT.height;
    const s = p.safe || {};
    return {
      x: Number.isFinite(s.x) ? s.x : 0,
      y: Number.isFinite(s.y) ? s.y : 0,
      w: Number.isFinite(s.w) ? s.w : W,
      h: Number.isFinite(s.h) ? s.h : H
    };
  }
  function demoBind(type, items, centre) {
    const nm = D.TYPES[type].name, names = items.map(i => D.APPS[i.target.app]?.name || i.target.app);
    const nameLine = names.length <= 3 ? names.join(' ＋ ') : names.slice(0, 3).join(' ＋ ') + ` 等 ${names.length} 个`;
    const B = { name: `${nm}召唤`, lines: [`【${nm}召唤】`, nameLine, '演示'], slots: items.map(i => D.APPS[i.target.app].icon), spell: '融合' };
    if (type === 'link') {
      const arrows = [...new Set(items.map(i => {
        const p = i.target.icon;
        return DIRS[((Math.round(Math.atan2(p.y - centre.y, p.x - centre.x) / (Math.PI / 4)) % 8) + 8) % 8];
      }))];
      B.link = { n: arrows.length, arrows };
    }
    return B;
  }
  function stopDemoMedia() {
    if (demoWait) { clearTimeout(demoWait); demoWait = null; }
    if (demoWaitResolve) { const resolve = demoWaitResolve; demoWaitResolve = null; resolve(false); }
    Object.values(demoWaiters).forEach(w => { try { w.reject(new Error('demo cancelled')); } catch (e) {} });
    demoWaiters = {};
    if (demoRun) {
      demoRun.cancelled = true;
      (demoRun.flights || []).forEach(f => { try { f.cancel ? f.cancel() : f.el.remove(); } catch (e) {} });
      try { demoRun.fxh?.api?.stop?.(); } catch (e) {}
      post({ action: 'demo-audio-stop', session });
      try { demoRun.finish?.('skip'); } catch (e) {}
      try { demoRun.fxh?.dispose?.(); } catch (e) {}
      demoRun = null;
    }
    $('#mlayer')?.replaceChildren();
    $('#perf')?.querySelectorAll('.fxroot').forEach(n => n.remove());
    $('#sources')?.replaceChildren();
    const layer = $('#demo-layer');
    if (layer) { layer.hidden = true; layer.querySelectorAll('.demo-ripple,.demo-mark').forEach(n => n.remove()); }
    const pointer = $('#demo-pointer');
    if (pointer) pointer.style.opacity = '0';
  }
  function leaveDemoChrome() {
    demoActive = false;
    document.documentElement.classList.remove('demo-recording');
    document.documentElement.style.removeProperty('--sp-demo-scale');
    ctrl.selEl.hidden = true;
    ctrl.picker.close();
    ctrl.hint.remove();
    ctrl.fx.clear(true);
    ctrl.fx.setActive(false);
    ctrl.items = [];
    ctrl.phase = 'idle';
  }
  function cancelDemo(reason) {
    demoToken += 1;
    demoGate?.cancel();
    stopDemoMedia();
    leaveDemoChrome();
    post({ action: 'state', session, phase: 'idle', type: 'fusion', selected: [], demo: true, reason: reason || 'cancel' });
  }
  function waitDemo(ms, token) {
    return new Promise(resolve => {
      demoWaitResolve = resolve;
      demoWait = setTimeout(() => {
        demoWait = null; demoWaitResolve = null;
        resolve(token === demoToken && demoActive);
      }, ms);
    });
  }
  function waitNative(kind, step, token) {
    return new Promise((resolve, reject) => {
      const key = kind + ':' + step;
      const timer = setTimeout(() => {
        delete demoWaiters[key];
        reject(new Error('demo ' + kind + ' timeout'));
      }, kind === 'execute' ? 30000 : 12000);
      demoWaiters[key] = {
        resolve(value) { clearTimeout(timer); delete demoWaiters[key]; resolve(value); },
        reject(err) { clearTimeout(timer); delete demoWaiters[key]; reject(err); }
      };
      if (token !== demoToken || !demoActive) demoWaiters[key].reject(new Error('demo cancelled'));
    });
  }
  function settleNative(kind, payload) {
    const key = kind + ':' + payload.step;
    const waiter = demoWaiters[key];
    if (!waiter) return;
    if (payload.ok === false) waiter.reject(new Error(payload.error || ('demo ' + kind + ' failed')));
    else waiter.resolve(payload);
  }
  function itemsFromWindows(windows) {
    return (windows || []).map(row => {
      const rect = row.rect || { x: 0, y: 0, w: 40, h: 40 };
      const app = row.app;
      ensureAppEntry(app);
      if (typeof row.appIcon === 'string' && row.appIcon) D.APPS[app].icon = row.appIcon;
      else if (!D.APPS[app].icon) D.APPS[app].icon = '../assets/icons/' + (app === 'safari' ? 'safari' : app) + '.png';
      const anchor = row.anchor || { x: rect.x + rect.w / 2, y: rect.y + 18 };
      return {
        target: {
          id: row.id, kind: 'win', app, title: row.title || '',
          rect, source: { x: anchor.x - 18, y: anchor.y - 18, w: 36, h: 36 },
          icon: { x: anchor.x, y: anchor.y }
        }
      };
    });
  }
  function placePointer(x, y) {
    const el = $('#demo-pointer');
    if (!el) return;
    el.style.left = x + 'px';
    el.style.top = y + 'px';
    el.style.opacity = '1';
  }
  async function movePointer(from, to, token) {
    const layer = $('#demo-layer');
    if (layer) layer.hidden = false;
    const cx = (from.x + to.x) / 2 + (to.y - from.y) * 0.18;
    const cy = (from.y + to.y) / 2 - (to.x - from.x) * 0.18;
    const dur = M.reduced ? 80 : SPDemoPlan.POINTER_MS;
    const t0 = performance.now();
    while (token === demoToken && demoActive) {
      const k = Math.min(1, (performance.now() - t0) / dur);
      const u = 1 - k;
      const x = u * u * from.x + 2 * u * k * cx + k * k * to.x;
      const y = u * u * from.y + 2 * u * k * cy + k * k * to.y;
      placePointer(x, y);
      if (k >= 1) break;
      await new Promise(r => requestAnimationFrame(r));
    }
    return { x: to.x, y: to.y };
  }
  function clickRipple(pt) {
    const layer = $('#demo-layer');
    if (!layer) return;
    const ripple = document.createElement('div');
    ripple.className = 'demo-ripple';
    ripple.style.left = pt.x + 'px';
    ripple.style.top = pt.y + 'px';
    layer.appendChild(ripple);
    setTimeout(() => ripple.remove(), 460);
  }
  function markWindow(rect) {
    const layer = $('#demo-layer');
    if (!layer || !rect) return;
    const mark = document.createElement('div');
    mark.className = 'demo-mark';
    mark.style.left = rect.x + 'px';
    mark.style.top = rect.y + 'px';
    mark.style.width = rect.w + 'px';
    mark.style.height = rect.h + 'px';
    layer.appendChild(mark);
  }
  function nextFrame() {
    return new Promise(resolve => requestAnimationFrame(() => resolve()));
  }
  async function clearDemoStage(fxh) {
    $('#mlayer')?.replaceChildren();
    $('#demo-layer')?.querySelectorAll('.demo-mark,.demo-ripple').forEach(n => n.remove());
    post({ action: 'demo-audio-stop', session });
    try { fxh?.dispose?.(); } catch (e) {}
    await nextFrame();
    await nextFrame();
    const started = performance.now();
    while ($('#perf')?.querySelector('.fxroot') && performance.now() - started < 360) await nextFrame();
    $('#perf')?.querySelectorAll('.fxroot').forEach(n => { try { n.remove(); } catch (e) {} });
    await nextFrame();
  }
  async function playDemoScene(type, planSafe, scale, token, cursor) {
    demoStep += 1;
    const prepareStep = demoStep;
    post({ action: 'demo-prepare', session, step: prepareStep, scene: type });
    const prepared = await waitNative('prepare', prepareStep, token);
    if (token !== demoToken || !demoActive) return { ok: false, cursor };
    const windows = prepared.windows || [];
    const selectRows = windows.filter((_, i) => i < (SPDemoPlan.SLOTS[type] || windows.length));
    const rows = selectRows.length ? selectRows : windows;
    let pointer = cursor;
    $('#demo-layer')?.querySelectorAll('.demo-mark').forEach(n => n.remove());
    for (const row of rows) {
      const anchor = row.anchor || { x: row.rect.x + row.rect.w / 2, y: row.rect.y + 18 };
      pointer = await movePointer(pointer, anchor, token);
      if (token !== demoToken || !demoActive) return { ok: false, cursor: pointer };
      clickRipple(anchor);
      markWindow(row.rect);
      SPClick.play('select');
      if (!await waitDemo(SPDemoPlan.CLICK_MS, token)) return { ok: false, cursor: pointer };
    }
    const items = itemsFromWindows(rows);
    const centre = SPDemoPlan.centreFor(planSafe, scale);
    const version = M.reduced ? 'reduced' : view.version;
    const run = demoRun = { type, items, centre, version, flights: [], cancelled: false };
    const fxh = run.fxh = SPFxHost.create(type, {
      host: $('#perf'), bind: demoBind(type, items, centre), muted: true, version,
      onEvent: (e, t) => {
        if (e === 'stopped' && run.finish) {
          run.audio = { scene: type, version, web_audio_muted: true, muted: !!view.mute };
          demoSceneAudio.push(run.audio);
          post({ action: 'demo-audio', session, scene: type, version, web_audio_muted: true, muted: !!view.mute });
          run.finish('stopped');
        }
      }
    });
    fxh.setPos(centre.x - SPFxHost.GEO.cx, centre.y - SPFxHost.GEO.cy);
    const slots = fxh.slots().map(e => M.local(e, deskEl));
    if (!M.reduced) {
      const C = D.TYPES[type];
      const rgb = h => { const n = parseInt(h.slice(1), 16); return `${n >> 16 & 255},${n >> 8 & 255},${n & 255}`; };
      items.forEach((it, i) => {
        const k = Math.min(i, Math.max(slots.length - 1, 0)), extra = i >= slots.length;
        run.flights.push(M.fly({
          layer: $('#mlayer'), src: D.APPS[it.target.app].icon, from: it.target.source,
          to: () => slots[k] || it.target.source, dur: 460, delay: i * 50, swell: 6,
          keep: !extra, fade: extra, trailColor: `rgba(${rgb(C.edge)},A)`
        }));
      });
      await Promise.all(run.flights.map(f => f.p));
    }
    if (run.cancelled || token !== demoToken || !demoActive) return { ok: false, cursor: pointer };
    fxh.show();
    run.flights.forEach(f => f.el.remove());
    demoStep += 1;
    const executeStep = demoStep;
    const playDone = new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('demo scene timeout')), 18000);
      run.finish = why => { clearTimeout(timer); resolve(why); };
      try {
        post({ action: 'demo-audio-play', session, scene: type, version, muted: !!view.mute, clips: demoClipPlan(type, version) });
        run.playing = fxh.play();
      } catch (e) { clearTimeout(timer); reject(e); }
    });
    const why = await playDone;
    if (run.cancelled || why === 'skip' || token !== demoToken || !demoActive) return { ok: false, cursor: pointer };
    await clearDemoStage(fxh);
    if (demoRun === run) demoRun = null;
    if (run.cancelled || token !== demoToken || !demoActive) return { ok: false, cursor: pointer };
    post({ action: 'demo-execute', session, step: executeStep, scene: type });
    const result = await waitNative('execute', executeStep, token);
    if (!result || result.ok === false) throw new Error(result?.error || 'demo execute failed');
    if (run.cancelled || token !== demoToken || !demoActive) return { ok: false, cursor: pointer };
    if (!await waitDemo(SPDemoPlan.OBSERVE_MS, token)) return { ok: false, cursor: pointer };
    return { ok: token === demoToken && demoActive, cursor: pointer };
  }
  async function runRecordingDemo(p) {
    const token = ++demoToken;
    demoGate?.cancel();
    const started = demoGate?.start();
    demoActive = true;
    demoStep = 0;
    demoSceneAudio = [];
    snapshot = Object.assign({}, p, { effectsOnly: true, demo: true });
    session = p.session;
    updateSettings(p);
    M.reduced = fx.reduced = !!((p.settings || p).reduced ?? p.reduced);
    closeAllLists(true);
    ctrl.picker.close(); ctrl.hint.remove(); ctrl.fx.clear(true); ctrl.fx.setActive(false);
    ctrl.selEl.hidden = true; ctrl.phase = 'playing'; ctrl.items = [];
    const safe = demoSafe(p);
    const scale = SPDemoPlan.scaleFor(safe.w, safe.h);
    document.documentElement.classList.add('demo-recording');
    document.documentElement.style.setProperty('--sp-demo-scale', String(scale));
    const layer = $('#demo-layer');
    if (layer) layer.hidden = false;
    post({ action: 'state', session, phase: 'playing', type: SPDemoPlan.ORDER[0], selected: [], demo: true });
    let cursor = { x: safe.x + safe.w * 0.18, y: safe.y + safe.h * 0.22 };
    placePointer(cursor.x, cursor.y);
    try {
      if (!await waitDemo(p.introMs || SPDemoPlan.INTRO_MS, token)) return;
      for (const type of SPDemoPlan.ORDER) {
        if (token !== demoToken || !demoActive) return;
        post({ action: 'state', session, phase: 'playing', type, selected: [], demo: true });
        const played = await playDemoScene(type, safe, scale, token, cursor);
        if (!played.ok) return;
        cursor = played.cursor;
        if (!await waitDemo(SPDemoPlan.GAP_MS, token)) return;
      }
      if (token !== demoToken || !demoActive) return;
      if (!await waitDemo(SPDemoPlan.OBSERVE_MS, token)) return;
      if (started != null) demoGate?.finish(started);
      leaveDemoChrome();
      post({ action: 'complete', session, type: 'revive', metrics: { demo: true, scenes: SPDemoPlan.ORDER.length, muted: !!view.mute, click_sound_on: !!SPClick.on, scene_audio: demoSceneAudio } });
      post({ action: 'state', session, phase: 'idle', type: 'revive', selected: [], demo: true });
    } catch (e) {
      if (token !== demoToken) return;
      stopDemoMedia();
      leaveDemoChrome();
      post({ action: 'error', session, message: String(e && e.stack || e) });
    }
  }

  window.SPDesktop = {
    updateSettings,
    beginDemo(p) {
      if (demoActive) { demoToken += 1; stopDemoMedia(); leaveDemoChrome(); }
      else if (ctrl.phase !== 'idle') this.cancel();
      runRecordingDemo(p);
    },
    demoPrepared(p) { if (p && p.session === session) settleNative('prepare', p); },
    demoResult(p) { if (p && p.session === session) settleNative('execute', p); },
    begin(p) {
      if (demoActive) this.cancel();
      if (ctrl.phase !== 'idle') this.cancel();
      closeAllLists(true);
      resetPrecheck();
      isTransitioning = !!p.transitioning;
      lastHintRect = null;
      session = p.session; completeMetrics = null;
      desk.history.clear(); desk.extraWindows.clear();
      snapshot = p; desk.update(p);
      updateSettings(p);
      M.reduced = fx.reduced = !!((p.settings || p).reduced ?? p.reduced);
      ctrl.pointer = p.pointer;
      if (p.intent === 'ai') {
        ctrl.items = [];
        ctrl.type = 'fusion';
        ctrl.at = { ...ctrl.pointer };
        ctrl.selEl.hidden = false;
        ctrl.fx.setActive(true);
        ctrl.fx.setType('fusion');
        ctrl.hint.show('fusion', ctrl.at);
        ctrl.hint.revealMark();
        ctrl.phase = 'selecting';
        SPClick.play('mode');
        state();
        ctrl.onMove();
      } else {
        ctrl.enter(p.hotkey || '⌃⌥Space');
      }
    },
    refresh(p) { if (p.session === session && ['picking', 'selecting'].includes(ctrl.phase)) refresh(p); },
    hotkey() {
      if (demoActive) { cancelDemo('hotkey'); return; }
      if (ctrl.phase !== 'idle') {
        closeAllLists(true);
        ctrl.toggle('快捷键');
      }
    },
    windowChoices(p) {
      if (!p || isTransitioning || p.session !== session || ctrl.phase !== 'selecting' || !multiSelectMode()) return;
      if (p.type != null && p.type !== ctrl.type) return;
      let meta = {};
      if (p.request != null) {
        const matchesPending = pendingWindowListReq
          && p.request === pendingWindowListReq.request
          && pendingWindowListReq.type === ctrl.type
          && (p.app ?? null) === pendingWindowListReq.app;
        const matchesActive = windowList && windowListData
          && p.request === windowListData.request
          && windowListData.type === ctrl.type
          && (p.app ?? null) === (windowListData.app ?? null);
        if (!matchesPending && !matchesActive) return;
        if (matchesPending) {
          meta = { anchor: pendingWindowListReq.anchor, dockRect: pendingWindowListReq.dockRect, fromShortcut: pendingWindowListReq.fromShortcut };
          pendingWindowListReq = null;
        } else if (matchesActive) {
          meta = { anchor: windowListAnchor, dockRect: windowListData.dockRect, fromShortcut: true };
        }
      } else {
        // Legacy tribute compatibility (request/type omitted).
        if (ctrl.type !== 'tribute' || isTransitioning) return;
        if (pendingWindowListReq && (p.app ?? null) === pendingWindowListReq.app) {
          meta = { anchor: pendingWindowListReq.anchor, dockRect: pendingWindowListReq.dockRect, fromShortcut: pendingWindowListReq.fromShortcut };
          pendingWindowListReq = null;
        }
      }
      if (p.apps) Object.assign(D.APPS, p.apps);
      if (p.app) ensureAppEntry(p.app);
      const rows = Array.isArray(p.rows) ? p.rows.filter(r => r && r.kind === 'win' && r.id) : [];
      for (const r of rows) desk.rememberWin(r);
      if (p.app && rows.length === 1 && !meta.fromShortcut) {
        const r = rows[0];
        const desktopWin = desk.windows.find(w => w.id === r.id);
        const isVisible = !r.minimized && !r.hidden && r.onScreen !== false && (r.visibleOnDesktop === true || !!desktopWin);
        if (isVisible) {
          const dockTarget = desk.dock.find(d => d.app === p.app);
          const pt = dockTarget?.icon || ctrl.pointer;
          const winTarget = desktopWin
            ? { ...desktopWin, risk: r.risk || desktopWin.risk }
            : (r.source?.w > 0 && r.rect?.w > 0 ? { ...r, icon: r.icon || centerOf(r.source), visible: r.visible || [r.rect] } : null);
          if (winTarget) {
            closeWindowList();
            if (ctrl.has(winTarget.id)) ctrl.remove(winTarget.id, pt);
            else ctrl.add(winTarget, pt, dockTarget ? { via: dockTarget } : {});
            return;
          }
        }
      }
      openWindowList(p, meta);
    },
    windowPreview(p) {
      if (!p || !windowList || !windowListData || !windowListData.isStrip) return;
      if (p.session !== session || ctrl.phase !== 'selecting') return;
      if (p.app !== windowListData.app) return;
      if (p.type != null && p.type !== ctrl.type) return;
      if (p.request !== windowListData.request) return;
      if (typeof p.id !== 'string' || !p.id || !isSafePreviewUrl(p.image)) return;
      const entry = windowListData.previewCards?.get(p.id);
      if (!entry || !entry.cardEl.isConnected || !entry.imgEl.isConnected) return;
      const { cardEl, imgEl } = entry;
      windowListData.loadedPreviewIds.add(p.id);
      imgEl.onload = () => {
        if (cardEl.isConnected) cardEl.classList.add('has-preview');
      };
      imgEl.onerror = () => {
        imgEl.onload = null;
        imgEl.onerror = null;
        imgEl.removeAttribute('src');
        if (cardEl.isConnected) cardEl.classList.remove('has-preview');
      };
      imgEl.src = p.image;
    },
    selectionDetails(p) {
      if (!p || p.session !== session || ctrl.phase !== 'selecting') return;
      if (p.apps) Object.assign(D.APPS, p.apps);
      if (!Array.isArray(p.selected) || p.selected.length !== ctrl.items.length) return;
      const matches = p.selected.every((s, idx) => {
        const t = ctrl.items[idx].target;
        return s && s.id === t.id && s.kind === t.kind && s.app === t.app;
      });
      if (!matches) return;
      if (Array.isArray(p.fusion?.scope)) {
        for (const s of p.fusion.scope) desk.rememberWin(s);
      }
      const wasLocating = locating && typeof p.located === 'boolean';
      if (wasLocating) {
        locating = false;
        locationFailed = !p.located;
        if (p.located) for (const item of ctrl.items) delete item.target.needsLocation;
      }
      precheck = { key: selectionKey(ctrl.items), data: p };
      actionHint();
      syncWindowList();
      syncScopeList();
      // Reveal changes in the close risk or the affected desktop before
      // allowing a close or same-screen cleanup.
      if (wasLocating && p.located && ctrl.type !== 'tribute' && ctrl.type !== 'ritual' && canLaunch()) {
        ctrl.launch('定位完成');
      }
    },
    key(key) {
      if (demoActive) {
        if (key === 'Escape') cancelDemo('Esc');
        return;
      }
      if (ctrl.phase === 'idle') return;
      if (key === 'Escape') {
        if (windowList || scopeList) {
          closeWindowList();
          closeScopeList();
          return;
        }
        ctrl.toggle('Esc');
        return;
      }
      if (ctrl.phase === 'picking') { ctrl.picker.key({ key }); return; }
      if (key === 'Enter') {
        if (normalMode()) { normalKey(key); return; }
        if (reviveMode()) { reviveKey(key); return; }
        if (scopeList) { scopeListKey(key); return; }
        ctrl.launch('Enter');
        return;
      }
      if ((key === 'w' || key === 'W') && multiSelectMode()) {
        openShortcutWindowStrip();
        return;
      }
      if (windowListKey(key) || scopeListKey(key) || normalKey(key) || reviveKey(key)) return;
      if (ctrl.phase === 'selecting' && /^[1-8]$/.test(key)) ctrl.setType(D.ORDER[+key - 1]);
    },
    cancel() {
      if (demoActive) { cancelDemo('cancel'); return; }
      closeAllLists(true);
      resetPrecheck();
      isTransitioning = false;
      lastHintRect = null;
      ctrl.skip('Esc');
      ctrl.exit('Esc', true);
      $('#sources').replaceChildren();
    },
  };

  document.addEventListener('contextmenu', e => e.preventDefault());
  post({ action: 'ready', width: SP_VIEWPORT.width, height: SP_VIEWPORT.height });
})();
