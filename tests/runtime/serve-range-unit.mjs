// Byte-exact HTTP range, HEAD, MIME-type and path-containment contract tests
// for the static development server (`www/serve.mjs`). Exercises the real
// server process over raw TCP sockets so header lines, empty HEAD bodies and
// non-normalized traversal paths are checked on the wire.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { createStaticServer } from "../../www/serve.mjs";

const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const serveScript = path.join(repo, "www/serve.mjs");
const fixturesDir = path.join(repo, "tests/apps/startup-corpus/public");
const webm = fs.readFileSync(path.join(fixturesDir, "startup.webm"));
assert.equal(webm.length, 1600, "startup.webm fixture must be 1600 bytes");

function startServer(dir) {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [serveScript, dir, "--port", "0"], {
      stdio: ["ignore", "pipe", "pipe"],
    });
    let out = "";
    let err = "";
    const timer = setTimeout(() => {
      child.kill("SIGKILL");
      reject(new Error(`www/serve.mjs did not start within 10s (stdout=${out}, stderr=${err})`));
    }, 10000);
    child.stdout.on("data", (chunk) => {
      out += chunk.toString();
      const match = /http:\/\/127\.0\.0\.1:(\d+)\//.exec(out);
      if (match) {
        clearTimeout(timer);
        resolve({ child, port: Number(match[1]) });
      }
    });
    child.stderr.on("data", (chunk) => {
      err += chunk.toString();
    });
    child.on("exit", (code) => {
      clearTimeout(timer);
      reject(new Error(`www/serve.mjs exited early (${code}): ${err || out}`));
    });
  });
}

function stopServer(child) {
  return new Promise((resolve) => {
    if (child.exitCode !== null || child.killed) {
      resolve();
      return;
    }
    child.once("exit", () => resolve());
    child.kill("SIGTERM");
    setTimeout(() => child.kill("SIGKILL"), 2000).unref();
  });
}

function rawRequest(port, rawHttp) {
  return new Promise((resolve, reject) => {
    const socket = net.connect(port, "127.0.0.1", () => socket.write(rawHttp));
    const chunks = [];
    socket.on("data", (chunk) => chunks.push(chunk));
    socket.on("end", () => {
      const response = Buffer.concat(chunks);
      const split = response.indexOf("\r\n\r\n");
      assert.ok(split >= 0, "HTTP response must include header terminator");
      const headText = response.subarray(0, split).toString("latin1");
      const lines = headText.split("\r\n");
      const statusMatch = /^HTTP\/1\.\d (\d{3}) /.exec(lines[0]);
      assert.ok(statusMatch, `malformed status line: ${lines[0]}`);
      const status = Number(statusMatch[1]);
      const headers = Object.create(null);
      for (const line of lines.slice(1)) {
        const colon = line.indexOf(":");
        assert.ok(colon > 0, `malformed header line: ${line}`);
        headers[line.slice(0, colon).toLowerCase()] = line.slice(colon + 1).trim();
      }
      resolve({ status, headers, body: response.subarray(split + 4) });
    });
    socket.on("error", reject);
  });
}

function request(port, method, target, extraHeaders = []) {
  const lines = [
    `${method} ${target} HTTP/1.1`,
    `Host: 127.0.0.1:${port}`,
    "Connection: close",
    ...extraHeaders,
    "",
    "",
  ];
  return rawRequest(port, lines.join("\r\n"));
}

let checks = 0;

