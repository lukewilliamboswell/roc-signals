// Load beside runtime.mjs on a development page. The caller supplies a new
// Wasm URL after each successful build. Both entries must use StoreReload.
import { mountRocEngineApp } from "./runtime.mjs";

const prefix = "roc-dev-store/";
const maxCells = 64;
const maxValueBytes = 16 * 1024;
const encoder = new TextEncoder();

// Boot reads the live instance's latest values. Once mount finishes, this
// adapter must hold only the replacement's own values and declarations.
function session(previous) {
  const declared = new Set();
  const values = new Map();
  const oversized = new Set();
  let boot = true;
  let source = previous;
  let revision;
  let problem;
  const storage = {
    getItem(key) {
      if (!boot) return values.get(key) ?? null;
      if (!key.startsWith(prefix) || declared.size >= maxCells || declared.has(key)) {
        problem = "Invalid development Store declarations";
        return null;
      }
      if (declared.size === 0) revision = source?.revision;
      declared.add(key);
      if (source?.oversized.has(key)) problem = `Development Store value exceeds ${maxValueBytes} bytes for ${key}`;
      return source?.values.get(key) ?? null;
    },
    setItem(key, value) {
      if (!declared.has(key)) {
        problem = "Write to an undeclared development Store key";
        return;
      }
      storeSession.revision = {};
      if (value.length > maxValueBytes || encoder.encode(value).length > maxValueBytes) {
        oversized.add(key);
        values.delete(key);
      } else {
        oversized.delete(key);
        values.set(key, value);
      }
    },
  };
  const storeSession = {
    storage, values, oversized, revision: {},
    finish() {
      boot = false;
      const original = source;
      source = null;
      if (problem) throw new Error(problem);
      if (!declared.size || declared.size !== values.size || oversized.size) {
        throw new Error("The development build did not supply every declared Store value within its size limit");
      }
      if (original?.revision !== revision) throw new Error("The Store changed while the replacement was mounting");
    },
  };
  return storeSession;
}

export async function mountDevelopmentStore({ root, wasmUrl }) {
  if (!root?.isConnected || root.localName !== "div" || root.namespaceURI !== "http://www.w3.org/1999/xhtml" ||
      root.hasAttribute("data-roc-frame") || root.hasAttribute("data-roc-picture")) {
    throw new Error("Development Store reload requires a connected, unprerendered HTML div");
  }
  let current;
  let replacing = false;
  let closed = false;

  async function replace(url) {
    if (closed || replacing) throw new Error("The development mount is closed or already replacing its module");
    replacing = true;
    let runtime;
    let fault;
    try {
      const candidate = root.cloneNode(false);
      const next = session(current?.session);
      runtime = await mountRocEngineApp({
        wasmUrl: url,
        root: candidate,
        sessionStorage: next.storage,
        viewTransitions: "off",
        onFault: failure => { fault = failure; },
      });
      if (fault) throw new Error(`${fault.class}: ${fault.message}`);
      if (closed || !root.isConnected) throw new Error("The development mount was removed during replacement");
      next.finish();
      root.replaceWith(candidate);
      const old = current;
      root = candidate;
      current = { runtime, session: next };
      runtime = null;
      try { old?.runtime.unmount(); }
      catch (error) { console.error("The previous development instance could not be retired", error); }
    } catch (error) {
      try { runtime?.unmount(); }
      finally { throw error; }
    } finally {
      replacing = false;
    }
  }

  await replace(wasmUrl);
  return {
    replace,
    unmount() {
      closed = true;
      current?.runtime.unmount();
      current = null;
    },
  };
}
