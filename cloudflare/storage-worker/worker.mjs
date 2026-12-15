import { AwsClient } from "https://cdn.jsdelivr.net/npm/aws4fetch@1.0.20/dist/aws4fetch.esm.mjs";

const BUCKET = "lidar-scan-storage";
const KEY = /^(room|object|space|record|photo|face|sketch)\/[A-Za-z0-9][A-Za-z0-9 .()_-]{0,199}\.(usdz|stl|zip|glb)$/;
const MIN_EXPIRY = 60, MAX_EXPIRY = 604800;

export function validKey(key) {
  return typeof key === "string" && !key.includes("..") && !/[\x00-\x1f\x7f]/.test(key) && KEY.test(key);
}

export function expiry(method, expiresIn) {
  const fallback = method === "GET" ? 3600 : 900;
  if (expiresIn == null) return fallback;
  return Math.min(MAX_EXPIRY, Math.max(MIN_EXPIRY, Math.round(expiresIn)));
}

export async function presign(env, key, method, expiresIn, now = Date.now()) {
  const client = new AwsClient({
    accessKeyId: env.R2_ACCESS_KEY_ID,
    secretAccessKey: env.R2_SECRET_ACCESS_KEY,
    service: "s3",
    region: "auto",
  });
  const url = new URL(`https://${env.R2_ACCOUNT_ID}.r2.cloudflarestorage.com/${BUCKET}/${key}`);
  url.searchParams.set("X-Amz-Expires", String(expiresIn));
  const signed = await client.sign(url.toString(), { method, signQuery: true });
  return { url: signed.url, expiresAt: new Date(now + expiresIn * 1000).toISOString() };
}

async function authorized(request, token) {
  const provided = request.headers.get("Authorization")?.match(/^Bearer (\S+)$/i)?.[1];
  if (!provided || !token) return false;
  const encoder = new TextEncoder();
  const [a, b] = await Promise.all([provided, token].map(value =>
    crypto.subtle.digest("SHA-256", encoder.encode(value))));
  const left = new Uint8Array(a), right = new Uint8Array(b);
  let difference = 0;
  for (let i = 0; i < left.length; i++) difference |= left[i] ^ right[i];
  return difference === 0;
}

function failure(status, error) {
  return Response.json({ error }, { status, headers: { "Cache-Control": "no-store" } });
}

async function sign(request, env) {
  if (!await authorized(request, env.UPLOAD_TOKEN)) return failure(401, "An upload token is required.");
  let body;
  try {
    body = await request.json();
  } catch {
    return failure(400, "Send a JSON body.");
  }
  if (!body || typeof body !== "object") return failure(400, "Send a JSON body.");
  const method = body.method ?? "PUT";
  if (method !== "PUT" && method !== "GET") return failure(400, "Method must be PUT or GET.");
  if (!validKey(body.key)) return failure(400, "Invalid key.");
  if (body.expiresIn != null && !Number.isFinite(body.expiresIn)) return failure(400, "expiresIn must be a number.");
  const expiresIn = expiry(method, body.expiresIn);
  const { url, expiresAt } = await presign(env, body.key, method, expiresIn);
  return Response.json({ url, key: body.key, method, expiresAt }, { headers: { "Cache-Control": "no-store" } });
}

export default {
  async fetch(request, env) {
    const path = new URL(request.url).pathname;
    try {
      if (path === "/sign") {
        if (request.method !== "POST") return failure(405, "Use POST.");
        return await sign(request, env);
      }
      return failure(404, "Not found.");
    } catch {
      return failure(500, "Couldn't sign the request. Try again later.");
    }
  },
};
