// The Web adapter for the picker and in-place write services. Only the
// runtime stages or releases a Roc handle. This module works on the browser
// objects resolved by the runtime at the start of the request.
export const FILE_OPEN = 60;
export const FILE_REPLACE = 61;
export const FILE_SAVE_AS = 62;
const BLOB = 1, TARGET = 4;
const SLOTS = 64;
const LIMIT = 64 * 1024 * 1024;
const tags = Object.freeze({
  snapshots: 0, canceled: 1, downloaded: 2, changed: 3, busy: 4,
  denied: 5, noActivation: 6, tooLarge: 7, unavailable: 8,
  commitUnknown: 9, snapshotUnavailable: 10, unreadable: 11, refused: 12,
});

const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
const permission = Object.freeze({ mode: "readwrite" });

function u32(value) {
  const bytes = new Uint8Array(4);
  new DataView(bytes.buffer).setUint32(0, value, true);
  return bytes;
}

function u64(value) {
  const bytes = new Uint8Array(8);
  new DataView(bytes.buffer).setBigUint64(0, BigInt(value), true);
  return bytes;
}

function putText(text) {
  const bytes = encoder.encode(text);
  return [u32(bytes.length), bytes];
}

function result(outcome, parts = []) {
  return { tag: tags[outcome], parts, resources: [] };
}

function tooLarge({ count, limit }) {
  return result("tooLarge", [u64(count), u64(limit)]);
}

function unavailable(error) {
  const detail = error instanceof Error || typeof error?.message === "string"
    ? String(error.message).slice(0, 512) : "The browser could not complete the file operation";
  return result("unavailable", putText(detail));
}

export function saveBytesLimit(value = 8 * 1024 * 1024) {
  if (!Number.isSafeInteger(value) || value < 0 || value > LIMIT) {
    throw new RangeError("maxSaveBytes must be an integer from 0 to 64 MiB");
  }
  return value;
}

// Snapshot mode 1 consumes a separate target handle. Mode 2 is reserved
// for replace and refreshes the base of the target already held by Roc.
export function encodeSnapshots(snapshots, overflow = () => result("snapshotUnavailable")) {
  const parts = [u32(snapshots.length)];
  const resources = [];
  for (const { file, target, reuseTarget } of snapshots) {
    parts.push(u64(file.size), ...putText(file.name), ...putText(file.type));
    parts.push(Uint8Array.of(target === undefined ? 0 : reuseTarget ? 2 : 1));
    resources.push({ kind: BLOB, object: file });
    if (target !== undefined) {
      parts.push(u64(target.entry), u64(file.lastModified));
      if (!reuseTarget) resources.push({ kind: TARGET, object: target });
    }
  }
  return { tag: tags.snapshots, parts, resources, overflow };
}

