/* 通常召唤 · 依据 Duel Links 原片（silent-v05/normal.mp4）
 * 原片分镜：卡片落在场地上（透视平躺）→ 触地瞬间蓝紫魔法阵光环扩散、细光柱竖向升起、上方紫色光环 → 卡面发光。
 * 本实现：入口图标从手牌升起成为黄色通常怪兽卡 → 悬停、蓝紫光点汇聚 → 落场（透视平躺）→ 光环启动 →
 *          「召喚」时卡片立起、卡面成像 → 新应用窗口出现。
 */
(function () {
  const { U } = window.SPCore; const { clamp, lerp, seg, smooth, E, bump } = U;
  const FLOOR = [0, 0.30], K = 0.36;
  const T = { hand: [0.02, 0.24], lift: [0.04, 0.46], form: [0.36, 0.56], hover: [0.56, 1.20], drop: [1.20, 1.46], impact: 1.46, ring: [1.46, 1.95],
    stand: [1.56, 1.95], handoff: [2.15, 2.50], windowAt: 2.32, card: [0.36, 0.56], dur: 2.55 };
  const scene = {
    key: 'normal', name: '通常召唤', color: '#d8b14e',
    hand: { go: '召唤', groups: [{ label: '入口 · ★4 以下', cards: [{ id: 'a', name: 'Claude', sub: '★3 · AI' }] }, { label: '其他入口', cards: [{ id: 'x', name: '日历', sub: '★1', icon: 'calendar', fixed: true }, { id: 'y', name: '邮件', sub: '★2', icon: 'mail', fixed: true }] }] },
    icons: { a: 'claude' },
    card: { cls: 'normal', name: 'CLAUDE', badge: '通常', stars: 3, art: 'claude', lines: ['【AI族】', '打开 Claude 新对话', '入口 ★3 · 约 1.5 GB'] },
    T,
    versions: {
      full: {
        dur: T.dur, hand: T.hand, card: T.card, handoff: T.handoff,
        events: { result: 1.95, window: T.windowAt },
        voice: [{ at: 0.0, from: 0.0, to: 2.043, note: '海马「モンスターを攻撃表示で召喚！」' }],
        sfx: [{ at: 1.36, from: 1.15, to: 1.95, fadeIn: 0.02, fadeOut: 0.12, note: '原片 1.15–1.95 落卡 · 光环' }],
        lanes: [['入口卡成形', 0.04, 0.56], ['悬停 · 光点汇聚', 0.56, 1.20], ['落场', 1.20, 1.46], ['光环启动', 1.46, 1.95], ['立起 · 成像', 1.56, 2.15], ['新窗口', 2.15, 2.55]],
        words: [['モンスターを', 0.05, 0.55], ['攻撃表示で', 0.70, 1.35], ['召喚！', 1.45, 1.97]],
        refMap: [[0, 1.0], [1.20, 1.18], [1.46, 1.3], [1.95, 1.8], [2.55, 1.95]],
      },
      quick: {
        dur: 1.36,
        warp: [[0, 0], [0.20, 0.46], [0.40, 1.20], [0.66, 1.46], [1.05, 1.95], [1.36, 2.55]],
        voice: [{ at: 0.56, from: 1.42, to: 2.043, note: '只用「召喚！」，原速' }],
        sfx: [{ at: 0.56, from: 1.15, to: 1.95, fadeIn: 0.02, fadeOut: 0.12, note: '原片 1.15–1.95' }],
        words: [['召喚！', 0.65, 1.10]],
        refMap: [[0, 1.0], [0.40, 1.18], [0.66, 1.3], [1.05, 1.8], [1.36, 1.95]],
      },
      reduced: { dur: 0.9, reduced: true, hand: [0, 0.2], card: [0.12, 0.42], handoff: [0.55, 0.88], events: { result: 0.5, window: 0.66 },
        voice: [{ at: 0.0, from: 1.42, to: 2.043 }], sfx: [] },
    },
    state(t, ctx) {
      const S0 = ctx.slots.a;
      const lu = E.inOutCubic(seg(t, T.lift[0], T.lift[1]));
      const ip = [lerp(S0[0], 0, lu), lerp(S0[1], -0.25, lu)];
      const icons = { a: { x: ip[0], y: ip[1], s: lerp(34, 46, lu), op: 1 - smooth(seg(t, T.form[0] + 0.06, T.form[1])), br: 1 + 1.2 * smooth(seg(t, T.form[0], T.form[1])), glow: 6 * lu, glowColor: 'rgba(255,240,190,.95)' } };
      // the card: forms around the icon, hovers, drops flat onto the floor, then stands up
      const fu = E.outBack(seg(t, T.form[0], T.form[1]));
      const du = E.inCubic(seg(t, T.drop[0], T.drop[1]));
      const su = E.inOutCubic(seg(t, T.stand[0], T.stand[1]));
      const hu = E.inCubic(seg(t, T.handoff[0], T.handoff[1]));
      const hov = Math.sin((t - T.hover[0]) * 5) * 0.02 * smooth(seg(t, T.hover[0], T.hover[0] + 0.2)) * (1 - du);
      let y = lerp(-0.25, FLOOR[1] - 0.06, du) + hov;
      y = lerp(y, 0, su);
      let tilt = lerp(18, 62, du); tilt = lerp(tilt, 0, su);
      let sc = lerp(0.28, 0.66, fu); sc = lerp(sc, 0.62, du); sc = lerp(sc, 1, su);
      const spin = (1 - du) * 10 * Math.sin((t - T.form[0]) * 2.4);
      const tg = ctx.targetP();
      const px = ctx.toPx(lerp(0, tg[0], hu), lerp(y, tg[1], hu));
      const cardOp = smooth(seg(t, T.form[0], T.form[0] + 0.08)) * (1 - smooth(seg(hu, 0.65, 1)));
      const light = 1 - smooth(seg(t, T.form[0], T.form[1] + 0.25)) + 0.9 * bump(t, T.impact - 0.02, T.impact + 0.06, T.stand[1]);
      const card = t >= T.form[0] && t <= T.handoff[1] ? {
        tf: `translate(${px[0]}px, ${px[1]}px) translate(-50%,-50%) perspective(700px) rotateX(${tilt}deg) rotateY(${spin}deg) scale(${sc * lerp(1, 0.22, hu)})`,
        op: cardOp, light: clamp(light, 0, 1),
        after: bump(t, T.stand[1] - 0.05, T.stand[1], T.stand[1] + 0.35) * 0.85,
        afterTf: `translate(300px, 250px) translate(-50%,-50%) scale(${1 + 0.32 * seg(t, T.stand[1] - 0.05, T.stand[1] + 0.35)})`,
      } : { tf: 'translate(-999px,0)', op: 0 };
      const ring = seg(t, T.ring[0], T.ring[1] + 0.25);
      return {
        icons, card, emptySlots: { a: t >= T.lift[0] },
        back: { uRing: t >= T.impact ? E.outCubic(seg(t, T.impact, T.impact + 0.32)) : 0, uRingA: t >= T.impact ? 1 - smooth(seg(t, T.ring[1] - 0.1, T.ring[1] + 0.35)) : 0, uGlyph: t >= T.impact ? 1 - smooth(seg(t, T.ring[1], T.ring[1] + 0.4)) : 0, uRot: t * 0.8, uShadow: smooth(seg(t, T.hover[0], T.drop[1])) * (1 - smooth(seg(t, T.stand[0], T.stand[1]))) },
        front: { uRise: t >= T.impact ? seg(t, T.impact, T.ring[1] + 0.3) : -1, uHalo: bump(t, T.impact, T.impact + 0.15, T.ring[1] + 0.25), uFlash: 0.7 * bump(t, T.impact - 0.02, T.impact + 0.03, T.impact + 0.2), uCol: bump(t, T.stand[0], T.stand[0] + 0.2, T.handoff[0]) },
      };
    },
    points(t, ctx, st, layer) {
      const { pushP } = ctx;
      if (!this._P) { const r = U.rng(3); this._P = Array.from({ length: 220 }, () => [r(), r(), r(), r()]); }
      if (layer === 'back') return;
      // motes converging onto the hovering card
      if (t > T.hover[0] - 0.1 && t < T.drop[1]) {
        const on = smooth(seg(t, T.hover[0] - 0.1, T.hover[0] + 0.15)) * (1 - smooth(seg(t, T.drop[0], T.drop[1])));
        this._P.slice(0, 120).forEach(d => {
          const cyc = 0.6 + 0.4 * d[0], ph = ((t * (0.8 + d[1]) + d[2] * 3) % cyc) / cyc;
          const a = d[3] * Math.PI * 2, r = 0.9 * (1 - ph) + 0.12;
          pushP(Math.cos(a) * r, -0.25 + Math.sin(a) * r * 0.6, 2.4 * ph + 0.6, d[0] > 0.85 ? 0.6 : 0, 0.65, 0.65, 1, on * ph);
        });
      }
      // sparks rising from the activated ring
      if (t >= T.impact && t < T.ring[1] + 0.4) {
        const age = t - T.impact;
        this._P.forEach(d => {
          const a = d[0] * Math.PI * 2, r = 0.55 + 0.4 * d[1];
          const life = 0.5 + 0.4 * d[2]; const u = (age - d[3] * 0.3) / life; if (u < 0 || u > 1) return;
          pushP(Math.cos(a) * r, FLOOR[1] + Math.sin(a) * r * K - u * (0.5 + d[2] * 0.6), 2.2 * (1 - u) + 0.5, d[3] > 0.85 ? 0.6 : 0, 0.6 + 0.4 * d[1], 0.6, 1, 1 - u);
        });
      }
    },
    back: `
uniform float uRing, uRingA, uGlyph, uRot, uShadow;
const vec2 F = vec2(0., 0.30); const float K = 0.36;
void main(){
  vec2 p = P(); vec4 col = vec4(0.);
  vec2 q = p - F; vec2 pl = vec2(q.x, q.y/K); float r = length(pl); float a = atan(pl.y, pl.x) + uRot;
  if(uShadow>0.){ float s = (1.-smoothstep(0.1, 0.55, length(vec2(q.x*1.2, q.y/K*0.9))))*0.35*uShadow; col = col4(vec3(.05,.05,.15), s); }
  if(uGlyph>0.){
    float aa = uAA*3.;
    float g = line(r-0.50, 0.006, aa) + line(r-0.42, 0.004, aa) + line(r-0.22, 0.004, aa)*0.8;
    g += step(0.43,r)*step(r,0.49)*step(0.5, fract(a*24./6.2832))*0.7;
    for(int i=0;i<4;i++){ float an = float(i)*1.5708 + uRot*0.5; vec2 A = 0.42*vec2(cos(an),sin(an)), B = 0.42*vec2(cos(an+1.5708),sin(an+1.5708)); g += line(sdSeg(pl,A,B), 0.003, aa)*0.8; }
    float disc = (1.-smoothstep(0.48,0.52,r))*0.35;
    col = over(col4(mix(vec3(.25,.35,1.), vec3(.75,.85,1.), clamp(g,0.,1.)), clamp(g,0.,1.)*uGlyph + disc*uGlyph*0.6), col);
  }
  if(uRingA>0.){
    float R = 0.25 + 0.75*uRing;
    float ring = line(r-R, 0.012, uAA*3.) + exp(-abs(r-R)/0.06)*0.6;
    float ring2 = line(r-R*0.82, 0.006, uAA*3.)*0.7;
    col = over(col4(mix(vec3(.45,.40,1.), vec3(.85,.9,1.), 0.5), (ring+ring2)*uRingA), col);
  }
  o = col;
}`,
    front: `
uniform float uRise, uHalo, uFlash, uCol;
const vec2 F = vec2(0., 0.30); const float K = 0.36;
void main(){
  vec2 p = P(); vec4 col = vec4(0.);
  // thin vertical light shafts rising around the ring
  if(uRise>=0. && uRise<1.){
    float cell = floor(p.x*22.); float rnd = hash(vec2(cell,1.)), rnd2 = hash(vec2(cell,4.));
    float x = (cell+0.5)/22.;
    float onRing = step(abs(x), 0.95)*step(0.35, rnd);
    float baseY = F.y + K*sqrt(max(0.9025 - x*x, 0.))*(rnd2>0.5?1.:-1.)*0.9;
    float h = (0.4 + 0.7*rnd)*smoothstep(0., 0.3, uRise);
    float y = baseY - p.y;
    float ln = 1.-smoothstep(0.08, 0.22, abs(fract(p.x*22.)-0.5));
    float sh = ln*onRing*step(0., y)*(1.-smoothstep(h*0.5, h, y))*(1.-uRise);
    col = over(col4(mix(vec3(.55,.45,1.), vec3(.6,.85,1.), rnd2), sh*0.8), col);
  }
  if(uHalo>0.){ vec2 q = p - vec2(0., -0.30); vec2 pl = vec2(q.x, q.y/0.3); float r = length(pl); float h = line(r-0.85, 0.02, uAA*3.)*0.5 + exp(-abs(r-0.85)/0.1)*0.45; col = over(col4(vec3(.62,.45,1.), h*uHalo), col); }
  if(uFlash>0.){ vec2 q = p - F; float f = exp(-dot(vec2(q.x, q.y/K), vec2(q.x, q.y/K))/0.3)*uFlash; col = over(col4(vec3(.9,.9,1.), f), col); }
  if(uCol>0.){ float c = (1.-smoothstep(0.2, 0.45, abs(p.x)))*smoothstep(-1.5, -0.2, p.y)*step(p.y, F.y)*0.35 + exp(-abs(p.x)/0.08)*0.25*step(p.y,F.y); col = over(col4(vec3(.85,.85,1.), c*uCol), col); }
  o = col;
}`,
  };
  window.SP_SCENES.normal = scene;
})();
