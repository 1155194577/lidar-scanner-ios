const THREE = "https://cdn.jsdelivr.net/npm/three@0.187.0";

export function viewerPage(id, formats) {
  const file = format => `/f/${id}/model.${format}`;
  const quickLook = formats.includes("usdz") ? `
      <a id="quick-look" rel="ar" href="${file("usdz")}" hidden><img alt="View in AR"
        src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='104' height='28'%3E%3Ctext x='52' y='19' fill='white' font-family='system-ui' font-size='14' text-anchor='middle'%3EView in AR%3C/text%3E%3C/svg%3E"></a>` : "";
  const download = formats.map(format => `<a href="${file(format)}" data-format="${format}" download>Download ${format.toUpperCase()}</a>`).join("\n");
  return new Response(`<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Shared LiDAR Scan</title>
  <style>
    * { box-sizing: border-box; }
    body { margin: 0; background: #0f172a; color: #f8fafc; font: 1rem system-ui, sans-serif; }
    main { max-width: 72rem; margin: auto; padding: 1rem; }
    h1 { font-size: 1.5rem; margin: 0 0 .5rem; }
    #stage { position: relative; background: #1e293b; border-radius: .75rem; height: clamp(15rem, 68dvh, 52rem); overflow: hidden; }
    canvas { display: block; touch-action: none; }
    #status { position: absolute; inset: 0; margin: 0; display: grid; place-content: center; text-align: center; padding: 1rem; pointer-events: none; }
    #status[hidden], a[hidden] { display: none; }
    .actions { display: flex; flex-wrap: wrap; gap: .5rem; }
    a { display: inline-flex; min-height: 2.75rem; align-items: center; padding: .5rem .75rem; border-radius: .5rem; color: inherit; background: #334155; }
    #quick-look { padding: .25rem; background: #1d4ed8; }
    p { color: #cbd5e1; }
  </style>
  <script type="importmap">{"imports":{"three":"${THREE}/build/three.module.js","three/addons/":"${THREE}/examples/jsm/"}}</script>
  <script type="module" src="/viewer.mjs"></script>
</head>
<body>
  <main>
    <h1>Shared LiDAR Scan</h1>
    <div id="stage" aria-label="3D model"><p id="status" role="status">Loading model…</p></div>
    <p>Drag to rotate. Pinch or scroll to zoom.</p>
    <div class="actions">${quickLook}${download}</div>
    <noscript>Enable JavaScript to view the model in your browser, or download it above.</noscript>
  </main>
</body>
</html>`, {
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "no-store",
      "Referrer-Policy": "no-referrer",
      "X-Content-Type-Options": "nosniff",
      "Content-Security-Policy": "default-src 'none'; script-src 'self' https://cdn.jsdelivr.net 'sha256-/neONZNSzp6tDn0DeJDcFsXd9UFJ1+WL9YDmzBCOsTE='; style-src 'unsafe-inline'; connect-src 'self' blob: data:; img-src 'self' blob: data:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'",
    },
  });
}

export const viewerScript = `
const quickLook = document.querySelector("#quick-look");
if (quickLook?.relList.supports("ar")) quickLook.hidden = false;

const status = document.querySelector("#status");
const stage = document.querySelector("#stage");
const sources = Object.fromEntries(
  [...document.querySelectorAll("[data-format]")].map(link => [link.dataset.format, link.href]));

async function loadModel(THREE) {
  for (const format of ["glb", "usdz", "obj", "stl"]) {
    if (!sources[format]) continue;
    try {
      switch (format) {
        case "glb": {
          const { GLTFLoader } = await import("three/addons/loaders/GLTFLoader.js");
          return (await new GLTFLoader().loadAsync(sources.glb)).scene;
        }
        case "usdz": {
          const { USDLoader } = await import("three/addons/loaders/USDLoader.js");
          return await new USDLoader().loadAsync(sources.usdz);
        }
        case "obj": {
          const { OBJLoader } = await import("three/addons/loaders/OBJLoader.js");
          return await new OBJLoader().loadAsync(sources.obj);
        }
        case "stl": {
          const { STLLoader } = await import("three/addons/loaders/STLLoader.js");
          const geometry = await new STLLoader().loadAsync(sources.stl);
          const mesh = new THREE.Mesh(geometry, new THREE.MeshStandardMaterial({
            color: 0x8ed4fa, side: THREE.DoubleSide,
          }));
          mesh.rotation.x = -Math.PI / 2;
          return mesh;
        }
      }
    } catch (error) {
      console.warn("Could not read " + format + " model", error);
    }
  }
  throw new Error("No supported model could be loaded");
}

async function render() {
  const [THREE, { OrbitControls }] = await Promise.all([
    import("three"), import("three/addons/controls/OrbitControls.js"),
  ]);
  const model = await loadModel(THREE);
  const bounds = new THREE.Box3().setFromObject(model);
  const size = bounds.getSize(new THREE.Vector3()).length();
  if (!(size > 0 && Number.isFinite(size))) throw new Error("Empty model");
  const group = new THREE.Group();
  model.position.sub(bounds.getCenter(new THREE.Vector3()));
  group.add(model);
  group.scale.setScalar(2 / size);
  const scene = new THREE.Scene();
  scene.add(group, new THREE.HemisphereLight(0xf8fafc, 0x64748b, 2));
  const key = new THREE.DirectionalLight(0xffffff, 3);
  key.position.set(3, 5, 4);
  scene.add(key);
  const renderer = new THREE.WebGLRenderer({ antialias: true, alpha: true });
  renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
  stage.prepend(renderer.domElement);
  const camera = new THREE.PerspectiveCamera(45, 1, 0.01, 100);
  camera.position.set(2.4, 1.6, 2.4);
  const controls = new OrbitControls(camera, renderer.domElement);
  controls.minDistance = 0.2;
  controls.maxDistance = 12;
  controls.enablePan = false;
  function draw() { renderer.render(scene, camera); }
  function resize() {
    camera.aspect = stage.clientWidth / stage.clientHeight;
    camera.fov = THREE.MathUtils.radToDeg(2 * Math.atan(Math.tan(Math.PI / 8) / Math.min(1, camera.aspect)));
    camera.updateProjectionMatrix();
    renderer.setSize(stage.clientWidth, stage.clientHeight);
    draw();
  }
  controls.addEventListener("change", draw);
  new ResizeObserver(resize).observe(stage);
  resize();
  status.hidden = true;
}

render().catch(error => {
  status.textContent = "Couldn't display this model. You can still download it below.";
  console.error(error);
});
`;
