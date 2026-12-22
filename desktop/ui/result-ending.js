/* Shared Gemini-reviewed end-only visuals. Native and review invoke this adapter over the
 * same frozen engine. It never advances time, requests a frame, changes audio or touches
 * source landing slots. Only exact selected icon URLs are supplied by the caller. */
(() => {
  const DUR = {normal:.45,tribute:.55,revive:.60,fusion:.65,ritual:.70,synchro:.55,xyz:.65,link:.60};
  const ACCENT = {fusion:'#bda5ef',synchro:'#d7eef4',xyz:'#dfbd72',ritual:'#99bbf9',link:'#8bd8f9',normal:'#e5c77e',tribute:'#e8a06e',revive:'#8fe2c0'};
  const COLORS = {normal:'#efce85',tribute:'#ffd7be',revive:'#f2d69f',fusion:'#e2b6f7',ritual:'#b2d0ff',synchro:'#b0e7ec',xyz:'#f2cf82',link:'#84e7ef'};
  const clamp=(x,a=0,b=1)=>Math.max(a,Math.min(x,b));
  const smooth=x=>{x=clamp(x);return x*x*(3-2*x)};
  const seg=(t,a,b)=>clamp((t-a)/(b-a||1));
  const rgb=h=>[1,3,5].map(i=>parseInt(h.slice(i,i+2),16)).join(',');
  const validModes=new Set(['none','card','short']);
  const NS='http://www.w3.org/2000/svg';
  // Keep the actual order, including repeated icons for different selected windows. For more
  // than five upper-level materials, keep the final target plus the first four donor windows.
  const limited=(type,all)=>type==='normal'?all.slice(0,1):type==='tribute'&&all.length>5?all.slice(0,4).concat(all.slice(-1)):all.slice(0,5);
  function createVisual(host,context){
    const {type:t,icons}=context,col=COLORS[t],white='#fcfbef',n=icons.length;
    const svg=document.createElementNS(NS,'svg');svg.setAttribute('viewBox','-100 -100 200 200');svg.setAttribute('aria-hidden','true');host.append(svg);
    const el=(tag,attrs={})=>{const w=document.createElementNS(NS,tag);for(const[k,v]of Object.entries(attrs))w.setAttribute(k,v);svg.append(w);return w};
    const track=(d,c=col,w=.8)=>el('path',{d,fill:'none',stroke:c,'stroke-width':w,'stroke-linecap':'round',pathLength:1});
    const ring=(r,c=col)=>el('circle',{cx:0,cy:0,r,fill:'none',stroke:c,'stroke-width':.8});
    const dot=(x=0,y=0,r=1.5,c=white)=>el('circle',{cx:x,cy:y,r,fill:c});
    const icon=(url,size=32)=>el('image',{x:-size/2,y:-size/2,width:size,height:size,href:url,preserveAspectRatio:'xMidYMid meet'});
    const pos=(e,x=0,y=0,s=1,op=1)=>{e.setAttribute('transform','translate('+x+' '+y+') scale('+s+')');e.style.opacity=String(clamp(op))};
    const stroke=(e,a,draw=1)=>{e.style.opacity=String(clamp(a));e.setAttribute('stroke-dasharray',Math.max(.001,draw)+' 1');e.setAttribute('stroke-dashoffset','0')};
    const alpha=p=>smooth(p/.15)*(1-smooth((p-.65)/.35));
    const hold=p=>smooth(p/.14)*(1-smooth((p-.77)/.23));
    const arc=(i,count,r=41)=>{const a=-Math.PI*.5+2*Math.PI*i/Math.max(1,count);return [r*Math.cos(a),r*Math.sin(a)]};
    const line=(i,count,spacing)=>count<=1?0:(i-(count-1)/2)*spacing;
    let frame=()=>{};
    if(t==='normal'){
      const r=ring(36),a=track('M-35 0A35 35 0 0 1 0-35',white,1.1),items=icons.map(u=>icon(u,36));
      frame=p=>{pos(r,0,0,.9+.25*p,alpha(p)*.72);a.setAttribute('transform','rotate('+(-35+155*p)+')');stroke(a,alpha(p)*.8);items.forEach(i=>pos(i,0,0,.9+.08*smooth(p),hold(p)))};
    }else if(t==='tribute'){
      const coords=icons.slice(0,-1).map((_,i)=>arc(i,n-1,49));
      const tails=coords.map(([x,y])=>track('M'+x+' '+y+'Q'+(x*.55-y*.18)+' '+(y*.55+x*.15)+' 0 0',col,.9));
      const dust=Array.from({length:8},()=>dot()),r=ring(22,white);
      const items=icons.map((u,i)=>icon(u,i===n-1?34:25));
      frame=p=>{const q=smooth(p/.72),a=alpha(p);coords.forEach(([x,y],k)=>{pos(items[k],x*(1-q)-y*.24*Math.sin(Math.PI*q),y*(1-q)+x*.22*Math.sin(Math.PI*q),1-.68*q,hold(p)*(1-q*.92));stroke(tails[k],a*.83,Math.min(1,q+.1))});dust.forEach((d,k)=>{const a1=k*Math.PI/4;pos(d,Math.cos(a1)*20*p,Math.sin(a1)*20*p,.9,a*smooth(p/.4)*.65)});const reveal=smooth((p-.28)/.28);if(items[n-1])pos(items[n-1],0,0,.74+.21*reveal,hold(p)*(n===1?1:reveal));pos(r,0,0,.7+.5*reveal,a*reveal*.55)};
    }else if(t==='revive'){
      const bands=[track('M-28 46C-58 14 15 20 8 -37','#f6d18b',1.15),track('M30 43C52 13 -13 17 -8 -36','#f7eee0',.8)],items=icons.map(u=>icon(u,n===1?34:25));
      frame=p=>{bands.forEach((b,k)=>{stroke(b,alpha(p)*(k?.62:.84),smooth(p/.6));b.setAttribute('transform','translate(0 '+(-9*p)+')')});items.forEach((i,k)=>pos(i,line(k,n,n>3?19:28),15-30*smooth(p)+Math.abs(line(k,n,5)),.84+.16*p,hold(p)))};
    }else if(t==='fusion'){
      const paths=[track('M-61 3C-38 -64 45 -47 36 0S-35 42 0 0','#d7acf9',1.06),track('M61 -3C38 64 -45 47 -36 0S35 -42 0 0','#9ec6fa',1.06)],r=ring(27,white),items=icons.map(u=>icon(u,n===1?34:28));
      frame=p=>{const a=alpha(p),q=smooth(p/.70);paths.forEach((b,k)=>{stroke(b,a*.92,smooth(p/.55));b.setAttribute('transform','rotate('+((k?1:-1)*40*p)+') scale('+(1-.28*smooth(p))+')')});const ripple=smooth((p-.48)/.52);pos(r,0,0,.6+.8*ripple,a*ripple*.75);items.forEach((i,k)=>{const [x,y]=arc(k,n,n===1?0:34);pos(i,x*(1-q),y*(1-q),.74+.24*q,hold(p)*(k===n-1?1:1-q*.86))})};
    }else if(t==='ritual'){
      const rs=[ring(19),ring(28,white),ring(40)],items=icons.map(u=>icon(u,n===1?32:24));
      frame=p=>{rs.forEach((r,k)=>{const q=smooth((p-.07*k)/(.8-.07*k));pos(r,0,0,.84+q*.85,alpha(p)*(.86-.16*k))});items.forEach((i,k)=>{const [x,y]=arc(k,n,n===1?0:n===2?16:22);pos(i,x,y,.85+.06*smooth(p),hold(p))})};
    }else if(t==='synchro'){
      const rails=[track('M-65 0H-12','#b3f2ee',1.06),track('M12 0H65','#e5edf6',1.06)],cut=track('M0 -30V30',white,1.35),items=icons.map(u=>icon(u,n===1?32:n>3?23:30));
      frame=p=>{const a=alpha(p),q=smooth(p/.68);rails.forEach(r=>stroke(r,a*.84,q));items.forEach((i,k)=>pos(i,line(k,n,Math.min(44,88/Math.max(n-1,1)))*(.35+.65*q),0,.9,hold(p)));stroke(cut,Math.sin(Math.PI*clamp((p-.55)/.45))*.8,1)};
    }else if(t==='xyz'){
      const r=ring(31,'#f7d998'),items=icons.map(u=>icon(u,n===1?34:32));
      frame=p=>{items.forEach((i,k)=>{const q=smooth((p-Math.min(.34,k*.13))/.57),slot=line(k,n,n>3?14:25);pos(i,(k%2?5:-4)*(1-q),slot*(1-q)+(k-(n-1))*1.5*q,.83+.09*(k===n-1),hold(p)*(k===n-1?1:.72))});const q=smooth((p-.52)/.48);pos(r,0,0,.7+.62*q,alpha(p)*q*.9)};
    }else if(t==='link'){
      const pts=icons.map((_,k)=>arc(k,n,n===1?34:47)),rays=pts.map(([x,y])=>track('M'+x+' '+y+'L0 0',col,.9)),pulse=ring(8,white),core=dot(0,0,2,white),items=icons.map(u=>icon(u,n>3?21:23));
      frame=p=>{const gather=smooth((p-.47)/.53),a=alpha(p);pts.forEach(([x,y],k)=>{pos(items[k],x*(1-gather),y*(1-gather),1-.66*gather,hold(p)*(1-gather*.85));rays[k].setAttribute('d','M'+x*(1-gather)+' '+y*(1-gather)+'L0 0');stroke(rays[k],a*.85,smooth(p/.34))});pos(core,0,0,.8+.3*Math.sin(p*12),a);pos(pulse,0,0,1+2*smooth((p-.3)/.4),a*.7)};
    }
    return (p,reduced)=>frame(reduced?.28:p);
  }

  function attach(root,{type,api,icons=[],mode='short',reduced=false,renderer=null}){
    const all=Array.from(icons), choices=limited(type,all);
    const card=root.querySelector('.sp-card,.gx-card'),after=root.querySelector('.sp-after,.gx-after');
    if(!card||!after)throw Error('Result ending: frozen engine result nodes unavailable');
    const halo=document.createElement('span');halo.className='ending-halo';halo.setAttribute('aria-hidden','true');root.insertBefore(halo,card);
    const orb=type==='normal'?document.createElement('span'):null;
    if(orb){orb.className='ending-orb';orb.setAttribute('aria-hidden','true');card.append(orb)}
    const host=document.createElement('div');host.className='short-host';host.setAttribute('aria-hidden','true');root.append(host);
    root.style.setProperty('--ending-rgb',rgb(ACCENT[type]));
    const stats={visual_frames:0,frames_after_end:0};let lastTick=null,updateVisual,forceReduced=!!reduced;
    function build(r){renderer=r;host.replaceChildren();updateVisual=(renderer||createVisual)(host,{type,accent:ACCENT[type],icons:choices.slice(),selectedIcons:all.slice()})||null}
    build(renderer);
    function timing(){
      const version=api.version,V=api.VERSIONS[version],fusion=type==='fusion',reducedVersion=!!V.reduced||version==='reduced';
      const sceneTime=t=>fusion||version!=='quick'?t:api.sceneTime(t);
      const actualTime=t=>{if(fusion||version!=='quick')return t;let a=0,b=V.dur;for(let i=0;i<24;i++){const m=(a+b)/2;if(sceneTime(m)<t)a=m;else b=m}return (a+b)/2};
      const scene=fusion||reducedVersion?V:api.VERSIONS.full;
      const normal=type==='normal'&&!reducedVersion;
      const begin=normal?api.scene.T.stand[0]:scene.card[0],cardEnd=normal?api.scene.T.stand[1]:scene.card[1],hand=scene.handoff[0],end=scene.handoff[1];
      const start=actualTime(normal?cardEnd-.04:begin),finish=Math.min(V.dur,actualTime(end),start+DUR[type]);
      return {V,normal,reducedVersion,sceneTime,begin,cardEnd,hand,end,start,finish};
    }
    function clear(){halo.style.opacity=host.style.opacity='0';if(orb)orb.style.opacity='0'}
    function sync(t,observed=false){
      const T=timing(),st=T.sceneTime(t),reduced=forceReduced||T.reducedVersion;
      const begin=T.begin,cardEnd=T.cardEnd,hand=T.hand,end=T.end;
      const rise=smooth(seg(st,begin,Math.min(cardEnd,begin+.22))),fade=1-smooth(seg(st,Math.min(cardEnd+.08,hand),end));
      halo.style.opacity=String(st<begin||st>=end?0:rise*fade*.36);
      halo.style.transform='translate(-50%,-50%) scale('+(reduced?1:(.72+seg(st,begin,end)*.54))+')';
      if(orb){
        if(T.normal){const N=api.scene.T;orb.style.opacity=String(smooth(seg(st,N.form[0],N.form[1]))*(1-smooth(seg(st,N.impact-.018,N.impact+.19))))}
        else orb.style.opacity='0';
      }
      const p=seg(t,T.start,T.finish),visible=t>=T.start&&t<T.finish;
      host.style.opacity=String(visible?smooth(p/.10)*(1-smooth((p-.82)/.18)):0);
      if(typeof updateVisual==='function')updateVisual(p,reduced);
      root.dataset.endingReduced=String(reduced);
      // All cleanup is driven by the original scene clock, including reduced scenes.
      if(t>=T.V.dur)clear();
      if(observed&&t!==lastTick){
        lastTick=t;
        const visibleShort=mode==='short'&&Number(host.style.opacity)>.001,visibleAny=(mode==='none'||mode==='short')&&(visibleShort||Number(halo.style.opacity)>.001||Number(orb?.style.opacity||0)>.001);
        if(visibleShort)stats.visual_frames++;
        if(t>=T.V.dur&&visibleAny)stats.frames_after_end++;
      }
    }
    function setMode(m){if(!validModes.has(m))return;mode=m;root.dataset.ending=m;sync(api.t)}
    function hidden(n){const c=getComputedStyle(n);return c.visibility==='hidden'||c.display==='none'}
    function transparent(c){return c.backgroundImage==='none'&&['transparent','rgba(0, 0, 0, 0)'].includes(c.backgroundColor)}
    function diagnostics(){
      const cs=getComputedStyle(card),as=getComputedStyle(after),inners=[...root.querySelectorAll('.sp-card-in,.gx-card-in,.sp-card-light,.gx-card-light')],arrows=[...root.querySelectorAll('.sp-arrows')];
      const rendered=[...host.querySelectorAll('svg image')].map(i=>i.getAttribute('href'));
      return {mode, card_hidden:transparent(cs)&&cs.boxShadow==='none'&&inners.length>=2&&inners.every(hidden),
        rectangle_hidden:as.boxShadow==='none'&&as.borderRadius==='50%'&&Math.abs(parseFloat(as.width)-parseFloat(as.height))<.5,
        arrow_hidden:arrows.every(hidden),visual_frames:stats.visual_frames,selected_icon_count:all.length,icon_count:rendered.length,
        source_icons_match:rendered.length===choices.length&&rendered.every((src,i)=>src===choices[i]),
        frames_after_end:stats.frames_after_end,
        cleaned:[halo,host,orb,after].filter(Boolean).every(e=>Number(getComputedStyle(e).opacity)<.001)};
    }
    root.dataset.ending=mode;sync(api.t);
    return {sync,setMode,setReduced(v){forceReduced=!!v;sync(api.t)},setRenderer(r){build(r);sync(api.t)},clear,diagnostics,host};
  }

  function installNative(host=window.SPFxHost){
    if(!host||host.__endingInstalled)return;
    const original=host.create;host.create=function(type,o){
      let ending;
      const fx=original.call(this,type,{...o,onEvent(event,t){
        if(ending&&(event==='tick'||event==='stopped'))ending.sync(t,true);
        o.onEvent?.(event,t);
      }});
      const engineRoot=fx.root.firstElementChild;
      ending=attach(engineRoot,{type,api:fx.api,icons:o.bind.slots,mode:'short',reduced:o.version==='reduced'});
      const diagnostics=fx.api.diagnostics.bind(fx.api);
      fx.api.diagnostics=()=>({...diagnostics(),ending:ending.diagnostics()});
      const dispose=fx.dispose;
      fx.dispose=function(){ending.clear();return dispose.call(this)};
      return fx;
    };
    host.__endingInstalled=true;
  }
  window.SPResultEnding=Object.freeze({attach,installNative,createVisual});
})();
