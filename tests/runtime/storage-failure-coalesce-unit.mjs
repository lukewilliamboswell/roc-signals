// Storage-write failures coalesce in place per (subscription, store, key)
// within one task epoch, so >4,096 refused writes on a full disk never poison
// the instance (issue #274 Section 6).
import assert from "node:assert/strict";
import { RocEngineRuntime, PROTOCOL_VERSION, MAX_QUEUED } from "../../platform/runtime.mjs";
import { protocolFixtureSection } from "../browser/protocol-fixture.mjs";

const check = async (name, test) => {
  try { await test(); console.log(`ok   ${name}`); }
  catch (error) { console.log(`FAIL ${name}: ${error.message.split("\n")[0]}`); process.exitCode = 1; }
};

const encoder = new TextEncoder();
const decoder = new TextDecoder();
const word = n => [n & 255, (n >>> 8) & 255, (n >>> 16) & 255, n >>> 24];
const part = (tag, bytes) => [tag, ...word(bytes.length), ...bytes];
const declarations = Uint8Array.from([
  ...part(2, word(0)), ...part(5, word(0)), ...part(6, word(0)),
  ...part(10, [110, 1]), ...part(11, word(0)),
  ...protocolFixtureSection,
  ...part(14, [0]), ...part(16, [0, ...word(0)]),
]);
const fakeRoot = () => ({ nodeType: 1, namespaceURI: "http://www.w3.org/1999/xhtml", prefix: null, localName: "div", hasAttributeNS: () => false, addEventListener() {}, removeEventListener() {}, textContent: "" });

const mountWithStorage = ({ storage, sessionStorage = storage }) => {
  const memory = new WebAssembly.Memory({ initial: 2 });
  let cmdLen = 0;
  const x = {
    memory, protocol_version: () => PROTOCOL_VERSION, dbg_ptr: () => 0, dbg_len: () => 0,
    boot_keys() { new Uint8Array(memory.buffer).set(declarations); cmdLen = declarations.length; },
    cmd_ptr: () => 0, cmd_len: () => cmdLen, payload_reserve: () => 65536,
    init() { cmdLen = 0; return 0; }, event: () => 0, fault: () => 0, err_ptr: () => 0, err_len: () => 0,
    handles_released: () => 0, work_len: () => 0, metric: () => 0n, drop() {},
  };
  const events = { addEventListener() {}, removeEventListener() {} };
  const window = { ...events, location: { pathname: "/", search: "", hash: "" } };
  const runtime = new RocEngineRuntime(x, fakeRoot(), {
    manualEffects: true,
    document: { ...events },
    window,
    storage,
    sessionStorage,
    environment: {
      now: () => 0,
      seed: () => new Uint8Array(16),
      languages: () => ["en-US"],
      timeZone: () => ({ name: "", from_ms: -(2n ** 63n), until_ms: 2n ** 63n - 1n, offsets: [{ from_ms: -(2n ** 63n), minutes: 0 }] }),
    },
  });
  runtime.mount();
  const delivered = [];
  runtime.result = (id, payload) => {
    delivered.push({
      id,
      tag: payload[0],
      store: payload[1],
      reason: payload[2],
      key: decoder.decode(payload.subarray(3)),
    });
  };
  return { runtime, delivered };
};

const quietlyWarn = async (fn) => {
  const warn = console.warn;
  console.warn = () => {};
  try { return await fn(); } finally { console.warn = warn; }
};

await check("over 4,096 refused writes on the same key coalesce to one waiting failure without poisoning", () => quietlyWarn(async () => {
  const full = { getItem: () => null, setItem() { const e = new Error("quota"); e.name = "QuotaExceededError"; throw e; } };
  const { runtime, delivered } = mountWithStorage({ storage: full });
  runtime.perform({ op: "storagefailures", id: 1 });
  const total = MAX_QUEUED + 1000;
  for (let i = 0; i < total; i += 1) {
    runtime.perform({ op: "set", session: false, key: "draft", value: `v${i}` });
  }
  assert.equal(runtime.poisoned, null);
  assert.equal(runtime.storageFailureCount, 1);
  assert.notEqual(runtime.storageFailureTask, null);
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.equal(runtime.poisoned, null);
  assert.equal(runtime.storageFailureCount, 0);
  assert.equal(runtime.storageFailureTask, null);
  assert.deepEqual(delivered, [{ id: 1, tag: 25, store: 1, reason: 1, key: "draft" }]);
  runtime.unmount();
}));