// 1. Test against tests/apps/startup-corpus/public (real startup.webm fixture).
const fixturesServer = await startServer(fixturesDir);
try {
  const { port } = fixturesServer;

  // Ordinary 200 response with Accept-Ranges and video/webm content type.
  {
    const res = await request(port, "GET", "/startup.webm");
    assert.equal(res.status, 200);
    assert.equal(res.headers["content-type"], "video/webm");
    assert.equal(res.headers["accept-ranges"], "bytes");
    assert.equal(res.headers["content-length"], "1600");
    assert.equal(res.headers["content-range"], undefined);
    assert.equal(Buffer.compare(res.body, webm), 0);
    checks++;
  }

  // Issue #297 reproduction: open-ended range bytes=470- -> 206, 1130 bytes.
  {
    const res = await request(port, "GET", "/startup.webm", ["Range: bytes=470-"]);
    assert.equal(res.status, 206);
    assert.equal(res.headers["content-type"], "video/webm");
    assert.equal(res.headers["accept-ranges"], "bytes");
    assert.equal(res.headers["content-range"], "bytes 470-1599/1600");
    assert.equal(res.headers["content-length"], "1130");
    assert.equal(Buffer.compare(res.body, webm.subarray(470)), 0);
    checks++;
  }

  // Prefix, single-byte, clamped-end, full-range, suffix and case-insensitive ranges.
  const partialCases = [
    ["bytes=0-99", 0, 99],
    ["bytes=0-0", 0, 0],
    ["bytes=1599-1599", 1599, 1599],
    ["bytes=1500-9999", 1500, 1599],
    ["bytes=0-1599", 0, 1599],
    ["bytes=0-", 0, 1599],
    ["bytes=-100", 1500, 1599],
    ["bytes=-1600", 0, 1599],
    ["bytes=-5000", 0, 1599],
    ["  BYTES=10-19\t", 10, 19],
  ];
  for (const [header, start, end] of partialCases) {
    const expected = webm.subarray(start, end + 1);
    const res = await request(port, "GET", "/startup.webm", [`Range: ${header}`]);
    assert.equal(res.status, 206, header);
    assert.equal(res.headers["content-type"], "video/webm", header);
    assert.equal(res.headers["accept-ranges"], "bytes", header);
    assert.equal(res.headers["content-range"], `bytes ${start}-${end}/1600`, header);
    assert.equal(res.headers["content-length"], String(expected.length), header);
    assert.equal(Buffer.compare(res.body, expected), 0, header);
    checks++;
  }

  // HEAD responses must carry exact status/headers and zero body bytes on the wire.
  {
    const headFull = await request(port, "HEAD", "/startup.webm");
    assert.equal(headFull.status, 200);
    assert.equal(headFull.headers["content-type"], "video/webm");
    assert.equal(headFull.headers["accept-ranges"], "bytes");
    assert.equal(headFull.headers["content-length"], "1600");
    assert.equal(headFull.body.length, 0);
    checks++;

    const headPartial = await request(port, "HEAD", "/startup.webm", ["Range: bytes=470-"]);
    assert.equal(headPartial.status, 206);
    assert.equal(headPartial.headers["content-type"], "video/webm");
    assert.equal(headPartial.headers["accept-ranges"], "bytes");
    assert.equal(headPartial.headers["content-range"], "bytes 470-1599/1600");
    assert.equal(headPartial.headers["content-length"], "1130");
    assert.equal(headPartial.body.length, 0);
    checks++;

    const headUnsatisfiable = await request(port, "HEAD", "/startup.webm", ["Range: bytes=1600-"]);
    assert.equal(headUnsatisfiable.status, 416);
    assert.equal(headUnsatisfiable.headers["accept-ranges"], "bytes");
    assert.equal(headUnsatisfiable.headers["content-range"], "bytes */1600");
    assert.equal(headUnsatisfiable.headers["content-length"], "0");
    assert.equal(headUnsatisfiable.body.length, 0);
    checks++;

    const headMissing = await request(port, "HEAD", "/missing.webm");
    assert.equal(headMissing.status, 404);
    assert.equal(headMissing.body.length, 0);
    checks++;
  }

  // Unsatisfiable single byte ranges -> 416 Range Not Satisfiable with empty body.
  for (const header of ["bytes=1600-", "bytes=1600-1600", "bytes=2000-2100", "bytes=-0"]) {
    const res = await request(port, "GET", "/startup.webm", [`Range: ${header}`]);
    assert.equal(res.status, 416, header);
    assert.equal(res.headers["accept-ranges"], "bytes", header);
    assert.equal(res.headers["content-range"], "bytes */1600", header);
    assert.equal(res.headers["content-length"], "0", header);
    assert.equal(res.body.length, 0, header);
    checks++;
  }

  // Malformed, reversed, multi-range, unknown-unit, overflowing, over-bound
  // and duplicate Range headers are ignored gracefully -> 200 OK full body.
  const ignoredHeaders = [
    ["Range: bytes=abc"],
    ["Range: bytes="],
    ["Range: bytes=-"],
    ["Range: bytes=1-2-3"],
    ["Range: bytes=100-50"],
    ["Range: bytes=0-9, 20-29"],
    ["Range: items=0-9"],
    ["Range: bytes=999999999999999999999-"],
    [`Range: bytes=${"0".repeat(70)}-1`],
    ["Range: bytes=0-9", "Range: bytes=10-19"],
  ];
  for (const headers of ignoredHeaders) {
    const res = await request(port, "GET", "/startup.webm", headers);
    assert.equal(res.status, 200, headers.join("; "));
    assert.equal(res.headers["content-type"], "video/webm", headers.join("; "));
    assert.equal(res.headers["accept-ranges"], "bytes", headers.join("; "));
    assert.equal(res.headers["content-length"], "1600", headers.join("; "));
    assert.equal(res.headers["content-range"], undefined, headers.join("; "));
    assert.equal(Buffer.compare(res.body, webm), 0, headers.join("; "));
    checks++;
  }

  // Non-GET/HEAD methods are refused with 405.
  {
    const res = await request(port, "POST", "/startup.webm", ["Content-Length: 0"]);
    assert.equal(res.status, 405);
    assert.equal(res.headers.allow, "GET, HEAD");
    checks++;
  }

  // Path containment and malformed URL decoding refuse traversal cleanly.
  for (const badPath of ["/../main.roc", "/%2e%2e/main.roc", "/%zz", "/%00", "/%5c..%5cmain.roc"]) {
    const res = await request(port, "GET", badPath);
    assert.equal(res.status, 404, badPath);
    checks++;
  }

  // Ordinary static assets preserve their content types and Accept-Ranges.
  {
    const html = await request(port, "GET", "/startup-frame.html");
    assert.equal(html.status, 200);
    assert.equal(html.headers["content-type"], "text/html; charset=utf-8");
    assert.equal(html.headers["accept-ranges"], "bytes");
    checks++;

    const svg = await request(port, "GET", "/startup-image.svg");
    assert.equal(svg.status, 200);
    assert.equal(svg.headers["content-type"], "image/svg+xml");
    assert.equal(svg.headers["accept-ranges"], "bytes");
    checks++;
  }
} finally {
  await stopServer(fixturesServer.child);
}

