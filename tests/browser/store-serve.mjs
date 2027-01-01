import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import fs from "node:fs/promises";
import path from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { parseArgs } from "./args.mjs";
import { launch } from "./cdp.mjs";

const options = parseArgs(process.argv.slice(2), [], []);
const fixture = "tests/apps/store-reload";
await fs.mkdir(".build", { recursive: true });
const scratch = await fs.mkdtemp(".build/store-serve-");
const cwd = path.join(scratch, "app");
const entry = path.join(cwd, "dev.roc");
let browser;
let server;
try {
  await fs.mkdir(cwd);
  for (const file of ["signals.roc", "Score.roc", "dev.roc"]) {
    await fs.copyFile(path.join(fixture, file), path.join(cwd, file));
  }
  const executable = path.resolve(scratch, process.platform === "win32" ? "signals.exe" : "signals");
  const build = spawn("roc", ["build", "signals.roc", "--output=" + executable], { cwd, stdio: "inherit" });
  const [code, signal] = await once(build, "exit");
  // Roc exits with 2 when it emits a working binary with warnings.
  assert.ok(code === 0 || code === 2, "Roc CLI build failed: " + (signal ?? code));
  server = spawn(executable, ["serve", "--store-reload", "--port", "8173"], { cwd });
  server.stderr.pipe(process.stderr);
  let log = "";
  server.stdout.on("data", chunk => { log += chunk; });
  const deadline = Date.now() + 90000;
  while (!/Serving the app at http:\/\/127\.0\.0\.1:\d+\//.test(log)) {
    if (server.exitCode !== null || Date.now() > deadline) throw new Error("Server startup failed\n" + log);
    await delay(100);
  }
  const url = log.match(/Serving the app at (http:\/\/127\.0\.0\.1:\d+\/)/)[1];
  browser = await launch({ executablePath: options.chrome, pipe: true });
  const page = await browser.newPage();
  await page.goto(url);
  const wait = fn => page.waitForFunction(fn, { timeout: 60000 });
  const save = name => fs.copyFile(path.join(fixture, name + ".roc"), entry);
  const check = async expected => {
    const observed = await page.evaluate(() => {
      const read = id => document.querySelector("[data-testid=" + id + "]").textContent;
      return [window.originalPage, read("count"), read("bonus"), read("score")];
    });
    assert.deepEqual(observed, [true, ...expected]);
    console.log("count, bonus, score", expected);
  };
  await wait(() => document.querySelector("[data-testid=add]"));
  await page.evaluate(() => { window.originalPage = true; });
  const score = path.join(cwd, "Score.roc");
  const source = await fs.readFile(score, "utf8");
  await fs.writeFile(score, source.replace('"Add count"', '"Add count!"'));
  await wait(() => document.querySelector("[data-testid=add]")?.textContent === "Add count!");
  await check(["1", "4", "6"]);
  await page.evaluate(() => {
    document.querySelector("[data-testid=add]").click();
    document.querySelector("[data-testid=add]").click();
    document.querySelector("[data-testid=boost]").click();
  });
  await check(["3", "5", "11"]);
  await save("after");
  await wait(() => document.querySelector("[data-testid=score]")?.textContent === "14");
  await check(["3", "5", "14"]);
  await fs.writeFile(entry, "main =\n");
  await wait(() => document.querySelector("roc-signals-overlay")?.dataset.kind === "build");
  await check(["3", "5", "14"]);
  await save("rejected");
  await wait(() => document.querySelector("roc-signals-overlay")?.dataset.kind === "mount");
  await page.evaluate(() => {
    document.querySelector("roc-signals-overlay").shadowRoot.querySelector("button").click();
    document.querySelector("[data-testid=add]").click();
  });
  await check(["4", "5", "17"]);
  await save("dev");
  await wait(() => document.querySelector("[data-testid=score]")?.textContent === "13");
  await check(["4", "5", "13"]);
  assert.equal(await page.evaluate(() => !!document.querySelector("roc-signals-overlay")), false);
} finally {
  await browser?.close();
  if (server?.pid && server.exitCode === null && server.signalCode === null) {
    server.kill("SIGTERM");
    await once(server, "exit");
  }
  await fs.rm(scratch, { recursive: true, force: true });
}
