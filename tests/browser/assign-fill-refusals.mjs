// Both native runner and Chrome replay must refuse malformed, rewritten,
// off-step, read-only and disabled assignment-control fills with positioned
// step failures.
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { parseArgs } from "./args.mjs";

const opts = parseArgs(process.argv.slice(2), ["native"], ["native", "wasm", "runtime"]);
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "roc-signals-assign-fill-"));
const cases = [
  ["bad-date", "cannot hold \"2025-02-29\":"],
  ["bad-week", "cannot hold \"2025-W53\":"],
  ["non-canonical-dtl", "cannot hold \"2026-01-02 03:04\":"],
  ["zero-seconds-dtl", "cannot hold \"2026-01-02T03:04:00\":"],
  ["uppercase-color", "cannot hold \"#ABCDEF\":"],
  ["odd-range-step", "cannot hold \"4\":"],
  ["readonly-date", "is read-only"],
  ["disabled-date", "is disabled"],
];
const fixtures = cases.map(([name]) => path.join(root, `tests/fixtures/assign-fill/${name}.scm`));
const run = (program, args) => {
  const result = spawnSync(program, args, { cwd: root, encoding: "utf8" });
  assert.ifError(result.error);
  assert.equal(result.signal, null, result.stderr);
  return result;
};
const validate = (result) => {
  assert.equal(result.status, 1, result.stderr);
  const rows = result.stdout.trim().split("\n").map(JSON.parse);
  assert.equal(rows.length, cases.length, result.stdout);
  rows.forEach((row, i) => {
    assert.equal(row.protocol, "roc-signals/spec-result/v2");
    assert.equal(row.status, "failed", JSON.stringify(row));
    assert.equal(row.failure.phase, "step");
    assert.equal(row.failure.kind, "assertion");
    assert.equal(row.failure.step, 0);
    assert.ok(row.failure.message.includes(":4:5: fill:"), JSON.stringify(row));
    assert.ok(row.failure.message.includes(cases[i][1]), JSON.stringify(row));
    assert.ok(row.id.endsWith(cases[i][0]), row.id);
  });
};
try {
  validate(run(opts.native, fixtures));
  const emitted = run(opts.native, ["--emit-steps", ...fixtures]);
  assert.equal(emitted.status, 0, emitted.stderr);
  const steps = path.join(temporary, "steps.jsonl");
  fs.writeFileSync(steps, emitted.stdout);
  validate(run(process.execPath, [path.join(root, "tests/browser/replay.mjs"), "--wasm", opts.wasm, "--runtime", opts.runtime, "--steps", steps, "--chrome", opts.chrome, "--json-lines"]));
  console.log(`assign-fill refusals: both native and Chrome refused all ${cases.length} cases`);
} finally {
  fs.rmSync(temporary, { recursive: true, force: true });
}
