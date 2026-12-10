// Call-stack exhaustion is classified as `resource_limit` ("resource_limit:
// call stack exhausted" / LOST_RESOURCE_LIMIT = 2) rather than `executor` in
// both the page runtime (including inline workers) and `worker.mjs`, whether
// it arrives as a JS stack-overflow RangeError or as a Wasm trap whose shadow
// stack pointer lies outside stack bounds. Unrelated RangeErrors and ordinary
// Wasm traps remain `executor` (issue #275).
import assert from "node:assert/strict";
import { RocEngineRuntime, PROTOCOL_VERSION } from "../../platform/runtime.mjs";

const check = async (name, test) => {
  try { await test(); console.log(`ok   ${name}`); }
  catch (error) { console.log(`FAIL ${name}: ${error.message.split("\n")[0]}`); process.exitCode = 1; }
};

const fakeRoot = () => ({ nodeType: 1, hasAttributeNS: () => false, addEventListener() {}, removeEventListener() {}, textContent: "" });

const quietly = async (fn) => {
  const error = console.error;
  console.error = () => {};
  try { return await fn(); } finally { console.error = error; }
};

const fakePageHost = ({ fault = 0, message = "", stackPointer = undefined } = {}) => {
  const memory = new WebAssembly.Memory({ initial: 1 });
  const encoded = new TextEncoder().encode(message);
  new Uint8Array(memory.buffer).set(encoded, 256);
  const x = {
    memory,
    protocol_version: () => PROTOCOL_VERSION,
    dbg_ptr: () => 0,
    dbg_len: () => 0,
    fault: () => fault,
    err_ptr: () => 256,
    err_len: () => encoded.length,
    cmd_ptr: () => 0,
    cmd_len: () => 0,
    handles_released: () => 0,
    work_len: () => 0,
    metric: () => 0n,
    drop() {},
  };
  if (stackPointer !== undefined) x.__stack_pointer = stackPointer;
  return x;
};

for (const msg of [
  "Maximum call stack size exceeded",
  "Maximum call stack size exceeded.",
  "too much recursion",
  "call stack size exceeded",
  "stack overflow",
]) {
  await check(`page runtime classifies RangeError("${msg}") as resource_limit`, async () => {
    const x = fakePageHost();
    const runtime = new RocEngineRuntime(x, fakeRoot(), { manualEffects: true });
    await quietly(() => runtime.guard(() => { throw new RangeError(msg); }));
    assert.equal(runtime.poisoned?.class, "resource_limit");
    assert.equal(runtime.poisoned?.code, 2);
    assert.equal(runtime.poisoned?.message, "resource_limit: call stack exhausted");
  });
}

await check("page runtime keeps unrelated RangeError as executor", async () => {
  const x = fakePageHost();
  const runtime = new RocEngineRuntime(x, fakeRoot(), { manualEffects: true });
  await quietly(() => runtime.guard(() => { throw new RangeError("Invalid array length"); }));
  assert.equal(runtime.poisoned?.class, "executor");
  assert.equal(runtime.poisoned?.code, 0);
  assert.equal(runtime.poisoned?.message, "Invalid array length");
});

await check("page runtime classifies Wasm trap with negative shadow stack pointer as resource_limit", async () => {
  const sp = new WebAssembly.Global({ value: "i32", mutable: true }, -16);
  const x = fakePageHost({ stackPointer: sp });
  const runtime = new RocEngineRuntime(x, fakeRoot(), { manualEffects: true });
  await quietly(() => runtime.guard(() => { throw new WebAssembly.RuntimeError("memory access out of bounds"); }));
  assert.equal(runtime.poisoned?.class, "resource_limit");
  assert.equal(runtime.poisoned?.code, 2);
  assert.equal(runtime.poisoned?.message, "resource_limit: call stack exhausted");
});

await check("page runtime keeps Wasm trap with in-bounds or absent shadow stack pointer as executor", async () => {
  const sp = new WebAssembly.Global({ value: "i32", mutable: true }, 4096);
  const x1 = fakePageHost({ stackPointer: sp });
  const r1 = new RocEngineRuntime(x1, fakeRoot(), { manualEffects: true });
  await quietly(() => r1.guard(() => { throw new WebAssembly.RuntimeError("memory access out of bounds"); }));
  assert.equal(r1.poisoned?.class, "executor");
  assert.equal(r1.poisoned?.code, 0);

  const x2 = fakePageHost();
  const r2 = new RocEngineRuntime(x2, fakeRoot(), { manualEffects: true });
  await quietly(() => r2.guard(() => { throw new WebAssembly.RuntimeError("unreachable"); }));
  assert.equal(r2.poisoned?.class, "executor");
  assert.equal(r2.poisoned?.code, 0);
});

