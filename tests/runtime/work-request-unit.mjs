// A work request (SERVICE_FX kind 8) with a value or an operand outside the request
// is a `contract` fault (design.md, Appendix B, FX kinds), not an executor
// failure. Each case is a raw command batch, encoded here independently of
// the engine's encoder, applied by a runtime bound to the test fixture's
// protocol facts; only the host exports are fake.
import assert from "node:assert/strict";
import { RocEngineRuntime, PROTOCOL_VERSION, readDeclarations } from "../../platform/runtime.mjs";
import { protocolFixtureFacts, protocolFixtureSection } from "../browser/protocol-fixture.mjs";

const check = (name, test) => {
  try { test(); console.log(`ok   ${name}`); }
  catch (error) { console.log(`FAIL ${name}: ${error.message.split("\n")[0]}`); process.exitCode = 1; }
};
const word = n => [n & 255, (n >>> 8) & 255, (n >>> 16) & 255, n >>> 24];
const part = (tag, bytes) => [tag, ...word(bytes.length), ...bytes];
const text = value => { const bytes = [...new TextEncoder().encode(value)]; return [...word(bytes.length), ...bytes]; };
const FX = protocolFixtureFacts.ops.find(row => row.name === "SERVICE_FX").code;
const legacyFx = protocolFixtureFacts.ops.find(row => row.name === "RESERVED_13").code;
const natural = n => [...word(n), ...word(0)];
const declarations = Uint8Array.from([...part(2, word(0)), ...part(5, word(0)), ...part(6, word(0)), ...part(10, [110, 1]), ...part(11, word(0)), ...protocolFixtureSection, ...part(14, [0]), ...part(16, [0, ...word(0)]), ...part(17, [...word(2), ...text("sum"), ...text("index")])]);

const runtimeWith = batch => {
  const memory = new WebAssembly.Memory({ initial: 2 });
  let length = 0;
  const x = {
    memory, protocol_version: () => PROTOCOL_VERSION, dbg_ptr: () => 0, dbg_len: () => 0,
    boot_keys() { new Uint8Array(memory.buffer).set(declarations); length = declarations.length; },
    cmd_ptr: () => 0, cmd_len: () => length, fault: () => 0, err_ptr: () => 0, err_len: () => 0,
    handles_released: () => 0, work_len: () => 0, metric: () => 0n, drop() {},
  };
  const root = { nodeType: 1, hasAttributeNS: () => false, addEventListener() {}, removeEventListener() {}, textContent: "" };
  const runtime = new RocEngineRuntime(x, root, { manualEffects: true, module: {} });
  // The fixture's bindings, read through the ordinary declaration reader;
  // the batch is then applied as a mounted runtime applies one.
  const declared = readDeclarations(x);
  runtime.protocol = declared.bindings;
  runtime.workerNames = declared.workerNames;
  new Uint8Array(memory.buffer).set(batch); length = batch.length;
  const error = console.error; console.error = () => {};
  try { runtime.guard(() => runtime.apply()); } finally { console.error = error; }
  return runtime;
};

// Keep ordered handles in the generic envelope; the worker body carries ranges.
const frame = (payload, tokens = []) => [0, FX, ...natural(1), 8, 0, ...word(0), ...word(tokens.length), ...tokens.flatMap(natural), ...word(payload.length), ...payload];
const work = ({ input = [1, 2, 3], files = [], tokens = [], cancel = 1, flag = 0, prep = [], task = text("sum") } = {}) =>
  frame([...task, ...word(input.length), ...input, ...word(files.length), ...files.flat(), ...word(0), cancel, flag, ...prep], tokens);

check("a well-formed work request retains the input independently of linear memory", () => {
  const runtime = runtimeWith(work());
  assert.equal(runtime.poisoned, null);
  assert.equal(runtime.pendingEffects().length, 1);
  new Uint8Array(runtime.x.memory.buffer).fill(0);
  assert.deepEqual([...runtime.live.get(1).req.input], [1, 2, 3]);
});
check("a well-formed preparation's task is accepted", () => {
  const runtime = runtimeWith(work({ flag: 1, prep: [...text("index"), ...word(2), ...word(0)] }));
  assert.equal(runtime.poisoned, null);
});

