// The index of document key handlers against a walk of all of them: the most
// recently mounted handler that matches hears the key, whatever was mounted,
// released or given another keymap before. And a key's work follows the
// handlers that declare its chord, not those that are live.
import assert from "node:assert/strict";
import { DocumentKeys, matchKey, parseKeymap } from "../../platform/runtime.mjs";

const check = (name, test) => {
  try { test(); console.log(`ok   ${name}`); }
  catch (error) { console.log(`FAIL ${name}: ${error.message.split("\n")[0]}`); process.exitCode = 1; }
};

const chord = (key, { place = "a", modifiers = "-----" } = {}) => `k${place}${modifiers}${new TextEncoder().encode(key).length}:${key}`;
const map = (text) => parseKeymap(text, 2);
const press = (key, more = {}) => ({ key, code: /^[a-z]$/i.test(key) ? `Key${key.toUpperCase()}` : "", keyCode: 0, target: null, ...more });
const text = { nodeType: 1, tagName: "TEXTAREA" };
const hears = (keys, event) => keys.hear(event, [])?.entry.el ?? null;

check("the newest match wins, and an older one again after its release", () => {
  const keys = new DocumentKeys();
  keys.mount("shell", {}, map(chord("a")));
  keys.mount("every", {}, map("a*"));
  keys.mount("modal", {}, map(chord("a")));
  assert.equal(hears(keys, press("a")), "modal");
  keys.release("modal");
  assert.equal(hears(keys, press("a")), "every");
  keys.release("every");
  assert.equal(hears(keys, press("a")), "shell");
  assert.equal(hears(keys, press("b")), null);
});

check("a keymap written for a live handler counts for the next key and keeps its place", () => {
  const keys = new DocumentKeys();
  keys.mount("old", {}, map(chord("a")));
  keys.mount("new", {}, map(chord("b")));
  keys.remap("old", map(chord("b")));
  assert.equal(hears(keys, press("a")), null);
  assert.equal(hears(keys, press("b")), "new");
  keys.release("new");
  assert.equal(hears(keys, press("b")), "old");
});

check("a handler that is written, released and mounted again in one batch is the newest", () => {
  const keys = new DocumentKeys();
  keys.mount("one", {}, map(chord("a")));
  keys.mount("two", {}, map(chord("a")));
  keys.remap("one", map(chord("b")));
  keys.release("one");
  keys.mount("one", {}, map(chord("a")));
  assert.equal(hears(keys, press("a")), "one");
  assert.equal(hears(keys, press("b")), null);
});

check("a chord outside text entry leaves the key to an older handler there", () => {
  const keys = new DocumentKeys();
  keys.mount("anywhere", {}, map(chord("a")));
  keys.mount("outside", {}, map(chord("a", { place: "o" })));
  assert.equal(hears(keys, press("a")), "outside");
  assert.equal(hears(keys, press("a", { target: text })), "anywhere");
});

check("a layout without the letter finds the physical key", () => {
  const keys = new DocumentKeys();
  keys.mount("undo", {}, map(chord("z", { modifiers: "----P" })));
  assert.equal(hears(keys, press("\u044f", { code: "KeyZ", metaKey: true })), "undo");
});

check("any order of mounts, releases and new keymaps hears as a walk does", () => {
  let seed = 7;
  const draw = (n) => { seed = (seed * 1103515245 + 12345) % 2147483648; return Math.floor(seed / 65536) % n; };
  const keymap = () => map([0, 1].map(() => chord("abc1"[draw(4)], { place: "ao"[draw(2)] })).join("") + (draw(5) === 0 ? "o*" : ""));
  const keys = new DocumentKeys();
  let walk = [];
  for (let step = 0; step < 4000; step += 1) {
    const el = draw(24), at = walk.findIndex((entry) => entry.el === el);
    if (at < 0) {
      const own = keymap();
      keys.mount(el, {}, own);
      walk.push({ el, own });
    } else if (draw(2) === 0) {
      keys.release(el);
      walk.splice(at, 1);
    } else {
      walk[at].own = keymap();
      keys.remap(el, walk[at].own);
    }
    const event = press(draw(6) === 0 ? "\u044f" : "abc1d"[draw(5)], { target: draw(2) ? text : null, isComposing: draw(8) === 0, ...(draw(3) === 0 ? { code: "KeyB" } : {}) });
    const expected = walk.findLast(({ own }) => matchKey(own, event, []) !== null)?.el ?? null;
    assert.equal(hears(keys, event), expected, `step ${step}`);
  }
  for (const { el } of walk) keys.release(el);
  assert.deepEqual([keys.live.size, keys.exact.size, keys.physical.size, keys.every.size], [0, 0, 0, 0]);
});

check("a key asks the handlers of its chord alone, at 16, 64 and 256 handlers", () => {
  const own = (i) => chord(String.fromCodePoint(0x4e00 + i));
  const hit = [16, 64, 256].map((n) => {
    const keys = new DocumentKeys();
    let asks = 0;
    for (let i = 0; i < n; i += 1) {
      const { exact, physical } = map(own(i));
      const counted = new Map(exact);
      counted.get = (key) => { asks += 1; return Map.prototype.get.call(counted, key); };
      keys.mount(i, {}, { exact: counted, physical, every: null });
    }
    asks = 0;
    assert.equal(hears(keys, press(String.fromCodePoint(0x4e00 + n - 1))), n - 1);
    return asks;
  });
  assert.deepEqual(hit, [1, 1, 1]);
});
