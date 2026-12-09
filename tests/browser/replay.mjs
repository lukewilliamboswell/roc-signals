// replay.mjs --wasm APP.wasm --runtime runtime.mjs --steps STEPS.jsonl
//            [--public DIR] [--chrome PATH] [--filter REGEX] [--out RESULTS.json] [--json-lines]
// replay.mjs --check-grammar GRAMMAR.json
//
// The browser spec runner. It replays specs in real headless Chrome, one
// fresh browser context (fresh instance, fresh storage) per spec. The steps
// come from the one `.scm` parser (`platform/Scm.roc`), emitted as JSON
// lines by the app's native runner (`RUNNER --emit-steps`); this file never reads `.scm`.
//
// Every step and setup form of the grammar has exactly one handler in the
// STEPS and SETUP tables below. `--check-grammar` compares those tables with
// the grammar the parser prints (`RUNNER --grammar`) and fails on any
// difference, so a form the parser accepts can never reach this runner
// without a handler. The native runner (`platform/SpecRunner.roc`)
// implements the same semantics against the `Dom.roc` oracle; the browser is
// the reference for what each step means (design.md, "The `.scm` spec
// language").
//
// User actions are real input: mouse clicks at the element's centre, with
// every default action the browser takes; fills as Playwright's `fill` (focus,
// select all, one `insertText` input event, refused for a value the control
// cannot hold); <select> choice with `input` and `change`. Assertions read the
// live DOM. A worker job the runtime reports lost (`roc worker fault [...]`
// on the console) is a result, not a page error. Effects are always manual: `stub-http` stages one answer and
// `run-effect N` answers the N-th awaited HTTP request or upload, timer, worker job or operation on a file
// the current document issued (a job really runs in a worker, and the step
// waits for its result turn); storage reads answer by themselves from storage. History,
// title and storage assertions read the real browser state. A worker job's
// timeout never fires on its own: `time-out-work` expires it and
// `lose-work` answers it lost, through the runtime's manual-mode hooks.
// `local-storage-unavailable` makes `window.localStorage` throw, as a browser
// with site data disabled does; storage assertions then read the real store
// underneath, so they confirm nothing was written.
//
// Intervals tick only through `tick-interval` (the runtime's manual
// intervals), and connectivity and visibility change only through
// `set-online` and `set-visibility`, which update the runtime's environment readers and
// dispatch the browser's own events only when a value changes.
// A report step supplies its own frame unless `hold-reports` is active;
// assertions leave that frame pending and occurrences deliver it first.
//
// Work assertions read the engine’s work record and the adapter’s title write
// count. The parser names the counters for each metric. Cleanup runs come
// from the work record. `expect-updates` counts the DOM
// mutations a MutationObserver saw: an element's creation plus every later
// attribute or text write on it or a text node directly inside it.
//
// Progress goes to stderr. With `--json-lines`, stdout carries one result
// line per spec in the native runner's `roc-signals/spec-result/v2` shape.
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { fileURLToPath } from "node:url";
import { launch } from "./cdp.mjs";
import { installSpecFiles } from "./spec-files.mjs";
import { runtimeFiles } from "./args.mjs";
import { configureSpecPage, readySpecPage } from "./page-profile.mjs";
import { observeManualScrolls } from "./scroll-observation.mjs";
import { publicAsset, isRouteNavigation } from "./public-assets.mjs";
import { resourceReply } from "./startup-media.mjs";
import { applicationErrors, DBG_PRINT_FAILURE } from "./replay-errors.mjs";
import { verifyPointerRecords, verifyClickEvents, beginPointerInput, endPointerInput } from "./pointer-log.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));

function parseArgs(argv) {
  const o = { chrome: process.env.CHROME ?? "chrome", filter: null, out: null, jsonLines: false, grammar: null };
  for (let i = 0; i < argv.length; i += 1) {
    const a = argv[i];
    const val = () => {
      if (i + 1 >= argv.length) throw new Error(`${a} needs a value`);
      i += 1;
      return argv[i];
    };
    if (a === "--wasm") o.wasm = val();
    else if (a === "--runtime") o.runtime = val();
    else if (a === "--steps") o.steps = val();
    else if (a === "--public") o.public = val();
    else if (a === "--chrome") o.chrome = val();
    else if (a === "--filter") o.filter = new RegExp(val());
    else if (a === "--out") o.out = val();
    else if (a === "--json-lines") o.jsonLines = true;
    else if (a === "--check-grammar") o.grammar = val();
    else if (a === "--check-choose-files") o.chooseFiles = true;
    else throw new Error(`unknown option ${a}`);
  }
  if (o.grammar === null && !o.chooseFiles) for (const k of ["wasm", "runtime", "steps"]) if (!o[k]) throw new Error(`--${k} is required`);
  return o;
}

const showLoc = (l) => (l.kind === "role" ? `(role ${l.role} :name ${JSON.stringify(l.name)})` : `(${l.kind} ${JSON.stringify(l.value)})`);

// The element a locator names. `__loc` (locate.js) implements the locator
// rules; a `text` locator names the element holding the text node.
const find = (page, loc) => page.evaluate((loc) => !!window.__loc(loc), loc);
async function need(page, loc) {
  if (!(await find(page, loc))) throw new Error(`no element ${showLoc(loc)}`);
}
const onEl = (page, loc, fn, ...args) =>
  page.evaluate(
    `((loc, args) => { const e = window.__loc(loc); return (${fn})(e, ...args); })(${JSON.stringify(loc)}, ${JSON.stringify(args)})`,
  );

// Native close/toggle tasks can run after a zero-delay timer. Observe their
// actual completion; the tracker never causes a callback or an app turn.
async function settle(page) {
  const deadline = Date.now() + 20000;
  for (;;) {
    const observation = await page.evaluate(async () => {
      let timer;
      try {
        await Promise.race([window.__rt?.idle(), new Promise((_, reject) => { timer = setTimeout(() => reject(new Error("transition idle timed out")), 20000); })]);
      } catch (error) { return { error: error.message }; }
      finally { clearTimeout(timer); }
      await new Promise((resolve) => setTimeout(resolve, 0));
      try { return { ready: window.__rt?.nativeEventsReady() ?? true, pending: !!window.__rt?.pendingTransition }; }
      catch (error) { return { error: error.message }; }
    });
    if (observation.error) throw new Error(`native UI observation failed: ${observation.error}`);
    if (observation.ready && !observation.pending) {
      await page.evaluate(observeManualScrolls, deadline);
      return;
    }
    if (Date.now() >= deadline) throw new Error("native UI observation timed out waiting for actual callbacks");
  }
}

// These are oracle-known top-layer facts, without layout or hit testing.
async function reachable(page, loc) {
  await onEl(page, loc, element => {
    if (element && window.__specOpaque(element)) throw new Error("unsupported interaction: unsafe HTML descendants are opaque to specs");
  });
  await need(page, loc);
  const reason = await onEl(page, loc, (element) => {
    // The browser draws no HTML element inside SVG outside foreignObject, nor
    // inside MathML outside a token element; a modal dialog or shown popover
    // renders in the top layer anywhere (`SpecRunner.drawn`, measured in
    // Chrome). An action on such an element is refused in both runners.
    const SVG = "http://www.w3.org/2000/svg", MATH = "http://www.w3.org/1998/Math/MathML";
    const rendersChild = (parent, child) => {
      const svgChild = child.namespaceURI === SVG;
      if (parent.namespaceURI === SVG && parent.localName !== "foreignObject") {
        if (["svg", "g", "a", "switch"].includes(parent.localName)) return svgChild;
        if (["text", "tspan", "textPath"].includes(parent.localName)) return svgChild && ["tspan", "textPath", "a"].includes(child.localName);
        return false;
      }
      if (parent.namespaceURI === MATH && !["mi", "mn", "mo", "ms", "mtext"].includes(parent.localName)) return child.namespaceURI === MATH;
      return !(svgChild && child.localName !== "svg");
    };
    for (let node = element; node; node = node.parentElement) {
      if (node.matches(":modal, :popover-open")) break;
      if (node.parentElement && !rendersChild(node.parentElement, node)) return "UNRENDERED";
      if (node === window.__rt.root) break;
    }
    const modal = window.__rt.topModal();
    if (modal && !modal.contains(element)) return "is outside the topmost modal dialog";
    for (let ancestor = element; ancestor && ancestor !== window.__rt.root; ancestor = ancestor.parentElement) {
      // Dialogs and popovers are HTML's: an SVG element with `popover` is shown.
      const html = ancestor.namespaceURI === "http://www.w3.org/1999/xhtml";
      if (html && ancestor.localName === "dialog" && !ancestor.open) return "is inside a hidden dialog";
      if (html && ancestor.hasAttribute("popover") && !ancestor.matches(":popover-open")) return "is inside a hidden popover";
    }
    return null;
  });
  if (reason === "UNRENDERED") throw new Error(`${showLoc(loc)} is not rendered: the browser draws no HTML element inside SVG outside foreignObject, nor inside MathML outside a token element, so no action can reach it`);
  if (reason) throw new Error(`${showLoc(loc)} ${reason}`);
}

// The current document's token, set before any script runs (see `install`):
// a cross-document navigation replaces it.
const docToken = (page) => page.evaluate(() => window.__doc).catch(() => null);

// Wait for the app of a new document to mount.
async function mounted(page) {
  await page.waitForFunction("window.__ready || window.__error");
  const err = await page.evaluate(() => window.__error ?? null);
  if (err) throw new Error(`mount failed: ${err}`);
  await readySpecPage(page);
  await settle(page);
}

// Run `act`, which may start a navigation, then wait for its outcome: a
// same-document navigation's popstate has already run; a cross-document one
// mounts the app afresh at the new URL. `__nav` (see `install`) records the
// navigation a click's default action starts, before it commits.
async function navigating(page, state, act, known = undefined) {
  const before = state.doc;
  const loads = state.loads;
  await act();
  if (state.dialogError) throw new Error(state.dialogError);
  // The click may already have replaced its document, whose installer has
  // reset __nav. Read the intent and token together so that replacement is
  // still observed even when the old document's intent is no longer present.
  const observed = await page
    .evaluate(() => {
      const nav = window.__nav ?? null;
      window.__nav = null;
      return { nav, doc: window.__doc, href: location.pathname + location.search + location.hash };
    })
    .catch(() => ({ nav: { cross: true, href: "?" }, doc: null }));
  const nav = known ?? observed.nav;
  if (nav?.cross || observed.doc !== before) {
    const href = nav?.href ?? observed.href;
    if (state.holdingReports) throw new Error("a cross-document navigation cannot leave while reports are held");
    if (state.pointers.size) throw new Error("a cross-document navigation cannot leave while a pointer is down");
    if (nav?.external) throw new Error(`the click navigates to ${nav.href}, which leaves the app`);
    const t0 = Date.now();
    while (state.loads === loads) {
      if (state.dialogError) throw new Error(state.dialogError);
      if (Date.now() - t0 > 20000) throw new Error(`timed out waiting for the navigation to ${href}`);
      await new Promise((r) => setTimeout(r, 10));
    }
    await mounted(page);
    // The new document's preinstalled reader advances its seed before the
    // app mounts. Carry that exact environment forward for another document.
    state.environment = await page.evaluate(() => window.__env);
    await installEnvironment(page, state);
    state.doc = await docToken(page);
    if (state.doc === before) throw new Error("expected a new document after the navigation");
    state.stub = null;
  }
  return settle(page);
}

// A real mouse click at the element's centre, with the browser's default
// actions (a checkbox toggles, a radio checks, a submit button submits its
// form, a link navigates). A browser delivers no click to a disabled
// control: `click` then does nothing, and `real-click` fails.
async function click(page, state, loc, real) {
  await reachable(page, loc);

  const box = await onEl(page, loc, (e) => {
    e.scrollIntoView({ block: "nearest", inline: "nearest" });
    const r = e.getBoundingClientRect();
    // `:disabled`, not the `disabled` property: a control in a disabled
    // field set takes no click either (`SpecRunner.actually_disabled`).
    return { x: r.left + r.width / 2, y: r.top + r.height / 2, disabled: e.matches(":disabled") };
  });
  if (box.disabled) {
    if (real) throw new Error(`${showLoc(loc)} is disabled`);
    return;
  }
  await pointerPoint(page, loc, null, true);
  await beginPointerInput(page, { loc });
  await navigating(page, state, () => page.clickAt(box));
  const { raw, records } = await endPointerInput(page);
  const events = raw.filter((record) => record.typed);
  verifyClickEvents(raw);
  verifyPointerRecords(records, events.map((record) => ({ ...record, alias: 1 })), new Map([[1, { alias: 1, kind: "mouse" }]]), 1);
}

// Locate a spec point without asking the engine to invent layout. The
// oracle can name only a zone's fractions or the centre outside any zone.
async function pointerPoint(page, loc, at, click = false) {
  await reachable(page, loc);
  const result = await onEl(page, loc, (element, at, click) => {
    element.scrollIntoView({ block: "nearest", inline: "nearest" });
    const root = window.__rt.root;
    let zone = element;
    while (zone && zone !== root && !zone.__pointerZone) zone = zone.parentElement;
    if (zone === root) zone = null;
    const reachesPointer = (type) => {
      for (let node = element; node && node !== root; node = node.parentElement) {
        if (node.__h?.[type]) return node.__h[type].kind === 3;
      }
      return false;
    };
    const typed = !click || ["pointermove", "pointerdown", "pointerup"].some(reachesPointer);
    if (typed && at === null && zone && zone !== element) return { error: `LOC lies in zone ${zone.__pointerZone}; give :at in that zone using the pointer steps` };
    if (at !== null && !zone) return { error: ":at needs a pointer zone" };
    const box = (at === null ? element : zone).getBoundingClientRect();
    if (box.width <= 0 || box.height <= 0) return { error: "a pointer step cannot place a point in a zero-size box" };
    const x = box.x + box.width * (at === null ? 0.5 : at.x / 100);
    const y = box.y + box.height * (at === null ? 0.5 : at.y / 100);
    const hit = document.elementFromPoint(x, y);
    if (!hit || !element.contains(hit)) return { error: "the pointer point does not hit LOC or a descendant" };
    let actualZone = hit;
    while (actualZone && actualZone !== root && !actualZone.__pointerZone) actualZone = actualZone.parentElement;
    if (actualZone === root) actualZone = null;
    if (typed && actualZone !== zone) return { error: "a nested or different pointer zone covers the point" };
    return { x, y, at: !zone ? null : { zone: zone.__pointerZone, x: at === null ? 5000 : at.x * 100, y: at === null ? 5000 : at.y * 100 }, touchAction: getComputedStyle(element).touchAction };
  }, at, click);
  if (result.error) throw new Error(result.error);
  return result;
}

