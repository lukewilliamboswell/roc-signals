// Check a built release with one Roc compiler before it is published:
//
//     node tests/release/candidate.mjs ROC DIR
//
// DIR holds the assets `scripts/release.roc` wrote (the release workflow's
// `release-candidate` artifact). Every app of the examples archive is checked
// and built for wasm32 by ROC, exactly as `spec.json` names it and as the
// nightly-compatibility runner builds the published archive, and its
// `runtime/check.mjs` case must print what `spec.json` recorded. The engine
// package contract (`engine-package.mjs`) runs on the same archives. Nothing
// is published yet, so a loopback server answers for the platform and engine
// bundles in place of their release URLs, and a fresh package cache makes
// ROC fetch them from it, as a first user's compiler would fetch them.
//
// The release workflow runs it with `roc-stable`, the numbered Roc release
// Blueprint.roc pins, so a release is known to work on both the nightly that
// built it and that release (`blueprint run release-candidate -- DIR`).
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtemp, readdir, readFile, rm } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const [roc, given] = process.argv.slice(2).filter((arg) => arg !== "--");
if (!roc || !given) {
  console.error("usage: node tests/release/candidate.mjs ROC DIR");
  process.exit(2);
}
const dir = resolve(given);
const names = await readdir(dir);
const only = (what, keep) => {
  const found = names.filter(keep);
  assert.equal(found.length, 1, `${dir} must hold exactly one ${what}, found ${JSON.stringify(found)}`);
  return found[0];
};
const examples = only("examples archive", (name) => /^roc-signals-examples-.+\.zip$/.test(name));
const engine = only("engine bundle", (name) => name.startsWith("engine-") && name.endsWith(".tar.zst"));
const work = await mkdtemp(join(tmpdir(), "signals-candidate-"));

function run(program, args, cwd) {
  return new Promise((resolve, reject) => {
    const child = spawn(program, args, { cwd, env: { ...process.env, XDG_CACHE_HOME: join(work, "cache") } });
    let stdout = "";
    let output = "";
    child.stdout.on("data", (data) => {
      stdout += data;
      output += data;
    });
    child.stderr.on("data", (data) => (output += data));
    child.once("error", reject);
    child.once("close", (code) => resolve({ code, stdout, output }));
  });
}

const served = new Map();
let downloads = 0;
const server = createServer((request, response) => {
  const file = served.get(request.url);
  if (!file) {
    response.writeHead(404).end();
    return;
  }
  downloads++;
  response.writeHead(200, { "Content-Length": file.length }).end(file);
});

try {
  const unzipped = await run("unzip", ["-q", join(dir, examples), "-d", work], work);
  assert.equal(unzipped.code, 0, unzipped.output);
  const root = join(work, examples.replace(/\.zip$/, ""));
  const spec = JSON.parse(await readFile(join(root, "spec.json"), "utf8"));
  assert.equal(spec.dependencies.length, 1, "the archived examples depend on the platform bundle alone");
  const [bundleUrl] = spec.dependencies;
  const bundle = basename(new URL(bundleUrl).pathname);
  assert.ok(names.includes(bundle), `${dir} holds no ${bundle}, which spec.json names`);
  const engineUrl = `${dirname(bundleUrl)}/${engine}`;

  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", resolve);
  });
  const loopback = `http://127.0.0.1:${server.address().port}`;
  served.set(`/${bundle}`, await readFile(join(dir, bundle)));
  served.set(`/${engine}`, await readFile(join(dir, engine)));
  const replace = ["--replace-dep", bundleUrl, `${loopback}/${bundle}`, "--replace-dep", engineUrl, `${loopback}/${engine}`];

  const version = await run(roc, ["version"], work);
  assert.equal(version.code, 0, version.output);
  console.log(`release ${spec.release} with ${version.stdout.trim()}`);
  const failures = [];
  for (const [index, app] of spec.apps.entries()) {
    assert.equal(app.target, "wasm32", `${app.path}: only wasm32 cases are archived`);
    const wasm = join(work, `app-${index}.wasm`);
    let built = true;
    for (const args of [
      ["check", app.path, "--no-cache", ...replace],
      ["build", app.path, "--no-cache", "--opt=dev", "--target=wasm32", `--output=${wasm}`, ...(app.build_args ?? []), ...replace],
    ]) {
      const result = await run(roc, args, root);
      if (result.code !== 0) {
        failures.push(`${app.path}: roc ${args[0]} failed (exit ${result.code})\n${result.output.trim()}`);
        built = false;
        break;
      }
    }
    if (!built) continue;
    for (const testCase of app.cases) {
      const argv = app.run.map((arg) => arg.replaceAll("{executable}", wasm).replaceAll("{suite}", root));
      const result = await run(argv[0], [...argv.slice(1), ...testCase.args], join(root, dirname(app.path)));
      if (result.code !== testCase.exit_code || result.stdout !== testCase.stdout) {
        failures.push(`${app.path} [${testCase.name}]: exit ${result.code}, expected ${testCase.exit_code}\n--- expected\n${testCase.stdout}--- printed\n${result.output}`);
      } else {
        console.log(`ok ${app.path} [${testCase.name}]`);
      }
    }
  }
  assert.ok(downloads > 0, "the compiler must fetch the candidate bundles from the loopback server");
  const contract = await run(process.execPath, [join(dirname(fileURLToPath(import.meta.url)), "engine-package.mjs"), roc, join(dir, engine), join(dir, bundle), engineUrl], work);
  if (contract.code !== 0) failures.push(`engine package contract failed (exit ${contract.code})\n${contract.output.trim()}`);
  else console.log(contract.stdout.trim());
  if (failures.length > 0) {
    console.error(failures.join("\n\n"));
    console.error(`release ${spec.release}: ${failures.length} failure(s) with ${version.stdout.trim()}`);
    process.exitCode = 1;
  } else {
    console.log(`release ${spec.release}: ${spec.apps.length} apps and the engine package pass with ${version.stdout.trim()}`);
  }
} finally {
  server.close();
  await rm(work, { recursive: true, force: true });
}
