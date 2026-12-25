// A minimal Chrome DevTools Protocol client for the browser tests.
//
// It launches the declared Chrome headless with a private profile, speaks CDP
// over Node's built-in WebSocket or a private pipe, and offers the small part of the familiar
// puppeteer page API the tests use: browser contexts and pages, evaluate with
// element handles as arguments, scripts on new documents, navigation, waiting,
// real mouse clicks and real key events, and raw CDP sessions. There is no
// npm dependency, so the browser tests need only the `node` and `chrome`
// tools that Blueprint.roc declares.
import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

// `args` adds command-line switches, such as `--js-flags=...` to pin the
// engine's Wasm tiers for a test of stack depth. `env` adds environment
// variables to Chrome's own, such as a private XDG data directory for a test
// that installs an app.
export async function launch({ executablePath, timeoutMs = 20000, args = [], pipe = false, env = {} }) {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), "roc-signals-chrome-"));
  const child = spawn(
    executablePath,
    [
      "--headless=new",
      "--no-sandbox",
      "--disable-gpu",
      // Chromium's test switch prevents nondeterministic OS window occlusion
      // from backgrounding an otherwise foreground page. CDP focus alone can
      // leave a headless macOS document hidden and stop its real frames.
      // https://source.chromium.org/chromium/chromium/src/+/main:content/public/common/content_switches.cc
      "--disable-backgrounding-occluded-windows",
      "--no-first-run",
      "--no-default-browser-check",
      "--disable-extensions",
      pipe ? "--remote-debugging-pipe" : "--remote-debugging-port=0",
      `--user-data-dir=${profile}`,
      ...args,
      "about:blank",
    ],
    { stdio: pipe ? ["ignore", "ignore", "pipe", "pipe", "pipe"] : ["ignore", "ignore", "pipe"], detached: true, env: { ...process.env, ...env } },
  );
  // Chrome never outlives this process: whatever ends it (a normal exit, a
  // thrown error, a failed test's process.exit, or SIGINT/SIGTERM from a
  // timeout), the browser is killed and its profile removed. Only SIGKILL of
  // node itself cannot be caught; the scripts' callers use SIGTERM.
  const cleanup = () => {
    if (child.exitCode === null && child.signalCode === null) {
      try {
        process.kill(-child.pid, "SIGKILL");
      } catch (_) {
        child.kill("SIGKILL");
      }
    }
    fs.rmSync(profile, { recursive: true, force: true });
  };
  process.on("exit", cleanup);
  for (const sig of ["SIGINT", "SIGTERM", "SIGHUP"]) {
    process.on(sig, () => {
      cleanup();
      process.exit(128 + (sig === "SIGINT" ? 2 : sig === "SIGTERM" ? 15 : 1));
    });
  }
  process.on("uncaughtException", (e) => {
    console.error(e);
    cleanup();
    process.exit(1);
  });
  process.on("unhandledRejection", (e) => {
    console.error(e);
    cleanup();
    process.exit(1);
  });
  if (pipe) {
    child.stderr.resume();
    return new Browser(child, Connection.overPipe(child.stdio[3], child.stdio[4]), profile);
  }
  const wsUrl = await new Promise((resolve, reject) => {
    let buf = "";
    const timer = setTimeout(() => reject(new Error(`chrome did not start within ${timeoutMs} ms: ${buf}`)), timeoutMs);
    timer.unref();
    child.stderr.on("data", (d) => {
      buf += d.toString();
      const m = buf.match(/DevTools listening on (ws:\/\/\S+)/);
      if (m) {
        clearTimeout(timer);
        resolve(m[1]);
      }
    });
    child.on("exit", (code) => reject(new Error(`chrome exited with ${code}: ${buf}`)));
  });
  const conn = await Connection.open(wsUrl);
  return new Browser(child, conn, profile);
}

class Connection {
  static async open(url) {
    const ws = new WebSocket(url);
    await new Promise((resolve, reject) => {
      ws.onopen = resolve;
      ws.onerror = (e) => reject(new Error(`CDP connection failed: ${e.message ?? e}`));
    });
    return new Connection(ws);
  }

