// A deterministic, locally rendered spatial illustration — no real scan data or network requests.
export function createScene(canvas) {
  const ctx = canvas.getContext('2d');
  if (!ctx) {
    canvas.replaceWith(Object.assign(document.createElement('p'), { textContent: 'Explore room scans, object models, and point clouds with LiDAR Scanner.' }));
    return;
  }
  const motion = matchMedia('(prefers-reduced-motion: reduce)');
  let paused = motion.matches;
  let visible = true;
  let width = 0, height = 0, angle = -0.63, tilt = 0.43;
  let points = [], scene = 'room', frame = 0, lastTime = 0;
  let drag = null;
  let seed = 7;
  const colors = {
    floor: [150, 155, 133], wall: [150, 163, 150], sofa: [171, 153, 117],
    cushion: [187, 171, 132], table: [115, 140, 137], plant: [92, 123, 96],
    pot: [191, 132, 96], accent: [223, 118, 70], object: [147, 163, 137],
  };
  function random() { seed = (seed * 16807) % 2147483647; return (seed - 1) / 2147483646; }
  function add(x, y, z, color, size = 1) {
    points.push({ x: x + (random() - .5) * .027, y: y + (random() - .5) * .02, z: z + (random() - .5) * .027, color, size });
  }
  function plane(origin, u, v, countU, countV, color, dropout = .1) {
    for (let i = 0; i <= countU; i++) for (let j = 0; j <= countV; j++) {
      if (random() < dropout) continue;
      add(origin[0] + u[0] * i / countU + v[0] * j / countV,
        origin[1] + u[1] * i / countU + v[1] * j / countV,
        origin[2] + u[2] * i / countU + v[2] * j / countV, color);
    }
  }
  function box(x, y, z, w, h, d, color, spacing = .075) {
    const nx = Math.ceil(w / spacing), ny = Math.ceil(h / spacing), nz = Math.ceil(d / spacing);
    plane([x, y + h, z], [w, 0, 0], [0, 0, d], nx, nz, color);
    plane([x, y, z + d], [w, 0, 0], [0, h, 0], nx, ny, color);
    plane([x + w, y, z], [0, 0, d], [0, h, 0], nz, ny, color);
    plane([x, y, z], [w, 0, 0], [0, h, 0], nx, ny, color);
  }
  function cylinder(x, y, z, r, h, color, count = 650) {
    for (let i = 0; i < count; i++) {
      const t = random() * Math.PI * 2;
      const level = random();
      const radius = r * (.8 + level * .2);
      add(x + Math.cos(t) * radius, y + h * level, z + Math.sin(t) * radius, color);
    }
  }
  function makeRoom() {
    plane([-2.3, 0, -1.7], [4.6, 0, 0], [0, 0, 3.4], 72, 52, colors.floor, .34);
    // Rear wall is split around a window, giving the scan a recognizable silhouette.
    plane([-2.3, 0, -1.7], [4.6, 0, 0], [0, .8, 0], 72, 12, colors.wall, .3);
    plane([-2.3, .8, -1.7], [1.15, 0, 0], [0, 1.6, 0], 18, 24, colors.wall, .3);
    plane([.65, .8, -1.7], [1.65, 0, 0], [0, 1.6, 0], 26, 24, colors.wall, .3);
    plane([-1.15, 2.05, -1.7], [1.8, 0, 0], [0, .35, 0], 28, 6, colors.wall, .3);
    plane([-2.3, 0, -1.7], [0, 0, 3.4], [0, 2.4, 0], 50, 36, colors.wall, .57);
    // Sofa, upholstered back and arms, with a break between the seat cushions.
    box(-1.7, .16, -.95, 2.3, .37, 1.0, colors.sofa);
    box(-1.7, .53, -1, 2.3, .57, .18, colors.sofa);
    box(-1.77, .35, -.93, .2, .43, 1.02, colors.sofa);
    box(.47, .35, -.93, .2, .43, 1.02, colors.sofa);
    box(-1.5, .54, -.76, .91, .13, .73, colors.cushion);
    box(-.51, .54, -.76, .91, .13, .73, colors.cushion);
    box(-.1, .4, .65, 1.45, .1, .72, colors.table);
    for (const [x, z] of [[-.02, .72], [1.2, .72], [-.02, 1.2], [1.2, 1.2]]) box(x, 0, z, .055, .4, .055, colors.table, .05);
    cylinder(.65, .5, 1, .13, .09, colors.pot, 65);
    cylinder(1.52, 0, -.95, .23, .42, colors.pot, 250);
    for (let i = 0; i < 650; i++) {
      const t = random() * Math.PI * 2;
      const radius = random() * .5;
      const y = .6 + random() * 1.05;
      add(1.52 + Math.cos(t) * radius * (1.8 - y), y, -.95 + Math.sin(t) * radius, colors.plant);
    }
    // A low side cabinet adds a second geometric mass.
    box(-2, 0, .65, .6, .65, .7, colors.table);
    cylinder(-1.7, .65, .98, .12, .3, colors.pot, 130);
  }
  function makeObject() {
    // An orbitable sculptural vessel, sampled from a surface of revolution.
    for (let i = 0; i < 6400; i++) {
      const y = random() * 2.7;
      const t = random() * Math.PI * 2;
      const radius = .5 + Math.sin(y / 2.7 * Math.PI) * .47 - Math.exp(-((y - 2.25) ** 2) * 12) * .38;
      add(Math.cos(t) * radius, y - .1, Math.sin(t) * radius, i % 6 === 0 ? colors.accent : colors.object, 1.1);
    }
  }
  function build(next) {
    scene = next;
    seed = 7;
    points = [];
    if (next === 'object') makeObject(); else makeRoom();
    angle = next === 'object' ? -.5 : -.63;
    tilt = .43;
    const labels = {
      room: ['Living room', 'LiDAR point cloud', 'ROOM GEOMETRY / CLASSIFIED SURFACES'],
      object: ['Sculptural vase', 'Object surface study', 'OBJECT GEOMETRY / SURFACE SAMPLES'],
      cloud: ['Spatial dataset', 'Height-colored points', 'POINT CLOUD / HEIGHT CLASSIFICATION'],
    };
    const [name, subtitle, meta] = labels[next];
    const label = document.querySelector('#scene-label');
    const sub = document.createElement('b'); sub.textContent = subtitle;
    label.replaceChildren(name, document.createElement('br'), sub);
    document.querySelector('#scene-meta').textContent = meta;
    canvas.setAttribute('aria-label', `Interactive 3D illustration: ${name}. Drag to rotate, or use the rotate buttons below.`);
    for (const tab of document.querySelectorAll('[data-scene]')) {
      const active = tab.dataset.scene === next;
      tab.classList.toggle('active', active);
      tab.setAttribute('aria-pressed', String(active));
    }
    requestDraw();
  }
  function project(x, y, z) {
    const rx = x * Math.cos(angle) - z * Math.sin(angle);
    const rz = x * Math.sin(angle) + z * Math.cos(angle);
    const ry = (y - 1) * Math.cos(tilt) - rz * Math.sin(tilt);
    const depth = rz * Math.cos(tilt) + (y - 1) * Math.sin(tilt);
    const scale = Math.min(width / 6.2, height / 4.8);
    return { x: width / 2 + rx * scale, y: height * .5 - ry * scale, depth };
  }
  function draw() {
    if (!width || !height) return;
    ctx.clearRect(0, 0, width, height);
    ctx.strokeStyle = '#dfe1d6'; ctx.lineWidth = .55;
    // Ground grid anchors the scene without relying on a large background asset.
    for (let step = -3; step <= 3; step += .5) {
      for (const line of [[[step, -.06, -2.3], [step, -.06, 2.3]], [[-3, -.06, step], [3, -.06, step]]]) {
        const a = project(...line[0]), b = project(...line[1]);
        ctx.beginPath(); ctx.moveTo(a.x, a.y); ctx.lineTo(b.x, b.y); ctx.stroke();
      }
    }
    const projected = points.map(point => ({ ...project(point.x, point.y, point.z), point }));
    projected.sort((a, b) => a.depth - b.depth);
    for (const { x, y, point } of projected) {
      const color = scene === 'cloud' ? (point.y < .35 ? colors.table : point.y > 1.3 ? colors.accent : colors.plant) : point.color;
      ctx.fillStyle = `rgba(${color.join(',')},${scene === 'cloud' ? .8 : .78})`;
      const size = Math.max(.7, width / 540) * point.size;
      ctx.fillRect(x, y, size, size);
    }
    // Lightweight geometric frame accents help convey the capture volume.
    ctx.strokeStyle = '#d6b098'; ctx.lineWidth = .7;
    const corner = project(-2.3, 0, 1.7);
    ctx.beginPath(); ctx.moveTo(corner.x - 14, corner.y - 7); ctx.lineTo(corner.x, corner.y); ctx.lineTo(corner.x + 14, corner.y - 7); ctx.stroke();
  }
  function tick(time) {
    frame = 0;
    if (!paused && !drag && visible && !document.hidden) {
      const delta = lastTime ? Math.min(time - lastTime, 50) : 16;
      angle += delta * .000035;
    }
    lastTime = time;
    draw();
    if (!paused && visible && !document.hidden) frame = requestAnimationFrame(tick);
  }
  function requestDraw() {
    if (!frame && visible && !document.hidden) frame = requestAnimationFrame(tick);
  }
  const pauseButton = document.querySelector('#pause-scene');
  function updatePause() {
    pauseButton.textContent = paused ? '▷' : 'Ⅱ';
    pauseButton.setAttribute('aria-pressed', String(paused));
    pauseButton.setAttribute('aria-label', paused ? 'Resume automatic rotation' : 'Pause automatic rotation');
    lastTime = 0;
    requestDraw();
  }
  pauseButton.addEventListener('click', () => { paused = !paused; updatePause(); });
  motion.addEventListener('change', () => { paused = motion.matches; updatePause(); });
  document.querySelector('#rotate-left').addEventListener('click', () => { angle -= .22; requestDraw(); });
  document.querySelector('#rotate-right').addEventListener('click', () => { angle += .22; requestDraw(); });
  for (const tab of document.querySelectorAll('[data-scene]')) tab.addEventListener('click', () => build(tab.dataset.scene));
  canvas.addEventListener('pointerdown', event => {
    if (event.button !== 0) return;
    drag = { x: event.clientX, y: event.clientY };
    canvas.setPointerCapture(event.pointerId);
  });
  canvas.addEventListener('pointermove', event => {
    if (!drag) return;
    angle += (event.clientX - drag.x) * .008;
    tilt = Math.max(.15, Math.min(.85, tilt + (event.clientY - drag.y) * .003));
    drag = { x: event.clientX, y: event.clientY };
    requestDraw();
  });
  function endDrag() { drag = null; }
  canvas.addEventListener('pointerup', endDrag);
  canvas.addEventListener('pointercancel', endDrag);
  canvas.addEventListener('lostpointercapture', endDrag);
  new ResizeObserver(entries => {
    const rect = entries[0].contentRect;
    width = rect.width; height = rect.height;
    const dpr = Math.min(devicePixelRatio || 1, 2);
    canvas.width = Math.round(width * dpr); canvas.height = Math.round(height * dpr);
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    requestDraw();
  }).observe(canvas);
  new IntersectionObserver(entries => { visible = entries[0].isIntersecting; lastTime = 0; requestDraw(); }).observe(canvas);
  document.addEventListener('visibilitychange', () => { lastTime = 0; requestDraw(); });
  build('room');
  updatePause();
}
