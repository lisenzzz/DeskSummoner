/* 同调召唤 · 依据 Duel Links 原片（silent-v05/synchro.mp4）
 * 原片分镜：竖向蓝色光隧道中调整点亮成星 → 冲击环 → 分裂为三颗星飞散 → 绿色 HUD 调星环展开 →
 *          闪白转斜向视角，三枚斜置星环排成通道 → 五颗星沿通道依次穿环 → 合成细光束 → 光束变宽成光柱 → 白场。
 * 本实现：调整 = 备忘录 ★3（三环），非调整 = Safari ★3 + 代码 ★2（五星），合计 ★8 工作台。
 */
(function () {
  const { U } = window.SPCore; const { clamp, lerp, seg, smooth, E, bump, bez } = U;
  const A0 = Math.PI / 2, A1 = Math.PI / 4;          // band axis: vertical → diagonal (top-left → bottom-right)
  const DIAG = [Math.cos(A1), Math.sin(A1)];
  const RING_S = [-0.62, 0, 0.62];
  const STAR_SLOT = [-0.88, -0.44, 0, 0.44, 0.88];
  const SEEDS = [-Math.PI / 2, Math.PI / 6, Math.PI * 5 / 6];
  const T = {
    hand: [0.02, 0.28], bandIn: [0.05, 0.40], tuner: [0.08, 0.50], ignite: 0.50, split: [0.62, 1.08],
    ringDraw: [1.06, 1.30], morph: [1.34, 1.66], flash1: [1.36, 1.44, 1.62],
    flyA: [1.30, 1.66], passA: 1.82, flyB: [1.42, 1.80], passB: 1.96, arrange: 2.10,
    streak: [2.12, 2.28], flash2: [2.18, 2.24, 2.36], beamThin: [2.16, 2.26], widen: [2.60, 2.86],
    burst: 2.86, whiteHold: 0.18, dissolve: 0.28, card: [3.00, 3.34], handoff: [3.42, 3.78], windowAt: 3.58, dur: 3.82,
  };
  const axisAt = t => { const a = lerp(A0, A1, E.inOutCubic(seg(t, T.morph[0], T.morph[1]))); return [a, [Math.cos(a), Math.sin(a)]]; };
  const morphAt = t => E.inOutCubic(seg(t, T.morph[0], T.morph[1]));

  // star positions along the diagonal (5 level stars)
  function starS(k, t) {
    const fromA = k >= 2; const tb = fromA ? T.passA : T.passB;
    if (t < tb) return null;
    let s = lerp(-0.62, STAR_SLOT[k], E.outCubic(seg(t, tb, T.arrange)));
    s += 0.08 * Math.max(0, Math.min(t, T.streak[0]) - T.arrange);
    s += 2.6 * E.inCubic(seg(t, T.streak[0], T.streak[1])) + 1.0 * Math.max(0, t - T.streak[1]);
    return s;
  }
  function tunerStar(k, t) {
    const u = E.inOutSine(seg(t, T.split[0], T.split[1]));
    const r = 0.95 * E.outCubic(u), th = SEEDS[k] - 1.3 * (1 - u);
    return [Math.cos(th) * r, Math.sin(th) * r];
  }

  const scene = {
    key: 'synchro', name: '同调召唤', color: '#e3e4ea',
    hand: { go: '同调', groups: [
      { label: '调整', cards: [{ id: 't', name: '备忘录', sub: '★3 · 调整', cls: 'tuner' }] },
      { label: '非调整', cards: [{ id: 'a', name: 'Safari', sub: '★3' }, { id: 'b', name: '代码', sub: '★2' }] },
    ] },
    icons: { t: 'notes', a: 'safari', b: 'code' },
    card: { cls: 'synchro', name: '同调工作台', badge: '同调', stars: 8, art: 'code', lines: ['【工作台／同调】', '调整：备忘录 ★3', '＋ Safari ★3 ＋ 代码 ★2'] },
    T,
    versions: {
      full: {
        dur: T.dur, hand: T.hand, card: T.card, handoff: T.handoff,
        events: { consume: 2.20, result: 2.92, window: T.windowAt },
        voice: [{ at: 1.62, from: 0, to: 1.324, note: '游星「シンクロ召喚！」：シンクロ 1.77 / 召喚 2.12–2.67' }],
        sfx: [{ at: 0.46, from: 0.0, to: 0.62, fadeOut: 0.06, note: '原片 0.00–0.62 调整点火' },
              { at: 1.03, from: 1.20, to: 3.98, fadeIn: 0.06, fadeOut: 0.36, note: '原片 1.20–3.98 星环→穿环→光柱' }],
        lanes: [['调整点火', 0.08, 0.66], ['分裂·星环', 0.62, 1.34], ['转斜向', 1.34, 1.66], ['穿环', 1.30, 2.12], ['光束', 2.12, 2.60], ['光柱·白场', 2.60, 3.32], ['同调卡', 3.00, 3.42], ['工作台', 3.42, 3.82]],
        words: [['シンクロ', 1.77, 2.07], ['召喚！', 2.12, 2.67]],
        refMap: [[0, 0], [0.50, 0.02], [0.66, 0.3], [1.08, 1.0], [1.30, 1.42], [1.42, 1.62], [1.66, 1.78], [2.10, 2.12], [2.24, 2.27], [2.60, 2.8], [2.86, 3.15], [3.3, 4.1], [3.82, 4.45]],
      },
      quick: {
        dur: 2.12,
        warp: [[0, 0], [0.28, 0.50], [0.40, 0.66], [0.58, 1.10], [0.70, 1.30], [0.88, 1.66], [1.04, 1.98], [1.12, 2.12], [1.30, 2.30], [1.42, 2.60], [1.58, 2.86], [1.72, 3.04], [1.88, 3.34], [2.12, 3.82]],
        voice: [{ at: 0.62, from: 0, to: 1.324, note: '原速，全句保留' }],
        sfx: [{ at: 0.27, from: 0.0, to: 0.40, fadeOut: 0.05, note: '原片 0.00–0.40 点火' }, { at: 0.62, from: 1.62, to: 3.10, fadeIn: 0.05, fadeOut: 0.3, note: '原片 1.62–3.10 穿环→光柱' }],
        words: [['シンクロ', 0.77, 1.07], ['召喚！', 1.12, 1.67]],
        refMap: [[0, 0], [0.28, 0.02], [0.58, 1.0], [0.88, 1.78], [1.12, 2.12], [1.58, 3.15], [2.12, 4.45]],
      },
      reduced: { dur: 0.9, reduced: true, hand: [0, 0.2], card: [0.12, 0.42], handoff: [0.55, 0.88], events: { result: 0.5, window: 0.66 },
        voice: [{ at: 0.0, from: 0, to: 1.324 }], sfx: [] },
    },

    state(t, ctx) {
      const { slots } = ctx;
      const [ang, ax] = axisAt(t), m = morphAt(t);
      const bandIn = E.outCubic(seg(t, T.bandIn[0], T.bandIn[1]));
      const tw = T.burst + T.whiteHold, dis = seg(t, tw, tw + T.dissolve);
      const band = bandIn * (1 - smooth(seg(t, T.burst + 0.08, tw + T.dissolve)));
      // rings
      const draw = seg(t, T.ringDraw[0], T.ringDraw[1]);
      const ringA = smooth(seg(t, T.ringDraw[0] - 0.02, T.ringDraw[0] + 0.05)) * (1 - smooth(seg(t, T.burst - 0.05, T.burst + 0.14)));
      const big = lerp(0.74, 0.95, E.outCubic(draw)) - 0.10 * smooth(seg(t, 1.24, 1.38));
      const radii = [big, 0.30, 0.12];
      const rings = [], ringsB = [];
      for (let i = 0; i < 3; i++) {
        const c = [DIAG[0] * RING_S[i] * m, DIAG[1] * RING_S[i] * m];
        const a = lerp(radii[i], 0.60, m), b = lerp(radii[i], 0.19, m);
        rings.push(c[0], c[1], a, b); ringsB.push(ang, i === 0 ? draw : clamp(draw * 1.4 - 0.2 * i), 0, 0);
      }
      // beam along the diagonal
      const beamOn = smooth(seg(t, T.beamThin[0], T.beamThin[1]));
      const beamW = lerp(0.016, 0.50, E.inCubic(seg(t, T.widen[0], T.widen[1])));
      const front = Math.max(-1.5, ...[0, 1, 2, 3, 4].map(k => starS(k, t) ?? -9).filter(s => s > -9));
      const scroll = t * 1.5 + 2.2 * smooth(seg(t, 2.1, 2.9)) * (t - 2.1);
      const white = t >= T.burst && dis < 1 ? 1 : 0;
      const icons = {};
      // tuner: hand → centre, then ignites into the star
      {
        const S0 = slots.t; let p = S0, s = 34, br = 1, op = 1;
        const u = E.inOutCubic(seg(t, T.tuner[0], T.tuner[1]));
        if (t >= T.tuner[0]) p = bez(S0, [S0[0], S0[1] - 0.55], [0, 0.55], [0, 0], u);
        s = lerp(34, 50, smooth(u));
        br = 1 + 2.4 * smooth(seg(t, T.ignite - 0.06, T.ignite + 0.10));
        op = 1 - smooth(seg(t, T.ignite + 0.06, T.ignite + 0.16));
        icons.t = { x: p[0], y: p[1], s, br, op, glow: 3 + 6 * u, glowColor: 'rgba(170,255,200,.95)' };
      }
      // non-tuners: lift into a waiting row as the hand bar closes, then fly onto the diagonal and pass ring 1
      const nt = (k, fly, pass) => {
        const S0 = slots[k], park = [S0[0] * 0.8 + (k === 'a' ? -0.1 : 0.1), 1.30];
        let p = S0, s = 34, br = 1, op = 1;
        const lu = E.inOutCubic(seg(t, T.hand[0], T.hand[1] + 0.1));
        p = [lerp(S0[0], park[0], lu), lerp(S0[1], park[1], lu) + 0.02 * Math.sin(t * 5 + (k === 'a' ? 0 : 2)) * lu];
        s = lerp(34, 30, lu);
        const E0 = [-DIAG[0] * 1.30, -DIAG[1] * 1.30];
        if (t >= fly[0]) {
          const u = E.inOutCubic(seg(t, fly[0], fly[1]));
          p = bez(park, [park[0] - 0.6, park[1] - 0.3], [E0[0] - 0.35, E0[1] + 0.35], E0, u);
          s = lerp(30, 40, u);
        }
        if (t >= fly[1]) {
          const u = seg(t, fly[1], pass); const sv = lerp(-1.30, -0.62, u);
          p = [DIAG[0] * sv, DIAG[1] * sv];
        }
        br = 1 + 2.2 * smooth(seg(t, pass - 0.08, pass + 0.02));
        op = 1 - smooth(seg(t, pass - 0.02, pass + 0.06));
        return { x: p[0], y: p[1], s, br, op, glow: t > fly[0] ? 5 : 2, glowColor: 'rgba(190,240,255,.95)' };
      };
      icons.a = nt('a', T.flyA, T.passA); icons.b = nt('b', T.flyB, T.passB);
      return {
        icons, emptySlots: { t: t >= T.tuner[0], a: t >= T.hand[0], b: t >= T.hand[0] },
        back: { uBand: band, uAx: ax, uScroll: scroll, uRings: rings, uRingB: ringsB, uRingA: ringA, uM: m, uSeeds: SEEDS, uSpeed: 1 + 2 * smooth(seg(t, 2.1, 2.7)) },
        front: {
          uAx: ax, uBand: bandIn, uBeamA: beamOn * (1 - smooth(seg(t, tw, tw + T.dissolve))), uBeamW: beamW, uBeamU: front + 0.05,
          uNode: beamOn * ringA, uRings: rings,
          uFlash: 0.45 * bump(t, ...T.flash1) + 0.55 * bump(t, ...T.flash2),
          uWhite: white, uDis: dis <= 0 ? -0.2 : lerp(0, 1.4, E.inOutSine(dis)),
          uSR: 0.08 + 0.85 * E.outCubic(seg(t, T.ignite, T.ignite + 0.36)), uSA: t >= T.ignite ? 0.85 * (1 - seg(t, T.ignite, T.ignite + 0.36)) : 0,
        },
        _ax: ax, _front: front,
      };
    },

    points(t, ctx, st, layer) {
      const { pushP } = ctx;
      const R = this._rng || (this._rng = (() => { const r = U.rng(31); return Array.from({ length: 420 }, () => [r(), r(), r(), r()]); })());
      const ax = st._ax, nx = -ax[1], ny = ax[0];
      if (layer === 'back') {
        // falling motes inside the light tunnel
        const band = st.back.uBand; if (band <= 0) return;
        const sp = st.back.uSpeed;
        for (const d of R) {
          const v = (d[0] * 2 - 1) * 0.78, u = (((d[1] - t * (0.22 + 0.4 * d[2]) * sp) % 1) + 1) % 1 * 2.9 - 1.45;
          const x = ax[0] * -u + nx * v, y = ax[1] * -u + ny * v;
          const a = band * (0.25 + 0.5 * d[3]) * (1 - smooth(seg(Math.abs(u), 1.15, 1.45))) * (1 - smooth(seg(Math.abs(v), 0.6, 0.78)));
          pushP(x, y, 0.9 + 1.4 * d[3], 0, 0.75, 0.95, 1, a);
        }
        return;
      }
      // tuner star at the centre
      const ig = bump(t, T.ignite - 0.04, T.ignite + 0.04, T.split[0] + 0.06);
      if (ig > 0) pushP(0, 0, 26 + 10 * ig, 1, 1, 1, 1, ig);
      // three tuner stars → ring seeds (with trails)
      if (t >= T.split[0] && t < T.ringDraw[0] + 0.14) {
        const fade = 1 - smooth(seg(t, T.ringDraw[0] - 0.02, T.ringDraw[0] + 0.14));
        for (let k = 0; k < 3; k++) {
          const p = tunerStar(k, t); pushP(p[0], p[1], 14, 0.9, 1, 1, 1, fade);
          for (let i = 1; i < 14; i++) { const q = tunerStar(k, t - i * 0.012); pushP(q[0], q[1], 4.5 - i * 0.25, 0, 0.75, 0.95, 1, fade * (1 - i / 14) * 0.8); }
        }
      }
      // five level stars on the diagonal, then the streak
      for (let k = 0; k < 5; k++) {
        const s = starS(k, t); if (s === null) continue;
        const fade = 1 - smooth(seg(t, T.streak[1] - 0.04, T.streak[1] + 0.08));
        if (fade <= 0) continue;
        const pop = smooth(seg(t, k >= 2 ? T.passA : T.passB, (k >= 2 ? T.passA : T.passB) + 0.08));
        pushP(DIAG[0] * s, DIAG[1] * s, 15 * pop, 0.9, 1, 1, 1, fade);
        const sp = E.inCubic(seg(t, T.streak[0], T.streak[1]));
        for (let i = 1; i < 10 && sp > 0; i++) { const q = s - i * 0.035 * (1 + 3 * sp); pushP(DIAG[0] * q, DIAG[1] * q, 5 - i * 0.4, 0, 0.8, 1, 0.95, fade * sp * (1 - i / 10)); }
      }
      // burst sparks along the pillar
      if (t >= T.burst && t < T.burst + 0.7) {
        const age = t - T.burst;
        R.slice(0, 140).forEach((d, i) => {
          const side = d[0] < 0.5 ? -1 : 1, along = (d[1] * 2 - 1) * 1.3;
          const dist = 0.3 + (0.5 + d[2]) / 3.4 * (1 - Math.exp(-3.4 * age));
          const x = DIAG[0] * along - DIAG[1] * side * dist, y = DIAG[1] * along + DIAG[0] * side * dist;
          const u = age / (0.45 + 0.25 * d[3]); if (u >= 1) return;
          pushP(x, y, 3 * (1 - u) + 0.6, d[3] > 0.8 ? 0.7 : 0, d[3] > 0.5 ? 0.6 : 1, 1, d[3] > 0.5 ? 0.75 : 1, 1 - u * u);
        });
      }
    },

    back: `
uniform float uBand, uScroll, uRingA, uM, uSpeed;
uniform vec2 uAx;
uniform vec4 uRings[3];
uniform vec4 uRingB[3];
uniform float uSeeds[3];
float bandMask(vec2 p, vec2 ax, out float u, out float v){
  u = dot(p, ax); v = dot(p, vec2(-ax.y, ax.x));
  float n = (fbm(vec2(u*1.3, v*0.6)+7.)-.5)*0.16;
  return (1.-smoothstep(0.64,0.80,abs(v)+n))*(1.-smoothstep(1.18,1.44,abs(u)+n*1.5));
}
void main(){
  vec2 p = P();
  vec4 col = vec4(0.);
  float u, v; float bm = bandMask(p, uAx, u, v);
  if(uBand>0.001 && bm>0.){
    // light tunnel: bright cyan core, deep blue flanks, navy rims (original vertical / diagonal speed field)
    float av = abs(v);
    vec3 c = mix(vec3(.30,.82,1.), vec3(.03,.48,.82), smoothstep(0.0,0.42,av));
    c = mix(c, vec3(.02,.12,.24), smoothstep(0.42,0.78,av));
    // streaks: thin lines parallel to the axis, segments flowing along it
    float cell = floor(v*38.); float rnd = hash(vec2(cell,1.3)), rnd2 = hash(vec2(cell,7.1));
    float lx = fract(v*38.);
    float ln = (1.-smoothstep(0.06+0.08*rnd2, 0.16+0.1*rnd2, abs(lx-0.5)));
    float sgm = fract(u*0.45 - uScroll*(0.5+rnd) + rnd*9.);
    float streak = ln*smoothstep(0.,0.05,sgm)*(1.-smoothstep(0.3+0.4*rnd2,0.6+0.35*rnd2,sgm))*step(0.45,rnd);
    c = mix(c, vec3(.82,.97,1.), streak*0.55*(1.-smoothstep(0.3,0.7,av)));
    float a = bm*uBand*(0.86 - 0.18*smoothstep(0.5,0.8,av));
    col = col4(c, a);
  }
  // green synchro rings (HUD → three tilted rings along the diagonal)
  if(uRingA>0.001){
    for(int i=0;i<3;i++){
      vec4 R0 = uRings[i]; vec4 RB = uRingB[i];
      float phi; float d = sdEll(p, R0.xy, R0.zw, RB.x, phi);
      // draw-on: grows from the three seeds where the tuner stars landed
      float draw = RB.y; float vis;
      if(i==0){ float best = 9.; for(int k=0;k<3;k++){ float dd = mod(phi-uSeeds[k]+6.2831853, 6.2831853); best=min(best,dd);} vis = step(best, draw*2.0944); }
      else { vis = step(mod(phi+1.5708+6.2831853,6.2831853), draw*6.2831853); }
      float aa = uAA*1.3;
      float main = line(d, 0.0045, aa);
      float sec = line(d+0.045*(1.-uM*0.5), 0.0028, aa)*0.65;
      float glow = exp(-abs(d)/0.03)*0.5;
      // HUD ticks on the big ring
      float tk = 0.;
      if(i==0){ float tq = fract(phi/0.10472+0.5); tk = (1.-smoothstep(0.08,0.16,abs(tq-0.5)))*step(-0.04,d+0.0)*step(d,0.0)*0.;
        float band2 = step(abs(d+0.022),0.016);
        tk = band2*(1.-smoothstep(0.05,0.12,abs(fract(phi/0.10472)-0.5)*2.-0.86))*(1.-uM);
      }
      // triangle markers (top of HUD rings, small arrows on the tilted rings)
      vec2 q = rot(-RB.x)*(p-R0.xy);
      vec2 tip = vec2(0., -R0.w - 0.035);
      vec2 tq2 = q - tip; tq2.y = -tq2.y;
      float tri = step(abs(tq2.x)*1.6, tq2.y+0.02)*step(tq2.y, 0.02)*step(-0.03, tq2.y);
      float a = (main + sec + tk*0.8)*vis + glow*vis*0.7 + tri*vis*0.9;
      vec3 c = mix(vec3(.18,.86,.42), vec3(.70,1.,.78), clamp(main,0.,1.));
      col = over(col4(c, a*uRingA), col);
    }
  }
  o = col;
}`,

    front: `
uniform vec2 uAx;
uniform float uBand, uBeamA, uBeamW, uBeamU, uNode, uFlash, uWhite, uDis, uSR, uSA;
uniform vec4 uRings[3];
void main(){
  vec2 p = P();
  vec4 col = vec4(0.);
  float u = dot(p,uAx), v = dot(p, vec2(-uAx.y,uAx.x));
  float bm = (1.-smoothstep(0.62,0.82,abs(v)))*(1.-smoothstep(1.10,1.46,abs(u)));
  // tuner shock ring
  if(uSA>0.){ float r = length(p); float ring = line(r-uSR, 0.006, uAA*1.5)*uSA + exp(-abs(r-uSR)/0.05)*uSA*0.35; col = over(col4(vec3(.85,.95,1.), ring), col); }
  // beam / light pillar along the diagonal, growing from the tail up to the leading star
  if(uBeamA>0.){
    float av = abs(v);
    float lenM = smoothstep(uBeamU, uBeamU-0.08, u)*(1.-smoothstep(1.15,1.45,abs(u)));
    float core = 1.-smoothstep(uBeamW*0.55, uBeamW+uAA*1.5, av);
    float edge = exp(-max(av-uBeamW,0.)/(0.03+uBeamW*0.25));
    // parallel cyan filaments that accompany the widening pillar
    float fil = 0.;
    for(int k=0;k<4;k++){ float off = uBeamW + 0.04 + float(k)*0.045*(0.4+uBeamW*2.); fil += line(av-off, 0.0035, uAA*1.2)*(0.7-0.12*float(k)); }
    fil *= smoothstep(0.05,0.2,uBeamW);
    vec4 b = col4(vec3(.62,.95,1.), (edge*0.6 + fil)*lenM*uBeamA);
    b = over(col4(vec3(1.), core*lenM*uBeamA), b);
    col = over(b, col);
  }
  // green-white nodes where the beam crosses each ring
  if(uNode>0.){
    for(int i=0;i<3;i++){
      vec2 c = uRings[i].xy; float bb = uRings[i].w;
      for(int s=-1;s<=1;s+=2){ vec2 q = c + uAx*bb*float(s); float d = length(p-q);
        float g = (exp(-d*d/0.0006) + 0.4*exp(-d*d/0.006))*uNode; col = over(col4(vec3(.75,1.,.82), g), col); }
    }
  }
  // flashes are limited to the tunnel shape so they never wash the whole desktop
  if(uFlash>0.){ col = over(col4(vec3(.92,.97,1.), uFlash*bm), col); }
  if(uWhite>0.){
    float n = fbm(p*4.2+3.);
    float keep = smoothstep(uDis-0.04, uDis+0.04, abs(v)*0.9 + n*0.45);
    float a = bm*keep*uWhite*(0.5+0.5*(1.-smoothstep(0.,1.4,uDis)));
    vec3 c = mix(vec3(1.), vec3(.70,.95,1.), smoothstep(0.35,0.8,abs(v)));
    col = over(col4(c, a), col);
  }
  o = col;
}`,
  };
  window.SP_SCENES.synchro = scene;
})();
