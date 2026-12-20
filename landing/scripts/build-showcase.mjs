import { mkdirSync, writeFileSync, statSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { build } from 'esbuild';

const __dirname = dirname(fileURLToPath(import.meta.url));
const landingRoot = resolve(__dirname, '..');
const publicDir = resolve(landingRoot, 'public');
const vendorDir = resolve(publicDir, 'vendor');
const modelsDir = resolve(publicDir, 'models');

mkdirSync(vendorDir, { recursive: true });
mkdirSync(modelsDir, { recursive: true });

// 1. Bundle minimal self-hosted Three.js + GLTFLoader + OrbitControls for strict script-src 'self' CSP.
await build({
  stdin: {
    contents: `
      export {
        ACESFilmicToneMapping,
        AmbientLight,
        Box3,
        Color,
        DirectionalLight,
        DoubleSide,
        EdgesGeometry,
        FogExp2,
        Group,
        HemisphereLight,
        LineBasicMaterial,
        LineSegments,
        MathUtils,
        Mesh,
        MeshStandardMaterial,
        PCFSoftShadowMap,
        PerspectiveCamera,
        PlaneGeometry,
        PointLight,
        SRGBColorSpace,
        Scene,
        SpotLight,
        Vector3,
        WebGLRenderer,
      } from 'three';
      export { GLTFLoader } from 'three/examples/jsm/loaders/GLTFLoader.js';
      export { OrbitControls } from 'three/examples/jsm/controls/OrbitControls.js';
    `,
    resolveDir: landingRoot,
    loader: 'js',
  },
  bundle: true,
  format: 'esm',
  minify: true,
  treeShaking: true,
  target: ['es2022'],
  outfile: resolve(vendorDir, 'three-showcase.js'),
});

const bundleSize = statSync(resolve(vendorDir, 'three-showcase.js')).size;
console.log(`Built public/vendor/three-showcase.js (${(bundleSize / 1024).toFixed(1)} KB)`);

// 2. Build a deterministic, compact binary glTF 2.0 (.glb) of an architectural room scan.
// Coordinate system: Y up, room centered near origin: X in [-3.2, 3.2], Y in [0, 3.0], Z in [-2.4, 2.4].
// South-East window wall sits along Z = -2.4 (three tall window bays letting directional sun pour into +Z).

class MeshBuilder {
  constructor(name, materialIndex) {
    this.name = name;
    this.materialIndex = materialIndex;
    this.positions = [];
    this.normals = [];
    this.indices = [];
  }

  addQuad(p0, p1, p2, p3, normal) {
    const base = this.positions.length / 3;
    for (const p of [p0, p1, p2, p3]) {
      this.positions.push(p[0], p[1], p[2]);
      this.normals.push(normal[0], normal[1], normal[2]);
    }
    this.indices.push(base, base + 1, base + 2, base, base + 2, base + 3);
  }

  addBox(cx, cy, cz, w, h, d) {
    const x0 = cx - w / 2, x1 = cx + w / 2;
    const y0 = cy - h / 2, y1 = cy + h / 2;
    const z0 = cz - d / 2, z1 = cz + d / 2;
    // +Z front
    this.addQuad([x0, y0, z1], [x1, y0, z1], [x1, y1, z1], [x0, y1, z1], [0, 0, 1]);
    // -Z back
    this.addQuad([x1, y0, z0], [x0, y0, z0], [x0, y1, z0], [x1, y1, z0], [0, 0, -1]);
    // +X right
    this.addQuad([x1, y0, z1], [x1, y0, z0], [x1, y1, z0], [x1, y1, z1], [1, 0, 0]);
    // -X left
    this.addQuad([x0, y0, z0], [x0, y0, z1], [x0, y1, z1], [x0, y1, z0], [-1, 0, 0]);
    // +Y top
    this.addQuad([x0, y1, z1], [x1, y1, z1], [x1, y1, z0], [x0, y1, z0], [0, 1, 0]);
    // -Y bottom
    this.addQuad([x0, y0, z0], [x1, y0, z0], [x1, y0, z1], [x0, y0, z1], [0, -1, 0]);
  }

  addCylinder(cx, y0, cz, rBottom, rTop, h, segments = 20) {
    const y1 = y0 + h;
    const slope = (rBottom - rTop) / h;
    for (let i = 0; i < segments; i++) {
      const a0 = (i / segments) * Math.PI * 2;
      const a1 = ((i + 1) / segments) * Math.PI * 2;
      const c0 = Math.cos(a0), s0 = Math.sin(a0);
      const c1 = Math.cos(a1), s1 = Math.sin(a1);
      const base = this.positions.length / 3;
      const len = Math.hypot(1, slope);
      const n0 = [c0 / len, slope / len, s0 / len];
      const n1 = [c1 / len, slope / len, s1 / len];
      const verts = [
        [cx + c0 * rBottom, y0, cz + s0 * rBottom, n0],
        [cx + c1 * rBottom, y0, cz + s1 * rBottom, n1],
        [cx + c1 * rTop, y1, cz + s1 * rTop, n1],
        [cx + c0 * rTop, y1, cz + s0 * rTop, n0],
      ];
      for (const [x, y, z, n] of verts) {
        this.positions.push(x, y, z);
        this.normals.push(n[0], n[1], n[2]);
      }
      this.indices.push(base, base + 2, base + 1, base, base + 3, base + 2);
    }
    // Top cap
    const topCenter = this.positions.length / 3;
    this.positions.push(cx, y1, cz);
    this.normals.push(0, 1, 0);
    for (let i = 0; i <= segments; i++) {
      const a = (i / segments) * Math.PI * 2;
      this.positions.push(cx + Math.cos(a) * rTop, y1, cz + Math.sin(a) * rTop);
      this.normals.push(0, 1, 0);
    }
    for (let i = 0; i < segments; i++) {
      this.indices.push(topCenter, topCenter + 1 + i + 1, topCenter + 1 + i);
    }
  }

  addLathe(cx, yBase, cz, profile, segments = 24) {
    // profile: array of [radius, height]
    const rings = profile.length;
    const base = this.positions.length / 3;
    for (let r = 0; r < rings; r++) {
      const [rad, y] = profile[r];
      const prev = profile[Math.max(0, r - 1)];
      const next = profile[Math.min(rings - 1, r + 1)];
      const dr = next[0] - prev[0];
      const dy = next[1] - prev[1];
      const nLen = Math.hypot(dy, -dr) || 1;
      const nr = dy / nLen;
      const ny = -dr / nLen;
      for (let s = 0; s <= segments; s++) {
        const a = (s / segments) * Math.PI * 2;
        const c = Math.cos(a), sn = Math.sin(a);
        this.positions.push(cx + c * rad, yBase + y, cz + sn * rad);
        this.normals.push(c * nr, ny, sn * nr);
      }
    }
    const stride = segments + 1;
    for (let r = 0; r < rings - 1; r++) {
      for (let s = 0; s < segments; s++) {
        const i0 = base + r * stride + s;
        const i1 = i0 + 1;
        const i2 = i0 + stride;
        const i3 = i2 + 1;
        this.indices.push(i0, i3, i1, i0, i2, i3);
      }
    }
  }
}

const materials = [
  { name: 'Floor', pbrMetallicRoughness: { baseColorFactor: [0.83, 0.80, 0.74, 1], metallicFactor: 0.02, roughnessFactor: 0.78 } },
  { name: 'Rug', pbrMetallicRoughness: { baseColorFactor: [0.76, 0.74, 0.68, 1], metallicFactor: 0.0, roughnessFactor: 0.96 } },
  { name: 'Walls', pbrMetallicRoughness: { baseColorFactor: [0.93, 0.92, 0.89, 1], metallicFactor: 0.0, roughnessFactor: 0.9 } },
  { name: 'WindowFrame', pbrMetallicRoughness: { baseColorFactor: [0.16, 0.19, 0.17, 1], metallicFactor: 0.35, roughnessFactor: 0.45 } },
  { name: 'BlackoutShade', pbrMetallicRoughness: { baseColorFactor: [0.10, 0.12, 0.11, 1], metallicFactor: 0.05, roughnessFactor: 0.92 } },
  { name: 'Sofa', pbrMetallicRoughness: { baseColorFactor: [0.68, 0.61, 0.49, 1], metallicFactor: 0.0, roughnessFactor: 0.92 } },
  { name: 'Cushion', pbrMetallicRoughness: { baseColorFactor: [0.76, 0.70, 0.58, 1], metallicFactor: 0.0, roughnessFactor: 0.9 } },
  { name: 'AccentPillow', pbrMetallicRoughness: { baseColorFactor: [0.91, 0.42, 0.23, 1], metallicFactor: 0.0, roughnessFactor: 0.85 } },
  { name: 'Table', pbrMetallicRoughness: { baseColorFactor: [0.35, 0.42, 0.40, 1], metallicFactor: 0.15, roughnessFactor: 0.48 } },
  { name: 'Vase', pbrMetallicRoughness: { baseColorFactor: [0.89, 0.45, 0.27, 1], metallicFactor: 0.08, roughnessFactor: 0.35 } },
  { name: 'Cabinet', pbrMetallicRoughness: { baseColorFactor: [0.48, 0.42, 0.34, 1], metallicFactor: 0.05, roughnessFactor: 0.62 } },
  { name: 'LampBase', pbrMetallicRoughness: { baseColorFactor: [0.22, 0.24, 0.23, 1], metallicFactor: 0.6, roughnessFactor: 0.35 } },
  { name: 'LampShade', pbrMetallicRoughness: { baseColorFactor: [0.96, 0.91, 0.82, 1], metallicFactor: 0.0, roughnessFactor: 0.75 }, emissiveFactor: [0.12, 0.08, 0.04] },
  { name: 'PlantPot', pbrMetallicRoughness: { baseColorFactor: [0.74, 0.46, 0.33, 1], metallicFactor: 0.0, roughnessFactor: 0.82 } },
  { name: 'Foliage', pbrMetallicRoughness: { baseColorFactor: [0.27, 0.41, 0.31, 1], metallicFactor: 0.0, roughnessFactor: 0.76 } },
  { name: 'ArtFrame', pbrMetallicRoughness: { baseColorFactor: [0.18, 0.20, 0.18, 1], metallicFactor: 0.2, roughnessFactor: 0.5 } },
  { name: 'ArtCanvas', pbrMetallicRoughness: { baseColorFactor: [0.86, 0.84, 0.79, 1], metallicFactor: 0.0, roughnessFactor: 0.88 } },
  { name: 'StudioRig', pbrMetallicRoughness: { baseColorFactor: [0.14, 0.16, 0.15, 1], metallicFactor: 0.7, roughnessFactor: 0.38 } },
];

const builders = materials.map((m, idx) => new MeshBuilder(m.name, idx));
const byName = Object.fromEntries(builders.map(b => [b.name, b]));

// Floor slab & woven area rug
byName.Floor.addBox(0, -0.06, 0, 6.6, 0.12, 5.0);
byName.Rug.addBox(0.05, 0.008, 0.35, 3.6, 0.016, 2.5);

// Left architectural wall (X = -3.2) with recessed baseboard
byName.Walls.addBox(-3.26, 1.5, 0, 0.14, 3.0, 4.94);
// Right short return wing (keeps camera sightlines wide open from +X/+Z)
byName.Walls.addBox(3.26, 1.5, -1.65, 0.14, 3.0, 1.65);

// South-East Window Wall (Z = -2.4): 3 tall architectural window bays from y=0.55 to y=2.62
// Lower spandrel wall
byName.Walls.addBox(0, 0.275, -2.46, 6.64, 0.55, 0.16);
// Upper header lintel
byName.Walls.addBox(0, 2.81, -2.46, 6.64, 0.38, 0.16);
// Structural piers between 3 window bays: bays at X in [-2.65..-1.15], [-0.75..0.75], [1.15..2.65]
byName.Walls.addBox(-2.96, 1.585, -2.46, 0.62, 2.07, 0.16);
byName.Walls.addBox(-0.95, 1.585, -2.46, 0.40, 2.07, 0.16);
byName.Walls.addBox(0.95, 1.585, -2.46, 0.40, 2.07, 0.16);
byName.Walls.addBox(2.96, 1.585, -2.46, 0.62, 2.07, 0.16);

// Window frames & slender mullions (these cast signature architectural sunlight shadows!)
for (const bayX of [-1.9, 0.0, 1.9]) {
  // Outer frame
  byName.WindowFrame.addBox(bayX, 0.57, -2.44, 1.52, 0.05, 0.12);
  byName.WindowFrame.addBox(bayX, 2.60, -2.44, 1.52, 0.05, 0.12);
  byName.WindowFrame.addBox(bayX - 0.74, 1.585, -2.44, 0.05, 2.07, 0.12);
  byName.WindowFrame.addBox(bayX + 0.74, 1.585, -2.44, 0.05, 2.07, 0.12);
  // Vertical & horizontal mullions
  byName.WindowFrame.addBox(bayX, 1.585, -2.44, 0.035, 2.04, 0.08);
  byName.WindowFrame.addBox(bayX, 1.88, -2.44, 1.48, 0.035, 0.08);
  byName.WindowFrame.addBox(bayX, 1.22, -2.44, 1.48, 0.03, 0.08);
  // Blackout shade panel (animated along Y/scale in Three.js for Blackout Studio beat)
  byName.BlackoutShade.addBox(bayX, 1.585, -2.35, 1.54, 2.08, 0.03);
}

// Modular sofa facing the coffee table (along left-back quadrant, catching window sun)
byName.Sofa.addBox(-0.65, 0.24, -1.15, 2.65, 0.34, 0.96);
byName.Sofa.addBox(-0.65, 0.64, -1.56, 2.65, 0.52, 0.18);
byName.Sofa.addBox(-1.90, 0.44, -1.15, 0.20, 0.46, 0.96);
byName.Sofa.addBox(0.60, 0.44, -1.15, 0.20, 0.46, 0.96);
// Sofa feet
for (const [fx, fz] of [[-1.85, -1.54], [0.55, -1.54], [-1.85, -0.76], [0.55, -0.76]]) {
  byName.WindowFrame.addBox(fx, 0.04, fz, 0.06, 0.08, 0.06);
}
// Seat & back cushions
byName.Cushion.addBox(-1.26, 0.47, -1.07, 1.12, 0.14, 0.76);
byName.Cushion.addBox(-0.04, 0.47, -1.07, 1.12, 0.14, 0.76);
byName.Cushion.addBox(-1.26, 0.72, -1.40, 1.06, 0.38, 0.15);
byName.Cushion.addBox(-0.04, 0.72, -1.40, 1.06, 0.38, 0.15);
// Signature orange accent throw pillow
byName.AccentPillow.addBox(-1.60, 0.68, -1.22, 0.34, 0.32, 0.14);

// Architectural coffee table + legs
byName.Table.addBox(0.15, 0.39, 0.45, 1.56, 0.07, 0.82);
for (const [lx, lz] of [[-0.54, 0.12], [0.84, 0.12], [-0.54, 0.78], [0.84, 0.78]]) {
  byName.Table.addBox(lx, 0.18, lz, 0.055, 0.36, 0.055);
}

// Sculptural ceramic vase centerpiece on coffee table (lathe surface of revolution)
byName.Vase.addLathe(0.32, 0.425, 0.42, [
  [0.09, 0.00],
  [0.14, 0.08],
  [0.17, 0.18],
  [0.15, 0.28],
  [0.08, 0.37],
  [0.075, 0.43],
  [0.095, 0.47],
], 28);
// Low architectural book stack next to vase
byName.ArtCanvas.addBox(-0.18, 0.45, 0.48, 0.36, 0.045, 0.26);
byName.WindowFrame.addBox(-0.16, 0.485, 0.48, 0.30, 0.025, 0.22);

// Side credenza/cabinet along left wall + practical table lamp
byName.Cabinet.addBox(-2.82, 0.42, 0.65, 0.58, 0.68, 1.55);
for (const [cx, cz] of [[-3.04, -0.04], [-2.60, -0.04], [-3.04, 1.34], [-2.60, 1.34]]) {
  byName.WindowFrame.addBox(cx, 0.04, cz, 0.05, 0.08, 0.05);
}
// Practical table lamp on cabinet (emissive glow in Blackout Studio beat)
byName.LampBase.addCylinder(-2.80, 0.76, 0.28, 0.10, 0.06, 0.04, 20);
byName.LampBase.addCylinder(-2.80, 0.80, 0.28, 0.02, 0.02, 0.28, 14);
byName.LampShade.addCylinder(-2.80, 1.02, 0.28, 0.20, 0.13, 0.26, 24);

// Framed architectural print on left wall
byName.ArtFrame.addBox(-3.17, 1.72, 0.65, 0.04, 0.92, 1.24);
byName.ArtCanvas.addBox(-3.145, 1.72, 0.65, 0.02, 0.82, 1.14);

// Potted indoor plant in right-back corner catching sunlight
byName.PlantPot.addCylinder(2.15, 0.0, -1.35, 0.20, 0.27, 0.44, 20);
byName.LampBase.addCylinder(2.15, 0.44, -1.35, 0.04, 0.03, 0.55, 12);
// Multi-tiered sculpted foliage clusters
const leaves = [
  [2.15, 1.18, -1.35, 0.34, 0.16, 0.32],
  [1.86, 1.02, -1.16, 0.32, 0.13, 0.28],
  [2.42, 1.08, -1.20, 0.30, 0.13, 0.28],
  [2.05, 1.38, -1.48, 0.30, 0.15, 0.30],
  [2.28, 1.48, -1.26, 0.28, 0.14, 0.26],
  [1.94, 1.26, -1.52, 0.26, 0.12, 0.28],
  [2.14, 1.64, -1.34, 0.24, 0.16, 0.24],
];
for (const [lx, ly, lz, lw, lh, ld] of leaves) {
  byName.Foliage.addBox(lx, ly, lz, lw, lh, ld);
}

// Overhead studio lighting track rail + 3 spotlight housings (visible in wide/top views & blackout beat)
byName.StudioRig.addBox(0.0, 2.86, -0.25, 4.4, 0.05, 0.06);
byName.StudioRig.addBox(-1.4, 2.93, -0.25, 0.03, 0.14, 0.03);
byName.StudioRig.addBox(1.4, 2.93, -0.25, 0.03, 0.14, 0.03);
for (const sx of [-1.45, 0.0, 1.45]) {
  byName.StudioRig.addCylinder(sx, 2.66, -0.25, 0.075, 0.06, 0.18, 16);
}

// Assemble binary glTF 2.0 (.glb)
const bufferChunks = [];
let byteOffset = 0;
const bufferViews = [];
const accessors = [];
const meshes = [];
const nodes = [];

function appendBuffer(typedArray, target) {
  const raw = Buffer.from(typedArray.buffer, typedArray.byteOffset, typedArray.byteLength);
  const pad = (4 - (raw.length % 4)) % 4;
  const padded = pad ? Buffer.concat([raw, Buffer.alloc(pad)]) : raw;
  const viewIndex = bufferViews.length;
  bufferViews.push({
    buffer: 0,
    byteOffset,
    byteLength: raw.length,
    ...(target ? { target } : {}),
  });
  bufferChunks.push(padded);
  byteOffset += padded.length;
  return viewIndex;
}

for (const b of builders) {
  if (b.indices.length === 0) continue;
  const posArr = new Float32Array(b.positions);
  const normArr = new Float32Array(b.normals);
  const idxArr = new Uint16Array(b.indices);

  const min = [Infinity, Infinity, Infinity];
  const max = [-Infinity, -Infinity, -Infinity];
  for (let i = 0; i < posArr.length; i += 3) {
    for (let k = 0; k < 3; k++) {
      if (posArr[i + k] < min[k]) min[k] = posArr[i + k];
      if (posArr[i + k] > max[k]) max[k] = posArr[i + k];
    }
  }

  const posView = appendBuffer(posArr, 34962);
  const normView = appendBuffer(normArr, 34962);
  const idxView = appendBuffer(idxArr, 34963);

  const posAcc = accessors.length;
  accessors.push({ bufferView: posView, componentType: 5126, count: posArr.length / 3, type: 'VEC3', min, max });
  const normAcc = accessors.length;
  accessors.push({ bufferView: normView, componentType: 5126, count: normArr.length / 3, type: 'VEC3' });
  const idxAcc = accessors.length;
  accessors.push({ bufferView: idxView, componentType: 5123, count: idxArr.length, type: 'SCALAR' });

  const meshIndex = meshes.length;
  meshes.push({
    name: b.name,
    primitives: [{
      attributes: { POSITION: posAcc, NORMAL: normAcc },
      indices: idxAcc,
      material: b.materialIndex,
    }],
  });
  nodes.push({ name: b.name, mesh: meshIndex });
}

const binBuffer = Buffer.concat(bufferChunks);
const gltf = {
  asset: { version: '2.0', generator: 'lidar-scanner-landing-showcase' },
  scene: 0,
  scenes: [{ name: 'LiDARShowcaseRoom', nodes: nodes.map((_, i) => i) }],
  nodes,
  meshes,
  materials,
  accessors,
  bufferViews,
  buffers: [{ byteLength: binBuffer.length }],
};

let jsonBuf = Buffer.from(JSON.stringify(gltf), 'utf8');
const jsonPad = (4 - (jsonBuf.length % 4)) % 4;
if (jsonPad) jsonBuf = Buffer.concat([jsonBuf, Buffer.alloc(jsonPad, 0x20)]);

const totalLength = 12 + 8 + jsonBuf.length + 8 + binBuffer.length;
const header = Buffer.alloc(12);
header.write('glTF', 0, 4, 'ascii');
header.writeUInt32LE(2, 4);
header.writeUInt32LE(totalLength, 8);

const jsonHeader = Buffer.alloc(8);
jsonHeader.writeUInt32LE(jsonBuf.length, 0);
jsonHeader.writeUInt32LE(0x4E4F534A, 4); // JSON

const binHeader = Buffer.alloc(8);
binHeader.writeUInt32LE(binBuffer.length, 0);
binHeader.writeUInt32LE(0x004E4942, 4); // BIN\0

const glbPath = resolve(modelsDir, 'room-showcase.glb');
writeFileSync(glbPath, Buffer.concat([header, jsonHeader, jsonBuf, binHeader, binBuffer]));
console.log(`Built public/models/room-showcase.glb (${(totalLength / 1024).toFixed(1)} KB, ${meshes.length} named meshes)`);
