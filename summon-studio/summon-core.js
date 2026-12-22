/*
 * SummonPing · 召唤演出共用引擎（同调 / 超量 / 仪式 / 连接 / 通常 / 上级 / 死者苏生）
 * ------------------------------------------------------------------------------
 * 与已确认的 gx-fusion.js 保持同一套约定：
 *   - 叠加层 600×620 CSS px，演出中心 (300, 250)，R = 170 px；距离单位 R。
 *   - 画面是时间 t 的纯函数：可播放、慢放、拖动时间轴。
 *   - 层级（后 → 前）：back canvas（GLSL + 点粒子）→ DOM 道具 / 图标 → front canvas → 卡片。
 *   - 图标只做平移、等比缩放、提亮和淡出。
 *   - 声音：Duel Links 录音分离素材，WebAudio 原速分段调度；诊断数据与 GX 宿主一致。
 * 每类召唤是一个 scene 模块（scenes/*.js），在 window.SP_SCENES 注册。
 */
(function () {
  'use strict';
  const clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x));
  const lerp = (a, b, x) => a + (b - a) * x;
  const seg = (t, a, b) => clamp((t - a) / (b - a));
  const smooth = x => x * x * (3 - 2 * x);
  const E = {
    outCubic: x => 1 - Math.pow(1 - x, 3), inCubic: x => x * x * x, inQuad: x => x * x, outQuad: x => 1 - (1 - x) * (1 - x),
    inOutSine: x => -(Math.cos(Math.PI * x) - 1) / 2, inOutCubic: x => (x < 0.5 ? 4 * x * x * x : 1 - Math.pow(-2 * x + 2, 3) / 2),
    outExpo: x => (x >= 1 ? 1 : 1 - Math.pow(2, -10 * x)), outBack: x => { const c1 = 1.4, c3 = c1 + 1; return 1 + c3 * Math.pow(x - 1, 3) + c1 * Math.pow(x - 1, 2); },
  };
  const bump = (t, a, p, b) => (t <= a || t >= b ? 0 : t < p ? smooth((t - a) / (p - a)) : 1 - smooth((t - p) / (b - p)));
  const bez = (P0, P1, P2, P3, u) => { const m = 1 - u; return [0, 1].map(i => m * m * m * P0[i] + 3 * m * m * u * P1[i] + 3 * m * u * u * P2[i] + u * u * u * P3[i]); };
  function rng(seed) { let s = seed >>> 0; return () => { s = (s * 1664525 + 1013904223) >>> 0; return s / 4294967296; }; }
  const U = { clamp, lerp, seg, smooth, E, bump, bez, rng };

  const GEO = { W: 600, H: 620, cx: 300, cy: 250, R: 170 };
  const toPx = (x, y) => [GEO.cx + x * GEO.R, GEO.cy + y * GEO.R];

  // ---------- shared GLSL ----------
  const GLSL_HEAD = `#version 300 es
precision highp float;
uniform vec2 uRes; uniform vec2 uC; uniform float uR, uAA, uT;
out vec4 o;
float hash(vec2 p){p=fract(p*vec2(123.34,456.21));p+=dot(p,p+45.32);return fract(p.x*p.y);}
float noise(vec2 p){vec2 i=floor(p),f=fract(p);vec2 u=f*f*(3.-2.*f);
 return mix(mix(hash(i),hash(i+vec2(1,0)),u.x),mix(hash(i+vec2(0,1)),hash(i+vec2(1,1)),u.x),u.y);}
float fbm(vec2 p){float a=.5,s=0.;for(int i=0;i<4;i++){s+=a*noise(p);p=p*2.03+vec2(1.7,9.2);a*=.5;}return s;}
vec4 over(vec4 top, vec4 under){ return top + under*(1.-top.a); }
vec4 col4(vec3 c, float a){ a=clamp(a,0.,1.); return vec4(c*a,a); }
mat2 rot(float a){float c=cos(a),s=sin(a);return mat2(c,-s,s,c);}
// distance to an ellipse outline (centre c, semi-axes ab, rotation ang); returns signed-ish distance and the param angle
float sdEll(vec2 p, vec2 c, vec2 ab, float ang, out float phi){
  vec2 q = rot(-ang)*(p-c);
  phi = atan(q.y/ab.y, q.x/ab.x);
  float k = length(q/ab);
  vec2 g = q/(ab*ab);
  return (k-1.)/max(length(g),1e-4);
}
float sdSeg(vec2 p, vec2 a, vec2 b){ vec2 pa=p-a, ba=b-a; float h=clamp(dot(pa,ba)/max(dot(ba,ba),1e-8),0.,1.); return length(pa-ba*h); }
float line(float d, float w, float aa){ return 1.-smoothstep(w-aa, w+aa, abs(d)); }
vec2 P(){ vec2 px = vec2(gl_FragCoord.x, uRes.y-gl_FragCoord.y); return (px-uC)/uR; }
`;
  const VS_QUAD = `#version 300 es
in vec2 aP; void main(){ gl_Position = vec4(aP,0.,1.); }`;
  const VS_PTS = `#version 300 es
in vec4 aP; in vec4 aC; uniform vec2 uRes; uniform float uDpr;
out vec4 vC; out float vK;
void main(){
  vec2 c = aP.xy*uDpr/uRes*2.-1.; c.y=-c.y;
  gl_Position = vec4(c,0.,1.);
  float k = aP.w;
  gl_PointSize = max(aP.z*uDpr*(k>0.?(1.+k*2.2):1.),0.);
  vC = aC; vK = k;
}`;
  // aP.w > 0: soft star with spikes; = 0: soft dot; < 0: hollow square ("data cube" face, link)
  const FS_PTS = `#version 300 es
precision highp float;
in vec4 vC; in float vK; out vec4 o;
void main(){
  vec2 q = gl_PointCoord*2.-1.;
  if(vK<0.){
    float r = -vK; vec2 a = abs(rot2(q, r));
    float m = max(a.x,a.y);
    float edge = smoothstep(0.62,0.74,m)*(1.-smoothstep(0.86,0.98,m));
    float fill = (1.-smoothstep(0.70,0.80,m))*0.22;
    o = vC*clamp(edge+fill,0.,1.); return;
  }
  float sc = 1.+vK*2.2;
  vec2 qs = q*sc;
  float d = length(qs);
  float core = exp(-d*d*3.2);
  float spike = vK>0.? (exp(-abs(q.x)*22.)*exp(-abs(q.y)*2.6)+exp(-abs(q.y)*22.)*exp(-abs(q.x)*2.6))*0.9 : 0.;
  o = vC*clamp(core+spike,0.,1.);
}`.replace('precision highp float;', 'precision highp float;\nvec2 rot2(vec2 p,float a){float c=cos(a),s=sin(a);return vec2(c*p.x-s*p.y,s*p.x+c*p.y);}');

  function makeGL(canvas) {
    const gl = canvas.getContext('webgl2', { premultipliedAlpha: true, alpha: true, antialias: false, preserveDrawingBuffer: true });
    if (!gl) throw new Error('需要 WebGL2');
    const prog = (vs, fs) => {
      const p = gl.createProgram();
      for (const [type, src] of [[gl.VERTEX_SHADER, vs], [gl.FRAGMENT_SHADER, fs]]) {
        const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s);
        if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s) + '\n' + src.split('\n').map((l, i) => (i + 1) + ': ' + l).join('\n').slice(0, 4000));
        gl.attachShader(p, s);
      }
      gl.linkProgram(p);
      if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(p));
      const u = {}; const n = gl.getProgramParameter(p, gl.ACTIVE_UNIFORMS);
      for (let i = 0; i < n; i++) { const info = gl.getActiveUniform(p, i); u[info.name.replace('[0]', '')] = { loc: gl.getUniformLocation(p, info.name), type: info.type, size: info.size }; }
      return { p, u };
    };
    const quad = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, quad);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    return { gl, prog, quad, ptsBuf: gl.createBuffer() };
  }
  function setU(gl, pr, name, v) {
    const u = pr.u[name]; if (!u) return;
    if (typeof v === 'number') { gl.uniform1f(u.loc, v); return; }
    const a = v instanceof Float32Array ? v : new Float32Array(v);
    if (u.type === gl.FLOAT_VEC2) gl.uniform2fv(u.loc, a);
    else if (u.type === gl.FLOAT_VEC3) gl.uniform3fv(u.loc, a);
    else if (u.type === gl.FLOAT_VEC4) gl.uniform4fv(u.loc, a);
    else gl.uniform1fv(u.loc, a);
  }

  // ---------- hand bar layout (deterministic so icons can start exactly in their slots) ----------
  const HAND = { top: 478, cardW: 62, gap: 6, groupGap: 14, pad: 12, go: 66 };
  function layoutHand(hand) {
    let w = HAND.pad;
    const groups = hand.groups.map(g => { const gw = g.cards.length * HAND.cardW + (g.cards.length - 1) * HAND.gap; const r = { x: w, w: gw }; w += gw + HAND.groupGap; return r; });
    w += HAND.go - HAND.groupGap + 12 + HAND.pad;
    const left = GEO.cx - w / 2, slots = {};
    hand.groups.forEach((g, gi) => g.cards.forEach((c, ci) => {
      const cx = left + groups[gi].x + ci * (HAND.cardW + HAND.gap) + HAND.cardW / 2;
      slots[c.id || ('g' + gi + 'c' + ci)] = [(cx - GEO.cx) / GEO.R, (526 - GEO.cy) / GEO.R];
    }));
    return { w, left, groups, slots };
  }

  function cardHTML(c, icons) {
    const art = c.art ? `<img alt="" src="${icons[c.art] || c.art}">` : '';
    const stars = c.link ? `<div class="sp-card-lr">LINK-${c.link}</div>` : `<div class="sp-card-stars ${c.rank ? 'rank' : ''}">${'★'.repeat(c.stars || 0)}</div>`;
    const arrows = c.arrows ? `<div class="sp-arrows">${['tl', 't', 'tr', 'l', 'r', 'bl', 'b', 'br'].map(a => `<i class="a-${a}${c.arrows.includes(a) ? ' on' : ''}"></i>`).join('')}</div>` : '';
    return `<div class="sp-card-in">
      <div class="sp-card-name"><span>${c.name}</span><em>${c.badge}</em></div>${stars}
      <div class="sp-card-art">${art}</div>
      <div class="sp-card-text">${c.lines.map((l, i) => i === 0 ? `<b>${l}</b>` : `<span>${l}</span>`).join('')}</div>
    </div>${arrows}<div class="sp-card-light"></div>`;
  }

  // ---------- main factory ----------
  function createSummon(root, opts = {}) {
    const type = opts.type;
    const S = window.SP_SCENES[type];
    if (!S) throw new Error('未知召唤类型 ' + type);
    const icons = Object.assign({}, window.SP_ICONS || {}, opts.icons || {});
    const hand = layoutHand(S.hand);
    root.classList.add('spo', 'sp-' + type);
    root.style.width = GEO.W + 'px'; root.style.height = GEO.H + 'px';
    const handCards = S.hand.groups.map((g, gi) => `<div class="sp-g" style="left:${hand.groups[gi].x}px;width:${hand.groups[gi].w}px"><span class="sp-gl">${g.label}</span>${g.cards.map((c, ci) =>
      `<div class="sp-mc ${c.cls || ''}" data-id="${c.id || ''}" style="left:${ci * (HAND.cardW + HAND.gap)}px">${c.icon && c.fixed ? `<img alt="" src="${icons[c.icon]}">` : ''}${c.glyph ? `<i class="sp-glyph ${c.glyph}"></i>` : ''}<b>${c.name}</b><small>${c.sub || ''}</small></div>`).join('')}</div>`).join('');
    root.innerHTML = `
      <canvas class="sp-back"></canvas>
      <div class="sp-hand" aria-hidden="true" style="width:${hand.w}px;left:${hand.left}px">${handCards}<div class="sp-go">${S.hand.go || '召唤'}</div></div>
      ${(S.props || []).map((p, i) => `<div class="sp-prop sp-prop-${i} ${p.cls || ''}">${p.html || ''}</div>`).join('')}
      ${Object.keys(S.icons).map(k => `<img class="sp-ic" data-k="${k}" alt="" src="${icons[S.icons[k]]}">`).join('')}
      <canvas class="sp-front"></canvas>
      <div class="sp-after sp-after-${S.card.cls}"></div>
      <div class="sp-card sp-card-${S.card.cls}">${cardHTML(S.card, icons)}</div>`;
    const $ = s => root.querySelector(s);
    const el = {
      back: $('.sp-back'), front: $('.sp-front'), hand: $('.sp-hand'), go: $('.sp-go'), card: $('.sp-card'), cardLight: $('.sp-card-light'), after: $('.sp-after'),
      icons: {}, mc: {}, props: [...root.querySelectorAll('.sp-prop')],
    };
    root.querySelectorAll('.sp-ic').forEach(n => { el.icons[n.dataset.k] = n; });
    root.querySelectorAll('.sp-mc').forEach(n => { if (n.dataset.id) el.mc[n.dataset.id] = n; });

    const B = makeGL(el.back), F = makeGL(el.front);
    const pb = B.prog(VS_QUAD, GLSL_HEAD + S.back), pbp = B.prog(VS_PTS, FS_PTS);
    const pf = F.prog(VS_QUAD, GLSL_HEAD + S.front), pfp = F.prog(VS_PTS, FS_PTS);
    const state = { version: 'full', t: 0, tf: 0, zoom: 1, target: opts.target || [GEO.W + 260, -140], onEvent: opts.onEvent || (() => {}), fired: {} };
    let dpr = 1;
    function resize() {
      dpr = Math.min(3, (window.devicePixelRatio || 1) * state.zoom);
      for (const c of [el.back, el.front]) { c.width = Math.round(GEO.W * dpr); c.height = Math.round(GEO.H * dpr); }
    }
    resize();
    const ptsArr = new Float32Array(9000 * 8);
    let nPts = 0;
    const push = (x, y, size, kind, r, g, b, a) => {
      if (a <= 0.002 || nPts >= 9000) return;
      const o = nPts * 8; ptsArr[o] = x; ptsArr[o + 1] = y; ptsArr[o + 2] = size; ptsArr[o + 3] = kind;
      ptsArr[o + 4] = r * a; ptsArr[o + 5] = g * a; ptsArr[o + 6] = b * a; ptsArr[o + 7] = a; nPts++;
    };
    // push in R units
    const pushP = (x, y, size, kind, r, g, b, a) => push(GEO.cx + x * GEO.R, GEO.cy + y * GEO.R, size, kind, r, g, b, a);
    function drawQuad(G, pr, uni) {
      const gl = G.gl; gl.useProgram(pr.p);
      setU(gl, pr, 'uRes', [el.back.width, el.back.height]); setU(gl, pr, 'uC', [GEO.cx * dpr, GEO.cy * dpr]);
      setU(gl, pr, 'uR', GEO.R * dpr); setU(gl, pr, 'uAA', 1 / (GEO.R * dpr)); setU(gl, pr, 'uT', state.tf);
      for (const k in uni) setU(gl, pr, k, uni[k]);
      gl.bindBuffer(gl.ARRAY_BUFFER, G.quad);
      const loc = gl.getAttribLocation(pr.p, 'aP');
      gl.enableVertexAttribArray(loc); gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
      gl.drawArrays(gl.TRIANGLES, 0, 3); gl.disableVertexAttribArray(loc);
    }
    function drawPoints(G, pr) {
      if (!nPts) return;
      const gl = G.gl; gl.useProgram(pr.p);
      setU(gl, pr, 'uRes', [el.back.width, el.back.height]); setU(gl, pr, 'uDpr', dpr);
      gl.bindBuffer(gl.ARRAY_BUFFER, G.ptsBuf);
      gl.bufferData(gl.ARRAY_BUFFER, ptsArr.subarray(0, nPts * 8), gl.DYNAMIC_DRAW);
      const a0 = gl.getAttribLocation(pr.p, 'aP'), a1 = gl.getAttribLocation(pr.p, 'aC');
      gl.enableVertexAttribArray(a0); gl.vertexAttribPointer(a0, 4, gl.FLOAT, false, 32, 0);
      gl.enableVertexAttribArray(a1); gl.vertexAttribPointer(a1, 4, gl.FLOAT, false, 32, 16);
      gl.drawArrays(gl.POINTS, 0, nPts); gl.disableVertexAttribArray(a0); gl.disableVertexAttribArray(a1);
    }
    function clear(G) { const gl = G.gl; gl.viewport(0, 0, el.back.width, el.back.height); gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT); gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA); }

    // time warp: real playback time → scene ("full") time. Quick versions cut by remapping, never by
    // changing audio speed.
    function sceneTime(V, t) {
      const m = V.warp; if (!m) return t;
      if (t <= m[0][0]) return m[0][1];
      for (let i = 1; i < m.length; i++) if (t <= m[i][0]) return lerp(m[i - 1][1], m[i][1], (t - m[i - 1][0]) / (m[i][0] - m[i - 1][0]));
      return m[m.length - 1][1];
    }
    const ctx = { U, GEO, toPx, slots: hand.slots, pushP, push, S, targetP: () => [(state.target[0] - GEO.cx) / GEO.R, (state.target[1] - GEO.cy) / GEO.R] };

    function renderAt(t) {
      const V = S.versions[state.version];
      const F0 = S.versions.full;
      state.t = t;
      const tf = V.reduced ? t : sceneTime(V, t);
      state.tf = tf;
      // events (in scene time for full/quick; real time for reduced)
      const evs = V.reduced ? V.events : F0.events;
      for (const k in evs) if (tf >= evs[k] && !state.fired[k]) { state.fired[k] = 1; state.onEvent(k, t); }
      if (t >= V.dur && !state.fired.end) { state.fired.end = 1; state.onEvent('end', t); }

      // hand bar collapse
      const H0 = V.reduced ? V.hand : F0.hand;
      const hu = seg(tf, H0[0], H0[1]);
      el.hand.style.opacity = String(1 - E.inCubic(hu));
      el.hand.style.transform = `translate(0, ${E.inCubic(hu) * 18}px) scale(${1 - 0.06 * hu})`;
      el.go.classList.toggle('on', tf < 0.2 && tf >= 0);

      if (V.reduced) {
        el.back.style.opacity = el.front.style.opacity = '0';
        for (const k in el.icons) el.icons[k].style.opacity = '0';
        el.props.forEach(p => { p.style.opacity = '0'; });
        el.after.style.opacity = '0';
        cardDom(tf, V, null);
        return;
      }
      el.back.style.opacity = el.front.style.opacity = '1';
      const st = S.state(tf, ctx);

      // DOM: icons (translate + uniform scale + brightness + fade only)
      for (const k in el.icons) {
        const ic = st.icons[k], n = el.icons[k];
        if (!ic || ic.op <= 0.001) { n.style.opacity = '0'; continue; }
        const [x, y] = toPx(ic.x, ic.y);
        n.style.transform = `translate(${x}px, ${y}px) translate(-50%,-50%) scale(${ic.s / 44})`;
        n.style.opacity = String(ic.op);
        const br = ic.br || 1, gl = ic.glow || 0;
        n.style.filter = `brightness(${br}) saturate(${clamp(2 - br * 0.5, 0.3, 1.2)})${gl ? ` drop-shadow(0 0 ${gl}px ${ic.glowColor || 'rgba(255,255,255,.95)'})` : ''}`;
        n.style.zIndex = ic.front ? '3' : '';
      }
      for (const id in el.mc) el.mc[id].classList.toggle('empty', !!(st.emptySlots && st.emptySlots[id]));
      // DOM props (scene-specific mini cards, 3D card drops, …)
      (st.props || []).forEach((p, i) => { const n = el.props[i]; if (!n) return; n.style.opacity = String(p.op); n.style.transform = p.tf || ''; n.style.filter = p.filter || ''; if (p.cls !== undefined) n.dataset.state = p.cls; });

      clear(B); drawQuad(B, pb, st.back || {});
      nPts = 0; S.points && S.points(tf, ctx, st, 'back'); drawPoints(B, pbp);
      clear(F); drawQuad(F, pf, st.front || {});
      nPts = 0; S.points && S.points(tf, ctx, st, 'front'); drawPoints(F, pfp);
      cardDom(tf, F0, st.card);
    }

    function cardDom(t, V, ov) {
      const [c0, c1] = V.card, [h0, h1] = V.handoff;
      if (ov && ov.tf) { // scene-driven card (e.g. the normal-summon card drop)
        el.card.style.transform = ov.tf; el.card.style.opacity = String(ov.op); el.cardLight.style.opacity = String(ov.light || 0);
        el.after.style.opacity = String(ov.after || 0); el.after.style.transform = ov.afterTf || el.after.style.transform; return;
      }
      if (t < c0 || t > h1) { el.card.style.opacity = '0'; el.after.style.opacity = '0'; return; }
      const reduced = !!S.versions[state.version].reduced;
      const u = seg(t, c0, c1), hu = E.inCubic(seg(t, h0, h1));
      const sc = reduced ? 1 : lerp(1.16, 1, E.outCubic(u));
      const [tx, ty] = state.target;
      const x = lerp(GEO.cx, tx, hu), y = lerp(GEO.cy, ty, hu);
      el.card.style.transform = `translate(${x}px, ${y}px) translate(-50%,-50%) scale(${sc * lerp(1, 0.22, hu)})`;
      el.card.style.opacity = String(smooth(clamp(u * 4)) * (1 - smooth(seg(hu, 0.65, 1))));
      el.cardLight.style.opacity = String(reduced ? 0 : 1 - smooth(seg(u, 0.25, 1)));
      const au = seg(t, c1 - 0.06, c1 + 0.36);
      el.after.style.opacity = reduced ? '0' : String(au > 0 && au < 1 ? 0.85 * (1 - au) : 0);
      el.after.style.transform = `translate(${GEO.cx}px, ${GEO.cy}px) translate(-50%,-50%) scale(${1 + 0.32 * E.outCubic(au)})`;
    }

    // ---------- audio (same scheduling + diagnostics as the Mac-verified GX host) ----------
    const audio = { ctx: null, buf: {}, nodes: [], gain: null, muted: false, ready: null, meters: {}, peaks: { sfx: 0, voice: 0, mixed: 0 }, clips: [] };
    async function initAudio() {
      if (audio.ready) return audio.ready;
      audio.ready = (async () => {
        const Ctx = window.AudioContext || window.webkitAudioContext;
        const src = (window.SP_AUDIO || {})[type];
        if (!Ctx || !src) return;
        audio.ctx = (window.SP_SHARED_AUDIO_CTX = window.SP_SHARED_AUDIO_CTX || new Ctx());
        audio.gain = audio.ctx.createGain();
        for (const name of ['sfx', 'voice', 'mixed']) { const m = audio.ctx.createAnalyser(); m.fftSize = 256; audio.meters[name] = m; }
        audio.meters.sfx.connect(audio.gain); audio.meters.voice.connect(audio.gain);
        audio.gain.connect(audio.meters.mixed); audio.meters.mixed.connect(audio.ctx.destination);
        const dec = async b64 => { const bin = atob(b64); const u8 = new Uint8Array(bin.length); for (let i = 0; i < bin.length; i++) u8[i] = bin.charCodeAt(i); return audio.ctx.decodeAudioData(u8.buffer); };
        audio.buf.sfx = await dec(src.sfx); audio.buf.voice = await dec(src.voice);
      })();
      return audio.ready;
    }
    function stopAudio(tail = 0) {
      const ctxA = audio.ctx;
      for (const n of audio.nodes) {
        try {
          if (tail > 0 && ctxA && n.g) { const now = ctxA.currentTime; n.g.gain.cancelScheduledValues(now); n.g.gain.setValueAtTime(n.g.gain.value, now); n.g.gain.linearRampToValueAtTime(0, now + tail); n.s.stop(now + tail + 0.01); }
          else n.s.stop();
        } catch (e) {}
      }
      audio.nodes = [];
    }
    function scheduleAudio(V, fromT, t0) {
      stopAudio();
      if (!audio.ctx || audio.muted) return;
      const ctxA = audio.ctx;
      audio.clips = []; audio.peaks = { sfx: 0, voice: 0, mixed: 0 };
      const clip = (role, buf, c) => {
        let { at, from, to } = c; const gainV = c.gain ?? (role === 'voice' ? 1 : 0.85);
        const fadeIn = c.fadeIn ?? 0.012, fadeOut = c.fadeOut ?? 0.04;
        if (to <= from) return;
        let startAt = at, off = from;
        if (fromT > at) { off += fromT - at; startAt = fromT; }
        if (off >= to) return;
        const s = ctxA.createBufferSource(); s.buffer = buf;
        const g = ctxA.createGain(); s.connect(g); g.connect(audio.meters[role]);
        const when = t0 + (startAt - fromT), len = to - off;
        g.gain.setValueAtTime(0, when);
        g.gain.linearRampToValueAtTime(gainV, when + Math.max(fadeIn, 0.005));
        g.gain.setValueAtTime(gainV, when + Math.max(len - fadeOut, 0.01));
        g.gain.linearRampToValueAtTime(0, when + len);
        s.start(when, off, len); audio.nodes.push({ s, g });
        const record = { role, scene_at: startAt, source_from: off, source_to: to, scene_end: startAt + len, gain: gainV, ended: false, note: c.note || '' };
        audio.clips.push(record); s.onended = () => { record.ended = true; };
      };
      for (const c of V.voice || []) clip('voice', audio.buf.voice, c);
      for (const c of V.sfx || []) clip('sfx', audio.buf.sfx, c);
    }
    const meterSamples = new Float32Array(256);
    function measureAudio() { for (const name of Object.keys(audio.meters)) { audio.meters[name].getFloatTimeDomainData(meterSamples); for (const v of meterSamples) audio.peaks[name] = Math.max(audio.peaks[name], Math.abs(v)); } }

    // ---------- playback ----------
    const play = { on: false, rate: 1, t0: 0, from: 0, raf: 0, loop: false };
    let frameStamp = 0, frameIntervals = [];
    function audibleContextTime(ctx) {
      // Use the device latency estimate when supplied; keep scheduling on the raw context clock.
      if (Number.isFinite(ctx.outputLatency) && ctx.outputLatency > 0) {
        return Math.max(0, ctx.currentTime - (ctx.baseLatency || 0) - ctx.outputLatency);
      }
      if (typeof ctx.getOutputTimestamp === 'function') {
        const stamp = ctx.getOutputTimestamp();
        if (stamp.contextTime > 0 && stamp.performanceTime > 0) {
          return Math.min(ctx.currentTime, stamp.contextTime + Math.max(0, performance.now() - stamp.performanceTime) / 1000);
        }
      }
      return Math.max(0, ctx.currentTime - (ctx.baseLatency || 0) - (ctx.outputLatency || 0));
    }
    function clock() {
      if (play.rate === 1 && audio.ctx && !audio.muted && audio.buf.sfx) return Math.max(play.from, play.from + (audibleContextTime(audio.ctx) - play.t0));
      return play.from + (performance.now() / 1000 - play.t0) * play.rate;
    }
    function frame() {
      if (!play.on) return;
      const stamp = performance.now(); if (frameStamp) frameIntervals.push(stamp - frameStamp); frameStamp = stamp; measureAudio();
      const V = S.versions[state.version];
      const t = clock();
      if (t >= V.dur) {
        if (play.loop) { start(0); return; }
        renderAt(V.dur); play.on = false; state.onEvent('stopped', V.dur); return;
      }
      renderAt(t); state.onEvent('tick', t);
      play.raf = requestAnimationFrame(frame);
    }
    async function start(from = 0) {
      cancelAnimationFrame(play.raf);
      if (from === 0) state.fired = {};
      frameStamp = 0; frameIntervals = [];
      const V = S.versions[state.version];
      const withAudio = play.rate === 1 && !audio.muted;
      if (withAudio) { await initAudio(); if (audio.ctx && audio.ctx.state === 'suspended') await audio.ctx.resume(); }
      play.from = from; play.on = true;
      state.onEvent('start', from);
      if (withAudio && audio.ctx && audio.buf.sfx) { play.t0 = audio.ctx.currentTime + 0.03; scheduleAudio(V, from, play.t0); }
      else { stopAudio(); play.t0 = performance.now() / 1000; }
      play.raf = requestAnimationFrame(frame);
    }
    function diagnostics() {
      const avg = frameIntervals.reduce((a, b) => a + b, 0) / Math.max(1, frameIntervals.length);
      return {
        type, version: state.version, time: state.t, scene_time: state.tf, duration: S.versions[state.version].dur, playing: play.on, rate: play.rate,
        average_fps: avg ? 1000 / avg : 0, frame_count: frameIntervals.length,
        canvas: { css_width: GEO.W, css_height: GEO.H, pixel_width: el.back.width, pixel_height: el.back.height, alpha: B.gl.getContextAttributes().alpha },
        root_background: getComputedStyle(document.documentElement).backgroundColor, overlay: !!window.GX_OVERLAY, material_warp: false, game_video: false,
        audio: {
          state: audio.ctx?.state || 'not initialized', muted: audio.muted, peaks: { ...audio.peaks }, scheduled_clips: audio.clips.map(c => ({ ...c })),
          background_music: false, sample_rate: audio.ctx?.sampleRate || null, base_latency_ms: (audio.ctx?.baseLatency || 0) * 1000, output_latency_ms: (audio.ctx?.outputLatency || 0) * 1000,
          visual_clock: 'Reported audio output latency with output timestamp fallback', visual_latency_compensation_ms: audio.ctx ? Math.max(0, audio.ctx.currentTime - audibleContextTime(audio.ctx)) * 1000 : 0, acoustic_loopback_verified: false,
        },
      };
    }
    const api = {
      type, scene: S, GEO,
      get VERSIONS() { return S.versions; },
      setVersion(v) { state.version = v; state.fired = {}; this.stop(); renderAt(0); },
      get version() { return state.version; },
      get t() { return state.t; },
      get playing() { return play.on; },
      play(v, from = 0) { if (v) state.version = v; return start(from); },
      stop() { play.on = false; cancelAnimationFrame(play.raf); stopAudio(0.06); },
      seek(t) {
        play.on = false; cancelAnimationFrame(play.raf); stopAudio(0.06); state.fired = {};
        const V = S.versions[state.version]; const tf = V.reduced ? t : sceneTime(V, t);
        const evs = V.reduced ? V.events : S.versions.full.events; for (const k in evs) if (tf >= evs[k]) state.fired[k] = 1;
        if (t >= V.dur) state.fired.end = 1; renderAt(t);
      },
      skip() { const V = S.versions[state.version]; stopAudio(0.08); play.on = false; cancelAnimationFrame(play.raf); const h = V.reduced ? V.handoff[0] : inverseTime(V, S.versions.full.handoff[0]); start(h).then(() => stopAudio(0.08)); },
      setRate(r) { const t = state.t; const was = play.on; play.rate = r; if (was) start(t); },
      setMuted(m) { audio.muted = m; if (play.on) start(state.t); },
      setLoop(l) { play.loop = l; },
      setZoom(z) { state.zoom = z; resize(); renderAt(state.t); },
      setTarget(x, y) { state.target = [x, y]; },
      sceneTime: t => sceneTime(S.versions[state.version], t),
      initAudio, renderAt, diagnostics, slots: hand.slots,
    };
    function inverseTime(V, tf) { if (!V.warp) return tf; const m = V.warp; for (let i = 1; i < m.length; i++) if (tf <= m[i][1]) return lerp(m[i - 1][0], m[i][0], (tf - m[i - 1][1]) / ((m[i][1] - m[i - 1][1]) || 1)); return V.dur; }
    renderAt(0);
    return api;
  }

  window.SPCore = { createSummon, GEO, U, toPx };
  window.SP_SCENES = window.SP_SCENES || {};
})();
