// A request id names one request for as long as the page lives (design.md,
// "Ids, results and staleness"). An answer that waited for its turn when
// CANCEL came goes to the engine under its own id, which counts it stale, and
// never reaches a later request. Ids are 64 bits wide on the wire.
import assert from "node:assert/strict";
import { RocEngineRuntime, PROTOCOL_VERSION } from "../../platform/runtime.mjs";
import { protocolFixtureSection } from "../browser/protocol-fixture.mjs";

const check = (name, test) => {
  try { test(); console.log(`ok   ${name}`); }
  catch (error) { console.log(`FAIL ${name}: ${error.message.split("\n")[0]}`); process.exitCode = 1; }
};

const word = n => [n & 255, (n >>> 8) & 255, (n >>> 16) & 255, n >>> 24];
const wide = n => [...word(n % 2 ** 32), ...word(Math.floor(n / 2 ** 32))];
const part = (tag, bytes) => [tag, ...word(bytes.length), ...bytes];
const declarations = Uint8Array.from([
  ...part(2, word(0)), ...part(5, word(0)), ...part(6, word(0)),
  ...part(10, [110, 1]), ...part(11, word(0)),
  ...protocolFixtureSection,
  ...part(14, [0]), ...part(16, [0, ...word(0)]),
]);

const serviceBatch = (id, kind, ms) => Uint8Array.from([
  0, // batch flags
  32, // FX_SERVICE
  ...wide(id),
  kind & 255, (kind >>> 8) & 255,
  ...word(0), // progress_ms
  ...word(0), // handles count
  ...word(4), // payload len
  ...word(ms),
]);

const TIMER = 3, INTERVAL = 4;

const fixture = () => {
  const memory = new WebAssembly.Memory({ initial: 2 });
  const turns = [];
  const bigTurns = [];
  let cmdLen = 0;
  const x = {
    memory, protocol_version: () => PROTOCOL_VERSION, dbg_ptr: () => 0, dbg_len: () => 0,
    boot_keys() { new Uint8Array(memory.buffer).set(declarations); cmdLen = declarations.length; },
    cmd_ptr: () => 0, cmd_len: () => cmdLen, payload_reserve: () => 65536,
    init() { cmdLen = 0; return 0; }, fault: () => 0, err_ptr: () => 0, err_len: () => 0,
    handles_begin() {}, handles_stage: (_kind, count) => count, handles_tokens: () => 128,
    event_service(id) { assert.equal(typeof id, "bigint"); bigTurns.push(id); turns.push(Number(id)); cmdLen = 0; return 0; },
    handles_released: () => 0, work_len: () => 0, metric: () => 0n, drop() {},
  };
  const events = { addEventListener() {}, removeEventListener() {} };
  const root = {
    nodeType: 1, namespaceURI: "http://www.w3.org/1999/xhtml", prefix: null, localName: "div",
    hasAttributeNS: () => false, ...events, contains: () => false, textContent: "",
  };
  const runtime = new RocEngineRuntime(x, root, {
    manualEffects: true,
    document: { ...events },
    window: { ...events, location: { pathname: "/", search: "", hash: "" } },
    environment: {
      now: () => 123456,
      seed: () => new Uint8Array(16),
      languages: () => ["en-US"],
      timeZone: () => ({ name: "", from_ms: -(2n ** 63n), until_ms: 2n ** 63n - 1n, offsets: [{ from_ms: -(2n ** 63n), minutes: 0 }] }),
    },
  });
  runtime.mount();
  const issue = (id, kind, ms) => {
    const bytes = serviceBatch(id, kind, ms);
    new Uint8Array(memory.buffer).set(bytes);
    cmdLen = bytes.length;
    runtime.applyBatch();
    for (const fx of runtime.fxOut.splice(0)) runtime.perform(fx);
  };
  // Run `during` as if a turn were running, then deliver what waits.
  const whileBusy = during => {
    runtime.busy = true;
    during();
    runtime.busy = false;
    runtime.drainQueue();
    assert.equal(runtime.poisoned, null);
  };
  return { runtime, turns, bigTurns, issue, whileBusy };
};

for (const [name, kind, answer] of [
  ["one-shot", TIMER, (f, id) => f.runtime.runEffect(id)],
  ["subscription", INTERVAL, (f, id) => f.runtime.tick(id)],
]) {
  check(`a waiting ${name} answer keeps its own id when its request is cancelled`, () => {
    const f = fixture(), old = 7, next = 2 ** 32 + 7;
    f.issue(old, kind, 10);
    f.whileBusy(() => {
      answer(f, old);
      f.runtime.perform({ op: "cancel", id: old });
      f.issue(next, TIMER, 20);
    });
    assert.deepEqual(f.turns, [old]);
    assert.equal(f.runtime.runEffect(next), true);
    assert.deepEqual(f.turns, [old, next]);
    f.runtime.unmount();
  });
}

check("a request id of 0 or past the largest exact number is refused", () => {
  const f = fixture();
  for (const id of [0, 2 ** 53]) assert.throws(() => f.issue(id, TIMER, 10), /request id out of range/);
  const maxU64 = Uint8Array.from([0, 32, 255, 255, 255, 255, 255, 255, 255, 255, TIMER, 0, ...word(0), ...word(0), ...word(4), ...word(10)]);
  assert.throws(() => {
    const view = new Uint8Array(f.runtime.x.memory.buffer);
    view.set(maxU64);
    f.runtime.x.cmd_len = () => maxU64.length;
    f.runtime.apply();
  }, /request id out of range/);
});

check("the largest exact request id crosses as a BigInt", () => {
  const f = fixture();
  const maxSafe = Number.MAX_SAFE_INTEGER;
  f.issue(maxSafe, TIMER, 10);
  assert.equal(f.runtime.runEffect(maxSafe), true);
  assert.deepEqual(f.bigTurns, [BigInt(maxSafe)]);
  f.runtime.unmount();
});

check("answers that wait and are not cancelled arrive in order", () => {
  const f = fixture();
  f.issue(1, TIMER, 10);
  f.issue(2, INTERVAL, 10);
  f.whileBusy(() => {
    f.runtime.tick(2);
    f.runtime.runEffect(1);
    f.runtime.tick(2);
  });
  assert.deepEqual(f.turns, [2, 1, 2]);
  assert.deepEqual([...f.runtime.serviceRoutes.keys()], [2]);
  f.runtime.unmount();
});

check("a report of a transfer goes to its request, and leaves it open", () => {
  const f = fixture();
  f.issue(1, TIMER, 10);
  const progress = new Uint8Array(19); progress[0] = 26; progress[1] = 1; progress[2] = 1;
  f.runtime.report(1, progress);
  f.runtime.drainQueue(true);
  assert.equal(f.runtime.poisoned, null);
  assert.equal(f.runtime.serviceRoutes.has(1), true);
  assert.equal(f.runtime.runEffect(1), true);
  assert.deepEqual(f.turns, [1, 1]);
  f.runtime.unmount();
});
