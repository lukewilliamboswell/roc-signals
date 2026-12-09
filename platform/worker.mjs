// The generic worker script of the roc-signals runtime (design.md,
// "Workers" and Appendix B). `runtime.mjs` starts it as a module worker
// beside itself; it contains nothing specific to an app.
//
// Messages from the page, in order:
//   { type: "init", module, version, userTiming } — the page's compiled
//     `WebAssembly.Module` (the same module the page runs) and the protocol
//     version the page's runtime implements. The worker instantiates its own
//     instance, which never mounts, and answers
//     { type: "ready", origin, instStart, instEnd, memBytes, liveAllocs,
//     liveBytes }: its clock's `performance.timeOrigin`, when instantiation
//     started and ended, the instance's linear memory and its live
//     allocations before any job, for the page's monitor.
//   { type: "job", mode, payload, objects, maxOutputBytes, task } — one
//     job. `payload` (a transferred ArrayBuffer) is `name:str input:rest`;
//     `objects` are the browser's Blobs or Files the request names (whole,
//     by reference), and `maxOutputBytes` bounds what the job appends to
//     its builders; `task` (the task's name) is sent only when
//     `userTiming` asked for a `roc:work.compute` measure here. The worker
//     mints a handle for each object in its instance (`handles_stage`),
//     stages the payload and calls the instance's `work()` export, during
//     which the task's hosted effects call the imports below: reading a
//     range of a file with FileReaderSync, and building files from parts.
//     Its answer, `n:u32 (token:u64)* output:rest`, names the files it
//     holds: they are posted back as { blob, name, type } in `objects`
//     beside the output, by reference, in
//     { type: "done", output, objects, t, mem, prepareMs, held, handles }:
//     the output bytes (transferred), its stamps `t` = [received, instance
//     ready, staged, returned, posted] in this worker's clock, `mem` =
//     [linear memory bytes, live allocations, live bytes] (the host's
//     metric 4 and 5), `held` (whether the instance holds a prepared
//     state) and `handles`, the live handles left in the instance after the
//     job (0 when the job let go of everything and no state holds any). Or
//     { type: "fault", code, message } when the instance trapped (`code` is
//     the instance's fault class, 0 when it recorded none) or could not be
//     used. A faulted instance is never called again: the page discards
//     this worker.
//   A preparation's task (design.md, "Prepared state"): `mode` "prepare"
//     also carries `prepare` (an ArrayBuffer, `prep:str init:rest`) and
//     `prepareObjects`, the preparation's files: the worker lets go of any
//     state it holds, mints handles for those files, calls `prepare()`,
//     which keeps the new state, and then runs the job in `payload`
//     (`task:str input:rest`) on it with `ask()`. `mode` "ask" runs the job
//     on the state already held. "done" then also carries `prepareMs` (the
//     `prepare()` call, or null).
//   { type: "forget" } — let go of the held state (eviction); answered
//     { type: "forgot", mem } once it has.
// Every builder a call opened is closed when the call returns: a builder
// never outlives its job or its preparation, so one a prepared state kept
// is refused to every later job (status 3, a contract error in Roc).
// The page runs one job per worker at a time, and stops a job by
// terminating the worker; it sends "forget" only to an idle worker.

let ready = null;
let userTiming = false;
// Whether the page wants a job's `dbg` text (its mount's `dbg` option).
let sendDbg = true;
// Measures this worker has added to its own performance timeline; it clears
// them at 1024 (observers and DevTools traces have already seen them).
let measures = 0;

// What this instance's handles name, by its full-width token: a file,
// { blob, name, type }, or a builder, { parts, name, type, open, expired }.
// A token's entry goes when the instance's host releases the handle
// (`handles_released`, drained after each call), so a builder's parts go
// with the job that made them, finished or not, a file a prepared state
// keeps stays as long as the state does, and a terminated worker takes
// everything with it.
const held = new Map();

// The builders the running call opened, closed when it returns.
let opened = [];

// The bytes a running job may still append (its maxOutputBytes).
let outputLeft = 0;

// The instance's exports, for the imports to reach its memory.
let exportsOf = null;
let jobDbg = null;
let dbgUntaken = false;

// Roc passes string bytes, so retain a leading U+FEFF as part of the value.
const textDecoder = new TextDecoder("utf-8", { ignoreBOM: true });
const dbgDecoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });

function readText(ptr, len) {
  return len === 0 ? "" : textDecoder.decode(new Uint8Array(exportsOf.memory.buffer, ptr, len));
}

