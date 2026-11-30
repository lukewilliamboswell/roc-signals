import assert from "node:assert/strict";
import { browserHandoffs, handoffLink, readHandoffCatalogue } from "../../platform/handoffs.mjs";

function browser(href, type = "navigate") {
  let deliver;
  const win = {
    location: new URL(href),
    performance: { getEntriesByType: () => [{ type }] },
    history: { state: { own: 1 }, replaceState(state, _, url) {
      assert.equal(state, this.state);
      win.location = new URL(url, win.location);
    } },
    launchQueue: { setConsumer(consume) { deliver = consume; } },
  };
  return { win, launch: params => deliver(params) };
}

const { win, launch } = browser("https://app.test/open?theme=dark&roc-link=deep&u=web%2Bexample%3Aopen%3Fid%3D7#top");
const adapter = browserHandoffs(win, { fileLimit: 2 });
const later = [];
const unsubscribe = adapter.subscribe(item => later.push(item));
adapter.prepare();
assert.equal(win.location.href, "https://app.test/open?theme=dark#top");
const first = adapter.start();
launch({ targetURL: "https://app.test/open?roc-handoff=project", files: ["a", "b", "c"] });
launch({ targetURL: "https://other.test/open?roc-handoff=project", files: ["outside"] });
assert.deepEqual(await first, [
  { form: 2, name: "deep", url: "web+example:open?id=7" },
  { form: 1, name: "project", handles: ["a", "b"], handleLimit: 1 },
]);
launch({ targetURL: "https://app.test/open?roc-handoff=project", files: ["d"] });
assert.deepEqual(later, [{ form: 1, name: "project", handles: ["d"], handleLimit: 0 }]);
unsubscribe();
launch({ targetURL: "https://app.test/open?roc-handoff=project", files: ["ignored"] });
assert.equal(later.length, 1);
assert.deepEqual(await adapter.start(), []);

for (const navigation of ["reload", "back_forward"]) {
  const page = browser("https://app.test/open?roc-link=deep&u=web%2Bexample%3Aopen", navigation);
  assert.deepEqual(await browserHandoffs(page.win).start(), []);
  assert.equal(page.win.location.href, "https://app.test/open");
}

const protocolUrl = "https://app.test/open?roc-link=deep&u=web%2Bexample%3Aopen";
for (const queuedFirst of [false, true]) {
  const page = browser(protocolUrl);
  const source = browserHandoffs(page.win);
  if (queuedFirst) page.launch({ targetURL: protocolUrl, files: [] });
  source.prepare();
  if (!queuedFirst) page.launch({ targetURL: protocolUrl, files: [] });
  const captures = [];
  source.subscribe(item => captures.push(item));
  const item = { form: 2, name: "deep", url: "web+example:open" };
  assert.deepEqual(await source.start(), [item]);
  page.launch({ targetURL: protocolUrl, files: [] });
  assert.deepEqual(captures, [item]);
}


const overflowing = browser("https://app.test/");
const bounded = browserHandoffs(overflowing.win, { bound: 1 });
for (const file of ["one", "two"]) overflowing.launch({ targetURL: "https://app.test/?roc-handoff=project", files: [file] });
await assert.rejects(bounded.start(), /resource_limit/);

const kind = { scheme: "example" };
assert.deepEqual(handoffLink(kind, "web+example:open?id=%2B"), { status: 0, value: "example:open?id=%2B" });
assert.deepEqual(handoffLink(kind, "web+other:open"), { status: 2 });
assert.deepEqual(handoffLink(kind, "web+example:" + "é".repeat(4093)), { status: 1, length: 8194, limit: 8192 });

const fixture = [
  0, 2,
  1, "project", "/open", 2,
  "Project", "application/example+json", 1, ".example",
  "Project backup", "application/example+json", 1, ".example-backup",
  2, "deep", "/open", "example",
];
function read(fields) {
  let index = 0;
  const take = () => fields[index++];
  return readHandoffCatalogue({ remaining: () => fields.length - index, u8: take, u32: take, str: take });
}
assert.deepEqual(read(fixture), {
  instances: 0,
  kinds: [
    { form: 1, name: "project", entry: "/open", types: [
      { label: "Project", mime: "application/example+json", extensions: [".example"] },
      { label: "Project backup", mime: "application/example+json", extensions: [".example-backup"] },
    ] },
    { form: 2, name: "deep", entry: "/open", scheme: "example" },
  ],
});
assert.throws(() => read([0, 2, 2, "same", "/", "first", 2, "same", "/", "second"]), /duplicate handoff name/);
assert.throws(() => read([1, 1, 2, "kind", "/", "https"]), /handoff link scheme/);

assert.throws(() => read([0, 1, 2, "kind\n", "/", "example"]), /handoff name/);
assert.throws(() => read([0, 1, 2, "kind", "/", "example\n"]), /handoff link scheme/);
assert.throws(() => read([0, 1, 1, "kind", "/", 1, "Kind", "text/plain\n", 1, ".txt"]), /MIME type/);
assert.throws(() => read([0, 1, 1, "kind", "/", 1, "Kind", "text/plain", 1, ".txt\n"]), /extension/);
