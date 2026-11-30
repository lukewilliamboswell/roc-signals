// The native runner generates the manifest. Chrome parses it and the real
// module receives the launch records through the standard browser adapter.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import http from "node:http";
import path from "node:path";
import { launch } from "./cdp.mjs";
import { parseArgs, runtimeFiles } from "./args.mjs";

const options = parseArgs(process.argv.slice(2), ["runner"], ["wasm", "runtime", "runner"]);
const native = spawnSync(options.runner, ["--handoff-manifest"], { encoding: "utf8" });
assert.equal(native.status, 0, native.stderr);
const manifest = JSON.parse(native.stdout);
const files = runtimeFiles(options.runtime);
const html = `<!doctype html><html><head>
<link rel="manifest" href="/roc-handoffs.webmanifest">
<title>Handoffs</title>
<script type="module">
  import { captureBrowserHandoffs } from "/handoffs.mjs";
  captureBrowserHandoffs(window);
</script>
</head><body><div id="app"></div>
<script type="module">
  import { mountRocEngineApp } from "/runtime.mjs";
  await mountRocEngineApp({ wasmUrl: "/app.wasm", root: document.querySelector("#app") });
</script></body></html>`;
const server = http.createServer((request, response) => {
  const { pathname } = new URL(request.url, "http://fixture");
  if (pathname === "/roc-handoffs.webmanifest") {
    response.writeHead(200, { "content-type": "application/manifest+json" });
    response.end(native.stdout);
  } else if (pathname === "/app.wasm") {
    response.writeHead(200, { "content-type": "application/wasm" });
    response.end(fs.readFileSync(options.wasm));
  } else if (Object.hasOwn(files, path.basename(pathname))) {
    response.writeHead(200, { "content-type": "text/javascript" });
    response.end(fs.readFileSync(files[path.basename(pathname)]));
  } else if (pathname === "/" || pathname === "/open/") {
    response.writeHead(200, { "content-type": "text/html" });
    response.end(html);
  } else {
    response.writeHead(404);
    response.end();
  }
});
await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
let browser;
try {
  const origin = `http://127.0.0.1:${server.address().port}`;
  browser = await launch({ executablePath: options.chrome });
  const page = await browser.newPage();
  // Broker only OS launch delivery. Chrome still supplies File objects and
  // FileSystemFileHandles, parses the manifest and runs the engine.
  await page.evaluateOnNewDocument(() => {
    const queue = window.launchQueue;
    Object.defineProperty(window, "launchQueue", { value: {
      setConsumer(consumer) { queue?.setConsumer(consumer); window.deliverFixtureLaunch = consumer; },
    } });
  });
  const expectText = async (id, value) => {
    await page.waitForFunction((target, text) =>
      document.querySelector(`[data-testid="${target}"]`)?.textContent === text, { timeout: 5000 }, id, value);
  };
  const fileAction = manifest.file_handlers[0].action;
  assert.equal(fileAction, "/open/?roc-handoff=project");
  assert.deepEqual(manifest.file_handlers[0].accept, { "application/example": [".example"] });
  assert.equal(manifest.file_handlers[0].launch_type, "single-client");
  assert.deepEqual(manifest.launch_handler, { client_mode: "focus-existing" });
  const protocol = manifest.protocol_handlers[0];
  assert.equal(protocol.protocol, "web+example");
  assert.equal(protocol.url, "/open/?roc-link=deep&u=%s");
  assert.equal(new URL(fileAction, origin).pathname, new URL(protocol.url, origin).pathname);

  const cold = protocol.url.replace("%s", encodeURIComponent("web+example:open?id=7")) + "&theme=dark#anchor";
  await page.goto(origin + cold);
  await expectText("entry", "Opening project…");
  await expectText("status", "example:open?id=7");
  await expectText("launch-count", "1");
  assert.equal(await page.evaluate(() => location.pathname + location.search + location.hash), "/open/?theme=dark#anchor");
  const chromium = await page.send("Page.getAppManifest");
  assert.deepEqual(chromium.errors, []);
  assert.equal(chromium.manifest.launchHandler.clientMode, "kFocusExisting");
  assert.equal(chromium.manifest.protocolHandlers[0].protocol, "web+example");

  await page.evaluate(async targetURL => {
    const root = await navigator.storage.getDirectory();
    const handle = await root.getFileHandle("notes.example", { create: true });
    window.deliverFixtureLaunch({ targetURL, files: [handle] });
  }, origin + fileAction + "&theme=dark");
  await expectText("status", "notes.example writable");
  await expectText("launch-count", "2");

  await page.send("Page.reload");
  await expectText("status", "No launch");
  await expectText("launch-count", "0");
  assert.equal(await page.evaluate(() => location.pathname + location.search + location.hash), "/open/?theme=dark#anchor");
  console.log("ok   Chrome accepts the shipped manifest and launches file and link handoffs without replay");
} finally {
  if (browser) await browser.close();
  await new Promise(resolve => server.close(resolve));
}
