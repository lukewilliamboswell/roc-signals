import assert from "node:assert/strict";
import fs from "node:fs/promises";
import http from "node:http";
import { fileURLToPath } from "node:url";
import { parseArgs, runtimeFiles } from "./args.mjs";
import { launch } from "./cdp.mjs";

const variants = ["after", "incompatible", "renamed", "explicit-renamed", "rejected", "production"];
const options = parseArgs(process.argv.slice(2), variants, ["wasm", "runtime", ...variants]);
const assets = new Map(Object.entries({
  ...runtimeFiles(options.runtime),
  "store-reload.mjs": fileURLToPath(new URL("../../cli/store-reload/mount.mjs", import.meta.url)),
  "before.wasm": options.wasm,
  ...Object.fromEntries(variants.map(name => [`${name}.wasm`, options[name]])),
}));
const server = http.createServer(async (request, response) => {
  const name = new URL(request.url, "http://localhost").pathname.slice(1);
  try {
    const body = name ? await fs.readFile(assets.get(name)) : "<!doctype html><div id='container'><div id='app'></div></div>";
    const type = name.endsWith(".wasm") ? "application/wasm" : name ? "text/javascript" : "text/html";
    response.writeHead(200, { "content-type": type });
    response.end(body);
  } catch {
    response.writeHead(404).end();
  }
});
await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
let browser;
try {
  browser = await launch({ executablePath: options.chrome, pipe: true });
  const page = await browser.newPage();
  await page.goto(`http://127.0.0.1:${server.address().port}/`);
  const rendered = await page.evaluate(async () => {
    const { mountDevelopmentStore } = await import("/store-reload.mjs");
    const liveRoot = () => document.querySelector("#app");
    const controller = await mountDevelopmentStore({ root: liveRoot(), wasmUrl: "/before.wasm" });
    const read = selector => liveRoot().querySelector(`[data-testid="${selector}"]`);
    const values = () => ["count", "bonus", "score"].map(name => read(name)?.textContent);
    read("add").click();
    read("add").click();
    read("boost").click();
    const before = values();
    const old = liveRoot();
    const loading = controller.replace("/after.wasm");
    read("boost").click();
    await loading;
    const after = values();
    const fresh = liveRoot() !== old && !old.isConnected;
    const live = liveRoot();
    let fault;
    try { await controller.replace("/rejected.wasm"); }
    catch (error) { fault = error.message; }
    const kept = liveRoot() === live;
    read("add").click();
    const afterRejection = values();

    await controller.replace("/explicit-renamed.wasm");
    const explicitRename = values();
    await controller.replace("/renamed.wasm");
    const renamed = values();

    await controller.replace("/after.wasm");
    await controller.replace("/incompatible.wasm");
    const incompatible = values();
    await controller.replace("/after.wasm");
    const restoredType = values();
    controller.unmount();

    const { mountRocEngineApp } = await import("/runtime.mjs");
    const storageTraffic = [];
    const production = await mountRocEngineApp({
      root: liveRoot(),
      wasmUrl: "/production.wasm",
      sessionStorage: {
        getItem(key) { storageTraffic.push(key); return "999"; },
        setItem(key) { storageTraffic.push(key); },
      },
    });
    const shipping = values();
    read("add").click();
    const shippingEdited = values();
    production.unmount();
    return { before, after, fresh, fault, kept, afterRejection, explicitRename, renamed, incompatible, restoredType, shipping, shippingEdited, storageTraffic };
  });
  assert.deepEqual(rendered, {
    before: ["3", "5", "11"],
    after: ["3", "6", "15"],
    fresh: true,
    fault: "app_crash: the replacement could not mount",
    kept: true,
    afterRejection: ["4", "6", "18"],
    explicitRename: ["4", "6", "18"],
    renamed: ["20", "6", "66"],
    incompatible: ["fresh", "6", "text counter"],
    restoredType: ["10", "6", "36"],
    shipping: ["1", "4", "6"],
    shippingEdited: ["2", "4", "8"],
    storageTraffic: [],
  });
  const shipping = await fs.readFile(options.production);
  assert.equal(shipping.includes("roc-dev-store/"), false, "shipping Wasm omits the reload key namespace");
  console.log("Store reload preserves by nested field path or explicit key and resets only the incompatible cell");
} finally {
  await browser?.close();
  server.closeAllConnections();
  await new Promise(resolve => server.close(resolve));
}
