// Bounded HTTP / Upload response bodies and Worker answer bytes (#274 §5)
// plus Worker internal fault class 8 (#274 §9).
import assert from "node:assert/strict";
import { RocEngineRuntime, PROTOCOL_VERSION } from "../../platform/runtime.mjs";

const word = n => [n & 255, (n >>> 8) & 255, (n >>> 16) & 255, n >>> 24];
const fakeRoot = () => ({ nodeType: 1, hasAttributeNS: () => false, addEventListener() {}, removeEventListener() {}, textContent: "" });

function makeRuntime(options = {}) {
  const memory = new WebAssembly.Memory({ initial: 2 });
  const x = {
    memory, protocol_version: () => PROTOCOL_VERSION, dbg_ptr: () => 0, dbg_len: () => 0,
    cmd_ptr: () => 0, cmd_len: () => 0, fault: () => 0, err_ptr: () => 0, err_len: () => 0,
    handles_released: () => 0, work_len: () => 0, metric: () => 0n, drop() {},
  };
  const rt = new RocEngineRuntime(x, fakeRoot(), { manualEffects: true, ...options });
  const results = [];
  rt.result = (id, payload) => { results.push({ id, payload }); };
  return { rt, results };
}

function makeStream(chunks, onCancel) {
  let index = 0;
  return new ReadableStream({
    pull(controller) {
      if (index < chunks.length) {
        controller.enqueue(chunks[index++]);
      } else {
        controller.close();
      }
    },
    cancel() {
      if (onCancel) onCancel(index);
    },
  }, { highWaterMark: 0 });
}

let checks = 0;

// 1. HTTP body within maxBytes succeeds.
{
  const { rt, results } = makeRuntime({
    maxFileBytes: 100,
    fetch: async () => new Response(makeStream([new Uint8Array([104, 105])]), { status: 200, headers: { "content-type": "text/plain" } }),
  });
  rt.startTransfer({ op: "http", id: 1, method: "GET", url: "/ok", headers: [], body: "", timeout: 0, cache: "default", credentials: "same-origin", progressMs: 0, maxBytes: 2n });
  await new Promise(r => setTimeout(r, 20));
  assert.equal(results.length, 1);
  assert.equal(results[0].payload[0], 1); // RES_HTTP
  checks++;
}

// 2. HTTP response with content-length over maxBytes is refused upfront without reading stream.
{
  let cancelledAt = null;
  const { rt, results } = makeRuntime({
    maxFileBytes: 100,
    fetch: async () => new Response(makeStream([new Uint8Array(50)], i => { cancelledAt = i; }), { status: 200, headers: { "content-length": "50" } }),
  });
  rt.startTransfer({ op: "http", id: 2, method: "GET", url: "/big-cl", headers: [], body: "", timeout: 0, cache: "default", credentials: "same-origin", progressMs: 0, maxBytes: 10n });
  await new Promise(r => setTimeout(r, 20));
  assert.equal(results.length, 1);
  assert.deepEqual([...results[0].payload], [13, 2]); // RES_FILE_FAILED, FILE_TOO_LARGE
  assert.equal(cancelledAt, 0);
  checks++;
}

// 3. Chunked HTTP response (no content-length) cancels reader as soon as bytes exceed maxBytes.
{
  let cancelledAt = null;
  const chunks = [new Uint8Array(4), new Uint8Array(4), new Uint8Array(4), new Uint8Array(4)];
  const { rt, results } = makeRuntime({
    maxFileBytes: 100,
    fetch: async () => new Response(makeStream(chunks, i => { cancelledAt = i; }), { status: 200 }),
  });
  rt.startTransfer({ op: "http", id: 3, method: "GET", url: "/chunked", headers: [], body: "", timeout: 0, cache: "default", credentials: "same-origin", progressMs: 0, maxBytes: 6n });
  await new Promise(r => setTimeout(r, 20));
  assert.equal(results.length, 1);
  assert.deepEqual([...results[0].payload], [13, 2]);
  assert.ok(cancelledAt !== null && cancelledAt < chunks.length);
  checks++;
}

// 4. Mount maxFileBytes caps request.maxBytes when maxFileBytes is smaller.
{
  const { rt, results } = makeRuntime({
    maxFileBytes: 5,
    fetch: async () => new Response(makeStream([new Uint8Array(8)]), { status: 200 }),
  });
  rt.startTransfer({ op: "http", id: 4, method: "GET", url: "/capped", headers: [], body: "", timeout: 0, cache: "default", credentials: "same-origin", progressMs: 0, maxBytes: 1000n });
  await new Promise(r => setTimeout(r, 20));
  assert.equal(results.length, 1);
  assert.deepEqual([...results[0].payload], [13, 2]);
  checks++;
}

// 5. Upload response body exceeding maxBytes returns TooLarge.
{
  const { rt, results } = makeRuntime({
    maxFileBytes: 100,
    fetch: async () => new Response(makeStream([new Uint8Array(20)]), { status: 200 }),
  });
  rt.startTransfer({ op: "upload", id: 5, method: "POST", url: "/upload", headers: [], body: "", blob: new Blob(["abc"]), timeout: 0, cache: "default", credentials: "same-origin", progressMs: 0, maxBytes: 10n });
  await new Promise(r => setTimeout(r, 20));
  assert.equal(results.length, 1);
  assert.deepEqual([...results[0].payload], [13, 2]);
  checks++;
}