  // Chrome grants the installed-app test commands only to trusted clients.
  // The DevTools pipe carries NUL-delimited JSON messages in each direction.
  static overPipe(toChrome, fromChrome) {
    const transport = { send: data => toChrome.write(`${data}\0`) };
    let buffered = "";
    fromChrome.setEncoding("utf8");
    fromChrome.on("data", chunk => {
      buffered += chunk;
      let delimiter;
      while ((delimiter = buffered.indexOf("\0")) >= 0) {
        const data = buffered.slice(0, delimiter);
        buffered = buffered.slice(delimiter + 1);
        transport.onmessage({ data });
      }
    });
    // If Chrome closes unexpectedly, outstanding requests reach their CDP deadline.
    toChrome.on("error", () => {});
    return new Connection(transport);
  }

  constructor(ws) {
    this.ws = ws;
    this.next = 1;
    this.waiting = new Map();
    this.listeners = new Map();
    // A passive bounded protocol trace survives a renderer that stops answering.
    // Keep names/timings only, never function arguments or application payloads.
    this.trace = [];
    this.traceAt = 0;
    ws.onmessage = (m) => {
      const msg = JSON.parse(typeof m.data === "string" ? m.data : m.data.toString());
      if (msg.id !== undefined) {
        const w = this.waiting.get(msg.id);
        this.remember("answer", w?.method ?? "late answer", msg.id, msg.sessionId);
        if (!w) return;
        this.waiting.delete(msg.id);
        if (msg.error) w.reject(new Error(`${w.method}: ${msg.error.message}`));
        else w.resolve(msg.result);
      } else {
        this.remember("event", msg.method, null, msg.sessionId);
        const key = `${msg.sessionId ?? ""}:${msg.method}`;
        for (const fn of this.listeners.get(key) ?? []) fn(msg.params);
      }
    };
  }

  remember(direction, method, id, sessionId) {
    this.trace[this.traceAt] = { ms: Math.round(performance.now()), direction, method, id, session: sessionId ?? null };
    this.traceAt = (this.traceAt + 1) % 128;
  }

  recent() {
    return this.trace.length < 128 ? this.trace : this.trace.slice(this.traceAt).concat(this.trace.slice(0, this.traceAt));
  }

  send(method, params = {}, sessionId = undefined) {
    const id = this.next++;
    const msg = { id, method, params };
    if (sessionId) msg.sessionId = sessionId;
    this.remember("request", method, id, sessionId);
    // A protocol call that never answers fails the test instead of hanging it.
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.waiting.delete(id);
        reject(new Error(`${method}: no answer within 120 s; recent protocol trace ${JSON.stringify(this.recent())}`));
      }, 120000);
      this.waiting.set(id, {
        resolve: (v) => (clearTimeout(timer), resolve(v)),
        reject: (e) => (clearTimeout(timer), reject(e)),
        method,
      });
      this.ws.send(JSON.stringify(msg));
    });
  }

  on(sessionId, method, fn) {
    const key = `${sessionId ?? ""}:${method}`;
    if (!this.listeners.has(key)) this.listeners.set(key, []);
    this.listeners.get(key).push(fn);
  }

  off(sessionId) {
    for (const key of [...this.listeners.keys()]) if (key.startsWith(`${sessionId}:`)) this.listeners.delete(key);
  }
}

class Browser {
  constructor(child, conn, profile) {
    this.child = child;
    this.conn = conn;
    this.profile = profile;
  }

  // The running browser reports its version through one portable protocol;
  // desktop Chrome's --version command does not exit on every system.
  async version() {
    return this.send("Browser.getVersion");
  }

  send(method, params) {
    return this.conn.send(method, params);
  }

  // Recent Chrome PWA commands can return a tab target instead of a page.
  async attachPage(targetId) {
    const { targetInfo } = await this.send("Target.getTargetInfo", { targetId });
    if (targetInfo.type !== "tab") return attachPage(this.conn, targetId);
    const { sessionId: tab } = await this.send("Target.attachToTarget", { targetId, flatten: true });
    const attached = new Promise(resolve => this.conn.on(tab, "Target.attachedToTarget", resolve));
    await this.conn.send("Target.setAutoAttach", {
      autoAttach: true, waitForDebuggerOnStart: false, flatten: true, filter: [{ type: "page" }],
    }, tab);
    const { sessionId, targetInfo: pageInfo } = await withTimeout(attached, 10000, "tab has no page target");
    const page = new Page(this.conn, sessionId, pageInfo.targetId);
    await page.init();
    return page;
  }

