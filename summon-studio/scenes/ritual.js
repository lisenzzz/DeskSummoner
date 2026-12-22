/* 仪式召唤 · 依据 Duel Links 原片（silent-v05/ritual.mp4）
 * 原片分镜：仪式魔法卡展开为地面青色法阵 → 阵周燃起紫色祭焰 → 上方巨大的淡紫灵体降下 → 化为月牙状旋流环绕祭焰 →
 *          灵体旋入阵心、画面泛白 → 阵心升起粉白光柱 → 白场 → 仪式怪兽登场。
 * 本实现：场景配方「专注写作」= 仪式魔法；祭品 = 视频 / 聊天 / 邮件窗口（关闭）；仪式卡登场后进入「仪式中」状态。
 * 灵体不是刚性贴图：大块灵体（fbm 轮廓）→ 两条有体积的丝带（沿螺旋下降、内部流纹、尾部撕裂消散）→ 汇入阵心。
 */
(function () {
  const { U } = window.SPCore; const { clamp, lerp, seg, smooth, E, bump, bez } = U;
  const FC = [0, 0.42], K = 0.34, RC = 0.92, RF = 0.80;
  const FL_ANG = [0, 1, 2, 3, 4, 5].map(i => -Math.PI / 2 + i * Math.PI / 3 + Math.PI / 6);
  const FL_ICON = { a: 2, b: 0, c: 4 };            // which flame each sacrifice lands in
  const T = {
    hand: [0.02, 0.28], spell: [0.0, 0.40], circle: [0.24, 0.70],
    fly: { a: [0.30, 0.70], b: [0.38, 0.78], c: [0.46, 0.86] }, burnLen: 0.34,
    veil: [0.66, 1.20], ribbons: [0.86, 1.62], halo: [0.78, 1.50], absorb: [1.36, 1.62], haze: [1.42, 1.52, 1.66],
    pillar: [1.55, 1.76], flare: [2.30, 2.46], whiteHold: 0.14, dissolve: 0.28,
    card: [2.50, 2.84], handoff: [2.96, 3.30], windowAt: 3.12, dur: 3.34,
  };
  const flPos = i => [FC[0] + Math.cos(FL_ANG[i]) * RF, FC[1] + Math.sin(FL_ANG[i]) * RF * K];
  const flIgnite = i => { for (const k in FL_ICON) if (FL_ICON[k] === i) return T.fly[k][1]; return 0.56 + 0.06 * i; };

  // spirit ribbon point: s = 0 head … 1 tail
  function ribbon(j, s, t) {
    const u = seg(t, T.ribbons[0], T.absorb[1]);
    const desc = E.inOutSine(u);
    const tt = t - s * 0.62;
    const phi = (j ? Math.PI : 0) + 2.2 * tt + 3.4 * Math.pow(u, 1.6) - s * 0.55;
    const h = lerp(0.95, 0.08, desc) + s * 0.30 * (1 - desc) + 0.06 * Math.sin(tt * 3 + j);
    const rho = lerp(0.82, 0.05, Math.pow(desc, 1.4)) * (1 + 0.12 * Math.sin(s * 3 + t * 2));
    return [FC[0] + rho * Math.cos(phi), FC[1] + K * rho * Math.sin(phi) - h, Math.sin(phi)];
  }

  const scene = {
    key: 'ritual', name: '仪式召唤', color: '#5b8fdc',
    hand: { go: '仪式', groups: [
      { label: '仪式魔法', cards: [{ id: 'r', name: '专注写作', sub: '场景配方', cls: 'ritualspell', glyph: 'recipe' }] },
      { label: '祭品 · 关闭', cards: [{ id: 'a', name: '视频', sub: '★3', cls: 'tribute' }, { id: 'b', name: '聊天', sub: '★2', cls: 'tribute' }, { id: 'c', name: '邮件', sub: '★1', cls: 'tribute' }] },
      { label: '打开', cards: [{ id: 'n', name: '备忘录', sub: '入口', icon: 'notes', fixed: true }, { id: 'd', name: '代码', sub: '入口', icon: 'code', fixed: true }] },
    ] },
    icons: { a: 'video', b: 'chat', c: 'mail' },
    props: [{ cls: 'sp-mini ritualspell', html: '<i></i><span>专注写作</span>' }],
    card: { cls: 'ritual', name: '专注写作', badge: '仪式', stars: 6, art: 'notes', lines: ['【场景／仪式】', '关闭：视频 · 聊天 · 邮件', '打开：备忘录 · 代码 · 勿扰'] },
    T,
    versions: {
      full: {
        dur: T.dur, hand: T.hand, card: T.card, handoff: T.handoff,
        events: { consume: 1.12, result: 2.66, window: T.windowAt },
        voice: [{ at: 0.10, from: 0, to: 1.927, note: '暗游戏「モンスターを儀式召喚！」' }],
        sfx: [{ at: 0.0, from: 0.0, to: 1.40, fadeOut: 0.06, note: '原片 0.00–1.40 法阵 · 祭焰 · 灵体' },
              { at: 1.40, from: 1.60, to: 3.44, fadeIn: 0.06, fadeOut: 0.3, note: '原片 1.60–3.44 光柱 → 白场' }],
        lanes: [['仪式魔法 · 法阵', 0.0, 0.70], ['祭品入阵 · 祭焰', 0.30, 1.20], ['灵体降下', 0.66, 1.20], ['灵体旋流', 0.86, 1.62], ['汇入 · 光柱', 1.36, 2.46], ['白场', 2.46, 2.90], ['仪式卡', 2.50, 2.96], ['仪式中', 2.96, 3.34]],
        words: [['モンスターを', 0.20, 0.55], ['儀式', 0.98, 1.40], ['召喚！', 1.45, 1.95]],
        refMap: [[0, 0], [0.24, 0.2], [0.70, 0.55], [0.86, 0.85], [1.36, 1.3], [1.55, 1.72], [2.30, 2.45], [2.62, 2.9], [3.34, 3.42]],
      },
      quick: {
        dur: 1.92,
        warp: [[0, 0], [0.20, 0.30], [0.40, 0.72], [0.70, 1.22], [0.92, 1.55], [1.30, 2.30], [1.45, 2.50], [1.62, 2.84], [1.92, 3.34]],
        voice: [{ at: 0.40, from: 0.85, to: 1.927, note: '只用「儀式召喚！」，原速' }],
        sfx: [{ at: 0.0, from: 0.20, to: 0.95, fadeOut: 0.05, note: '原片 0.20–0.95 法阵 · 祭焰' }, { at: 0.80, from: 1.60, to: 2.75, fadeIn: 0.05, fadeOut: 0.3, note: '原片 1.60–2.75 光柱' }],
        words: [['儀式', 0.45, 0.85], ['召喚！', 0.90, 1.40]],
        refMap: [[0, 0], [0.40, 0.55], [0.70, 1.1], [0.92, 1.72], [1.45, 2.6], [1.92, 3.42]],
      },
      reduced: { dur: 0.9, reduced: true, hand: [0, 0.2], card: [0.12, 0.42], handoff: [0.55, 0.88], events: { consume: 0.2, result: 0.5, window: 0.66 },
        voice: [{ at: 0.0, from: 0.85, to: 1.927 }], sfx: [] },
    },

    state(t, ctx) {
      const { slots } = ctx;
      const tw = T.flare[1] + T.whiteHold, dis = seg(t, tw, tw + T.dissolve);
      const end = 1 - smooth(seg(t, tw, tw + T.dissolve));
      const circleA = smooth(seg(t, T.circle[0], T.circle[0] + 0.12)) * end;
      const draw = E.inOutSine(seg(t, T.circle[0], T.circle[1]));
      const absorb = E.inCubic(seg(t, T.absorb[0], T.absorb[1]));
      // flames: vec4(x, y, height, intensity)
      const fl = [];
      for (let i = 0; i < 6; i++) {
        const [x, y] = flPos(i), ig = flIgnite(i);
        const on = smooth(seg(t, ig - 0.02, ig + 0.12)) * (1 - smooth(seg(t, T.absorb[0] + 0.05, T.absorb[1] + 0.02)));
        const pull = absorb * 0.7;
        fl.push(lerp(x, FC[0], pull), lerp(y, FC[1], pull), 0.34 * (1 + 0.25 * bump(t, ig, ig + 0.1, ig + 0.4)) * (1 - absorb * 0.6), on);
      }
      // ribbons (sampled for the distance-field shader)
      const rb = [], rbd = [];
      const ribA = smooth(seg(t, T.ribbons[0], T.ribbons[0] + 0.18)) * (1 - smooth(seg(t, T.absorb[1] - 0.12, T.absorb[1] + 0.02)));
      for (let j = 0; j < 2; j++) for (let i = 0; i < 16; i++) { const q = ribbon(j, i / 15, t); rb.push(q[0], q[1]); rbd.push(q[2]); }
      const veilY = lerp(-1.25, -0.25, E.inOutSine(seg(t, T.veil[0], T.veil[1])));
      const veilA = smooth(seg(t, T.veil[0], T.veil[0] + 0.14)) * (1 - smooth(seg(t, T.veil[1] - 0.22, T.veil[1] + 0.06)));
      const pillarH = E.outCubic(seg(t, T.pillar[0], T.pillar[1]));
      const flare = E.outCubic(seg(t, T.flare[0], T.flare[1]));
      const icons = {};
      for (const k of ['a', 'b', 'c']) {
        const S0 = slots[k], [f0, f1] = T.fly[k], tgt = flPos(FL_ICON[k]);
        const u = E.inOutCubic(seg(t, f0, f1));
        const p = t < f0 ? S0 : bez(S0, [S0[0], S0[1] - 0.9], [tgt[0], tgt[1] - 0.8], [tgt[0], tgt[1] - 0.10], u);
        const burn = seg(t, f1 + 0.04, f1 + 0.04 + T.burnLen);
        icons[k] = { x: p[0], y: p[1] - 0.05 * burn, s: lerp(34, 30, u) * (1 - 0.25 * burn), op: 1 - smooth(seg(burn, 0.45, 1)), br: 1 + 2.2 * smooth(burn), glow: 3 + 6 * burn, glowColor: 'rgba(210,140,255,.95)' };
      }
      // recipe (ritual spell) card rises to the centre then lies down into the floor
      const su = seg(t, T.spell[0], T.spell[1]);
      const sp0 = ctx.toPx(...slots.r), sp1 = ctx.toPx(FC[0], FC[1]);
      const mv = E.inOutCubic(seg(su, 0, 0.62)), lay = E.inOutCubic(seg(su, 0.55, 1));
      const px = lerp(sp0[0], sp1[0], mv), py = lerp(sp0[1] - 10, sp1[1] - 40 * (1 - lay), mv);
      const props = [{ op: su <= 0 ? 0 : 1 - smooth(seg(su, 0.80, 1)), tf: `translate(${px}px, ${py}px) translate(-50%,-50%) perspective(400px) rotateX(${68 * lay}deg) scale(${1 + 0.4 * lay})`, filter: `brightness(${1 + 2 * lay})` }];
      return {
        icons, props, emptySlots: { r: t >= T.spell[0] + 0.01, a: t >= T.fly.a[0], b: t >= T.fly.b[0], c: t >= T.fly.c[0] },
        back: { uCircA: circleA, uDraw: draw, uRot: t * 0.25, uFloor: smooth(seg(t, T.pillar[0] - 0.1, T.pillar[1])) * end, uVeilY: veilY, uVeilA: veilA, uVeilTear: seg(t, T.veil[0] + 0.2, T.veil[1]) },
        front: {
          uFl: fl, uRb: rb, uRbD: rbd, uRibA: ribA, uRibW: 0.19 * (1 - 0.5 * absorb), uErode: seg(t, T.absorb[0] - 0.2, T.absorb[1]),
          uHalo: smooth(seg(t, T.halo[0], T.halo[0] + 0.15)) * (1 - smooth(seg(t, T.halo[1] - 0.15, T.halo[1]))), uHaloRot: t * 2.4,
          uHaze: 0.5 * bump(t, ...T.haze),
          uPilH: pillarH, uPilW: 0.27 * (1 + 0.45 * flare), uPilA: (t >= T.pillar[0] ? 1 : 0) * (1 - smooth(seg(t, tw, tw + T.dissolve))),
          uWhite: t >= T.flare[1] && dis < 1 ? 1 : 0, uWhiteRamp: flare, uDis: dis <= 0 ? -0.2 : lerp(0, 1.4, E.inOutSine(dis)),
        },
        _rb: rb, _ribA: ribA,
      };
    },

    points(t, ctx, st, layer) {
      const { pushP } = ctx;
      if (!this._P) { const r = U.rng(5); this._P = { emb: Array.from({ length: 260 }, () => [r(), r(), r(), r()]), mote: Array.from({ length: 200 }, () => [r(), r(), r(), r()]), wisp: Array.from({ length: 220 }, () => [r(), r(), r(), r()]) }; }
      const P = this._P;
      if (layer === 'back') {
        // sparkles on the drawn circle
        const ca = st.back.uCircA; if (ca <= 0) return;
        P.mote.slice(0, 90).forEach(d => {
          const th = d[0] * Math.PI * 2 + t * 0.25, r = 0.92 - d[1] * 0.08;
          if ((((th + Math.PI / 2) % (2 * Math.PI)) + 2 * Math.PI) % (2 * Math.PI) > st.back.uDraw * Math.PI * 2) return;
          pushP(FC[0] + Math.cos(th) * r, FC[1] + Math.sin(th) * r * K, 1.4 + 1.4 * d[2], d[3] > 0.85 ? 0.6 : 0, 0.7, 1, 1, ca * (0.4 + 0.6 * Math.sin(t * 9 + d[3] * 20) ** 2));
        });
        return;
      }
      // embers rising from the flames
      const fl = st.front.uFl;
      P.emb.forEach((d, i) => {
        const f = i % 6, on = fl[f * 4 + 3]; if (on <= 0.01) return;
        const life = 0.6 + 0.5 * d[0], age = ((t * (0.9 + d[1]) + d[2] * 5) % life);
        const x = fl[f * 4] + (d[3] - 0.5) * 0.12 + Math.sin(t * 4 + d[0] * 9) * 0.02, y = fl[f * 4 + 1] - 0.05 - age * 0.55;
        pushP(x, y, 2.2 * (1 - age / life) + 0.5, 0, 0.85, 0.5, 1, on * (1 - age / life) * 0.9);
      });
      // wisps torn from the spirit ribbon tails
      if (st._ribA > 0) {
        const rb = st._rb;
        P.wisp.forEach(d => {
          const j = d[0] < 0.5 ? 0 : 1, i = 8 + Math.floor(d[1] * 7);
          const age = (t * 1.2 + d[2] * 3) % 0.7;
          const x = rb[(j * 16 + i) * 2] + (d[3] - 0.5) * 0.18 + age * 0.08, y = rb[(j * 16 + i) * 2 + 1] - age * 0.25;
          pushP(x, y, 2.4 * (1 - age / 0.7), 0, 0.92, 0.85, 1, st._ribA * (1 - age / 0.7) * 0.75);
        });
      }
      // motes rising in the pillar
      const pa = st.front.uPilA * st.front.uPilH;
      if (pa > 0) P.mote.forEach(d => {
        const y = FC[1] - ((d[0] + t * (0.5 + d[1])) % 1) * 1.85, x = (d[2] - 0.5) * 0.5;
        pushP(x, y, 1.5 + 1.8 * d[3], d[3] > 0.85 ? 0.6 : 0, 1, 0.82, 0.95, pa * 0.8);
      });
    },

    back: `
uniform float uCircA, uDraw, uRot, uFloor, uVeilY, uVeilA, uVeilTear;
const vec2 FC = vec2(0., 0.42); const float K = 0.34;
void main(){
  vec2 p = P();
  vec4 col = vec4(0.);
  vec2 q = p - FC; vec2 pl = vec2(q.x, q.y/K); float r = length(pl);
  // soft dark stage under the circle and up the pillar column (keeps cyan / pink legible on light wallpaper)
  float stg = (1.-smoothstep(0.75, 1.25, length(vec2(q.x, q.y/0.55)) + (fbm(p*2.2+1.)-.5)*0.25))*max(uCircA, uFloor);
  float colm = (1.-smoothstep(0.30, 0.70, abs(p.x) + (fbm(p*3.)-.5)*0.15))*smoothstep(-1.6, -0.9, p.y)*smoothstep(FC.y+0.05, FC.y-0.25, p.y)*0.75*uFloor;
  col = col4(vec3(.05,.04,.12), max(stg, colm)*0.55);
  // the descending spirit body (soft, torn silhouette; behind flames and ribbons)
  if(uVeilA>0.){
    vec2 v = (p - vec2(0., uVeilY))/vec2(0.62, 0.95);
    float n = fbm(v*2.6 + vec2(0., uT*1.6)) ;
    float body = 1.-smoothstep(0.55, 1.0, length(v*vec2(1., 0.85)) + (n-.5)*0.55);
    float holes = smoothstep(0.38+uVeilTear*0.25, 0.62+uVeilTear*0.2, fbm(v*4.+vec2(3., uT*2.)));
    float a = body*(1.-holes*0.7)*uVeilA*0.62;
    float lit = smoothstep(0.62, 0.95, length(v*vec2(1., 0.85)) + (n-.5)*0.55)*body; // brighter rim
    vec3 c = mix(vec3(.55,.40,.85), vec3(.95,.90,1.), smoothstep(0.35,0.75,n)*0.7 + lit*0.6);
    col = over(col4(c, a), col);
  }
  if(uCircA>0.){
    float a = atan(pl.y,pl.x) + uRot;
    float vis = step(mod(atan(pl.y,pl.x)+1.5708+6.2831853, 6.2831853), uDraw*6.2831853);
    float aa = uAA*3.;
    float g = 0.;
    g += line(r-0.92, 0.010, aa) + line(r-0.86, 0.005, aa) + line(r-0.62, 0.005, aa)*0.9 + line(r-0.30, 0.004, aa)*0.8;
    // rune band between the outer rings
    float rb = step(0.868, r)*step(r, 0.912);
    float rune = rb*step(0.55, fract(a*38./6.2831853*1.))*step(0.3, hash(vec2(floor(a*38./6.2831853), 2.)));
    g += rune*0.75;
    // hexagram inscribed in r = 0.62
    for(int i=0;i<2;i++){
      float o = float(i)*3.14159/3. + uRot;
      for(int k=0;k<3;k++){
        float a0 = o + float(k)*2.0944, a1 = a0 + 2.0944;
        vec2 A = 0.62*vec2(cos(a0), sin(a0)), B = 0.62*vec2(cos(a1), sin(a1));
        g += line(sdSeg(pl, A, B), 0.004, aa)*0.85;
      }
    }
    // little glyph circles on the outer ring
    for(int i=0;i<6;i++){ float aa6 = float(i)*1.0472 + uRot*1.; vec2 c6 = 0.745*vec2(cos(aa6), sin(aa6)); g += line(length(pl-c6)-0.06, 0.003, aa)*0.8; }
    float glow = exp(-abs(r-0.92)/0.05)*0.45 + exp(-abs(r-0.62)/0.06)*0.2;
    float A = clamp(g,0.,1.)*vis + glow*vis*0.8;
    vec3 c = mix(vec3(.20,.75,.95), vec3(.85,1.,1.), clamp(g,0.,1.));
    // translucent inner disc
    float disc = (1.-smoothstep(0.88, 0.95, r))*0.20*uDraw;
    col = over(col4(c, A*uCircA), over(col4(vec3(.10,.40,.55), disc*uCircA), col));
  }
  if(uFloor>0.){
    float d = 1.-smoothstep(0.55, 1.0, r);
    col = over(col4(mix(vec3(.75,.95,1.), vec3(1.), d), (d*0.95 + exp(-abs(r-0.92)/0.06)*0.6)*uFloor), col);
  }
  o = col;
}`,

    front: `
uniform vec4 uFl[6];
uniform vec2 uRb[32];
uniform float uRbD[32];
uniform float uRibA, uRibW, uErode, uHalo, uHaloRot, uHaze, uPilH, uPilW, uPilA, uWhite, uWhiteRamp, uDis;
const vec2 FC = vec2(0., 0.42); const float K = 0.34;
float flame(vec2 p, vec4 F){
  if(F.w<=0.01) return 0.;
  vec2 q = (p - F.xy)/vec2(0.17, F.z); q.y = -q.y;           // q.y: 0 at the base, 1 at the tip
  if(q.y < -0.35 || q.y > 1.45 || abs(q.x) > 1.3) return 0.;
  float n = fbm(vec2(q.x*2.8 + F.x*10., q.y*2.2 - uT*4.6));
  float sway = (noise(vec2(uT*2.1+F.x*9., q.y*1.5))-.5)*0.55*q.y;
  float x = q.x - sway;
  float body = length(vec2(x*(1.45+q.y*1.9), (q.y-0.30)*1.08));
  float v = 1. - body*1.18 + (n-.5)*1.35*clamp(q.y+0.1,0.,1.2);
  v *= smoothstep(-0.32, 0.04, q.y);
  return clamp(v*1.7, 0., 1.)*F.w;
}
void main(){
  vec2 p = P();
  vec4 col = vec4(0.);
  // golden-white halo arcs circling the flames
  if(uHalo>0.){
    vec2 q = p - (FC + vec2(0., -0.17)); vec2 pl = vec2(q.x, q.y/0.30); float r = length(pl); float a = atan(pl.y,pl.x);
    float arc = smoothstep(0.2, 0.9, cos(a*1. - uHaloRot)) + smoothstep(0.55, 0.95, cos(a*1. - uHaloRot + 3.4))*0.8;
    float l = line(r-1.0, 0.008, uAA*3.)*arc + exp(-abs(r-1.)/0.04)*arc*0.3;
    float l2 = line(r-0.93, 0.004, uAA*3.)*smoothstep(0.3,0.95,cos(a + uHaloRot*1.3))*0.7;
    col = over(col4(vec3(1.,.85,.98), (l+l2)*uHalo), col);
  }
  // purple sacrificial flames
  for(int i=0;i<6;i++){
    float f = flame(p, uFl[i]);
    if(f>0.){
      vec3 c = mix(vec3(.42,.16,.85), vec3(.86,.45,1.), smoothstep(0.15,0.55,f));
      c = mix(c, vec3(1.,.93,1.), smoothstep(0.62,0.95,f));
      col = over(col4(c, smoothstep(0.02,0.35,f)*0.95), col);
    }
  }
  // spirit ribbons: volume, inner flow, torn tail
  if(uRibA>0.){
    for(int j=0;j<2;j++){
      float best=1e9, bs=0., dep=0.;
      for(int i=0;i<15;i++){
        vec2 a = uRb[j*16+i], b = uRb[j*16+i+1];
        vec2 ab=b-a; float h=clamp(dot(p-a,ab)/max(dot(ab,ab),1e-8),0.,1.);
        float d=length(p-a-ab*h);
        if(d<best){best=d; bs=(float(i)+h)/15.; dep = mix(uRbD[j*16+i], uRbD[j*16+i+1], h);}
      }
      float w = uRibW*pow(max(sin(3.14159*clamp(bs*0.94+0.03,0.,1.)),0.),0.85)*(1.18-0.42*bs)*(1.+0.14*sin(uT*6.+bs*5.+float(j)*2.));
      float flow = fbm(vec2(bs*7. - uT*3.5, best/max(w,1e-3)*1.4 + float(j)*3.));
      float tear = smoothstep(0.35, 1.0, bs + uErode*0.6) ;
      float keep = 1.-smoothstep(0.42, 0.58, fbm(vec2(bs*9., best*30.) + uT*2.)*tear*1.4);
      float fill = (1.-smoothstep(w-uAA*1.5, w+uAA*1.5, best))*keep;
      float rim = smoothstep(0.62*w, w, best);
      vec3 c = mix(vec3(1.,.97,1.), vec3(.80,.66,1.), rim*0.9);
      c = mix(c, vec3(1.), smoothstep(0.5,0.75,flow)*(1.-rim)*0.9);
      c = mix(c, vec3(.72,.58,.98), smoothstep(0.45,0.2,flow)*0.35);
      c = mix(c, vec3(.48,.32,.80), smoothstep(0.9*w, w, best)*0.7);
      float depth = mix(0.55, 1., smoothstep(-0.6, 0.6, dep));
      float halo = exp(-max(best-w,0.)/0.05)*(1.-fill)*0.45;
      col = over(col4(c, fill*uRibA*0.92*depth), over(col4(vec3(.85,.7,1.), halo*uRibA*depth), col));
    }
  }
  if(uHaze>0.){ vec2 q=p-FC; float h = exp(-dot(vec2(q.x,q.y*1.3),vec2(q.x,q.y*1.3))/0.9)*uHaze; col = over(col4(vec3(.96,.94,1.), h), col); }
  // pink-white light pillar
  if(uPilA>0.){
    float top = mix(FC.y, -1.55, uPilH);
    float inY = smoothstep(top-0.02, top+0.25, p.y)*step(p.y, FC.y+0.02);
    float ax = abs(p.x);
    float core = 1.-smoothstep(uPilW*0.35, uPilW, ax);
    float cell = floor(p.x*70.); float rnd = hash(vec2(cell,4.)), rnd2 = hash(vec2(cell,9.));
    float stripe = (1.-smoothstep(0.1,0.3,abs(fract(p.x*70.)-0.5)))*step(0.45,rnd)*(0.5+0.5*sin(p.y*6.+uT*8.*(0.5+rnd2)));
    stripe *= 1.-smoothstep(uPilW*0.85, uPilW*1.05, ax);
    float edge = exp(-max(ax-uPilW,0.)/0.06)*0.5;
    vec4 pc = col4(vec3(1.,.55,.85), (stripe*0.75 + edge)*inY);
    pc = over(col4(vec3(1.,.97,1.), core*inY*0.85), pc);
    col = over(pc*uPilA, col);
  }
  if(uWhite>0.){
    vec2 q = p - vec2(0., -0.3);
    float n = fbm(p*4.+1.);
    float region = 1.-smoothstep(0.85, 1.05, length(q*vec2(1.,0.62)) + (n-.5)*0.12);
    float keep = smoothstep(uDis-0.04, uDis+0.04, length(q*vec2(1.,0.62))*0.85 + n*0.4);
    float a = region*keep*uWhite*(0.5+0.5*(1.-smoothstep(0.,1.4,uDis)));
    vec3 wcol = mix(vec3(1.), vec3(1.,.82,.95), smoothstep(0.5,1.,length(q*vec2(1.,0.62))));
    col = over(col4(wcol, a), col);
  }
  o = col;
}`,
  };
  window.SP_SCENES.ritual = scene;
})();