// A builder's refusal: 3 when the call that opened it has returned, 2 when
// it is not an open builder; 0 when it may be used.
function refusal(b) {
  if (b === undefined || b.parts === undefined) return 2;
  if (b.expired) return 3;
  return b.open ? 0 : 2;
}

// The worker halves of a job's hosted effects (`Hosted.roc`; `host.zig`
// calls them only inside a job). Tokens arrive as BigInts. Each answers a
// status the Roc side decides with; none throws for a job's mistakes.
const taskImports = {
  // Read a range of a file straight into `dst`, which the host allocated.
  // 1 when it read exactly `len` bytes, 0 when the browser could not.
  js_file_read(token, start, len, dst) {
    const entry = held.get(BigInt.asUintN(64, token));
    if (entry === undefined || entry.blob === undefined) return 0;
    try {
      const from = Number(start);
      const buf = new FileReaderSync().readAsArrayBuffer(entry.blob.slice(from, from + Number(len)));
      if (buf.byteLength !== Number(len)) return 0;
      new Uint8Array(exportsOf.memory.buffer, dst, buf.byteLength).set(new Uint8Array(buf));
      return 1;
    } catch (_) {
      return 0;
    }
  },
  js_file_size(token) {
    const entry = held.get(BigInt.asUintN(64, token));
    return BigInt(entry !== undefined && entry.blob !== undefined ? entry.blob.size : 0);
  },
  js_builder_open(token, namePtr, nameLen, mimePtr, mimeLen, from, start, len) {
    const parts = [];
    if (from !== 0n) {
      const source = held.get(BigInt.asUintN(64, from));
      if (source === undefined || source.blob === undefined) return 2;
      const s = Number(start);
      parts.push(source.blob.slice(s, s + Number(len)));
    }
    held.set(BigInt.asUintN(64, token), { parts, name: readText(namePtr, nameLen), type: readText(mimePtr, mimeLen), open: true, expired: false });
    opened.push(BigInt.asUintN(64, token));
    return 0;
  },
  // The one copy of a written byte: out of linear memory into a part.
  js_builder_append(token, src, len) {
    const b = held.get(BigInt.asUintN(64, token));
    const no = refusal(b);
    if (no !== 0) return no;
    if (len > outputLeft) return 1;
    outputLeft -= len;
    if (len > 0) b.parts.push(new Blob([new Uint8Array(exportsOf.memory.buffer, src, len)]));
    return 0;
  },
  js_builder_append_file(token, file, start, len) {
    const b = held.get(BigInt.asUintN(64, token));
    const no = refusal(b);
    if (no !== 0) return no;
    const f = held.get(BigInt.asUintN(64, file));
    if (f === undefined || f.blob === undefined) return 2;
    const s = Number(start);
    b.parts.push(f.blob.slice(s, s + Number(len)));
    return 0;
  },
  // Compose the parts into one immutable Blob (constant time; the parts are
  // referenced) behind the fresh handle `file`.
  js_builder_finish(token, file) {
    const b = held.get(BigInt.asUintN(64, token));
    const no = refusal(b);
    if (no !== 0) return no;
    held.set(BigInt.asUintN(64, file), { blob: new Blob(b.parts, { type: b.type }), name: b.name, type: b.type });
    b.open = false;
    b.parts = [];
    return 0;
  },
};

// The `dbg` text of the instance's last call (design.md, Appendix B), added
// to what the job's earlier call said: `dropped` and `entries`, each
// { text, bytes }. Null when the job ran no `dbg`. Readable after a trap.
function takeDbg(x, into) {
  if (!dbgUntaken) return into;
  dbgUntaken = false;
  try {
    if (!sendDbg) return into === true || x.dbg_len() !== 0;
    const length = x.dbg_len();
    if (length === 0) return into;
    if (!Number.isInteger(length) || length < 12 || length > 4100) throw new Error("invalid dbg buffer length");
    const bytes = new Uint8Array(x.memory.buffer, x.dbg_ptr(), length);
    const view = new DataView(bytes.buffer, bytes.byteOffset, length);
    const entries = [];
    for (let at = 4; at < length;) {
      if (length - at < 8) throw new Error("truncated dbg entry");
      const full = view.getUint32(at, true), kept = view.getUint32(at + 4, true);
      if (kept > 1024 || kept > full || kept > length - at - 8) throw new Error("invalid dbg entry length");
      entries.push({ text: dbgDecoder.decode(bytes.subarray(at + 8, at + 8 + kept)), bytes: full });
      at += 8 + kept;
    }
    return { dropped: Math.min(0xffffffff, (into?.dropped ?? 0) + view.getUint32(0, true)), entries: (into?.entries ?? []).concat(entries) };
  } catch (_) { return into; } // Observation never changes a job's answer.
}