  // An isolated context: fresh storage, fresh pages.
  async createBrowserContext() {
    const { browserContextId } = await this.conn.send("Target.createBrowserContext");
    const conn = this.conn;
    const pages = [];
    return {
      newPage: async () => {
        const p = await openPage(conn, browserContextId);
        pages.push(p);
        return p;
      },
      close: async () => {
        for (const p of pages) await p.closeTarget();
        await conn.send("Target.disposeBrowserContext", { browserContextId });
      },
    };
  }

  // A page in its own browser context; `page.close()` disposes both.
  async newPage() {
    const ctx = await this.createBrowserContext();
    const page = await ctx.newPage();
    page.close = () => ctx.close();
    return page;
  }

  async close() {
    try {
      await this.conn.send("Browser.close");
    } catch (_) {
      this.child.kill("SIGKILL");
    }
    await new Promise((r) => (this.child.exitCode !== null || this.child.signalCode !== null ? r() : this.child.on("exit", r)));
    fs.rmSync(this.profile, { recursive: true, force: true });
  }
}

async function withTimeout(promise, time, message) {
  let timer;
  try {
    const deadline = new Promise((_, reject) => { timer = setTimeout(() => reject(new Error(message)), time); });
    return await Promise.race([promise, deadline]);
  } finally {
    clearTimeout(timer);
  }
}

async function openPage(conn, browserContextId) {
  const { targetId } = await conn.send("Target.createTarget", { url: "about:blank", browserContextId });
  return attachPage(conn, targetId);
}

async function attachPage(conn, targetId) {
  const { sessionId } = await conn.send("Target.attachToTarget", { targetId, flatten: true });
  const page = new Page(conn, sessionId, targetId);
  await page.init();
  return page;
}

// Key definitions for the named keys the tests press.
const keyDefs = {
  Backspace: { code: "Backspace", vk: 8 },
  Tab: { code: "Tab", vk: 9 },
  Enter: { code: "Enter", vk: 13, text: "\r" },
  Escape: { code: "Escape", vk: 27 },
  End: { code: "End", vk: 35 },
  Home: { code: "Home", vk: 36 },
  ArrowLeft: { code: "ArrowLeft", vk: 37 },
  ArrowUp: { code: "ArrowUp", vk: 38 },
  ArrowRight: { code: "ArrowRight", vk: 39 },
  ArrowDown: { code: "ArrowDown", vk: 40 },
  Delete: { code: "Delete", vk: 46 },
  Shift: { code: "ShiftLeft", vk: 16, modifier: 8 },
  Control: { code: "ControlLeft", vk: 17, modifier: 2 },
  Alt: { code: "AltLeft", vk: 18, modifier: 1 },
};

class Keyboard {
  constructor(page) {
    this.page = page;
    this.modifiers = 0;
  }

  def(key) {
    if (keyDefs[key]) return keyDefs[key];
    if (key.length === 1) {
      const up = key.toUpperCase();
      const letter = /[A-Z]/.test(up);
      return { code: letter ? `Key${up}` : "", vk: letter ? up.charCodeAt(0) : 0, text: key };
    }
    throw new Error(`unknown key ${key}`);
  }

  async down(key) {
    const d = this.def(key);
    if (d.modifier) this.modifiers |= d.modifier;
    // With Control held a letter is a command, not text (Ctrl+A selects all).
    const ctrl = (this.modifiers & 2) !== 0;
    const text = d.text && !ctrl ? d.text : undefined;
    const commands = ctrl && key.toLowerCase() === "a" ? ["selectAll"] : undefined;
    await this.page.send("Input.dispatchKeyEvent", {
      type: text ? "keyDown" : "rawKeyDown",
      key,
      code: d.code,
      windowsVirtualKeyCode: d.vk,
      modifiers: this.modifiers,
      text,
      unmodifiedText: text,
      commands,
    });
  }

  async up(key) {
    const d = this.def(key);
    if (d.modifier) this.modifiers &= ~d.modifier;
    await this.page.send("Input.dispatchKeyEvent", { type: "keyUp", key, code: d.code, windowsVirtualKeyCode: d.vk, modifiers: this.modifiers });
  }

  async press(key) {
    await this.down(key);
    await this.up(key);
  }

  async type(text) {
    for (const ch of text) await this.press(ch);
  }
}

class ElementHandle {
  constructor(page, objectId) {
    this.page = page;
    this.objectId = objectId;
  }

  asElement() {
    return this;
  }

