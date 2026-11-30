import assert from "node:assert/strict";
import { appLowering, buildCache, effectiveProfile, profileNotice, parseProfiles } from "../compiler-profile.mjs";

const affected = { compiler: "nightly-2026-11-18-a520eed", target: "wasm32", requested: "dev" };
assert.equal(effectiveProfile(affected), "size");
assert.equal(effectiveProfile({ ...affected, compiler: "nightly-2026-11-19-future" }), "dev");
for (const target of ["arm64mac", "x64musl", "x64mac", "x64win"]) assert.equal(effectiveProfile({ ...affected, target }), "dev");
for (const requested of ["size", "speed"]) assert.equal(effectiveProfile({ ...affected, requested }), requested);
assert.equal(profileNotice(affected), "SKIP wasm32 --opt=dev on nightly-2026-11-18-a520eed: https://github.com/roc-lang/roc/issues/13195; using --opt=size, with every behavior check retained.");
assert.equal(profileNotice({ ...affected, compiler: "nightly-2026-11-19-future" }), "");
for (const invalid of ["a\tb\tc\td", "a\tb\tc\td\t", "a\tb\tc\t\tissue", "a\tb\tc\td\tissue\na\tb\tc\te\tissue"]) assert.throws(() => parseProfiles(invalid));
assert.deepEqual(parseProfiles(""), []);

const fuzz = { compiler: "nightly-2026-11-18-a520eed", target: "native-fuzz", requested: "speed" };
assert.equal(effectiveProfile(fuzz), "size");
assert.equal(effectiveProfile({ ...fuzz, compiler: "nightly-2026-11-19-future" }), "speed");
for (const target of ["arm64mac", "x64musl", "x64mac", "x64win"]) assert.equal(effectiveProfile({ ...fuzz, target }), "speed");
assert.match(profileNotice(fuzz), /issues\/13197; using --opt=size/);

const cache = buildCache("nightly-2026-11-27-f79ae91");
assert.deepEqual(cache.flags, ["--no-cache"]);
assert.match(cache.notice, /issues\/13572; using --no-cache/);
assert.deepEqual(buildCache("nightly-2026-11-28-future"), { flags: [], notice: "" });
console.log("compiler profiles: exact-version scope, effective mode and explicit fallback notice passed");


assert.deepEqual(appLowering("nightly-2026-11-27-f79ae91", "examples/log-explorer/main.roc"), ["--specialize=yes"]);
assert.deepEqual(appLowering("nightly-2026-11-27-f79ae91", "examples/counter/main.roc"), []);
assert.deepEqual(appLowering("nightly-2026-11-28-future", "examples/log-explorer/main.roc"), []);

for (const main of ["tests/apps/workers/main.roc", "tests/apps/deep-payload/main.roc"]) {
  const compiler = "nightly-2026-11-27-f79ae91";
  const dev = { target: "wasm32", opt: "dev" };
  assert.deepEqual(appLowering(compiler, main, dev), ["--specialize=yes"]);
  assert.deepEqual(appLowering(compiler, main, { ...dev, opt: "size" }), []);
  assert.deepEqual(appLowering(compiler, main, { ...dev, target: "arm64mac" }), []);
  assert.deepEqual(appLowering("nightly-next", main, dev), []);
}
