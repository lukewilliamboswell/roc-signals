// Transport/failure contracts only: these synthetic reports never count as
// actual roc-star replays. Real profiles are compared separately after builds.
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import crypto from "node:crypto";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { validateReport, compareProfiles } from "./check-report.mjs";

const root = fs.mkdtempSync(path.join(os.tmpdir(), "signals-fuzz-report-"));
const helper = fileURLToPath(new URL("./check-report.mjs", import.meta.url));
const host = process.platform === "darwin" ? "arm64mac" : "x64musl";
let checks = 0, serial = 0;
const encode = value => JSON.stringify(value, (_key, item) => typeof item === "bigint" ? JSON.rawJSON(item.toString()) : item);
const write = (file, value) => fs.writeFileSync(file, encode(value));
function fixture({ profile = "fixed-examples-plain", empty = false, large = false, baseline = 0 } = {}) {
  const directory = path.join(root, String(serial++)); fs.mkdirSync(directory);
  const reportDir = path.join(directory, "report"); fs.mkdirSync(reportDir);
  const binary = path.join(directory, "target"); fs.writeFileSync(binary, "synthetic transport fixture, not compiled Roc");
  fs.writeFileSync(path.join(directory, "entry.roc"), "unit fixture, never compiled");
  fs.writeFileSync(path.join(directory, "build.log"), "synthetic compiler log");
  fs.writeFileSync(path.join(directory, "check.log"), "demo: passed (synthetic)");
  const prepared = { format: "roc-star-examples/1", examples: empty ? [] : [{ name: "utf8", revision: "1", bytes: "λ" }, { name: "bytes", revision: "1", bytes: [0, 255] }] };
  const examples = prepared.examples.map((declaration, index) => {
    const input = typeof declaration.bytes === "string" ? Buffer.from(declaration.bytes) : Buffer.from(declaration.bytes);
    const inputFile = path.join(reportDir, `example-${index}.bin`); fs.writeFileSync(inputFile, input);
    const stats = { allocs: large ? 9007199254740993n : 1, reallocs: 0, deallocs: large ? 9007199254740993n : 1, requested_bytes: large ? 18446744073709551615n : 1, entry_live_allocs: 0, entry_live_bytes: 0, exit_live_allocs: 0, exit_live_bytes: 0, peak_live_bytes: 1 };
    if (baseline > 0) Object.assign(stats, {
      // An allocation-free property frees its input while framework metadata
      // remains live. Deliberately vary the baseline: no magic allowance.
      allocs: 0, deallocs: 2, requested_bytes: 0,
      entry_live_allocs: baseline + 2, exit_live_allocs: baseline,
      entry_live_bytes: baseline * 128 + input.length,
      exit_live_bytes: baseline * 128, peak_live_bytes: baseline * 128 + input.length,
    });
    const observations = [{ id: 1, parent_id: 0, name: "$property", occurrence: 1, complete: true, stats }];
    const diagnostics = { format: "roc-star-trace/1", metric_version: "roc-star-allocations/1", metric_valid: true, trace_rules_valid: true, trace_rules_passed: true, capture_complete: true, complete: true, regions: observations, rules: [], events: [{ kind: "begin", sequence: 1 }, { kind: "end", sequence: 2 }], gap: null };
    const worker = { format: "roc-star-worker/1", metric_version: "roc-star-allocations/1", accepted: true, metric_valid: true, trace_rules_passed: true, capture_complete: true, observations, diagnostics };
    write(path.join(reportDir, `example-${index}.json`), worker);
    return { name: declaration.name, revision: declaration.revision, input_sha256: crypto.createHash("sha256").update(input).digest("hex"), input_path: inputFile, outcome: "passed", termination: { exit_code: 0, signal: null, timed_out: false }, finding_kind: null, metric_valid: true, trace_rules_passed: true, capture_complete: true, observations, diagnostics };
  });
  const report = { format: "roc-star-quality/2", metric_version: "roc-star-allocations/1", target: "demo", host_target: host, profile, command: "check", outcome: "passed", baseline_status: "unbaselined", error_message: null, examples, preparation: { status: "passed", termination: { exit_code: 0, signal: null, timed_out: false }, finding_kind: null, error_message: null }, exploration: { status: "not_requested", attempted: 0, accepted: 0, rejected: 0, termination: null, finding_kind: null }, configuration: { invocation_deadline_ms: 1800000, campaign_deadline_ms: null, leak_detection: true, detailed_capture: true, corpus: null, exploration_options: [], performance_options: [] } };
  write(path.join(reportDir, "report.json"), report); write(path.join(reportDir, "prepared-examples.json"), prepared);
  return { directory, reportDir, binary, report, prepared, options: { reportDir, target: "demo", profile, binary, exitCode: 0, hostTarget: host } };
}
async function refused(label, mutate, expected, fixtureOptions) {
  const test = fixture(fixtureOptions); mutate(test);
  write(path.join(test.reportDir, "report.json"), test.report); write(path.join(test.reportDir, "prepared-examples.json"), test.prepared);
  await assert.rejects(() => validateReport(test.options), expected, label); checks++;
}
function cli(test, overrides = {}) {
  const options = { ...test.options, ...overrides };
  const entry = overrides.entry ?? "entry.roc";
  if (entry !== "entry.roc") {
    const source = path.join(test.directory, entry);
    fs.mkdirSync(path.dirname(source), { recursive: true });
    fs.copyFileSync(path.join(test.directory, "entry.roc"), source);
  }
  return spawnSync(process.execPath, [helper,
    "--report-dir", options.reportDir, "--target", options.target, "--profile", options.profile,
    "--binary", options.binary, "--check-exit", String(options.exitCode), "--build-exit", String(overrides.buildExit ?? 0),
    "--build-log", path.join(test.directory, "build.log"), "--check-log", path.join(test.directory, "check.log"),
    "--member-entry", "entry.roc", "--compiler-version", overrides.compilerVersion ?? "unit-test", "--build-cwd", test.directory, "--build-batch-ns", "42", "--check-batch-ns", "7",
    "--requested", overrides.requested ?? "speed",
    "--build-command", "roc", "build", ...(overrides.covered ? ["--fuzz"] : []), `--opt=${overrides.optimizer ?? "speed"}`, ...(overrides.lowering ?? ((overrides.optimizer ?? "speed") === "speed" ? ["--specialize=yes"] : [])), ...(overrides.cacheFlags ?? []), "--timings", entry, `--output=${test.binary}`, ...(overrides.compilerFlags ?? []),
  ], { encoding: "utf8" });
}
try {
  const plain = await validateReport(fixture().options), covered = await validateReport(fixture({ profile: "default" }).options);
  assert.equal(compareProfiles(covered, plain).fixed_examples, 2); checks++;
  const improved = fixture();
  improved.report.baseline_status = "improved";
  write(path.join(improved.reportDir, "report.json"), improved.report);
  assert.equal((await validateReport(improved.options)).fixed_examples, 2); checks++;
  const empty = await validateReport(fixture({ empty: true }).options); assert.equal(empty.fixed_examples, 0); checks++;
  for (const baseline of [3, 17, 111]) {
    const retained = await validateReport(fixture({ baseline }).options);
    const stats = retained.semantics[0].observations[0].stats;
    assert.equal(stats.allocs, 0);
    assert.equal(stats.exit_live_allocs, baseline); checks++;
  }
  // The host checks before input allocation and after the callback, outside
  // the measured region. Releasing an input can hide a leak in region deltas;
  // a host finding still fails even when the region has no net growth.
  await refused("host finding despite falling region gauges", t => {
    t.report.outcome = "finding";
    t.report.examples[0].finding_kind = "leak";
  }, /quality check or baseline failed/, { baseline: 17 });
  await refused("individual host leak despite passed summary", t => {
    t.report.examples[0].finding_kind = "leak";
  }, /utf8: replay failed/, { baseline: 17 });
  await refused("live allocation growth with balanced accounting", t => {
    Object.assign(t.report.examples[0].observations[0].stats, { allocs: 2, exit_live_allocs: 1 });
  }, /outer property grew live allocations or bytes/);
  await refused("live byte growth with valid peak", t => {
    t.report.examples[0].observations[0].stats.exit_live_bytes = 1;
  }, /outer property grew live allocations or bytes/);
  const siblings = fixture();
  for (const [index, example] of siblings.report.examples.entries()) {
    const outer = example.observations[0];
    const extra = [[2, 1, "same", 1], [3, 2, "same", 1], [4, 1, "other", 1], [5, 1, "same", 2], [6, 4, "same", 1]];
    example.observations.push(...extra.map(([id, parent_id, name, occurrence]) => ({ ...structuredClone(outer), id, parent_id, name, occurrence })));
    write(path.join(siblings.reportDir, `example-${index}.json`), { format: "roc-star-worker/1", metric_version: "roc-star-allocations/1", accepted: true, metric_valid: true, trace_rules_passed: true, capture_complete: true, observations: example.observations, diagnostics: example.diagnostics });
  }
  write(path.join(siblings.reportDir, "report.json"), siblings.report);
  await validateReport(siblings.options); checks++;
  siblings.report.examples[0].observations[5].occurrence = 2;
  write(path.join(siblings.reportDir, "report.json"), siblings.report);
  await assert.rejects(() => validateReport(siblings.options), /region occurrence mismatch/); checks++;
  const large = await validateReport(fixture({ large: true }).options);
  assert.equal(large.semantics[0].observations[0].stats.allocs, 9007199254740993n);
  assert.equal(large.semantics[0].observations[0].stats.requested_bytes, 18446744073709551615n); checks++;
  for (const [label, mutate] of [
    ["bad process exit despite passed report", t => { t.options.exitCode = 1; }],
    ["wrong target", t => { t.report.target = "other"; }],
    ["wrong profile", t => { t.report.profile = "default"; }],
    ["wrong host", t => { t.report.host_target = "other"; }],
    ["wrong schema", t => { t.report.format = "future"; }],
    ["baseline changed", t => { t.report.baseline_status = "baseline_changed"; }],
    ["baseline exceeded", t => { t.report.baseline_status = "exceeded"; }],
    ["performance options on fixed replays", t => { t.report.configuration.performance_options = ["max-allocs=0"]; }],
    ["preparation failure", t => { t.report.preparation.status = "failed"; }],
    ["preparation signal", t => { t.report.preparation.termination.signal = 9; }],
    ["preparation timeout", t => { t.report.preparation.termination.timed_out = true; }],
    ["wrong deadline", t => { t.report.configuration.invocation_deadline_ms = 10000; }],
    ["leaks disabled", t => { t.report.configuration.leak_detection = false; }],
    ["exploration requested", t => { t.report.exploration.status = "passed"; }],
    ["missing case", t => { t.report.examples.pop(); }],
    ["extra case", t => { t.report.examples.push(t.report.examples[0]); }],
    ["reordered cases", t => { t.report.examples.reverse(); }],
    ["duplicate declaration", t => { t.prepared.examples[1].name = "utf8"; }],
    ["wrong revision", t => { t.report.examples[0].revision = "2"; }],
    ["wrong input hash", t => { t.report.examples[0].input_sha256 = "0".repeat(64); }],
    ["wrong artifact bytes", t => { fs.writeFileSync(t.report.examples[0].input_path, "wrong"); }],
    ["missing artifact", t => { fs.unlinkSync(t.report.examples[0].input_path); }],
    ["artifact outside report", t => { const file = path.join(t.directory, "outside.bin"); fs.copyFileSync(t.report.examples[0].input_path, file); t.report.examples[0].input_path = file; }],
    ["symlink artifact escape", t => { const file = path.join(t.directory, "outside.bin"); fs.copyFileSync(t.report.examples[0].input_path, file); fs.unlinkSync(t.report.examples[0].input_path); fs.symlinkSync(file, t.report.examples[0].input_path); }],
    ["rejected input", t => { t.report.examples[0].outcome = "rejected"; }],
    ["worker signal", t => { t.report.examples[0].termination.signal = 11; }],
    ["invalid metrics", t => { t.report.examples[0].metric_valid = false; }],
    ["trace failure", t => { t.report.examples[0].trace_rules_passed = false; }],
    ["incomplete capture", t => { t.report.examples[0].capture_complete = false; }],
    ["trace gap", t => { t.report.examples[0].diagnostics.gap = { lost: 1 }; }],
    ["missing detailed events", t => { delete t.report.examples[0].diagnostics.events; }],
    ["allocation imbalance", t => { t.report.examples[0].observations[0].stats.deallocs = 0; }],
    ["U64 overflow", t => { t.report.examples[0].observations[0].stats.requested_bytes = 18446744073709551616n; }],
    ["fractional metric", t => { t.report.examples[0].observations[0].stats.requested_bytes = 1.5; }],
    ["unfinished region", t => { t.report.examples[0].observations[0].complete = false; }],
    ["missing worker", t => { fs.unlinkSync(path.join(t.reportDir, "example-0.json")); }],
  ]) await refused(label, mutate);
  for (const kind of ["malformed", "missing", "oversized"]) {
    const test = fixture(), file = path.join(test.reportDir, "report.json");
    if (kind === "malformed") fs.writeFileSync(file, "{");
    else if (kind === "missing") fs.unlinkSync(file);
    else fs.truncateSync(file, 32 * 1024 * 1024 + 1);
    await assert.rejects(() => validateReport(test.options), undefined, kind); checks++;
  }
  const different = structuredClone(plain); different.inventory[0].revision = "2";
  assert.throws(() => compareProfiles(covered, different)); checks++;
  const differentWork = structuredClone(plain); differentWork.semantics[0].observations[0].stats.requested_bytes = 2;
  assert.throws(() => compareProfiles(covered, differentWork)); checks++;
  // The executable facade must propagate failures even when a target file and
  // a plausible passed report exist, and retain the original evidence.
  for (const [overrides, expected] of [[{}, 0], [{ exitCode: 1 }, 1], [{ buildExit: 1 }, 1], [{ covered: true }, 1]]) {
    const test = fixture(), before = fs.readFileSync(path.join(test.reportDir, "report.json"));
    const result = cli(test, overrides); assert.equal(result.status, expected, result.stderr);
    assert.equal(JSON.parse(fs.readFileSync(path.join(test.directory, "validation.json"))).passed, expected === 0);
    assert.ok(fs.readFileSync(path.join(test.reportDir, "report.json")).equals(before)); checks++;
  }
  // Compatibility selects a compiler profile, never fewer replay cases: a
  // compiler with no native-fuzz row in cli/compiler-profiles.tsv must build
  // at speed, so a size build recorded for it fails.
  for (const [compilerVersion, optimizer, cacheFlags, expected] of [
    ["nightly-next", "size", [], 1],
    ["nightly-2026-12-09-43f9ac8", "size", ["--no-cache"], 0],
    ["nightly-2026-12-09-43f9ac8", "size", [], 1],
  ]) {
    const test = fixture({ profile: "fixed-examples-plain-size" });
    const result = cli(test, { compilerVersion, optimizer, cacheFlags });
    assert.equal(result.status, expected, result.stderr);
    const validation = JSON.parse(fs.readFileSync(path.join(test.directory, "validation.json")));
    assert.equal(validation.passed, expected === 0);
    if (expected === 0) assert.equal(validation.build.optimizer, "size");
    checks++;
  }
  // A development build passes only where the run asked for one, and its
  // report carries its own profile, so it never stands for the speed build.
  for (const [profile, requested, optimizer, expected] of [
    ["fixed-examples-plain-dev", "dev", "dev", 0],
    ["fixed-examples-plain-dev", "speed", "dev", 1],
    ["fixed-examples-plain", "dev", "dev", 1],
    ["fixed-examples-plain", "speed", "dev", 1],
    ["fixed-examples-plain-size", "size", "size", 1],
  ]) {
    const result = cli(fixture({ profile }), { requested, optimizer });
    assert.equal(result.status, expected, result.stderr); checks++;
  }
  // A general speed build passes only where the run asked for one, and its
  // report says so in its profile, so it never stands for a specialized one.
  const generalProfile = "fixed-examples-plain-speed-specialize-no", noSpecialize = ["--specialize=no"];
  for (const [profile, requested, lowering, expected] of [
    [generalProfile, "speed-specialize-no", noSpecialize, 0],
    [generalProfile, "speed-specialize-no", [], 1],
    [generalProfile, "speed", noSpecialize, 1],
    ["fixed-examples-plain", "speed-specialize-no", noSpecialize, 1],
    ["fixed-examples-plain", "speed", noSpecialize, 1],
    ["fixed-examples-plain", "speed", [], 1],
  ]) {
    const test = fixture({ profile }), result = cli(test, { requested, lowering });
    assert.equal(result.status, expected, result.stderr); checks++;
    if (expected === 0) {
      assert.equal(JSON.parse(fs.readFileSync(path.join(test.directory, "validation.json"))).build.lowering, "speed-specialize-no");
      assert.match(result.stdout, /--opt=speed --specialize=no/);
    }
  }
  // The smoke build's flags are exactly the ones its run asked for: an added
  // lowering flag is refused on every compiler and every suite.
  for (const [overrides, status] of [
    [{ entry: "fuzz/suites/FuzzRendering.roc" }, 0],
    [{ entry: "fuzz/suites/FuzzRendering.roc", compilerFlags: ["--specialize=no"] }, 1],
    [{ entry: "fuzz/suites/FuzzLifecycle.roc", compilerFlags: ["--specialize=no"] }, 1],
    [{ entry: "entry.roc", compilerFlags: ["--specialize=no"] }, 1],
  ]) {
    const result = cli(fixture(), overrides);
    assert.equal(result.status, status, result.stderr);
    checks++;
  }
  console.log(`Fixed-report transport contracts: ${checks} checks passed (no Roc compiler or property replay)`);
} finally { fs.rmSync(root, { recursive: true, force: true }); }
