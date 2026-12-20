// Lazy-loaded Three.js scroll-driven 3D lighting showcase.
// Self-hosted vendor bundle keeps strict `script-src 'self'` CSP intact.
import {
  ACESFilmicToneMapping,
  AmbientLight,
  Color,
  DirectionalLight,
  EdgesGeometry,
  FogExp2,
  HemisphereLight,
  LineBasicMaterial,
  LineSegments,
  MathUtils,
  PCFSoftShadowMap,
  PerspectiveCamera,
  PointLight,
  SRGBColorSpace,
  Scene,
  SpotLight,
  Vector3,
  WebGLRenderer,
  GLTFLoader,
  OrbitControls,
} from './vendor/three-showcase.js';

const BEATS = [
  {
    slug: 'SC. 01 — ROOMPLAN CAPTURE · DAYLIGHT',
    theme: 'daylight',
    camPos: [3.85, 2.32, 3.8],
    camTarget: [-0.25, 0.72, -0.35],
    fov: 40,
    sunAz: 128,
    sunEl: 38,
    sunIntensity: 2.9,
    sunColor: 0xfff5e4,
    hemiIntensity: 1.05,
    hemiSky: 0xeaf1f8,
    hemiGround: 0xd5ccc0,
    ambientIntensity: 0.25,
    bgColor: 0xeeefe9,
    shadeClose: 0.03,
    studioIntensity: 0.0,
    lampIntensity: 0.15,
    lampEmissive: 0.12,
  },
  {
    slug: 'SC. 02 — SUN-ANGLE STUDY · GOLDEN HOUR',
    theme: 'daylight',
    camPos: [2.42, 1.36, 2.92],
    camTarget: [-0.55, 0.62, -0.78],
    fov: 38,
    sunAz: 168,
    sunEl: 19,
    sunIntensity: 3.35,
    sunColor: 0xffb76b,
    hemiIntensity: 0.62,
    hemiSky: 0xf4dac0,
    hemiGround: 0x99836d,
    ambientIntensity: 0.14,
    bgColor: 0xe9e1d5,
    shadeClose: 0.03,
    studioIntensity: 0.0,
    lampIntensity: 0.45,
    lampEmissive: 0.38,
  },
  {
    slug: 'SC. 03 — BLACKOUT STUDIO · CONTROLLED LIGHTING',
    theme: 'blackout',
    camPos: [-0.32, 1.54, 3.32],
    camTarget: [-0.55, 0.78, -0.52],
    fov: 39,
    sunAz: 175,
    sunEl: 14,
    sunIntensity: 0.0,
    sunColor: 0xff9b4a,
    hemiIntensity: 0.14,
    hemiSky: 0x1b2421,
    hemiGround: 0x0d1110,
    ambientIntensity: 0.05,
    bgColor: 0x111513,
    shadeClose: 1.0,
    studioIntensity: 1.0,
    lampIntensity: 4.5,
    lampEmissive: 2.4,
  },
  {
    slug: 'SC. 04 — FREE 3D ORBIT · INTERACTIVE',
    theme: 'daylight',
    camPos: [3.35, 2.18, 3.55],
    camTarget: [-0.15, 0.75, -0.25],
    fov: 42,
    sunAz: 138,
    sunEl: 34,
    sunIntensity: 2.85,
    sunColor: 0xfff3df,
    hemiIntensity: 0.98,
    hemiSky: 0xeaf0f6,
    hemiGround: 0xd0c7b9,
    ambientIntensity: 0.22,
    bgColor: 0xeeefe9,
    shadeClose: 0.03,
    studioIntensity: 0.0,
    lampIntensity: 0.25,
    lampEmissive: 0.18,
  },
];

const ORBIT_PRESETS = {
  angle: { pos: [3.35, 2.18, 3.55], target: [-0.15, 0.75, -0.25] },
  top: { pos: [0.05, 6.2, 1.35], target: [-0.15, 0.45, -0.25] },
  eye: { pos: [2.1, 1.48, 2.2], target: [-0.8, 0.92, -0.9] },
};

