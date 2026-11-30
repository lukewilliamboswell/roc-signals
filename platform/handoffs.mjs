// A Web handoff catalogue is section 16 of the module's declarations.
// This reader is used before init, so a malformed catalogue cannot partly
// register a receiver or determine the cold frame.
export function readHandoffCatalogue(reader) {
  if (reader.remaining() > 65536) throw new Error("handoff catalogue exceeds 65536 bytes");
  const instances = reader.u8();
  const count = reader.u32();
  if (instances > 1 || count > 16) throw new Error("invalid handoff catalogue size or instance mode");
  const kinds = [];
  const names = new Set();
  const schemes = new Set();
  const suffixOwners = new Map();
  const encoder = new TextEncoder();
  for (let index = 0; index < count; index += 1) {
    const form = reader.u8(), name = reader.str(), entry = reader.str();
    if (!/^[a-z0-9-]{1,32}$/.test(name) || names.has(name)) throw new Error("invalid or duplicate handoff name");
    if (!entry.startsWith("/") || entry.startsWith("//") || /[?#\\\u0000-\u0020]/.test(entry) || encoder.encode(entry).length > 2048) {
      throw new Error("invalid handoff entry");
    }
    names.add(name);
    if (form === 1) {
      const countTypes = reader.u32();
      if (countTypes < 1 || countTypes > 16) throw new Error("invalid handoff file type count");
      const types = [];
      for (let typeIndex = 0; typeIndex < countTypes; typeIndex += 1) {
        const label = reader.str(), mime = reader.str(), countExtensions = reader.u32();
        const labelBytes = encoder.encode(label).length;
        if (labelBytes < 1 || labelBytes > 128 || /[\u0000-\u001f]/.test(label)) throw new Error("invalid handoff file type label");
        if (!/^[a-z0-9!#$%&'*+.^_`|~-]+\/[a-z0-9!#$%&'*+.^_`|~-]+$/.test(mime) || mime.length > 128) throw new Error("invalid handoff MIME type");
        if (countExtensions < 1 || countExtensions > 32) throw new Error("invalid handoff extension count");
        const extensions = [];
        for (let extensionIndex = 0; extensionIndex < countExtensions; extensionIndex += 1) {
          const extension = reader.str();
          if (!/^\.[a-z0-9_-]{1,31}$/.test(extension) || extensions.includes(extension)) throw new Error("invalid or duplicate file extension");
          if (suffixOwners.has(extension) && suffixOwners.get(extension) !== name) throw new Error("file extension belongs to two handoff kinds");
          suffixOwners.set(extension, name);
          extensions.push(extension);
        }
        types.push({ label, mime, extensions });
      }
      kinds.push({ form, name, entry, types });
    } else if (form === 2) {
      const scheme = reader.str();
      if (!/^[a-z]{1,32}$/.test(scheme) || /^(?:web|ms)/.test(scheme) || ["http", "https", "file", "data", "javascript", "blob"].includes(scheme) || schemes.has(scheme)) {
        throw new Error("invalid or duplicate handoff link scheme");
      }
      schemes.add(scheme);
      kinds.push({ form, name, entry, scheme });
    } else throw new Error("unknown handoff kind form");
  }
  return { instances, kinds };
}

// The action URL is derived from the same catalogue that identifies incoming
// launches. Several kinds can deliberately use one cold frame.
export function handoffManifest({ instances, kinds }) {
  const file_handlers = [], protocol_handlers = [];
  for (const kind of kinds) {
    if (kind.form === 1) {
      const byMime = new Map();
      for (const { mime, extensions } of kind.types) {
        const suffixes = byMime.get(mime) ?? new Set();
        for (const extension of extensions) suffixes.add(extension);
        byMime.set(mime, suffixes);
      }
      const accept = Object.fromEntries([...byMime].map(([mime, suffixes]) => [mime, [...suffixes]]));
      file_handlers.push({ action: `${kind.entry}?roc-handoff=${kind.name}`, accept, launch_type: "single-client" });
    } else {
      protocol_handlers.push({ protocol: `web+${kind.scheme}`, url: `${kind.entry}?roc-link=${kind.name}&u=%s` });
    }
  }
  return { file_handlers, protocol_handlers, launch_handler: { client_mode: instances === 0 ? "focus-existing" : "navigate-new" } };
}

// The launch handler only translates browser facts. The runtime chooses
// when each occurrence enters Roc's turn queue and owns any minted handles.
export function browserHandoffs(win, { bound = 4096, fileLimit = 64 } = {}) {
  let closed = false, stopped = false, started = false, prepared = false;
  let failure = null, waiting = [], consumer = null;
  const origin = win?.location?.origin;
  const capture = (item) => {
    if (stopped || failure) return;
    if (closed && consumer) consumer(item);
    else if (waiting.length === bound) {
      failure = new Error(`resource_limit: more than ${bound} pending browser handoffs`);
      waiting = [];
    } else waiting.push(item);
  };
  const urlOf = value => {
    try {
      const url = new URL(value, win?.location?.href);
      return url.origin === origin ? url : null;
    } catch { return null; }
  };
  const linkFrom = (url) => {
    const names = url.searchParams.getAll("roc-link");
    if (names.length !== 1) return null;
    const values = url.searchParams.getAll("u");
    return { form: 2, name: names[0], url: values.length === 1 ? values[0] : null };
  };
  win?.launchQueue?.setConsumer(params => {
    const url = urlOf(params?.targetURL);
    if (url === null) return;
    const names = url.searchParams.getAll("roc-handoff");
    const files = params.files;
    const count = files?.length ?? 0;
    if (names.length === 1 && count > 0) {
      capture({ form: 1, name: names[0], handles: Array.prototype.slice.call(files, 0, fileLimit), handleLimit: Math.max(0, count - fileLimit) });
    } else {
      const link = linkFrom(url);
      if (link) capture(link);
    }
  });
  const prepare = () => {
    if (prepared) return;
    prepared = true;
    const url = win ? urlOf(win.location.href) : null;
    if (!url?.searchParams.has("roc-link")) return;
    const nav = win.performance?.getEntriesByType?.("navigation")?.[0]?.type;
    const cold = nav !== "reload" && nav !== "back_forward" ? linkFrom(url) : null;
    if (cold) capture(cold);
    url.searchParams.delete("roc-link");
    url.searchParams.delete("u");
    win.history.replaceState(win.history.state, "", url.pathname + url.search + url.hash);
  };
  return {
    prepare,
    async start() {
      if (started) return [];
      started = true;
      prepare();
      await new Promise(resolve => setTimeout(resolve, 0));
      if (failure) throw failure;
      closed = true;
      const batch = waiting;
      waiting = [];
      return stopped ? [] : batch;
    },
    subscribe(callback) {
      consumer = callback;
      return () => { stopped = true; waiting = []; consumer = null; };
    },
  };
}

// The browser supplies a registered web+ URL. Remove the exact registration
// prefix once and preserve the remaining text verbatim for the application.
export function handoffLink(kind, url) {
  if (typeof url !== "string" || !url.isWellFormed()) return { status: 2 };
  const prefix = `web+${kind.scheme}:`;
  if (!url.startsWith(prefix)) return { status: 2 };
  const value = url.slice(4);
  const length = new TextEncoder().encode(value).length;
  if (length > 8192) return { status: 1, length, limit: 8192 };
  try { new URL(value); } catch { return { status: 2 }; }
  return { status: 0, value };
}
