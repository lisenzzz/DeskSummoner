/* 死者苏生 · 依据 Duel Links 原片（silent-v05/revive.mp4）
 * 原片分镜：魔法卡发动 → 背景浮现象形文字 → 青色线条勾勒出苏生护符 → 护符变白发光、红宝石点亮、光芒放射 → 光芒收拢、护符停驻后淡出。
 * 语义：死者苏生是魔法卡（绿色），不作为怪兽卡框；最后登场的是被苏生窗口自己的卡（这里为通常怪兽黄框的备忘录）。
 * 护符为本项目原创造型（安卡环 + 卷翼 + 水晶刃 + 宝石），并非复制原作卡图。
 */
(function () {
  const { U } = window.SPCore; const { clamp, lerp, seg, smooth, E, bump, bez } = U;
  const EC = [0, -0.10];  // emblem origin
  const T = { hand: [0.02, 0.26], spell: [0.0, 0.40], activate: [0.30, 0.62], spellOut: [0.55, 0.80], glyph: [0.50, 0.85], draw: [0.80, 1.30],
    rise: [0.95, 1.70], fill: [1.30, 1.62], bloom: [1.62, 1.85, 2.10], settle: [2.05, 2.40], card: [2.05, 2.40], handoff: [2.50, 2.86], windowAt: 2.68, dur: 3.10 };
  const scene = {
    key: 'revive', name: '死者苏生', color: '#1fa088',
    hand: { go: '发动', groups: [{ label: '魔法', cards: [{ id: 's', name: '死者苏生', sub: '魔法', cls: 'spell', glyph: 'reborn' }] }, { label: '墓地 · 最近关闭', cards: [{ id: 'a', name: '备忘录', sub: '3 分钟前', cls: 'grave' }, { id: 'v', name: '视频', sub: '12 分钟前', cls: 'grave', icon: 'video', fixed: true }] }] },
    icons: { a: 'notes' },
    props: [{ cls: 'sp-mini spell', html: '<i></i><span>死者苏生</span>' }],
    card: { cls: 'normal', name: '备忘录', badge: '苏生', stars: 1, art: 'notes', lines: ['【工具族】', '会议纪要 · 3 分钟前关闭', '按原位置与大小恢复'] },
    T,
    versions: {
      full: {
        dur: T.dur, hand: T.hand, card: T.card, handoff: T.handoff,
        events: { ghost: 2.00, result: T.windowAt, window: T.windowAt },
        voice: [{ at: 0.10, from: 0.0, to: 2.554, note: '海马「魔法発動、死者蘇生！」' }],
        sfx: [{ at: 0.65, from: 1.30, to: 3.019, fadeIn: 0.03, fadeOut: 0.3, note: '原片 1.30–3.02 护符 · 放光 · 收拢' }],
        lanes: [['魔法发动', 0.0, 0.62], ['象形文字', 0.50, 0.85], ['护符勾勒', 0.80, 1.30], ['墓地窗口上升', 0.95, 1.70], ['护符点亮', 1.30, 1.62], ['放光', 1.62, 2.10], ['苏生登场', 2.05, 2.50], ['原位恢复', 2.50, 3.10]],
        words: [['魔法発動、', 0.15, 1.05], ['死者蘇生！', 1.40, 2.50]],
        refMap: [[0, 1.2], [0.80, 1.45], [1.30, 1.72], [1.62, 1.88], [2.10, 2.3], [2.40, 2.6], [3.10, 3.0]],
      },
      quick: {
        dur: 2.06,
        warp: [[0, 0], [0.20, 0.35], [0.35, 0.80], [0.60, 1.30], [0.90, 1.62], [1.25, 2.05], [1.50, 2.40], [1.70, 2.50], [2.06, 3.10]],
        voice: [{ at: 0.25, from: 1.20, to: 2.554, note: '只用「死者蘇生！」，原速' }],
        sfx: [{ at: 0.15, from: 1.30, to: 2.80, fadeIn: 0.03, fadeOut: 0.3, note: '原片 1.30–2.80' }],
        words: [['死者蘇生！', 0.45, 1.55]],
        refMap: [[0, 1.2], [0.35, 1.45], [0.60, 1.72], [0.90, 1.88], [1.50, 2.6], [2.06, 3.0]],
      },
      reduced: { dur: 0.9, reduced: true, hand: [0, 0.2], card: [0.12, 0.42], handoff: [0.55, 0.88], events: { ghost: 0.3, result: 0.66, window: 0.66 },
        voice: [{ at: 0.0, from: 1.20, to: 2.554 }], sfx: [] },
    },
    state(t, ctx) {
      const S0 = ctx.slots.a;
      const ru = E.inOutCubic(seg(t, T.rise[0], T.rise[1]));
      const loop = [EC[0], EC[1] - 0.34];
      const p = t < T.rise[0] ? S0 : bez(S0, [S0[0], 1.0], [0, 0.75], loop, ru);
      const icons = { a: { x: p[0], y: p[1], s: lerp(34, 40, ru), op: 1 - smooth(seg(t, T.card[0] - 0.05, T.card[0] + 0.12)), br: 1 + 1.4 * smooth(seg(t, T.fill[0], T.bloom[1])), glow: 3 + 7 * ru, glowColor: 'rgba(160,255,230,.95)', front: t > T.rise[0] + 0.15 } };
      // spell card: rises, flips face up, activates, then dissolves into light
      const su = seg(t, T.spell[0], T.spell[1]);
      const sp0 = ctx.toPx(...ctx.slots.s), sp1 = ctx.toPx(0, -0.15);
      const mv = E.inOutCubic(su);
      const flip = 180 * (1 - E.inOutCubic(seg(t, 0.12, 0.40)));
      const act = bump(t, T.activate[0], T.activate[0] + 0.12, T.activate[1]);
      const out = seg(t, T.spellOut[0], T.spellOut[1]);
      const props = [{ op: su <= 0 ? 0 : 1 - smooth(out), tf: `translate(${lerp(sp0[0], sp1[0], mv)}px, ${lerp(sp0[1], sp1[1], mv)}px) translate(-50%,-50%) perspective(500px) rotateY(${flip}deg) scale(${lerp(1, 1.5, mv) * (1 + 0.15 * out)})`, filter: `brightness(${1 + act * 0.8 + out * 2.5}) drop-shadow(0 0 ${8 + 16 * act}px rgba(120,240,200,.9))` }];
      const fill = E.inOutSine(seg(t, T.fill[0], T.fill[1]));
      const settle = seg(t, T.settle[0], T.settle[1]);
      return {
        icons, props, emptySlots: { s: t >= T.spell[0] + 0.01, a: t >= T.rise[0] },
        back: { uGlyph: smooth(seg(t, T.glyph[0], T.glyph[1])) * (1 - smooth(seg(t, T.settle[0], T.settle[1] + 0.3))), uScroll: t * 0.12 },
        front: { uDraw: E.inOutSine(seg(t, T.draw[0], T.draw[1])), uFill: fill, uEmA: smooth(seg(t, T.draw[0], T.draw[0] + 0.1)) * (1 - smooth(settle)), uLift: 0.12 * E.inCubic(settle),
                 uBloom: bump(t, ...T.bloom), uRays: bump(t, T.bloom[0], T.bloom[1], T.settle[1]), uRot: t * 0.6, uGem: smooth(seg(t, T.fill[0] + 0.1, T.fill[1])) * (1 - smooth(settle)), uWing: 1 + 0.12 * E.outBack(seg(t, T.fill[0], T.bloom[1])) },
      };
    },
    points(t, ctx, st, layer) {
      const { pushP } = ctx;
      if (!this._P) { const r = U.rng(23); this._P = Array.from({ length: 240 }, () => [r(), r(), r(), r()]); }
      if (layer === 'back') return;
      // light streaming up along the blade with the rising window
      if (t > T.rise[0] && t < T.bloom[2]) {
        const on = smooth(seg(t, T.rise[0], T.rise[0] + 0.2)) * (1 - smooth(seg(t, T.bloom[1], T.bloom[2])));
        this._P.slice(0, 90).forEach(d => {
          const u = ((d[0] + t * (0.7 + d[1] * 0.6)) % 1);
          pushP((d[2] - 0.5) * 0.14 * (1 - u), lerp(0.85, -0.3, u), 1.8 + 1.6 * d[3], d[3] > 0.85 ? 0.6 : 0, 0.6, 1, 0.9, on * (1 - u) * 0.9);
        });
      }
      // emblem dissolving into rising motes
      if (t > T.settle[0] && t < T.settle[1] + 0.4) {
        const age = t - T.settle[0];
        this._P.forEach(d => {
          const u = (age - d[0] * 0.2) / 0.5; if (u < 0 || u > 1) return;
          const x = (d[1] - 0.5) * 1.1, y = -0.6 + d[2] * 1.1 - u * 0.4;
          pushP(x, y, 2.4 * (1 - u) + 0.5, d[3] > 0.85 ? 0.6 : 0, 0.85, 1, 0.95, 1 - u);
        });
      }
    },
    back: `
uniform float uGlyph, uScroll;
void main(){
  vec2 p = P(); vec4 col = vec4(0.);
  if(uGlyph>0.){
    // a soft panel of hieroglyph-like strokes behind the emblem
    float m = (1.-smoothstep(0.62, 0.92, abs(p.x)))*(1.-smoothstep(0.85, 1.12, abs(p.y+0.1)));
    col = col4(vec3(.04,.03,.10), m*0.6*uGlyph);
    vec2 g = vec2(p.x, p.y + uScroll);
    vec2 cs = vec2(0.085, 0.12); vec2 cell = floor(g/cs); vec2 f = fract(g/cs) - 0.5;
    float h = hash(cell), h2 = hash(cell+3.), h3 = hash(cell+7.);
    float aa = uAA*2./cs.x;
    float s = 0.;
    s += (1.-smoothstep(0.04, 0.04+aa, abs(f.x - (h-0.5)*0.4)))*step(abs(f.y), 0.32)*step(0.4,h2);
    s += (1.-smoothstep(0.04, 0.04+aa, abs(f.y - (h2-0.5)*0.4)))*step(abs(f.x), 0.30)*step(0.5,h3);
    s += line(length(f - vec2((h3-0.5)*0.3, (h-0.5)*0.3)) - 0.16, 0.035, aa)*step(0.65,h);
    s *= step(0.25, hash(vec2(cell.y, 9.)));
    col = over(col4(vec3(.62,.62,.95), clamp(s,0.,1.)*m*0.42*uGlyph), col);
  }
  o = col;
}`,
    front: `
uniform float uDraw, uFill, uEmA, uLift, uBloom, uRays, uRot, uGem, uWing;
const vec2 EC = vec2(0., -0.10);
float sdBezQ(vec2 p, vec2 A, vec2 B, vec2 C){ // distance to quadratic curve, sampled
  float d = 9.; vec2 prev = A;
  for(int i=1;i<=10;i++){ float t = float(i)/10.; vec2 q = mix(mix(A,B,t), mix(B,C,t), t); d = min(d, sdSeg(p, prev, q)); prev = q; }
  return d;
}
float emblem(vec2 p, out float gemD, out float bladeD){
  vec2 q = p - EC - vec2(0., -uLift);
  vec2 qw = vec2(abs(q.x), q.y);
  // ankh loop
  float loopD = abs(length((q - vec2(0., -0.36))/vec2(0.15, 0.20)) - 1.)*0.17 - 0.036;
  // cross bar with tapered ends
  float bar = sdSeg(q, vec2(-0.28, -0.12), vec2(0.28, -0.12)) - mix(0.048, 0.020, smoothstep(0.1, 0.28, abs(q.x)));
  // scroll wings (mirrored), scaled outward by uWing
  vec2 w = vec2(qw.x/uWing, qw.y);
  float wing = min(sdBezQ(w, vec2(0.26,-0.12), vec2(0.52,-0.18), vec2(0.50,-0.44)), sdBezQ(w, vec2(0.50,-0.44), vec2(0.47,-0.58), vec2(0.36,-0.50))) - mix(0.034, 0.016, smoothstep(0.3, 0.55, w.x));
  wing = min(wing, sdBezQ(w, vec2(0.22,-0.06), vec2(0.40,0.02), vec2(0.44,-0.12)) - 0.020);
  // crystal blade
  float by = clamp((q.y + 0.04)/0.66, 0., 1.);
  bladeD = abs(q.x) - mix(0.075, 0.0, by*by) ; bladeD = max(bladeD, max(-0.04 - q.y, q.y - 0.62));
  gemD = length(q - vec2(0., -0.12)) - 0.062;
  return min(min(loopD, bar), min(wing, bladeD));
}
void main(){
  vec2 p = P(); vec4 col = vec4(0.);
  if(uEmA>0.){
    float gemD, bladeD;
    float d = emblem(p, gemD, bladeD);
    vec2 q = p - EC;
    // stroke draw-on from the top centre outward and down, mirrored
    float ang = acos(clamp(-(q.y+0.36)/max(length(q - vec2(0.,-0.36)),1e-3), -1., 1.))/3.14159;
    float reveal = 1.-smoothstep(uDraw*1.15-0.06, uDraw*1.15, ang*0.75 + max(q.y+0.36,0.)*0.35);
    float outline = line(d, 0.006, uAA*1.6)*reveal;
    float glow = exp(-abs(d)/0.03)*reveal*0.5;
    float fill = (1.-smoothstep(-uAA*1.5, uAA*1.5, d))*uFill;
    // silver / pearl fill with a cool rim; crystal blade violet
    vec3 fc = mix(vec3(.84,.92,.97), vec3(1.), smoothstep(0.,-0.02,d));
    fc = mix(fc, mix(vec3(.62,.50,.98), vec3(.92,.88,1.), smoothstep(0.,-0.025,bladeD)), 1.-smoothstep(-0.002,0.002,bladeD - d - 0.0001)*0. );
    if(bladeD <= d + 0.0005) fc = mix(vec3(.55,.42,.95), vec3(.95,.92,1.), smoothstep(0.,-0.03,bladeD));
    vec4 e = col4(vec3(.45,.95,1.), (outline + glow)*(1.-uFill*0.6));
    // soft pearl light filling the ankh loop once the emblem ignites
    float lp = length((q - vec2(0., -0.36))/vec2(0.15, 0.20));
    e = over(col4(vec3(.92,1.,.98), (1.-smoothstep(0.55, 1.0, lp))*uFill*0.55), e);
    e = over(col4(fc, fill), e);
    // ruby
    float gem = (1.-smoothstep(-uAA*1.5, uAA*1.5, gemD))*uGem;
    vec3 gc = mix(vec3(.75,.06,.05), vec3(1.,.55,.4), smoothstep(0.03,-0.04, gemD + length(q-vec2(-0.02,-0.15))*0.3));
    e = over(col4(gc, gem), e);
    e = over(col4(vec3(1.,.4,.3), exp(-max(gemD,0.)/0.05)*uGem*0.6*(1.-gem)), e);
    col = over(e*uEmA, col);
  }
  if(uRays>0.){
    vec2 q = p - (EC + vec2(0., -0.12)); float th = atan(q.y,q.x) + uRot*0.3; float r = length(q);
    float ray = pow(max(0., noise(vec2(th*7., 2.)) - 0.3)/0.7, 2.)*exp(-r/0.85)*smoothstep(0.05,0.3,r);
    col = over(col4(vec3(.85,1.,.97), ray*uRays*0.85), col);
  }
  if(uBloom>0.){ vec2 q = p - (EC + vec2(0., -0.2)); float b = exp(-dot(vec2(q.x*0.9,q.y*0.7),vec2(q.x*0.9,q.y*0.7))/0.35)*uBloom*0.8; col = over(col4(vec3(.94,1.,.98), b), col); }
  o = col;
}`,
  };
  window.SP_SCENES.revive = scene;
})();
