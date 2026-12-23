// The browser runtime applies an already-decided command stream: its work
// for a batch is linear in the batch, never in the page (design.md, "The
// Browser Runtime"; AGENTS.md, "Maintain the complexity budget"). This
// guard mounts tests/apps/runtime-scaling at three sizes, n, 2n and 4n rows,
// through `runtime.mjs` onto a counting document (counting-dom.mjs), then
// takes turns that each change one row of a short table drawn in the same
// list, or one text, and counts, without a clock:
//
// - the DOM operations the runtime performs, every step of a traversal
//   included, and every lookup, write and visit of its own tables (the
//   node table, the sites' rows, listeners, observations, the effect
//   table);
// - the engine's work counters and the command bytes of each batch;
// - the bytes, allocations and reallocations the Wasm host's allocator
//   serves for the call (`metric`), staging included.
//
// A turn must count exactly the same at every size (Constant in N): one
// that scans the node table, the DOM or the drawn rows per command counts
// more at 4n. The mount must be exactly linear: what it adds from 2n to 4n
// rows is twice what it adds from n to 2n, for every count. The mount's
// requested bytes are held below five times from n to 4n rows: the
// command buffer and the engine's lists grow by doubling, so their bytes
// are linear only within a factor.
//
// The turns write only the short table, never the page's rows: a table
// view's turn is linear in its window (engine/design.md), and under Boxy on
// Roc 0.1.0 a keyed write copies the table it writes (design.md's compiler
// limitations), so a turn on the page's own table would measure the engine
// rather than the runtime and the host. Every build is held to every rule.
//
// `node tests/runtime/runtime-scaling.mjs MODULE.wasm dev|size [smoke|full] [specialized|boxy COMPILER]`
// names the build's optimizer, size mode, lowering and compiler (the label of
// `roc version`, "0.1.0" or a nightly). `smoke` (the default,
// run by `check`) mounts 100 to 400 rows; `full` (the `runtime-scaling` task,
// local) mounts 2,500 to 10,000. `specialized` (the default) holds every turn
// to every rule, and so does `boxy` on any compiler but Roc 0.1.0. There it
// excuses only the known Boxy sparse-write copy on `remove` and `restore`: the
// host's bytes, reallocations and retained bytes print XFAIL, or fail as XPASS
// once they are flat. All DOM, runtime table, engine work-counter,
// command-byte, allocation and other turn rules still hold.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { RocEngineRuntime } from "../../platform/runtime.mjs";
import { CountingDocument, Counter, dispatch, findAll, instrument } from "./counting-dom.mjs";

const [file, build, mode = "smoke", lowering = "specialized", compiler = ""] = process.argv.slice(2);
assert.ok(file && ["dev", "size"].includes(build) && ["smoke", "full"].includes(mode) && ["specialized", "boxy"].includes(lowering) && (lowering !== "boxy" || compiler), "usage: node tests/runtime/runtime-scaling.mjs MODULE.wasm dev|size [smoke|full] [specialized|boxy COMPILER]");
const BOXY_KNOWN = { compiler: "0.1.0", turns: ["remove", "restore"] };
const BOXY_DEFECT = 'design.md compiler limitations, "Boxy copies a sparse write of a large value (Roc 0.1.0 only)": row removal/creation copies the routes list (~85 B/page row) under Boxy; fixed after 0.1.0';
const base = mode === "full" ? 2500 : 100;
const sizes = [base, 2 * base, 4 * base];

const module = await WebAssembly.compile(await readFile(file));
const imports = {};
for (const entry of WebAssembly.Module.imports(module)) {
  (imports[entry.module] ??= {})[entry.name] = () => { throw new Error(`unexpected hosted effect ${entry.name}`); };
}

// Allocator counters (Appendix B, `metric`): 0 allocations, 2 requested
// bytes, 3 reallocations, 5 live bytes. `reset_metrics` resets 0 to 3.
const host = (x, fn) => {
  const live = Number(x.metric(5));
  x.reset_metrics();
  fn();
  return { bytes: Number(x.metric(2)), allocations: Number(x.metric(0)), reallocations: Number(x.metric(3)), retained: Number(x.metric(5)) - live, commands: x.cmd_len() };
};
const work = runtime => runtime.workRecord().counters.map(Number);
const delta = (after, before) => after.map((value, index) => value - (before[index] ?? 0));