// 6. Manual mode runEffect enforces HTTP/Upload maxBytes.
{
  const { rt, results } = makeRuntime({ maxFileBytes: 100 });
  rt.live.set(6, { kind: "http", req: { op: "http", id: 6, maxBytes: 3n, progressMs: 0 }, running: false, terminal: false });
  rt.runEffect(6, { status: 200, body: "1234" });
  assert.equal(results.length, 1);
  assert.deepEqual([...results[0].payload], [13, 2]);
  rt.live.set(7, { kind: "http", req: { op: "upload", id: 7, maxBytes: 3n, progressMs: 0 }, running: false, terminal: false });
  rt.runEffect(7, { status: 200, body: "123" });
  assert.equal(results.length, 2);
  assert.equal(results[1].payload[0], 1);
  checks++;
}

// 7. Actual worker.mjs enforces maxOutputBytes on answer bytes (returning fault code 2).
{
  const originalInstantiate = WebAssembly.instantiate;
  const originalSelf = globalThis.self;
  const memory = new WebAssembly.Memory({ initial: 2 });
  let answerLen = 0;
  let capturedImports = null;
  const x = {
    memory,
    protocol_version: () => PROTOCOL_VERSION,
    metric: () => 0n,
    forget() {},
    payload_reserve: () => 4096,
    handles_begin() {},
    handles_stage: (_kind, n) => n,
    handles_tokens: () => 128,
    handles_released: () => 0,
    work() {
      // Write file count 0 followed by answerLen bytes of answer output.
      const out = new Uint8Array(memory.buffer, 0, 4 + answerLen);
      out.set(word(0), 0);
      out.fill(0x41, 4);
    },
    cmd_ptr: () => 0,
    cmd_len: () => 4 + answerLen,
    dbg_len: () => 0,
    dbg_ptr: () => 0,
    fault: () => 0,
  };
  const messages = [];
  globalThis.self = { postMessage: message => messages.push(message) };
  WebAssembly.instantiate = async (_mod, imports) => { capturedImports = imports; return { exports: x }; };
  try {
    const module = new WebAssembly.Module(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0]));
    await import(`../../platform/worker.mjs?bounds-unit=${Date.now()}`);
    await self.onmessage({ data: { type: "init", module, version: PROTOCOL_VERSION, dbg: false } });
    // Exact bound succeeds.
    answerLen = 10;
    await self.onmessage({ data: { type: "job", mode: "work", payload: new ArrayBuffer(0), objects: [], maxOutputBytes: 10 } });
    assert.equal(messages.at(-1).type, "done");
    assert.equal(messages.at(-1).output.byteLength, 10);
    // One byte over maxOutputBytes faults with resource_limit (code 2).
    answerLen = 11;
    await self.onmessage({ data: { type: "job", mode: "work", payload: new ArrayBuffer(0), objects: [], maxOutputBytes: 10 } });
    assert.equal(messages.at(-1).type, "fault");
    assert.equal(messages.at(-1).code, 2);
    assert.match(messages.at(-1).message, /resource_limit:/);
    assert.ok(capturedImports);
    checks++;
  } finally {
    WebAssembly.instantiate = originalInstantiate;
    globalThis.self = originalSelf;
  }
}

// 8. WorkPool preserves fault class 8 (internal) and enforces maxOutputBytes on worker done messages.
{
  const { rt, results } = makeRuntime({ maxOutputBytes: 8 });
  const fakeSlot = { worker: { terminate() {} }, job: null, seq: 1, key: null, used: 1, forgetting: 0, forgetTimer: null };
  const pool = rt.workPool();
  pool.slots.push(fakeSlot);
  const outcomes = [];
  const job1 = { id: 10, task: "sum", payload: new Uint8Array(), objects: [], prepared: null, finish: false, timeout: 0, maxOutput: 8, slot: fakeSlot, timer: null, finishing: false, settled: false, done: o => outcomes.push(o) };
  fakeSlot.job = job1;
  pool.answer(fakeSlot, { type: "fault", code: 8, message: "internal: Core.f: invariant" });
  assert.equal(outcomes.length, 1);
  assert.equal(outcomes[0].lost, 8);
  assert.equal(outcomes[0].message, "internal: Core.f: invariant");

  // Also check oversized done answer is lost with LOST_RESOURCE_LIMIT (2).
  const fakeSlot2 = { worker: { terminate() {} }, job: null, seq: 2, key: null, used: 2, forgetting: 0, forgetTimer: null };
  pool.slots.push(fakeSlot2);
  const job2 = { id: 11, task: "sum", payload: new Uint8Array(), objects: [], prepared: null, finish: false, timeout: 0, maxOutput: 8, slot: fakeSlot2, timer: null, finishing: false, settled: false, done: o => outcomes.push(o) };
  fakeSlot2.job = job2;
  pool.answer(fakeSlot2, { type: "done", output: new Uint8Array(9).buffer, objects: [], t: [0, 0, 0, 0, 0], mem: [0, 0, 0], prepareMs: null, held: false });
  assert.equal(outcomes.length, 2);
  assert.equal(outcomes[1].lost, 2);
  assert.match(outcomes[1].message, /resource_limit:/);
  assert.equal(results.length, 0);
  checks++;
}

console.log(`response bounds and internal worker fault: ${checks} checks passed`);
