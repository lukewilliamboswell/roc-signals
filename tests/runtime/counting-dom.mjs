// A counting document for the runtime's scaling guard
// (tests/runtime/runtime-scaling.mjs): just enough of the DOM for
// `runtime.mjs` to mount a plain HTML app and apply its batches, with every
// operation the runtime asks of it counted by name. Mutations, node
// creation and clones are counted; so is every step of a traversal
// (`firstChild`, `nextSibling`, `parentNode`, `childNodes`, `contains`,
// `isConnected`), because a scan of the page is made of those steps. What
// the runtime never asks of a plain app (`querySelector`, `children`,
// `innerHTML`, foreign elements) is absent, so using it fails loudly rather
// than going uncounted.
//
// `instrument` counts the runtime's own tables the same way: each Map, Set
// and Array an object holds (the node table, the sites' rows, listeners,
// observations, the effect table) is replaced by a proxy that counts each
// lookup, write and element visited, so an O(N) scan of a table per command
// shows as a count that grows with N.

export class Counter {
  constructor() { this.counts = new Map(); this.on = false; }
  add(name, n = 1) { if (this.on) this.counts.set(name, (this.counts.get(name) ?? 0) + n); }
  // The counts made while `fn` runs, as a plain sorted object.
  measure(fn) {
    const before = this.counts;
    this.counts = new Map();
    this.on = true;
    try { fn(); } finally { this.on = false; }
    const made = Object.fromEntries([...this.counts].sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0));
    this.counts = before;
    return made;
  }
}

const HTML_NS = "http://www.w3.org/1999/xhtml";