await check("newer failure replaces older in place; distinct keys, stores and subscriptions stay separate", () => quietlyWarn(async () => {
  let errKind = "QuotaExceededError";
  const storage = {
    getItem: () => null,
    setItem() { const e = new Error("fail"); e.name = errKind; throw e; },
    removeItem() { throw new Error("unavailable"); },
  };
  const { runtime, delivered } = mountWithStorage({ storage, sessionStorage: storage });
  runtime.perform({ op: "storagefailures", id: 1 });
  runtime.perform({ op: "storagefailures", id: 2 });

  // Local "a" fails with QuotaExceededError (1), then "b" fails with QuotaExceededError (1),
  // then local "a" fails again with generic error (2) -> replaces "a" in place (FIFO keeps "a" before "b").
  // Session "a" is a separate store and does NOT coalesce with local "a".
  runtime.perform({ op: "set", session: false, key: "a", value: "1" });
  runtime.perform({ op: "set", session: false, key: "b", value: "1" });
  errKind = "SecurityError";
  runtime.perform({ op: "set", session: false, key: "a", value: "2" });
  runtime.perform({ op: "set", session: true, key: "a", value: "3" });

  // 2 subscribers x 3 distinct (store, key) slots = 6 waiting entries
  assert.equal(runtime.storageFailureCount, 6);
  assert.equal(runtime.poisoned, null);
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.equal(runtime.storageFailureCount, 0);
  assert.deepEqual(delivered, [
    { id: 1, tag: 25, store: 1, reason: 2, key: "a" },
    { id: 2, tag: 25, store: 1, reason: 2, key: "a" },
    { id: 1, tag: 25, store: 1, reason: 1, key: "b" },
    { id: 2, tag: 25, store: 1, reason: 1, key: "b" },
    { id: 1, tag: 25, store: 2, reason: 2, key: "a" },
    { id: 2, tag: 25, store: 2, reason: 2, key: "a" },
  ]);
  runtime.unmount();
}));

await check("a write failing during delivery belongs to the next task and coalesces within that epoch", () => quietlyWarn(async () => {
  const storage = { getItem: () => null, setItem() { throw new Error("blocked"); } };
  const { runtime, delivered } = mountWithStorage({ storage });
  let reentered = false;
  const origResult = runtime.result;
  runtime.result = (id, payload) => {
    origResult(id, payload);
    if (!reentered) {
      reentered = true;
      // Fails on "b" (which is still queued in the draining epoch) twice in the new epoch
      runtime.perform({ op: "set", session: false, key: "b", value: "retry1" });
      runtime.perform({ op: "set", session: false, key: "b", value: "retry2" });
    }
  };
  runtime.perform({ op: "storagefailures", id: 1 });
  runtime.perform({ op: "set", session: false, key: "a", value: "1" });
  runtime.perform({ op: "set", session: false, key: "b", value: "1" });

  await new Promise(resolve => setTimeout(resolve, 0));
  // First task delivered "a" and original "b"; retries for "b" coalesced to 1 waiting entry for next task.
  assert.equal(delivered.length, 2);
  assert.equal(runtime.storageFailureCount, 1);
  assert.notEqual(runtime.storageFailureTask, null);

  await new Promise(resolve => setTimeout(resolve, 0));
  assert.equal(delivered.length, 3);
  assert.equal(delivered[2].key, "b");
  assert.equal(runtime.storageFailureCount, 0);
  assert.equal(runtime.storageFailureTask, null);
  runtime.unmount();
}));

await check("cancelling a subscription unlinks its waiting failures and clears the scheduled task", () => quietlyWarn(async () => {
  const storage = { getItem: () => null, setItem() { throw new Error("blocked"); } };
  const { runtime, delivered } = mountWithStorage({ storage });
  runtime.perform({ op: "storagefailures", id: 1 });
  runtime.perform({ op: "set", session: false, key: "k1", value: "1" });
  runtime.perform({ op: "set", session: false, key: "k2", value: "2" });
  assert.equal(runtime.storageFailureCount, 2);
  runtime.cancel(1);
  assert.equal(runtime.storageFailureCount, 0);
  assert.equal(runtime.storageFailureTask, null);
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.equal(delivered.length, 0);
  runtime.unmount();
}));
