// Timers and intervals longer than the browser's signed 32-bit timer cap
// (2,147,483,647 ms) are valid wire requests scheduled in bounded chunks
// rather than overflowing or poisoning (issue #274 Section 4).
import assert from "node:assert/strict";
import { RocEngineRuntime, PROTOCOL_VERSION } from "../../platform/runtime.mjs";
import { protocolFixtureSection } from "../browser/protocol-fixture.mjs";

const check = (name, test) => {
  try { test(); console.log(`ok   ${name}`); }
  catch (error) { console.log(`FAIL ${name}: ${error.message.split("\n")[0]}`); process.exitCode = 1; }
};

const word = n => [n & 255, (n >>> 8) & 255, (n >>> 16) & 255, n >>> 24];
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
  ...word(id), ...word(0),
  kind & 255, (kind >>> 8) & 255,
  ...word(0), // progress_ms
  ...word(0), // handles count
  ...word(4), // payload len
  ...word(ms),
]);

const makeFixture = (manualEffects = false) => {
  const memory = new WebAssembly.Memory({ initial: 2 });
  let cmdLen = 0;
  const x = {
    memory, protocol_version: () => PROTOCOL_VERSION, dbg_ptr: () => 0, dbg_len: () => 0,
    boot_keys() { new Uint8Array(memory.buffer).set(declarations); cmdLen = declarations.length; },
    cmd_ptr: () => 0, cmd_len: () => cmdLen, payload_reserve: () => 65536,
    init() { cmdLen = 0; return 0; }, event: () => 0, fault: () => 0, err_ptr: () => 0, err_len: () => 0,
    handles_released: () => 0, work_len: () => 0, metric: () => 0n, drop() {},
  };
  const root = {
    nodeType: 1, namespaceURI: "http://www.w3.org/1999/xhtml", prefix: null, localName: "div",
    hasAttributeNS: () => false, addEventListener() {}, removeEventListener() {},
    contains: () => false, textContent: "",
  };
  const doc = { addEventListener() {}, removeEventListener() {} };
  const win = { addEventListener() {}, removeEventListener() {}, location: { pathname: "/", search: "", hash: "" } };
  const runtime = new RocEngineRuntime(x, root, {
    manualEffects,
    document: doc,
    window: win,
    environment: {
      now: () => 123456,
      seed: () => new Uint8Array(16),
      languages: () => ["en-US"],
      timeZone: () => ({ name: "", from_ms: -(2n ** 63n), until_ms: 2n ** 63n - 1n, offsets: [{ from_ms: -(2n ** 63n), minutes: 0 }] }),
    },
  });
  runtime.mount();
  const results = [];
  runtime.result = (id, payload) => { results.push({ id, payload: [...payload] }); };
  const apply = (bytes) => {
    new Uint8Array(memory.buffer).set(bytes);
    cmdLen = bytes.length;
    runtime.applyBatch();
    for (const fx of runtime.fxOut.splice(0)) runtime.perform(fx);
  };
  return { runtime, results, apply };
};

const withFakeClock = (fn) => {
  const origSetTimeout = globalThis.setTimeout;
  const origClearTimeout = globalThis.clearTimeout;
  const origNow = performance.now.bind(performance);
  let time = 0, nextId = 1;
  const scheduled = [];
  const active = new Map();
  globalThis.setTimeout = (cb, ms) => {
    const id = nextId++;
    scheduled.push(ms);
    active.set(id, { cb, ms });
    return id;
  };
  globalThis.clearTimeout = (id) => { active.delete(id); };
  performance.now = () => time;
  const fireNext = (advance) => {
    time += advance;
    const first = active.entries().next();
    assert.equal(first.done, false, "expected an active timeout");
    const [id, { cb }] = first.value;
    active.delete(id);
    cb();
  };
  try {
    fn({ scheduled, active, fireNext, setTime: (t) => { time = t; } });
  } finally {
    globalThis.setTimeout = origSetTimeout;
    globalThis.clearTimeout = origClearTimeout;
    performance.now = origNow;
  }
};

check("wire decoder accepts U32 max timer and interval delays, and still rejects interval(0)", () => {
  const f = makeFixture(true);
  f.apply(serviceBatch(1, 3, 0xffffffff));
  f.apply(serviceBatch(2, 4, 0x80000000));
  assert.equal(f.runtime.poisoned, null);
  assert.equal(f.runtime.live.get(1)?.req?.ms, 4294967295);
  assert.equal(f.runtime.live.get(2)?.req?.ms, 2147483648);
  assert.throws(() => f.apply(serviceBatch(3, 4, 0)), /invalid timer or interval delay/);
  f.runtime.unmount();
});

check("long one-shot timer splits into bounded chunks and fires once at deadline", () => {
  withFakeClock(({ scheduled, active, fireNext }) => {
    const f = makeFixture(false);
    f.apply(serviceBatch(10, 3, 4294967295));
    assert.deepEqual(scheduled, [2147483647]);
    assert.equal(f.results.length, 0);

    fireNext(2147483647);
    assert.deepEqual(scheduled, [2147483647, 2147483647]);
    assert.equal(f.results.length, 0);

    fireNext(2147483647);
    assert.deepEqual(scheduled, [2147483647, 2147483647, 1]);
    assert.equal(f.results.length, 0);

    fireNext(1);
    assert.equal(f.results.length, 1);
    assert.equal(f.results[0].id, 10);
    assert.equal(f.runtime.live.has(10), false);
    assert.equal(active.size, 0);
    f.runtime.unmount();
  });
});

check("cancelling a long timer mid-wait clears its chunk timer and never fires", () => {
  withFakeClock(({ scheduled, active, fireNext }) => {
    const f = makeFixture(false);
    f.apply(serviceBatch(11, 3, 3000000000));
    assert.deepEqual(scheduled, [2147483647]);
    fireNext(2147483647);
    assert.deepEqual(scheduled, [2147483647, 852516353]);
    assert.equal(active.size, 1);

    const entry = f.runtime.live.get(11);
    entry.cancel();
    f.runtime.live.delete(11);
    assert.equal(active.size, 0);
    assert.equal(f.results.length, 0);
    f.runtime.unmount();
  });
});

check("long interval fires repeatedly in bounded chunks and stops cleanly on cancel", () => {
  withFakeClock(({ scheduled, active, fireNext }) => {
    const f = makeFixture(false);
    f.apply(serviceBatch(12, 4, 3000000000));
    assert.deepEqual(scheduled, [2147483647]);
    assert.deepEqual(f.runtime.intervals(3000000000), [12]);

    fireNext(2147483647);
    assert.equal(f.results.length, 0);
    assert.deepEqual(scheduled, [2147483647, 852516353]);

    fireNext(852516353);
    assert.equal(f.results.length, 1);
    assert.equal(f.results[0].id, 12);
    assert.equal(f.runtime.live.has(12), true);
    assert.deepEqual(scheduled, [2147483647, 852516353, 2147483647]);

    fireNext(2147483647);
    assert.equal(f.results.length, 1);
    fireNext(852516353);
    assert.equal(f.results.length, 2);

    f.runtime.unmount();
    assert.equal(active.size, 0);
    assert.equal(f.runtime.live.size, 0);
  });
});