const pointerModifiers = (names) => names.reduce((mask, name) => mask | ({ alt: 1, ctrl: 2, meta: 4, shift: 8 })[name], 0);
const mouseButton = (button) => ({ main: "left", middle: "middle", secondary: "right" })[button];
const buttonMask = (button) => ({ main: 1, middle: 4, secondary: 2 })[button];

async function pointerStep(page, step, state) {
  const pointers = state.pointers;
  const down = step.op === "pointer-down", cancel = step.op === "pointer-cancel", up = step.op === "pointer-up";
  let pointer = pointers.get(step.id);
  if (down && pointer) throw new Error(`pointer ${step.id} is already down`);
  if (!down && !pointer && !(step.op === "pointer-move" && step.id === 1)) throw new Error(`pointer ${step.id} is not down`);
  if (down) {
    if (step.pointer === "mouse" && step.id !== 1) throw new Error("the mouse pointer id is 1");
    if (step.pointer !== "mouse" && step.id === 1) throw new Error("pointer id 1 is reserved for the mouse");
    if (step.pointer !== "touch" && [...pointers.values()].some((p) => p.kind !== "touch")) throw new Error("the browser replay supports one active mouse or pen press");
    if ([...pointers.values()].some((p) => (p.kind === "touch") !== (step.pointer === "touch"))) throw new Error("the browser replay cannot mix touch with a mouse or pen press");
    pointer = { id: step.id, kind: step.pointer, button: step.button, modifiers: step.modifiers, moved: false };
    if (step.pointer === "touch") {
      if (pointers.size >= 16) throw new Error("the browser replay supports at most 16 active touch pointers");
      const used = new Set([...pointers.values()].map((p) => p.driver));
      pointer.driver = 0;
      while (used.has(pointer.driver)) pointer.driver += 1;
    }
  } else if (!pointer) pointer = { id: 1, kind: "mouse", button: "none", modifiers: [], moved: false };
  if (cancel && pointer.kind !== "touch") throw new Error("pointer-cancel requires a touch pointer");
  if (cancel && [...pointers.values()].filter((p) => p.kind === "touch").length !== 1) throw new Error("pointer-cancel cannot cancel only the named touch while several touches are active");
  const point = cancel ? { x: pointer.x, y: pointer.y, at: null } : await pointerPoint(page, step.loc, step.at);
  if (down && pointer.kind === "touch" && point.touchAction !== "none") throw new Error("touch pointer-down requires touch-action:none on LOC");
  if (pointer.kind === "touch" && step.op === "pointer-move" && point.x === pointer.x && point.y === pointer.y) throw new Error("touch pointer-move must change the point beyond tap slop");
  await beginPointerInput(page, { at: cancel ? null : point.at });
  await page.evaluate((active) => { window.__pointersActive = active; }, down ? true : up || cancel ? pointers.size > 1 : pointers.size > 0);
  const modifiers = pointerModifiers(pointer.modifiers);
  if (up || cancel) pointers.delete(step.id);
  const dispatch = async () => {
    if (pointer.kind === "touch") {
      const touches = [...pointers.values()].filter((p) => p.kind === "touch").map((p) => ({ id: p.driver, x: p.id === step.id ? point.x : p.x, y: p.id === step.id ? point.y : p.y }));
      if (down) touches.push({ id: pointer.driver, x: point.x, y: point.y });
      // CDP touchEnd names the released points, whereas start/move describe
      // active points. An empty end would release every remaining touch.
      const points = up ? [{ id: pointer.driver, x: point.x, y: point.y }] : touches;
      await page.send("Input.dispatchTouchEvent", { type: cancel ? "touchCancel" : down ? "touchStart" : up ? "touchEnd" : "touchMove", touchPoints: cancel ? [] : points, modifiers });
      // Chrome may acknowledge a touch move before its frame-aligned DOM
      // dispatch. Manual reports remain held while that input reaches listeners.
      if (!down && !up && !cancel) await page.evaluate(() => new Promise(requestAnimationFrame));
    } else {
      await page.send("Input.dispatchMouseEvent", { type: down ? "mousePressed" : up ? "mouseReleased" : "mouseMoved", x: point.x, y: point.y,
        button: pointer.button === "none" ? "none" : mouseButton(pointer.button), buttons: up ? 0 : buttonMask(pointer.button) ?? 0,
        clickCount: down || up ? 1 : 0, pointerType: pointer.kind, modifiers });
    }
  };
  await navigating(page, state, dispatch);
  const { raw, records } = await endPointerInput(page);
  const type = cancel ? "pointercancel" : down ? "pointerdown" : up ? "pointerup" : "pointermove";
  const event = raw.find((record) => record.type === type && (!pointer.actual || record.id === pointer.actual));
  if (!event) throw new Error(pointer.kind === "touch" && type === "pointermove" ? `touch move raised no event beyond the browser's tap slop (${JSON.stringify(raw)})` : `the browser raised no ${type}`);
  if (event.kind !== pointer.kind || (pointer.kind === "mouse" && event.id !== 1)) throw new Error(`pointer ${step.id} received the wrong browser pointer kind or identity`);
  pointer.actual = event.id;
  const aliases = new Map([[1, { alias: 1, kind: "mouse" }]]);
  for (const active of pointers.values()) aliases.set(active.actual, { alias: active.id, kind: active.kind });
  aliases.set(pointer.actual, { alias: step.id, kind: pointer.kind });
  const typed = raw.filter((record) => record.typed);
  if (typed.some((record) => record.type !== type || record.id !== pointer.actual || record.kind !== pointer.kind) || typed.length > 1) throw new Error(`pointer ${step.id} received an unexpected extra pointer dispatch`);
  verifyPointerRecords(records, typed.map((record) => ({ ...record, alias: step.id })), aliases, step.id);
  if (down) {
    await page.evaluate(({ id, actual }) => {
      window.__pointerCaptures ??= new Map();
      for (let element = window.__pointerDownTarget; element && element !== window.__rt.root; element = element.parentElement) {
        if (element.hasPointerCapture?.(actual)) { window.__pointerCaptures.set(id, { element, actual }); break; }
      }
    }, { id: step.id, actual: event.id });
  }
  if (up || cancel) {
    pointers.delete(step.id);
    await page.evaluate((id) => window.__pointerCaptures?.delete(id), step.id);
  } else if (down || pointers.has(step.id)) {
    pointers.set(step.id, { ...pointer, x: point.x, y: point.y, moved: pointer.moved || !down });
  }
  return settle(page);
}

// How long `run-effect` waits for a worker job, as the native runner does
// (`spec.zig`, `job_bound_ms`).
const JOB_BOUND_MS = 30000;

// The runtime reports every lost worker job on the console with this prefix
// (and the native runner on stderr). A lost job is a result the app sees,
// not a page error: the spec asserts what the app does with it.
const pageErrors = (page) => applicationErrors(page.errors);

// Sum of the engine work counters `ks` (metric(16 + k)).
const counters = (page) => page.evaluate(() => {
  const rt = window.__rt;
  return rt.workRecord().counters.map((value, index) => (index === 17 ? rt.titleWrites : value).toString());
});
const sumOf = (cs, ks) => ks.reduce((n, k) => n + BigInt(cs[k] ?? "0"), 0n);

// The input types `fill` types into (`insertText`), committing on blur.
const FILLABLE = ["text", "password", "email", "search", "tel", "url", "number"];
// The input types `fill` assigns directly, firing `input` then `change`
// with no user activation and no later blur `change`.
const ASSIGNABLE = ["date", "time", "datetime-local", "month", "week", "color", "range"];
const READONLY_ASSIGNABLE = ["date", "time", "datetime-local", "month", "week"];

// Validate an assignment control without mutating it, matching
// `SpecRunner.assign_fill_refusal` (disabled, read-only for the date/time
// types, exact retained value, and the documented integer domain for range).
const checkAssignableIn = (page) => page.evaluateHandle(() => (e, v, assignable, readonlyAssignable) => {
  const html = e.namespaceURI === "http://www.w3.org/1999/xhtml";
  const type = html && e.localName === "input" ? e.type : "";
  if (!(html && e.localName === "input" && assignable.includes(type))) return "cannot be filled";
  if (e.matches(":disabled")) return "is disabled";
  if (readonlyAssignable.includes(type) && e.readOnly) return "is read-only";
  if (type === "range") {
    const canonInt = (text) => (/^-?(0|[1-9]\d{0,17})$/.test(text) ? BigInt(text) : null);
    const isFloat = (text) => /^-?(\d+(\.\d+)?|\.\d+)([eE][-+]?\d+)?$/.test(text);
    const x = canonInt(v);
    const low = e.hasAttribute("min") ? canonInt(e.getAttribute("min")) : 0n;
    const high = e.hasAttribute("max") ? canonInt(e.getAttribute("max")) : 100n;
    let base = 0n;
    if (e.hasAttribute("min")) base = low;
    else if (e.hasAttribute("value")) {
      const raw = e.getAttribute("value");
      const parsed = canonInt(raw);
      if (parsed !== null) base = parsed;
      else if (isFloat(raw)) base = null;
    }
    const stepAttr = e.hasAttribute("step") ? e.getAttribute("step") : null;
    const stepAny = stepAttr !== null && /^any$/i.test(stepAttr);
    const step = stepAttr === null ? 1n : stepAny ? 0n : canonInt(stepAttr);
    const ok = x !== null && low !== null && high !== null && base !== null && low <= high && x >= low && x <= high &&
      (stepAny || (step !== null && step > 0n && (x - base) % step === 0n));
    if (!ok) return `cannot hold ${JSON.stringify(v)}: the native runner models a range control's value only as an integer within its integer min and max on its integer step, which this is not`;
  }
  const probe = e.cloneNode(false);
  probe.value = v;
  if (probe.value !== v) return `cannot hold ${JSON.stringify(v)}: Chrome's value setter makes it ${JSON.stringify(probe.value)}`;
  return null;
});

// Assignment-control `fill`: validate exact retained value, focus, re-check
// live state after focus settles, assign, dispatch `input`, then dispatch
// `change` from live state (even for same-value or empty-to-empty fills).
async function assignFill(page, loc, v) {
  const handle = await page.evaluateHandle((loc) => window.__loc(loc), loc);
  const check = await checkAssignableIn(page);
  const pre = await page.evaluate(
    (e, v, assignable, readonlyAssignable, validate) => {
      const error = validate(e, v, assignable, readonlyAssignable);
      if (error) return { error };
      e.focus();
      return { connected: e.isConnected };
    },
    handle,
    v,
    ASSIGNABLE,
    READONLY_ASSIGNABLE,
    check,
  );
  if (pre.error) throw new Error(`${showLoc(loc)} ${pre.error}`);
  await settle(page);
  if (!pre.connected) return;
  const assigned = await page.evaluate(
    (e, v, assignable, readonlyAssignable, validate) => {
      if (!e.isConnected) return { disconnected: true };
      const error = validate(e, v, assignable, readonlyAssignable);
      if (error) return { error };
      // Assigning .value on a focused date/time input in Chrome rebuilds its
      // UA-shadow spinbutton fields and raises an internal focusin without
      // changing document.activeElement; suppress only that shadow bounce.
      const stopShadowFocus = (event) => {
        if (event.target === e) event.stopImmediatePropagation();
      };
      window.addEventListener("focusin", stopShadowFocus, true);
      try { e.value = v; } finally { window.removeEventListener("focusin", stopShadowFocus, true); }
      if (e.value !== v) return { error: `holds ${JSON.stringify(e.value)} after filling ${JSON.stringify(v)}` };
      e.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
      return { connected: e.isConnected };
    },
    handle,
    v,
    ASSIGNABLE,
    READONLY_ASSIGNABLE,
    check,
  );
  if (assigned.error) throw new Error(`${showLoc(loc)} ${assigned.error}`);
  if (assigned.disconnected) return;
  await settle(page);
  if (!assigned.connected) return;
  await page.evaluate((e) => {
    if (e.isConnected) e.dispatchEvent(new Event("change", { bubbles: true }));
  }, handle);
  return settle(page);
}

// `fill`: for typing controls (`FILLABLE` and `<textarea>`), focus, select and
// deliver one `insertText` (or `delete`) input event, committing on blur and
// refusing anything Chrome's typing would alter (`SpecRunner.fill_refusal`).
// For assignment controls (`ASSIGNABLE`), run `assignFill`: exact-value
// validation, focus, assign, `input` then `change`, with no user activation
// and no duplicate blur `change`.
async function fill(page, loc, v) {
  await reachable(page, loc);
  const mode = await onEl(
    page,
    loc,
    (e, fillable, assignable) => {
      const html = e.namespaceURI === "http://www.w3.org/1999/xhtml";
      const type = html && e.localName === "input" ? e.type : "";
      if (html && (e.localName === "textarea" || (e.localName === "input" && fillable.includes(type)))) return "type";
      if (html && e.localName === "input" && assignable.includes(type)) return "assign";
      return "none";
    },
    FILLABLE,
    ASSIGNABLE,
  );
  if (mode === "none") throw new Error(`${showLoc(loc)} cannot be filled`);
  if (mode === "assign") return assignFill(page, loc, v);
  const r = await onEl(
    page,
    loc,
    (e, v, fillable) => {
      const html = e.namespaceURI === "http://www.w3.org/1999/xhtml";
      const type = html && e.localName === "input" ? e.type : "";
      if (!(html && (e.localName === "textarea" || (e.localName === "input" && fillable.includes(type))))) return { error: "cannot be filled" };
      if (e.matches(":disabled")) return { error: "is disabled" };
      if (type === "number" && v !== "" && !/^-?(\d+(\.\d+)?|\.\d+)([eE][-+]?\d+)?$/.test(v)) return { error: `cannot hold ${JSON.stringify(v)}` };
      if (e.readOnly) return { error: "is read-only" };
      if (e.maxLength >= 0 && v.length > e.maxLength) return { error: `cannot hold ${JSON.stringify(v)}: it is longer than its maxlength ${e.maxLength}` };
      if (e.localName !== "textarea" && /[\n\r]/.test(v)) return { error: `cannot hold ${JSON.stringify(v)}: a single-line control turns a line break into a space` };
      if (e.localName === "textarea" && v.includes("\r")) return { error: `cannot hold ${JSON.stringify(v)}: a textarea turns a carriage return into a line feed` };
      if (type === "email") {
        const trim = (t) => t.replace(/^[\t\n\f\r ]+|[\t\n\f\r ]+$/g, "");
        const kept = v.replace(/[\n\r]/g, "");
        if ((e.multiple ? kept.split(",").map(trim).join(",") : trim(kept)) !== v) return { error: `cannot hold ${JSON.stringify(v)}: an email control trims white space` };
      }
      e.focus();
      if (typeof e.select === "function") e.select();
      return { empty: e.value === "" };
    },
    v,
    FILLABLE,
  );
  if (r.error) throw new Error(`${showLoc(loc)} ${r.error}`);
  if (v === "") {
    if (!r.empty) await page.evaluate(() => document.execCommand("delete"));
  } else await page.insertText(v);
  const got = await onEl(page, loc, (e) => { if (window.__specOpaque(e)) throw new Error("unsupported observation: unsafe HTML control contents are opaque to specs"); return e.value; });
  if (got !== v) throw new Error(`${showLoc(loc)} holds ${JSON.stringify(got)} after filling ${JSON.stringify(v)}`);
  return settle(page);
}

