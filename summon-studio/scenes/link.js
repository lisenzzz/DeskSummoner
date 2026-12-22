/* 连接召唤 · 依据 Duel Links 原片（silent-v05/link.mp4）
 * 原片分镜：素材化为带螺旋数据环的光球，从上方纵向坠落 → 纵向数据流转场 → 黑底菱形电路回路展开、中心连接门 →
 *          青色电流从各方向注入连接门，每次冲击红白闪光、对应方向箭头亮红 → 箭头全部点亮、HUD 虚线环、紫色网格 →
 *          爆发出方块粒子隧道 → 白场 → 连接怪兽登场。
 * 本实现：三个窗口按它们在屏幕上相对召唤点的方位（上 / 左 / 右下）注入，生成 LINK-3 会话卡。
 */
(function () {
  const { U } = window.SPCore; const { clamp, lerp, seg, smooth, E, bump } = U;
  const DIRS = { a: [0, -1], b: [-1, 0], c: [Math.SQRT1_2, Math.SQRT1_2] };
  const ARROW_IDX = { a: 1, b: 3, c: 7 };   // tl,t,tr,l,r,bl,b,br
  const ARROW_POS = [[-0.36, -0.36], [0, -0.45], [0.36, -0.36], [-0.45, 0], [0.45, 0], [-0.36, 0.36], [0, 0.45], [0.36, 0.36]];
  const COLS = { a: -0.42, b: 0.0, c: 0.42 };
  const T = {
    hand: [0.02, 0.28], rise: { a: [0.06, 0.48], b: [0.10, 0.52], c: [0.14, 0.56] }, fall: { a: [0.50, 1.02], b: [0.56, 1.06], c: [0.62, 1.10] },
    streak: [0.92, 1.04, 1.26], circuit: [1.08, 1.48], gate: [1.12, 1.42],
    entry: { a: [1.62, 1.86], b: [2.04, 2.28], c: [2.44, 2.68] }, allLit: [2.74, 3.06], burst: 3.42, whiteHold: 0.14, dissolve: 0.30,
    tunnel: [3.42, 4.12], card: [3.62, 3.96], handoff: [4.10, 4.46], windowAt: 4.28, dur: 4.50,
  };
  const scene = {
    key: 'link', name: '连接召唤', color: '#2f7fd0',
    hand: { go: '连接', groups: [{ label: '连接素材 · 方位', cards: [{ id: 'a', name: 'Safari', sub: '上方' }, { id: 'b', name: '备忘录', sub: '左侧' }, { id: 'c', name: '代码', sub: '右下' }] }] },
    icons: { a: 'safari', b: 'notes', c: 'code' },
    card: { cls: 'link', name: '会话 LINK', badge: '连接', link: 3, art: 'safari', arrows: ['t', 'l', 'br'], lines: ['【会话／连接】', 'Safari ↑ · 备忘录 ← · 代码 ↘', '点击按原位置恢复 3 个窗口'] },
    T,
    versions: {
      full: {
        dur: T.dur, hand: T.hand, card: T.card, handoff: T.handoff,
        events: { close1: T.entry.a[1], close2: T.entry.b[1], close3: T.entry.c[1], result: 3.50, window: T.windowAt },
        voice: [{ at: 0.0, from: 0.0, to: 1.75, note: 'Playmaker「サーキットコンバイン！」' }, { at: 2.84, from: 2.00, to: 3.042, note: '「リンク召喚！」（剪掉句间停顿，不变速）' }],
        sfx: [{ at: 0.0, from: 0.10, to: 1.30, fadeOut: 0.08, note: '原片 0.10–1.30 数据光球' }, { at: 1.10, from: 1.30, to: 3.45, fadeIn: 0.06, fadeOut: 0.08, note: '原片 1.30–3.45 回路 · 注入 · 箭头' },
              { at: 3.22, from: 3.55, to: 4.85, fadeIn: 0.06, fadeOut: 0.3, note: '原片 3.55–4.85 爆发 · 方块隧道' }],
        lanes: [['素材数据化', 0.06, 1.10], ['数据流转场', 0.92, 1.26], ['连接回路 · 连接门', 1.08, 1.62], ['注入 ↑', 1.62, 1.92], ['注入 ←', 2.04, 2.34], ['注入 ↘', 2.44, 2.74], ['箭头全亮 · HUD', 2.74, 3.42], ['方块隧道爆发', 3.42, 4.10], ['连接卡', 3.62, 4.10], ['会话卡', 4.10, 4.50]],
        words: [['サーキットコンバイン！', 0.15, 1.65], ['リンク', 2.89, 3.30], ['召喚！', 3.35, 3.76]],
        refMap: [[0, 0], [0.5, 0.15], [1.05, 0.95], [1.26, 1.2], [1.48, 1.45], [1.86, 2.0], [2.28, 2.4], [2.68, 2.85], [3.06, 3.5], [3.42, 3.75], [4.1, 4.9], [4.5, 5.3]],
      },
      quick: {
        dur: 2.10,
        warp: [[0, 0], [0.20, 0.50], [0.40, 1.05], [0.55, 1.45], [0.70, 1.86], [0.85, 2.28], [1.00, 2.68], [1.12, 3.10], [1.40, 3.42], [1.62, 3.80], [1.80, 4.10], [2.10, 4.50]],
        voice: [{ at: 0.40, from: 2.00, to: 3.042, note: '只用「リンク召喚！」，原速' }],
        sfx: [{ at: 0.30, from: 1.30, to: 2.30, fadeOut: 0.06, note: '原片 1.30–2.30 回路 · 注入' }, { at: 1.25, from: 3.60, to: 4.45, fadeIn: 0.05, fadeOut: 0.25, note: '原片 3.60–4.45 爆发' }],
        words: [['リンク', 0.45, 0.86], ['召喚！', 0.91, 1.32]],
        refMap: [[0, 0], [0.40, 0.95], [0.55, 1.45], [1.00, 2.85], [1.40, 3.75], [2.10, 5.3]],
      },
      reduced: { dur: 0.9, reduced: true, hand: [0, 0.2], card: [0.12, 0.42], handoff: [0.55, 0.88], events: { close1: 0.2, close2: 0.2, close3: 0.2, result: 0.5, window: 0.66 },
        voice: [{ at: 0.0, from: 2.00, to: 3.042 }], sfx: [] },
    },

    state(t, ctx) {
      const { slots } = ctx;
      const tw = T.burst + T.whiteHold, dis = seg(t, tw, tw + T.dissolve);
      const end = 1 - smooth(seg(t, T.burst + 0.06, tw + T.dissolve));
      const icons = {}, entry = [], arr = new Array(8).fill(0), imp = [];
      for (const k of ['a', 'b', 'c']) {
        const S0 = slots[k];
        let p = S0, s = 34, op = 1, br = 1, glow = 0;
        const [r0, r1] = T.rise[k], [f0, f1] = T.fall[k], [e0, e1] = T.entry[k];
        if (t >= r0) { const u = E.inCubic(seg(t, r0, r1)); p = [S0[0], lerp(S0[1], -1.65, u)]; glow = 4 * u; }
        if (t >= f0) { const u = E.inQuad(seg(t, f0, f1)); p = [COLS[k], lerp(-1.6, 0.55, u)]; s = 40; glow = 8; op = 1 - smooth(seg(t, f1 - 0.1, f1)); }
        if (t >= f1) op = 0;
        if (t >= e0 - 0.08) {
          const u = E.inQuad(seg(t, e0, e1)), d = DIRS[k];
          const dist = lerp(1.32, 0.36, u), wob = 0.035 * Math.sin(u * 18) * (1 - u);
          p = [d[0] * dist - d[1] * wob, d[1] * dist + d[0] * wob]; s = 36; glow = 8;
          op = smooth(seg(t, e0 - 0.08, e0)) * (1 - smooth(seg(t, e1 - 0.02, e1 + 0.04)));
          br = 1 + 2 * smooth(seg(t, e1 - 0.06, e1 + 0.02));
          if (t < e1 + 0.05) entry.push(d[0], d[1], u, 1); else entry.push(0, 0, 0, 0);
        } else entry.push(0, 0, 0, 0);
        arr[ARROW_IDX[k]] = smooth(seg(t, e1, e1 + 0.08));
        imp.push(bump(t, e1 - 0.02, e1 + 0.04, e1 + 0.32));
        icons[k] = { x: p[0], y: p[1], s, op, br, glow, glowColor: 'rgba(120,230,255,.95)' };
      }
      const fallOrbs = ['a', 'b', 'c'].map(k => { const [f0, f1] = T.fall[k]; const u = E.inQuad(seg(t, f0, f1)); return [COLS[k], lerp(-1.6, 0.55, u), t >= f0 && t < f1 + 0.04 ? 1 - smooth(seg(t, f1 - 0.08, f1 + 0.04)) : 0, 0]; }).flat();
      const allLit = smooth(seg(t, T.allLit[0], T.allLit[1]));
      return {
        icons, emptySlots: { a: t >= T.rise.a[0], b: t >= T.rise.b[0], c: t >= T.rise.c[0] },
        back: { uField: E.outCubic(seg(t, T.circuit[0], T.circuit[1])) * end, uCirc: seg(t, T.circuit[0], T.circuit[1] + 0.3), uGate: E.outBack(seg(t, T.gate[0], T.gate[1])) * end,
                uArr: arr, uPurple: allLit * end, uPulse: t },
        front: { uOrbs: fallOrbs, uStreak: bump(t, ...T.streak), uEntry: entry, uImp: imp, uHud: allLit * (1 - smooth(seg(t, T.burst + 0.2, T.burst + 0.6))), uHudR: 1 + 1.4 * E.outCubic(seg(t, T.burst, T.burst + 0.6)),
                 uFlashR: 0.05 + 1.0 * E.outExpo(seg(t, T.burst, T.burst + 0.2)), uFlashA: t >= T.burst && dis < 1 ? 1 : 0, uDis: dis <= 0 ? -0.2 : lerp(0, 1.45, E.inOutSine(dis)) },
        _end: end,
      };
    },

    points(t, ctx, st, layer) {
      const { pushP } = ctx;
      if (!this._P) { const r = U.rng(11); this._P = { cubes: Array.from({ length: 420 }, () => [r(), r(), r(), r(), r()]), sparks: Array.from({ length: 240 }, () => [r(), r(), r(), r()]), data: Array.from({ length: 300 }, () => [r(), r(), r(), r()]) }; }
      const P = this._P;
      if (layer === 'back') {
        // drifting purple bokeh behind the grid once all arrows are lit
        const pu = st.back.uPurple; if (pu <= 0) return;
        P.data.slice(0, 120).forEach(d => {
          const x = (d[0] * 2 - 1) * 1.0, y = (d[1] * 2 - 1) * 1.0; if (Math.abs(x) + Math.abs(y) > 1.0) return;
          pushP(x, y + Math.sin(t + d[2] * 6) * 0.03, 6 + 10 * d[3], 0, 0.55, 0.35, 1, pu * 0.22);
        });
        return;
      }
      // sparks streaming off the falling data orbs
      for (const k of ['a', 'b', 'c']) {
        const [f0, f1] = T.fall[k]; if (t < f0 || t > f1 + 0.1) continue;
        const u = E.inQuad(seg(t, f0, f1)); const y = lerp(-1.6, 0.55, u);
        P.data.forEach((d, i) => {
          if (i % 3 !== ['a', 'b', 'c'].indexOf(k)) return;
          const age = (d[0] * 0.3), yy = y - age * 2.4 + 0.05, xx = COLS[k] + (d[1] - 0.5) * 0.18 * (1 + age * 3);
          pushP(xx, yy, 2.2 * (1 - age / 0.3), d[2] > 0.85 ? 0.6 : 0, 0.7, 0.95, 1, (1 - age / 0.3) * (1 - smooth(seg(t, f1 - 0.06, f1 + 0.08))));
        });
      }
      // impact sparks at the gate
      for (const k of ['a', 'b', 'c']) {
        const e1 = T.entry[k][1], age = t - e1; if (age < 0 || age > 0.5) continue;
        const d = DIRS[k];
        P.sparks.forEach((s, i) => {
          if (i % 3 !== ['a', 'b', 'c'].indexOf(k)) return;
          const a = Math.atan2(d[1], d[0]) + Math.PI + (s[0] - 0.5) * 2.4;
          const dist = 0.3 + (0.4 + s[1]) / 3.5 * (1 - Math.exp(-3.5 * age));
          const u = age / (0.3 + 0.2 * s[2]); if (u >= 1) return;
          pushP(Math.cos(a) * dist, Math.sin(a) * dist, 2.6 * (1 - u) + 0.5, s[3] > 0.8 ? 0.7 : 0, 1, s[3] > 0.5 ? 0.55 : 0.95, s[3] > 0.5 ? 0.5 : 1, 1 - u);
        });
      }
      // cube tunnel bursting toward the viewer
      const [c0, c1] = T.tunnel;
      if (t >= c0 && t < c1) {
        P.cubes.forEach(d => {
          const birth = c0 + d[0] * 0.5, age = t - birth; if (age < 0) return;
          const life = 0.38 + 0.3 * d[1]; if (age > life) return;
          const u = age / life, a = d[2] * Math.PI * 2;
          const r = 0.12 + Math.pow(u, 1.6) * (1.1 + 0.6 * d[3]);
          const fade = (1 - smooth(seg(t, c1 - 0.25, c1))) * smooth(seg(u, 0, 0.12)) * (1 - u * 0.6);
          const c = d[4] < 0.45 ? [0.72, 0.55, 1] : d[4] < 0.8 ? [0.95, 0.97, 1] : [0.45, 0.85, 1];
          pushP(Math.cos(a) * r, Math.sin(a) * r * 0.92, 8 + 34 * u * u * (0.6 + d[3] * 0.6), -(0.02 + d[1] * 1.4 + age * 3), c[0], c[1], c[2], fade);
        });
      }
    },

    back: `
uniform float uField, uCirc, uGate, uPurple, uPulse;
uniform float uArr[8];
float sdChamferBox(vec2 p, float b, float ch){ vec2 q = abs(p); float d = max(q.x, q.y) - b; float c = (q.x + q.y)*0.7071 - (b*1.4142 - ch); return max(d, c); }
float tri(vec2 p, vec2 c, vec2 dir, float s){ vec2 q = p - c; vec2 n = vec2(-dir.y, dir.x); float a = dot(q, dir), b = dot(q, n); return max(-a - s*0.5, abs(b)*1.6 + a - s*0.6); }
void main(){
  vec2 p = P();
  vec4 col = vec4(0.);
  if(uField>0.){
    float n = (fbm(p*2.+5.)-.5)*0.15;
    float dm = abs(p.x)+abs(p.y);
    float D = 1.08*uField;
    float m = 1.-smoothstep(D-0.12, D+0.02, dm + n);
    // black field → violet grid later
    vec3 base = mix(vec3(.01,.02,.05), vec3(.10,.05,.24), uPurple);
    col = col4(base, m*0.86);
    // circuit traces on a 45° grid, drawn from the centre outward, with travelling pulses
    vec2 r = vec2(p.x+p.y, p.y-p.x)*0.7071;
    float cs = 0.135; vec2 cell = floor(r/cs); vec2 f = fract(r/cs) - 0.5;
    float h1 = hash(cell), h2 = hash(cell+7.3), h3 = hash(cell+3.1);
    float aa = uAA*3./cs;
    float lines = 0.;
    if(h1>0.35) lines = max(lines, 1.-smoothstep(0.035-aa, 0.035+aa, abs(f.y - (h2-0.5)*0.6)));
    if(h3>0.45) lines = max(lines, (1.-smoothstep(0.035-aa, 0.035+aa, abs(f.x - (h1-0.5)*0.6)))*step(f.y, (h2-0.5)*0.6+0.02));
    float pad = 1.-smoothstep(0.07, 0.10, length(f - vec2((h1-0.5)*0.6, (h2-0.5)*0.6)));
    lines = max(lines, pad*step(0.6,h3));
    float reveal = smoothstep(uCirc*1.3 - 0.05, uCirc*1.3 - 0.25, dm + h1*0.15);
    float pulse = smoothstep(0.92, 1.0, fract(dm*1.8 - uPulse*1.2 + h1*0.3));
    vec3 lc = mix(vec3(.10,.42,.85), vec3(.55,.92,1.), pulse);
    col = over(col4(lc, lines*reveal*m*(0.55+0.45*pulse)), col);
    // faint violet grid once the link is complete
    if(uPurple>0.){ vec2 g = abs(fract(p*9.)-0.5); float gl = (1.-smoothstep(0.46,0.49,max(g.x,g.y)))*0.0 + (1.-smoothstep(0.015,0.03,min(g.x,g.y)))*0.25; col = over(col4(vec3(.55,.45,1.), gl*m*uPurple), col); }
  }
  if(uGate>0.){
    vec2 q = p/max(uGate,0.05);
    // metallic chamfered frame
    float d = sdChamferBox(q, 0.33, 0.10);
    float frame = 1.-smoothstep(0.045-uAA*2., 0.045+uAA*2., abs(d+0.03));
    float inner = 1.-smoothstep(-0.075, -0.06, d);
    float lgt = 0.55 + 0.45*dot(normalize(q+1e-4), vec2(-0.6,-0.8));
    vec3 metal = mix(vec3(.30,.32,.38), vec3(.86,.88,.92), lgt) * (0.8+0.2*step(0.5,fract((q.x-q.y)*14.)));
    // glowing core disc inside the gate
    float rc = length(q);
    float disc = 1.-smoothstep(0.235, 0.255, rc);
    vec3 dc = mix(vec3(1.), vec3(.62,.86,.92), smoothstep(0.0, 0.25, rc));
    vec4 g = col4(dc, disc*0.96);
    g = over(col4(metal, frame), g);
    // inner corner brackets
    for(int i=0;i<4;i++){ float an = 0.7854 + float(i)*1.5708; vec2 c = 0.22*vec2(cos(an), sin(an)); float b = 1.-smoothstep(0.02, 0.03, max(abs(q.x-c.x), abs(q.y-c.y))-0.015); g = over(col4(vec3(.75,.78,.85), b*0.0), g); }
    col = over(g*clamp(uGate,0.,1.), col);
    // eight arrow markers: grey → lit red
    vec2 AP[8]; AP[0]=vec2(-0.36,-0.36);AP[1]=vec2(0.,-0.45);AP[2]=vec2(0.36,-0.36);AP[3]=vec2(-0.45,0.);AP[4]=vec2(0.45,0.);AP[5]=vec2(-0.36,0.36);AP[6]=vec2(0.,0.45);AP[7]=vec2(0.36,0.36);
    for(int i=0;i<8;i++){
      vec2 dir = normalize(AP[i]);
      float td = tri(q, AP[i], dir, 0.075);
      float m = 1.-smoothstep(-uAA*2., uAA*2., td);
      float lit = uArr[i];
      vec3 ac = mix(vec3(.55,.58,.66), vec3(1.,.18,.12), lit);
      float glow = exp(-max(td,0.)/0.03)*lit*0.8;
      col = over(col4(ac, m*clamp(uGate,0.,1.)), over(col4(vec3(1.,.25,.15), glow*clamp(uGate,0.,1.)), col));
    }
  }
  o = col;
}`,

    front: `
uniform vec4 uOrbs[3];
uniform vec4 uEntry[3];
uniform float uImp[3];
uniform float uStreak, uHud, uHudR, uFlashR, uFlashA, uDis;
void main(){
  vec2 p = P();
  vec4 col = vec4(0.);
  // falling data orbs with double-helix data rings above them
  for(int i=0;i<3;i++){
    vec4 O = uOrbs[i]; if(O.z<=0.) continue;
    vec2 q = p - O.xy;
    float above = smoothstep(0.02, -0.04, q.y)*(1.-smoothstep(0.7, 1.05, -q.y));
    float ph = q.y*26. + uT*24.;
    float s1 = abs(q.x - 0.075*sin(ph)), s2 = abs(q.x - 0.075*sin(ph+3.1416));
    float front1 = 0.6+0.4*cos(ph), front2 = 0.6-0.4*cos(ph);
    float helix = (line(s1, 0.006, uAA*2.)*front1 + line(s2, 0.006, uAA*2.)*front2)*above;
    float rings = (1.-smoothstep(0.0, 0.25, abs(fract(q.y*9.+uT*4.)-0.5)*2.-0.8))*(1.-smoothstep(0.07,0.09,abs(q.x)))*above*0.35;
    float core = exp(-dot(q,q)/0.0035) + 0.5*exp(-dot(q,q)/0.03);
    float th = atan(q.y,q.x);
    float rays = pow(max(0., noise(vec2(th*7., uT*3.+float(i)))-0.4)/0.6, 2.)*exp(-length(q)/0.22);
    float shade = exp(-dot(vec2(q.x*1.6, q.y+0.25), vec2(q.x*1.6, q.y+0.25))/0.12)*0.55;
    col = over(col4(vec3(.03,.10,.28), shade*O.z), col);
    col = over(col4(vec3(.35,.85,1.), (helix + rings)*O.z*0.95), col);
    col = over(col4(vec3(1.), clamp(core + rays*0.8,0.,1.)*O.z), col);
  }
  // vertical data-stream transition
  if(uStreak>0.){
    float cell = floor(p.x*48.); float rnd = hash(vec2(cell, 2.)), rnd2 = hash(vec2(cell, 5.));
    float ln = 1.-smoothstep(0.12, 0.3, abs(fract(p.x*48.)-0.5));
    float sgm = fract(p.y*0.4 - uT*(2.+3.*rnd) + rnd*7.);
    float s = ln*step(0.3, rnd)*smoothstep(0.,0.1,sgm)*(1.-smoothstep(0.4,0.8,sgm))*(1.-smoothstep(0.8,1.15,abs(p.x)+abs(p.y)*0.4));
    float wash = (1.-smoothstep(0.6, 1.1, abs(p.x)+abs(p.y)*0.5))*0.35;
    col = over(col4(vec3(.03,.12,.30), wash*1.2*uStreak), col);
    col = over(col4(vec3(.75,.95,1.), (s*0.9 + wash*rnd2*0.3)*uStreak), col);
  }
  // electric streams entering the gate from each material's direction
  for(int i=0;i<3;i++){
    vec4 S = uEntry[i]; if(S.w<=0.) continue;
    vec2 d = S.xy; vec2 n = vec2(-d.y, d.x);
    float a = dot(p, d), b = dot(p, n);
    float head = mix(1.32, 0.36, S.z);
    float inSeg = step(head, a)*(1.-smoothstep(1.15, 1.45, a));
    float ph = a*42. - uT*30.;
    float s1 = abs(b - 0.03*sin(ph)), s2 = abs(b - 0.03*sin(ph+3.1416));
    float st = (line(s1, 0.006, uAA*2.) + line(s2, 0.006, uAA*2.)*0.8 + exp(-abs(b)/0.03)*0.35)*inSeg;
    col = over(col4(vec3(.55,.95,1.), st*0.95), col);
  }
  // impact flashes: red-white rays from the gate
  for(int i=0;i<3;i++){
    float im = uImp[i]; if(im<=0.) continue;
    float r = length(p), th = atan(p.y,p.x);
    float rays = pow(max(0., noise(vec2(th*10., float(i)*7.))-0.3)/0.7, 1.5)*exp(-r/0.55)*smoothstep(0.1,0.3,r);
    float disc = exp(-r*r/0.08);
    col = over(col4(mix(vec3(1.,.35,.30), vec3(1.), disc), clamp(rays*1.2 + disc*0.9,0.,1.)*im), col);
  }
  // HUD dashed rings once all arrows are lit
  if(uHud>0.){
    float r = length(p), th = atan(p.y,p.x);
    float r1 = 0.62*uHudR, r2 = 0.76*uHudR;
    float d1 = line(r-r1, 0.016, uAA*2.)*step(0.45, fract(th*28./6.2832 + uT*0.6));
    float d2 = line(r-r2, 0.006, uAA*2.)*step(0.3, fract(th*60./6.2832 - uT*0.4));
    col = over(col4(vec3(.70,.92,1.), (d1*0.85 + d2*0.7)*uHud), col);
  }
  if(uFlashA>0.){
    float r = length(p), th = atan(p.y,p.x);
    float rr = r + (fbm(vec2(th*2.6, 1.)+uT*0.6)-.5)*0.1;
    float disc = 1.-smoothstep(uFlashR-uAA*1.5, uFlashR+uAA*1.5, rr);
    float n = fbm(p*4.5+2.);
    float keep = smoothstep(uDis-0.035, uDis+0.035, r*0.8 + n*0.42);
    float fade = 1.-smoothstep(0.,1.45,uDis);
    float a = disc*keep*(0.45+0.55*fade);
    vec3 c = mix(vec3(1.), vec3(.80,.72,1.), smoothstep(uFlashR-0.12, uFlashR, rr)*0.8);
    float res = fade*0.55*exp(-r*r/0.5)*disc*step(0.001,uDis);
    col = over(col4(vec3(.95,.92,1.), res), over(col4(c, a), col));
  }
  o = col;
}`,
  };
  window.SP_SCENES.link = scene;
})();