// The turns, in order, each one change: a text outside the rows (the first
// turn after the mount, which receives the mount's command buffer), a
// renamed row of the short table, a row's own handler, a removed row, the
// same key put back, and a row moved to the end of the short table.
const turns = [
  { name: "count", button: "Count", shows: page => page.text.includes("Count 1") },
  { name: "rename", button: "Rename", shows: page => page.rows.includes("row 0000007!") },
  { name: "row-handler", row: "row 0000005", shows: page => page.rows.includes("row 0000005?") },
  { name: "remove", button: "Remove", shows: page => !page.rows.some(row => row.startsWith("row 0000007")) },
  { name: "restore", button: "Restore", shows: page => page.rows[7] === "row 0000007" },
  { name: "move", button: "Move", shows: page => page.rows.at(-1) === "row 0000003" && page.ranks.at(-1) === "0001000" },
];

function session(n) {
  const x = new WebAssembly.Instance(module, imports).exports;
  const counter = new Counter();
  const doc = new CountingDocument(counter);
  const root = doc.mountRoot();
  const window = { location: { pathname: "/", search: `?rows=${n}`, hash: "" }, navigator: { onLine: true, hardwareConcurrency: 1 }, addEventListener() {}, removeEventListener() {} };
  const environment = { now: () => 0, seed: () => new Uint8Array(16), languages: () => ["en-US"], timeZone: () => ({ name: "", from_ms: -(2n ** 63n), until_ms: 2n ** 63n - 1n, offsets: [{ from_ms: -(2n ** 63n), minutes: 0 }] }), primaryModifier: () => "Control" };
  const runtime = new RocEngineRuntime(x, root, { document: doc, window, environment, dbg: "off" });
  instrument(runtime, "runtime", counter);
  instrument(runtime.queue, "queue", counter);
  const page = () => {
    const items = findAll(root, el => el.localName === "li");
    const short = items.filter(li => li.textContent.startsWith("row "));
    return { text: root.textContent, page: items.length - short.length, rows: short.map(li => li.textContent), ranks: short.map(li => li.getAttributeNS(null, "data-rank")) };
  };
  const measure = fn => {
    let dom;
    const before = work(runtime);
    const allocator = host(x, () => { dom = counter.measure(fn); });
    assert.equal(runtime.poisoned, null, `the runtime faulted: ${runtime.poisoned?.message}`);
    return { dom, allocator, work: delta(work(runtime), before) };
  };
  const mount = measure(() => runtime.mount());
  const mounted = page();
  assert.equal(mounted.page, n, `the mount draws ${n} rows of the page`);
  assert.equal(mounted.rows.length, 20, "the mount draws the short table");
  assert.equal(mounted.rows[7], "row 0000007");
  const measured = {};
  for (const turn of turns) {
    const target = turn.button !== undefined
      ? findAll(root, el => el.localName === "button" && el.textContent === turn.button)
      : findAll(root, el => el.localName === "button" && el.textContent === turn.row);
    assert.equal(target.length, 1, `one control for ${turn.name}`);
    measured[turn.name] = measure(() => dispatch(target[0], { type: "click" }));
    assert.ok(turn.shows(page()), `${turn.name} shows its change at ${n} rows`);
  }
  runtime.unmount();
  return { n, mount, turns: measured };
}

const results = sizes.map(session);
const problems = [];
const table = [];
const same = (what, values) => {
  if (!values.every(value => value === values[0])) problems.push(`${what}: ${values.join(", ")} at ${sizes.join(", ")} rows`);
};
const keys = list => [...new Set(list.flatMap(Object.keys))].sort();