function popstateAfter(page, action) {
  return page.evaluate(
    `new Promise((r) => { addEventListener("popstate", () => setTimeout(r, 0), { once: true }); ${action}; })`,
  );
}

// `check`/`uncheck`: a click on a checkbox or radio that is not in the wanted
// state, which must then be in it.
async function setChecked(page, state, loc, want) {
  await reachable(page, loc);
  const kind = await onEl(page, loc, (e) => (e.namespaceURI === "http://www.w3.org/1999/xhtml" && e.localName === "input" ? e.type : ""));
  if (kind !== "checkbox" && kind !== "radio") throw new Error(`${showLoc(loc)} is not a checkbox or radio button`);
  if (kind === "radio" && !want) throw new Error(`${showLoc(loc)} is a radio button, which cannot be unchecked`);
  if ((await onEl(page, loc, (e) => e.checked)) === want) return;
  await click(page, state, loc, false);
  if ((await onEl(page, loc, (e) => e.checked)) !== want) throw new Error(`clicking ${showLoc(loc)} did not ${want ? "check" : "uncheck"} it`);
}

// Claimed attributes on controls read their live property. On other
// elements value/checked remain ordinary attributes, as their commands do.
// An ordinary attribute is read by its exact local name in no namespace, as
// the oracle reads it (`Dom.attr_of`): `getAttribute` would lowercase the
// name on an HTML element and match a namespaced attribute by its qualified
// name, so `TITLE` would find `title` and `xlink:href` the XLink `href`.
const attrOf = (e, n) => {
  const html = e.namespaceURI === "http://www.w3.org/1999/xhtml";
  if (n === "checked" && html && e.localName === "input") return e.checked ? "true" : "false";
  if (n === "disabled") return e.disabled ? "true" : "false";
  if (n === "value" && html && ["input", "textarea", "select", "option"].includes(e.localName)) return e.value;
  return e.getAttributeNS(null, n);
};

async function expectText(page, loc, want) {
  await need(page, loc);
  const got = await onEl(page, loc, (e) => window.__specText(e));
  if (got !== want) throw new Error(`${showLoc(loc)} text ${JSON.stringify(got)}, expected ${JSON.stringify(want)}`);
}

// `checked` is an HTML input's, `disabled` an HTML control's own state, as
// `SpecRunner` reads them; any other element has neither and the step fails
// with the oracle's message rather than comparing `undefined`.
async function expectProp(page, s, what) {
  await need(page, s.loc);
  const got = await onEl(page, s.loc, (e, w) => {
    const html = e.namespaceURI === "http://www.w3.org/1999/xhtml";
    if (w === "checked") return html && e.localName === "input" ? e.checked : null;
    return html && ["button", "input", "select", "textarea", "option", "optgroup", "fieldset"].includes(e.localName) ? e.disabled : null;
  }, what);
  if (got === null) throw new Error(what === "checked"
    ? `${showLoc(s.loc)} has no checked state: it is not an <input>`
    : `${showLoc(s.loc)} has no disabled state: it is not a button, input, select, textarea, option, optgroup or fieldset`);
  if (got !== s.value) throw new Error(`${showLoc(s.loc)} ${what} ${got}, expected ${s.value}`);
}

// The setup files a file step names, as { name, type, text, count }.
function setupFiles(state, names) {
  return names.map((name) => {
    const f = state.files.get(name);
    if (f === undefined) throw new Error(`no setup file named ${JSON.stringify(name)}`);
    return { name, ...f };
  });
}

// The directories chosen files were written to, removed when the replay ends.
const chosenDirs = [];
process.on("exit", () => {
  for (const d of chosenDirs) fs.rmSync(d, { recursive: true, force: true });
});

// `choose-files`: the app receives files with exactly the declared names,
// types and contents, backed by files on disk as a user's choice is, on
// every system. Each file is written to disk under its own name and chosen
// through DevTools, which takes paths and no type: Chrome would give each
// the type the operating system maps its name to (`.log` is `text/x-log`
// on Linux and has no type on macOS), so it is chosen in a detached input
// no page code sees, then made again with the declared type from the
// chosen file, which keeps reading from disk (a read, a slice, an upload
// or a worker's read of it fails once its disk file is gone). The new
// files are set on the app's input with the `input` and `change` events a
// user's choice fires. `--check-choose-files` holds the claim that the
// files stay read from disk (checkChooseFiles).
//
// Write `files` to disk under a fresh directory and choose them in a
// detached input no page code sees; the caller removes `dir`.
async function chooseOnDisk(page, files) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "roc-signals-files-"));
  const paths = files.map((f, i) => {
    fs.mkdirSync(path.join(dir, String(i)));
    const p = path.join(dir, String(i), f.name);
    fs.writeFileSync(p, f.text.repeat(f.count));
    return p;
  });
  const chooser = await page.evaluateHandle(() => {
    const e = document.createElement("input");
    e.type = "file";
    e.multiple = true;
    return e;
  });
  await page.send("DOM.setFileInputFiles", { files: paths, objectId: chooser.objectId });
  return { dir, chooser };
}

// A handle to an in-page function that makes the chooser's files again
// with their declared types, as a DataTransfer whose files the app's input
// is given.
const remadeIn = (page) => page.evaluateHandle(() => (chooser, declared) => {
  const dt = new DataTransfer();
  Array.from(chooser.files).forEach((f, i) => dt.items.add(new File([f], f.name, { type: declared[i].type, lastModified: f.lastModified })));
  return dt;
});

async function chooseFiles(page, s, state) {
  const files = setupFiles(state, s.files);
  await reachable(page, s.loc);
  const r = await onEl(page, s.loc, (e, n) => {
    if (e.namespaceURI !== "http://www.w3.org/1999/xhtml" || e.localName !== "input" || e.type !== "file") return { error: "is not a file input" };
    if (e.matches(":disabled")) return { error: "is disabled" };
    if (n > 1 && !e.multiple) return { error: `takes one file, not ${n}` };
    return {};
  }, files.length);
  if (r.error) throw new Error(`${showLoc(s.loc)} ${r.error}`);
  const { dir, chooser } = await chooseOnDisk(page, files);
  // A chosen file is read from disk whenever the app reads it, so it stays
  // until the replay ends.
  chosenDirs.push(dir);
  const declared = files.map((f) => ({ name: f.name, type: f.type, size: Buffer.byteLength(f.text) * f.count }));
  const given = await page.evaluate(
    (chooser, loc, declared, remade) => {
      const dt = remade(chooser, declared);
      const e = window.__loc(loc);
      e.files = dt.files;
      e.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
      e.dispatchEvent(new Event("change", { bubbles: true }));
      return Array.from(dt.files).map((f) => ({ name: f.name, type: f.type, size: f.size }));
    },
    chooser,
    s.loc,
    declared,
    await remadeIn(page),
  );
  // The step's guarantee, which holds on every system.
  declared.forEach((want, i) => {
    const f = given[i];
    if (f === undefined || f.name !== want.name || f.type !== want.type || f.size !== want.size) {
      throw new Error(`choose-files gave the app ${JSON.stringify(f ?? null)}, not the declared ${JSON.stringify(want)}`);
    }
  });
  return settle(page);
}

// `drop-files` and `paste-files`: a `DataTransfer` of the files, carried by
// the browser's own `dragover` and `drop` events, or by a `paste` event. A
// drop needs a `dragover` that the page prevented, as in a real drag.
async function giveFiles(page, s, state, kind) {
  const files = setupFiles(state, s.files);
  await reachable(page, s.loc);
  const r = await onEl(page, s.loc, (e, kind, files) => {
    const dt = new DataTransfer();
    for (const f of files) dt.items.add(new File([f.text.repeat(f.count)], f.name, { type: f.type }));
    if (kind === "paste") {
      e.dispatchEvent(new ClipboardEvent("paste", { clipboardData: dt, bubbles: true, cancelable: true }));
      return {};
    }
    const over = new DragEvent("dragover", { dataTransfer: dt, bubbles: true, cancelable: true });
    e.dispatchEvent(over);
    if (!over.defaultPrevented) return { error: "does not take a drop" };
    e.dispatchEvent(new DragEvent("drop", { dataTransfer: dt, bubbles: true, cancelable: true }));
    return {};
  }, kind, files);
  if (r.error) throw new Error(`${showLoc(s.loc)} ${r.error}`);
  return settle(page);
}

async function stage(state, answer) {
  if (state.stub !== null) throw new Error("a stub is already staged; run-effect answers one at a time");
  state.stub = answer;
}

// `lose-work` and `time-out-work`: the N-th effect occurrence must be a
// pending worker job; the runtime's manual-mode hooks answer it, without
// running it, `WorkLost(fault)` or (for a job with a timeout) `Timeout`.
async function answerJob(page, n, how, fault) {
  const r = await page.evaluate(
    (n, how, fault) => {
      const rt = window.__rt;
      const id = rt.issued[n - 1];
      if (id === undefined) return `effect occurrence ${n} was never issued (${rt.issued.length} issued)`;
      const e = rt.live.get(id);
      if (e === undefined || e.running) return `effect occurrence ${n} is not pending (cancelled or done)`;
      if (e.kind === "portcall") return `effect occurrence ${n} is a call on port ${JSON.stringify(e.req.port)}, not a worker job`;
      if (e.kind !== "work") return `effect occurrence ${n} is ${e.kind === "timer" ? "a timer" : e.kind === "file" ? "an operation on a file" : "an HTTP request"}, not a worker job`;
      if (how === "expire") {
        if (!(e.req.timeout > 0)) return `worker job ${n} has no timeout, so it cannot time out`;
        return rt.expireEffect(id) ? null : `worker job ${n} could not be expired`;
      }
      return rt.loseEffect(id, fault) ? null : `worker job ${n} could not be lost to ${fault}`;
    },
    n,
    how,
    fault,
  );
  if (r) throw new Error(r);
  return settle(page);
}

// The pending port call that is the N-th effect occurrence, as the native
// runner's `pending_port_call` finds it: { id, port, json, timeout } or
// { error }.
function pendingPortCall(n) {
  const rt = window.__rt;
  const id = rt.issued[n - 1];
  if (id === undefined) return { error: `effect occurrence ${n} was never issued (${rt.issued.length} issued)` };
  const e = rt.live.get(id);
  if (e === undefined || e.running) return { error: `effect occurrence ${n} is not pending (cancelled or done)` };
  if (e.kind !== "portcall") return { error: `effect occurrence ${n} is not a port call` };
  return { id, port: e.req.port, json: e.req.msg.json, timeout: e.req.timeout };
}

// The port steps, through the runtime's manual-mode hooks: a call waits
// for `answer-port`, subscriptions for `emit-port`, `close-port` and
// `fail-port`, and commands are logged.
const PORT_STEPS = {
  "expect-port-call": async (page, s) => {
    const c = await page.evaluate(`(${pendingPortCall})(${s.count})`);
    if (c.error) throw new Error(c.error);
    if (c.port !== s.port || c.json !== s.json) throw new Error(`effect occurrence ${s.count} is a call on port ${JSON.stringify(c.port)} with ${JSON.stringify(c.json)}, expected port ${JSON.stringify(s.port)} with ${JSON.stringify(s.json)}`);
  },
  "answer-port": async (page, s) => {
    const c = await page.evaluate(`(${pendingPortCall})(${s.count})`);
    if (c.error) throw new Error(c.error);
    if (s.answer === "timeout" && !(c.timeout > 0)) throw new Error(`the call on port ${JSON.stringify(c.port)} has no timeout, so it cannot time out`);
    const answer = s.answer === "reply" ? { json: s.json, blobs: s.blobs ?? [] } : s.answer === "throw" ? { threw: s.text } : s.answer === "too-large" ? { tooLarge: true } : { timeout: true };
    const ok = await page.evaluate((id, answer) => window.__rt.answerPort(id, answer), c.id, answer);
    if (!ok) throw new Error(`the call on port ${JSON.stringify(c.port)} could not be answered`);
    return settle(page);
  },
  "expect-port-sent": async (page, s) => {
    const sent = await page.evaluate((port) => window.__rt.portLog.filter((c) => c.port === port).map((c) => c.json), s.port);
    if (s.index < 1 || s.index > sent.length) throw new Error(`port ${JSON.stringify(s.port)} was sent ${sent.length} commands, so there is no command ${s.index}`);
    const got = sent[s.index - 1];
    if (got !== s.json) throw new Error(`command ${s.index} on port ${JSON.stringify(s.port)} carried ${JSON.stringify(got)}, expected ${JSON.stringify(s.json)}`);
  },
  "expect-port-sends": async (page, s) => {
    const got = await page.evaluate((port) => window.__rt.portLog.filter((c) => c.port === port).length, s.port);
    if (got !== s.count) throw new Error(`port ${JSON.stringify(s.port)} was sent ${got} commands, expected ${s.count}`);
  },
  "emit-port": (page, s) => portMessage(page, s.port, { json: s.json, blobs: s.blobs ?? [] }),
  "close-port": (page, s) => portMessage(page, s.port, { closed: true }),
  "fail-port": (page, s) => portMessage(page, s.port, { threw: s.text }),
  "expect-port-subscription-arg": async (page, s) => {
    const args = await page.evaluate(port => [...window.__rt.live.values()].filter(e => e.kind === "portsub" && e.req.port === port).map(e => e.req.msg.json), s.port);
    if (s.n < 1 || s.n > args.length) throw new Error(`no current subscription ${s.n} on port ${JSON.stringify(s.port)} (${args.length} active)`);
    if (args[s.n - 1] !== s.json) throw new Error(`subscription ${s.n} on port ${JSON.stringify(s.port)} carried ${JSON.stringify(args[s.n - 1])}, expected ${JSON.stringify(s.json)}`);
  },
  "expect-port-subscriptions": async (page, s) => {
    const got = await page.evaluate((port) => window.__rt.portSubscriptions(port), s.port);
    if (got !== s.count) throw new Error(`${got} live subscriptions on port ${JSON.stringify(s.port)}, expected ${s.count}`);
  },
};