// Both pickers and handoff declarations carry the same checked descriptor.
// The native picker can subsequently map it to the browser's narrower hints.
export function readFileType(reader) {
  const label = reader.str(), mime = reader.str(), count = reader.u32();
  if (!label || label.length > 128 || /[\x00-\x1f]/.test(label) || encoder.encode(label).length > 128) {
    throw new Error("invalid file type descriptor label");
  }
  const tokens = mime.length <= 128 ? mime.split("/") : [];
  if (tokens.length !== 2 || tokens.some(token => !token || token === "*" || /[^a-z0-9!#$%&'*+.^_`|~-]/.test(token))) {
    throw new Error("invalid file type descriptor MIME type");
  }
  if (count < 1 || count > 32) throw new Error("invalid file type descriptor extension count");
  const extensions = [];
  for (let index = 0; index < count; index += 1) {
    const extension = reader.str();
    if (extension[0] !== "." || extension.length < 2 || extension.length > 32 || /[^a-z0-9_-]/.test(extension.slice(1)) || extensions.includes(extension)) {
      throw new Error("invalid or duplicate file type extension");
    }
    extensions.push(extension);
  }
  return { label, mime, extensions };
}

// Preflight validates framing without retaining any Wasm memory. Actual
// requests own the inline bytes that an async picker or writer will use.
export function decodeFileRequest(kind, payload, handleCount, { preflight = false, maxSaveBytes = LIMIT } = {}) {
  const view = new DataView(payload.buffer, payload.byteOffset, payload.byteLength);
  let at = 0;
  let expected = 0;
  const take = (count) => {
    if (count > payload.length - at) throw new Error("truncated file service request");
    const start = at;
    at += count;
    return start;
  };
  const flag = () => {
    const value = view.getUint8(take(1));
    if (value > 1) throw new Error("invalid file service flag");
    return value === 1;
  };
  const natural = () => view.getBigUint64(take(8), true);
  const text = () => {
    const size = view.getUint32(take(4), true);
    const start = take(size);
    return decoder.decode(payload.subarray(start, start + size));
  };
  const word = () => view.getUint32(take(4), true);
  const types = () => {
    const count = word(), accepted = [], reader = { str: text, u32: word };
    for (let index = 0; index < count; index += 1) accepted.push(readFileType(reader));
    return accepted;
  };
  const contents = () => {
    if (flag()) {
      expected += 1;
      return { start: natural(), length: natural() };
    }
    const length = payload.length - at;
    const start = take(length);
    if (length > maxSaveBytes) return { tooLarge: { count: length, limit: maxSaveBytes } };
    return { bytes: preflight ? null : new Uint8Array(payload.subarray(start)) };
  };
  let request;
  switch (kind) {
    case FILE_OPEN:
      request = { kind, multiple: flag(), writable: flag(), accept: types() };
      break;
    case FILE_REPLACE:
      expected = 1;
      request = {
        kind, overwrite: flag(), entry: natural(), size: natural(),
        modified: view.getBigInt64(take(8), true), contents: contents(),
      };
      if (request.entry === 0n) throw new Error("zero file entry in a replace request");
      break;
    case FILE_SAVE_AS: {
      const name = text();
      if (!name || name === "." || name === ".." || /[\\/\0]/.test(name) || encoder.encode(name).length > 255) {
        throw new Error("save-as requires a nonempty leaf name of at most 255 UTF-8 bytes");
      }
      request = { kind, name, accept: types(), contents: contents() };
      break;
    }
    default:
      throw new Error(`unknown file service ${kind}`);
  }
  if (at !== payload.length || handleCount !== expected) throw new Error("invalid file service request framing");
  return request;
}

function pickerTypes(accept) {
  // Native pickers allow a narrower grammar than FileType. Keep their MIME
  // hint and all native-compatible suffixes. The input fallback can pass
  // all FileType suffixes directly to HTML's accept attribute.
  return accept.map(({ label, mime, extensions }) => ({
    description: label,
    accept: { [mime]: extensions.filter((ext) => /^\.[a-z0-9]{1,15}$/.test(ext)) },
  }));
}

export class FileService {
  constructor({ win, download, targets, maxSaveBytes, maxFileBytes, manualSaveInPlace }) {
    this.win = win;
    this.download = download;
    this.targets = targets;
    this.maxSaveBytes = saveBytesLimit(maxSaveBytes);
    this.maxFileBytes = maxFileBytes;
    this.manualSaveInPlace = manualSaveInPlace;
    this.nextEntry = 1n;
    this.identities = Promise.resolve();
    this.pendingTargets = new Set();
    this.writing = new Map();
    this.active = 0;
    this.picking = false;
    this.closeInput = null;
    this.generation = 0;
  }

  get saveInPlace() {
    return this.manualSaveInPlace ?? (typeof this.win.showOpenFilePicker === "function" && typeof this.win.showSaveFilePicker === "function");
  }

  reset() {
    this.generation += 1;
    this.closeInput?.();
  }

  hasActivation(manual) {
    return manual?.activation ?? (this.win.navigator.userActivation?.isActive === true);
  }

  // Serialize only the identity comparisons. A comparison can await while
  // an answered target moves from pending into the runtime's live map.
  // A write claims its entry in the same turn as the identity decision.
  identify(handle, found) {
    const lookup = async () => {
      for (const target of [...this.targets(), ...this.pendingTargets, ...this.writing.values()]) {
        if (await handle.isSameEntry(target.handle)) return found({ handle, entry: target.entry });
      }
      if (this.nextEntry > 0xffffffffffffffffn) throw new Error("file entry identifiers exhausted");
      const entry = this.nextEntry;
      this.nextEntry += 1n;
      return found({ handle, entry });
    };
    const identified = this.identities.then(lookup);
    this.identities = identified.then(() => {}, () => {});
    return identified;
  }

  // The answer owns its target objects until staged or discarded, so a
  // second picker can already recognize them while an occurrence waits.
  holdAnswer(snapshots, overflow) {
    const answer = encodeSnapshots(snapshots, overflow);
    answer.settled = () => {
      for (const { target } of snapshots) this.pendingTargets.delete(target);
    };
    return answer;
  }

  async snapshots(handles, writable, generation, manual) {
    const snapshots = [];
    try {
      for (const handle of handles) {
        if (generation !== this.generation) throw new Error("file service was reset");
        const file = await handle.getFile();
        let target;
        if (writable === "handoff" || (writable && await this.writePermission(handle, manual) === "granted")) {
          target = await this.identify(handle, (found) => {
            this.pendingTargets.add(found);
            return found;
          });
        }
        snapshots.push({ file, target });
      }
      return snapshots;
    } catch (error) {
      for (const { target } of snapshots) this.pendingTargets.delete(target);
      throw error;
    }
  }

  async handoffSnapshots(handles) {
    if (handles.length > SLOTS) throw new Error("too many file handoffs to stage");
    const generation = this.generation;
    const snapshots = [];
    let unreadable = 0;
    for (const handle of handles) {
      if (generation !== this.generation) break;
      // The browser's launch queue supplies handles. The spec driver may
      // supply read-only snapshots directly, just as a drop does.
      if (typeof handle.getFile !== "function") {
        snapshots.push({ file: handle });
        continue;
      }
      try {
        const [snapshot] = await this.snapshots([handle], "handoff", generation);
        snapshots.push(snapshot);
      } catch {
        unreadable += 1;
      }
    }
    return {
      snapshots,
      unreadable,
      settled: () => {
        for (const { target } of snapshots) this.pendingTargets.delete(target);
      },
    };
  }

  async writePermission(handle, manual) {
    try {
      const status = await handle.queryPermission(permission);
      if (status === "granted" || status === "denied") return status;
      if (!this.hasActivation(manual)) return "noActivation";
      return await handle.requestPermission(permission);
    } catch (error) {
      if (error?.name === "SecurityError" || error?.name === "NotAllowedError") {
        return this.hasActivation(manual) ? "denied" : "noActivation";
      }
      throw error;
    }
  }

  pickInput({ accept, multiple }) {
    const doc = this.win.document;
    const input = doc.createElement("input");
    input.type = "file";
    input.multiple = multiple;
    input.accept = accept.flatMap(({ mime, extensions }) => [mime, ...extensions]).join(",");
    input.hidden = true;
    doc.body.append(input);
    return new Promise((resolve, reject) => {
      const finish = (files, error) => {
        this.closeInput = null;
        input.remove();
        if (error === undefined) resolve(files);
        else reject(error);
      };
      this.closeInput = () => finish(null);
      input.addEventListener("change", () => {
        const files = input.files;
        finish(files.length > SLOTS ? { count: files.length } : { files: Array.from(files) });
      }, { once: true });
      input.addEventListener("cancel", () => finish(null), { once: true });
      try {
        // showPicker reports a blocked dialog synchronously. Older browsers
        // without it provide the same input picker through click().
        if (typeof input.showPicker === "function") input.showPicker();
        else input.click();
      } catch (error) {
        finish(null, error);
      }
    });
  }

  async choose(request, generation, manual) {
    if (!this.hasActivation(manual)) return result("noActivation");
    if (this.picking) return result(request.kind === FILE_OPEN ? "refused" : "busy");
    this.picking = true;
    try {
      if (manual?.selection === null) return result("canceled");
      if (request.kind === FILE_SAVE_AS) {
        const handle = manual === undefined ? await this.win.showSaveFilePicker({
          suggestedName: request.name,
          types: pickerTypes(request.accept),
        }) : manual.selection;
        if (generation !== this.generation) return result("refused");
        return await this.saveSelected(handle, request, generation, manual);
      }
      let snapshots;
      if (this.saveInPlace || manual !== undefined) {
        const handles = manual === undefined ? await this.win.showOpenFilePicker({
          multiple: request.multiple,
          types: pickerTypes(request.accept),
        }) : manual.selection;
        if (handles.length > SLOTS) return tooLarge({ count: handles.length, limit: SLOTS });
        snapshots = await this.snapshots(handles, request.writable && this.saveInPlace, generation, manual);
      } else {
        const picked = await this.pickInput(request);
        if (picked === null) return result("canceled");
        if (picked.count !== undefined) return tooLarge({ count: picked.count, limit: SLOTS });
        snapshots = picked.files.map((file) => ({ file }));
      }
      const targetCount = snapshots.filter(({ target }) => target !== undefined).length;
      return this.holdAnswer(snapshots, ({ files, targets }) => tooLarge({
        count: snapshots.length,
        limit: Math.min(files, snapshots.length - Math.max(0, targetCount - targets)),
      }));
    } catch (error) {
      if (error?.name === "AbortError") return result("canceled");
      if (error?.name === "NotAllowedError" || error?.name === "SecurityError") {
        return result(this.hasActivation(manual) ? "denied" : "noActivation");
      }
      return unavailable(error);
    } finally {
      this.picking = false;
    }
  }

  async saveSelected(handle, request, generation, manual) {
    const target = await this.identify(handle, (found) => {
      if (this.writing.has(found.entry) || manual?.pendingReplaces.has(found.entry)) return null;
      this.writing.set(found.entry, found);
      return found;
    });
    if (target === null) return result("busy");
    try {
      const permitted = await this.writePermission(handle, manual);
      if (permitted !== "granted") return result(permitted === "noActivation" ? "noActivation" : "denied");
      if (generation !== this.generation) return result("refused");
      const before = await handle.getFile();
      const written = await this.write(target, request.source, {
        size: BigInt(before.size), modified: BigInt(before.lastModified),
      }, generation);
      if (written.file === undefined) return written;
      this.pendingTargets.add(target);
      return this.holdAnswer([{ file: written.file, target }]);
    } finally {
      this.writing.delete(target.entry);
    }
  }

  async replace(target, request, generation, manual) {
    if (this.writing.has(target.entry)) return result("busy");
    this.writing.set(target.entry, target);
    try {
      const allowed = await this.writePermission(target.handle, manual);
      if (allowed !== "granted") return result(allowed === "noActivation" ? "noActivation" : "denied");
      if (generation !== this.generation) return result("refused");
      const written = await this.write(target, request.source, request.overwrite ? null : request, generation);
      if (written.file === undefined) return written;
      return encodeSnapshots([{ file: written.file, target, reuseTarget: true }]);
    } finally {
      this.writing.delete(target.entry);
    }
  }

  // Permissions are checked before reading the base. The browser cannot
  // make this comparison atomic with close(), which commits its staging
  // file. The base check and the eventual snapshot can therefore race an
  // external write. A close() failure may have committed.
  async write({ handle }, source, base, generation) {
    let writer;
    try {
      if (base !== null) {
        const file = await handle.getFile();
        if (BigInt(file.size) !== base.size || BigInt(file.lastModified) !== base.modified) return result("changed");
      }
      if (generation !== this.generation) return result("refused");
      writer = await handle.createWritable({ keepExistingData: false });
    } catch (error) {
      return error?.name === "NotFoundError" && base !== null ? result("changed") : unavailable(error);
    }
    try {
      if (source.bytes !== undefined) {
        await writer.write(source.bytes);
      } else {
        // Read and write one chunk at a time. A stale source must be
        // distinguished from a destination error before publication.
        let reader;
        try {
          reader = source.blob.stream().getReader();
          for (;;) {
            let chunk;
            try {
              chunk = await reader.read();
            } catch {
              return result("unreadable");
            }
            if (chunk.done) break;
            if (generation !== this.generation) return result("refused");
            await writer.write(chunk.value);
          }
        } catch (error) {
          return reader === undefined ? result("unreadable") : unavailable(error);
        } finally {
          if (reader !== undefined) {
            try { await reader.cancel(); } catch { /* the original read error is returned */ }
            reader.releaseLock();
          }
        }
      }
      if (generation !== this.generation) return result("refused");
      try {
        await writer.close();
      } catch {
        return result("commitUnknown");
      }
      writer = undefined;
    } catch (error) {
      if (error?.name === "NotAllowedError" || error?.name === "SecurityError") return result("denied");
      return unavailable(error);
    } finally {
      if (writer !== undefined) {
        try { await writer.abort(); } catch { /* keep the original write result */ }
      }
    }
    try {
      return { file: await handle.getFile() };
    } catch {
      return result("snapshotUnavailable");
    }
  }

  async run(request, handles, manual) {
    const generation = this.generation;
    if (this.active >= SLOTS) return result("refused");
    const target = request.kind === FILE_REPLACE ? handles[0] : undefined;
    if (request.kind === FILE_REPLACE && target?.entry !== request.entry) {
      throw new Error("replace names the wrong target entry");
    }
    if (request.kind !== FILE_OPEN) {
      const { bytes, start, length, tooLarge: overflow } = request.contents;
      if (overflow !== undefined) return tooLarge(overflow);
      if (bytes !== undefined) {
        const limit = this.maxSaveBytes;
        if (bytes.length > limit) return tooLarge({ count: bytes.length, limit });
        request = { ...request, source: { bytes } };
      } else {
        const file = handles[request.kind === FILE_REPLACE ? 1 : 0];
        if (length > BigInt(this.maxFileBytes)) return tooLarge({ count: length, limit: this.maxFileBytes });
        if (start > BigInt(file.size) || length > BigInt(file.size) - start) {
          throw new Error("file service range lies outside its handle");
        }
        const blob = start === 0n && length === BigInt(file.size)
          ? file : file.slice(Number(start), Number(start + length), file.type);
        request = { ...request, source: { blob } };
      }
    }

    this.active += 1;
    try {
      if (request.kind === FILE_REPLACE) {
        return await this.replace(target, request, generation, manual);
      }
      if (request.kind === FILE_SAVE_AS && !this.saveInPlace) {
        if (!this.hasActivation(manual)) return result("noActivation");
        const { blob = new Blob([request.source.bytes]) } = request.source;
        this.download({ name: request.name, type: blob.type, blob });
        return result("downloaded");
      }
      return await this.choose(request, generation, manual);
    } catch (error) {
      return unavailable(error);
    } finally {
      this.active -= 1;
    }
  }
}