// Close the builders the call that just returned opened.
function closeOpened() {
  for (const token of opened) {
    const b = held.get(token);
    if (b !== undefined && b.parts !== undefined && b.open) {
      b.open = false;
      b.expired = true;
      b.parts = [];
    }
  }
  opened = [];
}

// Let go of what the instance's host released: after a call, its input
// files, the builders it opened and the files of its answer, which were
// posted first; after "forget", what the state held.
function drainReleased(x) {
  const n = x.handles_released(1);
  if (n === 0) return;
  const dv = new DataView(x.memory.buffer, x.handles_tokens(), 8 * n);
  for (let i = 0; i < n; i += 1) held.delete(dv.getBigUint64(8 * i, true));
}

// Mint a handle for each object in the instance, for the next call.
function stageObjects(x, objects) {
  const requested = Math.min(64, objects.length);
  x.handles_begin(requested);
  const n = x.handles_stage(1, requested);
  if (n < objects.length) {
    x.handles_begin(0);
    // The instance has no room for the job's files: a resource limit of
    // the job, which the page answers lost with that class.
    throw { code: 2, message: `resource_limit: a job was sent ${objects.length} files and its instance has room for ${n}` };
  }
  const tokens = new DataView(x.memory.buffer, x.handles_tokens(), 8 * n);
  for (let i = 0; i < n; i += 1) {
    const o = objects[i];
    held.set(tokens.getBigUint64(8 * i, true), { blob: o, name: o.name ?? "", type: o.type ?? "" });
  }
}

// Stage `payload` as the next call's payload.
function stage(x, payload) {
  const bytes = new Uint8Array(payload);
  const ptr = x.payload_reserve(bytes.length);
  // A fresh view: reserving may have grown memory.
  if (bytes.length > 0) new Uint8Array(x.memory.buffer, ptr, bytes.length).set(bytes);
}

// Run a job (`work()`, or `ask()` on the held state, preparing it first in
// "prepare" mode) and return its output and the objects its answer holds.
function runJob(x, m) {
  jobDbg = null;
  dbgUntaken = false;
  outputLeft = m.maxOutputBytes ?? 0;
  let prepareMs = null;
  if (m.mode === "prepare") {
    // A new state replaces the held one.
    x.forget();
    drainReleased(x);
    stageObjects(x, m.prepareObjects ?? []);
    stage(x, m.prepare);
    const t = performance.now();
    dbgUntaken = true;
    x.prepare();
    prepareMs = performance.now() - t;
    jobDbg = takeDbg(x, jobDbg);
    closeOpened();
    drainReleased(x);
  }
  stageObjects(x, m.objects ?? []);
  stage(x, m.payload);
  const call = performance.now();
  dbgUntaken = true;
  if (m.mode === "work") x.work();
  else x.ask();
  const ret = performance.now();
  jobDbg = takeDbg(x, jobDbg);
  closeOpened();
  const answer = new Uint8Array(x.memory.buffer, x.cmd_ptr(), x.cmd_len());
  const dv = new DataView(answer.buffer, answer.byteOffset, answer.byteLength);
  const count = dv.getUint32(0, true);
  const out = [];
  for (let i = 0; i < count; i += 1) {
    const at = 4 + 8 * i;
    const entry = held.get(dv.getBigUint64(at, true));
    if (entry === undefined || entry.blob === undefined) throw new Error("a job's answer names a handle that is not a file");
    out.push({ blob: entry.blob, name: entry.name, type: entry.type });
  }
  const outputLen = answer.byteLength - (4 + 8 * count);
  if (outputLen > outputLeft) {
    drainReleased(x);
    throw { code: 2, message: `resource_limit: a job's answer (${outputLen} bytes) exceeded maxOutputBytes (${m.maxOutputBytes ?? 0})` };
  }
  outputLeft -= outputLen;
  const output = answer.slice(4 + 8 * count);
  drainReleased(x);
  return { output, objects: out, call, ret, prepareMs, dbg: jobDbg };
}

const PROTOCOL_VERSION = 26;

async function start(module, version) {
  if (version !== PROTOCOL_VERSION) throw new Error(`page runtime protocol ${version} is not the protocol ${PROTOCOL_VERSION} this worker implements`);
  const instStart = performance.now();
  const instance = await WebAssembly.instantiate(module, { env: taskImportsFor(module) });
  const instEnd = performance.now();
  const x = instance.exports;
  exportsOf = x;
  const got = typeof x.protocol_version === "function" ? x.protocol_version() : 0;
  if (got !== version) throw new Error(`roc engine protocol ${got} is not the protocol ${version} the page's runtime implements`);
  if (typeof x.work !== "function") throw new Error("the module has no work export");
  if (typeof x.dbg_len !== "function" || typeof x.dbg_ptr !== "function") throw new Error("the module has no dbg_ptr/dbg_len exports");
  self.postMessage({ type: "ready", origin: performance.timeOrigin, instStart, instEnd, memBytes: x.memory.buffer.byteLength, liveAllocs: Number(x.metric(4)), liveBytes: Number(x.metric(5)) });
  return x;
}

