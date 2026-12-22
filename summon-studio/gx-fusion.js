/*
 * SummonPing · GX 融合召唤 质量样片 (real-time)
 * --------------------------------------------------------------
 * 所有画面都是时间 t 的纯函数：renderAt(t) → 可正常播放、慢放、拖动时间轴。
 * 层级（后 → 前）：
 *   back canvas  : 漩涡流场（GLSL）+ 白色彗星 / 青粉月牙流（GLSL 距离场）+ 星点与细尘（GPU points）
 *   DOM icons    : 应用图标（只平移 + 等比缩放 + 提亮淡出，不做形变）
 *   front canvas : 汇聚核心、闪光、爆发白盘、冲击环、光柱竖纹（GLSL）+ 拖尾碎光、爆发火花（points）
 *   DOM card     : 融合卡登场、残影框、交接到目标窗口
 * 原版声音：Duel Links 录音分离素材（KONAMI 版权），按节拍分段调度，不做变速。
 */
(function () {
  'use strict';

  // ---------- easing ----------
  const clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x));
  const lerp = (a, b, x) => a + (b - a) * x;
  const seg = (t, a, b) => clamp((t - a) / (b - a));
  const eOutCubic = x => 1 - Math.pow(1 - x, 3);
  const eInCubic = x => x * x * x;
  const eInOutSine = x => -(Math.cos(Math.PI * x) - 1) / 2;
  const eInOutCubic = x => (x < 0.5 ? 4 * x * x * x : 1 - Math.pow(-2 * x + 2, 3) / 2);
  const eOutExpo = x => (x >= 1 ? 1 : 1 - Math.pow(2, -10 * x));
  const eOutBack = x => { const c1 = 1.4, c3 = c1 + 1; return 1 + c3 * Math.pow(x - 1, 3) + c1 * Math.pow(x - 1, 2); };
  const smooth = x => x * x * (3 - 2 * x);
  const bump = (t, a, peak, b) => (t <= a || t >= b ? 0 : t < peak ? smooth((t - a) / (peak - a)) : 1 - smooth((t - peak) / (b - peak)));

  // ---------- versions (timing in seconds) ----------
  // 每个数字都在设计稿「运动说明」表中列出；改这里即可同步实现。
  const VERSIONS = {
    full: {
      label: '完整版', dur: 3.62,
      spell: [0.00, 0.26],          // 融合魔法卡升起 → 溶入中心
      hand: [0.04, 0.30],           // 手牌栏收起
      open: [0.12, 0.56],           // 漩涡由中心展开
      fly: [[0.20, 0.64], [0.32, 0.64]], // [起飞, 时长]：素材 A / B
      orbitR: [0.68, 0.50],
      orbitEnd: 1.56,
      flash1: [1.48, 1.58, 1.74],   // 两团白光相会的小闪
      color: [1.56, 1.76],          // 白彗星 → 青 / 粉月牙流
      collapse: [1.68, 2.24],       // 向心坍缩
      wash: [1.86, 2.24],
      burst: 2.24,
      whiteHold: 0.20, dissolve: 0.36,
      card: [2.46, 2.84],
      handoff: [3.18, 3.56], windowAt: 3.34,
      spin: [[0, 3.0], [0.55, 1.9], [1.0, 1.7], [1.56, 2.6], [1.9, 4.2], [2.24, 9.5]],
      tailFly: 0.15, tailOrbit: 0.24,
      voice: { at: 0.12, from: 0.0, to: 2.136 },
      sfx: [{ at: 0.0, from: 0.0, to: 2.60, fadeOut: 0.12 }, { at: 2.46, from: 2.95, to: 3.65, fadeIn: 0.12 }],
      refMap: [[0, 0], [0.2, 0.45], [0.85, 1.0], [1.58, 1.6], [1.74, 1.78], [2.24, 2.25], [2.46, 2.6], [2.84, 3.3], [3.62, 3.7]],
    },
    quick: {
      label: '精简版', dur: 1.56,
      spell: [0.00, 0.12],
      hand: [0.00, 0.16],
      open: [0.04, 0.22],
      fly: [[0.02, 0.30], [0.07, 0.30]],
      orbitR: [0.66, 0.52],
      orbitEnd: 0.58,
      flash1: [0.50, 0.56, 0.66],
      color: [0.54, 0.66],
      collapse: [0.62, 0.98],
      wash: [0.72, 0.98],
      burst: 0.98,
      whiteHold: 0.10, dissolve: 0.24,
      card: [1.06, 1.28],
      handoff: [1.26, 1.54], windowAt: 1.40,
      spin: [[0, 3.6], [0.3, 3.0], [0.58, 3.4], [0.8, 6.0], [0.98, 11]],
      tailFly: 0.11, tailOrbit: 0.18,
      voice: { at: 0.0, from: 1.00, to: 2.136 },           // 只用「融合召喚！」，原速
      sfx: [{ at: 0.0, from: 1.20, to: 2.56, fadeOut: 0.10 }, { at: 1.06, from: 3.06, to: 3.65, fadeIn: 0.08 }],
      refMap: [[0, 1.2], [0.58, 1.62], [0.66, 1.76], [0.98, 2.25], [1.08, 2.6], [1.28, 3.3], [1.56, 3.7]],
    },
    reduced: {
      label: '减少动态效果', dur: 0.9, reduced: true,
      hand: [0.0, 0.2], card: [0.12, 0.42], handoff: [0.55, 0.88], windowAt: 0.66,
      voice: { at: 0.0, from: 1.00, to: 2.136 }, sfx: [],
      refMap: [[0, 3.3], [0.9, 3.7]],
    },
  };

  // ---------- geometry (CSS px inside the overlay) ----------
  const GEO = { W: 600, H: 620, cx: 300, cy: 250, R: 170 };
  const toPx = (x, y) => [GEO.cx + x * GEO.R, GEO.cy + y * GEO.R];
  const SLOTS = { a: [-0.95, 1.62], b: [-0.55, 1.62], spell: [0.0, 1.62], ai: [0.70, 1.62] };

  // ---------- precomputed tables ----------
  function build(V) {
    const H = 240, N = Math.ceil((V.dur + 0.5) * H) + 1;
    const T = { H, N };
    if (V.reduced) return T;
    // spin integral
    const sp = V.spin;
    const spinAt = t => {
      if (t <= sp[0][0]) return sp[0][1];
      for (let i = 1; i < sp.length; i++) if (t <= sp[i][0]) return lerp(sp[i - 1][1], sp[i][1], smooth((t - sp[i - 1][0]) / (sp[i][0] - sp[i - 1][0])));
      return sp[sp.length - 1][1];
    };
    T.rot = new Float32Array(N);
    for (let i = 1; i < N; i++) T.rot[i] = T.rot[i - 1] + spinAt((i - 0.5) / H) / H;

    // collapse radius
    const [c0, c1] = V.collapse;
    T.Rv = t => 1 - eInOutSine(seg(t, c0, c1));

    // stream paths: 0,1 = material comets; 2,3 = thin secondary crescents
    T.path = [0, 1, 2, 3].map(() => new Float32Array(N * 2));
    T.omega = [0, 1, 2, 3].map(() => new Float32Array(N));
    const entry = [Math.PI, Math.PI * 0.5];
    for (let k = 0; k < 2; k++) {
      const [ts, dur] = V.fly[k];
      const S = SLOTS[k ? 'b' : 'a'];
      const r0 = V.orbitR[0];
      const E = [Math.cos(entry[k]) * r0, Math.sin(entry[k]) * r0];
      const tan = [-Math.sin(entry[k]), Math.cos(entry[k])];
      const C1 = k ? [S[0] + 0.75, S[1] - 0.05] : [S[0] - 0.22, S[1] - 0.55];
      const C2 = [E[0] - tan[0] * 0.58, E[1] - tan[1] * 0.58];
      let th = entry[k], r = r0, last = null;
      for (let i = 0; i < N; i++) {
        const t = i / H;
        let x, y, w = 0;
        if (t < ts) { x = S[0]; y = S[1]; }
        else if (t < ts + dur) {
          const u = eInOutCubic((t - ts) / dur), m = 1 - u;
          x = m * m * m * S[0] + 3 * m * m * u * C1[0] + 3 * m * u * u * C2[0] + u * u * u * E[0];
          y = m * m * m * S[1] + 3 * m * m * u * C1[1] + 3 * m * u * u * C2[1] + u * u * u * E[1];
        } else {
          // orbit → collapse: angular velocity rises as radius falls (≈ angular momentum)
          const tc = t;
          const rOrbit = lerp(V.orbitR[0], V.orbitR[1], smooth(seg(tc, ts + dur, V.orbitEnd)));
          r = tc < V.collapse[0] ? rOrbit : V.orbitR[1] * Math.pow(Math.max(T.Rv(tc), 0.0001), 0.85) + 0.02 * T.Rv(tc);
          w = Math.min(4.0 * Math.pow(V.orbitR[0] / Math.max(r, 0.05), 1.1), 26);
          if (k === 1 && last) { // drift B so the pair settles opposite each other
            const thA = Math.atan2(T.path[0][i * 2 - 1], T.path[0][i * 2 - 2]);
            let d = (thA + Math.PI) - th; d = Math.atan2(Math.sin(d), Math.cos(d));
            w += clamp(d * 1.6, -1.2, 1.2);
          }
          th += w / H;
          x = Math.cos(th) * r; y = Math.sin(th) * r;
        }
        T.path[k][i * 2] = x; T.path[k][i * 2 + 1] = y; T.omega[k][i] = w; last = [x, y];
      }
    }
    for (let k = 2; k < 4; k++) {
      let th = (k === 2 ? 0.25 : 1.25) * Math.PI;
      for (let i = 0; i < N; i++) {
        const t = i / H;
        const r = 0.92 * T.Rv(t) + 0.03;
        const w = Math.min(4.2 * Math.pow(0.95 / Math.max(r, 0.05), 1.1), 28);
        if (t > V.collapse[0] - 0.4) th += w / H;
        T.path[k][i * 2] = Math.cos(th) * r; T.path[k][i * 2 + 1] = Math.sin(th) * r; T.omega[k][i] = w;
      }
    }
    T.at = (arr, t, stride = 2) => {
      const f = clamp(t, 0, (N - 1) / H) * H, i = Math.floor(f), j = Math.min(i + 1, N - 1), u = f - i;
      if (stride === 1) return lerp(arr[i], arr[j], u);
      return [lerp(arr[i * 2], arr[j * 2], u), lerp(arr[i * 2 + 1], arr[j * 2 + 1], u)];
    };
    return T;
  }

  // ---------- GLSL ----------
  const VS_QUAD = `#version 300 es
in vec2 aP; void main(){ gl_Position = vec4(aP,0.,1.); }`;

  const NOISE = `
float hash(vec2 p){p=fract(p*vec2(123.34,456.21));p+=dot(p,p+45.32);return fract(p.x*p.y);}
float noise(vec2 p){vec2 i=floor(p),f=fract(p);vec2 u=f*f*(3.-2.*f);
 return mix(mix(hash(i),hash(i+vec2(1,0)),u.x),mix(hash(i+vec2(0,1)),hash(i+vec2(1,1)),u.x),u.y);}
float fbm(vec2 p){float a=.5,s=0.;for(int i=0;i<4;i++){s+=a*noise(p);p=p*2.03+vec2(1.7,9.2);a*=.5;}return s;}
`;

  const FS_BACK = `#version 300 es
precision highp float;
uniform vec2 uRes; uniform vec2 uC; uniform float uR, uAA;
uniform float uT, uRot, uQi, uQc, uOpen, uWash, uAlpha;
uniform vec2 uPts[80];
uniform vec4 uS[4];   // x: width, y: colour mix, z: alpha, w: kind (0 cyan,1 pink,2 white)
out vec4 o;
${NOISE}
vec4 over(vec4 top, vec4 under){ return top + under*(1.-top.a); }
float band(float v,float a,float b,float fw){ return smoothstep(a-fw,a+fw,v)*(1.-smoothstep(b-fw,b+fw,v)); }
void main(){
  vec2 px = vec2(gl_FragCoord.x, uRes.y-gl_FragCoord.y);
  vec2 p = (px-uC)/uR;
  float r = max(length(p),1e-3), th = atan(p.y,p.x);
  vec4 col = vec4(0.);
  // ---------------- vortex flow field ----------------
  if(uOpen>0.001){
    float rc = sqrt(r*r+uQc);              // collapse-mapped radius (edge follows this)
    float rs = sqrt(r*r+uQc+uQi);          // full source radius (continuous inflow)
    float A  = uRot/(0.30+r);              // differential rotation: inner faster
    float wind = 0.95*log(rs/max(r,0.012));// sink + vortex: material wound tighter as it falls in
    float ts = th - A - wind;
    vec2 P = rs*vec2(cos(ts),sin(ts));     // advected source position → texture moves with the flow
    float warp = fbm(P*2.3+3.1)*0.9 + fbm(P*6.5+1.3)*0.28;
    float v = fract(ts/3.14159265 + 0.62*log(max(rs,0.02)) + warp*0.55);
    float fw = clamp(fwidth(v),0.0015,0.03);
    float ero = (fbm(P*13.)-.5)*0.05;
    float teal = band(v,0.03+ero,0.31-ero,fw);
    float orng = band(v,0.50+ero,0.74-ero,fw);
    float tealL = band(v,0.08,0.19+ero*2.,fw)*step(0.47,fbm(P*4.2+5.));
    float orngL = band(v,0.55,0.64+ero*2.,fw)*step(0.5,fbm(P*4.6+2.));
    float tealD = band(v,0.25-ero,0.31-ero,fw);
    float orngD = band(v,0.69-ero,0.74-ero,fw);
    // painted, ragged rim (bands reach further than the dark gaps)
    float edge = uOpen;
    float rn = (fbm(P*3.1+7.)-.5)*0.26;
    float fwr = fwidth(rc)*1.3+0.002;
    float gapM  = 1.-smoothstep(0.80*edge-fwr,0.80*edge+fwr, rc+rn*0.7);
    float bandM = 1.-smoothstep(1.00*edge-fwr,1.00*edge+fwr, rc+rn);
    vec3 navy = vec3(.030,.055,.140);
    vec3 tB=vec3(.10,.48,.65), tL=vec3(.30,.73,.86), tD=vec3(.06,.29,.46);
    vec3 oB=vec3(.64,.34,.22), oL=vec3(.80,.51,.35), oD=vec3(.40,.19,.13);
    vec3 c = navy; float a = gapM*0.80;
    vec3 tc = mix(mix(tB,tL,tealL),tD,tealD);
    vec3 oc = mix(mix(oB,oL,orngL),oD,orngD);
    float tm = teal*bandM, om = orng*bandM;
    c = mix(c, tc, tm); a = max(a, tm*0.94);
    c = mix(c, oc, om); a = max(a, om*0.94);
    // soft centre glow (galaxy core)
    float g = exp(-r*r/0.018)*0.85 + exp(-r*r/0.16)*0.22;
    g *= smoothstep(0.,0.25,edge);
    c = mix(c, vec3(.86,.92,1.), clamp(g,0.,1.)); a = max(a, g*0.9*gapM);
    // whitening wash during collapse
    c = mix(c, vec3(.93,.97,1.), uWash*smoothstep(1.2,0.,r));
    col = vec4(c*a, a);
  }
  // ---------------- material streams (comets → crescents) ----------------
  for(int k=0;k<4;k++){
    vec4 S = uS[k];
    if(S.z<=0.001) continue;
    float best=1e9, bs=0., outer=0.;
    for(int i=0;i<19;i++){
      vec2 a = uPts[k*20+i], b = uPts[k*20+i+1];
      vec2 ab = b-a; float L2 = max(dot(ab,ab),1e-8);
      float h = clamp(dot(p-a,ab)/L2,0.,1.);
      float d = length(p-a-ab*h);
      if(d<best){
        best=d; bs=(float(i)+h)/19.;
        float sd = ab.x*(p-a).y-ab.y*(p-a).x;
        float sc = ab.x*(-a).y-ab.y*(-a).x;
        outer = (sd*sc<0.)?1.:0.;
      }
    }
    float W = S.x;
    float w = W*pow(max(1.-bs,0.),0.72)*(0.78+0.22*smoothstep(0.,0.05,bs));
    // fin-like notches on the outer edge (the GX "fluid" silhouette)
    float fin = smoothstep(0.52,0.93,fract(bs*3.3+0.18))*step(0.10,bs)*outer;
    w *= 1.-0.5*fin*(1.-S.y*0.6);
    float aa = uAA*1.2;
    float fill = 1.-smoothstep(w-aa,w+aa,best);
    float halo = exp(-max(best-w,0.)/(0.045+0.03*S.y))*(1.-fill);
    vec3 white = mix(vec3(1.,.995,.95), vec3(.98,.92,.72), smoothstep(0.78*w,w,best)*0.8);
    vec3 cO = S.w<0.5? vec3(.52,.87,1.) : S.w<1.5? vec3(.99,.72,.82) : vec3(.94,.98,1.);
    vec3 cR = S.w<0.5? vec3(.13,.47,.76) : S.w<1.5? vec3(.70,.30,.50) : vec3(.45,.78,.95);
    vec3 cc = mix(cO, cR, smoothstep(0.84*w,w,best));
    cc = mix(cc, vec3(1.), (1.-smoothstep(0.18*w,0.42*w,best))*(1.-bs)*0.95);
    vec3 sc = mix(white, cc, S.y);
    vec3 hc = mix(vec3(1.,.9,.55), cO, S.y);
    vec4 s = vec4(sc,1.)*fill*S.z;
    vec4 hl = vec4(hc*0.85,0.55)*halo*S.z*0.75;
    col = over(s, over(hl, col));
  }
  o = col*uAlpha;
}`;

  const FS_FRONT = `#version 300 es
precision highp float;
uniform vec2 uRes; uniform vec2 uC; uniform float uR, uAA, uT;
uniform float uCore, uF1, uFR, uFA, uDis, uRingR, uRingA, uStreak, uAlpha;
out vec4 o;
${NOISE}
vec4 over(vec4 top, vec4 under){ return top + under*(1.-top.a); }
void main(){
  vec2 px = vec2(gl_FragCoord.x, uRes.y-gl_FragCoord.y);
  vec2 p = (px-uC)/uR;
  float r = length(p), th = atan(p.y,p.x);
  vec4 col = vec4(0.);
  // gathering core (mass pulled into a point before the burst)
  if(uCore>0.){
    float c = uCore*(exp(-r*r/0.0016)+0.45*exp(-r*r/0.02)+0.12*exp(-r*r/0.12));
    col = over(vec4(vec3(.92,.98,1.)*clamp(c,0.,1.),clamp(c,0.,1.)), col);
  }
  // small meeting flash of the two white comets
  if(uF1>0.){
    float f = uF1*(1.-smoothstep(0.20,0.62,r+ (noise(vec2(th*3.,uT*5.))-.5)*0.08));
    f += uF1*0.35*exp(-r*r/0.5);
    col = over(vec4(vec3(1.,.99,.94)*f,f), col);
  }
  // burst disc → cel dissolve from the centre outward, revealing the card
  if(uFA>0.){
    float rr = r + (fbm(vec2(th*2.6, 3.0)+uT*0.6)-.5)*0.10;
    float aa = uAA*1.5;
    float disc = 1.-smoothstep(uFR-aa,uFR+aa,rr);
    float n = fbm(p*4.6+2.);
    float keep = smoothstep(uDis-0.035,uDis+0.035, r*0.78+n*0.42);
    float rimT = smoothstep(uFR-0.10,uFR-0.01,rr);
    vec3 wc = mix(vec3(1.), vec3(.84,.80,1.), rimT*0.7);
    wc = mix(wc, vec3(.80,.95,1.), (1.-keep)*0.0);
    float fadeAll = 1.-smoothstep(0.,1.45,uDis);
    float a = disc*uFA*(keep*(0.45+0.55*fadeAll));
    // thin coloured rim on the dissolving edge so it reads on light wallpaper
    float edgeD = keep*(1.-smoothstep(uDis+0.035,uDis+0.06, r*0.78+n*0.42))*step(0.02,uDis);
    vec3 ec = vec3(.55,.80,1.);
    vec4 W = vec4(mix(wc,ec,edgeD*0.45)*a, a);
    // residual glow inside the opened hole so the reveal never shows a hard dark cut-out
    float res = uFA*fadeAll*0.42*exp(-r*r/0.55)*disc*step(0.001,uDis);
    W = over(W, vec4(vec3(.93,.90,1.)*res, res));
    float halo = exp(-max(rr-uFR,0.)/0.10)*(1.-disc)*uFA*0.55*(1.-smoothstep(0.,0.8,uDis));
    vec4 Hh = vec4(vec3(.62,.84,1.)*halo*0.8, halo*0.6);
    col = over(W, over(Hh, col));
  }
  // light pillar: vertical cyan streaks
  if(uStreak>0.){
    float colw = 1.-smoothstep(0.55,0.95,abs(p.x));
    float cell = floor(p.x*46.);
    float rnd = hash(vec2(cell,7.)), rnd2 = hash(vec2(cell,3.1));
    float lx = fract(p.x*46.);
    float lw = 0.10+0.18*rnd2;
    float line = smoothstep(0.5-lw,0.5-lw*0.4,lx)*(1.-smoothstep(0.5+lw*0.4,0.5+lw,lx));
    float y = fract(p.y*0.32 + uT*(1.3+2.2*rnd) + rnd*7.);
    float segm = smoothstep(0.,0.08,y)*(1.-smoothstep(0.35+0.4*rnd2,0.55+0.4*rnd2,y));
    float vy = 1.-smoothstep(0.9,1.45,abs(p.y));
    float s = line*segm*colw*vy*uStreak*step(0.35,rnd);
    col = over(vec4(vec3(.50,.88,1.)*s, s*0.9), col);
  }
  // expanding shock ring
  if(uRingA>0.){
    float d = abs(r-uRingR);
    float ring = (1.-smoothstep(0.006,0.022+0.02*uRingR,d))*uRingA;
    col = over(vec4(vec3(.85,.96,1.)*ring, ring), col);
  }
  o = col*uAlpha;
}`;

  const VS_PTS = `#version 300 es
in vec4 aP; in vec4 aC; uniform vec2 uRes; uniform float uDpr;
out vec4 vC; out float vSpike;
void main(){
  vec2 c = aP.xy*uDpr/uRes*2.-1.; c.y=-c.y;
  gl_Position = vec4(c,0.,1.);
  gl_PointSize = max(aP.z*uDpr*(1.+aP.w*2.2),0.);
  vC = aC; vSpike = aP.w;
}`;
  const FS_PTS = `#version 300 es
precision highp float;
in vec4 vC; in float vSpike; out vec4 o;
void main(){
  vec2 q = gl_PointCoord*2.-1.;
  float sc = 1.+vSpike*2.2;
  vec2 qs = q*sc;
  float d = length(qs);
  float core = exp(-d*d*3.2);
  float spike = vSpike>0.? (exp(-abs(q.x)*22.)*exp(-abs(q.y)*2.6)+exp(-abs(q.y)*22.)*exp(-abs(q.x)*2.6))*0.9 : 0.;
  float a = clamp(core+spike,0.,1.);
  o = vC*a;
}`;

  function makeGL(canvas) {
    const gl = canvas.getContext('webgl2', { premultipliedAlpha: true, alpha: true, antialias: false, preserveDrawingBuffer: true });
    if (!gl) throw new Error('需要 WebGL2');
    gl.getExtension('OES_standard_derivatives');
    const prog = (vs, fs) => {
      const p = gl.createProgram();
      for (const [type, src] of [[gl.VERTEX_SHADER, vs], [gl.FRAGMENT_SHADER, fs]]) {
        const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s);
        if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));
        gl.attachShader(p, s);
      }
      gl.linkProgram(p);
      if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(p));
      const u = {}; const n = gl.getProgramParameter(p, gl.ACTIVE_UNIFORMS);
      for (let i = 0; i < n; i++) { const info = gl.getActiveUniform(p, i); const nm = info.name.replace('[0]', ''); u[nm] = gl.getUniformLocation(p, info.name); }
      return { p, u };
    };
    const quad = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, quad);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    const ptsBuf = gl.createBuffer();
    return { gl, prog, quad, ptsBuf };
  }

  // ---------- particles (deterministic, pure functions of t) ----------
  function rng(seed) { let s = seed >>> 0; return () => { s = (s * 1664525 + 1013904223) >>> 0; return s / 4294967296; }; }
  function makeParticles() {
    const R = rng(7);
    const dust = Array.from({ length: 1700 }, () => ({ s1: R(), s2: R(), s3: R(), s4: R(), s5: R() }));
    const stars = Array.from({ length: 210 }, () => ({ s1: R(), s2: R(), s3: R(), s4: R(), s5: R() }));
    const shed = Array.from({ length: 180 }, (_, i) => ({ k: i % 2, i: Math.floor(i / 2), s1: R(), s2: R(), s3: R() }));
    const burst = Array.from({ length: 170 }, () => ({ a: R() * Math.PI * 2, v: 1.1 + R() * 2.4, life: 0.45 + R() * 0.5, c: R(), s: R(), sp: R() }));
    const motes = Array.from({ length: 46 }, () => ({ x: R() * 2 - 1, y: R(), v: 0.15 + R() * 0.3, d: R(), s: R() }));
    return { dust, stars, shed, burst, motes };
  }

  // ---------- main factory ----------
  function createFusion(root, opts = {}) {
    const icons = opts.icons || { a: 'assets/safari.png', b: 'assets/notes.png', ai: 'assets/claude.png' };
    root.classList.add('gxo');
    root.style.width = GEO.W + 'px'; root.style.height = GEO.H + 'px';
    root.innerHTML = `
      <canvas class="gx-back"></canvas>
      <div class="gx-hand" aria-hidden="true">
        <div class="gx-hand-groups">
          <div class="gx-g"><span class="gx-gl">素材</span><div class="gx-row"><div class="gx-mc gx-mc-a"><b>Safari</b><small>网址</small></div><div class="gx-mc gx-mc-b"><b>备忘录</b><small>文本</small></div></div></div>
          <div class="gx-g"><span class="gx-gl">融合魔法</span><div class="gx-row"><div class="gx-mc gx-mc-spell"><i></i><b>总结</b><small>指令</small></div></div></div>
          <div class="gx-g"><span class="gx-gl">AI</span><div class="gx-row"><div class="gx-mc gx-mc-ai"><img alt="" src="${icons.ai}"><b>Claude</b><small>★6</small></div></div></div>
        </div>
        <div class="gx-go">召唤</div>
      </div>
      <div class="gx-spell"><i></i><b>总结</b></div>
      <img class="gx-ic gx-ic-a" alt="" src="${icons.a}">
      <img class="gx-ic gx-ic-b" alt="" src="${icons.b}">
      <canvas class="gx-front"></canvas>
      <div class="gx-after"></div>
      <div class="gx-card">
        <div class="gx-card-in">
          <div class="gx-card-name"><span>CLAUDE</span><em>融合</em></div>
          <div class="gx-card-stars">★★★★★★</div>
          <div class="gx-card-art"><img alt="" src="${icons.ai}"></div>
          <div class="gx-card-text"><b>【AI族／融合】</b><span>Safari「网址」＋ 备忘录「文本」</span><span>指令：总结</span></div>
        </div>
        <div class="gx-card-light"></div>
      </div>`;
    const $ = s => root.querySelector(s);
    const el = {
      back: $('.gx-back'), front: $('.gx-front'), hand: $('.gx-hand'), spell: $('.gx-spell'),
      icA: $('.gx-ic-a'), icB: $('.gx-ic-b'), card: $('.gx-card'), cardLight: $('.gx-card-light'), after: $('.gx-after'),
      mcA: $('.gx-mc-a'), mcB: $('.gx-mc-b'), mcS: $('.gx-mc-spell'), go: $('.gx-go'),
    };
    const B = makeGL(el.back), F = makeGL(el.front);
    const pb = B.prog(VS_QUAD, FS_BACK), pbp = B.prog(VS_PTS, FS_PTS);
    const pf = F.prog(VS_QUAD, FS_FRONT), pfp = F.prog(VS_PTS, FS_PTS);
    const P = makeParticles();
    const tables = {};
    const state = { version: 'full', t: 0, zoom: 1, target: opts.target || [GEO.W + 260, -140], onEvent: opts.onEvent || (() => {}), fired: {} };
    let dpr = 1;

    function resize() {
      dpr = Math.min(3, (window.devicePixelRatio || 1) * state.zoom);
      for (const c of [el.back, el.front]) { c.width = Math.round(GEO.W * dpr); c.height = Math.round(GEO.H * dpr); }
    }
    resize();

    const ptsArr = new Float32Array(4000 * 8);
    function drawQuad(G, pr) {
      const gl = G.gl;
      gl.useProgram(pr.p);
      gl.bindBuffer(gl.ARRAY_BUFFER, G.quad);
      const loc = gl.getAttribLocation(pr.p, 'aP');
      gl.enableVertexAttribArray(loc); gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
      gl.disableVertexAttribArray(loc);
    }
    function drawPoints(G, pr, n) {
      if (!n) return;
      const gl = G.gl;
      gl.useProgram(pr.p);
      gl.uniform2f(pr.u.uRes, el.back.width, el.back.height); gl.uniform1f(pr.u.uDpr, dpr);
      gl.bindBuffer(gl.ARRAY_BUFFER, G.ptsBuf);
      gl.bufferData(gl.ARRAY_BUFFER, ptsArr.subarray(0, n * 8), gl.DYNAMIC_DRAW);
      const a0 = gl.getAttribLocation(pr.p, 'aP'), a1 = gl.getAttribLocation(pr.p, 'aC');
      gl.enableVertexAttribArray(a0); gl.vertexAttribPointer(a0, 4, gl.FLOAT, false, 32, 0);
      gl.enableVertexAttribArray(a1); gl.vertexAttribPointer(a1, 4, gl.FLOAT, false, 32, 16);
      gl.drawArrays(gl.POINTS, 0, n);
      gl.disableVertexAttribArray(a0); gl.disableVertexAttribArray(a1);
    }
    function pushPt(n, x, y, size, spike, r, g, b, a) {
      const o = n * 8; ptsArr[o] = x; ptsArr[o + 1] = y; ptsArr[o + 2] = size; ptsArr[o + 3] = spike;
      ptsArr[o + 4] = r * a; ptsArr[o + 5] = g * a; ptsArr[o + 6] = b * a; ptsArr[o + 7] = a; return n + 1;
    }

    function streamState(V, T, k, t) {
      // returns {W, mix, alpha, kind, tail}
      if (k < 2) {
        const [ts, dur] = V.fly[k];
        if (t < ts) return null;
        const flyU = seg(t, ts, ts + dur);
        let W = lerp(0.05, 0.13, smooth(flyU));
        W = lerp(W, 0.27, smooth(seg(t, ts + dur, V.orbitEnd - 0.1)));
        W += 0.12 * bump(t, V.flash1[0], V.flash1[1], V.flash1[2]);
        const mix = smooth(seg(t, V.color[0], V.color[1]));
        const r = Math.hypot(...T.at(T.path[k], t));
        const crescW = 0.17 * Math.pow(clamp(r / V.orbitR[1], 0.05, 1.3), 0.75);
        W = lerp(W, crescW, mix);
        const fade = 1 - smooth(seg(t, V.collapse[1] - (V.collapse[1] - V.collapse[0]) * 0.16, V.collapse[1]));
        const om = T.at(T.omega[k], t, 1);
        const tailBase = flyU < 1 ? V.tailFly : V.tailOrbit;
        const tail = om > 0 ? Math.min(tailBase, 2.1 / om) : tailBase;
        return { W, mix, alpha: fade * smooth(seg(t, ts, ts + 0.06)), kind: k, tail };
      }
      const a = smooth(seg(t, V.collapse[0] + 0.02, V.collapse[0] + 0.14)) * (1 - smooth(seg(t, V.collapse[1] - 0.1, V.collapse[1])));
      if (a <= 0) return null;
      const r = Math.hypot(...T.at(T.path[k], t));
      const om = T.at(T.omega[k], t, 1);
      return { W: 0.05 * Math.pow(clamp(r, 0.05, 1), 0.6), mix: 1, alpha: a * 0.95, kind: 2, tail: Math.min(0.2, 1.7 / om) };
    }

    function renderAt(t) {
      const V = VERSIONS[state.version];
      const T = tables[state.version] || (tables[state.version] = build(V));
      state.t = t;
      const W = el.back.width, H = el.back.height;
      const C = [GEO.cx * dpr, GEO.cy * dpr], Rp = GEO.R * dpr, aa = 1 / (GEO.R * dpr);

      // ---- events (for stage / desktop hooks) ----
      const ev = (name, at) => { if (t >= at && !state.fired[name]) { state.fired[name] = 1; state.onEvent(name, t); } };
      ev('window', V.windowAt); ev('end', V.dur);

      // ---- DOM: hand bar ----
      const hu = seg(t, V.hand[0], V.hand[1]);
      el.hand.style.opacity = String(1 - eInCubic(hu));
      el.hand.style.transform = `translate(-50%, ${eInCubic(hu) * 18}px) scale(${1 - 0.06 * hu})`;
      el.go.classList.toggle('on', t < 0.2 && t >= 0);

      if (V.reduced) {
        el.back.style.opacity = el.front.style.opacity = '0';
        el.icA.style.opacity = el.icB.style.opacity = el.spell.style.opacity = '0';
        el.after.style.opacity = '0';
        cardDom(t, V);
        return;
      }
      el.back.style.opacity = el.front.style.opacity = '1';

      // ---- spell card rises into the centre and opens the vortex ----
      {
        const u = seg(t, V.spell[0], V.spell[1]);
        const S = toPx(...SLOTS.spell);
        const x = lerp(S[0], GEO.cx, eInOutCubic(u)), y = lerp(S[1], GEO.cy, eInOutCubic(u));
        el.spell.style.transform = `translate(${x}px, ${y}px) translate(-50%,-50%) scale(${lerp(1, 0.55, eInCubic(u))})`;
        el.spell.style.opacity = String(u <= 0 ? 0 : 1 - smooth(seg(u, 0.72, 1)));
        el.spell.style.filter = `brightness(${1 + 2 * smooth(seg(u, 0.5, 1))})`;
        el.mcS.style.visibility = u > 0 ? 'hidden' : 'visible';
      }

      // ---- icons: translate + uniform scale only ----
      for (let k = 0; k < 2; k++) {
        const ic = k ? el.icB : el.icA, mc = k ? el.mcB : el.mcA;
        const [ts, dur] = V.fly[k];
        const pos = T.at(T.path[k], t);
        const r = Math.hypot(pos[0], pos[1]);
        let size = 34;
        size = lerp(size, 44, smooth(seg(t, ts, ts + dur * 0.5)));
        size = lerp(size, 40, smooth(seg(t, ts + dur, V.orbitEnd)));
        if (t > V.collapse[0]) size = Math.max(7, 40 * Math.pow(clamp(r / V.orbitR[1], 0, 1.2), 0.9));
        const fadeU = seg(t, lerp(V.collapse[0], V.collapse[1], 0.62), lerp(V.collapse[0], V.collapse[1], 0.9));
        const bright = 1 + 1.8 * smooth(seg(t, lerp(V.collapse[0], V.collapse[1], 0.35), lerp(V.collapse[0], V.collapse[1], 0.85)));
        const [x, y] = toPx(pos[0], pos[1]);
        ic.style.transform = `translate(${x}px, ${y}px) translate(-50%,-50%) scale(${size / 44})`;
        ic.style.opacity = String((1 - smooth(fadeU)) * (t < V.hand[0] - 0.001 && t < 0 ? 0 : 1));
        ic.style.filter = `brightness(${bright}) saturate(${2 - bright * 0.5}) drop-shadow(0 0 ${2 + 3 * smooth(seg(t, ts + dur, V.orbitEnd))}px rgba(255,250,225,.95))`;
        mc.classList.toggle('empty', t >= ts);
      }

      // ---- back canvas: vortex + streams ----
      const gl = B.gl;
      gl.viewport(0, 0, W, H); gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT);
      gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      const openU = eOutCubic(seg(t, V.open[0], V.open[1]));
      const Rv = T.Rv(t);
      const qc = 1 - Rv * Rv;
      const rot = T.at(T.rot, t, 1);
      const qi = 0.035 * t;
      const vortexAlive = openU > 0 && t < V.burst + 0.02;
      gl.useProgram(pb.p);
      gl.uniform2f(pb.u.uRes, W, H); gl.uniform2f(pb.u.uC, C[0], C[1]); gl.uniform1f(pb.u.uR, Rp); gl.uniform1f(pb.u.uAA, aa);
      gl.uniform1f(pb.u.uT, t); gl.uniform1f(pb.u.uRot, rot); gl.uniform1f(pb.u.uQi, qi); gl.uniform1f(pb.u.uQc, qc);
      gl.uniform1f(pb.u.uOpen, vortexAlive ? openU * Math.max(Rv > 0.004 ? 1 : 0, 0) : 0);
      gl.uniform1f(pb.u.uWash, 0.55 * smooth(seg(t, V.wash[0], V.wash[1])));
      gl.uniform1f(pb.u.uAlpha, 1);
      const pts = new Float32Array(160), sv = new Float32Array(16);
      for (let k = 0; k < 4; k++) {
        const s = vortexAlive ? streamState(V, T, k, t) : null;
        for (let i = 0; i < 20; i++) {
          const q = T.at(T.path[k], t - (s ? s.tail : 0.2) * i / 19);
          pts[(k * 20 + i) * 2] = q[0]; pts[(k * 20 + i) * 2 + 1] = q[1];
        }
        if (s) { sv[k * 4] = s.W; sv[k * 4 + 1] = s.mix; sv[k * 4 + 2] = s.alpha; sv[k * 4 + 3] = s.kind; }
      }
      gl.uniform2fv(pb.u.uPts, pts); gl.uniform4fv(pb.u.uS, sv);
      drawQuad(B, pb);

      // back particles: fine dust + stars riding the same flow field
      let n = 0;
      if (vortexAlive) {
        const edge = openU;
        const flowPos = (s1, s3, cycle) => {
          let r2 = 1.15 * ((s1 - t * cycle) % 1 + 1) % 1 - qc;
          if (r2 <= 0.0004) return null;
          const r = Math.sqrt(r2), rs = Math.sqrt(r2 + qc + qi), rc = Math.sqrt(r2 + qc);
          if (rc > edge * 0.97) return null;
          const th = s3 * Math.PI * 2 + rot / (0.30 + r) + 0.95 * Math.log(rs / Math.max(r, 0.012));
          return [r, th, rc];
        };
        for (const d of P.dust) {
          const f = flowPos(d.s1, d.s3, 0.04 + 0.07 * d.s2); if (!f) continue;
          const [r, th, rc] = f;
          const [x, y] = toPx(Math.cos(th) * r, Math.sin(th) * r);
          const a = (0.22 + 0.4 * d.s4) * smooth(clamp(r / 0.08)) * (1 - smooth(seg(rc, edge * 0.8, edge * 0.97)));
          const warm = d.s5 > 0.72;
          n = pushPt(n, x, y, 0.9 + 1.1 * d.s4, 0, warm ? 1 : 0.78, warm ? 0.8 : 0.92, warm ? 0.62 : 1, a);
        }
        for (const d of P.stars) {
          const f = flowPos(d.s1, d.s3, 0.02 + 0.03 * d.s2); if (!f) continue;
          const [r, th, rc] = f;
          const [x, y] = toPx(Math.cos(th) * r, Math.sin(th) * r);
          const tw = 0.55 + 0.45 * Math.sin(t * (6 + 9 * d.s4) + d.s5 * 40);
          const a = tw * smooth(clamp(r / 0.1)) * (1 - smooth(seg(rc, edge * 0.85, edge)));
          n = pushPt(n, x, y, 1.6 + 1.8 * d.s4, d.s5 > 0.82 ? 1 : 0, 1, 1, 1, a);
        }
      }
      drawPoints(B, pbp, n);

      // ---- front canvas ----
      const g2 = F.gl;
      g2.viewport(0, 0, W, H); g2.clearColor(0, 0, 0, 0); g2.clear(g2.COLOR_BUFFER_BIT);
      g2.enable(g2.BLEND); g2.blendFunc(g2.ONE, g2.ONE_MINUS_SRC_ALPHA);
      g2.useProgram(pf.p);
      g2.uniform2f(pf.u.uRes, W, H); g2.uniform2f(pf.u.uC, C[0], C[1]); g2.uniform1f(pf.u.uR, Rp); g2.uniform1f(pf.u.uAA, aa); g2.uniform1f(pf.u.uT, t);
      const tb = V.burst;
      const core = t < tb ? smooth(seg(t, lerp(V.collapse[0], V.collapse[1], 0.45), tb)) * 1.15 : 0;
      g2.uniform1f(pf.u.uCore, core);
      g2.uniform1f(pf.u.uF1, 0.6 * bump(t, V.flash1[0], V.flash1[1], V.flash1[2]));
      const fu = seg(t, tb, tb + 0.17);
      const disU = seg(t, tb + V.whiteHold, tb + V.whiteHold + V.dissolve);
      g2.uniform1f(pf.u.uFR, 0.05 + 1.22 * eOutExpo(fu));
      g2.uniform1f(pf.u.uFA, t >= tb && disU < 1 ? 1 : 0);
      g2.uniform1f(pf.u.uDis, disU <= 0 ? -0.2 : lerp(0.0, 1.45, eInOutSine(disU)));
      const ru = seg(t, tb, tb + 0.42);
      g2.uniform1f(pf.u.uRingR, 0.15 + 1.55 * eOutCubic(ru));
      g2.uniform1f(pf.u.uRingA, t >= tb ? 0.9 * (1 - ru) : 0);
      g2.uniform1f(pf.u.uStreak, bump(t, tb + 0.02, tb + 0.12, tb + V.whiteHold + V.dissolve * 0.85));
      g2.uniform1f(pf.u.uAlpha, 1);
      drawQuad(F, pf);

      // front particles
      n = 0;
      // sparks shed from the comets/crescents
      for (const d of P.shed) {
        const [ts, dur] = V.fly[d.k];
        const t0 = ts + 0.05, t1 = V.collapse[1] - 0.05;
        const te = t0 + (d.i / 90 + d.s1 * 0.011) * (t1 - t0);
        const age = t - te, life = 0.32 + 0.3 * d.s2;
        if (age < 0 || age > life) continue;
        const p0 = T.at(T.path[d.k], te), p1 = T.at(T.path[d.k], te - 0.01);
        let nx = p0[0] - p1[0], ny = p0[1] - p1[1]; const L = Math.hypot(nx, ny) || 1; nx /= L; ny /= L;
        const side = d.s3 > 0.5 ? 1 : -1;
        const dx = (-ny * side * 0.22 - nx * 0.05) * age * (0.6 + d.s2), dy = (nx * side * 0.22 - ny * 0.05) * age * (0.6 + d.s2);
        const [x, y] = toPx(p0[0] + dx, p0[1] + dy);
        const u = age / life;
        const mix = smooth(seg(te, V.color[0], V.color[1]));
        const cc = d.k ? [1, 0.82, 0.9] : [0.75, 0.94, 1];
        n = pushPt(n, x, y, (2.4 - 1.8 * u) * (0.6 + d.s2 * 0.6), d.s3 > 0.86 ? 0.7 : 0,
          lerp(1, cc[0], mix), lerp(0.97, cc[1], mix), lerp(0.85, cc[2], mix), (1 - u) * 0.95);
      }
      // burst sparks
      for (const d of P.burst) {
        const age = t - tb; if (age < 0 || age > d.life) continue;
        const k = 3.6, dist = 0.08 + d.v / k * (1 - Math.exp(-k * age));
        const [x, y] = toPx(Math.cos(d.a) * dist, Math.sin(d.a) * dist * 0.92);
        const u = age / d.life;
        const c = d.c < 0.45 ? [0.6, 0.92, 1] : d.c < 0.75 ? [1, 1, 1] : [1, 0.78, 0.9];
        n = pushPt(n, x, y, (3.2 - 2.4 * u) * (0.6 + d.s * 0.7), d.sp > 0.8 ? 0.8 : 0, c[0], c[1], c[2], (1 - u * u));
      }
      // soft motes around the arriving card
      for (const d of P.motes) {
        const a0 = V.card[0], a1 = V.handoff[0] + 0.1;
        if (t < a0 || t > a1) continue;
        const u = seg(t, a0, a1);
        const x = GEO.cx + d.x * 105, y = GEO.cy + 120 - ((d.y + u * d.v * 2.2) % 1) * 250;
        const a = bump(t, a0, a0 + 0.15, a1) * (0.4 + 0.6 * Math.sin(t * 8 + d.d * 20) ** 2);
        n = pushPt(n, x, y, 1.4 + 1.6 * d.s, d.s > 0.8 ? 0.6 : 0, 0.85, 0.75, 1, a * 0.9);
      }
      drawPoints(F, pfp, n);

      cardDom(t, V);
    }

    function cardDom(t, V) {
      const [c0, c1] = V.card;
      const [h0, h1] = V.handoff;
      if (t < c0 || t > h1) { el.card.style.opacity = '0'; el.after.style.opacity = '0'; return; }
      const u = seg(t, c0, c1), hu = eInCubic(seg(t, h0, h1));
      const sc = V.reduced ? 1 : lerp(1.16, 1, eOutCubic(u));
      const [tx, ty] = state.target;
      const x = lerp(GEO.cx, tx, hu), y = lerp(GEO.cy, ty, hu);
      el.card.style.transform = `translate(${x}px, ${y}px) translate(-50%,-50%) scale(${sc * lerp(1, 0.22, hu)})`;
      el.card.style.opacity = String(smooth(clamp(u * 4)) * (1 - smooth(seg(hu, 0.65, 1))));
      el.cardLight.style.opacity = String(V.reduced ? 0 : 1 - smooth(seg(u, 0.25, 1)));
      const au = seg(t, c1 - 0.06, c1 + 0.36);
      el.after.style.opacity = V.reduced ? '0' : String(au > 0 && au < 1 ? 0.85 * (1 - au) : 0);
      el.after.style.transform = `translate(${GEO.cx}px, ${GEO.cy}px) translate(-50%,-50%) scale(${1 + 0.32 * eOutCubic(au)})`;
    }

    // ---------- audio ----------
    const audio = { ctx: null, buf: {}, nodes: [], gain: null, muted: false, ready: null, meters:{}, peaks:{sfx:0,voice:0,mixed:0}, clips:[] };
    async function initAudio() {
      if (audio.ready) return audio.ready;
      audio.ready = (async () => {
        const Ctx = window.AudioContext || window.webkitAudioContext;
        if (!Ctx || !window.GX_AUDIO) return;
        audio.ctx = new Ctx();
        audio.gain = audio.ctx.createGain();
        for (const name of ['sfx','voice','mixed']) {const m=audio.ctx.createAnalyser();m.fftSize=256;audio.meters[name]=m;}
        audio.meters.sfx.connect(audio.gain);audio.meters.voice.connect(audio.gain);
        audio.gain.connect(audio.meters.mixed);audio.meters.mixed.connect(audio.ctx.destination);
        const dec = async b64 => { const bin = atob(b64); const u8 = new Uint8Array(bin.length); for (let i = 0; i < bin.length; i++) u8[i] = bin.charCodeAt(i); return audio.ctx.decodeAudioData(u8.buffer); };
        audio.buf.sfx = await dec(window.GX_AUDIO.sfx);
        audio.buf.voice = await dec(window.GX_AUDIO.voice);
      })();
      return audio.ready;
    }
    function stopAudio() { for (const n of audio.nodes) { try { n.stop(); } catch (e) {} } audio.nodes = []; }
    function scheduleAudio(V, fromT, t0) {
      stopAudio();
      if (!audio.ctx || audio.muted) return;
      const ctx = audio.ctx;
      audio.clips=[];audio.peaks={sfx:0,voice:0,mixed:0};
      const clip = (role, buf, at, from, to, gainV, fadeIn = 0.012, fadeOut = 0.03) => {
        if (to <= from) return;
        let startAt = at, off = from;
        if (fromT > at) { off += fromT - at; startAt = fromT; }
        if (off >= to) return;
        const s = ctx.createBufferSource(); s.buffer = buf;
        const g = ctx.createGain(); s.connect(g); g.connect(audio.meters[role]);
        const when = t0 + (startAt - fromT), len = to - off;
        g.gain.setValueAtTime(0, when);
        g.gain.linearRampToValueAtTime(gainV, when + Math.max(fadeIn, 0.005));
        g.gain.setValueAtTime(gainV, when + Math.max(len - fadeOut, 0.01));
        g.gain.linearRampToValueAtTime(0, when + len);
        const record={role,scene_at:startAt,source_from:off,source_to:to,scene_end:startAt+len,gain:gainV,ended:false};
        audio.clips.push(record);s.onended=()=>{record.ended=true;};
        s.start(when, off, len); audio.nodes.push(s);
      };
      if (V.voice) clip('voice', audio.buf.voice, V.voice.at, V.voice.from, V.voice.to, 1.0, 0.015, 0.04);
      for (const c of V.sfx || []) clip('sfx', audio.buf.sfx, c.at, c.from, c.to, 0.85, c.fadeIn || 0.01, c.fadeOut || 0.04);
    }
    const meterSamples=new Float32Array(256);
    function measureAudio(){for(const name of Object.keys(audio.meters)){audio.meters[name].getFloatTimeDomainData(meterSamples);for(const v of meterSamples)audio.peaks[name]=Math.max(audio.peaks[name],Math.abs(v));}}

    // ---------- playback ----------
    const play = { on: false, rate: 1, t0: 0, from: 0, raf: 0, loop: false };
    let frameStamp=0,frameIntervals=[];
    function diagnostics(){const avg=frameIntervals.reduce((a,b)=>a+b,0)/Math.max(1,frameIntervals.length);return {
      version:state.version,time:state.t,duration:VERSIONS[state.version].dur,playing:play.on,rate:play.rate,
      average_fps:avg?1000/avg:0,frame_count:frameIntervals.length,
      canvas:{css_width:GEO.W,css_height:GEO.H,pixel_width:el.back.width,pixel_height:el.back.height,alpha:B.gl.getContextAttributes().alpha},
      root_background:getComputedStyle(document.documentElement).backgroundColor,overlay:!!window.GX_OVERLAY,
      material_warp:false,game_video:false,
      audio:{state:audio.ctx?.state||'not initialized',muted:audio.muted,peaks:{...audio.peaks},scheduled_clips:audio.clips.map(c=>({...c})),
        background_music:false,sample_rate:audio.ctx?.sampleRate||null,base_latency_ms:(audio.ctx?.baseLatency||0)*1000,output_latency_ms:(audio.ctx?.outputLatency||0)*1000,
        visual_clock:'Reported audio output latency with output timestamp fallback',visual_latency_compensation_ms:audio.ctx?Math.max(0,audio.ctx.currentTime-audibleContextTime(audio.ctx))*1000:0,acoustic_loopback_verified:false}
    };}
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
      if (play.rate === 1 && audio.ctx && !audio.muted) return Math.max(play.from, play.from + (audibleContextTime(audio.ctx) - play.t0));
      return play.from + (performance.now() / 1000 - play.t0) * play.rate;
    }
    function frame() {
      if (!play.on) return;
      const stamp=performance.now();if(frameStamp)frameIntervals.push(stamp-frameStamp);frameStamp=stamp;measureAudio();
      const V = VERSIONS[state.version];
      let t = clock();
      if (t >= V.dur) {
        if (play.loop) { start(0); return; }
        renderAt(V.dur); play.on = false; state.onEvent('stopped', V.dur); return;
      }
      renderAt(t);
      state.onEvent('tick', t);
      play.raf = requestAnimationFrame(frame);
    }
    async function start(from = 0) {
      cancelAnimationFrame(play.raf);
      if (from === 0) state.fired = {};
      const V = VERSIONS[state.version];
      const withAudio = play.rate === 1 && !audio.muted;
      if (withAudio) { await initAudio(); if (audio.ctx && audio.ctx.state === 'suspended') await audio.ctx.resume(); }
      play.from = from; play.on = true;
      frameStamp=0;frameIntervals=[];
      if (withAudio && audio.ctx) { play.t0 = audio.ctx.currentTime + 0.03; scheduleAudio(V, from, play.t0); }
      else { stopAudio(); play.t0 = performance.now() / 1000; }
      state.onEvent('start',from);
      play.raf = requestAnimationFrame(frame);
    }

    const api = {
      VERSIONS, GEO,
      setVersion(v) { state.version = v; state.fired = {}; this.stop(); renderAt(0); },
      get version() { return state.version; },
      get t() { return state.t; },
      get playing() { return play.on; },
      play(v, from = 0) { if (v) state.version = v; return start(from); },
      stop() { play.on = false; cancelAnimationFrame(play.raf); stopAudio(); },
      seek(t) { this.stop(); state.fired = {}; for (const k of ['window', 'end']) { const V = VERSIONS[state.version]; if (t >= (k === 'window' ? V.windowAt : V.dur)) state.fired[k] = 1; } renderAt(t); },
      skip() { const V = VERSIONS[state.version]; stopAudio(); play.on = false; cancelAnimationFrame(play.raf); state.version = state.version; start(V.handoff[0]).then(() => { stopAudio(); }); },
      setRate(r) { const t = state.t; const was = play.on; play.rate = r; if (was) start(t); },
      setMuted(m) { audio.muted = m; if (play.on) start(state.t); },
      setLoop(l) { play.loop = l; },
      setZoom(z) { state.zoom = z; resize(); renderAt(state.t); },
      setTarget(x, y) { state.target = [x, y]; },
      initAudio,
      diagnostics,
      renderAt,
    };
    renderAt(0);
    return api;
  }

  window.GXFusion = { createFusion, VERSIONS, GEO };
})();