async function portMessage(page, port, answer) {
  const n = await page.evaluate((port, answer) => window.__rt.messagePort(port, answer), port, answer);
  if (n === 0) throw new Error(`no live subscription on port ${JSON.stringify(port)}`);
  return settle(page);
}

async function tick(page, s) {
  const n = await page.evaluate((ms) => {
    const ids = window.__rt.intervals(ms);
    for (const id of ids) window.__rt.tick(id);
    return ids.length;
  }, s.period_ms);
  if (n === 0 && s.op === "tick-interval") throw new Error(`no live interval with period ${s.period_ms} ms`);
  return settle(page);
}

async function metricDelta(page, state, s, atMost) {
  if (state.mark === null) throw new Error("no mark-metrics before this step");
  const now = await counters(page);
  const got = sumOf(now, s.counters) - sumOf(state.mark, s.counters);
  const want = BigInt(s.delta);
  if (atMost ? got > want : got !== want) {
    throw new Error(`${s.metric} changed by ${got}, expected ${atMost ? "at most " : ""}${want}`);
  }
}

async function storageItem(page, key) {
  return page.evaluate((k) => (window.__localStorage ?? localStorage).getItem(k), key);
}

// Move through history by `delta`: within the document, the popstate the
// app's subscription receives; across documents, a step this runner refuses
// (a traversal may restore a cached page instead of mounting afresh).
async function traverse(page, delta, what) {
  const target = await page.evaluate((d) => {
    const at = navigation.currentEntry.index + d;
    const e = navigation.entries()[at];
    return e === undefined ? null : { same: e.sameDocument };
  }, delta);
  if (target === null) throw new Error(`${what} with no ${delta < 0 ? "history" : "forward entry"}`);
  if (!target.same) throw new Error(`${what} crosses documents, which specs do not model`);
  return popstateAfter(page, delta < 0 ? "history.back()" : "history.forward()");
}

// The same-document rule of the HTML standard: a navigation to a URL that
// has a fragment and differs from the current one only in the fragment.
// Let Chrome resolve and serialize the raw input. An explicitly empty
// fragment still means same-document navigation although location.hash is empty.
const navigationTarget = (page, input) => page.evaluate(input => {
  const target = new URL(input, location.href);
  return {
    href: target.pathname + target.search + target.hash,
    sameDocument: target.href.includes("#") && target.href.split("#")[0] === location.href.split("#")[0],
  };
}, input);

async function observeKeyInput(page, state) {
  await page.evaluate((defaults, types) => {
    let pending = null;
    const flush = () => {
      if (!pending) return;
      window.__rocKeyFacts(JSON.stringify({ type: pending.event.type, prevented: pending.event.defaultPrevented, refused: pending.refused }));
      pending = null;
    };
    const capture = (event) => {
      flush();
      const target = event.target;
      // Controls by exact HTML identity, and links as `SpecRunner.link_href`
      // reads them: an HTML `a` with `href`, or an SVG `a` with `href` or
      // the XLink `href` (Chrome activates an SVG link with Enter too).
      const html = (local) => target.namespaceURI === "http://www.w3.org/1999/xhtml" && target.localName === local;
      const svgLink = target.namespaceURI === "http://www.w3.org/2000/svg" && target.localName === "a" &&
        (target.hasAttributeNS(null, "href") || target.hasAttributeNS("http://www.w3.org/1999/xlink", "href"));
      const input = html("input");
      const text = html("textarea") || target.isContentEditable ||
        (input && !types.text_input_excluded.includes(target.type));
      const controls = new Set();
      if (text) controls.add("text");
      if (html("textarea")) controls.add("textarea");
      if (target.isContentEditable) controls.add("editable");
      if ((html("a") && target.hasAttributeNS(null, "href")) || svgLink) controls.add("link");
      if (html("select") || (input && types.choice_input_types.includes(target.type))) controls.add("choice");
      const refused = defaults.some((row) => controls.has(row.control) && row.keys.some((key) => {
        if (key === "printable") return /^[ -~]$/.test(event.key) && !event.ctrlKey && !event.metaKey;
        if (key.startsWith("primary:")) return (event.ctrlKey || event.metaKey) && event.key.toUpperCase() === key.slice(8);
        if (key.startsWith("modified:")) return (event.ctrlKey || event.altKey || event.shiftKey || event.metaKey) && event.key === key.slice(9);
        return event.key === key;
      }));
      // Plain Enter in a textarea is modelled (`SpecRunner.enter_line`):
      // keep the control and its value before any handler, to check the
      // browser's default against the model once the key is down.
      const plainEnter = event.key === "Enter" && !event.ctrlKey && !event.altKey && !event.shiftKey && !event.metaKey;
      if (event.type === "keydown" && html("textarea") && plainEnter) window.__specLine = { target, value: target.value, readOnly: target.readOnly, maxLength: target.maxLength };
      pending = { event, refused };
    };
    for (const type of ["keydown", "keyup"]) window.addEventListener(type, capture, true);
    window.addEventListener("beforeunload", flush);
    window.__flushKeyInput = flush;
    window.__endKeyInput = () => {
      flush();
      for (const type of ["keydown", "keyup"]) window.removeEventListener(type, capture, true);
      window.removeEventListener("beforeunload", flush);
      delete window.__endKeyInput;
      delete window.__flushKeyInput;
    };
  }, state.keyDefaults, state.keyControlTypes);
}

async function flushKeyInput(page) {
  await page.evaluate(() => window.__flushKeyInput?.()).catch((error) => {
    if (!/Execution context was destroyed|Cannot find context/.test(error.message)) throw error;
  });
}

// Plain Enter in a textarea, unprevented: the caret the step put at the end
// of the value must have taken one line feed there, refused as `fill` refuses
// a value the control cannot hold (`SpecRunner.enter_line`, same messages).
async function checkLine(page) {
  const problem = await page.evaluate(() => {
    const line = window.__specLine;
    delete window.__specLine;
    if (!line) return null;
    const want = `${line.value}\n`;
    if (!line.target.isConnected || document.activeElement !== line.target) return "press Enter: its keydown moved focus away from the textarea, so where its line break goes is not modelled";
    if (line.readOnly) return "press Enter in a textarea that is read-only";
    if (line.maxLength >= 0 && want.length > line.maxLength) return `press Enter in a textarea that cannot hold ${JSON.stringify(want)}: it is longer than its maxlength ${line.maxLength}`;
    if (line.target.value !== want) return `press Enter left the textarea holding ${JSON.stringify(line.target.value)}, not ${JSON.stringify(want)}`;
    return null;
  });
  if (problem) throw new Error(problem);
}

// Keep the actual KeyboardEvent until dispatch has returned. A passive CDP
// binding preserves its prevented flag even when a key activates navigation.
async function press(page, step, state) {
  if (step.key.key === "Tab") await page.evaluate(() => {
    const walker = document.createTreeWalker(window.__rt.root, NodeFilter.SHOW_ELEMENT);
    while (walker.nextNode()) if (walker.currentNode.__opaqueHtml) throw new Error("unsupported interaction: Tab focus order includes opaque unsafe HTML");
  });
  if (step.loc) {
    await reachable(page, step.loc);
    await onEl(page, step.loc, (element) => element.focus());
    await settle(page);
  }
  if (!page.keyBinding) {
    await page.send("Runtime.addBinding", { name: "__rocKeyFacts" });
    page.conn.on(page.sessionId, "Runtime.bindingCalled", (event) => {
      if (event.name !== "__rocKeyFacts" || !page.keyFacts) return;
      if (page.keyFacts.length >= 2) { page.keyFactsError = "press raised more than two keyboard events"; return; }
      page.keyFacts.push(JSON.parse(event.payload));
    });
    page.keyBinding = true;
  }
  page.keyFacts = [];
  page.keyFactsError = null;
  // The step puts a textarea's caret at the end of its value, where plain
  // Enter's line feed goes in both runners; the native model has no caret.
  if (step.key.key === "Enter") await page.evaluate(() => {
    delete window.__specLine;
    const e = document.activeElement;
    if (e?.namespaceURI === "http://www.w3.org/1999/xhtml" && e.localName === "textarea" && (e.selectionStart !== e.value.length || e.selectionEnd !== e.value.length)) e.setSelectionRange(e.value.length, e.value.length);
  });
  await observeKeyInput(page, state);
  let pressed = false, released = false;
  try {
    const before = state.doc;
    await navigating(page, state, async () => {
      await page.specKey(step.key, state.keyTable, "down");
      pressed = true;
      await flushKeyInput(page);
      if (page.keyFactsError) throw new Error(page.keyFactsError);
      const down = page.keyFacts.find((fact) => fact.type === "keydown");
      if (!down) throw new Error("press is missing physical keydown evidence");
      if (down.refused && !down.prevented) throw new Error("press has an unmodelled browser default; use fill for text input or prevent it with a keymap");
      if (!down.prevented) await checkLine(page);
    });
    // Navigation caused by down has the ordinary bounded fresh-mount wait.
    // Only then release the physical key, with capture installed in that
    // document too, so a newly mounted Up handler hears the same release
    // as the native runner and missing input never becomes an empty log.
    if (state.doc !== before) await observeKeyInput(page, state);
    await navigating(page, state, async () => {
      await page.specKey(step.key, state.keyTable, "up");
      released = true;
      await flushKeyInput(page);
    });
    await page.evaluate(() => window.__endKeyInput?.());
    if (page.keyFactsError) throw new Error(page.keyFactsError);
    if (page.keyFacts.length !== 2 || page.keyFacts[0].type !== "keydown" || page.keyFacts[1].type !== "keyup") throw new Error("press requires physical keydown followed by keyup evidence");
  } finally {
    try {
      // A refused step still releases its synthetic physical key before
      // its context is discarded, without delivering another down.
      if (pressed && !released) await page.specKey(step.key, state.keyTable, "up");
    } finally { page.keyFacts = null; }
  }
  await settle(page);
}

// One handler per step form of the grammar (`Scm.step_forms`).
// A second page performs actual writes, so the app receives the browser's
// storage event rather than a synthetic callback or a driver-invented value.
async function storageElsewhere(page, step, state) {
  const source = await page.evaluate(() => location.origin);
  if (!state.storagePage) {
    state.storagePage = await state.context.newPage();
    await state.storagePage.goto(`${source}/storage-driver.html`);
  }
  const other = state.storagePage;
  try {
    await page.evaluate(key => {
      let resolve;
      const promise = new Promise(done => { resolve = done; });
      const listener = event => {
        if (event.storageArea === (window.__localStorage ?? localStorage) && event.key === key) resolve();
      };
      window.addEventListener("storage", listener);
      window.__storageStep = { promise, listener };
    }, step.op === "storage-elsewhere-cleared" ? null : step.key);
    const changed = await other.evaluate(s => {
      if (s.op === "storage-elsewhere") {
        const changed = localStorage.getItem(s.key) !== s.text;
        localStorage.setItem(s.key, s.text); return changed;
      }
      if (s.op === "storage-elsewhere-removed") {
        const changed = localStorage.getItem(s.key) !== null;
        localStorage.removeItem(s.key); return changed;
      }
      const changed = localStorage.length !== 0;
      localStorage.clear(); return changed;
    }, step);
    if (changed) await page.evaluate(async () => {
      let timer;
      try { await Promise.race([window.__storageStep.promise, new Promise((_, reject) => { timer = setTimeout(() => reject(new Error("the other document's storage event did not arrive")), 20000); })]); }
      finally { clearTimeout(timer); }
    });
  } finally {
    await page.evaluate(() => { if (window.__storageStep) window.removeEventListener("storage", window.__storageStep.listener); delete window.__storageStep; });
  }
  return settle(page);
}

async function leavePage(page, step, state) {
  if (state.holdingReports) throw new Error("a cross-document navigation cannot leave while reports are held");
  if (state.pointers.size) throw new Error("a cross-document navigation cannot leave while a pointer is down");
  const target = await navigationTarget(page, step.text);
  if (target.sameDocument) throw new Error("leave-page requires a cross-document URL");
  const intent = { outcome: step.outcome, dialogs: 0, handled: false };
  state.leave = intent;
  try {
    if (step.outcome !== "stay") {
      await navigating(page, state, () => page.evaluate(url => { setTimeout(() => location.assign(url), 0); }, step.text), { cross: true, href: target.href });
      if (intent.dialogs !== (step.outcome === "leave" ? 1 : 0)) throw new Error(`leave-page expected ${step.outcome === "leave" ? "one dialog" : "no dialog"}, saw ${intent.dialogs}`);
    } else {
      const before = state.doc;
      await page.evaluate(url => { setTimeout(() => location.assign(url), 0); }, step.text);
      const start = Date.now();
      while (!intent.handled) {
        if (state.dialogError) throw new Error(state.dialogError);
        if (await docToken(page) !== before) throw new Error("leave-page stay expected a dialog, but the browser left unasked");
        if (Date.now() - start >= 20000) throw new Error("leave-page stay expected a beforeunload dialog, but none opened");
        await new Promise(resolve => setTimeout(resolve, 10));
      }
      if (intent.dialogs !== 1 || await docToken(page) !== before) throw new Error("leave-page stay did not preserve its document after one declined dialog");
      await settle(page);
    }
  } finally { state.leave = null; }
}