const contract = (name, batch, detail) => check(name, () => {
  const runtime = runtimeWith(batch);
  assert.equal(runtime.poisoned?.class, "contract", `class ${runtime.poisoned?.class}: ${runtime.poisoned?.message}`);
  if (detail) assert.match(runtime.poisoned.message, detail);
});
contract("input longer than the request is a contract fault", frame([...text("sum"), ...word(1000), 1, 2, 3]), /short Web service operand/);
contract("a truncated task name is a contract fault", frame([...word(1000), 115]), /short Web service operand/);
contract("a task outside the compiled catalogue is a contract fault", work({ task: text("missing") }), /compiled catalogue/);
contract("file ranges beyond the request are a contract fault", frame([...text("sum"), ...word(0), ...word(1)]), /ordered Blob handles/);
contract("a request cut before its policy bytes is a contract fault", work().slice(0, -3), /short service command/);
contract("cancel policy 0 is a contract fault", work({ cancel: 0 }), /worker timeout or policy/);
contract("cancel policy 3 is a contract fault", work({ cancel: 3 }), /worker timeout or policy/);
contract("prepared flag 2 is a contract fault", work({ flag: 2 }), /worker timeout or policy/);
contract("a preparation's input longer than the input is a contract fault", work({ flag: 1, prep: [...text("index"), ...word(4), ...word(0)] }), /preparation operands/);
contract("a preparation's files beyond the request's files are a contract fault", work({ flag: 1, prep: [...text("index"), ...word(0), ...word(1)] }), /preparation operands/);
contract("a preparation cut before its operands is a contract fault", work({ flag: 1, prep: [...text("index"), ...word(0)] }), /short Web service operand/);
contract("a truncated preparation name is a contract fault", work({ flag: 1, prep: [...word(1000)] }), /short Web service operand/);
const invalidName = [...word(2), 0xc3, 0x28];
contract("an unheld Blob handle is a contract fault", work({ tokens: [0x1010001], files: [[...natural(0), ...natural(0)]] }), /unheld handle/);
contract("a task name that is not UTF-8 is a contract fault", work({ task: invalidName }), /invalid Web service text/);
contract("a preparation name that is not UTF-8 is a contract fault", work({ flag: 1, prep: [...invalidName, ...word(0), ...word(0)] }), /invalid Web service text/);
contract("the retired worker FX layout is rejected", [0, legacyFx, ...natural(1), 8, ...text("sum"), ...word(0), ...word(0), ...word(0), 1, 0]);

// onWorkerFault is the page's own observer, called just before a lost
// job's WorkLost result is delivered: one that throws must not keep that
// result from its request, which would leave the request unanswered.
check("an onWorkerFault observer that throws changes nothing", () => {
  const runtime = runtimeWith([0]);
  runtime.onWorkerFault = () => { throw new Error("observer broke"); };
  const error = console.error; console.error = () => {};
  try { assert.equal(runtime.reportLost({ id: 1, task: "sum" }, 4, "app_crash: boom"), "app_crash"); }
  finally { console.error = error; }
});

// A posted request without a slot (design.md, "Posts that wait") is held as it
// was decoded and starts under the id that SERVICE_SEND gives it.
const code = name => protocolFixtureFacts.ops.find(row => row.name === name).code;
const waiting = ticket => [code("SERVICE_WAIT"), ...natural(ticket), ...work().slice(10)];
const send = (ticket, id) => [code("SERVICE_SEND"), ...natural(ticket), ...natural(id)];
const drop = ticket => [code("SERVICE_DROP"), ...natural(ticket)];
check("a waiting request starts under its id once it is sent, and a dropped one never does", () => {
  const held = runtimeWith([0, ...waiting(1), ...waiting(2), ...waiting(3)]);
  assert.equal(held.poisoned, null);
  assert.equal(held.pendingEffects().length, 0);
  assert.equal(held.waiting.size, 3);
  const runtime = runtimeWith([0, ...waiting(1), ...waiting(2), ...waiting(3), ...drop(1), ...send(2, 7)]);
  assert.equal(runtime.poisoned, null);
  assert.deepEqual([...runtime.waiting.keys()], [3]);
  assert.deepEqual([...runtime.live.keys()], [7]);
  assert.equal(runtime.live.get(7).req.id, 7);
  assert.deepEqual([...runtime.live.get(7).req.input], [1, 2, 3]);
});
contract("sending a ticket that nothing holds is a contract fault", [0, ...send(1, 1)], /no request waits under ticket 1/);
contract("dropping a ticket that nothing holds is a contract fault", [0, ...drop(1)], /no request waits under ticket 1/);
contract("a request can't wait twice under one ticket", [0, ...waiting(1), ...waiting(1)], /ticket 1 already waits/);
check("a notice goes to the log and changes nothing", () => {
  const said = []; const warn = console.warn; console.warn = text => said.push(text);
  try { assert.equal(runtimeWith([0, code("NOTICE"), ...text("Too many.")]).poisoned, null); } finally { console.warn = warn; }
  assert.deepEqual(said, ["roc engine: Too many."]);
});
check("a throwing console.warn on a notice does not poison the runtime", () => {
  const warn = console.warn; console.warn = () => { throw new Error("log broke"); };
  try { assert.equal(runtimeWith([0, code("NOTICE"), ...text("Too many.")]).poisoned, null); } finally { console.warn = warn; }
});
check("unmount clears waiting requests and service routes", () => {
  const runtime = runtimeWith([0, ...waiting(1), ...waiting(2), ...send(2, 7)]);
  assert.equal(runtime.waiting.size, 1);
  assert.equal(runtime.serviceRoutes.size, 1);
  runtime.unmount();
  assert.equal(runtime.waiting.size, 0);
  assert.equal(runtime.serviceRoutes.size, 0);
});
check("a waiting request uses wide 64-bit ticket and request ids", () => {
  const bigTicket = 2n ** 32n + 5n;
  const bigId = 2n ** 32n + 9n;
  const u64 = n => { const out = []; for (let i = 0; i < 8; i++) out.push(Number((n >> BigInt(i * 8)) & 255n)); return out; };
  const runtime = runtimeWith([0, code("SERVICE_WAIT"), ...u64(bigTicket), ...work().slice(10), code("SERVICE_SEND"), ...u64(bigTicket), ...u64(bigId)]);
  assert.equal(runtime.poisoned, null);
  assert.equal(runtime.waiting.size, 0);
  assert.equal(runtime.live.has(Number(bigId)), true);
  assert.equal(runtime.live.get(Number(bigId)).req.id, Number(bigId));
});
