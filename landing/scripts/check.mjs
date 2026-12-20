import { readFileSync, existsSync } from 'node:fs';
import assert from 'node:assert/strict';
const html = readFileSync(new URL('../public/index.html', import.meta.url), 'utf8');
assert.equal((html.match(/<h1\b/g) || []).length, 1, 'One primary heading');
assert.match(html, /rel="canonical" href="https:\/\/lidar.johnny-co.tech\/"/);
assert.match(html, /name="description"/);
const ids = [...html.matchAll(/\bid="([^"]+)"/g)].map(match => match[1]);
assert.equal(new Set(ids).size, ids.length, 'IDs must be unique');
for (const [, id] of html.matchAll(/href="#([^"]+)"/g)) assert.ok(ids.includes(id), `Missing anchor: ${id}`);
for (const [, path] of html.matchAll(/(?:src|href|srcset)="(\/[^"#]+)"/g)) assert.ok(existsSync(new URL(`../public${path}`, import.meta.url)), `Missing asset: ${path}`);
for (const asset of ['/vendor/three-showcase.js', '/models/room-showcase.glb', '/models/poster-d.webp', '/models/poster-m.webp']) {
  assert.ok(existsSync(new URL(`../public${asset}`, import.meta.url)), `Missing showcase asset: ${asset}`);
}
for (const [, attributes] of html.matchAll(/<a\s+([^>]+)>/g)) {
  if (attributes.includes('target="_blank"')) assert.ok(attributes.includes('noopener'), 'External tabs need noopener');
}
console.log('Landing checks passed: metadata, unique IDs, section links, local assets, external-link safety.');
