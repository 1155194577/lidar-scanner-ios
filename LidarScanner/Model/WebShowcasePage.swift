import Foundation

enum WebShowcasePage {
    static func html(replacing values: [String: String]) -> String {
        var html = template
        for (key, value) in values {
            html = html.replacingOccurrences(of: "%%\(key)%%", with: value)
        }
        return html
    }

    private static let template = #"""
    <!doctype html>
    <html lang="en">
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>3D Web Showcase</title>
    <style>
    :root{color-scheme:dark;--ink:#f7f5ee;--accent:#f8ce83;--panel:#181a1c;background:#111214;color:var(--ink);font:16px system-ui,sans-serif}
    *{box-sizing:border-box}body{margin:0}button,input,select{font:inherit;accent-color:var(--accent)}
    button,select{cursor:pointer;color:inherit;background:var(--panel);border:1px solid #737373;border-radius:.45rem;padding:.55em .85em}
    button:disabled{cursor:default;opacity:.55}button[aria-pressed=true]{color:#151515;background:var(--accent);border-color:var(--accent)}
    :focus-visible{outline:2px solid var(--accent);outline-offset:3px}
    header{display:flex;align-items:center;justify-content:space-between;padding:1rem clamp(1rem,4vw,4rem);border-bottom:1px solid #38393a;letter-spacing:.16em;font-size:.82rem}
    .layout{display:grid;grid-template-columns:minmax(0,2fr) minmax(0,1fr);gap:clamp(1rem,4vw,4rem);padding:1rem clamp(1rem,4vw,4rem)}
    .stage{position:sticky;top:1rem;align-self:start;background:var(--panel);border:1px solid #454648;border-radius:1rem;overflow:hidden}
    .image{position:relative;overflow:hidden;background:#222629;height:min(64svh,52rem)}
    canvas,.poster{position:absolute;width:100%;height:100%;inset:0}.poster{object-fit:contain}canvas{opacity:0}.ready canvas{opacity:1}.ready .poster{visibility:hidden}
    .explore canvas{touch-action:none;cursor:grab}.explore canvas:active{cursor:grabbing}
    #pin{position:absolute;transform:translate(-50%,-100%);background:#171716;color:var(--accent);border:1px solid var(--accent);border-radius:.4rem;padding:.3em .6em;white-space:nowrap;pointer-events:none}
    .controls{padding:.75rem 1rem;display:flex;align-items:center;flex-wrap:wrap;gap:.65rem}
    .controls label{display:flex;align-items:center;gap:.4rem}.controls input{width:clamp(4rem,9vw,10rem)}
    #status{margin:.25rem 1rem .8rem;color:#dbd5c7;font-size:.8rem}#status:empty{display:none}
    article{min-width:0}section{min-height:68svh;display:flex;flex-direction:column;justify-content:center;padding:1rem 0}
    section:last-child{min-height:100svh}
    h1,h2{margin:.12em 0;line-height:1;overflow-wrap:anywhere}h1{font-size:clamp(2.2rem,5.4vw,6rem)}h2{font-size:clamp(1.75rem,3.7vw,4rem)}
    p{line-height:1.55;color:#dedad0}.kicker{color:var(--accent);letter-spacing:.18em;font-size:.78rem;font-weight:bold;text-transform:uppercase}
    #bounds{font-variant-numeric:tabular-nums;font-weight:700;color:var(--accent)}select{max-width:100%;width:fit-content}
    small{color:#c7c1b3}footer{text-align:center;color:#ccc;padding:1rem;border-top:1px solid #38393a}
    @media(max-width:730px){.layout{display:block}.stage{z-index:1;top:.25rem}.image{height:36svh}
    .controls{padding:.55rem;font-size:.83rem}.controls input{width:4.5rem}section{min-height:56svh;padding:1.5rem 0}}
    </style>
    <header><b>LiDAR / 3D WEB SHOWCASE</b><button id="language" type="button" lang="zh-HK" aria-label="切換至繁體中文">繁體中文</button></header>
    <main class="layout">
      <div class="stage">
        <div class="image" id="viewport">
          <img class="poster" src="poster.png" alt="3D scan preview" width="1024" height="1024">
          <canvas tabindex="-1" aria-label="3D scan"></canvas><span id="pin" hidden></span>
        </div>
        <div class="controls">
          <button disabled type="button" id="explore" aria-pressed="false" data-label="explore">Explore</button>
          <label><span data-label="daylight">Daylight</span><input disabled type="range" id="daylight" min="6" max="18" step=".25" value="12"><output id="time" for="daylight">12:00</output></label>
          <button disabled type="button" id="blackout" aria-pressed="false" data-label="blackout">Blackout</button>
        </div>
        <p id="status" role="status">Loading 3D…</p>
        <noscript><p>JavaScript is off. Showing the scan poster. / JavaScript 已停用，現顯示掃描預覽。</p></noscript>
      </div>
      <article>
        <section>
          <span class="kicker" data-label="first">01 / The space</span>
          <h1 id="name">3D Web Showcase</h1>
          <p data-label="intro">Scroll to tour the scan, or choose Explore to move around on your own.</p>
        </section>
        <section>
          <span class="kicker" data-label="second">02 / Light study</span>
          <h2 data-label="lightTitle">Daylight to blackout</h2>
          <p data-label="lightCopy">Move the slider to change the sun angle, or switch to blackout. Lighting is illustrative, not a site-specific sun study.</p>
        </section>
        <section>
          <span class="kicker" data-label="third">03 / Dimensions</span>
          <h2 data-label="sizeTitle">Measure the space</h2>
          <p id="bounds"></p>
          <p id="measureSource"></p>
          <select id="measurements" hidden></select>
        </section>
      </article>
    </main>
    <footer data-label="footer">Captured with LiDAR Scanner</footer>
    <script id="manifest" type="application/octet-stream">%%SHOWCASE_MANIFEST%%</script>
    <script id="model" type="application/octet-stream">%%SHOWCASE_MODEL%%</script>
    <script>
    (() => {
      'use strict';
      const $ = id => document.getElementById(id);
      function bytes(value) {
        const decoded = atob(value), result = new Uint8Array(decoded.length);
        for (let i=0;i<result.length;i++) result[i]=decoded.charCodeAt(i);
        return result;
      }
      const manifest = JSON.parse(new TextDecoder().decode(bytes($('manifest').textContent)));
      const canvas = document.querySelector('canvas'), viewport = $('viewport');
      const beats = [...document.querySelectorAll('section')];
      const controls = ['daylight','blackout','explore'].map($);
      const sub = (a,b) => a.map((x,i)=>x-b[i]), add = (a,b) => a.map((x,i)=>x+b[i]);
      const mul = (a,b) => a.map(x=>x*b), dot = (a,b) => a.reduce((n,x,i)=>n+x*b[i],0);
      const cross = (a,b) => [a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]];
      const unit = a => mul(a,1/Math.hypot(...a));
      const clamp = (x,min,max) => Math.min(max,Math.max(min,x));
      const center = mul(add(manifest.minimum,manifest.maximum),.5);
      const size = sub(manifest.maximum,manifest.minimum);
      const radius = Math.hypot(...size)/2;
      const copy = {
        en:{explore:'Explore',tour:'Resume tour',daylight:'Daylight',blackout:'Blackout',
          first:'01 / The space',intro:'Scroll to tour the scan, or choose Explore to move around on your own.',
          second:'02 / Light study',lightTitle:'Daylight to blackout',
          lightCopy:'Move the slider to change the sun angle, or switch to blackout. Lighting is illustrative, not a site-specific sun study.',
          third:'03 / Dimensions',sizeTitle:'Measure the space',footer:'Captured with LiDAR Scanner',
          bounds:'Mesh bounds · width × height × depth',survey:'RoomPlan measurements · select a feature to locate it in 3D.',
          estimate:'Approximate dimensions from the mesh; no RoomPlan annotations are available.',
          select:'Select an annotation', loading:'Loading 3D…',fallback:'3D unavailable · showing the scan poster.',
          help:'Drag to orbit. Pinch, scroll the wheel, or press +/− to zoom. Arrow keys also orbit.',
          canvas:'3D scan',poster:'3D scan preview',wall:'Wall',door:'Door',window:'Window',opening:'Opening',object:'Object'},
        'zh-HK':{explore:'自由探索',tour:'繼續導覽',daylight:'日光',blackout:'全黑',
          first:'01 / 空間',intro:'捲動頁面參觀掃描空間，或選擇自由探索切換視角。',
          second:'02 / 光線模擬',lightTitle:'從日光到全黑',
          lightCopy:'拖動滑桿調整太陽角度，或切換至全黑。光線僅供示意，並非實地日照分析。',
          third:'03 / 尺寸',sizeTitle:'測量空間',footer:'由 LiDAR Scanner 掃描',
          bounds:'模型範圍 · 闊 × 高 × 深',survey:'RoomPlan 測量 · 選擇項目以在 3D 模型定位。',
          estimate:'尺寸為模型估算，沒有 RoomPlan 標註。',
          select:'選擇標註',loading:'正在載入 3D…',fallback:'無法顯示 3D，現顯示掃描預覽。',
          help:'拖曳旋轉視角。以雙指捏合、滾輪或 +/− 縮放；亦可用方向鍵旋轉。',
          canvas:'3D 掃描',poster:'3D 掃描預覽',wall:'牆',door:'門',window:'窗',opening:'洞口',object:'物件'}
      };
      let lang = 'en', orbit = false, dark = false, ready = false, failed = false;
      let pose = [0,.52,1], redraw = null, frame = 0;
      document.title = manifest.name + ' — 3D Web Showcase';
      $('name').textContent = manifest.name;
      const measurements = $('measurements'), pin = $('pin');
      const dimension = values => values.map(n=>n.toLocaleString(lang,{maximumFractionDigits:2})+' m').join(' × ');
      function label(i) {
        const annotation = manifest.annotations[i];
        return (i+1) + ' · ' + copy[lang][annotation.kind] + ' · ' + dimension(annotation.size.filter(n=>n>0));
      }
      function translate() {
        const t = copy[lang], selection = measurements.selectedIndex;
        document.documentElement.lang = lang;
        document.querySelectorAll('[data-label]').forEach(el=>el.textContent=t[el.dataset.label]);
        $('explore').textContent = orbit ? t.tour : t.explore;
        $('language').textContent = lang === 'en' ? '繁體中文' : 'English';
        $('language').lang = lang === 'en' ? 'zh-HK' : 'en';
        $('language').setAttribute('aria-label',lang === 'en' ? '切換至繁體中文' : 'Switch to English');
        $('bounds').textContent = t.bounds + ': ' + dimension(size);
        $('measureSource').textContent = manifest.annotations.length ? t.survey : t.estimate;
        measurements.hidden = !manifest.annotations.length;
        measurements.setAttribute('aria-label',t.select);
        measurements.replaceChildren(new Option(t.select,''),...manifest.annotations.map((_,i)=>new Option(label(i),i)));
        measurements.selectedIndex = Math.max(0,selection);
        canvas.setAttribute('aria-label',t.canvas);
        document.querySelector('.poster').alt = t.poster;
        $('status').textContent = failed ? t.fallback : !ready ? t.loading : orbit ? t.help : '';
        schedule();
      }
      function schedule() {
        if (redraw && !frame) frame = requestAnimationFrame(() => {frame=0;redraw();});
      }
      function guidedPose() {
        const anchors = [[0,.52,1],[1.35,.40,.92],[2.65,1.12,1.05]];
        const scrollHome = innerHeight * .5;
        const centers = beats.map(el=>{const r=el.getBoundingClientRect();return r.top+r.height/2;});
        const i = scrollHome < centers[1] ? 0 : 1;
        const p = clamp((scrollHome-centers[i])/(centers[i+1]-centers[i]),0,1);
        const mix = matchMedia('(prefers-reduced-motion: reduce)').matches ? Math.round(p) : p*p*(3-2*p);
        return anchors[i].map((x,j)=>x+(anchors[i+1][j]-x)*mix);
      }
      function time() {
        const minutes = Math.round(Number($('daylight').value)*60);
        $('time').textContent = String(Math.floor(minutes/60)).padStart(2,'0')+':'+String(minutes%60).padStart(2,'0');
        schedule();
      }
      function applyOrbit(dx,dy) {
        pose[0] += dx; pose[1] = clamp(pose[1]+dy,-1.36,1.44); schedule();
      }
      function zoom(delta) { pose[2] = clamp(pose[2]*Math.exp(delta),.28,3); schedule(); }
      const pointers = new Map();
      function clearPointers() {
        for (const id of pointers.keys()) {
          if (canvas.hasPointerCapture(id)) canvas.releasePointerCapture(id);
        }
        pointers.clear();
      }
      function pinchDistance() {
        const [a,b] = pointers.values();
        return Math.hypot(a.x-b.x,a.y-b.y);
      }
      $('language').onclick = () => { lang = lang === 'en' ? 'zh-HK' : 'en'; translate(); };
      $('daylight').oninput = time;
      $('blackout').onclick = () => {
        dark = !dark;
        $('blackout').setAttribute('aria-pressed',dark);
        $('daylight').disabled = dark;
        schedule();
      };
      $('explore').onclick = () => {
        if (!orbit) pose = guidedPose();
        orbit = !orbit;
        if (!orbit) clearPointers();
        viewport.classList.toggle('explore',orbit);
        canvas.tabIndex = orbit ? 0 : -1;
        $('explore').setAttribute('aria-pressed',orbit);
        translate();
        if (orbit) canvas.focus({preventScroll:true});
      };
      canvas.onpointerdown = e => {
        if (!orbit || e.button !== 0 || pointers.size >= 2) return;
        if (pointers.size && (e.pointerType !== 'touch' || [...pointers.values()][0].type !== 'touch')) return;
        canvas.setPointerCapture(e.pointerId);
        pointers.set(e.pointerId,{x:e.clientX,y:e.clientY,type:e.pointerType});
      };
      canvas.onpointermove = e => {
        const previous = pointers.get(e.pointerId);
        if (!previous) return;
        const before = pointers.size === 2 ? pinchDistance() : 0;
        pointers.set(e.pointerId,{x:e.clientX,y:e.clientY,type:previous.type});
        if (pointers.size === 1) {
          applyOrbit((previous.x-e.clientX)*.008,(e.clientY-previous.y)*.008);
        } else {
          const after = pinchDistance();
          if (before > 0 && after > 0) zoom(Math.log(before/after));
        }
      };
      canvas.onpointerup = canvas.onpointercancel = canvas.onlostpointercapture = e => {
        pointers.delete(e.pointerId);
      };
      canvas.addEventListener('wheel',e=>{if(orbit){e.preventDefault();zoom(e.deltaY*.001);}}, {passive:false});
      canvas.onkeydown = e => {
        if (!orbit) return;
        switch(e.key) {
          case 'ArrowLeft': applyOrbit(.13,0); break;
          case 'ArrowRight': applyOrbit(-.13,0); break;
          case 'ArrowUp': applyOrbit(0,.13); break;
          case 'ArrowDown': applyOrbit(0,-.13); break;
          case '+': case '=': zoom(-.13); break;
          case '-': zoom(.13); break;
          default: return;
        }
        e.preventDefault();
      };
      measurements.onchange = schedule;
      addEventListener('scroll',schedule,{passive:true});
      addEventListener('resize',schedule);
      translate();
      function fallback() {
        failed=true; ready=false; redraw=null; pin.hidden=true;
        clearPointers();
        viewport.classList.remove('ready','explore');
        controls.forEach(el=>el.disabled=true);
        translate();
      }
      canvas.addEventListener('webglcontextlost',fallback);
      function setup() {
        const gl = canvas.getContext('webgl2',{alpha:false,antialias:true});
        if (!gl) return fallback();
        const binary = bytes($('model').textContent);
        $('model').remove();
        const glb = new DataView(binary.buffer), jsonLength = glb.getUint32(12,true);
        const doc = JSON.parse(new TextDecoder().decode(binary.subarray(20,20+jsonLength)));
        const bin = 28+jsonLength;
        function buffer(view,target) {
          const buf=gl.createBuffer(), start=bin+(view.byteOffset||0);
          gl.bindBuffer(target,buf);
          gl.bufferData(target,binary.subarray(start,start+view.byteLength),gl.STATIC_DRAW);
        }
        function compile(type,source) {
          const shader=gl.createShader(type);
          gl.shaderSource(shader,source);gl.compileShader(shader);
          if (!gl.getShaderParameter(shader,gl.COMPILE_STATUS)) throw new Error('Shader compile failed');
          return shader;
        }
        const program = gl.createProgram();
        gl.attachShader(program,compile(gl.VERTEX_SHADER,`#version 300 es
          layout(location=0) in vec3 point;
          uniform vec3 eye,right,up,back;
          uniform vec2 projection;
          uniform vec2 clipping;
          out vec3 pos;
          void main() {
            vec3 rel=point-eye;float depth=-dot(rel,back);
            gl_Position=vec4(dot(rel,right)*projection.x,dot(rel,up)*projection.y,
                             clipping.x*depth-clipping.y,depth);pos=point;
          }`));
        gl.attachShader(program,compile(gl.FRAGMENT_SHADER,`#version 300 es
          precision highp float;
          in vec3 pos;
          uniform vec3 sun;
          uniform float power;
          out vec4 color;
          void main() {
            vec3 n=normalize(cross(dFdx(pos),dFdy(pos)));
            float diffuse=max(dot(n,sun),0.);
            vec3 base=mix(vec3(.44,.51,.54),vec3(.72,.69,.61),abs(n.y));
            vec3 fill=base*(.14+.1*abs(n.y));
            color=vec4(fill+base*(.43+.64*diffuse)*power,1.);
          }`));
        gl.linkProgram(program);
        if (!gl.getProgramParameter(program,gl.LINK_STATUS)) throw new Error('Shader link failed');
        gl.useProgram(program);
        const un = Object.fromEntries(['eye','right','up','back','projection','clipping','sun','power']
          .map(name=>[name,gl.getUniformLocation(program,name)]));
        buffer(doc.bufferViews[0],gl.ARRAY_BUFFER);
        gl.enableVertexAttribArray(0);gl.vertexAttribPointer(0,3,gl.FLOAT,false,0,0);
        buffer(doc.bufferViews[1],gl.ELEMENT_ARRAY_BUFFER);
        gl.enable(gl.DEPTH_TEST);
        redraw = () => {
          const width=canvas.clientWidth,height=canvas.clientHeight, scale=Math.min(devicePixelRatio,2);
          const w=Math.round(width*scale),h=Math.round(height*scale);
          if (!w || !h) return;
          if (canvas.width !== w || canvas.height !== h) {canvas.width=w;canvas.height=h;}
          gl.viewport(0,0,w,h);
          gl.clearColor(.115,.125,.136,1);gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);
          const [az,elev,z] = orbit ? pose : guidedPose();
          const back = [Math.sin(az)*Math.cos(elev),Math.sin(elev),Math.cos(az)*Math.cos(elev)];
          const right = unit(cross([0,1,0],back)), up = cross(back,right);
          const aspect=w/h, proj=[2.15/aspect,2.15];
          const distance = radius*(1+Math.max(...proj))*z;
          const eye = add(center,mul(back,distance));
          const near=radius*.014, far=distance+radius*2;
          gl.uniform3fv(un.eye,eye);gl.uniform3fv(un.back,back);gl.uniform3fv(un.right,right);gl.uniform3fv(un.up,up);
          gl.uniform2fv(un.projection,proj);gl.uniform2f(un.clipping,(far+near)/(far-near),2*far*near/(far-near));
          const hour=(Number($('daylight').value)-6)/12*Math.PI;
          gl.uniform3fv(un.sun,unit([Math.cos(hour),Math.sin(hour)*1.4,.48]));
          gl.uniform1f(un.power,dark ? 0 : .46+Math.sin(hour)*.54);
          gl.drawElements(gl.TRIANGLES,doc.accessors[1].count,gl.UNSIGNED_INT,0);
          pin.hidden=true;
          if (measurements.value !== '') {
            const rel = sub(manifest.annotations[Number(measurements.value)].center,eye), depth=-dot(rel,back);
            const x=dot(rel,right)*proj[0]/depth, y=dot(rel,up)*proj[1]/depth;
            if (depth>near && Math.abs(x)<.94 && Math.abs(y)<.88) {
              pin.style.left=(x+1)*50+'%';pin.style.top=(1-y)*50+'%';
              pin.textContent=label(Number(measurements.value));pin.hidden=false;
            }
          }
        };
        redraw();
        if (gl.getError() !== gl.NO_ERROR) return fallback();
        ready=true; viewport.classList.add('ready'); controls.forEach(el=>el.disabled=false);
        translate();
      }
      requestAnimationFrame(()=>requestAnimationFrame(()=>{try{setup();}catch{fallback();}}));
    })();
    </script>
    </html>
    """#
}
