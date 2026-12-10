import assert from "node:assert/strict";
import { appLowering, buildCache, effectiveProfile, profileNotice, parseProfiles, rows } from "../compiler-profile.mjs";

// The checked-in table parses on import; each row names a purpose a lookup reads.
const purposes = ["wasm32", "native-fuzz", "native-walk", "app-build", "app-lowering", "native-lowering", "wasm-dev-lowering"];
for (const row of rows) assert.ok(purposes.includes(row.target), `compiler profile row for ${row.compiler} names no purpose: ${row.target}`);

// The rules, on one row of each kind for a compiler no table names.
const fixture = parseProfiles([
  "nightly-old\twasm32\tdev\tsize\tissue-wasm",
  "nightly-old\tnative-fuzz\tspeed\tsize\tissue-fuzz",
  "nightly-old\tnative-walk\tspeed\tsize\tissue-walk",
  "nightly-old\tapp-build\tcache\t--no-cache\tissue-cache",
  "nightly-old\tapp-lowering\texamples/log-explorer/main.roc\t--specialize=yes\tissue-lowering",
  "nightly-old\tnative-lowering\ttests/apps/native-only/main.roc\t--specialize=yes\tissue-native",
  "nightly-old\twasm-dev-lowering\ttests/apps/workers/main.roc\t--specialize=yes\tissue-stack",
].join("\n"));

const affected = { compiler: "nightly-old", target: "wasm32", requested: "dev" };
assert.equal(effectiveProfile(affected, fixture), "size");
assert.equal(effectiveProfile({ ...affected, compiler: "nightly-next" }, fixture), "dev");
for (const target of ["arm64mac", "x64musl", "x64mac", "x64win"]) assert.equal(effectiveProfile({ ...affected, target }, fixture), "dev");
for (const requested of ["size", "speed"]) assert.equal(effectiveProfile({ ...affected, requested }, fixture), requested);
assert.equal(profileNotice(affected, fixture), "SKIP wasm32 --opt=dev on nightly-old: issue-wasm; using --opt=size, with every behavior check retained.");
assert.equal(profileNotice({ ...affected, compiler: "nightly-next" }, fixture), "");
for (const invalid of ["a\tb\tc\td", "a\tb\tc\td\t", "a\tb\tc\t\tissue", "a\tb\tc\td\tissue\na\tb\tc\te\tissue"]) assert.throws(() => parseProfiles(invalid));
assert.deepEqual(parseProfiles(""), []);

for (const purpose of ["native-fuzz", "native-walk"]) {
  const given = { compiler: "nightly-old", target: purpose, requested: "speed" };
  assert.equal(effectiveProfile(given, fixture), "size");
  assert.equal(effectiveProfile({ ...given, compiler: "nightly-next" }, fixture), "speed");
  for (const target of ["arm64mac", "x64musl", "x64mac", "x64win"]) assert.equal(effectiveProfile({ ...given, target }, fixture), "speed");
}
assert.match(profileNotice({ compiler: "nightly-old", target: "native-fuzz", requested: "speed" }, fixture), /issue-fuzz; using --opt=size/);

const cache = buildCache("nightly-old", fixture);
assert.deepEqual(cache.flags, ["--no-cache"]);
assert.match(cache.notice, /issue-cache; using --no-cache/);
assert.deepEqual(buildCache("nightly-next", fixture), { flags: [], notice: "" });

assert.deepEqual(appLowering("nightly-old", "examples/log-explorer/main.roc", { target: "wasm32", opt: "size" }, fixture), ["--specialize=yes"]);
assert.deepEqual(appLowering("nightly-old", "examples/log-explorer/main.roc", {}, fixture), ["--specialize=yes"]);
assert.deepEqual(appLowering("nightly-old", "tests/apps/native-only/main.roc", { target: "wasm32", opt: "size" }, fixture), []);
assert.deepEqual(appLowering("nightly-old", "tests/apps/native-only/main.roc", { target: "arm64mac", opt: "dev" }, fixture), ["--specialize=yes"]);
assert.deepEqual(appLowering("nightly-old", "examples/counter/main.roc", {}, fixture), []);
assert.deepEqual(appLowering("nightly-next", "examples/log-explorer/main.roc", {}, fixture), []);
const workers = "tests/apps/workers/main.roc";
const dev = { target: "wasm32", opt: "dev" };
assert.deepEqual(appLowering("nightly-old", workers, dev, fixture), ["--specialize=yes"]);
assert.deepEqual(appLowering("nightly-old", workers, { ...dev, opt: "size" }, fixture), []);
assert.deepEqual(appLowering("nightly-old", workers, { ...dev, target: "arm64mac" }, fixture), []);
assert.deepEqual(appLowering("nightly-next", workers, dev, fixture), []);
console.log("compiler profiles: exact-version scope, effective mode and explicit fallback notice passed");