// The imports the module asks for, from the task imports above. An import
// the platform does not define is the module speaking another protocol.
function taskImportsFor(module) {
  const env = {};
  for (const imp of WebAssembly.Module.imports(module)) {
    if (imp.module !== "env") continue;
    const f = taskImports[imp.name];
    if (typeof f !== "function") throw new Error(`the module imports env.${imp.name}, which this worker script does not provide`);
    env[imp.name] = f;
  }
  return env;
}

const memOf = (x) => [x.memory.buffer.byteLength, Number(x.metric(4)), Number(x.metric(5))];

function measure(task, start, end) {
  if (measures >= 1024) {
    performance.clearMeasures();
    measures = 0;
  }
  performance.measure(`roc:work.compute ${task}`, { start, end, detail: { devtools: { dataType: "track-entry", track: "compute", trackGroup: "roc workers", color: "primary" } } });
  measures += 1;
}

const STACK_EXHAUSTED_MESSAGE = "resource_limit: call stack exhausted";
const STACK_EXHAUSTED_RE = /maximum call stack|call stack size exceeded|too much recursion|stack overflow/i;

function isStackExhausted(error, x) {
  if ((error instanceof RangeError || error?.name === "RangeError") && typeof error.message === "string" && STACK_EXHAUSTED_RE.test(error.message)) {
    return true;
  }
  if (error instanceof WebAssembly.RuntimeError && x && typeof x.__stack_pointer?.value === "number") {
    const sp = x.__stack_pointer.value;
    const low = typeof x.__stack_low?.value === "number" ? x.__stack_low.value : 0;
    const high = typeof x.__stack_high?.value === "number" ? x.__stack_high.value : undefined;
    if (sp < low || (high !== undefined && sp > high)) return true;
  }
  return false;
}

function faultOf(x, error) {
  const classified = error && typeof error.code === "number" && typeof error.message === "string";
  let code = classified ? error.code : 0;
  let message = String(error && error.message ? error.message : error);
  if (!classified) {
    try {
      code = x ? x.fault() : 0;
      if (code !== 0) message = new TextDecoder().decode(new Uint8Array(x.memory.buffer, x.err_ptr(), x.err_len()));
    } catch (_) { code = 0; }
    if (code === 0 && isStackExhausted(error, x)) {
      code = 2;
      message = STACK_EXHAUSTED_MESSAGE;
    }
  }
  // A resource refusal while staging a task still retains its preparation's
  // output. Observation cannot alter the independently classified fault.
  const dbg = x ? takeDbg(x, jobDbg) : jobDbg;
  return { type: "fault", code, message, dbg };
}

self.onmessage = async (event) => {
  const m = event.data;
  if (m.type === "init") {
    userTiming = !!m.userTiming;
    sendDbg = m.dbg !== false;
    ready = start(m.module, m.version);
    ready.catch(() => {});
    return;
  }
  if (m.type === "forget") {
    let x = null;
    try {
      x = await ready;
      x.forget();
      drainReleased(x);
      self.postMessage({ type: "forgot", mem: memOf(x) });
    } catch (e) {
      self.postMessage(faultOf(x, e));
    }
    return;
  }
  if (m.type !== "job") return;
  jobDbg = null;
  dbgUntaken = false;
  const recv = performance.now();
  let x = null;
  try {
    if (ready === null) throw new Error("job before init");
    x = await ready;
  } catch (e) {
    self.postMessage({ type: "fault", code: 0, message: `worker could not start: ${e && e.message ? e.message : e}` });
    return;
  }
  const begin = performance.now();
  let r;
  try {
    r = runJob(x, m);
  } catch (e) {
    self.postMessage(faultOf(x, e));
    return;
  }
  if (userTiming && typeof m.task === "string") measure(m.task, r.call, r.ret);
  const output = r.output;
  self.postMessage({ type: "done", output: output.buffer, objects: r.objects, t: [recv, begin, r.call, r.ret, performance.now()], mem: memOf(x), prepareMs: r.prepareMs, held: x.metric(8) === 1n, handles: Number(x.metric(6)), dbg: r.dbg }, [output.buffer]);
};