const LIGHT_PRESETS = {
  daylight: BEATS[0],
  golden: BEATS[1],
  blackout: BEATS[2],
};

function lerpColor(out, hexA, hexB, alpha) {
  const cA = new Color(hexA);
  const cB = new Color(hexB);
  return out.copy(cA).lerp(cB, alpha);
}

function sunDirection(azDeg, elDeg, radius = 11) {
  // Clamp azimuth to [70°, 172°] so cos(az) sweeps monotonically across the -Z window wall with sin(az) > 0.
  const az = MathUtils.degToRad(MathUtils.clamp(azDeg, 70, 172));
  const el = MathUtils.degToRad(elDeg);
  const horiz = Math.cos(el) * radius;
  return new Vector3(
    Math.cos(az) * horiz,
    Math.sin(el) * radius,
    -Math.sin(az) * horiz - 2.2,
  );
}

export async function mountShowcase(section) {
  const stage = section.querySelector('.showcase-stage');
  const canvas = section.querySelector('#showcase-canvas');
  const slugEl = section.querySelector('#showcase-slug');
  const telemetryEl = section.querySelector('#showcase-telemetry');
  const fallbackEl = section.querySelector('#showcase-fallback');
  const orbitToggleBtn = section.querySelector('#showcase-orbit-toggle');
  const unlockBtn = section.querySelector('#showcase-unlock-btn');
  const exitBtn = section.querySelector('#showcase-exit-orbit');
  const sunSlider = section.querySelector('#showcase-sun-slider');
  const sunValueEl = section.querySelector('#showcase-sun-value');
  const sunControlWrap = section.querySelector('.dock-sun');
  const meshToggleBtn = section.querySelector('#showcase-mesh-toggle');
  const dockEl = section.querySelector('.showcase-dock');
  const railEl = section.querySelector('.showcase-rail');
  const beatsEl = section.querySelector('.showcase-beats');
  const railButtons = [...section.querySelectorAll('[data-jump-beat]')];
  const beatCards = [...section.querySelectorAll('[data-beat]')];
  const lightButtons = [...section.querySelectorAll('[data-light-preset]')];
  const viewButtons = [...section.querySelectorAll('[data-view-preset]')];

  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
  const posterMode = new URLSearchParams(location.search).get('poster') === '1';
  if (posterMode) section.classList.add('is-poster-capture');

  function showFallback(reason) {
    stage.classList.add('is-fallback');
    for (const btn of [orbitToggleBtn, unlockBtn]) {
      if (!btn) continue;
      btn.disabled = true;
      btn.hidden = true;
    }
    if (fallbackEl) {
      fallbackEl.hidden = false;
      fallbackEl.textContent = reason;
    }
  }

  let renderer;
  try {
    renderer = new WebGLRenderer({
      canvas,
      antialias: true,
      alpha: false,
      powerPreference: 'high-performance',
    });
  } catch {
    showFallback('Showing static 3D render — WebGL is unavailable on this device.');
    return null;
  }

  renderer.outputColorSpace = SRGBColorSpace;
  renderer.toneMapping = ACESFilmicToneMapping;
  renderer.toneMappingExposure = 1.05;
  renderer.shadowMap.enabled = true;
  renderer.shadowMap.type = PCFSoftShadowMap;
  renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));

  const scene = new Scene();
  const bgColor = new Color(BEATS[0].bgColor);
  scene.background = bgColor;
  const fog = new FogExp2(BEATS[0].bgColor, 0.022);
  scene.fog = fog;

  const camera = new PerspectiveCamera(40, 16 / 9, 0.1, 45);
  camera.position.set(...BEATS[0].camPos);

  const controls = new OrbitControls(camera, canvas);
  controls.enableDamping = true;
  controls.dampingFactor = 0.08;
  controls.maxPolarAngle = Math.PI * 0.495;
  controls.minPolarAngle = 0.14;
  controls.minDistance = 1.8;
  controls.maxDistance = 10.5;
  controls.target.set(...BEATS[0].camTarget);
  controls.enabled = false;

  // Lighting rig
  const ambientLight = new AmbientLight(0xffffff, BEATS[0].ambientIntensity);
  scene.add(ambientLight);

  const hemiLight = new HemisphereLight(BEATS[0].hemiSky, BEATS[0].hemiGround, BEATS[0].hemiIntensity);
  scene.add(hemiLight);

  const sunLight = new DirectionalLight(BEATS[0].sunColor, BEATS[0].sunIntensity);
  sunLight.castShadow = true;
  sunLight.shadow.mapSize.set(2048, 2048);
  sunLight.shadow.camera.near = 1;
  sunLight.shadow.camera.far = 26;
  sunLight.shadow.camera.left = -5.5;
  sunLight.shadow.camera.right = 5.5;
  sunLight.shadow.camera.top = 5.5;
  sunLight.shadow.camera.bottom = -4.5;
  sunLight.shadow.bias = -0.0005;
  sunLight.shadow.normalBias = 0.02;
  scene.add(sunLight);
  scene.add(sunLight.target);
  sunLight.target.position.set(-0.2, 0.4, 0.2);

  // 3-point blackout studio rig
  const keySpot = new SpotLight(0xffd7ad, 0, 14, Math.PI * 0.28, 0.52, 1.35);
  keySpot.position.set(1.2, 2.72, 1.25);
  keySpot.target.position.set(-0.35, 0.55, -0.35);
  keySpot.castShadow = true;
  keySpot.shadow.mapSize.set(1024, 1024);
  keySpot.shadow.bias = -0.0005;
  scene.add(keySpot);
  scene.add(keySpot.target);

  const rimSpot = new SpotLight(0x7ac3d8, 0, 12, Math.PI * 0.34, 0.65, 1.4);
  rimSpot.position.set(-1.55, 2.72, -0.35);
  rimSpot.target.position.set(0.35, 0.65, 0.3);
  scene.add(rimSpot);
  scene.add(rimSpot.target);

  const lampLight = new PointLight(0xff9c4a, BEATS[0].lampIntensity, 6.5, 1.6);
  lampLight.position.set(-2.78, 1.15, 0.28);
  scene.add(lampLight);

  let blackoutShadeMesh = null;
  let shadeTopY = 2.625;
  let lampShadeMat = null;
  const edgeOverlays = [];
  let wireframeEnabled = false;

  // Load compressed GLB room scan
  const loader = new GLTFLoader();
  try {
    const gltf = await loader.loadAsync('/models/room-showcase.glb');
    const root = gltf.scene;
    root.traverse(obj => {
      if (!obj.isMesh) return;
      obj.castShadow = obj.name !== 'Floor' && obj.name !== 'Rug';
      obj.receiveShadow = true;

      if (obj.name === 'BlackoutShade') {
        blackoutShadeMesh = obj;
        obj.geometry.computeBoundingBox();
        shadeTopY = obj.geometry.boundingBox.max.y;
      }
      if (obj.name === 'LampShade' && obj.material) {
        lampShadeMat = obj.material;
        lampShadeMat.emissive = new Color(0xffb56b);
      }

      // Prepare crisp classified mesh edge overlay for Free 3D Orbit inspection
      const edges = new EdgesGeometry(obj.geometry, 28);
      const lineMat = new LineBasicMaterial({
        color: obj.name === 'Vase' || obj.name === 'AccentPillow' ? 0xf16b3c : 0x6b8371,
        transparent: true,
        opacity: 0.42,
      });
      const wire = new LineSegments(edges, lineMat);
      wire.visible = false;
      obj.add(wire);
      edgeOverlays.push(wire);
    });
    scene.add(root);
  } catch {
    showFallback('Showing static 3D render — unable to load 3D model.');
    renderer.dispose();
    return null;
  }

  // State
  let inViewport = true;
  let orbiting = false;
  let manualLight = 'daylight';
  let manualSunAz = BEATS[0].sunAz;
  let targetProgress = 0;
  let currentProgress = 0;
  let activeBeatIndex = 0;
  let rafId = 0;
  let lastFrameTime = 0;
  let needsRender = true;
  let cameraTween = null;

  const tmpPos = new Vector3();
  const tmpTarget = new Vector3();
  const tmpColor = new Color();

  function applyBlackoutShade(closeFactor) {
    if (!blackoutShadeMesh) return;
    const s = MathUtils.clamp(closeFactor, 0.02, 1);
    blackoutShadeMesh.scale.set(1, s, 1);
    blackoutShadeMesh.position.y = shadeTopY * (1 - s);
    blackoutShadeMesh.visible = s > 0.04;
  }

  function applyLightingState(state, customSunAz = null) {
    const az = customSunAz !== null ? customSunAz : state.sunAz;
    const el = customSunAz !== null
      ? MathUtils.clamp(42 - Math.abs(az - 128) * 0.28, 15, 44)
      : state.sunEl;

    const dir = sunDirection(az, el);
    sunLight.position.copy(dir);
    sunLight.intensity = state.sunIntensity;
    sunLight.color.copy(state.sunColorObj);

    hemiLight.intensity = state.hemiIntensity;
    hemiLight.color.copy(state.hemiSkyObj);
    hemiLight.groundColor.copy(state.hemiGroundObj);
    ambientLight.intensity = state.ambientIntensity;

    scene.background.copy(state.bgColorObj);
    fog.color.copy(state.bgColorObj);
    fog.density = state.studioIntensity > 0.5 ? 0.042 : 0.018;

    applyBlackoutShade(state.shadeClose);

    keySpot.intensity = state.studioIntensity * 18;
    rimSpot.intensity = state.studioIntensity * 12;
    lampLight.intensity = state.lampIntensity;
    if (lampShadeMat) lampShadeMat.emissiveIntensity = state.lampEmissive;

    const isDark = state.studioIntensity > 0.45;
    section.dataset.theme = isDark ? 'blackout' : 'daylight';

    if (telemetryEl) {
      if (orbiting) {
        telemetryEl.textContent = isDark
          ? 'FREE ORBIT · BLACKOUT STUDIO'
          : `FREE ORBIT · SUN AZ ${Math.round(az)}° · EL ${Math.round(el)}°`;
      } else if (isDark) {
        telemetryEl.textContent = 'BLACKOUT · 3-POINT STUDIO RIG';
      } else {
        telemetryEl.textContent = `SUN AZ ${Math.round(az)}° · EL ${Math.round(el)}°`;
      }
    }
  }

  function sampleBeatState(progress) {
    const clamped = MathUtils.clamp(progress, 0, BEATS.length - 1);
    const i0 = Math.floor(clamped);
    const i1 = Math.min(BEATS.length - 1, i0 + 1);
    const raw = clamped - i0;
    // Smoothstep for natural ease-in-out between scroll beats
    const a = raw * raw * (3 - 2 * raw);
    const b0 = BEATS[i0];
    const b1 = BEATS[i1];

    return {
      camPos: [
        MathUtils.lerp(b0.camPos[0], b1.camPos[0], a),
        MathUtils.lerp(b0.camPos[1], b1.camPos[1], a),
        MathUtils.lerp(b0.camPos[2], b1.camPos[2], a),
      ],
      camTarget: [
        MathUtils.lerp(b0.camTarget[0], b1.camTarget[0], a),
        MathUtils.lerp(b0.camTarget[1], b1.camTarget[1], a),
        MathUtils.lerp(b0.camTarget[2], b1.camTarget[2], a),
      ],
      fov: MathUtils.lerp(b0.fov, b1.fov, a),
      sunAz: MathUtils.lerp(b0.sunAz, b1.sunAz, a),
      sunEl: MathUtils.lerp(b0.sunEl, b1.sunEl, a),
      sunIntensity: MathUtils.lerp(b0.sunIntensity, b1.sunIntensity, a),
      sunColorObj: lerpColor(tmpColor.clone(), b0.sunColor, b1.sunColor, a),
      hemiIntensity: MathUtils.lerp(b0.hemiIntensity, b1.hemiIntensity, a),
      hemiSkyObj: lerpColor(new Color(), b0.hemiSky, b1.hemiSky, a),
      hemiGroundObj: lerpColor(new Color(), b0.hemiGround, b1.hemiGround, a),
      ambientIntensity: MathUtils.lerp(b0.ambientIntensity, b1.ambientIntensity, a),
      bgColorObj: lerpColor(new Color(), b0.bgColor, b1.bgColor, a),
      shadeClose: MathUtils.lerp(b0.shadeClose, b1.shadeClose, a),
      studioIntensity: MathUtils.lerp(b0.studioIntensity, b1.studioIntensity, a),
      lampIntensity: MathUtils.lerp(b0.lampIntensity, b1.lampIntensity, a),
      lampEmissive: MathUtils.lerp(b0.lampEmissive, b1.lampEmissive, a),
    };
  }

  function applyManualLight() {
    const preset = LIGHT_PRESETS[manualLight] || BEATS[0];
    const state = {
      ...preset,
      sunColorObj: new Color(preset.sunColor),
      hemiSkyObj: new Color(preset.hemiSky),
      hemiGroundObj: new Color(preset.hemiGround),
      bgColorObj: new Color(preset.bgColor),
    };
    const useSlider = manualLight !== 'blackout';
    if (sunControlWrap) sunControlWrap.classList.toggle('is-disabled', !useSlider);
    if (sunSlider) sunSlider.disabled = !useSlider;
    applyLightingState(state, useSlider ? manualSunAz : null);
    for (const btn of lightButtons) {
      const active = btn.dataset.lightPreset === manualLight;
      btn.classList.toggle('active', active);
      btn.setAttribute('aria-pressed', String(active));
    }
    needsRender = true;
    schedule();
  }

  function updateBeatIndicators(index) {
    if (activeBeatIndex === index && slugEl?.textContent) return;
    activeBeatIndex = index;
    if (slugEl && !orbiting) slugEl.textContent = BEATS[index].slug;
    for (const btn of railButtons) {
      const active = Number(btn.dataset.jumpBeat) === index;
      btn.classList.toggle('active', active);
      btn.setAttribute('aria-current', active ? 'step' : 'false');
    }
    for (const card of beatCards) {
      card.classList.toggle('is-active', Number(card.dataset.beat) === index);
    }
  }

  function computeScrollProgress() {
    if (posterMode) return 0;
    const rect = section.getBoundingClientRect();
    const scrollable = Math.max(1, section.offsetHeight - window.innerHeight);
    const scrolled = MathUtils.clamp(-rect.top, 0, scrollable);
    return (scrolled / scrollable) * (BEATS.length - 1);
  }

  function setOrbitMode(enabled, { restoreFocus = true } = {}) {
    if (orbiting === enabled) return;
    const activeEl = document.activeElement;
    const focusInBeatsOrRail = Boolean(activeEl && (beatsEl?.contains(activeEl) || railEl?.contains(activeEl)));
    const focusInDock = Boolean(activeEl && dockEl?.contains(activeEl));
    orbiting = enabled;
    controls.enabled = enabled;
    stage.classList.toggle('is-orbiting', enabled);
    section.classList.toggle('is-orbiting', enabled);
    if (dockEl) dockEl.inert = !enabled;
    if (railEl) railEl.inert = enabled;
    if (beatsEl) beatsEl.inert = enabled;
    if (enabled) {
      const stageRect = stage.getBoundingClientRect();
      if (stageRect.top > 2 || stageRect.bottom < window.innerHeight - 2) {
        window.scrollTo({ top: window.scrollY + stageRect.top, behavior: 'instant' });
      }
    }
    if (restoreFocus && enabled && focusInBeatsOrRail) (lightButtons[0] || exitBtn || orbitToggleBtn)?.focus({ preventScroll: true });
    if (restoreFocus && !enabled && focusInDock) {
      const toggleRect = orbitToggleBtn?.getBoundingClientRect();
      const toggleVisible = Boolean(toggleRect && toggleRect.top >= 0 && toggleRect.bottom <= window.innerHeight);
      const exitTarget = toggleVisible ? orbitToggleBtn : (unlockBtn || orbitToggleBtn);
      exitTarget?.focus({ preventScroll: true });
    }
    if (orbitToggleBtn) {
      orbitToggleBtn.textContent = enabled ? 'Exit orbit ×' : 'Explore 3D ↗';
      orbitToggleBtn.setAttribute('aria-pressed', String(enabled));
    }
    if (enabled) {
      if (slugEl) slugEl.textContent = 'FREE 3D ORBIT · DRAG TO ROTATE · SCROLL TO ZOOM';
      // Pick the closest light preset to the current beat
      manualLight = activeBeatIndex === 2 ? 'blackout' : activeBeatIndex === 1 ? 'golden' : 'daylight';
      manualSunAz = Math.round(BEATS[activeBeatIndex].sunAz);
      if (sunSlider) sunSlider.value = String(manualSunAz);
      if (sunValueEl) sunValueEl.textContent = `${manualSunAz}°`;
      applyManualLight();
      controls.update();
    } else {
      cameraTween = null;
      if (slugEl) slugEl.textContent = BEATS[activeBeatIndex].slug;
      targetProgress = computeScrollProgress();
      needsRender = true;
    }
    schedule();
  }

  function setViewPreset(name) {
    const preset = ORBIT_PRESETS[name];
    if (!preset) return;
    if (!orbiting) setOrbitMode(true);
    if (reducedMotion.matches) {
      camera.position.set(...preset.pos);
      controls.target.set(...preset.target);
      controls.update();
      needsRender = true;
      schedule();
      return;
    }
    cameraTween = {
      startPos: camera.position.clone(),
      endPos: new Vector3(...preset.pos),
      startTarget: controls.target.clone(),
      endTarget: new Vector3(...preset.target),
      progress: 0,
    };
    needsRender = true;
    schedule();
  }

  function resize() {
    const rect = stage.getBoundingClientRect();
    const w = Math.max(1, Math.round(rect.width));
    const h = Math.max(1, Math.round(rect.height));
    renderer.setSize(w, h, false);
    camera.aspect = w / h;
    // Slightly widen FOV on narrow portrait viewports so the full room fits comfortably
    const portraitBoost = w < h ? 12 : 0;
    camera.fov = (orbiting ? 42 : BEATS[activeBeatIndex].fov) + portraitBoost;
    camera.updateProjectionMatrix();
    needsRender = true;
    schedule();
  }

  function renderFrame(now = performance.now()) {
    rafId = 0;
    if (document.hidden || (!inViewport && !posterMode)) {
      lastFrameTime = 0;
      return;
    }

    const dt = lastFrameTime ? Math.min((now - lastFrameTime) / 1000, 0.1) : 0.016;
    lastFrameTime = now;
    let keepGoing = false;

    if (!orbiting) {
      const diff = targetProgress - currentProgress;
      if (reducedMotion.matches || Math.abs(diff) < 0.001) {
        currentProgress = targetProgress;
      } else {
        currentProgress += diff * (1 - Math.exp(-dt * 10));
        keepGoing = true;
      }
      const state = sampleBeatState(currentProgress);
      const portraitBoost = camera.aspect < 1 ? 12 : 0;
      camera.position.set(...state.camPos);
      camera.lookAt(...state.camTarget);
      controls.target.set(...state.camTarget);
      const desiredFov = state.fov + portraitBoost;
      if (Math.abs(camera.fov - desiredFov) > 0.05) {
        camera.fov = desiredFov;
        camera.updateProjectionMatrix();
      }
      applyLightingState(state);
      updateBeatIndicators(Math.round(targetProgress));
      needsRender = true;
    } else if (cameraTween) {
      cameraTween.progress = Math.min(1, cameraTween.progress + dt * 2.6);
      const t = cameraTween.progress;
      const ease = t * t * (3 - 2 * t);
      tmpPos.lerpVectors(cameraTween.startPos, cameraTween.endPos, ease);
      tmpTarget.lerpVectors(cameraTween.startTarget, cameraTween.endTarget, ease);
      camera.position.copy(tmpPos);
      controls.target.copy(tmpTarget);
      controls.update();
      needsRender = true;
      if (t >= 1) cameraTween = null;
      else keepGoing = true;
    } else if (controls.update()) {
      needsRender = true;
      keepGoing = true;
    }

    if (needsRender) {
      renderer.render(scene, camera);
      needsRender = false;
    }

    if (keepGoing) {
      schedule();
    } else {
      lastFrameTime = 0;
    }
  }

  function schedule() {
    if (!rafId && !document.hidden && (inViewport || posterMode)) {
      rafId = requestAnimationFrame(renderFrame);
    }
  }

  // Event listeners
  function onScroll() {
    if (orbiting) return;
    targetProgress = computeScrollProgress();
    needsRender = true;
    schedule();
  }

  window.addEventListener('scroll', onScroll, { passive: true });
  controls.addEventListener('change', () => {
    needsRender = true;
    schedule();
  });

  if (orbitToggleBtn) orbitToggleBtn.addEventListener('click', () => setOrbitMode(!orbiting));
  if (unlockBtn) unlockBtn.addEventListener('click', () => setOrbitMode(true));
  if (exitBtn) exitBtn.addEventListener('click', () => setOrbitMode(false));

  for (const btn of lightButtons) {
    btn.addEventListener('click', () => {
      manualLight = btn.dataset.lightPreset;
      if (manualLight === 'daylight') manualSunAz = BEATS[0].sunAz;
      if (manualLight === 'golden') manualSunAz = BEATS[1].sunAz;
      if (sunSlider) sunSlider.value = String(manualSunAz);
      if (sunValueEl) sunValueEl.textContent = `${manualSunAz}°`;
      applyManualLight();
    });
  }

  if (sunSlider) {
    sunSlider.addEventListener('input', () => {
      manualSunAz = Number(sunSlider.value);
      if (sunValueEl) sunValueEl.textContent = `${manualSunAz}°`;
      if (manualLight === 'blackout') manualLight = 'daylight';
      applyManualLight();
    });
  }

  for (const btn of viewButtons) {
    btn.addEventListener('click', () => setViewPreset(btn.dataset.viewPreset));
  }

  if (meshToggleBtn) {
    meshToggleBtn.addEventListener('click', () => {
      wireframeEnabled = !wireframeEnabled;
      meshToggleBtn.classList.toggle('active', wireframeEnabled);
      meshToggleBtn.setAttribute('aria-pressed', String(wireframeEnabled));
      for (const wire of edgeOverlays) wire.visible = wireframeEnabled;
      needsRender = true;
      schedule();
    });
  }

  for (const btn of railButtons) {
    btn.addEventListener('click', () => {
      if (orbiting) setOrbitMode(false);
    });
  }

  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && orbiting) {
      setOrbitMode(false);
      orbitToggleBtn?.focus();
    }
  });

  new ResizeObserver(resize).observe(stage);
  new IntersectionObserver(entries => {
    inViewport = entries[0].isIntersecting;
    if (!inViewport && orbiting) setOrbitMode(false, { restoreFocus: false });
    if (inViewport) {
      targetProgress = computeScrollProgress();
      needsRender = true;
      schedule();
    }
  }, { rootMargin: '120px 0px' }).observe(section);

  document.addEventListener('visibilitychange', () => {
    if (!document.hidden && inViewport) {
      needsRender = true;
      schedule();
    }
  });

  // Initial synchronous render of Beat 1 so the WebP poster cross-fade is seamless!
  targetProgress = computeScrollProgress();
  currentProgress = targetProgress;
  resize();
  const initial = sampleBeatState(currentProgress);
  camera.position.set(...initial.camPos);
  camera.lookAt(...initial.camTarget);
  applyLightingState(initial);
  updateBeatIndicators(Math.round(currentProgress));
  renderer.render(scene, camera);

  // Signal poster cross-fade
  stage.classList.add('is-ready');
  section.dataset.showcaseReady = 'true';

  return { setOrbitMode };
}
