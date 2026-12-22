/* 上级召唤 · 依据 Duel Links 原片（silent-v05/tribute.mp4）
 * 原片分镜：场上祭品被锁定（白色瞄准框）→ 祭品化为青白能量光团、横向扫过 → 收束成一道横贯画面的白光线 →
 *          线变细成金线、线上闪点 → 上级怪兽登场。
 * 本实现：祭品 = 视频 ★3 + 聊天 ★2（关闭，进墓地），召唤 IDE ★7（橙色效果卡），金线向上下裂开，卡片从缝中登场。
 */
(function () {
  const { U } = window.SPCore; const { clamp, lerp, seg, smooth, E, bump, bez } = U;
  const POS = { a: [-0.44, 0.02], b: [0.44, 0.02] };
  const T = { hand: [0.02, 0.26], fly: { a: [0.06, 0.46], b: [0.12, 0.52] }, lock: [0.42, 0.64], release: [0.64, 0.80], sweep: [0.80, 1.06], line: [1.04, 1.30], gold: [1.30, 1.70],
    open: [1.62, 1.98], card: [1.70, 1.98], handoff: [2.30, 2.66], windowAt: 2.48, dur: 2.70 };
  const scene = {
    key: 'tribute', name: '上级召唤', color: '#cf7a3b',
    hand: { go: '上级', groups: [{ label: '解放（关闭）', cards: [{ id: 'a', name: '视频', sub: '★3', cls: 'tribute' }, { id: 'b', name: '聊天', sub: '★2', cls: 'tribute' }] }, { label: '召唤 ★7', cards: [{ id: 'h', name: 'IDE', sub: '★7 · 重型', cls: 'target', icon: 'code', fixed: true }] }] },
    icons: { a: 'video', b: 'chat' },
    card: { cls: 'effect', name: 'IDE', badge: '上级', stars: 7, art: 'code', lines: ['【工具族／效果】', '解放：视频 ★3 · 聊天 ★2', '打开重型应用 · 约 3.5 GB'] },
    T,
    versions: {
      full: {
        dur: T.dur, hand: T.hand, card: T.card, handoff: T.handoff,
        events: { consume: 0.96, result: 1.98, window: T.windowAt },
        voice: [{ at: 0.58, from: 0.0, to: 1.091, note: '海马「アドバンス召喚！」' }],
        sfx: [{ at: 0.56, from: 1.20, to: 2.229, fadeIn: 0.02, fadeOut: 0.15, note: '原片 1.20–2.23 化光 · 横扫 · 光线' }, { at: 1.66, from: 1.25, to: 1.62, gain: 0.5, fadeIn: 0.04, fadeOut: 0.2, note: '原片 1.25–1.62 复用为开缝登场' }],
        lanes: [['祭品入场', 0.06, 0.52], ['锁定', 0.42, 0.64], ['解放 · 化光', 0.64, 1.06], ['白光线', 1.04, 1.30], ['金线', 1.30, 1.70], ['开缝 · 登场', 1.62, 2.30], ['新窗口', 2.30, 2.70]],
        words: [['アドバンス', 0.61, 1.08], ['召喚！', 1.13, 1.61]],
        refMap: [[0, 1.1], [0.46, 1.25], [0.80, 1.45], [1.04, 1.62], [1.30, 1.78], [1.70, 2.1], [2.70, 2.23]],
      },
      quick: {
        dur: 1.75,
        warp: [[0, 0], [0.25, 0.46], [0.38, 0.64], [0.62, 1.04], [0.80, 1.30], [1.00, 1.62], [1.30, 1.98], [1.45, 2.30], [1.75, 2.70]],
        voice: [{ at: 0.12, from: 0.0, to: 1.091, note: '全句保留，原速' }],
        sfx: [{ at: 0.10, from: 1.20, to: 2.229, fadeIn: 0.02, fadeOut: 0.15, note: '原片 1.20–2.23' }],
        words: [['アドバンス', 0.15, 0.62], ['召喚！', 0.67, 1.15]],
        refMap: [[0, 1.1], [0.38, 1.45], [0.62, 1.62], [0.80, 1.78], [1.30, 2.1], [1.75, 2.23]],
      },
      reduced: { dur: 0.9, reduced: true, hand: [0, 0.2], card: [0.12, 0.42], handoff: [0.55, 0.88], events: { consume: 0.2, result: 0.5, window: 0.66 },
        voice: [{ at: 0.0, from: 0.0, to: 1.091 }], sfx: [] },
    },
    state(t, ctx) {
      const icons = {}, blobs = [];
      for (const k of ['a', 'b']) {
        const S0 = ctx.slots[k], [f0, f1] = T.fly[k], P0 = POS[k];
        const u = E.inOutCubic(seg(t, f0, f1));
        const p = t < f0 ? S0 : bez(S0, [S0[0], S0[1] - 0.6], [P0[0], P0[1] + 0.5], P0, u);
        const rel = seg(t, T.release[0], T.release[1]);
        icons[k] = { x: p[0], y: p[1], s: lerp(34, 46, u), op: 1 - smooth(seg(rel, 0.3, 0.9)), br: 1 + 2.4 * smooth(rel), glow: 2 + 8 * rel, glowColor: 'rgba(170,240,255,.95)' };
        const sw = E.inOutCubic(seg(t, T.sweep[0], T.sweep[1]));
        const bx = lerp(P0[0], 0, sw), size = 0.05 + 0.24 * E.outCubic(rel) + 0.12 * sw;
        blobs.push(bx, P0[1], size, t >= T.release[0] && t < T.line[0] + 0.12 ? 1 - smooth(seg(t, T.line[0], T.line[0] + 0.12)) : 0);
      }
      const lu = seg(t, T.line[0], T.line[1]), gu = seg(t, T.gold[0], T.gold[1]), ou = E.outCubic(seg(t, T.open[0], T.open[1]));
      // card emerges from the slit: vertical scale grows from the line
      const cu = E.outCubic(seg(t, T.card[0], T.card[1]));
      const hu = E.inCubic(seg(t, T.handoff[0], T.handoff[1]));
      const tg = ctx.targetP();
      const px = ctx.toPx(lerp(0, tg[0], hu), lerp(0, tg[1], hu));
      const card = t >= T.card[0] && t <= T.handoff[1] ? {
        tf: `translate(${px[0]}px, ${px[1]}px) translate(-50%,-50%) scale(${lerp(1.05, 1, cu) * lerp(1, 0.22, hu)}, ${cu * lerp(1, 0.22, hu)})`,
        op: smooth(seg(t, T.card[0], T.card[0] + 0.05)) * (1 - smooth(seg(hu, 0.65, 1))), light: 1 - smooth(seg(cu, 0.35, 1)),
        after: bump(t, T.card[1] - 0.05, T.card[1], T.card[1] + 0.35) * 0.8, afterTf: `translate(300px, 250px) translate(-50%,-50%) scale(${1 + 0.32 * seg(t, T.card[1] - 0.05, T.card[1] + 0.35)})`,
      } : { tf: 'translate(-999px,0)', op: 0 };
      return {
        icons, card, emptySlots: { a: t >= T.fly.a[0], b: t >= T.fly.b[0] },
        back: { uVeil: smooth(seg(t, T.fly.a[0], T.lock[0])) * (1 - smooth(seg(t, T.open[1], T.handoff[0]))) },
        front: {
          uLock: [smooth(seg(t, T.lock[0], T.lock[1])), 1 - smooth(seg(t, T.release[0], T.release[0] + 0.1)), 0, 0],
          uBlob: blobs,
          uLineA: t >= T.line[0] && t < T.open[1] + 0.1 ? 1 - smooth(seg(t, T.open[1] - 0.15, T.open[1] + 0.1)) : 0,
          uLineW: lerp(0.10, 0.014, E.outCubic(lu)) * lerp(1, 0.55, gu), uLineL: E.outCubic(seg(t, T.line[0], T.line[0] + 0.12)), uGold: gu, uOpen: ou,
          uFlash: 0.65 * bump(t, T.line[0], T.line[0] + 0.05, T.line[0] + 0.25),
        },
      };
    },
    points(t, ctx, st, layer) {
      const { pushP } = ctx;
      if (!this._P) { const r = U.rng(19); this._P = Array.from({ length: 200 }, () => [r(), r(), r(), r()]); }
      if (layer === 'back') return;
      // glints travelling along the gold line
      if (t > T.gold[0] - 0.1 && t < T.open[1]) {
        const on = smooth(seg(t, T.gold[0] - 0.1, T.gold[0] + 0.1)) * (1 - smooth(seg(t, T.open[0], T.open[1])));
        for (let i = 0; i < 9; i++) { const x = ((i / 9 + t * (0.25 + 0.1 * (i % 3))) % 1) * 2.4 - 1.2; pushP(x, 0, 7 + 4 * (i % 2), 0.8, 1, 0.95, 0.75, on * (1 - smooth(seg(Math.abs(x), 0.9, 1.2)))); }
      }
      // energy motes around the releasing tributes
      if (t > T.release[0] && t < T.line[1]) {
        this._P.forEach(d => {
          const k = d[0] < 0.5 ? 'a' : 'b', P0 = POS[k];
          const age = (t - T.release[0] - d[1] * 0.2); if (age < 0) return; const u = age / 0.5; if (u > 1) return;
          const a = d[2] * Math.PI * 2, r = 0.08 + u * (0.25 + 0.3 * d[3]);
          const sw = E.inOutCubic(seg(t, T.sweep[0], T.sweep[1]));
          pushP(lerp(P0[0], 0, sw) + Math.cos(a) * r * 1.6, P0[1] + Math.sin(a) * r * 0.7, 2.4 * (1 - u) + 0.6, d[3] > 0.85 ? 0.6 : 0, 0.7, 0.97, 1, 1 - u);
        });
      }
    },
    back: `
uniform float uVeil;
void main(){
  vec2 p = P();
  // a soft dark stage so the white energy reads on light wallpaper too
  float m = (1.-smoothstep(0.75, 1.15, length(vec2(p.x*0.62, p.y*1.25)) + (fbm(p*2.+3.)-.5)*0.2))*uVeil;
  o = col4(vec3(.03,.05,.12), m*0.62);
}`,
    front: `
uniform vec4 uLock;
uniform vec4 uBlob[2];
uniform float uLineA, uLineW, uLineL, uGold, uOpen, uFlash;
void main(){
  vec2 p = P(); vec4 col = vec4(0.);
  // target reticles locking onto the tributes
  if(uLock.x>0. && uLock.y>0.){
    for(int i=0;i<2;i++){
      vec2 c = vec2(i==0?-0.44:0.44, 0.02);
      float s = mix(0.42, 0.20, uLock.x);
      vec2 q = abs(p - c);
      float br = 0.;
      float L = s*0.45;
      br += line(q.x - s, 0.006, uAA*2.)*step(s-L, q.y)*step(q.y, s);
      br += line(q.y - s, 0.006, uAA*2.)*step(s-L, q.x)*step(q.x, s);
      col = over(col4(vec3(1.), br*uLock.x*uLock.y*0.95), col);
    }
  }
  // energy blobs: the released tributes become light and sweep towards the centre
  for(int i=0;i<2;i++){
    vec4 B = uBlob[i]; if(B.w<=0.) continue;
    vec2 q = (p - B.xy)/vec2(1.5, 0.75); float r = length(q);
    float th = atan(q.y, q.x);
    float n = fbm(vec2(th*2.5, uT*3.) + float(i)*4.);
    float body = 1.-smoothstep(B.z*0.55, B.z*(1.+0.25*n), r);
    float rays = pow(max(0., noise(vec2(th*8., uT*2.+float(i)))-0.35)/0.65, 2.)*exp(-r/(B.z*1.6+0.05));
    vec3 c = mix(vec3(.55,.92,1.), vec3(1.), smoothstep(0.3,0.9,body));
    col = over(col4(c, clamp(body + rays*0.8 + exp(-r/(B.z+0.02))*0.3,0.,1.)*B.w), col);
  }
  // the horizontal light line: white → thin gold; then it splits open vertically
  if(uLineA>0.){
    float L = 1.25*uLineL; float inX = 1.-smoothstep(L-0.15, L, abs(p.x));
    float gap = 0.42*uOpen;
    float d = max(abs(p.y) - gap, 0.);
    float ln = (1.-smoothstep(uLineW*0.5, uLineW, d)) * inX;
    float glow = exp(-d/(0.04+uLineW))*inX*0.55;
    vec3 c = mix(vec3(1.), vec3(1.,.82,.42), uGold*smoothstep(uLineW*0.2, uLineW*0.9, d));
    float fill = exp(-p.x*p.x/0.35)*(1.-smoothstep(gap*0.35, gap*1.05, abs(p.y)))*step(0.001,uOpen)*0.9*(1.-smoothstep(0.45,0.95,uOpen));
    col = over(col4(c, (ln + glow)*uLineA), over(col4(vec3(1.,.97,.9), fill*uLineA), col));
  }
  if(uFlash>0.){ float f = exp(-p.y*p.y/0.02)*(1.-smoothstep(0.6,1.3,abs(p.x)))*uFlash; col = over(col4(vec3(1.), f), col); }
  o = col;
}`,
  };
  window.SP_SCENES.tribute = scene;
})();