// A turn: every count equal at every size.
for (const turn of turns) {
  const at = results.map(result => result.turns[turn.name]);
  for (const key of keys(at.map(m => m.dom))) same(`${turn.name}: ${key}`, at.map(m => m.dom[key] ?? 0));
  const width = Math.max(...at.map(m => m.work.length));
  for (let index = 0; index < width; index += 1) same(`${turn.name}: work counter ${index}`, at.map(m => m.work[index] ?? 0));
  for (const key of ["commands", "allocations"]) same(`${turn.name}: host ${key}`, at.map(m => m.allocator[key]));
  const bytes = at.map(m => m.allocator.bytes), reallocations = at.map(m => m.allocator.reallocations), retained = at.map(m => m.allocator.retained);
  const boxyKnown = lowering === "boxy" && compiler === BOXY_KNOWN.compiler && BOXY_KNOWN.turns.includes(turn.name);
  if (boxyKnown) {
    if (bytes.every(value => value === bytes[0])) {
      problems.push(`XPASS ${turn.name} (${build}, boxy, ${compiler}): host requested bytes are now flat (${bytes.join(", ")} B); remove its Boxy exception and update design.md (${BOXY_DEFECT})`);
    } else {
      console.log(`XFAIL ${turn.name} (${build}, boxy, ${compiler}): host requested bytes ${bytes.join(" / ")} B, reallocations ${reallocations.join(" / ")}, retained ${retained.join(" / ")} B; known defect: ${BOXY_DEFECT}`);
    }
  } else {
    same(`${turn.name}: host requested bytes`, bytes);
    same(`${turn.name}: host reallocations`, reallocations);
    // The first turn after the mount is handed the mount's command buffer and
    // lets it go, so it releases at least the mount's commands, less a small
    // buffer of its own. Every later turn retains the same at every size.
    if (turn === turns[0]) {
      const commands = results.map(result => result.mount.allocator.commands);
      if (!retained.every((value, index) => value <= 1024 - commands[index])) problems.push(`${turn.name}: the first turn after the mount retains ${retained.join(", ")} B after a mount of ${commands.join(", ")} command bytes at ${sizes.join(", ")} rows, so it keeps the mount's command buffer`);
    } else same(`${turn.name}: host retained bytes`, retained);
  }
  const ops = Object.entries(at[0].dom).filter(([key]) => key.startsWith("dom.")).reduce((sum, [, value]) => sum + value, 0);
  table.push(`${turn.name.padEnd(12)} dom ops ${String(ops).padStart(4)}  counts ${String(Object.keys(at[0].dom).length).padStart(3)}  commands ${String(at[0].allocator.commands).padStart(5)} B  requested ${bytes.join(" / ")} B`);
}

// The mount: exactly linear in every count, bytes below five times.
const linear = (what, [a, b, c]) => {
  if (c - b !== 2 * (b - a)) problems.push(`mount: ${what} is not linear in rows: ${a}, ${b}, ${c} at ${sizes.join(", ")} rows`);
};
const mounts = results.map(result => result.mount);
for (const key of keys(mounts.map(m => m.dom))) linear(key, mounts.map(m => m.dom[key] ?? 0));
for (let index = 0; index < Math.max(...mounts.map(m => m.work.length)); index += 1) linear(`work counter ${index}`, mounts.map(m => m.work[index] ?? 0));
linear("host commands", mounts.map(m => m.allocator.commands));
const [low, , high] = mounts.map(m => m.allocator.bytes);
if (high >= 5 * low) problems.push(`mount: host requested bytes grow ${(high / low).toFixed(2)} times from ${sizes[0]} to ${sizes[2]} rows (${low} B, ${high} B), at least 5 times`);
const perRow = key => (mounts[2].dom[key] - mounts[1].dom[key]) / (sizes[2] - sizes[1]);
table.unshift(`mount        per row: ${keys(mounts.map(m => m.dom)).filter(key => perRow(key) !== 0).map(key => `${key} ${perRow(key)}`).join(", ")}; requested ${mounts.map(m => m.allocator.bytes).join(" / ")} B`);

console.log(`runtime-scaling (${build}, ${mode}): ${sizes.join(", ")} rows\n${table.join("\n")}`);
assert.deepEqual(problems, [], "the runtime's or the host's work for a batch grows with the page");
console.log("ok   a turn's DOM, table and host work is the same at every size, and a mount's is linear");
