// The `serve` task: serve a directory over HTTP on localhost, with the MIME
// types the site needs (`application/wasm` lets browsers stream-compile the
// apps).
//
//     blueprint run serve [-- [DIR] [--port N]]
//
// Without DIR it serves `dist/` under `/roc-signals/`, the path the site is
// published at, so build it with `blueprint run site -- --base-url
// http://127.0.0.1:8000/roc-signals`. A DIR is served at the root.
import { createServer } from "node:http";
import { readFile, realpath, stat } from "node:fs/promises";
import { extname, join, normalize, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";

const types = {
  ".html": "text/html; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json",
  ".webmanifest": "application/manifest+json",
  ".map": "application/json",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".webp": "image/webp",
  ".ico": "image/x-icon",
  ".wasm": "application/wasm",
  ".txt": "text/plain; charset=utf-8",
  ".csv": "text/csv; charset=utf-8",
  ".md": "text/markdown; charset=utf-8",
  ".pdf": "application/pdf",
  ".ttf": "font/ttf",
  ".woff2": "font/woff2",
  ".webm": "video/webm",
  ".mp4": "video/mp4",
  ".m4a": "audio/mp4",
  ".mp3": "audio/mpeg",
  ".ogg": "audio/ogg",
  ".ogv": "video/ogg",
  ".oga": "audio/ogg",
  ".wav": "audio/wav",
};

const MAX_RANGE_HEADER_BYTES = 64;
const MAX_SAFE_BIGINT = BigInt(Number.MAX_SAFE_INTEGER);

function parseDecimal(digits) {
  if (digits.length === 0) return null;
  const value = BigInt(digits);
  if (value > MAX_SAFE_BIGINT) return null;
  return Number(value);
}

// Bounded parser for a single HTTP byte range (`bytes=start-end`, `bytes=start-`,
// `bytes=-suffix`). Malformed, multi-range, reversed, unknown-unit, or over-bound
// headers are ignored so the server falls back to `200 OK` per RFC 9110.
export function parseByteRange(rawHeader) {
  if (rawHeader === undefined) return { kind: "none" };
  if (typeof rawHeader !== "string" || Buffer.byteLength(rawHeader, "utf8") > MAX_RANGE_HEADER_BYTES) {
    return { kind: "ignored" };
  }
  const trimmed = rawHeader.replace(/^[ \t]+|[ \t]+$/g, "");
  if (trimmed.length < 7 || trimmed.slice(0, 6).toLowerCase() !== "bytes=") {
    return { kind: "ignored" };
  }
  const spec = trimmed.slice(6);
  const match = /^(\d*)-(\d*)$/.exec(spec);
  if (!match) return { kind: "ignored" };
  const [, firstStr, lastStr] = match;
  if (firstStr === "" && lastStr === "") return { kind: "ignored" };
  if (firstStr === "") {
    const suffix = parseDecimal(lastStr);
    if (suffix === null) return { kind: "ignored" };
    return { kind: "suffix", suffix };
  }
  const start = parseDecimal(firstStr);
  if (start === null) return { kind: "ignored" };
  if (lastStr === "") return { kind: "open", start };
  const end = parseDecimal(lastStr);
  if (end === null || end < start) return { kind: "ignored" };
  return { kind: "closed", start, end };
}

export function resolveByteRange(parsed, total) {
  if (parsed.kind === "none" || parsed.kind === "ignored") {
    return { kind: "full" };
  }
  if (total === 0) return { kind: "unsatisfiable" };
  const lastByte = total - 1;
  if (parsed.kind === "closed") {
    if (parsed.start >= total) return { kind: "unsatisfiable" };
    return { kind: "partial", start: parsed.start, end: Math.min(parsed.end, lastByte) };
  }
  if (parsed.kind === "open") {
    if (parsed.start >= total) return { kind: "unsatisfiable" };
    return { kind: "partial", start: parsed.start, end: lastByte };
  }
  if (parsed.suffix === 0) return { kind: "unsatisfiable" };
  const start = parsed.suffix >= total ? 0 : total - parsed.suffix;
  return { kind: "partial", start, end: lastByte };
}

export function contentTypeForPath(filePath) {
  return types[extname(filePath).toLowerCase()] ?? "application/octet-stream";
}

function singleRangeHeader(req) {
  let found;
  const raw = req.rawHeaders;
  if (Array.isArray(raw)) {
    for (let i = 0; i < raw.length; i += 2) {
      if (raw[i].toLowerCase() === "range") {
        if (found !== undefined) return { kind: "ignored" };
        found = raw[i + 1];
      }
    }
    return parseByteRange(found);
  }
  return parseByteRange(req.headers?.range);
}

// Create the static HTTP server for `root` mounted under `prefix` (`""` or `"/roc-signals"`).
export function createStaticServer({ root, prefix = "" }) {
  const resolvedRoot = resolve(root);

  // Resolve a request path inside `resolvedRoot`; a directory serves its index.html.
  async function file(urlPath) {
    let path0;
    try {
      path0 = decodeURIComponent(urlPath.split("?")[0]);
    } catch {
      return null;
    }
    if (path0.includes("\0") || path0.includes("\\")) return null;
    if (!path0.startsWith(prefix + "/")) return null;
    const rel = normalize(path0.slice(prefix.length));
    let candidate = join(resolvedRoot, rel);
    if (candidate !== resolvedRoot && !candidate.startsWith(resolvedRoot + sep)) return null;
    const info = await stat(candidate).catch(() => null);
    if (!info) return null;
    if (info.isDirectory()) candidate = join(candidate, "index.html");
    const realRoot = await realpath(resolvedRoot).catch(() => null);
    const realFile = await realpath(candidate).catch(() => null);
    if (!realRoot || !realFile) return null;
    if (realFile !== realRoot && !realFile.startsWith(realRoot + sep)) return null;
    const fileInfo = await stat(realFile).catch(() => null);
    if (!fileInfo?.isFile()) return null;
    return readFile(realFile).then((body) => ({ path: realFile, body })).catch(() => null);
  }

  return createServer(async (req, res) => {
    const method = req.method ?? "GET";
    if (method !== "GET" && method !== "HEAD") {
      const body = Buffer.from("method not allowed\n");
      res.writeHead(405, {
        "content-type": "text/plain",
        allow: "GET, HEAD",
        "content-length": String(body.length),
      });
      res.end(body);
      return;
    }
    const isHead = method === "HEAD";
    const found = await file(req.url ?? "/");
    if (!found) {
      const body = Buffer.from("not found\n");
      res.writeHead(404, {
        "content-type": "text/plain",
        "content-length": String(body.length),
      });
      if (isHead) res.end();
      else res.end(body);
      return;
    }
    const contentType = contentTypeForPath(found.path);
    const total = found.body.length;
    const resolved = resolveByteRange(singleRangeHeader(req), total);
    if (resolved.kind === "unsatisfiable") {
      res.writeHead(416, {
        "content-type": contentType,
        "accept-ranges": "bytes",
        "content-range": `bytes */${total}`,
        "content-length": "0",
      });
      res.end();
      return;
    }
    if (resolved.kind === "partial") {
      const slice = found.body.subarray(resolved.start, resolved.end + 1);
      res.writeHead(206, {
        "content-type": contentType,
        "accept-ranges": "bytes",
        "content-range": `bytes ${resolved.start}-${resolved.end}/${total}`,
        "content-length": String(slice.length),
      });
      if (isHead) res.end();
      else res.end(slice);
      return;
    }
    res.writeHead(200, {
      "content-type": contentType,
      "accept-ranges": "bytes",
      "content-length": String(total),
    });
    if (isHead) res.end();
    else res.end(found.body);
  });
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const args = process.argv.slice(2).filter((a) => a !== "--");
  let port = 8000;
  let dir = null;
  for (let i = 0; i < args.length; i += 1) {
    if (args[i] === "--port") port = Number(args[++i]);
    else dir = args[i];
  }
  const prefix = dir === null ? "/roc-signals" : "";
  dir ??= "dist";
  const root = resolve(dir);

  const server = createStaticServer({ root, prefix });
  server.listen(port, "127.0.0.1", () => {
    const bound = server.address().port;
    console.log(`serving ${root} at http://127.0.0.1:${bound}${prefix}/`);
  });
}
