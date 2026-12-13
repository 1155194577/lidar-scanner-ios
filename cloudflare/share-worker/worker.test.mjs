import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import worker from "./worker.mjs";

const glbFixture = Buffer.from("676c54460200000018000000040000004a534f4e7b7d2020", "hex");
const usdzFixture = readFileSync(new URL("../../TestFixtures/ClosedBox.usdz", import.meta.url));
const objFixture = "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n";
const asciiSTLFixture = "solid triangle\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nvertex 0 1 0\nendloop\nendfacet\nendsolid triangle\n";
const binarySTLFixture = Buffer.alloc(134);
binarySTLFixture.writeUInt32LE(1, 80);

function fixture() {
  const origin = "https://viewer.example";
  const objects = new Map();
  const env = {
    UPLOAD_TOKEN: "test-token",
    MODELS: {
      async put(key, value) { objects.set(key, new Blob([value])); },
      async get(key) {
        const item = objects.get(key);
        return item && { body: item.stream(), size: item.size, json: async () => JSON.parse(await item.text()) };
      },
      async head(key) { return objects.get(key); },
    },
  };
  const request = (path, options) => worker.fetch(new Request(origin + path, options), env);
  const headers = { Authorization: "Bearer test-token", "X-Model-Format": "stl" };
  return { origin, request, headers, objects };
}

test("multipart upload makes one public viewer with AR and a saved STL download", async () => {
  const { origin, request, headers } = fixture();
  const body = new FormData();
  body.append("glb", new Blob([glbFixture]), "<script>.glb");
  body.append("usdz", new Blob([usdzFixture]), "scan.usdz");
  body.append("stl", new Blob([binarySTLFixture]), "print.stl");
  const uploaded = await request("/api/upload", { method: "POST", headers, body });
  assert.equal(uploaded.status, 201);
  const { id, url } = await uploaded.json();
  assert.match(id, /^[a-f0-9]{32}$/);
  assert.equal(url, origin + "/m/" + id);
  const page = await request("/m/" + id);
  assert.equal(page.status, 200);
  const html = await page.text();
  assert.match(html, /rel="ar"/);
  assert.ok(html.includes(`href="/f/${id}/model.stl" data-format="stl" download>Download STL`));
  assert.ok(!html.includes("<script>.glb"));
  const glb = await request(`/f/${id}/model.glb`);
  assert.equal(glb.headers.get("Content-Type"), "model/gltf-binary");
  assert.equal(glb.headers.get("Access-Control-Allow-Origin"), "*");
  assert.deepEqual(Buffer.from(await glb.arrayBuffer()), glbFixture);
  const usdz = await request(`/f/${id}/model.usdz`, { method: "HEAD" });
  assert.equal(usdz.headers.get("Content-Type"), "model/vnd.usdz+zip");
  assert.equal(usdz.headers.get("Content-Length"), String(usdzFixture.length));
  assert.equal(await usdz.text(), "");
  const stl = await request(`/f/${id}/model.stl`);
  assert.equal(stl.headers.get("Content-Type"), "model/stl");
  assert.deepEqual(Buffer.from(await stl.arrayBuffer()), binarySTLFixture);
});

test("raw formats are supported and models without USDZ do not offer Quick Look", async () => {
  const { request, headers } = fixture();
  for (const [format, body] of [["obj", objFixture], ["stl", asciiSTLFixture], ["stl", binarySTLFixture]]) {
    const uploaded = await request("/api/upload", {
      method: "POST", headers: { ...headers, "X-Model-Format": format }, body,
    });
    assert.equal(uploaded.status, 201);
    const { id } = await uploaded.json();
    const page = await request("/m/" + id);
    assert.doesNotMatch(await page.text(), /rel="ar"/);
    assert.equal((await request(`/f/${id}/model.${format}`)).headers.get("Content-Type"), "model/" + format);
    assert.equal((await request(`/f/${id}/manifest.json`)).status, 404);
  }
});

test("rejects mislabeled bytes before storing any files", async () => {
  const { request, headers, objects } = fixture();
  for (const format of ["glb", "usdz", "obj", "stl"]) {
    const response = await request("/api/upload", {
      method: "POST", headers: { ...headers, "X-Model-Format": format }, body: "Just plain text, not a model.",
    });
    assert.equal(response.status, 415);
  }
  const body = new FormData();
  body.append("glb", new Blob([glbFixture]), "valid.glb");
  body.append("usdz", new Blob([glbFixture]), "wrong.usdz");
  assert.equal((await request("/api/upload", { method: "POST", headers, body })).status, 415);
  assert.equal(objects.size, 0);
});

test("rejects missing/wrong tokens, unsupported formats, and malformed multipart", async () => {
  const { request, headers, objects } = fixture();
  for (const [override, expected] of [
    [{ Authorization: "" }, 401],
    [{ Authorization: "Bearer wrong" }, 401],
    [{ "X-Model-Format": "html" }, 415],
    [{ "Content-Type": "multipart/form-data" }, 400],
  ]) {
    const response = await request("/api/upload", { method: "POST", headers: { ...headers, ...override }, body: "mesh" });
    assert.equal(response.status, expected);
  }
  assert.equal(objects.size, 0);
  assert.equal((await request("/m/" + "0".repeat(32))).status, 404);
});

test("enforces the size cap with and without Content-Length", async () => {
  const { request, headers, objects } = fixture();
  const size = 40 * 1024 * 1024;
  const declared = await request("/api/upload", {
    method: "POST", headers: { ...headers, "Content-Length": String(size + 1) }, body: "mesh",
  });
  assert.equal(declared.status, 413);
  const chunk = new Uint8Array(1024 * 1024);
  let count = 0;
  const body = new ReadableStream({
    pull(controller) {
      if (++count > 42) controller.close();
      else controller.enqueue(chunk);
    },
  });
  const streamed = await request("/api/upload", { method: "POST", headers, body, duplex: "half" });
  assert.equal(streamed.status, 413);
  assert.equal(objects.size, 0);
});
