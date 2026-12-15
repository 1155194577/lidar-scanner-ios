import assert from "node:assert/strict";
import { register } from "node:module";
import { test } from "node:test";

// Stub aws4fetch so tests exercise routing and validation without real signing.
const stub = `
export class AwsClient {
  constructor(options) { this.options = options; }
  async sign(url, init) {
    const signed = new URL(url);
    signed.searchParams.set("X-Amz-Signature", "test-signature");
    return { url: signed, method: init.method };
  }
}`;
register(`data:text/javascript,${encodeURIComponent(`
export async function resolve(specifier, context, next) {
  if (specifier === "aws4fetch") {
    return { url: "data:text/javascript,${encodeURIComponent(stub)}", shortCircuit: true };
  }
  return next(specifier, context);
}`)}`);

const worker = (await import("./worker.mjs")).default;
const { validKey, expiry } = await import("./worker.mjs");

const env = {
  UPLOAD_TOKEN: "test-token",
  R2_ACCOUNT_ID: "account",
  R2_ACCESS_KEY_ID: "key",
  R2_SECRET_ACCESS_KEY: "secret",
};
const request = (path, options) => worker.fetch(new Request("https://storage.example" + path, options), env);
const post = (body, token = "test-token") => request("/sign", {
  method: "POST",
  headers: token ? { Authorization: `Bearer ${token}`, "Content-Type": "application/json" } : {},
  body: typeof body === "string" ? body : JSON.stringify(body),
});

test("requires a bearer token", async () => {
  assert.equal((await post({ key: "room/a.usdz" }, "")).status, 401);
  assert.equal((await post({ key: "room/a.usdz" }, "wrong")).status, 401);
  assert.equal((await post({ key: "room/a.usdz" })).status, 200);
});

test("accepts only well-formed keys", async () => {
  for (const key of [
    "room/scan.usdz", "object/My Scan (1).glb", "space/x_y-z.stl", "record/r.zip", "photo/p.glb", "face/f.usdz", "sketch/s.stl",
    "record/ My scan-01234567.zip", "photo/-dash.glb", "object/.(weird) name-.usdz",
    "room/" + "a".repeat(200) + ".usdz",
  ]) assert.ok(validKey(key), key);
  for (const key of [
    "room/../secret.usdz", "/room/a.usdz", "room/a.txt", "room/.usdz", "other/a.usdz", "room/a/b.usdz",
    "room/" + "a".repeat(201) + ".usdz", "room/a\u0000.usdz", "room/a\u007f.usdz", "", null, 42,
  ]) assert.equal(validKey(key), false, String(key));
  assert.equal((await post({ key: "room/../secret.usdz" })).status, 400);
  assert.equal((await post({ key: "evil/a.usdz" })).status, 400);
  assert.equal((await post({ key: "record/ My scan-01234567.zip" })).status, 200);
});

test("validates method and body", async () => {
  assert.equal((await post({ key: "room/a.usdz", method: "PATCH" })).status, 400);
  assert.equal((await post({ key: "room/a.usdz", expiresIn: "soon" })).status, 400);
  assert.equal((await post("not json")).status, 400);
  assert.equal((await post("null")).status, 400);
  const get = await post({ key: "room/a.usdz", method: "GET" });
  assert.equal(get.status, 200);
  assert.equal((await get.json()).method, "GET");
  const del = await post({ key: "room/a.usdz", method: "DELETE" });
  assert.equal(del.status, 200);
  assert.equal((await del.json()).method, "DELETE");
});

test("clamps expiry and defaults per method", () => {
  assert.equal(expiry("PUT"), 900);
  assert.equal(expiry("DELETE"), 900);
  assert.equal(expiry("GET"), 3600);
  assert.equal(expiry("PUT", 10), 60);
  assert.equal(expiry("GET", 10 ** 9), 604800);
  assert.equal(expiry("PUT", 10 ** 9), 900);
  assert.equal(expiry("DELETE", 10 ** 9), 900);
  assert.equal(expiry("PUT", 1200), 900);
  assert.equal(expiry("PUT", 119.6), 120);
});

test("returns a presigned URL with no-store caching", async () => {
  const response = await post({ key: "room/a.usdz", expiresIn: 120 });
  assert.equal(response.headers.get("Cache-Control"), "no-store");
  const { url, key, method, expiresAt } = await response.json();
  assert.equal(key, "room/a.usdz");
  assert.equal(method, "PUT");
  assert.match(url, /^https:\/\/account\.r2\.cloudflarestorage\.com\/lidar-scan-storage\/room\/a\.usdz\?/);
  assert.match(url, /X-Amz-Expires=120/);
  assert.match(url, /X-Amz-Signature=test-signature/);
  assert.ok(new Date(expiresAt) - Date.now() > 100 * 1000);
  const spaced = await (await post({ key: "object/My Scan (1).glb" })).json();
  assert.match(spaced.url, /\/lidar-scan-storage\/object\/My%20Scan%20\(1\)\.glb\?/);
});

test("routes only POST /sign", async () => {
  assert.equal((await request("/sign", { method: "GET" })).status, 405);
  assert.equal((await request("/other", { method: "POST" })).status, 404);
});
