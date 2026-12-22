/* 超量召唤 · 依据 Duel Links 原片（silent-v05/xyz.mp4）
 * 原片分镜：两道紫色光粒子带呈 S 形上升离场 → 中心出现金色光点与水平光晕 → 金色螺旋星系（Overlay Network）在倾斜地面上展开、
 *          外圈点状轨道 → 外圈升起金色光幕 → 星系内出现蓝灰星云 → 紫色素材沿旋臂盘旋坠入中心 → 一束光从上方落入核心 →
 *          白色光穹爆发、放射光 → 超量怪兽登场。
 * 本实现：Safari ★4 + 代码 ★4（同等级）→ 阶级 4 窗口组，卡片周围两颗超量素材光球环绕。
 */
(function () {
  const { U } = window.SPCore; const { clamp, lerp, seg, smooth, E, bump, bez } = U;
  const CG = [0, 0.20];
  const T = {
    hand: [0.02, 0.28], rise: [[0.08, 0.95], [0.16, 0.98]], seed: 0.95, flare: [1.0, 1.25, 1.95], grow: [1.08, 2.45], tilt: [1.08, 2.40],
    curtain: [2.02, 2.70], nebula: [2.25, 2.95], dive: [[2.55, 3.36], [2.72, 3.46]], collapse: [3.44, 3.74], beam: [3.52, 3.72],
    burst: 3.74, whiteHold: 0.16, dissolve: 0.30, card: [3.92, 4.26], handoff: [4.42, 4.78], windowAt: 4.58, dur: 4.82,
  };
  const kAt = t => lerp(0.62, 0.40, E.inOutSine(seg(t, T.tilt[0], T.tilt[1])));
  const RgAt = t => t < T.seed ? 0 : lerp(0.10, 1.0, E.outCubic(seg(t, T.grow[0], T.grow[1])));
  const plane = (x, z, k) => [CG[0] + x, CG[1] + z * k];
  const PARK = [[-0.34, -1.22], [0.34, -1.22]];
  const TH0 = [Math.PI * 0.95, Math.PI * 0.05];

  function matPos(m, t, slots) {
    const S0 = slots[m ? 'b' : 'a'];
    const [r0, r1] = T.rise[m];
    if (t < r0) return { p: S0, phase: 0 };
    if (t < r1) {
      const u = E.inOutSine(seg(t, r0, r1));
      const y = lerp(S0[1], PARK[m][1], u);
      const sway = 0.42 * Math.sin(u * Math.PI * 2.4 + (m ? Math.PI : 0)) * (1 - 0.55 * u);
      const x = lerp(S0[0], PARK[m][0], u) + sway;
      return { p: [x, y], phase: 1 };
    }
    const [d0, d1] = T.dive[m];
    if (t < d0) return { p: [PARK[m][0] + 0.03 * Math.sin(t * 4 + m * 2), PARK[m][1] + 0.025 * Math.cos(t * 3.3 + m)], phase: 2 };
    const k = kAt(t), u = seg(t, d0, d1);
    if (u < 0.32) {
      const v = E.inOutSine(u / 0.32);
      const rim = plane(Math.cos(TH0[m]) * 1.02, Math.sin(TH0[m]) * 1.02, k);
      const pk = [PARK[m][0] + 0.03 * Math.sin(d0 * 4 + m * 2), PARK[m][1] + 0.025 * Math.cos(d0 * 3.3 + m)];
      return { p: bez(pk, [pk[0] * 2.2, pk[1] + 0.25], [rim[0] * 1.15, rim[1] - 0.45], rim, v), phase: 3, r: 1.02 };
    }
    const v = (u - 0.32) / 0.68;
    const r = 1.02 * (1 - E.inQuad(v) * 0.4 - 0.6 * v);
    const th = TH0[m] + 2.4 * Math.PI * Math.pow(v, 0.85);
    return { p: plane(Math.cos(th) * r, Math.sin(th) * r, k), phase: 4, r };
  }

  const scene = {
    key: 'xyz', name: '超量召唤', color: '#6d6d7c',
    hand: { go: '超量', groups: [{ label: '同等级素材 ★4', cards: [{ id: 'a', name: 'Safari', sub: '★4' }, { id: 'b', name: '代码', sub: '★4' }] }] },
    icons: { a: 'safari', b: 'code' },
    card: { cls: 'xyz', name: '窗口组', badge: '超量', stars: 4, rank: true, art: 'safari', lines: ['【窗口组／超量】', '超量素材 ×2：Safari · 代码', '取除素材 → 拆回独立窗口'] },
    T,
    versions: {
      full: {
        dur: T.dur, hand: T.hand, card: T.card, handoff: T.handoff,
        events: { consume: 3.40, result: 3.80, window: T.windowAt },
        voice: [{ at: 0.20, from: 0.0, to: 1.66, note: '游马「オーバーレイネットワークを構築！」' }, { at: 2.62, from: 2.48, to: 3.715, note: '「エクシーズ召喚！」（只剪掉句间静音，不变速）' }],
        sfx: [{ at: 0.10, from: 0.15, to: 3.10, fadeOut: 0.10, note: '原片 0.15–3.10 光带上升→星系展开→光幕' },
              { at: 3.04, from: 3.70, to: 5.45, fadeIn: 0.08, fadeOut: 0.35, note: '原片 3.70–5.45 坠入→光穹爆发' }],
        lanes: [['素材化光 · S 形上升', 0.08, 0.98], ['星核 · 光晕', 0.95, 1.6], ['Overlay Network 展开', 1.08, 2.45], ['光幕 · 星云', 2.02, 2.95], ['素材坠入', 2.55, 3.46], ['汇聚 · 光束', 3.44, 3.74], ['光穹爆发', 3.74, 4.2], ['超量卡 · 素材环绕', 3.92, 4.42], ['窗口组', 4.42, 4.82]],
        words: [['オーバーレイネットワークを', 0.25, 1.02], ['構築！', 1.05, 1.84], ['エクシーズ', 2.72, 3.12], ['召喚！', 3.22, 3.84]],
        refMap: [[0, 0], [0.08, 0.2], [0.98, 0.95], [1.08, 1.05], [2.45, 2.85], [2.95, 3.3], [3.46, 4.05], [3.72, 4.27], [3.74, 4.4], [4.2, 4.9], [4.82, 5.7]],
      },
      quick: {
        dur: 2.62,
        warp: [[0, 0], [0.40, 0.95], [0.55, 1.30], [0.95, 2.45], [1.05, 2.62], [1.65, 3.45], [1.92, 3.74], [2.10, 3.92], [2.30, 4.26], [2.62, 4.82]],
        voice: [{ at: 0.70, from: 2.48, to: 3.715, note: '只用「エクシーズ召喚！」，原速' }],
        sfx: [{ at: 0.40, from: 1.0, to: 1.85, fadeOut: 0.06, note: '原片 1.00–1.85 星核' }, { at: 1.22, from: 3.70, to: 5.10, fadeIn: 0.06, fadeOut: 0.3, note: '原片 3.70–5.10 坠入→爆发' }],
        words: [['エクシーズ', 0.79, 1.20], ['召喚！', 1.30, 1.92]],
        refMap: [[0, 0.2], [0.40, 0.95], [0.95, 2.85], [1.65, 4.05], [1.92, 4.4], [2.62, 5.7]],
      },
      reduced: { dur: 0.9, reduced: true, hand: [0, 0.2], card: [0.12, 0.42], handoff: [0.55, 0.88], events: { result: 0.5, window: 0.66 },
        voice: [{ at: 0.0, from: 2.48, to: 3.715 }], sfx: [] },
    },

    state(t, ctx) {
      const k = kAt(t), Rg = RgAt(t);
      const col = E.inCubic(seg(t, T.collapse[0], T.collapse[1]));
      const tw = T.burst + T.whiteHold, dis = seg(t, tw, tw + T.dissolve);
      const alive = t >= T.seed && t < T.burst + 0.03 ? 1 : 0;
      const icons = {};
      for (let m = 0; m < 2; m++) {
        const mp = matPos(m, t, ctx.slots);
        let s = 34, op = 1, br = 1;
        if (mp.phase >= 1) s = lerp(34, 28, smooth(seg(t, T.rise[m][0], T.rise[m][1])));
        if (mp.phase >= 3) { s = 28 * Math.pow(clamp((mp.r ?? 1) / 1.02, 0, 1), 0.7); br = 1 + 1.6 * smooth(seg(mp.r ?? 1, 0.5, 0.15)); op = 1 - smooth(seg(mp.r ?? 1, 0.32, 0.12)); }
        icons[m ? 'b' : 'a'] = { x: mp.p[0], y: mp.p[1], s: Math.max(s, 6), op, br, glow: 4 + 4 * smooth(seg(t, T.rise[m][0], T.rise[m][1])), glowColor: 'rgba(220,140,255,.95)' };
      }
      const curtainH = 0.62 * E.outCubic(seg(t, T.curtain[0], T.curtain[1])) * (1 - E.inCubic(seg(t, T.collapse[0], T.burst + 0.05)));
      return {
        icons, emptySlots: { a: t >= T.rise[0][0], b: t >= T.rise[1][0] },
        back: { uK: k, uRg: Rg * (1 - 0.85 * col), uAlive: alive, uNeb: smooth(seg(t, T.nebula[0], T.nebula[1])) * (1 - col), uRot: t * 0.55 + 3 * col,
                uCurtH: curtainH, uCore: alive * (0.55 + 0.45 * smooth(seg(t, T.seed, T.seed + 0.3)) + 1.2 * col), uBase: alive * smooth(seg(t, T.seed, T.grow[0] + 0.5)) },
        front: { uK: k, uRg: Rg * (1 - 0.85 * col), uCurtH: curtainH, uRot: t * 0.55,
                 uFlare: 0.85 * bump(t, ...T.flare) + 0.6 * bump(t, T.collapse[0] + 0.1, T.burst, T.burst + 0.1),
                 uBeam: t >= T.beam[0] && t < T.burst + 0.06 ? E.outCubic(seg(t, T.beam[0], T.beam[1])) : 0,
                 uDomeR: 0.06 + 1.0 * E.outExpo(seg(t, T.burst, T.burst + 0.22)), uDomeA: t >= T.burst && dis < 1 ? 1 : 0,
                 uDis: dis <= 0 ? -0.2 : lerp(0, 1.45, E.inOutSine(dis)), uRays: bump(t, T.burst, T.burst + 0.08, tw + T.dissolve * 0.9),
                 uShock: t >= T.burst ? seg(t, T.burst, T.burst + 0.5) : -1 },
        _k: k, _Rg: Rg, _col: col,
      };
    },

    points(t, ctx, st, layer) {
      const { pushP } = ctx;
      if (!this._P) {
        const r = U.rng(77);
        this._P = {
          arms: Array.from({ length: 2600 }, (_, i) => ({ a: i % 4, rho: Math.pow(r(), 0.8), j: r(), j2: r(), s: r(), c: r() })),
          rings: Array.from({ length: 420 }, (_, i) => ({ ring: i % 3, th: r() * Math.PI * 2, s: r(), gap: r() })),
          trail: Array.from({ length: 1500 }, (_, i) => ({ m: i % 2, f: r(), n: r() * 2 - 1, n2: r(), s: r() })),
          spark: Array.from({ length: 180 }, () => ({ a: r() * Math.PI * 2, v: 0.8 + r() * 2.2, life: 0.4 + r() * 0.5, s: r(), c: r(), up: r() })),
        };
      }
      const P = this._P, k = st._k, Rg = st._Rg, col = st._col;
      if (layer === 'back') {
      // soft purple light ball around each material head
      for (let m = 0; m < 2; m++) {
        const mp = matPos(m, t, ctx.slots); if (t < T.rise[m][0] || t > T.dive[m][1] + 0.05) continue;
        const a = (mp.phase === 4 ? smooth(seg(mp.r, 0.12, 0.4)) : 1) * smooth(seg(t, T.rise[m][0], T.rise[m][0] + 0.15));
        pushP(mp.p[0], mp.p[1], 34, 0, 0.75, 0.35, 1, a * 0.55);
      }
        if (Rg > 0 && t < T.burst + 0.02) {
          const grow = smooth(seg(t, T.seed, T.seed + 0.25));
          for (const d of P.arms) {
            const strong = d.a < 2;
            let rho = d.rho;
            let th = (d.a % 2) * Math.PI + (d.a >= 2 ? Math.PI / 2 : 0) - 2.7 * Math.log(rho + 0.06) + (d.j - 0.5) * (strong ? 0.32 : 0.55) * (1.1 - rho * 0.4);
            th += t * 0.9 / (rho + 0.28);
            let r = rho * Rg * (1 + (d.j2 - 0.5) * 0.06);
            if (col > 0) { r *= 1 - Math.pow(col, 0.45 + 1.6 * rho); th += col * 3.4 / (rho + 0.15); }
            const [x, y] = plane(Math.cos(th) * r, Math.sin(th) * r, k);
            const a = grow * (strong ? 0.85 : 0.45) * (0.5 + 0.5 * d.s) * (1 - smooth(seg(col, 0.75, 1)));
            const gold = d.c < 0.86;
            pushP(x, y, (strong ? 1.5 : 1.1) + 1.2 * d.s, d.s > 0.94 ? 0.7 : 0, gold ? 1 : 0.95, gold ? 0.84 : 0.72, gold ? 0.36 : 1, a);
          }
          // dotted orbit rings around the spiral
          const ro = smooth(seg(t, T.grow[0] + 0.4, T.grow[1]));
          for (const d of P.rings) {
            if (d.gap > 0.82) continue;
            const R = Rg * (1.08 + d.ring * 0.22) * (1 - col * 0.6), th = d.th + t * (0.35 - d.ring * 0.08);
            const [x, y] = plane(Math.cos(th) * R, Math.sin(th) * R, k);
            pushP(x, y, 1.3 + d.s, 0, 1, 0.86, 0.45, ro * 0.6 * (1 - col));
          }
        }
        return;
      }
      // front: purple material light ribbons (history of each material's path)
      for (const d of P.trail) {
        const f = d.f * d.f;              // denser near the head
        const lag = f * 0.6;
        const tt = t - lag; const mp = matPos(d.m, tt, ctx.slots);
        if (tt < T.rise[d.m][0] - 0.02 || (mp.phase === 4 && mp.r < 0.1)) continue;
        if (t > T.dive[d.m][1] + 0.08) continue;
        const sc = (mp.phase >= 3 ? 0.055 : 0.085) * (0.35 + 0.65 * Math.sqrt(d.f));
        let a = (1 - f) * (mp.phase === 2 ? 0.6 + 0.4 * (1 - f) : 1);
        if (mp.phase === 4) a *= smooth(seg(mp.r, 0.1, 0.35));
        const wob = Math.sin(t * 6 + d.s * 30) * 0.012;
        const x = mp.p[0] + d.n * sc + wob, y = mp.p[1] + (d.n2 - 0.5) * sc * 1.3;
        const white = d.s > 0.92, pink = d.s < 0.25;
        pushP(x, y, (white ? 3.2 : 2.6 + 1.6 * (1 - d.f)), white ? 0.7 : 0, white ? 1 : pink ? 1 : 0.84, white ? 0.92 : pink ? 0.55 : 0.38, 1, a);
      }
      // burst sparks + rays debris
      for (const d of P.spark) {
        const age = t - T.burst; if (age < 0 || age > d.life) continue;
        const dist = 0.1 + d.v / 3.2 * (1 - Math.exp(-3.2 * age));
        const x = Math.cos(d.a) * dist, y = CG[1] - 0.15 + Math.sin(d.a) * dist * 0.75 - d.up * age * 0.6;
        const u = age / d.life; const c = d.c < 0.4 ? [1, 0.9, 0.55] : d.c < 0.7 ? [1, 1, 1] : [1, 0.7, 0.92];
        pushP(x, y, (3 - 2.2 * u) * (0.6 + d.s * 0.7), d.s > 0.82 ? 0.8 : 0, c[0], c[1], c[2], 1 - u * u);
      }
      // two overlay units orbiting the arriving card
      const [c0] = T.card, h1 = T.handoff[1];
      if (t > c0 && t < h1) {
        const hu = E.inCubic(seg(t, T.handoff[0], h1));
        const on = smooth(seg(t, c0, c0 + 0.25)) * (1 - smooth(seg(hu, 0.5, 0.9)));
        for (let m = 0; m < 2; m++) {
          const th = t * 3.2 + m * Math.PI;
          const tg = ctx.targetP(); const cx = lerp(0, tg[0], hu), cy = lerp(0, tg[1], hu);
          const x = cx + Math.cos(th) * 0.62 * (1 - hu * 0.7), y = cy + Math.sin(th) * 0.16 * (1 - hu * 0.7);
          const depth = Math.sin(th) > 0 ? 1 : 0.45;
          pushP(x, y, 9, 0.5, 0.9, 0.55, 1, on * depth);
          for (let i = 1; i < 10; i++) { const tb = th - i * 0.07; pushP(cx + Math.cos(tb) * 0.62 * (1 - hu * 0.7), cy + Math.sin(tb) * 0.16 * (1 - hu * 0.7), 4 - i * 0.3, 0, 0.85, 0.5, 1, on * depth * (1 - i / 10) * 0.7); }
        }
      }
    },

    back: `
uniform float uK, uRg, uAlive, uNeb, uRot, uCurtH, uCore, uBase;
const vec2 CG = vec2(0., 0.20);
float curtain(vec2 p, float rw, float h, float frontSide, float rotv){
  vec2 q = p - CG; if(abs(q.x) >= rw || h <= 0.) return 0.;
  float yr = uK*sqrt(rw*rw - q.x*q.x)*frontSide;
  float y = q.y - yr; if(y > 0.004 || y < -h) return 0.;
  float up = -y/h;
  float ang = acos(clamp(q.x/rw,-1.,1.)) * frontSide + rotv;
  float c = ang*rw*64.; float cell = floor(c); float rnd = hash(vec2(cell, rw*10.)), rnd2 = hash(vec2(cell, 3.7));
  float ln = 1.-smoothstep(0.10, 0.34, abs(fract(c)-0.5));
  float len = 0.25 + 0.75*rnd2*rnd2;
  float streak = ln*(1.-smoothstep(len*0.5, len, up))*(0.35+0.65*rnd);
  float base = pow(1.-up, 3.)*0.35;
  float edge = 1. + 1.6*pow(abs(q.x)/rw, 6.);
  return clamp((streak*0.9 + base)*edge*smoothstep(0.,0.03,-y+0.004), 0., 1.);
}
void main(){
  vec2 p = P();
  vec4 col = vec4(0.);
  if(uAlive>0.){
    vec2 q = p - CG; vec2 pl = vec2(q.x, q.y/uK); float r = length(pl);
    // dark space under the galaxy (keeps it legible on light wallpapers)
    float base = (1.-smoothstep(uRg*1.05, uRg*1.75+0.15, r + (fbm(pl*2.+4.)-.5)*0.25))*uBase;
    col = col4(vec3(.015,.012,.035), base*0.78);
    // blue-grey nebula inside the spiral
    if(uNeb>0.){
      float a = atan(pl.y,pl.x) + uRot*0.6 + 1.2/(r+0.3);
      vec2 w = r*vec2(cos(a),sin(a));
      float n = fbm(w*3.2+1.7)*0.7 + fbm(w*7.+5.)*0.3;
      float m = (1.-smoothstep(uRg*0.55, uRg*0.95, r))*uNeb;
      vec3 c = mix(vec3(.10,.13,.22), vec3(.52,.60,.74), smoothstep(0.42,0.78,n));
      col = over(col4(c, m*(0.35+0.55*smoothstep(0.3,0.7,n))), col);
    }
    // back half of the golden light curtains
    float cb = curtain(p, uRg*1.10, uCurtH, -1., uRot*0.15) + curtain(p, uRg*0.78, uCurtH*0.8, -1., uRot*0.2+1.3)*0.8;
    col = over(col4(vec3(1.,.86,.42), cb*0.62), col);
    // golden core
    float rc = length(vec2(q.x, q.y/(uK*1.4)));
    float g = uCore*(exp(-rc*rc/0.0025) + 0.35*exp(-rc*rc/0.03) + 0.1*exp(-rc*rc/0.25));
    col = over(col4(mix(vec3(1.,.80,.35), vec3(1.,.98,.88), clamp(g,0.,1.)), clamp(g,0.,1.)), col);
  }
  o = col;
}`,

    front: `
uniform float uK, uRg, uCurtH, uRot, uFlare, uBeam, uDomeR, uDomeA, uDis, uRays, uShock;
const vec2 CG = vec2(0., 0.20);
float curtain(vec2 p, float rw, float h, float frontSide, float rotv){
  vec2 q = p - CG; if(abs(q.x) >= rw || h <= 0.) return 0.;
  float yr = uK*sqrt(rw*rw - q.x*q.x)*frontSide;
  float y = q.y - yr; if(y > 0.004 || y < -h) return 0.;
  float up = -y/h;
  float ang = acos(clamp(q.x/rw,-1.,1.)) * frontSide + rotv;
  float c = ang*rw*64.; float cell = floor(c); float rnd = hash(vec2(cell, rw*10.)), rnd2 = hash(vec2(cell, 3.7));
  float ln = 1.-smoothstep(0.10, 0.34, abs(fract(c)-0.5));
  float len = 0.25 + 0.75*rnd2*rnd2;
  float streak = ln*(1.-smoothstep(len*0.5, len, up))*(0.35+0.65*rnd);
  float base = pow(1.-up, 3.)*0.30;
  float edge = 1. + 1.6*pow(abs(q.x)/rw, 6.);
  return clamp((streak*0.9 + base)*edge*smoothstep(0.,0.03,-y+0.004), 0., 1.);
}
void main(){
  vec2 p = P();
  vec4 col = vec4(0.);
  // front half of the curtains (in front of the galaxy plane)
  float cf = curtain(p, uRg*1.10, uCurtH, 1., uRot*0.15) + curtain(p, uRg*0.78, uCurtH*0.8, 1., uRot*0.2+1.3)*0.8;
  col = over(col4(vec3(1.,.88,.48), cf*0.36), col);
  // horizontal lens flare through the core
  if(uFlare>0.){
    vec2 q = p - CG;
    float f = exp(-abs(q.y)/0.006)*exp(-q.x*q.x/0.9)*uFlare + exp(-abs(q.y)/0.05)*exp(-q.x*q.x/0.2)*uFlare*0.25;
    col = over(col4(vec3(1.,.86,.5), f), col);
  }
  // beam falling from above into the core
  if(uBeam>0.){
    vec2 q = p - CG; float top = mix(-1.6, -1.6, uBeam), bot = mix(-1.6, 0., uBeam);
    float inY = step(top, q.y)*step(q.y, bot);
    float w = 0.012 + 0.03*uBeam;
    float b = (1.-smoothstep(w*0.5, w, abs(q.x)))*inY + exp(-abs(q.x)/0.05)*inY*0.4;
    float tip = exp(-length(q-vec2(0.,bot))*length(q-vec2(0.,bot))/0.004)*uBeam;
    col = over(col4(vec3(1.,.97,.85), b + tip), col);
  }
  // dome burst rising from the core; rays; cel dissolve from the centre outward
  if(uDomeA>0.){
    vec2 c = CG + vec2(0., -0.18*uDomeR);
    vec2 q = p - c; q.y *= 1.05;
    float th = atan(q.y,q.x);
    float rr = length(q) + (fbm(vec2(th*2.4, 2.)+uT*0.6)-.5)*0.08;
    float disc = 1.-smoothstep(uDomeR-uAA*1.5, uDomeR+uAA*1.5, rr);
    float n = fbm(p*4.4+2.);
    float keep = smoothstep(uDis-0.035, uDis+0.035, length(q)*0.8 + n*0.4);
    float fade = 1.-smoothstep(0.,1.45,uDis);
    float a = disc*keep*(0.45+0.55*fade)*uDomeA;
    vec3 wc = mix(vec3(1.), vec3(1.,.88,.62), smoothstep(uDomeR-0.12, uDomeR, rr)*0.8);
    float halo = exp(-max(rr-uDomeR,0.)/0.10)*(1.-disc)*uDomeA*0.55*fade;
    col = over(col4(wc, a), over(col4(vec3(1.,.82,.5), halo), col));
    float res = uDomeA*fade*0.62*exp(-dot(q,q)/0.6)*disc*step(0.001,uDis);
    col = over(col4(vec3(1.,.94,.9), res), col);
  }
  if(uRays>0.){
    vec2 q = p - (CG + vec2(0.,-0.15)); float th = atan(q.y,q.x); float r = length(q);
    float ray = pow(max(0., noise(vec2(th*9., 1.)) - 0.35)/0.65, 2.)*exp(-r/0.9)*smoothstep(0.08,0.25,r);
    col = over(col4(mix(vec3(1.,.85,.95), vec3(1.,.95,.75), noise(vec2(th*5.,4.))), ray*uRays*0.9), col);
  }
  if(uShock>=0. && uShock<1.){
    vec2 q = p - CG; float r = length(vec2(q.x, q.y/uK)); float R = 0.15 + 1.6*(1.-pow(1.-uShock,3.));
    float ring = line(r-R, 0.012, uAA*3.)*(1.-uShock);
    col = over(col4(vec3(1.,.9,.6), ring), col);
  }
  o = col;
}`,
  };
  window.SP_SCENES.xyz = scene;
})();