const STEPS = {
  // One contextmenu at the element and nothing else, as the native runner
  // delivers it: a dispatched event, which opens no browser menu whatever
  // the app's policy, never the system-timed one a right button raises.
  "context-menu": async (page, step) => {
    await reachable(page, step.loc);
    const disabled = await onEl(page, step.loc, (element) => {
      if (element.matches(":disabled")) return true;
      const event = new PointerEvent("contextmenu", { bubbles: true, cancelable: true, composed: true, button: 2, pointerType: "mouse", pointerId: 1, isPrimary: true });
      window.__specContextMenu = event;
      try { element.dispatchEvent(event); } finally { window.__specContextMenu = null; }
      return false;
    });
    if (disabled) throw new Error(`${showLoc(step.loc)} is disabled, so context-menu cannot reach it`);
    return settle(page);
  },
  "paste-text": async (page, step) => {
    await reachable(page, step.loc);
    await onEl(page, step.loc, (element, text) => {
      const data = new DataTransfer();
      data.setData("text/plain", text);
      element.dispatchEvent(new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true }));
    }, step.text);
    return settle(page);
  },
  "storage-elsewhere": storageElsewhere,
  "storage-elsewhere-removed": storageElsewhere,
  "storage-elsewhere-cleared": storageElsewhere,
  "leave-page": leavePage,
  "expect-session-storage": async (page, step) => {
    const value = await page.evaluate(key => (window.__sessionStorage ?? sessionStorage).getItem(key), step.key);
    if (value !== step.text) throw new Error(`session storage ${JSON.stringify(step.key)} is ${JSON.stringify(value)}, expected ${JSON.stringify(step.text)}`);
  },
  "expect-no-session-storage": async (page, step) => {
    const value = await page.evaluate(key => (window.__sessionStorage ?? sessionStorage).getItem(key), step.key);
    if (value !== null) throw new Error(`session storage ${JSON.stringify(step.key)} is present`);
  },
  "expect-clipboard": async (page, step) => {
    const value = await page.evaluate(() => window.__rt.clipboardSnapshot().text);
    if (value !== step.text) throw new Error(`clipboard text is ${JSON.stringify(value)}, expected ${JSON.stringify(step.text)}`);
  },
  "expect-clipboard-html": async (page, step) => {
    const value = await page.evaluate(() => window.__rt.clipboardSnapshot().html);
    if (value !== step.text) throw new Error(`clipboard HTML is ${JSON.stringify(value)}, expected ${JSON.stringify(step.text)}`);
  },
  "expect-clipboard-writes": async (page, step) => {
    const count = await page.evaluate(() => window.__rt.clipboardSnapshot().writes);
    if (BigInt(count) !== BigInt(step.count)) throw new Error(`clipboard has ${count} successful writes, expected ${step.count}; denied attempts do not count`);
  },
  scroll: async (page, s) => {
    await need(page, s.loc);
    await onEl(page, s.loc, (element, top, left) => {
      const rt = window.__rt;
      if (rt.manualScrollers.has(element)) rt.expectManualScroll(element, { top, left });
      const rtl = getComputedStyle(element).direction === "rtl";
      element.scrollTo({ top, left: rtl ? -left : left, behavior: "instant" });
    }, s.top, s.left);
    await settle(page);
    const position = await onEl(page, s.loc, (element) => window.__rt.scrollPosition(element));
    if (position.top !== s.top || position.left !== s.left) throw new Error(`${showLoc(s.loc)} could not retain scroll position ${s.top}, ${s.left}; got ${position.top}, ${position.left}`);
  },
  "report-size": async (page, s) => {
    await need(page, s.loc);
    await onEl(page, s.loc, (element, width, height) => window.__rt.injectLayout(element, 7, { width, height }), s.width, s.height);
    return settle(page);
  },
  "report-seen": async (page, s) => {
    await need(page, s.loc);
    await onEl(page, s.loc, (element, intersecting, ratio_permille) => window.__rt.injectLayout(element, 8, { intersecting, ratio_permille }), s.intersecting, s.ratio_permille);
    return settle(page);
  },
  "set-media": async (page, s, state) => {
    const values = new Map(state.environment.media);
    if ((values.get(s.query) ?? false) === s.matches) return;
    values.set(s.query, s.matches);
    state.environment.media = [...values];
    await installEnvironment(page, state);
    await page.evaluate(({ query, matches }) => {
      const current = window.__mediaQueries.get(query);
      current.matches = matches;
      current.dispatchEvent(new Event("change"));
      window.__env.media = [...new Map(window.__env.media).set(query, matches)];
    }, s);
    return settle(page);
  },
  "expect-observed": async (page, s) => {
    const count = await page.evaluate(() => Number(window.__rt.x.metric(16 + 44)));
    if (count !== s.count) throw new Error(`expected ${s.count} live observations, got ${count}`);
  },
  "expect-media-subscriptions": async (page, s) => {
    const count = await page.evaluate((query) => [...window.__rt.live.values()].filter((entry) => entry.req?.op === "media" && entry.req.query === query).length, s.query);
    if (count !== s.count) throw new Error(`expected ${s.count} media subscriptions for ${JSON.stringify(s.query)}, got ${count}`);
  },
  press,
  dismiss: (page, _step, state) => {
    const escape = state.keyTable.find((entry) => entry.name === "Escape");
    if (!escape) throw new Error("dismiss has no parser Escape definition");
    return press(page, { key: { key: escape.key, code: escape.code, ctrl: false, alt: false, meta: false, shift: false } }, state);
  },
  "expect-element": async (page, step) => {
    await need(page, step.loc);
    const found = await onEl(page, step.loc, element => ({ namespace: element.namespaceURI ?? "", name: element.localName }));
    if (found.namespace !== step.namespace || found.name !== step.name) throw new Error(`${showLoc(step.loc)} element is ${JSON.stringify(found)}, expected namespace ${JSON.stringify(step.namespace)} local ${JSON.stringify(step.name)}`);
  },
  "expect-shown": async (page, step) => {
    await need(page, step.loc);
    const actual = await onEl(page, step.loc, (element) => {
      const html = element.namespaceURI === "http://www.w3.org/1999/xhtml";
      if (html && element.localName === "dialog") return !element.open ? "hidden" : element.matches(":modal") ? "modal" : "open";
      if (html && element.hasAttribute("popover")) return element.matches(":popover-open") ? "popover" : "hidden";
      return null;
    });
    if (actual === null) throw new Error(`${showLoc(step.loc)} is neither a dialog nor a popover, so it has no shown state`);
    if (actual !== step.shown) throw new Error(`${showLoc(step.loc)} is ${actual}, expected ${step.shown}`);
  },
  "expect-transitions": async (page, step) => {
    const actual = await page.evaluate(() => window.__rt.transitionLog.total().toString());
    if (actual !== step.count) throw new Error(`${actual} view transitions, expected ${step.count}`);
  },
  "expect-transition": async (page, step) => {
    const actual = await page.evaluate(at => window.__rt.transitionLog.at(BigInt(at)).types, step.at);
    if (JSON.stringify(actual) !== JSON.stringify(step.types)) throw new Error(`transition ${step.at} types ${JSON.stringify(actual)}, expected ${JSON.stringify(step.types)}`);
  },
  "expect-scrolls": async (page, step) => {
    const actual = await page.evaluate(() => window.__rt.scrollCount().toString());
    if (actual !== step.count) throw new Error(`${actual} scroll commands, expected ${step.count}`);
  },
  "expect-scroll": async (page, step) => {
    await need(page, step.loc);
    const error = await page.evaluate((step) => {
      const record = window.__rt.scrollRecord(step.ordinal);
      if (record.target.deref() !== window.__loc(step.loc)) return "target differs";
      if (record.kind !== step.kind) return `kind is ${record.kind}, expected ${step.kind}`;
      return null;
    }, step);
    if (error) throw new Error(`scroll ${step.ordinal} ${error}`);
  },
  "pointer-down": pointerStep,
  "pointer-move": pointerStep,
  "pointer-up": pointerStep,
  "pointer-cancel": pointerStep,
  ...PORT_STEPS,
  "run-opportunity": async (page) => {
    await page.evaluate(() => window.__rt.runOpportunity());
  },
  "hold-reports": async (page, _s, state) => {
    if (state.holdingReports) throw new Error("reports are already held");
    state.holdingReports = true;
    await page.evaluate(() => { window.__reportsHeld = true; });
  },
  "release-reports": async (page, _s, state) => {
    if (!state.holdingReports) throw new Error("reports are not held");
    await releaseReports(page);
    state.holdingReports = false;
    await page.evaluate(() => { window.__reportsHeld = false; });
  },
  "expect-reports-replaced": async (page, s) => {
    const count = await page.evaluate(() => window.__rt.reportsReplaced);
    if (count !== s.count) throw new Error(`${count} reports were replaced, expected ${s.count}`);
  },
  click: (page, s, state) => click(page, state, s.loc, false),
  "real-click": (page, s, state) => click(page, state, s.loc, true),
  fill: (page, s) => fill(page, s.loc, s.text),
  check: (page, s, state) => setChecked(page, state, s.loc, true),
  uncheck: (page, s, state) => setChecked(page, state, s.loc, false),
  "select-option": async (page, s) => {
    await reachable(page, s.loc);
    const r = await onEl(
      page,
      s.loc,
      (e, v) => {
        if (e.namespaceURI !== "http://www.w3.org/1999/xhtml" || e.localName !== "select") return "is not a <select>";
        if (![...e.options].some((o) => o.value === v)) return `has no option ${JSON.stringify(v)}`;
        e.value = v;
        e.dispatchEvent(new Event("input", { bubbles: true }));
        e.dispatchEvent(new Event("change", { bubbles: true }));
        return null;
      },
      s.text,
    );
    if (r) throw new Error(`${showLoc(s.loc)} ${r}`);
    return settle(page);
  },
  focus: async (page, s) => {
    await reachable(page, s.loc);
    await onEl(page, s.loc, (e) => e.focus());
    return settle(page);
  },
  blur: async (page, s) => {
    await reachable(page, s.loc);
    await onEl(page, s.loc, (e) => e.blur());
    return settle(page);
  },
  change: async (page, s) => {
    await reachable(page, s.loc);
    const r = await onEl(
      page,
      s.loc,
      (e, v) => {
        if (e.type === "radio" || e.type === "checkbox") {
          if (e.value !== v) return `has value ${JSON.stringify(e.value)}, not ${JSON.stringify(v)}`;
          e.checked = true;
        } else {
          e.value = v;
          // The step claims the control holds `v`: an input or textarea
          // whose value setter rewrote it fails, as the native runner
          // refuses it (`SpecRunner.change_refusal`). A select keeps a
          // foreign value's `NotOffered` meaning.
          const html = e.namespaceURI === "http://www.w3.org/1999/xhtml";
          if (html && (e.localName === "input" || e.localName === "textarea") && e.value !== v) return `cannot take ${JSON.stringify(v)}: Chrome's value setter makes it ${JSON.stringify(e.value)}`;
        }
        e.dispatchEvent(new Event("change", { bubbles: true }));
        return null;
      },
      s.text,
    );
    if (r) throw new Error(`${showLoc(s.loc)} ${r}`);
    return settle(page);
  },
  submit: async (page, s) => {
    await reachable(page, s.loc);
    const r = await onEl(page, s.loc, (e) => {
      if (e.namespaceURI !== "http://www.w3.org/1999/xhtml" || e.localName !== "form") return "is not a <form>";
      e.requestSubmit();
      return null;
    });
    if (r) throw new Error(`${showLoc(s.loc)} ${r}`);
    return settle(page);
  },
  "expect-text": (page, s) => expectText(page, s.loc, s.text),
  "expect-value": async (page, s) => {
    await need(page, s.loc);
    // A value control as `SpecRunner` reads one: `<output>` or `<li>` has a
    // `value` property too, which the oracle does not model.
    const got = await onEl(page, s.loc, (e) => e.namespaceURI === "http://www.w3.org/1999/xhtml" && ["input", "textarea", "select", "option", "button"].includes(e.localName) ? e.value : null);
    if (got === null) throw new Error(`${showLoc(s.loc)} has no live value property`);
    if (got !== s.text) throw new Error(`${showLoc(s.loc)} value ${JSON.stringify(got)}, expected ${JSON.stringify(s.text)}`);
  },
  "expect-focused": async (page, s) => {
    await need(page, s.loc);
    if (!(await onEl(page, s.loc, (e) => e === document.activeElement))) throw new Error(`${showLoc(s.loc)} is not focused`);
  },
  "expect-no-focus": async (page) => {
    if (!(await page.evaluate(() => document.activeElement === document.body))) throw new Error("an element holds focus");
  },
  "expect-checked": (page, s) => expectProp(page, s, "checked"),
  "expect-disabled": (page, s) => expectProp(page, s, "disabled"),
  "expect-visible": (page, s) => need(page, s.loc),
  "expect-absent": async (page, s) => {
    if (await find(page, s.loc)) throw new Error(`${showLoc(s.loc)} is present`);
  },
  "expect-attr": async (page, s) => {
    await need(page, s.loc);
    const got = await onEl(page, s.loc, (e, n) => window.__attrOf(e, n), s.name);
    if (got === null) throw new Error(`${showLoc(s.loc)} has no ${s.name} attribute, expected ${JSON.stringify(s.text)}`);
    if (got !== s.text) throw new Error(`${showLoc(s.loc)} ${s.name}=${JSON.stringify(got)}, expected ${JSON.stringify(s.text)}`);
  },
  "expect-has-attr": async (page, s) => {
    await need(page, s.loc);
    const got = await onEl(page, s.loc, (e, n) => window.__attrOf(e, n), s.name);
    if (got === null) throw new Error(`${showLoc(s.loc)} has no ${s.name} attribute`);
  },
  "expect-no-attr": async (page, s) => {
    await need(page, s.loc);
    const got = await onEl(page, s.loc, (e, n) => window.__attrOf(e, n), s.name);
    if (got !== null) throw new Error(`${showLoc(s.loc)} has ${s.name}=${JSON.stringify(got)}`);
  },
  "expect-updates": async (page, s) => {
    await need(page, s.loc);
    const n = await onEl(page, s.loc, (e) => {
      window.__mo.flush();
      return 1 + (e.__w ?? 0);
    });
    if (n !== s.count) throw new Error(`${showLoc(s.loc)} was written ${n} times (its creation and every later update), expected ${s.count}`);
  },
  "stub-http": (page, s, state) => stage(state, { url: s.url, status: s.status, body: s.body, headers: s.headers.length ? s.headers : [["content-type", "application/json"]] }),
  // As the native runner (SpecRunner.encode_reject): a timeout, or a network
  // failure whose message is the detail.
  "stub-http-reject": (page, s, state) => stage(state, s.kind === "timeout" ? { timeout: true } : { network: s.detail }),
  "run-effect": async (page, s, state) => {
    const r = await page.evaluate(
      (n, answer, JOB_BOUND_MS) => {
        const rt = window.__rt;
        const id = rt.issued[n - 1];
        if (id === undefined) return { error: `effect occurrence ${n} was never issued (${rt.issued.length} issued)` };
        const e = rt.live.get(id);
        if (e === undefined) return { error: `effect occurrence ${n} is not pending (cancelled or done)` };
        if (e.kind === "portcall") return { error: `effect occurrence ${n} is a call on port ${JSON.stringify(e.req.port)}; answer it with answer-port` };
        // A timer fires; it takes no staged answer.
        if (e.kind === "timer") {
          rt.runEffect(id, {});
          return { used: false };
        }
        // A worker job really runs in a worker; the step waits for its
        // result turn.
        // A spec's time is manual, so the job's own timeout never ends it;
        // the runner's bound (as the native runner's) fails a job that never
        // finishes instead of hanging.
        // File operations use Chrome's file, and crypto uses real WebCrypto
        // with manual test entropy; the step waits for the result turn.
        if (e.kind === "fileService") {
          if (e.req.request.kind !== 61) return { error: "a picker needs an explicit answer-open or answer-save-as" };
          return Promise.resolve(rt.runEffect(id)).then(() => ({ used: false, files: true }));
        }
        if (e.kind === "file" || e.kind === "crypto") {
          return Promise.resolve(rt.runEffect(id)).then(() => ({ used: false }));
        }
        if (e.kind === "work") {
          return Promise.race([
            Promise.resolve(rt.runEffect(id)).then(() => ({ used: false })),
            new Promise((r) => setTimeout(() => r({ error: "the worker job did not finish within 30 s; a spec expires a job's timeout with time-out-work" }), JOB_BOUND_MS)),
          ]);
        }
        if (answer === null) return { error: `run-effect ${n} answers ${e.req.url} without a staged stub` };
        if (answer.url !== undefined && e.req.url !== answer.url) return { error: `no spec stub for ${e.req.url} (stub is for ${answer.url})` };
        rt.runEffect(id, answer);
        return { used: true };
      },
      s.count,
      state.stub,
      JOB_BOUND_MS,
    );
    if (r.error) throw new Error(r.error);
    if (r.used) state.stub = null;
    if (r.files) await syncSpecFiles(page, state);
    return settle(page);
  },
  // The request as the runtime holds it to send. `:body` is refused where
  // no text is sent (`SpecRunner.sent_body`): an upload, a fetch, and a GET
  // or HEAD, whose text the runtime does not send.
  "expect-request": async (page, s) => {
    const got = await page.evaluate(n => {
      const req = window.__rt.pendingEffects()[n - 1];
      if (!req) return { error: `no current pending request ${n}` };
      if (!["http", "upload", "fetch"].includes(req.op)) return { error: `pending request ${n} is not HTTP` };
      return { op: req.op, method: req.method, url: req.url, cache: req.cache, credentials: req.credentials, headers: req.headers, body: req.body };
    }, s.n);
    if (got.error) throw new Error(got.error);
    if (s.body !== undefined) {
      if (got.op === "upload") throw new Error(`request ${s.n} is an upload, whose body is a file; check it with expect-upload`);
      if (got.op === "fetch") throw new Error(`request ${s.n} is a fetch, which sends no body`);
      if (got.method === "GET" || got.method === "HEAD") throw new Error(`request ${s.n} is a ${got.method}, which sends no body`);
    }
    for (const key of ["method", "url", "cache", "credentials", "body"]) if (s[key] !== undefined && s[key] !== got[key]) throw new Error(`request ${s.n} ${key}: expected ${JSON.stringify(s[key])}, got ${JSON.stringify(got[key])}`);
    if (s.headers !== undefined && JSON.stringify(s.headers) !== JSON.stringify(got.headers)) {
      const show = (headers) => `(${headers.map(([name, value]) => `(${JSON.stringify(name)} ${JSON.stringify(value)})`).join(" ")})`;
      throw new Error(`request ${s.n} headers: expected ${show(s.headers)}, got ${show(got.headers)}`);
    }
  },
  "progress-effect": async (page, s) => {
    const ok = await page.evaluate((n, direction, done, total) => {
      const rt = window.__rt, req = rt.pendingEffects()[n - 1];
      return req !== undefined && rt.progressEffect(req.id, direction, done, total);
    }, s.n, s.direction, s.done, s.total);
    if (!ok) throw new Error(`current pending request ${s.n} is not a transfer that requested progress`);
    return settle(page);
  },
  "expect-pending-effects": async (page, s) => {
    const got = await page.evaluate(() => window.__rt.pendingEffects().map((r) => r.url ?? r.op));
    if (got.length !== s.count) throw new Error(`expected ${s.count} pending effects, got ${got.length} ${JSON.stringify(got)}`);
  },
  "lose-work": (page, s) => answerJob(page, s.count, "lose", s.fault),
  "time-out-work": (page, s) => answerJob(page, s.count, "expire", null),
  "expect-pending-work": async (page, s) => {
    const got = await page.evaluate((task) => window.__rt.pendingEffects().filter((r) => r.op === "work" && r.task === task).length, s.task);
    if (got !== s.count) throw new Error(`expected ${s.count} pending worker jobs for ${JSON.stringify(s.task)}, got ${got}`);
  },
  // The N-th effect occurrence is a pending upload whose body is the range
  // of the chosen setup file: what the runtime holds to send, the browser's
  // own file (by name) and the range it was sliced to.
  "expect-upload": async (page, s) => {
    const r = await page.evaluate(
      (n) => {
        const rt = window.__rt;
        const id = rt.issued[n - 1];
        if (id === undefined) return { error: `effect occurrence ${n} was never issued (${rt.issued.length} issued)` };
        const e = rt.live.get(id);
        if (e === undefined) return { error: `effect occurrence ${n} is not pending (cancelled or done)` };
        if (e.req.op !== "upload") return { error: `effect occurrence ${n} is not an upload` };
        return { name: e.req.file.name, start: e.req.start, len: e.req.len, size: e.req.blob.size };
      },
      s.count,
    );
    if (r.error) throw new Error(r.error);
    if (r.name !== s.file || r.start !== s.start || r.len !== s.len || r.size !== s.len) {
      throw new Error(`upload ${s.count} sends ${JSON.stringify(r.name)} ${r.start}+${r.len} (a body of ${r.size} bytes), expected ${JSON.stringify(s.file)} ${s.start}+${s.len}`);
    }
  },
  "choose-files": (page, s, state) => chooseFiles(page, s, state),
  "drop-files": (page, s, state) => giveFiles(page, s, state, "drop"),
  "paste-files": (page, s, state) => giveFiles(page, s, state, "paste"),
  "expect-keys": async (page, s) => {
    const count = await page.evaluate(() => Number(window.__rt.x.metric(7)));
    if (count !== s.count) throw new Error(`expected ${s.count} live key handles, found ${count}`);
  },
  "expect-files": async (page, s) => {
    const n = await page.evaluate(() => Number(window.__rt.x.metric(6)));
    if (n !== s.count) throw new Error(`expected ${s.count} live file handles, found ${n}`);
  },
  "tick-interval": tick,
  "tick-interval-if-active": tick,
  "expect-interval": async (page, s) => {
    const n = await page.evaluate((ms) => window.__rt.intervals(ms).length, s.period_ms);
    if (n !== s.count) throw new Error(`${n} live intervals with period ${s.period_ms} ms, expected ${s.count}`);
  },
  "expect-cleanup": async (page, s) => {
    const n = await page.evaluate((name) => (window.__rt.workRecord().cleanups.get(name) ?? 0n).toString(), s.name);
    if (BigInt(n) !== BigInt(s.count)) throw new Error(`cleanup ${JSON.stringify(s.name)} ran ${n} times, expected ${s.count}`);
  },
  navigate: async (page, s, state) => {
    const target = await navigationTarget(page, s.text);
    if (target.sameDocument) return popstateAfter(page, `location.assign(${JSON.stringify(s.text)})`);
    if (state.holdingReports) throw new Error("a cross-document navigation cannot leave while reports are held");
    if (state.pointers.size) throw new Error("a cross-document navigation cannot leave while a pointer is down");
    // Any other navigation loads a new document: the app mounts afresh.
    return navigating(page, state, () => page.evaluate((url) => location.assign(url), s.text), { cross: true, href: target.href });
  },
  "set-time": async (page, s, state) => {
    const value = BigInt(s.at_ms);
    if (value < -(1n << 63n) || value > (1n << 63n) - 1n) throw new Error("set-time is outside I64");
    state.environment.now_ms = value.toString();
    await page.evaluate(value => { window.__env.now_ms = value; }, value.toString());
    await installEnvironment(page, state);
  },
  "advance-time": async (page, s, state) => {
    const duration = BigInt(s.ms);
    if (duration < 0n || duration > (1n << 64n) - 1n) throw new Error("advance-time duration is outside U64");
    const value = BigInt(state.environment.now_ms) + duration;
    if (value < -(1n << 63n) || value > (1n << 63n) - 1n) throw new Error("advance-time exceeds I64");
    state.environment.now_ms = value.toString();
    await page.evaluate(value => { window.__env.now_ms = value; }, value.toString());
    await installEnvironment(page, state);
  },
  "set-online": async (page, s, state) => {
    const online = s.text === "online";
    if (state.environment.online === online) return;
    state.environment.online = online;
    await installEnvironment(page, state);
    await page.evaluate((on) => {
      window.__env.online = on;
      window.dispatchEvent(new Event(on ? "online" : "offline"));
    }, online);
    return settle(page);
  },
  "set-visibility": async (page, s, state) => {
    const visible = s.text === "visible";
    if (state.environment.visible === visible) return;
    state.environment.visible = visible;
    await installEnvironment(page, state);
    await page.evaluate((vis) => {
      window.__env.visible = vis;
      document.dispatchEvent(new Event("visibilitychange"));
    }, visible);
    return settle(page);
  },
  "history-back": (page) => traverse(page, -1, "history-back"),
  "history-forward": (page) => traverse(page, 1, "history-forward"),
  "expect-current-location": async (page, s) => {
    const got = await page.evaluate(() => location.pathname + location.search + location.hash);
    if (got !== s.text) throw new Error(`location ${JSON.stringify(got)}, expected ${JSON.stringify(s.text)}`);
  },
  "expect-document-title": async (page, s) => {
    const got = await page.title();
    if (got !== s.text) throw new Error(`title ${JSON.stringify(got)}, expected ${JSON.stringify(s.text)}`);
  },
  "expect-local-storage": async (page, s) => {
    const got = await storageItem(page, s.key);
    if (got !== s.text) throw new Error(`local storage ${s.key} = ${got === null ? "<missing>" : JSON.stringify(got)}, expected ${JSON.stringify(s.text)}`);
  },
  "expect-no-local-storage": async (page, s) => {
    if ((await storageItem(page, s.key)) !== null) throw new Error(`local storage ${s.key} is present`);
  },
  "mark-metrics": async (page, s, state) => {
    state.mark = await counters(page);
  },
  "expect-metric-delta": (page, s, state) => metricDelta(page, state, s, false),
  "expect-metric-delta-at-most": (page, s, state) => metricDelta(page, state, s, true),
  "run-handoff-start": async (page) => {
    await page.evaluate(() => window.__specHandoffStart());
    await page.waitForFunction("window.__rt.handoffs?.open || window.__rt.poisoned");
    return settle(page);
  },
  handoff: async (page, step) => {
    await page.evaluate(step => window.__specHandoffLater(step), step);
    await page.waitForFunction("window.__rt.poisoned || (window.__rt.handoffs?.open && !window.__rt.handoffs.running)");
    return settle(page);
  },
  "handoff-link": async (page, step) => {
    await page.evaluate(step => window.__specHandoffLater(step), step);
    await page.waitForFunction("window.__rt.poisoned || (window.__rt.handoffs?.open && !window.__rt.handoffs.running)");
    return settle(page);
  },
  "answer-open": (page, step, state) => answerPicker(page, step, state, 60),
  "answer-save-as": (page, step, state) => answerPicker(page, step, state, 62),
  "change-file": async (page, step, state) => {
    await page.evaluate((name, text) => window.__specFiles.change(name, text), step.name, step.text);
    const fixture = state.files.get(step.name);
    if (fixture) state.files.set(step.name, { ...fixture, text: step.text, count: 1 });
    await syncSpecFiles(page, state);
  },
  "revoke-file": (page, step, state) => setFilePermission(page, step, state, "denied"),
  "prompt-file": (page, step, state) => setFilePermission(page, step, state, "prompt"),
  "expect-file": async (page, step) => {
    const text = await page.evaluate(name => window.__specFiles.contents(name), step.name);
    if (text !== step.text) throw new Error(`file ${JSON.stringify(step.name)} has different contents`);
  },
  "expect-saved": async (page, step) => {
    const saved = await page.evaluate(index => window.__specFiles.saved(index), step.index);
    if (saved === null || saved.name !== step.name || saved.text !== step.text) {
      throw new Error(`write ${step.index} has different name or contents`);
    }
  },
  "expect-targets": async (page, step) => {
    const count = await page.evaluate(() => Number(window.__rt.x.metric(9)));
    if (count !== step.count) throw new Error(`expected ${step.count} live save targets, found ${count}`);
  },
  // Downloads are logged by the runtime in manual mode. The spec reads
  // their exact Blob content without using a download manager.
  "expect-download": async (page, s) => {
    const r = await page.evaluate(async (i) => {
      const log = window.__rt.saveLog;
      if (i < 1 || i > log.length) return { error: `the app saved ${log.length} files, so there is no save ${i}` };
      const e = log[i - 1];
      return { name: e.name, text: await e.blob.text() };
    }, s.index);
    if (r.error) throw new Error(r.error);
    if (r.name !== s.name || r.text !== s.text) throw new Error(`save ${s.index} was ${JSON.stringify(r.name)} holding ${JSON.stringify(r.text)}, expected ${JSON.stringify(s.name)} holding ${JSON.stringify(s.text)}`);
  },
  "expect-downloads": async (page, s) => {
    const n = await page.evaluate(() => window.__rt.saveLog.length);
    if (n !== s.count) throw new Error(`the app saved ${n} files, expected ${s.count}`);
  },
};