class Node {
  constructor(doc, nodeType) {
    this.ownerDocument = doc;
    this.nodeType = nodeType;
    this._parent = null; this._first = null; this._last = null; this._next = null; this._prev = null;
    this._listeners = new Map();
  }
  get #c() { return this.ownerDocument.counter; }
  get parentNode() { this.#c.add("read.parentNode"); return this._parent; }
  get parentElement() { this.#c.add("read.parentNode"); return this._parent?.nodeType === 1 ? this._parent : null; }
  get firstChild() { this.#c.add("read.firstChild"); return this._first; }
  get lastChild() { this.#c.add("read.lastChild"); return this._last; }
  get nextSibling() { this.#c.add("read.nextSibling"); return this._next; }
  get previousSibling() { this.#c.add("read.previousSibling"); return this._prev; }
  get childNodes() {
    const out = [];
    for (let child = this._first; child; child = child._next) out.push(child);
    this.#c.add("read.childNodes"); this.#c.add("read.childNodes.length", out.length);
    return out;
  }
  get isConnected() {
    let steps = 0, node = this;
    for (; node && node !== this.ownerDocument; node = node._parent) steps += 1;
    this.#c.add("read.isConnected.steps", steps);
    return node === this.ownerDocument;
  }
  contains(other) {
    let steps = 0, node = other;
    for (; node && node !== this; node = node._parent) steps += 1;
    this.#c.add("read.contains.steps", steps);
    return node === this;
  }
  hasChildNodes() { return this._first !== null; }
  _unlink(child) {
    if (child._prev) child._prev._next = child._next; else this._first = child._next;
    if (child._next) child._next._prev = child._prev; else this._last = child._prev;
    child._parent = child._next = child._prev = null;
  }
  _link(child, ref) {
    if (child === ref) return;
    if (child._parent) { child._parent._unlink(child); this.#c.add("dom.detach"); }
    child._parent = this;
    if (ref === null) {
      child._prev = this._last;
      if (this._last) this._last._next = child; else this._first = child;
      this._last = child;
    } else {
      if (ref._parent !== this) throw new Error("insertBefore: the reference is not a child");
      child._next = ref; child._prev = ref._prev;
      if (ref._prev) ref._prev._next = child; else this._first = child;
      ref._prev = child;
    }
  }
  appendChild(child) { this.#c.add("dom.appendChild"); this._link(child, null); return child; }
  insertBefore(child, ref) { this.#c.add("dom.insertBefore"); this._link(child, ref ?? null); return child; }
  removeChild(child) {
    if (child._parent !== this) throw new Error("removeChild: not a child");
    this.#c.add("dom.removeChild"); this._unlink(child); return child;
  }
  replaceChildren(...nodes) {
    this.#c.add("dom.replaceChildren");
    while (this._first) { this.#c.add("dom.replaceChildren.removed"); this._unlink(this._first); }
    for (const node of nodes) this._link(node, null);
  }
  get textContent() {
    if (this.nodeType === 3 || this.nodeType === 8) return this._value;
    let out = "";
    for (let child = this._first; child; child = child._next) if (child.nodeType !== 8) out += child.textContent;
    return out;
  }
  set textContent(value) {
    if (this.nodeType === 3 || this.nodeType === 8) { this.nodeValue = value; return; }
    this.#c.add("dom.setTextContent");
    while (this._first) { this.#c.add("dom.setTextContent.removed"); this._unlink(this._first); }
    if (value !== "") this._link(this.ownerDocument.createTextNode(value), null);
  }
  addEventListener(type, listener, options) {
    this.#c.add("dom.addEventListener");
    const capture = options === true || options?.capture === true;
    const list = this._listeners.get(type) ?? [];
    list.push({ listener, capture });
    this._listeners.set(type, list);
  }
  removeEventListener(type, listener, options) {
    this.#c.add("dom.removeEventListener");
    const capture = options === true || options?.capture === true;
    const list = this._listeners.get(type) ?? [];
    this._listeners.set(type, list.filter(entry => entry.listener !== listener || entry.capture !== capture));
  }
  _cloneShallow() { throw new Error("unsupported clone"); }
  cloneNode(deep = false) {
    this.#c.add("dom.cloneNode");
    const copy = (node) => {
      this.#c.add("dom.cloneNode.nodes");
      const out = node._cloneShallow();
      if (deep) for (let child = node._first; child; child = child._next) out._link(copy(child), null);
      return out;
    };
    return copy(this);
  }
}

class CharacterData extends Node {
  constructor(doc, nodeType, value) { super(doc, nodeType); this._value = String(value); }
  get nodeValue() { return this._value; }
  set nodeValue(value) { this.ownerDocument.counter.add("dom.setNodeValue"); this._value = String(value); }
  get data() { return this._value; }
  _cloneShallow() { return this.nodeType === 3 ? this.ownerDocument._text(this._value) : this.ownerDocument._comment(this._value); }
}

class Element extends Node {
  constructor(doc, namespace, qualified) {
    super(doc, 1);
    const colon = qualified.indexOf(":");
    this.namespaceURI = namespace;
    this.prefix = colon < 0 ? null : qualified.slice(0, colon);
    this.localName = colon < 0 ? qualified : qualified.slice(colon + 1);
    this.tagName = namespace === HTML_NS ? qualified.toUpperCase() : qualified;
    this._attributes = new Map();
  }
  get nodeValue() { return null; }
  #key(namespace, local) { return `${namespace ?? ""}\u0000${local}`; }
  setAttributeNS(namespace, qualified, value) {
    this.ownerDocument.counter.add("dom.setAttribute");
    const colon = qualified.indexOf(":");
    const local = colon < 0 ? qualified : qualified.slice(colon + 1);
    this._attributes.set(this.#key(namespace, local), { namespaceURI: namespace ?? null, prefix: colon < 0 ? null : qualified.slice(0, colon), localName: local, value: String(value) });
  }
  setAttribute(name, value) { this.setAttributeNS(null, name, value); }
  getAttributeNS(namespace, local) { return this._attributes.get(this.#key(namespace, local))?.value ?? null; }
  getAttribute(name) { return this.getAttributeNS(null, name); }
  hasAttributeNS(namespace, local) { return this._attributes.has(this.#key(namespace, local)); }
  getAttributeNodeNS(namespace, local) { return this._attributes.get(this.#key(namespace, local)) ?? null; }
  removeAttributeNS(namespace, local) {
    if (this._attributes.delete(this.#key(namespace, local))) this.ownerDocument.counter.add("dom.removeAttribute");
  }
  removeAttribute(name) { this.removeAttributeNS(null, name); }
  _cloneShallow() {
    const out = new Element(this.ownerDocument, this.namespaceURI, this.prefix === null ? this.localName : `${this.prefix}:${this.localName}`);
    for (const [key, attribute] of this._attributes) out._attributes.set(key, { ...attribute });
    return out;
  }
}

export class CountingDocument extends Node {
  constructor(counter = new Counter()) {
    super(null, 9);
    this.ownerDocument = this;
    this.counter = counter;
    this.visibilityState = "visible";
    this.activeElement = null;
    this.documentElement = new Element(this, HTML_NS, "html");
    this._link(this.documentElement, null);
    this.body = new Element(this, HTML_NS, "body");
    this.documentElement._link(this.body, null);
  }
  _text(value) { return new CharacterData(this, 3, value); }
  _comment(value) { return new CharacterData(this, 8, value); }
  createElementNS(namespace, qualified) { this.counter.add("dom.createElement"); return new Element(this, namespace, qualified); }
  createElement(name) { return this.createElementNS(HTML_NS, name); }
  createTextNode(value) { this.counter.add("dom.createTextNode"); return this._text(value); }
  createComment(value) { this.counter.add("dom.createComment"); return this._comment(value); }
  // A mount root: a `div` in the body.
  mountRoot() {
    const root = new Element(this, HTML_NS, "div");
    this.body._link(root, null);
    return root;
  }
}

// Deliver `event` to the listeners `node` and its ancestors hold, as the
// browser would: capture listeners from the top down, then the target's and
// (for a bubbling event) its ancestors' own. Not counted: the harness's
// dispatch is the browser's work, not the runtime's.
export function dispatch(target, fields) {
  let stopped = false;
  const event = { bubbles: true, ctrlKey: false, altKey: false, shiftKey: false, metaKey: false, defaultPrevented: false, ...fields, target, preventDefault() { this.defaultPrevented = true; }, stopPropagation() { stopped = true; } };
  const path = [];
  for (let node = target; node; node = node._parent) path.push(node);
  for (const node of [...path].reverse()) for (const { listener, capture } of node._listeners.get(event.type) ?? []) if (capture && !stopped) listener(event);
  for (const node of event.bubbles ? path : [target]) for (const { listener, capture } of node._listeners.get(event.type) ?? []) if (!capture && !stopped) listener(event);
  return event;
}

// The elements under `root` (inclusive) for which `test` holds, found
// without counting.
export function findAll(root, test) {
  const out = [], pending = [root];
  while (pending.length) {
    const node = pending.pop();
    if (node.nodeType === 1 && test(node)) out.push(node);
    for (let child = node._last; child; child = child._prev) pending.push(child);
  }
  return out;
}

// Replace each Map, Set and Array `object` holds in its own fields with a
// counting proxy, now and whenever the field is assigned again; a container
// read out of one (a Set of a site's rows, a list of listeners) is counted
// under the owner's label too. Counts: `<label>.get`/`.set`/`.has`/
// `.delete` per keyed operation, and `<label>.visit` per element an
// iteration yields (a `for…of`, `forEach`, `filter` or `find` over it).
export function instrument(object, label, counter) {
  for (const key of Object.keys(object)) {
    let value = wrap(object[key], `${label}.${key}`, counter);
    Object.defineProperty(object, key, {
      configurable: true, enumerable: true,
      get: () => value,
      set: next => { value = wrap(next, `${label}.${key}`, counter); },
    });
  }
}

const proxies = new WeakMap();
const raw = new WeakMap();
const isIndex = key => typeof key === "string" && key !== "" && String(key >>> 0) === key;

function wrap(value, label, counter) {
  if (!(value instanceof Map || value instanceof Set || Array.isArray(value))) return value;
  if (raw.has(value)) return value;
  const known = proxies.get(value);
  if (known) return known;
  const child = v => wrap(v, `${label}[]`, counter);
  let proxy;
  if (Array.isArray(value)) {
    proxy = new Proxy(value, {
      get(target, key, receiver) {
        if (isIndex(key)) { counter.add(`${label}.get`); return child(target[key]); }
        return Reflect.get(target, key, receiver);
      },
      set(target, key, next) {
        if (isIndex(key)) counter.add(`${label}.set`);
        target[key] = next;
        return true;
      },
      has(target, key) {
        if (isIndex(key)) counter.add(`${label}.has`);
        return Reflect.has(target, key);
      },
      deleteProperty(target, key) {
        if (isIndex(key)) counter.add(`${label}.delete`);
        return Reflect.deleteProperty(target, key);
      },
    });
  } else {
    const isMap = value instanceof Map;
    const iterate = function* (target, kind) {
      for (const entry of target[kind]()) {
        counter.add(`${label}.visit`);
        yield kind === "entries" ? (isMap ? [entry[0], child(entry[1])] : entry) : kind === "values" ? child(entry) : entry;
      }
    };
    proxy = new Proxy(value, {
      get(target, key) {
        switch (key) {
          case "size": return target.size;
          case "get": return k => { counter.add(`${label}.get`); return child(target.get(k)); };
          case "has": return k => { counter.add(`${label}.has`); return target.has(k); };
          case "set": return (k, v) => { counter.add(`${label}.set`); target.set(k, v); return proxy; };
          case "add": return k => { counter.add(`${label}.set`); target.add(k); return proxy; };
          case "delete": return k => { counter.add(`${label}.delete`); return target.delete(k); };
          case "clear": return () => { counter.add(`${label}.clear`, target.size); target.clear(); };
          case "entries": return () => iterate(target, "entries");
          case "values": return () => iterate(target, "values");
          case "keys": return () => iterate(target, "keys");
          case Symbol.iterator: return () => iterate(target, isMap ? "entries" : "values");
          case "forEach": return (fn, self) => { for (const [k, v] of iterate(target, "entries")) fn.call(self, v, isMap ? k : v, proxy); };
          default: {
            const member = Reflect.get(target, key, target);
            return typeof member === "function" ? member.bind(target) : member;
          }
        }
      },
    });
  }
  proxies.set(value, proxy);
  raw.set(proxy, value);
  return proxy;
}
