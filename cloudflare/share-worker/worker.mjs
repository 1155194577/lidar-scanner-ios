import { viewerPage, viewerScript } from "./viewer.mjs";

const TYPES = new Map([
  ["glb", "model/gltf-binary"],
  ["usdz", "model/vnd.usdz+zip"],
  ["obj", "model/obj"],
  ["stl", "model/stl"],
]);
const MAX_UPLOAD = 40 * 1024 * 1024;
const ID = "[0-9a-f]{32}";
const VIEW = new RegExp(`^/m/(${ID})$`);
const FILE = new RegExp(`^/f/(${ID})/model\\.(glb|usdz|obj|stl)$`);

class UploadError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

function failure(status, error) {
  return Response.json({ error }, { status, headers: { "Cache-Control": "no-store" } });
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

async function readUpload(request) {
  if (Number(request.headers.get("Content-Length")) > MAX_UPLOAD) {
    throw new UploadError(413, "Models must be 40 MiB or smaller in total.");
  }
  const contentType = request.headers.get("Content-Type") ?? "";
  const multipart = /^multipart\/form-data(?:;|$)/i.test(contentType);
  const format = request.headers.get("X-Model-Format")?.toLowerCase();
  if (!multipart && !TYPES.has(format)) {
    throw new UploadError(415, "Upload GLB, USDZ, OBJ or STL.");
  }
  const chunks = [];
  const reader = request.body?.getReader();
  let size = 0;
  if (reader) {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > MAX_UPLOAD) {
        await reader.cancel();
        throw new UploadError(413, "Models must be 40 MiB or smaller in total.");
      }
      chunks.push(value);
    }
  }
  if (!size) throw new UploadError(400, "Upload is empty.");
  const body = new Blob(chunks);
  if (!multipart) return new Map([[format, body]]);

  let form;
  try {
    form = await new Response(body, { headers: { "Content-Type": contentType } }).formData();
  } catch {
    throw new UploadError(400, "Invalid multipart upload.");
  }
  const files = new Map();
  for (const [name, file] of form) {
    if (!TYPES.has(name) || typeof file === "string" || !file.size || files.has(name)) {
      throw new UploadError(400, "Supply at most one non-empty file for each supported format.");
    }
    files.set(name, file);
  }
  if (!files.size) throw new UploadError(400, "Upload is empty.");
  return files;
}

async function matchesFormat(format, file) {
  const header = new DataView(await file.slice(0, 84).arrayBuffer());
  switch (format) {
    case "glb":
      return header.byteLength >= 12 && header.getUint32(0) === 0x676c5446 &&
        header.getUint32(4, true) === 2 && header.getUint32(8, true) === file.size;
    case "usdz":
      return header.byteLength >= 30 && header.getUint32(0) === 0x504b0304;
    case "stl":
      if (header.byteLength === 84 && 84 + 50 * header.getUint32(80, true) === file.size) return true;
      return /^\s*solid(?:[ \t][^\r\n]*)?\r?\n[ \t\r\n]*facet[ \t]+normal[ \t]+/i.test(await file.slice(0, 65536).text());
    case "obj":
      return /^[ \t]*v(?:[ \t]+[+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?){3}(?=[ \t\r\n]|$)/im.test(
        await file.slice(0, 65536).text());
    default:
      return false;
  }
}

async function upload(request, env) {
  if (!await authorized(request, env.UPLOAD_TOKEN)) return failure(401, "An upload token is required.");
  const files = await readUpload(request);
  for (const [format, file] of files) {
    if (!await matchesFormat(format, file)) return failure(415, `File does not match the ${format.toUpperCase()} format.`);
  }
  const id = crypto.randomUUID().replaceAll("-", "");
  const written = [];
  try {
    for (const [format, file] of files) {
      const key = `${id}/model.${format}`;
      await env.MODELS.put(key, file, { httpMetadata: { contentType: TYPES.get(format) } });
      written.push(key);
    }
    await env.MODELS.put(`${id}/manifest.json`, JSON.stringify([...files.keys()]));
  } catch (error) {
    if (written.length) await env.MODELS.delete(written).catch(() => {});
    throw error;
  }
  return Response.json({ id, url: new URL(`/m/${id}`, request.url).href }, {
    status: 201,
    headers: { "Cache-Control": "no-store" },
  });
}

const fileHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Cache-Control": "public, max-age=3600",
  "X-Content-Type-Options": "nosniff",
};

export default {
  async fetch(request, env) {
    const path = new URL(request.url).pathname;
    try {
      if (request.method === "POST" && path === "/api/upload") return await upload(request, env);
      if (request.method === "GET" && path === "/viewer.mjs") {
        return new Response(viewerScript, {
          headers: { "Content-Type": "text/javascript; charset=utf-8", "X-Content-Type-Options": "nosniff" },
        });
      }
      const view = VIEW.exec(path);
      if (request.method === "GET" && view) {
        const manifest = await env.MODELS.get(`${view[1]}/manifest.json`);
        if (!manifest) return failure(404, "Model not found.");
        const formats = (await manifest.json()).filter(format => TYPES.has(format));
        return viewerPage(view[1], formats);
      }
      const file = FILE.exec(path);
      if (file && (request.method === "GET" || request.method === "HEAD")) {
        const key = `${file[1]}/model.${file[2]}`;
        const head = request.method === "HEAD";
        const object = await (head ? env.MODELS.head(key) : env.MODELS.get(key));
        if (!object) return failure(404, "Model not found.");
        return new Response(head ? null : object.body, {
          headers: { ...fileHeaders, "Content-Type": TYPES.get(file[2]), "Content-Length": String(object.size) },
        });
      }
      return failure(404, "Not found.");
    } catch (error) {
      if (error instanceof UploadError) return failure(error.status, error.message);
      return failure(500, "Couldn't access the model store. Try again later.");
    }
  },
};