async function answerPicker(page, step, state, kind) {
  const status = await page.evaluate(async (step, kind) => {
    const rt = window.__rt;
    const id = rt.issued[step.count - 1];
    if (id === undefined) return "the effect occurrence was never issued";
    const pending = rt.live.get(id);
    if (pending?.kind !== "fileService" || pending.req.request.kind !== kind) {
      return "the answer step does not match a pending picker";
    }
    let selection;
    if (kind === 60) {
      if (step.answer === "cancel") selection = null;
      else {
        if (!pending.req.request.multiple && step.files.length > 1) return "this open picker accepts only one file";
        selection = window.__specFiles.open(step.files);
      }
    } else if (rt.fileService.saveInPlace) {
      if (step.answer === "download") return "save-in-place is enabled";
      selection = step.answer === "cancel" ? null : window.__specFiles.save(step.name);
    } else {
      if (step.answer !== "download") return "save-in-place is disabled";
      selection = null;
    }
    if (!await rt.runEffect(id, { selection })) return "the picker was already answered";
    return "";
  }, step, kind);
  if (status) throw new Error(status);
  await syncSpecFiles(page, state);
  return settle(page);
}

async function setFilePermission(page, step, state, value) {
  await page.evaluate((name, permission) => window.__specFiles.permission(name, permission), step.name, value);
  await syncSpecFiles(page, state);
}

