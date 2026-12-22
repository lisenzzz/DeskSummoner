/* Performance host + binding layer (control layer only — summon-studio files are read-only).
 * Creates the frozen 600×620 performance, hides its demo hand bar, rewrites the card so it only expresses
 * this summon (type, selected apps, art made of the selected icons) and exposes the icon material slots as the
 * landing rects for the desktop → performance hand-off. Slot icons are rendered at t=0 after seek(0), so a copy
 * landing exactly on a slot can be swapped for the engine's own icon in one frame. */
(function () {
  const GEO = { W: 600, H: 620, cx: 300, cy: 250 };
  const escapeHTML = value => String(value).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  function slotKeys(type) { return type === 'fusion' ? ['a', 'b'] : Object.keys(window.SP_SCENES[type].icons); }
  function artHTML(icons) {
    const n = Math.min(3, icons.length), s = n === 1 ? 60 : n === 2 ? 46 : 38, ov = n === 1 ? 0 : Math.round(s * 0.28);
    return icons.slice(0, n).map((src, i) => `<img alt="" src="${src}" style="width:${s}px;height:${s}px;margin-left:${i ? -ov : 0}px;transform:rotate(${n === 1 ? 0 : (i - (n - 1) / 2) * 8}deg) translateY(${n === 3 && i === 1 ? -6 : 0}px);position:relative;z-index:${i === 1 && n === 3 ? 2 : 1}">`).join('');
  }
  function create(type, o) {
    const root = document.createElement('div'); root.className = 'fxroot'; root.style.left = '0px'; root.style.top = '0px'; root.style.visibility = 'hidden';
    o.host.appendChild(root);
    const inner = document.createElement('div'); root.appendChild(inner);
    const opts = { onEvent: (n, t) => o.onEvent && o.onEvent(n, t) };
    const b = o.bind;
    let api;
    if (type === 'fusion') { opts.icons = { a: b.slots[0], b: b.slots[1] || b.slots[0], ai: b.slots[0] }; api = window.GXFusion.createFusion(inner, opts); }
    else { opts.icons = window.SP_ICONS; api = window.SPCore.createSummon(inner, Object.assign({ type }, opts)); }
    const keys = slotKeys(type);
    const slotEl = k => type === 'fusion' ? inner.querySelector('.gx-ic-' + k) : inner.querySelector(`img.sp-ic[data-k="${k}"]`);
    const q = s => inner.querySelector(s);
    const lines = b.lines.map((l, i) => i ? `<span>${escapeHTML(l)}</span>` : `<b>${escapeHTML(l)}</b>`).join('');
    if (type === 'fusion') {
      q('.gx-card-name span').textContent = b.name;
      q('.gx-card-text').innerHTML = lines;
      q('.gx-card-art').innerHTML = artHTML(b.slots);
      inner.querySelectorAll('.gx-spell b, .gx-mc-spell b').forEach(n => { n.textContent = b.spell; });
    } else {
      if (q('.sp-card-name span')) q('.sp-card-name span').textContent = b.name;
      if (q('.sp-card-text')) q('.sp-card-text').innerHTML = lines;
      if (q('.sp-card-art')) q('.sp-card-art').innerHTML = artHTML(b.slots);
      if (b.link) { const lr = q('.sp-card-lr'); if (lr) lr.textContent = 'LINK-' + b.link.n; inner.querySelectorAll('.sp-arrows i').forEach(i => { const k = [...i.classList].find(c => c.startsWith('a-')).slice(2); i.classList.toggle('on', b.link.arrows.includes(k)); }); }
    }
    // slot i shows selected icon i; unused slots are hidden (never filled with a stand-in app)
    keys.forEach((k, i) => { const n = slotEl(k); if (!n) return; if (b.slots[i]) n.src = b.slots[i]; else n.style.visibility = 'hidden'; });
    if (o.muted) api.setMuted(true);
    api.setVersion(o.version || 'full'); api.seek(0);
    return {
      api, root, type, keys,
      used: Math.min(keys.length, b.slots.length),
      slots: () => keys.slice(0, b.slots.length).map(slotEl).filter(Boolean),
      centre: () => ({ x: parseFloat(root.style.left) + GEO.cx, y: parseFloat(root.style.top) + GEO.cy }),
      setPos(x, y) { root.style.left = x + 'px'; root.style.top = y + 'px'; },
      show() { root.style.visibility = ''; },
      play() { return api.play(api.version, 0); },
      dispose() {
        try { api.stop(); } catch (e) {}
        root.classList.add('out');
        setTimeout(() => { root.querySelectorAll('canvas').forEach(cv => { try { const gl = cv.getContext('webgl2') || cv.getContext('webgl'); const x = gl && gl.getExtension('WEBGL_lose_context'); x && x.loseContext(); } catch (e) {} }); root.remove(); }, 280);
      },
    };
  }
  window.SPFxHost = { create, GEO, slotKeys };
})();
