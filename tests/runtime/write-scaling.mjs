// One unmeasured warm-up before each group of 21 sparse writes; the median
// excludes fill/setup costs. Keyed samples release one earlier row, O(J_previous = 1).
// A self-comparison at two sizes catches copies that allocation counts miss:
// a keyed write of a table, one element of a list in a store cell and of one
// in local state, and a small write beside them. So does an answer that
// sends one of the many requests that wait for a slot, through the entry
// that a page's answers take.
//
// `node tests/runtime/write-scaling.mjs MODULE.wasm dev|size specialized|boxy`
// names the build: its optimizer and the compiler's lowering of it. The
// development and size optimizers lower with Boxy unless the build asks for
// `--specialize=yes`, and what a sparse write costs follows the lowering:
// the same source and engine are flat in every kind of write when specialized,
// and copy in three kinds under Boxy. The answer is asserted under Boxy alone,
// where it has been measured. Each lowering asserts the kinds that are
// flat in it, so a regression fails; the kinds that still copy for a
// compiler defect are measured and printed beside it, so a fix shows, and
// nothing is claimed for them.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const [file, build, lowering] = process.argv.slice(2);
// Reproduced on Roc 0.1.0 at --opt=dev and --opt=size, and not yet filed
// upstream: the nightlies since 2026-11-27 crash lowering this fixture with
// Boxy (roc-lang/roc#13619), so CI builds it specialized there.
const boxy = "Boxy lowering (--specialize=no) copies the written value; the same build with --specialize=yes is in place (not yet filed upstream)";
// What each lowering guarantees. A copying kind names the defect that copies it.
const expectations = {
  specialized: { flat: ["keyed", "small", "cell", "local"], copying: {} },
  boxy: { flat: ["small", "answer"], copying: { keyed: boxy, cell: boxy, local: boxy } },
};
assert.ok(file && ["dev", "size"].includes(build) && expectations[lowering], "usage: node tests/runtime/write-scaling.mjs MODULE.wasm dev|size specialized|boxy");
const module = await WebAssembly.compile(await readFile(file));
const imports = {};
for (const entry of WebAssembly.Module.imports(module)) {
  assert.equal(entry.kind, "function", `unexpected import ${entry.module}.${entry.name}`);
  (imports[entry.module] ??= {})[entry.name] = () => { throw new Error(`unexpected hosted effect ${entry.name}`); };
}
const wasm = (await WebAssembly.instantiate(module, imports)).exports;
const text = new TextDecoder("utf-8", { fatal: true });
const labels = new Map(), listeners = new Map(), templates = new Map(), content = new Map();
// The requests in flight, oldest first, and how many wait for a slot.
const flying = [];
let waiting = 0;
function batch() {
  assert.equal(wasm.fault(), 0, "engine fault");
  // Every call may grow memory: retain no view across calls.
  const bytes = new DataView(wasm.memory.buffer, wasm.cmd_ptr(), wasm.cmd_len());
  if (!bytes.byteLength) return;
  let at = 0;
  const u8 = () => bytes.getUint8(at++);
  const u16 = () => { const value = bytes.getUint16(at, true); at += 2; return value; };
  const u32 = () => { const value = bytes.getUint32(at, true); at += 4; return value; };
  const str = () => { const length = u32(); const value = text.decode(new Uint8Array(bytes.buffer, bytes.byteOffset + at, length)); at += length; return value; };
  const u64 = () => { const value = bytes.getBigUint64(at, true); at += 8; return value; };
  // A timer's request after its id: kind, no progress, no handles, the delay.
  const timer = () => { assert.equal(u8() + 256 * u8(), 3); assert.equal(u32(), 0); assert.equal(u32(), 0); assert.equal(u32(), 4); assert.equal(u32(), 1000); };
  // Element and attribute names carry their resolved namespace, prefix and
  // local name (Appendix B "expanded-name"). This fixture
  // emits only HTML elements, unnamespaced attributes and ordinary children.
  const name = (namespace) => { assert.equal(u8(), namespace); assert.equal(str(), ""); return str(); };
  assert.equal(u8(), 0, "fixture batches are unmarked");
  while (at < bytes.byteLength) {
    const op = u8();
    if (op === 8) { u32(); u32(); u32(); name(0); assert.equal(u8(), 0); }
    else if (op === 9) { const node = u32(), attribute = name(3); assert.equal(u8(), 1); const value = str(); if (attribute === "aria-label") labels.set(value, node); }
    else if (op === 10) { const node = u32(), parent = u32(); u32(); const value = str(); content.set(node, value); if (listeners.has(parent)) labels.set(value, parent); }
    else if (op === 11) { const node = u32(), handler = u32(); assert.equal(str(), "click"); assert.equal(u8(), 10); assert.equal(u32(), 0); listeners.set(node, handler); }
    else if (op === 12) { content.set(u32(), str()); }
    else if (op === 7) { const id = u32(), length = u32(); templates.set(id, length); at += length; }
    else if (op === 1) { const node = u32(); u32(); u32(); assert.ok(templates.has(u32())); content.set(node, str()); }
    else if (op === 2) { const node = u32(); assert.equal(u16(), 0); content.set(node, str()); }
    else if (op === 5) { content.delete(u32()); }
    else if (op === 6) { u32(); u32(); }
    else if (op === 4) { u32(); u32(); }
    else if (op === 32) { flying.push(u64()); timer(); }
    else if (op === 34) { u64(); timer(); waiting += 1; }
    else if (op === 35) { u64(); flying.push(u64()); waiting -= 1; }
    else throw new Error(`unexpected fixture opcode ${op}`);
  }
  assert.equal(at, bytes.byteLength, "complete command framing");
}
function click(label, measured = false) {
  const node = labels.get(label);
  assert.ok(node !== undefined && listeners.has(node), `missing actionable ${label}`);
  if (measured) wasm.reset_metrics();
  // Include staging in the measured turn. A plain Click has no modifiers or link.
  const pointer = wasm.payload_reserve(2);
  new Uint8Array(wasm.memory.buffer, pointer, 2).set([0, 0]);
  wasm.event(node, listeners.get(node));
  const bytes = Number(wasm.metric(2)), allocations = Number(wasm.metric(0));
  batch();
  return { bytes, allocations };
}
// The answer of the oldest timer: final, tag 5, no handles, its eight-byte time.
const fired = Uint8Array.of(32, 1, 5, 0, 0, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0);
function answer() {
  const id = flying.shift();
  assert.ok(id !== undefined, "a request is in flight");
  wasm.reset_metrics();
  const pointer = wasm.payload_reserve(fired.length);
  new Uint8Array(wasm.memory.buffer, pointer, fired.length).set(fired);
  wasm.event_service(id);
  const bytes = Number(wasm.metric(2)), allocations = Number(wasm.metric(0));
  batch();
  return { bytes, allocations };
}
function median(turn) {
  const samples = Array.from({ length: 21 }, turn);
  return { bytes: samples.map(x => x.bytes).sort((a,b) => a-b)[10], allocations: samples.map(x => x.allocations).sort((a,b) => a-b)[10] };
}
wasm.init(); batch();
const results = [];
for (const size of [1000, 10000]) {
  click(`Fill ${size}`);
  assert.ok([...content.values()].includes("a long row name 7"));
  click("Rename"); // Establish a one-key previous record outside measurement.
  const keyed = median(() => click("Rename", true));
  click("Count");
  const small = median(() => click("Count", true));
  assert.ok([...content.values()].includes(`Count ${size === 1000 ? 22 : 44}`));
  assert.ok([...content.values()].includes(`a long row name 7${"!".repeat(22)}`));
  // Each fill replaces the list, so its reading starts again from zero.
  click(`Values ${size}`);
  click("Bump value");
  const cell = median(() => click("Bump value", true));
  assert.ok([...content.values()].includes("Value 22"));
  click(`Local ${size}`);
  click("Bump local");
  const local = median(() => click("Bump local", true));
  assert.ok([...content.values()].includes("Local 22"));
  // A tenth as many timers: each that waits costs a page that is held some 200
  // bytes, so the growth allowed below is passed many times over.
  const waited = waiting, timers = size / 10;
  click(`Post ${timers}`);
  assert.ok(waiting >= waited + timers - 32 && flying.length === 32, `${waiting} wait and ${flying.length} are in flight`);
  const before = waiting;
  answer();
  const answered = median(answer);
  assert.equal(waiting, before - 22, "each answer sends one that waits");
  assert.ok([...content.values()].includes(`Fired ${size === 1000 ? 22 : 44}`));
  results.push({ size, keyed, small, cell, local, answer: answered });
}
try {
  // The measurements come first, so a failure names every kind that copies.
  console.log(JSON.stringify({ build, lowering, samples: 21, results }));
  const growth = kind => {
    const [low, high] = results.map(result => result[kind].bytes);
    return { low, high, flat: high <= low + 1024 };
  };
  for (const [kind, issue] of Object.entries(expectations[lowering].copying)) {
    const { low, high, flat } = growth(kind);
    console.log(flat
      ? `${kind}: now flat in a ${lowering} ${build} build (${low} B at size 1000, ${high} B at 10000); assert it here and update design.md (${issue})`
      : `${kind}: still copies in a ${lowering} ${build} build, ${low} B at size 1000 and ${high} B at 10000, not asserted: ${issue}`);
  }
  const copied = expectations[lowering].flat.flatMap(kind => {
    const { low, high, flat } = growth(kind);
    return flat ? [] : [`${kind} turn allocates ${low} B at size 1000 and ${high} B at size 10000 (allowed: ${low + 1024})`];
  });
  assert.deepEqual(copied, [], `a turn's allocation grows with data that it doesn't change in a ${lowering} ${build} build`);
} finally {
  wasm.drop();
  assert.equal(Number(wasm.metric(4)), 0, "no live allocations after drop");
  assert.equal(Number(wasm.metric(5)), 0, "no live bytes after drop");
}
