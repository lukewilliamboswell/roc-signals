// jfb-check.mjs --dist DIST_DIR --chrome PATH -- the js-framework-benchmark keyed
// operations on the built roc-signals-keyed app in headless Chrome, with
// DOM checks after each: run, update every 10th, select, swap, remove,
// clear, runlots, add, plus row identity (keyed) across swap and update.
//
// `--counts smoke|full` then loads the app again and counts each keyed
// operation's work at two table sizes, without a clock: the DOM mutations a
// MutationObserver records (nodes added and removed, texts written,
// attributes written) and the engine's work counters (Appendix B). An
// operation that changes a fixed number of rows (select, swap, remove,
// add 1,000) must count exactly the same at both sizes; "update every 10th"
// writes exactly one text in ten rows and "clear" removes every row. The
// `each` site's reconciliation is linear in its list (design.md), so the
// key hashes, key comparisons and rows kept are printed, not held, and so
// are the requested bytes. `smoke` compares about 1,000 rows with about
// 2,000 (`add`); `full`, run locally on the `--opt=size` build by the
// `runtime-scaling` task, about 1,000 with about 10,000 (`runlots`).
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import { launch } from "./cdp.mjs";
import { parseArgs } from "./args.mjs";

const opts = parseArgs(["--wasm", "-", "--runtime", "-", ...process.argv.slice(2)], ["dist", "counts"]);
const dist = opts.dist;
if (opts.counts !== undefined && !["smoke", "full"].includes(opts.counts)) throw new Error("--counts is smoke or full");
const page0 = `<!doctype html><html><body><div id="main"></div><script type="module" src="./main.mjs"></script></body></html>`;
// The counting page mounts the same module through the runtime and keeps the
// runtime where the check can read its work record and the host's metrics.
const countsPage = `<!doctype html><html><body><div id="main"></div><script type="module">
import { mountRocEngineApp } from "./runtime.mjs";
window.rocRuntime = await mountRocEngineApp({ wasmUrl: new URL("./app.wasm", import.meta.url), root: document.getElementById("main") });
</script></body></html>`;
const server = http.createServer((req, res) => {
  const name = path.basename(new URL(req.url, "http://x").pathname) || "index.html";
  if (name === "index.html" || name === "counts.html") {
    res.writeHead(200, { "content-type": "text/html" });
    res.end(name === "index.html" ? page0 : countsPage);
    return;
  }
  const f = path.join(dist, name);
  if (!fs.existsSync(f)) {
    res.writeHead(404);
    res.end();
    return;
  }
  res.writeHead(200, { "content-type": name.endsWith(".wasm") ? "application/wasm" : "text/javascript" });
  res.end(fs.readFileSync(f));
});
await new Promise((r) => server.listen(0, "127.0.0.1", r));
const browser = await launch({ executablePath: opts.chrome });
const page = await browser.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e)));
await page.goto(`http://127.0.0.1:${server.address().port}/index.html`);
await page.waitForSelector("#run");
let failures = 0;
const check = (name, ok, detail = "") => {
  if (!ok) failures += 1;
  console.log(`${ok ? "ok  " : "FAIL"} ${name}${ok ? "" : " " + detail}`);
};
const rows = () => page.evaluate(() => document.querySelectorAll("tbody tr").length);
const label = (i) => page.evaluate((i) => document.querySelectorAll("tbody tr")[i].querySelector("td:nth-child(2) a").textContent, i);
const time = async (name, sel) => {
  const t0 = Date.now();
  await page.click(sel);
  await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => r())));
  return Date.now() - t0;
};
let t = await time("run", "#run");
check(`run: 1000 rows (${t} ms)`, (await rows()) === 1000);
const tr5 = await page.evaluateHandle(() => document.querySelectorAll("tbody tr")[4]);
await time("update", "#update");
check("update: every 10th label ends with !!!", (await label(0)).endsWith(" !!!") && (await label(10)).endsWith(" !!!") && !(await label(1)).endsWith(" !!!"));
check("update keeps row identity", await page.evaluate((r) => r === document.querySelectorAll("tbody tr")[4], tr5));
await page.click("tbody tr:nth-child(3) td:nth-child(2) a");
check("select: row 3 has class danger", await page.evaluate(() => document.querySelectorAll("tbody tr")[2].className === "danger" && document.querySelectorAll("tr.danger").length === 1));
const l1 = await label(1);
const l998 = await label(998);
const tr2 = await page.evaluateHandle(() => document.querySelectorAll("tbody tr")[1]);
await time("swap", "#swaprows");
check("swap: rows 2 and 999 swapped", (await label(1)) === l998 && (await label(998)) === l1);
check("swap moves the row element (keyed)", await page.evaluate((r) => r === document.querySelectorAll("tbody tr")[998], tr2));
const l4 = await label(4);
// The remove glyph has no size without the jfb CSS: dispatch the click on it.
await page.evaluate(() => document.querySelectorAll("tbody tr")[3].querySelector("td:nth-child(3) span").click());
check("remove: 999 rows, row 4 gone", (await rows()) === 999 && (await label(3)) === l4);
t = await time("clear", "#clear");
check(`clear: 0 rows (${t} ms)`, (await rows()) === 0);
t = await time("runlots", "#runlots");
check(`runlots: 10000 rows (${t} ms)`, (await rows()) === 10000);
t = await time("add", "#add");
check(`add: 11000 rows (${t} ms)`, (await rows()) === 11000);
await time("clear", "#clear");
check("clear after runlots: 0 rows", (await rows()) === 0);
check("no page errors", errors.length === 0, errors.join("; "));
if (opts.counts !== undefined) await counts(opts.counts);
await browser.close();
server.close();
console.log(failures === 0 ? "== jfb: all pass" : `== jfb: ${failures} failures`);
process.exit(failures === 0 ? 0 : 1);