// 2. Test empty files, all media MIME types, directory index.html and symlink containment.
const tempRoot = fs.mkdtempSync(path.join(os.tmpdir(), "signals-serve-range-"));
const tempPublic = path.join(tempRoot, "public");
fs.mkdirSync(tempPublic);
fs.writeFileSync(path.join(tempRoot, "secret.txt"), "secret\n");
fs.writeFileSync(path.join(tempPublic, "index.html"), "<!doctype html><title>ok</title>\n");
fs.writeFileSync(path.join(tempPublic, "empty.webm"), Buffer.alloc(0));
fs.symlinkSync(path.join(tempRoot, "secret.txt"), path.join(tempPublic, "escape.txt"));

const mediaTypes = [
  ["clip.webm", "video/webm"],
  ["CLIP.WEBM", "video/webm"],
  ["movie.mp4", "video/mp4"],
  ["track.m4a", "audio/mp4"],
  ["song.mp3", "audio/mpeg"],
  ["sound.ogg", "audio/ogg"],
  ["video.ogv", "video/ogg"],
  ["voice.oga", "audio/ogg"],
  ["tone.wav", "audio/wav"],
];
for (const [name] of mediaTypes) {
  fs.writeFileSync(path.join(tempPublic, name), Buffer.from("media-bytes"));
}