async function syncSpecFiles(page, state) {
  const updates = await page.evaluate(() => window.__specFiles.updates());
  if (updates.length === 0) return;
  for (const [name, entry] of updates) state.fileEntries.set(name, entry);
  await installEnvironment(page, state);
}

async function fileActivation(page, step, state) {
  const grant = state.activationTable.find(row => row.op === step.op).grant;
  switch (grant) {
    case "always": return true;
    case "typed":
      return step.text !== "" && await onEl(page, step.loc, (element, fillable) => {
        if (!element) return false;
        const html = element.namespaceURI === "http://www.w3.org/1999/xhtml";
        return html && (element.localName === "textarea" || (element.localName === "input" && fillable.includes(element.type)));
      }, FILLABLE);
    case "keyboard": return step.key !== "Escape";
    case "pointer-down": return step.pointer !== "touch";
    case "pointer-up": return state.pointers.get(step.id)?.kind === "touch";
    case "clicked":
      return onEl(page, step.loc, (element, op) => {
        if (op === "check") return !element.checked;
        if (op === "uncheck") return element.checked;
        return !element.matches(":disabled");
      }, step.op);
    default: return false;
  }
}

// Assertions inspect a held frame without delivering it. An occurrence's
// target and pending request must be resolved only after earlier reports
// have reached the app, since a report may change either of them.
async function isOccurrence(page, step, state) {
  if (["run-handoff-start", "handoff", "handoff-link"].includes(step.op)) return true;
  // Timeout discards this request's queued progress before its occurrence
  // drains the remaining ingress. Pre-releasing reports would deliver the
  // very sample the timeout must remove.
  if (step.op === "run-effect" && state.stub?.timeout) return page.evaluate(n => {
    const rt = window.__rt, entry = rt.live.get(rt.issued[n - 1]);
    return entry?.kind !== "http" && entry?.kind !== "fetch";
  }, step.count);
  if (step.op.startsWith("expect-")) return false;
  if (["hold-reports", "release-reports", "mark-metrics", "stub-http", "stub-http-reject", "set-online", "set-visibility", "scroll", "report-size", "report-seen", "set-media", "progress-effect", "storage-elsewhere", "storage-elsewhere-removed", "storage-elsewhere-cleared", "change-file", "revoke-file", "prompt-file"].includes(step.op)) return false;
  if (step.op === "emit-port") return page.evaluate((port) => window.__rt.portDecls.get(port)?.delivery !== 2, step.port);
  if (step.op === "paste-text") return page.evaluate(loc => {
    const root = window.__rt.root;
    for (let element = window.__loc(loc); element && element !== root; element = element.parentElement) {
      const handler = element.__h?.paste;
      // This step supplies only plain text, so a files-kind handler emits
      // no occurrence. Unhandled paste likewise leaves held reports pending.
      if (handler) return handler.kind === 1 || handler.kind === 9;
    }
    return false;
  }, step.loc);
  if (step.op === "pointer-move") return page.evaluate(({ loc, id }) => {
    const root = window.__rt.root;
    const capture = window.__pointerCaptures?.get(id);
    let element = capture?.element;
    if (!element?.isConnected || !element.hasPointerCapture(capture.actual)) element = window.__loc(loc);
    for (; element && element !== root; element = element.parentElement) {
      const handler = element.__h?.pointermove;
      if (handler) return (handler.policies & 8) === 0;
    }
    return true;
  }, { loc: step.loc, id: step.id });
  return true;
}

async function releaseReports(page) {
  await page.evaluate(() => window.__rt.releaseReports());
  return settle(page);
}

// One handler per setup form of the grammar (`Scm.setup_forms`).
const SETUP = {
  // The parser resolves these forms into spec.environment. Keeping their
  // entries here makes grammar coverage explicit without interpreting twice.
  "initial-location": () => {},
  "mount-root": () => {},
  "local-storage": () => {},
  "local-storage-unavailable": () => {},
  "session-storage": () => {},
  "session-storage-unavailable": () => {},
  "session-storage-full": out => { out.mount.manualSessionStorageFull = true; },
  "local-storage-full": out => { out.mount.manualLocalStorageFull = true; },
  "clipboard-denied": out => { out.mount.manualClipboardDenied = true; },
  "max-paste-bytes": (out, step) => { out.mount.maxPasteBytes = step.count; },
  "max-crypto-bytes": (out, step) => { out.mount.maxCryptoBytes = step.count; },
  "max-crypto-iterations": (out, step) => { out.mount.maxCryptoIterations = step.count; },
  "start-handoff": (out, step) => { out.initialHandoff = step; },
  "save-in-place": (out, step) => { out.mount.manualSaveInPlace = step.value; },
  "max-save-bytes": (out, step) => { out.mount.maxSaveBytes = step.count; },
  "initial-online": () => {},
  "initial-visibility": () => {},
  "initial-media": () => {},
  "initial-time": () => {},
  seed: () => {},
  languages: () => {},
  "time-zone": () => {},
  "primary-modifier": () => {},
  file: (out, s) => {
    if (out.files.has(s.name)) throw new Error(`file ${JSON.stringify(s.name)} is declared twice`);
    out.files.set(s.name, { type: s.type, text: s.text, count: s.count, writable: s.writable });
  },
  // The runtime's maxOutputBytes mount option.
  "max-output-bytes": (out, s) => {
    out.mount.maxOutputBytes = s.count;
  },
};

// `--check-grammar`: the handler tables cover exactly the grammar's forms.
function checkGrammar(file) {
  const g = JSON.parse(fs.readFileSync(file, "utf8"));
  const diff = (kind, want, have) => {
    const out = [];
    for (const f of want) if (!have.includes(f)) out.push(`${kind} form ${f} has no handler in replay.mjs`);
    for (const f of have) if (!want.includes(f)) out.push(`replay.mjs handles ${kind} form ${f}, which the grammar does not have`);
    return out;
  };
  const problems = [...diff("step", g.steps, Object.keys(STEPS)), ...diff("setup", g.setup, Object.keys(SETUP)), ...diff("environment section", g.environment_sections, Object.keys(ENVIRONMENT_SECTIONS))];
  for (const p of problems) console.error(p);
  console.error(problems.length === 0 ? `== replay.mjs handles all ${g.steps.length} step and ${g.setup.length} setup forms` : `== ${problems.length} grammar mismatches`);
  process.exit(problems.length === 0 ? 0 : 1);
}

function setupOf(spec) {
  const out = { environment: spec.environment, mountRoot: spec.mount_root, files: new Map(), mount: { manualSaveInPlace: true } };
  if (!out.environment) throw new Error("the parser did not supply the resolved environment");
  if (!out.mountRoot) throw new Error("the parser did not supply resolved mount-root facts");
  for (const s of spec.setup) {
    const h = SETUP[s.op];
    if (h === undefined) throw new Error(`setup ${s.op} has no handler in this runner`);
    h(out, s);
  }
  return out;
}

// Each parser section has one document applier. Storage is seeded on the
// first document only: the browser preserves the app's subsequent writes and
// removals across navigation without any marker in app-visible storage.
const ENVIRONMENT_SECTIONS = {
  location: () => {},
  "local-storage": (env, seed) => {
    if (seed) for (const [key, value] of env.storage) localStorage.setItem(key, value);
    if (!env.storage_available) {
      window.__localStorage = localStorage;
      Object.defineProperty(window, "localStorage", {
        get: () => { throw new DOMException("The operation is insecure.", "SecurityError"); },
        configurable: true,
      });
    }
  },
  "session-storage": (env, seed) => {
    if (seed) for (const [key, value] of env.session) sessionStorage.setItem(key, value);
    if (!env.session_available) {
      window.__sessionStorage = sessionStorage;
      Object.defineProperty(window, "sessionStorage", {
        get: () => { throw new DOMException("The operation is insecure.", "SecurityError"); },
        configurable: true,
      });
    }
  },
  connectivity: (env) => { window.__mountOptions.environment.online = () => window.__env.online; },
  visibility: (env) => { window.__mountOptions.environment.visible = () => window.__env.visible; },
  time: () => { window.__mountOptions.environment.now = () => BigInt(window.__env.now_ms); },
  seed: () => {
    window.__mountOptions.environment.seed = () => {
      let value = BigInt(window.__env.seed);
      if (value < 0n || value >= (1n << 128n)) throw new Error("the spec seed is exhausted at the next document");
      const bytes = new Uint8Array(16);
      for (let index = 0; index < bytes.length; index++) { bytes[index] = Number(value & 255n); value >>= 8n; }
      return bytes;
    };
  },
  languages: () => { window.__mountOptions.environment.languages = () => window.__env.languages; },
  "primary-modifier": () => {
    window.__mountOptions.environment.primaryModifier = () => {
      const modifier = { ctrl: "Control", meta: "Meta" }[window.__env.primary_modifier];
      if (modifier === undefined) throw new Error(`the parser supplied an unknown primary modifier ${JSON.stringify(window.__env.primary_modifier)}`);
      return modifier;
    };
  },
  "time-zone": () => {
    window.__mountOptions.environment.timeZone = () => {
      const zone = window.__env.zone;
      return { name: zone.name, from_ms: BigInt(zone.from_ms), until_ms: BigInt(zone.until_ms), offsets: zone.offsets.map(offset => ({ from_ms: BigInt(offset.from_ms), minutes: offset.minutes })) };
    };
  },
  media: (env) => {
    window.__mediaQueries = new Map();
    window.__mountOptions.environment.matchMedia = (query) => {
      let current = window.__mediaQueries.get(query);
      if (!current) {
        current = new EventTarget();
        current.matches = new Map(window.__env.media).get(query) ?? false;
        window.__mediaQueries.set(query, current);
      }
      return current;
    };
  },
};

async function installEnvironment(page, state, seed = false) {
  if (state.environmentScript !== null) await page.send("Page.removeScriptToEvaluateOnNewDocument", { identifier: state.environmentScript });
  const install = (environment, mount, seed, appliers, mountRoot, files, installFiles, handoffFixture) => {
    if (window !== window.top) return;
    window.__env = environment;
    window.__mountOptions = { ...mount, environment: {} };
    window.__mountRoot = mountRoot;
    window.__manualFx = true;
    if (files !== null) eval(`(${installFiles})`)(files);
    if (handoffFixture !== null) {
      let notify;
      const asHandoff = async step => {
        if (step.op === "handoff-link") return { form: 2, name: step.kind, url: `web+${step.url}` };
        const filepath = window.__specFiles.open([step.file])[0];
        const unreadable = { getFile: async () => { throw new DOMException("file cannot be read", "NotReadableError"); } };
        const selected = step.unreadable ? unreadable : step.designated ? filepath : await filepath.getFile();
        return { form: 1, name: step.kind, handles: Array(step.count).fill(selected) };
      };
      let releaseInitial;
      const waited = seed && handoffFixture.manual;
      const initial = seed ? handoffFixture.initial : null;
      const gate = waited ? new Promise(resolve => { releaseInitial = resolve; }) : Promise.resolve();
      window.__mountOptions.handoffs = {
        async start() {
          await gate;
          return initial === null ? [] : [await asHandoff(initial)];
        },
        subscribe(listener) {
          notify = listener;
          return () => { notify = null; };
        },
      };
      window.__specHandoffStart = () => {
        if (!releaseInitial) throw new Error("no initial handoff is waiting");
        releaseInitial();
        releaseInitial = null;
      };
      window.__specHandoffLater = async step => {
        if (!notify) throw new Error("no handoff receiver");
        if (!window.__rt.handoffs?.open) throw new Error("a later handoff must follow the initial delivery");
        notify(await asHandoff(step));
      };
    }
    for (const source of appliers) eval(`(${source})`)(environment, seed);
    for (const [name, full] of [["localStorage", mount.manualLocalStorageFull], ["sessionStorage", mount.manualSessionStorageFull]]) {
      if (!full) continue;
      const store = name === "localStorage" ? (window.__localStorage ?? localStorage) : (window.__sessionStorage ?? sessionStorage);
      // Seed reads the existing store before its writes become over quota.
      Object.defineProperty(store, "setItem", { value: () => { throw new DOMException("The quota has been exceeded.", "QuotaExceededError"); }, configurable: true });
    }
  };
  // Future documents get the next seed before their app starts. Keep the
  // current document unchanged; an exhausted future seed fails its reader
  // at mount rather than falling back to real entropy or wrapping to zero.
  const environment = { ...state.environment, seed: seed ? state.environment.seed : (BigInt(state.environment.seed) + 1n).toString() };
  const args = [environment, state.mount, seed, Object.values(ENVIRONMENT_SECTIONS).map(String), state.mountRoot, state.fileEntries === null ? null : [...state.fileEntries], String(installSpecFiles), state.handoffFixture];
  const result = await page.send("Page.addScriptToEvaluateOnNewDocument", { source: `(${install})(...${JSON.stringify(args)})` });
  state.environmentScript = result.identifier;
}

