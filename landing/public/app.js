import { createScene } from './scene.js';

const content = {
  capture: [
    ['⌗', 'Room Scan', 'Apple RoomPlan turns walls, doors, windows, and furniture into a parametric 3D room.'],
    ['◇', 'Object Scan', 'Object Capture combines photographs into a textured 3D model, processed on your device.'],
    ['≋', 'Sensor Recording', 'Keep full-resolution images, LiDAR depth, camera poses, feature points, IMU, and GPS together.'],
  ],
  create: [
    ['▧', '3D Print', 'Export STL geometry, review print settings, and send a job to your configured print server. Mesh cleanup may be needed.'],
    ['◈', 'Offline Photo Print', 'Turn a single photo into a 3D model with on-device TripoSR after the one-time model download.'],
    ['▷', 'Marketing Video', 'Turn a saved scan into an MP4 with templated camera moves, titles, and landscape, square, or vertical framing.'],
  ],
  export: [
    ['⌑', 'CAD & point clouds', 'Take geometry into your next workflow with USDZ, STL, PLY, LAS, and E57. Use CAD exports for supported scan types.'],
    ['⌘', 'Training datasets', 'Export sensor recordings for nerfstudio, Brush, and LichtFeld Studio, or convert them to COLMAP text models.'],
    ['↗', 'Robotics · in development', 'A forthcoming export adds Nav2 2D occupancy grids and MuJoCo / URDF 3D scene bundles. Follow the open robotics PR.'],
  ],
  share: [
    ['↗', 'Cloudflare Share', 'Publish a scan with a configured Cloudflare Worker and share a link that opens in a browser.'],
    ['☁', 'Private cloud storage', 'Upload scans and recording bundles to your private R2 bucket, then share time-limited download links.'],
    ['⌁', 'Made to move', 'Preview models in 3D or AR with Quick Look. Save to Files or use the iOS share sheet to keep your workflow moving.'],
  ],
};

const panel = document.querySelector('#toolkit-panel');
const tabs = [...document.querySelectorAll('[data-category]')];
function selectCategory(tab, focus = false) {
  for (const item of tabs) {
    const selected = item === tab;
    item.setAttribute('aria-selected', String(selected));
    item.tabIndex = selected ? 0 : -1;
  }
  panel.setAttribute('aria-labelledby', tab.id);
  panel.replaceChildren(...content[tab.dataset.category].map(([symbol, title, description]) => {
    const article = document.createElement('article');
    article.className = 'tool-item';
    const icon = document.createElement('span');
    icon.className = 'tool-symbol';
    icon.setAttribute('aria-hidden', 'true');
    icon.textContent = symbol;
    const heading = document.createElement('h3');
    heading.textContent = title;
    const copy = document.createElement('p');
    copy.textContent = description;
    article.append(icon, heading, copy);
    return article;
  }));
  if (focus) tab.focus();
}
for (const [index, tab] of tabs.entries()) {
  tab.addEventListener('click', () => selectCategory(tab));
  tab.addEventListener('keydown', event => {
    let next;
    if (event.key === 'ArrowRight') next = (index + 1) % tabs.length;
    if (event.key === 'ArrowLeft') next = (index - 1 + tabs.length) % tabs.length;
    if (event.key === 'Home') next = 0;
    if (event.key === 'End') next = tabs.length - 1;
    if (next !== undefined) {
      event.preventDefault();
      selectCategory(tabs[next], true);
    }
  });
}
selectCategory(tabs[0]);

const menu = document.querySelector('.menu-button');
const navigation = document.querySelector('#navigation');
function closeMenu() {
  menu.setAttribute('aria-expanded', 'false');
  menu.setAttribute('aria-label', 'Open navigation');
  navigation.classList.remove('open');
}
menu.addEventListener('click', () => {
  const open = menu.getAttribute('aria-expanded') !== 'true';
  menu.setAttribute('aria-expanded', String(open));
  menu.setAttribute('aria-label', open ? 'Close navigation' : 'Open navigation');
  navigation.classList.toggle('open', open);
});
navigation.addEventListener('click', event => {
  if (event.target.closest('a')) closeMenu();
});
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && menu.getAttribute('aria-expanded') === 'true') {
    closeMenu();
    menu.focus();
  }
});

createScene(document.querySelector('#scan-canvas'));

// Lazy-load the Three.js 3D lighting showcase so the WebP poster paints immediately
// and mobile visitors never hit a loading wall.
const showcaseSection = document.querySelector('#showcase');
if (showcaseSection) {
  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
  const railButtons = [...showcaseSection.querySelectorAll('[data-jump-beat]')];
  const beatCount = Math.max(2, railButtons.length);

  // Wire chapter rail buttons immediately so they work before Three.js loads and in WebGL fallback mode.
  for (const btn of railButtons) {
    btn.addEventListener('click', () => {
      const idx = Number(btn.dataset.jumpBeat);
      const scrollable = Math.max(1, showcaseSection.offsetHeight - window.innerHeight);
      const top = showcaseSection.getBoundingClientRect().top + window.scrollY;
      const targetY = top + (idx / (beatCount - 1)) * scrollable;
      window.scrollTo({ top: targetY, behavior: reducedMotion.matches ? 'auto' : 'smooth' });
    });
  }

  let showcasePromise = null;
  const loadShowcase = () => {
    if (!showcasePromise) {
      showcasePromise = import('./showcase.js')
        .then(({ mountShowcase }) => mountShowcase(showcaseSection))
        .catch(() => {
          const stage = showcaseSection.querySelector('.showcase-stage');
          stage?.classList.add('is-fallback');
          for (const btn of showcaseSection.querySelectorAll('#showcase-orbit-toggle, #showcase-unlock-btn')) {
            btn.disabled = true;
            btn.hidden = true;
          }
          const fallback = showcaseSection.querySelector('#showcase-fallback');
          if (fallback) {
            fallback.hidden = false;
            fallback.textContent = 'Showing static 3D render — interactive 3D could not load.';
          }
          return null;
        });
    }
    return showcasePromise;
  };

  if (new URLSearchParams(location.search).get('poster') === '1') {
    loadShowcase();
  } else {
    const observer = new IntersectionObserver(entries => {
      if (entries.some(entry => entry.isIntersecting)) {
        observer.disconnect();
        loadShowcase();
      }
    }, { rootMargin: '120px 0px' });
    observer.observe(showcaseSection);
  }

  for (const trigger of showcaseSection.querySelectorAll('#showcase-orbit-toggle, #showcase-unlock-btn')) {
    trigger.addEventListener('click', () => {
      if (showcaseSection.dataset.showcaseReady === 'true') return;
      loadShowcase().then(api => api?.setOrbitMode(true));
    });
  }
}