const tempServer = await startServer(tempPublic);
try {
  const { port } = tempServer;

  // Empty file: 200 when unranged or malformed, 416 when ranged.
  {
    const full = await request(port, "GET", "/empty.webm");
    assert.equal(full.status, 200);
    assert.equal(full.headers["content-type"], "video/webm");
    assert.equal(full.headers["accept-ranges"], "bytes");
    assert.equal(full.headers["content-length"], "0");
    assert.equal(full.body.length, 0);
    checks++;

    for (const header of ["bytes=0-0", "bytes=0-", "bytes=-1", "bytes=-0"]) {
      const ranged = await request(port, "GET", "/empty.webm", [`Range: ${header}`]);
      assert.equal(ranged.status, 416, `empty ${header}`);
      assert.equal(ranged.headers["content-range"], "bytes */0", `empty ${header}`);
      assert.equal(ranged.headers["accept-ranges"], "bytes", `empty ${header}`);
      assert.equal(ranged.headers["content-length"], "0", `empty ${header}`);
      assert.equal(ranged.body.length, 0, `empty ${header}`);
      checks++;
    }

    const malformed = await request(port, "GET", "/empty.webm", ["Range: bytes=abc"]);
    assert.equal(malformed.status, 200);
    assert.equal(malformed.headers["content-length"], "0");
    assert.equal(malformed.body.length, 0);
    checks++;
  }

  // Native media MIME types (including case-insensitive extensions).
  for (const [name, expectedType] of mediaTypes) {
    const res = await request(port, "GET", `/${name}`);
    assert.equal(res.status, 200, name);
    assert.equal(res.headers["content-type"], expectedType, name);
    assert.equal(res.headers["accept-ranges"], "bytes", name);
    checks++;
  }

  // Directory serves index.html.
  {
    const index = await request(port, "GET", "/");
    assert.equal(index.status, 200);
    assert.equal(index.headers["content-type"], "text/html; charset=utf-8");
    assert.equal(index.headers["accept-ranges"], "bytes");
    assert.equal(index.body.toString(), "<!doctype html><title>ok</title>\n");
    checks++;
  }

  // Symlink escaping the served root is refused with 404.
  {
    const escaped = await request(port, "GET", "/escape.txt");
    assert.equal(escaped.status, 404);
    checks++;
  }
} finally {
  await stopServer(tempServer.child);
  fs.rmSync(tempRoot, { recursive: true, force: true });
}

// 3. Test mounted-prefix mode (`/roc-signals`, the default `blueprint run serve` layout).
const prefixedServer = createStaticServer({ root: fixturesDir, prefix: "/roc-signals" });
await new Promise((resolve) => prefixedServer.listen(0, "127.0.0.1", resolve));
try {
  const { port } = prefixedServer.address();
  const res = await request(port, "GET", "/roc-signals/startup.webm", ["Range: bytes=470-"]);
  assert.equal(res.status, 206);
  assert.equal(res.headers["content-type"], "video/webm");
  assert.equal(res.headers["accept-ranges"], "bytes");
  assert.equal(res.headers["content-range"], "bytes 470-1599/1600");
  assert.equal(res.headers["content-length"], "1130");
  assert.equal(Buffer.compare(res.body, webm.subarray(470)), 0);
  checks++;

  assert.equal((await request(port, "GET", "/startup.webm")).status, 404);
  assert.equal((await request(port, "GET", "/roc-signals/../main.roc")).status, 404);
  checks += 2;
} finally {
  await new Promise((resolve) => prefixedServer.close(resolve));
}

console.log(`serve-range: ${checks} byte-exact HTTP checks passed`);
