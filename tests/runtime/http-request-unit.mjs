// The runtime decodes a text HTTP request (service kind 1) exactly as the
// engine encodes it, and refuses one that breaks the protocol rather than
// repair it: a GET or HEAD carries no body, so a request asking for one is
// a contract fault, never sent without its body. Only the runtime's
// decoder runs; the protocol tables are the two codes these cases use.
import assert from "node:assert/strict";
import { RocEngineRuntime } from "../../platform/runtime.mjs";

const encoder = new TextEncoder();
const word = n => [n & 255, (n >>> 8) & 255, (n >>> 16) & 255, n >>> 24];
const u64 = n => [...word(Number(BigInt(n) & 0xffffffffn)), ...word(Number((BigInt(n) >> 32n) & 0xffffffffn))];
const str = text => { const bytes = [...encoder.encode(text)]; return [...word(bytes.length), ...bytes]; };
const request = (method, body, maxBytes = 8388608n) => Uint8Array.from([...str(method), ...str("/data"), ...word(0), ...str(body), ...word(0), 1, 1, ...u64(maxBytes)]);
const runtime = { protocol: { HTTP_CACHE: { 1: "default" }, HTTP_CREDENTIALS: { 1: "same-origin" } } };
const decode = (method, body, maxBytes = 8388608n) => RocEngineRuntime.prototype.decodeServiceCommand.call(runtime, { id: 1, kind: 1, progressMs: 0, payload: request(method, body, maxBytes), handles: [], handleKinds: [], tokens: [], preflight: false });

let checks = 0;
for (const method of ["POST", "PUT", "propfind", "GET", "head"]) {
  const effect = decode(method, method === "GET" || method === "head" ? "" : "{}");
  assert.equal(effect.op, "http");
  assert.equal(effect.method, method);
  assert.equal(effect.maxBytes, 8388608n);
  checks++;
}
assert.equal(decode("POST", "{}", 1024n).body, "{}"); checks++;
assert.equal(decode("GET", "", 4096n).maxBytes, 4096n); checks++;
for (const method of ["GET", "get", "HEAD", "HeAd"]) {
  assert.throws(() => decode(method, "x"), error => error.constructor.name === "ContractFault" && error.message === `contract: an HTTP ${method.toUpperCase()} request carries a body`);
  checks++;
}
const truncated = request("GET", "").slice(0, -1);
assert.throws(() => RocEngineRuntime.prototype.decodeServiceCommand.call(runtime, { id: 1, kind: 1, progressMs: 0, payload: truncated, handles: [], handleKinds: [], tokens: [], preflight: false }), error => error.constructor.name === "ContractFault");
checks++;
console.log(`http requests: ${checks} decoding and refusal checks passed`);