// Count one operation's work: the mutations below the table body and the
// engine's work counters and the host's requested bytes for its turn.
async function measure(act) {
  await page.evaluate(() => {
    const body = document.querySelector("tbody");
    window.rocRecords = [];
    window.rocObserver?.disconnect();
    window.rocObserver = new MutationObserver(records => window.rocRecords.push(...records));
    window.rocObserver.observe(body, { childList: true, subtree: true, characterData: true, attributes: true });
    window.rocBefore = window.rocRuntime.workRecord().counters.map(Number);
    window.rocRuntime.x.reset_metrics();
  });
  await act();
  return page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => {
    const records = [...window.rocRecords, ...window.rocObserver.takeRecords()];
    window.rocObserver.disconnect();
    const after = window.rocRuntime.workRecord().counters.map(Number);
    const sum = (kind, field) => records.filter(r => r.type === kind).reduce((n, r) => n + (field ? r[field].length : 1), 0);
    resolve({
      rows: document.querySelectorAll("tbody tr").length,
      dom: { added: sum("childList", "addedNodes"), removed: sum("childList", "removedNodes"), texts: sum("characterData"), attributes: sum("attributes") },
      work: after.map((value, index) => value - (window.rocBefore[index] ?? 0)),
      bytes: Number(window.rocRuntime.x.metric(2)),
    });
  })));
}

async function counts(mode) {
  // Work counters an operation on a fixed number of rows must hold equal at
  // both sizes are every counter but these, which the `each` reconciliation
  // spends on every row of its list (engine/Core.roc's `w_` indices).
  const LINEAR_IN_LIST = new Map([[23, "rows_reused"], [28, "each_key_hashes"], [29, "each_key_compares"]]);
  await page.goto(`http://127.0.0.1:${server.address().port}/counts.html`);
  await page.waitForFunction(() => window.rocRuntime !== undefined && document.querySelector("#run") !== null);
  const rowAt = i => page.evaluate(i => document.querySelectorAll("tbody tr")[i].querySelector("td:nth-child(2) a").click(), i);
  const removeAt = i => page.evaluate(i => document.querySelectorAll("tbody tr")[i].querySelector("td:nth-child(3) span").click(), i);
  const button = sel => () => page.click(sel);
  // The operations on a fixed number of rows, at the table's current size.
  // A first select makes sure the measured one moves the selection from a
  // selected row to another, whatever an earlier size selected.
  const fixed = async () => {
    const out = {};
    out.update = await measure(button("#update"));
    await rowAt(2);
    out.select = await measure(() => rowAt(5));
    out.swap = await measure(button("#swaprows"));
    out.remove = await measure(() => removeAt(3));
    out.add = await measure(button("#add"));
    return out;
  };
  await page.click("#run");
  const small = await fixed();
  if (mode === "full") await page.click("#runlots");
  const large = await fixed();
  const clear = await measure(button("#clear"));
  const rows = [small, large].map(at => at.update.rows);
  console.log(`== jfb counts (${mode}): ${rows.join(" and ")} rows`);
  const quiet = { added: 0, removed: 0, texts: 0, attributes: 0 };
  const expected = at => ({
    update: { ...quiet, texts: Math.ceil(at.update.rows / 10) },
    select: { ...quiet, attributes: 2 },
    remove: { ...quiet, removed: 1 },
    add: { ...quiet, added: 1000 },
  });
  for (const at of [small, large]) {
    for (const [name, dom] of Object.entries(expected(at))) {
      check(`${name} at ${at.update.rows} rows: DOM ${JSON.stringify(at[name].dom)}`, JSON.stringify(at[name].dom) === JSON.stringify(dom), `expected ${JSON.stringify(dom)}`);
    }
  }
  check(`clear removes all ${large.add.rows} rows`, clear.rows === 0 && clear.dom.removed === large.add.rows && clear.dom.added === 0, JSON.stringify(clear.dom));
  for (const name of ["select", "swap", "remove", "add"]) {
    const [a, b] = [small[name], large[name]];
    check(`${name}: the same DOM mutations at both sizes`, JSON.stringify(a.dom) === JSON.stringify(b.dom), `${JSON.stringify(a.dom)} and ${JSON.stringify(b.dom)}`);
    const differ = [];
    for (let index = 1; index < Math.max(a.work.length, b.work.length); index += 1) {
      if (!LINEAR_IN_LIST.has(index) && (a.work[index] ?? 0) !== (b.work[index] ?? 0)) differ.push(`counter ${index}: ${a.work[index] ?? 0} and ${b.work[index] ?? 0}`);
    }
    check(`${name}: the same engine work at both sizes`, differ.length === 0, differ.join(", "));
    const linear = [...LINEAR_IN_LIST].map(([index, label]) => `${label} ${a.work[index] ?? 0} / ${b.work[index] ?? 0}`).join(", ");
    console.log(`     ${name}: ${linear}; requested ${a.bytes} / ${b.bytes} B (not held: the each site compares its whole list)`);
  }
  // A row's label is a text hole: `TEXT` (counter 2) writes it, never a `SETTEXT` (12).
  const updated = at => (at.update.work[2] ?? 0) + (at.update.work[12] ?? 0);
  check("update writes one text per changed row", updated(small) === small.update.dom.texts && updated(large) === large.update.dom.texts, `${updated(small)} and ${updated(large)} TEXT and SETTEXT`);
}