  evaluate(fn, ...args) {
    return this.page.callOn(fn, [this, ...args]);
  }

  async focus() {
    await this.evaluate((e) => e.focus());
  }

  async click() {
    const box = await this.evaluate((e) => {
      e.scrollIntoView({ block: "center", inline: "center" });
      const r = e.getBoundingClientRect();
      return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
    });
    await this.page.clickAt(box);
  }

  async type(text) {
    await this.focus();
    await this.page.keyboard.type(text);
  }
}

class Page {
  constructor(conn, sessionId, targetId) {
    this.conn = conn;
    this.sessionId = sessionId;
    this.targetId = targetId;
    this.errors = [];
    this.handlers = { pageerror: [], console: [] };
    this.keyboard = new Keyboard(this);
  }

  send(method, params) {
    return this.conn.send(method, params, this.sessionId);
  }

  on(event, fn) {
    this.handlers[event].push(fn);
  }

  async init() {
    this.conn.on(this.sessionId, "Runtime.exceptionThrown", (p) => {
      const d = p.exceptionDetails;
      const text = d.exception?.description ?? d.text;
      this.errors.push(text);
      for (const fn of this.handlers.pageerror) fn(new Error(text));
    });
    this.conn.on(this.sessionId, "Runtime.consoleAPICalled", (p) => {
      const text = p.args.map((a) => a.value ?? a.description ?? "").join(" ");
      if (p.type === "error") this.errors.push(text);
      const msg = { type: () => p.type, text: () => text };
      for (const fn of this.handlers.console) fn(msg);
    });
    await this.send("Page.enable");
    await this.send("Runtime.enable");
  }

  // Call `fn` in the page with `args`, which may be element handles; returns
  // the JSON value, or a handle when `handle` is set.
  async callOn(fn, args, handle = false) {
    const g = await this.send("Runtime.evaluate", { expression: "globalThis" });
    const r = await this.send("Runtime.callFunctionOn", {
      // A value that does not serialise (a cycle, a DOM node) comes back as
      // undefined, as with puppeteer, instead of failing the call.
      functionDeclaration: handle
        ? fn.toString()
        : `async function (...a) { const r = await (${fn.toString()}).apply(this, a); try { return r === undefined ? undefined : JSON.parse(JSON.stringify(r)); } catch (_) { return undefined; } }`,
      objectId: g.result.objectId,
      arguments: args.map((a) => (a instanceof ElementHandle ? { objectId: a.objectId } : { value: a })),
      awaitPromise: true,
      returnByValue: !handle,
    });
    if (r.exceptionDetails) throw new Error(`evaluate: ${r.exceptionDetails.exception?.description ?? r.exceptionDetails.text}`);
    if (!handle) return r.result.value;
    return r.result.objectId ? new ElementHandle(this, r.result.objectId) : null;
  }

  async evaluate(fn, ...args) {
    if (typeof fn !== "string") return this.callOn(fn, args);
    const r = await this.send("Runtime.evaluate", { expression: fn, awaitPromise: true, returnByValue: true });
    if (r.exceptionDetails) throw new Error(`evaluate: ${r.exceptionDetails.exception?.description ?? r.exceptionDetails.text}`);
    return r.result.value;
  }

  evaluateHandle(fn, ...args) {
    return this.callOn(fn, args, true);
  }

  $(selector) {
    return this.callOn((s) => document.querySelector(s), [selector], true);
  }

  async $eval(selector, fn, ...args) {
    const h = await this.$(selector);
    if (!h) throw new Error(`no element ${selector}`);
    return h.evaluate(fn, ...args);
  }

  async click(selector) {
    const h = await this.$(selector);
    if (!h) throw new Error(`no element ${selector}`);
    await h.click();
  }

  async evaluateOnNewDocument(fn, ...args) {
    const source = typeof fn === "string" ? fn : `(${fn})(...${JSON.stringify(args)})`;
    await this.send("Page.addScriptToEvaluateOnNewDocument", { source });
  }

  async goto(url) {
    const loaded = new Promise((r) => this.conn.on(this.sessionId, "Page.loadEventFired", r));
    const r = await this.send("Page.navigate", { url });
    if (r.errorText) throw new Error(`navigate ${url}: ${r.errorText}`);
    await loaded;
  }