await check("host-recorded fault takes precedence over RangeError", async () => {
  const x = fakePageHost({ fault: 4, message: "app crashed" });
  const runtime = new RocEngineRuntime(x, fakeRoot(), { manualEffects: true });
  await quietly(() => runtime.guard(() => { throw new RangeError("Maximum call stack size exceeded"); }));
  assert.equal(runtime.poisoned?.class, "app_crash");
  assert.equal(runtime.poisoned?.code, 4);
  assert.equal(runtime.poisoned?.message, "app crashed");
});

await check("inline worker classifies stack RangeError as resource_limit and unrelated RangeError as executor", async () => {
  const originalInstantiate = WebAssembly.instantiate;
  const module = new WebAssembly.Module(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0]));
  let nextError = null;
  const memory = new WebAssembly.Memory({ initial: 1 });
  WebAssembly.instantiate = async () => ({
    exports: {
      memory,
      protocol_version: () => PROTOCOL_VERSION,
      handles_begin() {},
      handles_stage: () => 0,
      handles_tokens: () => 0,
      handles_released: () => 0,
      payload_reserve: () => 0,
      work() { throw nextError; },
      dbg_len: () => 0,
      dbg_ptr: () => 0,
      fault: () => 0,
      metric: () => 0n,
    },
  });
  try {
    const runtime = new RocEngineRuntime({}, fakeRoot(), { module, workers: "inline", window: { navigator: {} } });
    const pool = runtime.workPool();
    const run = (error) => new Promise((resolve) => {
      nextError = error;
      pool.submit(new Uint8Array([1]), resolve, { id: 1, task: "deep", prepared: null });
    });
    const stackOutcome = await quietly(() => run(new RangeError("Maximum call stack size exceeded")));
    assert.equal(stackOutcome.lost, 2);
    assert.equal(stackOutcome.message, "resource_limit: call stack exhausted");

    const otherOutcome = await quietly(() => run(new RangeError("Invalid typed array length")));
    assert.equal(otherOutcome.lost, 7);
    assert.equal(otherOutcome.message, "Invalid typed array length");
    pool.shutdown();
  } finally {
    WebAssembly.instantiate = originalInstantiate;
  }
});

await check("worker.mjs classifies stack exhaustion as code 2 (resource_limit) and unrelated RangeError as code 0 (executor)", async () => {
  const originalInstantiate = WebAssembly.instantiate;
  const originalSelf = globalThis.self;
  const memory = new WebAssembly.Memory({ initial: 1 });
  let nextError = null;
  let stackPointer = new WebAssembly.Global({ value: "i32", mutable: true }, 4096);
  const x = {
    memory,
    protocol_version: () => PROTOCOL_VERSION,
    metric: () => 0n,
    forget() {},
    payload_reserve: () => 0,
    handles_begin() {},
    handles_stage: () => 0,
    handles_tokens: () => 0,
    handles_released: () => 0,
    work() { throw nextError; },
    cmd_ptr: () => 0,
    cmd_len: () => 0,
    dbg_len: () => 0,
    dbg_ptr: () => 0,
    fault: () => 0,
    get __stack_pointer() { return stackPointer; },
  };
  const messages = [];
  globalThis.self = { postMessage: (m) => messages.push(m) };
  WebAssembly.instantiate = async () => ({ exports: x });
  try {
    const module = new WebAssembly.Module(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0]));
    await import(`../../platform/worker.mjs?stack-unit=${Date.now()}`);
    await self.onmessage({ data: { type: "init", module, version: PROTOCOL_VERSION, dbg: false } });
    const job = { type: "job", mode: "work", payload: new ArrayBuffer(0), objects: [], maxOutputBytes: 0 };

    nextError = new RangeError("Maximum call stack size exceeded");
    await self.onmessage({ data: job });
    let result = messages.at(-1);
    assert.equal(result.type, "fault");
    assert.equal(result.code, 2);
    assert.equal(result.message, "resource_limit: call stack exhausted");

    nextError = new RangeError("too much recursion");
    await self.onmessage({ data: job });
    result = messages.at(-1);
    assert.equal(result.type, "fault");
    assert.equal(result.code, 2);
    assert.equal(result.message, "resource_limit: call stack exhausted");

    nextError = new RangeError("Invalid array length");
    await self.onmessage({ data: job });
    result = messages.at(-1);
    assert.equal(result.type, "fault");
    assert.equal(result.code, 0);
    assert.equal(result.message, "Invalid array length");

    stackPointer.value = -32;
    nextError = new WebAssembly.RuntimeError("memory access out of bounds");
    await self.onmessage({ data: job });
    result = messages.at(-1);
    assert.equal(result.type, "fault");
    assert.equal(result.code, 2);
    assert.equal(result.message, "resource_limit: call stack exhausted");

    stackPointer.value = 4096;
    nextError = new WebAssembly.RuntimeError("unreachable");
    await self.onmessage({ data: job });
    result = messages.at(-1);
    assert.equal(result.type, "fault");
    assert.equal(result.code, 0);
  } finally {
    WebAssembly.instantiate = originalInstantiate;
    globalThis.self = originalSelf;
  }
});
