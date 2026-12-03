// Install the app from its compiled manifest and let Chrome launch a real
// file through launchQueue. Always uninstall the fixture from the test profile.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { launch } from "./cdp.mjs";
import { parseArgs, runtimeFiles } from "./args.mjs";

const options = parseArgs(process.argv.slice(2), ["runner"], ["wasm", "runtime", "runner"]);
const native = spawnSync(options.runner, ["--handoff-manifest"], { encoding: "utf8" });
if (native.error) throw native.error;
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
const origin = `http://127.0.0.1:${server.address().port}`;
const manifestId = new URL(manifest.id ?? manifest.start_url, origin).href;
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), "roc-signals-handoff-file-"));
const file = path.join(scratch, "notes.example");
// Installing and launching the app integrates it with the desktop: on Linux
// Chrome writes a .desktop entry, icons and MIME types through xdg-utils
// under XDG_DATA_HOME and XDG_CONFIG_HOME. Give it a private, complete pair
// of directories in the scratch folder, so the test never writes into the
// user's own home and xdg-utils never fails on a directory a fresh machine
// lacks (a CI runner has no ~/.local/share/icons/hicolor).
const desktop = { XDG_DATA_HOME: path.join(scratch, "data"), XDG_CONFIG_HOME: path.join(scratch, "config") };
for (const dir of ["icons/hicolor", "applications", "mime/packages"]) fs.mkdirSync(path.join(desktop.XDG_DATA_HOME, dir), { recursive: true });
fs.mkdirSync(desktop.XDG_CONFIG_HOME, { recursive: true });
let browser;
let installed = false;
// Target.closeTarget answers once Chrome has begun closing the page, not once
// its tab is gone. A launch the app's launch_handler (focus-existing) sends to
// an existing client can pick that closing tab, which is then destroyed under
// it: Chrome answers "Failed to launch" with no page. Wait until the page has
// left Chrome's targets before the next launch.
async function close(page) {
  await page.closeTarget();
  const deadline = Date.now() + 10000;
  while ((await browser.send("Target.getTargets")).targetInfos.some(({ targetId }) => targetId === page.targetId)) {
    assert.ok(Date.now() < deadline, `the page ${page.targetId} was still open 10 s after Target.closeTarget`);
    await new Promise(resolve => setTimeout(resolve, 20));
  }
}
let chromeLog = "";
try {
  fs.writeFileSync(file, "Example document");
  // Chrome's own log is the only account of why an app launch did not
  // produce a page; keep its tail to print when the test fails.
  browser = await launch({ executablePath: options.chrome, pipe: true, args: ["--enable-logging=stderr"], env: desktop });
  browser.child.stderr.on("data", data => {
    chromeLog = (chromeLog + data).slice(-65536);
  });
  const { targetId } = await browser.send("Target.createTarget", { url: "about:blank" });
  const installPage = await browser.attachPage(targetId);
  await installPage.goto(manifestId);

  const fileAction = manifest.file_handlers[0].action;
  assert.equal(fileAction, "/open/?roc-handoff=project");
  assert.deepEqual(manifest.file_handlers[0].accept, { "application/example": [".example"] });
  assert.equal(manifest.file_handlers[0].launch_type, "single-client");
  assert.deepEqual(manifest.launch_handler, { client_mode: "focus-existing" });
  const protocol = manifest.protocol_handlers[0];
  assert.equal(protocol.protocol, "web+example");
  assert.equal(protocol.url, "/open/?roc-link=deep&u=%s");
  assert.equal(new URL(fileAction, origin).pathname, new URL(protocol.url, origin).pathname);

  const chromium = await installPage.send("Page.getAppManifest");
  assert.deepEqual(chromium.errors, []);
  assert.equal(chromium.manifest.launchHandler.clientMode, "kFocusExisting");
  assert.equal(chromium.manifest.protocolHandlers[0].protocol, "web+example");
  assert.deepEqual((await installPage.send("Page.getInstallabilityErrors")).installabilityErrors, []);
  await installPage.send("PWA.install", { manifestId });
  installed = true;
  const osState = await browser.send("PWA.getOsAppState", { manifestId });
  assert.deepEqual(osState.fileHandlers.map(({ action, accepts }) => ({ action, accepts })), [{
    action: origin + fileAction,
    accepts: [{ mediaType: "application/example", fileExtensions: [".example"] }],
  }]);
  await close(installPage);

  const expectText = (page, id, value) => page.waitForFunction((target, text) =>
    document.querySelector(`[data-testid="${target}"]`)?.textContent === text, { timeout: 10000 }, id, value);
  const { targetIds } = await browser.send("PWA.launchFilesInApp", { manifestId, files: [file] });
  assert.equal(targetIds.length, 1);
  const opened = await browser.attachPage(targetIds[0]);
  await opened.waitForFunction(() => /^notes\.example (writable|read only)$/.test(document.querySelector('[data-testid="status"]')?.textContent), { timeout: 10000 });
  await expectText(opened, "entry", "Opening project…");
  await expectText(opened, "launch-count", "1");
  await expectText(opened, "launch-phase", "AtStart");
  assert.equal(await opened.evaluate(() => location.href), origin + fileAction);
  await opened.send("Page.reload");
  await expectText(opened, "status", "No launch");
  await expectText(opened, "launch-count", "0");
  await close(opened);

  // CDP launches the installed app at the URL produced from Chrome's parsed
  // protocol handler. The real page decodes it and strips just its launch data.
  const cold = protocol.url.replace("%s", encodeURIComponent("web+example:open?id=7")) + "&theme=dark#anchor";
  const link = await browser.send("PWA.launch", { manifestId, url: origin + cold });
  const page = await browser.attachPage(link.targetId);
  await expectText(page, "status", "example:open?id=7");
  await expectText(page, "launch-count", "1");
  await expectText(page, "launch-phase", "AtStart");
  assert.equal(await page.evaluate(() => location.pathname + location.search + location.hash), "/open/?theme=dark#anchor");
  await page.send("Page.reload");
  await expectText(page, "status", "No launch");
  await expectText(page, "launch-count", "0");
  assert.equal(await page.evaluate(() => location.pathname + location.search + location.hash), "/open/?theme=dark#anchor");
  console.log("ok   Chrome installed the generated manifest and delivered file and link handoffs without replay");
} catch (error) {
  const targets = await browser?.send("Target.getTargets").then(({ targetInfos }) => targetInfos.map(({ type, url }) => `${type} ${url}`), () => []);
  // Chrome's web-app internals page keeps each recent web-app command with
  // its debug value: a launch's records say why it produced no page.
  const internals = await (async () => {
    // The default context's profile, which holds the installed app.
    const { targetId } = await browser.send("Target.createTarget", { url: "about:blank" });
    const page = await browser.attachPage(targetId);
    await page.goto("chrome://web-app-internals");
    const json = () => document.querySelector("web-app-internals-app")?.shadowRoot?.querySelector("#json")?.textContent ?? "";
    await page.waitForFunction(`(${json})().includes("Command")`, { timeout: 5000 }).catch(() => {});
    const text = await page.evaluate(json);
    const commands = [];
    const visit = value => {
      if (Array.isArray(value)) value.forEach(visit);
      else if (value && typeof value === "object") {
        if (Array.isArray(value.command_log)) commands.push(...value.command_log);
        else Object.values(value).forEach(visit);
      }
    };
    try {
      visit(JSON.parse(text));
    } catch (_) {
      return text.slice(-16384);
    }
    const relevant = commands.filter(command => /Launch|Install|Synchroniz/.test(command?.["!metadata"]?.["!name"] ?? ""));
    return JSON.stringify(relevant, null, 1).slice(0, 32768);
  })().catch(error => `unavailable: ${error.message}`);
  console.error(`Chrome's targets when the test failed:\n${(targets ?? []).join("\n")}\nThe tail of Chrome's log:\n${chromeLog}\nChrome's web-app commands (launches, installs, OS integration):\n${internals}`);
  throw error;
} finally {
  try {
    if (installed) await browser.send("PWA.uninstall", { manifestId });
  } finally {
    if (browser) await browser.close();
    await new Promise(resolve => server.close(resolve));
    fs.rmSync(scratch, { recursive: true, force: true });
  }
}