  // Poll until `fn` (a function with `args`, or an expression) is truthy.
  async waitForFunction(fn, { timeout = 20000 } = {}, ...args) {
    const t0 = Date.now();
    let refused = null;
    for (;;) {
      try {
        if (await (typeof fn === "string" ? this.evaluate(`!!(${fn})`) : this.callOn(fn, args))) return;
        refused = null;
      } catch (error) {
        // A navigation in flight destroys the context; poll again.
        refused = error.message;
      }
      if (Date.now() - t0 > timeout) throw new Error(`timed out waiting for ${fn}; ${refused ? `the last try failed: ${refused}; ` : ""}${await this.loading()}`);
      await new Promise((r) => setTimeout(r, 20));
    }
  }

  // How far the document has loaded: a file it waits for is missing from the
  // list, because the browser lists a file when it has all of it.
  async loading() {
    const page = await this.evaluate(() => ({
      url: location.href,
      state: document.readyState,
      visible: document.visibilityState,
      age: Math.round(performance.now()),
      loaded: performance.getEntriesByType("resource").map((file) => `${file.name.split("/").at(-1)} at ${Math.round(file.responseEnd)}`),
    })).catch((error) => ({ unread: error.message }));
    return `the page: ${JSON.stringify({ ...page, errors: this.errors.slice(-3) })}`;
  }

  waitForSelector(selector, opts) {
    return this.waitForFunction((s) => document.querySelector(s) !== null, opts, selector);
  }

  title() {
    return this.evaluate(() => document.title);
  }

  // A CDP session on this page, for protocol calls such as IME input.
  async createCDPSession() {
    return { send: (method, params) => this.send(method, params) };
  }

  async clickAt({ x, y }) {
    await this.send("Input.dispatchMouseEvent", { type: "mouseMoved", x, y });
    await this.send("Input.dispatchMouseEvent", { type: "mousePressed", x, y, button: "left", clickCount: 1 });
    await this.send("Input.dispatchMouseEvent", { type: "mouseReleased", x, y, button: "left", clickCount: 1 });
  }

  // The parser supplies the US key table, so replay and native input share
  // physical codes and the requirement to spell Shift explicitly.
  async specKey(chord, keyTable, phase) {
    if (phase !== "down" && phase !== "up") throw new Error(`unknown spec key phase ${phase}`);
    const definition = keyTable.find((entry) => entry.key === chord.key && entry.code === chord.code);
    if (!definition) throw new Error(`press has no parser key definition for ${JSON.stringify(chord.key)}`);
    const modifiers = (chord.alt ? 1 : 0) | (chord.ctrl ? 2 : 0) | (chord.meta ? 4 : 0) | (chord.shift ? 8 : 0);
    const text = !chord.ctrl && !chord.meta && (chord.key.length === 1 ? chord.key : chord.key === "Enter" ? "\r" : undefined);
    if (!Number.isInteger(definition.vk) || definition.vk < 0 || definition.vk > 255) throw new Error("press parser key definition has no valid virtual key code");
    const fields = { key: chord.key, code: chord.code, modifiers, windowsVirtualKeyCode: definition.vk };
    if (phase === "down") await this.send("Input.dispatchKeyEvent", { ...fields, type: text ? "keyDown" : "rawKeyDown", ...(text ? { text, unmodifiedText: text } : {}) });
    else await this.send("Input.dispatchKeyEvent", { ...fields, type: "keyUp" });
  }

  async pressSpec(chord, keyTable) {
    await this.specKey(chord, keyTable, "down");
    await this.specKey(chord, keyTable, "up");
  }

  // `key` and `type` for the spec replay: one key press, and typed text.
  async key(key, { modifiers = 0, commands = undefined } = {}) {
    const d = this.keyboard.def(key);
    await this.send("Input.dispatchKeyEvent", { type: "rawKeyDown", key, code: d.code, windowsVirtualKeyCode: d.vk, modifiers, commands });
    await this.send("Input.dispatchKeyEvent", { type: "keyUp", key, code: d.code, windowsVirtualKeyCode: d.vk, modifiers });
  }

  type(text) {
    return this.keyboard.type(text);
  }

  // Replace the focused control's selection with `text` as one real input
  // event (`insertText`), as Playwright's `fill` does.
  insertText(text) {
    return this.send("Input.insertText", { text });
  }

  async closeTarget() {
    this.conn.off(this.sessionId);
    await this.conn.send("Target.closeTarget", { targetId: this.targetId });
  }
}
