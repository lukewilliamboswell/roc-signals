// Installed before mount by the Chrome spec driver. It supplies the browser
// file objects at manual picker boundaries. FileService still runs the
// ordinary permission, identity, streaming and publication code.
export function installSpecFiles(fixtures) {
  const entries = new Map(fixtures.map(([name, spec]) => [name, {
    name, type: spec.type,
    blob: new Blob([spec.bytes === undefined ? spec.text.repeat(spec.count) : Uint8Array.from(spec.bytes)], { type: spec.type }),
    modified: spec.modified ?? 1, permission: spec.permission ?? (spec.writable ? "granted" : "read-only"),
  }]));
  const changed = new Set();
  const saved = [];
  const need = (name) => {
    const entry = entries.get(name);
    if (entry === undefined) throw new Error(`there is no file named ${JSON.stringify(name)}`);
    return entry;
  };

  function fileHandle(entry, openForSave = false) {
    const held = {
      entry,
      isSameEntry: async (other) => entry.name === other.entry.name,
      queryPermission: async () => {
        if (entry.permission === "read-only") return openForSave ? "granted" : "denied";
        return entry.permission;
      },
      requestPermission: async () => "denied",
      getFile: async () => {
        const revision = entry.modified;
        const file = new File([entry.blob], entry.name, { type: entry.type, lastModified: revision });
        const guard = () => {
          if (entry.modified !== revision) throw new DOMException("the file changed", "NotReadableError");
        };
        const watch = (blob) => {
          const { arrayBuffer, stream, slice, text } = blob;
          Object.assign(blob, {
            arrayBuffer() { guard(); return arrayBuffer.call(this); },
            stream() { guard(); return stream.call(this); },
            slice(...args) { return watch(slice.apply(this, args)); },
            text() { guard(); return text.call(this); },
          });
          return blob;
        };
        return watch(file);
      },
      createWritable: async () => {
        const chunks = [];
        return {
          write: async (bytes) => { chunks.push(bytes.slice()); },
          close: async () => {
            entry.blob = new Blob(chunks, { type: entry.type });
            entry.modified += 1;
            entry.permission = "granted";
            entries.set(entry.name, entry);
            changed.add(entry.name);
            saved.push({ name: entry.name, blob: entry.blob });
          },
          abort: async () => { chunks.length = 0; },
        };
      },
    };
    return held;
  }

  window.__specFiles = {
    open: (names) => names.map((name) => fileHandle(need(name))),
    save: (name) => fileHandle(entries.get(name) ?? {
      name, type: "", blob: new Blob([]), modified: 0, permission: "granted",
    }, true),
    change: (name, text) => {
      const entry = need(name);
      entry.blob = new Blob([text], { type: entry.type });
      entry.modified += 1;
      changed.add(name);
    },
    permission: (name, permission) => { need(name).permission = permission; changed.add(name); },
    updates: async () => {
      const updates = [];
      for (const name of changed) {
        const { type, modified, permission, blob } = need(name);
        updates.push([name, { type, modified, permission, bytes: [...new Uint8Array(await blob.arrayBuffer())] }]);
      }
      changed.clear();
      return updates;
    },
    contents: (name) => need(name).blob.text(),
    saved: async (index) => {
      const entry = saved[index - 1];
      if (entry === undefined) return null;
      return { name: entry.name, text: await entry.blob.text() };
    },
  };
}