// Installed in every document before the app loads: the document token, the
// attribute reader, the navigation a click's default action starts, and the
// page-side half of `expect-updates` (per node, the attribute and text
// mutations after the callback that inserted it).
function install(attrOfSource) {
  if (window !== window.top) return;
  // A right button's own contextmenu comes at press or release depending on
  // the system, so the physical one never reaches the page. The
  // `context-menu` step's one event, marked in `__specContextMenu`, passes.
  window.addEventListener("contextmenu", (event) => {
    if (event === window.__specContextMenu) return;
    event.preventDefault(); event.stopImmediatePropagation();
  }, true);
  for (const type of ["gotpointercapture", "lostpointercapture"]) window.addEventListener(type, (event) => event.stopImmediatePropagation(), true);
  // Hover depends on layout, outside the native oracle. Exclude it from
  // every replay, including boundary events Chrome raises after a DOM change.
  for (const type of ["pointerover", "pointerout", "pointerenter", "pointerleave", "mouseover", "mouseout", "mouseenter", "mouseleave"]) {
    window.addEventListener(type, (e) => e.stopImmediatePropagation(), true);
  }
  window.__doc = `${Date.now()}-${Math.random()}`;
  window.__attrOf = eval(`(${attrOfSource})`);
  window.__nav = null;
  window.__reportsHeld = false;
  // Bubbling, on window: after the runtime's delegated listener has decided
  // whether to prevent the click's default action.
  window.addEventListener("click", (e) => {
    if (e.defaultPrevented) return;
    const a = e.target instanceof Element ? e.target.closest("a[href]") : null;
    if (!a) return;
    const to = new URL(a.getAttribute("href"), location.href);
    const here = new URL(location.href);
    if (to.origin !== here.origin) {
      e.preventDefault();
      window.__nav = { cross: true, external: true, href: to.href };
      return;
    }
    // href retains an explicit empty fragment that hash reports as empty.
    const same = to.href.includes("#") && to.href.split("#")[0] === here.href.split("#")[0];
    window.__nav = same ? null : { cross: true, href: to.pathname + to.search + to.hash };
    if (!same && (window.__reportsHeld || window.__pointersActive)) e.preventDefault();
  });
  let cb = 0;
  const born = (n) => {
    n.__born = cb;
    for (let c = n.firstChild; c; c = c.nextSibling) born(c);
  };
  const take = (records) => {
    cb += 1;
    for (const r of records) if (r.type === "childList") for (const n of r.addedNodes) born(n);
    for (const r of records) {
      if (r.type === "childList") continue;
      const t = r.target;
      if (t.__born === cb) continue;
      t.__w = (t.__w ?? 0) + 1;
      if (r.type === "characterData" && t.parentNode && t.parentNode.__born !== cb) t.parentNode.__w = (t.parentNode.__w ?? 0) + 1;
    }
  };
  const mo = new MutationObserver(take);
  window.__mo = { flush: () => take(mo.takeRecords()) };
  document.addEventListener("DOMContentLoaded", () => {
    mo.observe(document.getElementById("app"), { subtree: true, childList: true, attributes: true, characterData: true });
  });
}

// `--check-choose-files`: the claim chooseFiles makes, held. A file chosen
// as the step chooses one, made again with its declared type, is read
// from disk: before its disk file is removed a read, a slice and a
// worker's read give its contents, and after it each fails. Exits 1,
// naming each read that did not, when the claim does not hold.
async function checkChooseFiles() {
  const browser = await launch({ executablePath: opts.chrome });
  const page = await browser.newPage();
  await page.goto("data:text/html,<title>choose-files</title>");
  const { dir, chooser } = await chooseOnDisk(page, [{ name: "chosen.txt", text: "chosen", count: 1 }]);
  await page.evaluate((chooser, remade) => { window.__chosen = remade(chooser, [{ type: "text/plain" }]).files[0]; }, chooser, await remadeIn(page));
  const reads = () => page.evaluate(async () => {
    const f = window.__chosen;
    const outcome = async (read) => { try { return await read(); } catch (e) { return `failed: ${e.name}`; } };
    const worker = new Worker(URL.createObjectURL(new Blob(["onmessage = async (m) => { try { postMessage(await m.data.text()); } catch (e) { postMessage(`failed: ${e.name}`); } }"])));
    const inWorker = await new Promise((resolve) => { worker.onmessage = (m) => resolve(m.data); worker.postMessage(f); });
    worker.terminate();
    return { type: f.type, text: await outcome(() => f.text()), slice: await outcome(() => f.slice(1, 4).text()), worker: inWorker };
  });
  const before = await reads();
  fs.rmSync(dir, { recursive: true, force: true });
  const after = await reads();
  await browser.close();
  const problems = [];
  if (before.type !== "text/plain") problems.push(`the remade file has type ${JSON.stringify(before.type)}, not the declared text/plain`);
  for (const [read, want] of [["text", "chosen"], ["slice", "hos"], ["worker", "chosen"]]) {
    if (before[read] !== want) problems.push(`before its disk file is removed, its ${read} read gives ${JSON.stringify(before[read])}, not ${JSON.stringify(want)}`);
    if (!String(after[read]).startsWith("failed: ")) problems.push(`after its disk file is removed, its ${read} read still gives ${JSON.stringify(after[read])}: the chosen file is not read from disk`);
  }
  for (const p of problems) console.error(p);
  console.error(problems.length === 0 ? `== a chosen file is read from disk: after its removal text, slice and a worker's read fail (${after.text})` : `== ${problems.length} choose-files problems`);
  process.exit(problems.length === 0 ? 0 : 1);
}

const opts = parseArgs(process.argv.slice(2));
if (opts.grammar !== null) checkGrammar(opts.grammar);
if (opts.chooseFiles) await checkChooseFiles();

const specs = fs
  .readFileSync(opts.steps, "utf8")
  .split("\n")
  .filter((l) => l.trim() !== "")
  .map((l) => JSON.parse(l));

const files = {
  "index.html": path.join(here, "index.html"),
  "locate.js": path.join(here, "locate.js"),
  ...runtimeFiles(opts.runtime),
  "app.wasm": opts.wasm,
};
const types = { ".html": "text/html", ".js": "text/javascript", ".mjs": "text/javascript", ".wasm": "application/wasm" };
// Runtime files work under app base paths. Public files retain exact paths
// under the explicitly supplied directory; route fallback is navigation-only.
const server = http.createServer((req, res) => {
  const u = new URL(req.url, "http://x");
  if (u.pathname === "/storage-driver.html") {
    res.writeHead(200, { "content-type": "text/html" }); res.end("<!doctype html><title>storage driver</title>"); return;
  }
  const known = files[path.basename(u.pathname)];
  const asset = known ? null : publicAsset(opts.public, u.pathname);
  if (asset) {
    const reply = resourceReply({ method: req.method, range: req.headers.range, ...asset });
    res.writeHead(reply.status, reply.headers); res.end(reply.body); return;
  }
  const f = known ?? (isRouteNavigation(req, u.pathname) ? files["index.html"] : null);
  if (!f || !fs.existsSync(f)) {
    res.writeHead(u.pathname === "/favicon.ico" ? 204 : 404);
    res.end();
    return;
  }
  res.writeHead(200, { "content-type": types[path.extname(f)] ?? "application/octet-stream" });
  res.end(fs.readFileSync(f));
});
await new Promise((r) => server.listen(0, "127.0.0.1", r));
const port = server.address().port;

const browser = await launch({ executablePath: opts.chrome });
const results = [];
for (const spec of specs) {
  if (opts.filter && !opts.filter.test(spec.id)) continue;
  if (spec.status === "error") {
    // The parser refused the spec (the native runner's error line): it fails
    // here too, with the parser's message.
    results.push({ id: spec.id, name: spec.name, status: "failed", ms: 0, failure: spec.failure });
    console.error(`FAILED         ${spec.id}\n     ${spec.failure.message}`);
    if (opts.jsonLines) process.stdout.write(`${JSON.stringify({ ...spec, status: "failed" })}\n`);
    continue;
  }
  const context = await browser.createBrowserContext();
  const page = await context.newPage();
  page.on("console", (message) => {
    const text = message.text();
    if (text.startsWith("[dbg") || text.startsWith(DBG_PRINT_FAILURE)) console.error(text);
    else if (text.startsWith("roc worker fault [")) console.error(text.slice(0, 16384));
  });
  const t0 = Date.now();
  let failed = null;
  let i = 0;
  try {
    await configureSpecPage(page);
    const setup = setupOf(spec);
    await page.evaluateOnNewDocument(fs.readFileSync(files["locate.js"], "utf8"));
    const state = { context, stub: null, mark: null, doc: null, loads: 0, files: setup.files, environment: setup.environment, mountRoot: setup.mountRoot, mount: setup.mount, environmentScript: null, holdingReports: false, pointers: new Map(), activationTable: spec.activation_table, keyTable: spec.key_table, keyDefaults: spec.unmodelled_key_defaults, keyControlTypes: spec.key_control_types };
    const fileSteps = new Set(["answer-open", "answer-save-as", "change-file", "revoke-file", "prompt-file", "expect-saved", "expect-file", "expect-targets"]);
    const handoffSteps = new Set(["run-handoff-start", "handoff", "handoff-link"]);
    state.handoffFixture = setup.initialHandoff || spec.steps.some(step => handoffSteps.has(step.op))
      ? { initial: setup.initialHandoff ?? null, manual: spec.steps.some(step => step.op === "run-handoff-start") }
      : null;
    state.fileEntries = state.handoffFixture !== null || spec.steps.some(step => fileSteps.has(step.op)) ? new Map(setup.files) : null;
    if (!Array.isArray(state.activationTable) || state.activationTable.length !== Object.keys(STEPS).length ||
      new Set(state.activationTable.map((row) => row.op)).size !== state.activationTable.length ||
      state.activationTable.some((row) => !Object.hasOwn(STEPS, row.op))) throw new Error("parser activation table does not name every replay step exactly once");
    state.leave = null;
    state.dialogError = null;
    page.conn.on(page.sessionId, "Page.javascriptDialogOpening", async event => {
      const intent = state.leave;
      if (event.type !== "beforeunload" || intent === null) {
        state.dialogError = `${event.type} dialog opened outside leave-page; use leave-page for a guarded document`;
        await page.send("Page.handleJavaScriptDialog", { accept: false });
        return;
      }
      intent.dialogs += 1;
      if (intent.outcome === "unasked") state.dialogError = "leave-page unasked opened a beforeunload dialog";
      await page.send("Page.handleJavaScriptDialog", { accept: intent.outcome === "leave" });
      intent.handled = true;
    });
    await installEnvironment(page, state, true);
    await page.evaluateOnNewDocument(install, attrOf.toString());
    await page.goto(`http://127.0.0.1:${port}${setup.environment.url}`);
    page.conn.on(page.sessionId, "Page.loadEventFired", () => {
      state.loads += 1;
    });
    await mounted(page);
    if (state.handoffFixture !== null && !state.handoffFixture.manual) {
      await page.waitForFunction("window.__rt.handoffs?.open || window.__rt.poisoned");
    }
    await installEnvironment(page, state);
    state.doc = await docToken(page);
    for (; i < spec.steps.length; i += 1) {
      const s = spec.steps[i];
      const h = STEPS[s.op];
      if (h === undefined) throw new Error(`${s.op} has no handler in this runner`);
      if (await isOccurrence(page, s, state)) await releaseReports(page);
      if (state.fileEntries !== null) {
        const activate = await fileActivation(page, s, state);
        await page.evaluate(value => { window.__rt.manualFileActivation = value; }, activate);
      }
      await h(page, s, state);
      if (state.fileEntries !== null) await page.evaluate(() => { window.__rt.manualFileActivation = false; });
      if (state.dialogError) throw new Error(state.dialogError);
      if (!state.holdingReports) await releaseReports(page);
      if (pageErrors(page).length) throw new Error(`page error: ${pageErrors(page).join("; ")}`);
    }
    if (state.holdingReports) throw new Error("the spec ended while reports were held");
  } catch (e) {
    const wasmErr = await page
      .evaluate(() => {
        const x = window.__rt && window.__rt.x;
        if (!x) return "";
        return new TextDecoder().decode(new Uint8Array(x.memory.buffer, x.err_ptr(), x.err_len()));
      })
      .catch(() => "");
    const s = spec.steps[i];
    failed = {
      kind: "assertion",
      message: `${spec.id}:${s ? `${s.line}:${s.column}: ${s.op}: ` : " "}${e.message}${wasmErr ? ` [roc: ${wasmErr}]` : ""}`,
      step: i,
    };
  }
  const status = failed ? "failed" : "passed";
  const ms = Date.now() - t0;
  results.push({ id: spec.id, name: spec.name, status, ms, failure: failed });
  console.error(`${status.toUpperCase().padEnd(14)} ${spec.id} (${spec.steps.length} steps, ${ms} ms)${failed ? `\n     ${failed.message}` : ""}`);
  if (opts.jsonLines) {
    const failure = failed && { phase: "step", ...failed };
    const line = { protocol: "roc-signals/spec-result/v2", id: spec.id, name: spec.name, status, duration_ns: ms * 1e6, failure };
    process.stdout.write(`${JSON.stringify(line)}\n`);
  }
  await context.close();
}
await browser.close();
server.close();
const count = (st) => results.filter((r) => r.status === st).length;
console.error(`== ${count("passed")} passed, ${count("failed")} failed`);
if (opts.out) fs.writeFileSync(opts.out, JSON.stringify({ results }, null, 1));
process.exit(count("failed") === 0 && results.length > 0 ? 0 : 1);
