// Synthetic or malformed events dispatched under a pointer event name (e.g.
// `new Event("pointerdown")`) lack valid numeric pointer fields. They are
// external input, not an executor defect: they must be ignored cleanly (no
// handler fired, no capture attempted, no poison) and counted in the monitor's
// snapshot as `page.pointerRefused` (issue #274 Section 7).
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

const makeFixture = () => {
  const memory = new WebAssembly.Memory({ initial: 2 });
  let cmdLen = 0;
  const x = {
    memory, protocol_version: () => PROTOCOL_VERSION, dbg_ptr: () => 0, dbg_len: () => 0,
    boot_keys() { new Uint8Array(memory.buffer).set(declarations); cmdLen = declarations.length; },
    cmd_ptr: () => 0, cmd_len: () => cmdLen, payload_reserve: () => 65536,
    init() { cmdLen = 0; return 0; }, event: () => 0, fault: () => 0, err_ptr: () => 0, err_len: () => 0,
    handles_released: () => 0, work_len: () => 0, metric: () => 0n, drop() {},
  };

  let captureAttempts = 0;
  const root = {
    nodeType: 1,
    namespaceURI: "http://www.w3.org/1999/xhtml",
    prefix: null,
    localName: "div",
    hasAttributeNS: () => false,
    addEventListener() {},
    removeEventListener() {},
    contains: (node) => node === target || node === root,
    textContent: "",
  };
  const target = {
    nodeType: 1,
    isConnected: true,
    parentNode: root,
    parentElement: root,
    __rn: 1,
    __h: {},
    setPointerCapture() { captureAttempts += 1; },
  };
  const doc = {
    addEventListener() {},
    removeEventListener() {},
    elementFromPoint: () => null,
  };
  const win = {
    addEventListener() {},
    removeEventListener() {},
    location: { pathname: "/", search: "", hash: "" },
  };

  const runtime = new RocEngineRuntime(x, root, {
    manualEffects: true,
    document: doc,
    window: win,
    environment: {
      now: () => 0,
      seed: () => new Uint8Array(16),
      languages: () => ["en-US"],
      timeZone: () => ({ name: "", from_ms: -(2n ** 63n), until_ms: 2n ** 63n - 1n, offsets: [{ from_ms: -(2n ** 63n), minutes: 0 }] }),
    },
  });
  runtime.mount();

  const p = runtime.protocol;
  target.__h = {
    pointerdown: { h: 0, kind: p.KIND_POINTER, policies: p.POLICY_CAPTURE | p.POLICY_PREVENT },
    pointermove: { h: 1, kind: p.KIND_POINTER, policies: 0 },
    pointerup: { h: 2, kind: p.KIND_POINTER, policies: 0 },
    pointercancel: { h: 3, kind: p.KIND_POINTER, policies: 0 },
  };

  const calls = [];
  runtime.deliver = (node, handler, payload) => {
    calls.push({ node, handler, bytes: [...payload] });
  };

  const monitorEvents = [];
  runtime.monitor.subscribe((event) => {
    if (event.kind === "event-pointer-refused" || event.kind === "pointer-capture-refused") {
      monitorEvents.push(event);
    }
  });

  const fire = (event) => {
    Object.defineProperty(event, "target", { value: target, configurable: true });
    runtime.onEvent(event);
  };

  return { runtime, target, calls, monitorEvents, fire, captureAttempts: () => captureAttempts };
};

check("new Event('pointerdown') is ignored cleanly, never poisons, never captures, and increments page.pointerRefused", () => {
  const f = makeFixture();
  const synthetic = new Event("pointerdown", { bubbles: true, cancelable: true });
  f.fire(synthetic);
  assert.equal(f.runtime.poisoned, null);
  assert.equal(f.calls.length, 0);
  assert.equal(f.captureAttempts(), 0);
  assert.equal(synthetic.defaultPrevented, false);
  const snap = f.runtime.monitor.snapshot();
  assert.equal(snap.page.pointerRefused, 1);
  assert.equal(snap.page.captureRefused, 0);
  assert.equal(f.monitorEvents.length, 1);
  assert.equal(f.monitorEvents[0].kind, "event-pointer-refused");
  assert.equal(f.monitorEvents[0].type, "pointerdown");
  f.runtime.unmount();
});

check("malformed pointer fields (NaN coordinates, negative pointerId, missing buttons) are ignored and counted", () => {
  const f = makeFixture();
  // Plain Events for move, up, cancel
  for (const type of ["pointermove", "pointerup", "pointercancel"]) {
    f.fire(new Event(type, { bubbles: true }));
  }
  // Event with valid integer fields but non-finite clientX/clientY
  const badCoords = Object.assign(new Event("pointerdown", { bubbles: true }), {
    pointerId: 1, button: 0, buttons: 1, clientX: Number.NaN, clientY: 10,
  });
  f.fire(badCoords);
  // Event with out-of-range pointerId
  const badId = Object.assign(new Event("pointermove", { bubbles: true }), {
    pointerId: -1, button: -1, buttons: 0, clientX: 10, clientY: 10,
  });
  f.fire(badId);

  assert.equal(f.runtime.poisoned, null);
  assert.equal(f.calls.length, 0);
  assert.equal(f.runtime.monitor.snapshot().page.pointerRefused, 5);
  assert.deepEqual(f.monitorEvents.map(e => e.type), ["pointermove", "pointerup", "pointercancel", "pointerdown", "pointermove"]);
  f.runtime.unmount();
});

check("real pointer-shaped events and pointercancel still dispatch normally without incrementing pointerRefused", () => {
  const f = makeFixture();
  const realDown = Object.assign(new Event("pointerdown", { bubbles: true, cancelable: true }), {
    pointerId: 7, pointerType: "pen", button: 2, buttons: 2,
    shiftKey: true, ctrlKey: false, altKey: false, metaKey: false,
    isPrimary: true, clientX: 50, clientY: 60,
  });
  f.fire(realDown);
  assert.equal(f.runtime.poisoned, null);
  assert.equal(f.calls.length, 1);
  assert.equal(f.captureAttempts(), 1);
  assert.equal(realDown.defaultPrevented, true);
  assert.deepEqual(f.calls[0].bytes, [7, 0, 0, 0, 1, 3, 2, 0, 1, 1, 0]);
  assert.equal(f.runtime.monitor.snapshot().page.pointerRefused, 0);

  // pointercancel does not require finite clientX/clientY
  const realCancel = Object.assign(new Event("pointercancel", { bubbles: true }), {
    pointerId: 7, pointerType: "touch", button: -1, buttons: 0, isPrimary: true,
  });
  f.fire(realCancel);
  assert.equal(f.calls.length, 2);
  assert.equal(f.calls[1].handler, 3);
  assert.equal(f.runtime.monitor.snapshot().page.pointerRefused, 0);
  f.runtime.unmount();
});
