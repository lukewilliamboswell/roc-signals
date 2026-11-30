import assert from "node:assert/strict";
import { test } from "node:test";
import {
  decodeFileRequest, FILE_OPEN, FILE_REPLACE, FILE_SAVE_AS, FileService, saveBytesLimit,
} from "../../platform/file-service.mjs";

const encode = (text) => new TextEncoder().encode(text);
const read = (text) => new TextDecoder().decode(text);
const error = (name) => new DOMException(name, name);
const open = (writable = true) => ({ kind: FILE_OPEN, writable, multiple: true, accept: [] });
const saveAs = (contents = { bytes: encode("saved") }) => ({
  kind: FILE_SAVE_AS, name: "test.txt", accept: [], contents,
});

function fixture() {
  const entries = [];
  const selected = [];
  const targets = [];
  const downloads = [];
  const environment = {
    navigator: { userActivation: { isActive: true } },
    showOpenFilePicker: async () => selected.map((entry) => makeHandle(entry)),
    showSaveFilePicker: async () => makeHandle(selected[0]),
  };
  const service = new FileService({
    win: environment,
    targets: () => targets.values(),
    download: (file) => downloads.push(file),
    maxFileBytes: 8,
    maxSaveBytes: 8,
  });
  const add = (name, text) => {
    const entry = {
      name, text, modified: 1, permission: "granted", nextPermission: "denied",
      missing: false, closeFault: false, writes: 0, beforeClose: () => {},
    };
    entries.push(entry);
    selected.push(entry);
    return entry;
  };
  const accept = (answer) => {
    const [file, target] = answer.resources;
    if (target !== undefined) targets.push(target.object);
    answer.settled?.();
    return { file: file.object, target: target?.object };
  };
  return { environment, service, add, accept, selected, targets, downloads };
}

function makeHandle(entry) {
  return {
    entry,
    isSameEntry: async (other) => other.entry === entry,
    queryPermission: async () => entry.permission,
    requestPermission: async () => entry.nextPermission,
    getFile: async () => {
      if (entry.missing) throw error("NotFoundError");
      return new File([entry.text], entry.name, { type: "text/plain", lastModified: entry.modified });
    },
    createWritable: async () => {
      const chunks = [];
      return {
        write: async (part) => { chunks.push(part.slice()); },
        close: async () => {
          await entry.beforeClose();
          entry.text = await new Blob(chunks).text();
          entry.modified += 1;
          entry.writes += 1;
          if (entry.closeFault) throw new Error("close failed after committing");
        },
        abort: async () => { chunks.length = 0; },
      };
    },
  };
}

function replace(file, target, text, overwrite = false) {
  return {
    kind: FILE_REPLACE,
    entry: target.entry,
    size: BigInt(file.size),
    modified: BigInt(file.lastModified),
    overwrite,
    contents: { bytes: encode(text) },
  };
}

test("open downgrades denied write permission and retains MIME hints for long and punctuated suffixes", async () => {
  const { service, environment, add } = fixture();
  const entry = add("test.txt", "open");
  entry.permission = "prompt";
  let picker;
  const show = environment.showOpenFilePicker;
  environment.showOpenFilePicker = (options) => { picker = options; return show(); };
  const answer = await service.run({
    ...open(),
    accept: [{ label: "Text", mime: "text/plain", extensions: [".txt", ".long_long_suffix", ".1234567890123456"] }],
  }, []);
  assert.deepEqual(picker.types, [{ description: "Text", accept: { "text/plain": [".txt"] } }]);
  assert.equal(answer.tag, 0);
  assert.deepEqual(answer.resources.map((resource) => resource.kind), [1]);
  assert.equal(await answer.resources[0].object.text(), "open");
  answer.settled();
});

test("open stages all selected files and fails as a unit if either heap is short", async () => {
  const { service, add } = fixture();
  add("same.txt", "read");
  add("other.txt", "read");
  const answer = await service.run(open(), []);
  assert.deepEqual(answer.resources.map((resource) => resource.kind), [1, 4, 1, 4]);
  const overflow = answer.overflow({ files: 2, targets: 1 });
  assert.equal(overflow.tag, 7);
  assert.equal(new DataView(overflow.parts[0].buffer).getBigUint64(0, true), 2n);
  assert.equal(new DataView(overflow.parts[1].buffer).getBigUint64(0, true), 1n);
  answer.settled();
  assert.equal(service.pendingTargets.size, 0);
});

test("two snapshots of the same entry agree while one answer waits to be staged", async () => {
  const { service, add, accept } = fixture();
  add("same.txt", "base");
  const first = await service.run(open(), []);
  const second = await service.run(open(), []);
  const a = accept(first), b = accept(second);
  assert.equal(a.target.entry, b.target.entry);
  assert.notEqual(a.target.handle, b.target.handle);
});

test("replace checks permission before conflict and refreshes the same target after explicit overwrite", async () => {
  const { service, add, accept, environment } = fixture();
  const entry = add("test.txt", "base");
  const { file, target } = accept(await service.run(open(), []));
  entry.text = "changed by another app";
  entry.modified += 1;
  entry.permission = "denied";
  const request = replace(file, target, "ours");
  assert.equal((await service.run(request, [target])).tag, 5);
  entry.permission = "prompt";
  environment.navigator.userActivation.isActive = false;
  assert.equal((await service.run(request, [target])).tag, 6);
  entry.permission = "granted";
  assert.equal((await service.run(request, [target])).tag, 3);
  assert.equal(entry.text, "changed by another app");
  const answer = await service.run({ ...request, overwrite: true }, [target]);
  assert.equal(answer.tag, 0);
  assert.deepEqual(answer.resources.map((resource) => resource.kind), [1]);
  assert.equal(await answer.resources[0].object.text(), "ours");
  assert.equal(await file.text(), "base");
});

test("concurrent save as and replace share the same entry lock", async () => {
  const { service, add, accept } = fixture();
  const entry = add("test.txt", "base");
  const { file, target } = accept(await service.run(open(), []));
  let entered, leave;
  const closing = new Promise((resolve) => { entered = resolve; });
  entry.beforeClose = () => new Promise((resolve) => { leave = resolve; entered(); });
  const running = service.run(replace(file, target, "replace"), [target]);
  await closing;
  assert.equal((await service.run(saveAs(), [])).tag, 4);
  assert.equal((await service.run(replace(file, target, "later"), [target])).tag, 4);
  leave();
  assert.equal((await running).tag, 0);
  assert.equal(entry.writes, 1);
  assert.equal(entry.text, "replace");
});

test("close failure and post-commit handle exhaustion produce separate uncertain answers", async () => {
  const { service, add, accept } = fixture();
  const entry = add("test.txt", "base");
  const { file, target } = accept(await service.run(open(), []));
  entry.closeFault = true;
  assert.equal((await service.run(replace(file, target, "first"), [target])).tag, 9);
  assert.equal(entry.text, "first");
  entry.closeFault = false;
  const answer = await service.run(replace(file, target, "second", true), [target]);
  assert.equal(answer.overflow({ files: 0, targets: 0 }).tag, 10);
  assert.equal(entry.text, "second");
});

test("copy streams a bounded byte range and an unreadable source leaves the destination intact", async () => {
  const { service, add, accept } = fixture();
  const entry = add("test.txt", "base");
  const { file, target } = accept(await service.run(open(), []));
  const request = {
    ...replace(file, target, "unused"),
    contents: { start: 1n, length: 2n },
  };
  const blob = new Blob(["copy"]);
  const success = await service.run(request, [target, blob]);
  assert.equal(success.tag, 0);
  assert.equal(entry.text, "op");
  const unreadable = {
    size: 2, type: "",
    stream: () => new ReadableStream({ start: (controller) => controller.error(new Error("unreadable")) }),
  };
  const failed = await service.run({
    ...request, overwrite: true, contents: { start: 0n, length: 2n },
  }, [target, unreadable]);
  assert.equal(failed.tag, 11);
  assert.equal(entry.text, "op");
});

test("save as falls back to a download and enforces size before offering a picker", async () => {
  const { service, environment, downloads } = fixture();
  delete environment.showSaveFilePicker;
  const declined = await service.run(saveAs({ bytes: encode("oversized") }), []);
  assert.equal(declined.tag, 7);
  assert.deepEqual(downloads, []);
  const answer = await service.run(saveAs(), []);
  assert.equal(answer.tag, 2);
  assert.equal(downloads[0].name, "test.txt");
  assert.equal(await downloads[0].blob.text(), "saved");
  assert.throws(() => saveBytesLimit(67108865));
});

test("handoffs report failed reads and release pending targets when settled", async () => {
  const { service, add } = fixture();
  const granted = add("open.txt", "base");
  const missing = add("missing.txt", "gone");
  missing.missing = true;
  const answer = await service.handoffSnapshots([
    makeHandle(granted), makeHandle(missing), new File(["test"], "drop.txt"),
  ]);
  assert.equal(answer.unreadable, 1);
  assert.equal(service.pendingTargets.size, 1);
  assert.deepEqual(answer.snapshots.map(({ file, target }) => [file.name, target !== undefined]), [
    ["open.txt", true], ["drop.txt", false],
  ]);
  answer.settled();
  assert.equal(service.pendingTargets.size, 0);
});

test("file request decoding refuses truncated, trailing and wrong-count records", () => {
  const bytes = Uint8Array.of(1, 1, 0, 0, 0, 0);
  assert.deepEqual(decodeFileRequest(FILE_OPEN, bytes, 0), open());
  assert.throws(() => decodeFileRequest(FILE_OPEN, bytes.slice(0, 5), 0));
  assert.throws(() => decodeFileRequest(FILE_OPEN, Uint8Array.of(...bytes, 0), 0));
  assert.throws(() => decodeFileRequest(FILE_OPEN, bytes, 1));

  const save = Uint8Array.of(1, 0, 0, 0, 120, 0, 0, 0, 0, 0, 121);
  const request = decodeFileRequest(FILE_SAVE_AS, save, 0);
  assert.equal(request.name, "x");
  assert.equal(read(request.contents.bytes), "y");
  assert.deepEqual(decodeFileRequest(FILE_SAVE_AS, save, 0, { preflight: true }).contents, { bytes: null });
  assert.deepEqual(decodeFileRequest(FILE_SAVE_AS, save, 0, { maxSaveBytes: 0 }).contents, { tooLarge: { count: 1, limit: 0 } });
  save.fill(0);
  assert.equal(read(request.contents.bytes), "y");
});

test("file request descriptors use the complete checked grammar", () => {
  const word = (n) => [n, 0, 0, 0];
  const text = (value) => [...word(encode(value).length), ...encode(value)];
  const record = (label, mime, extensions) => Uint8Array.of(1, 1, ...word(1), ...text(label), ...text(mime), ...word(extensions.length), ...extensions.flatMap(text));
  const valid = [".ext_1", `.${"a".repeat(31)}`];
  assert.deepEqual(decodeFileRequest(FILE_OPEN, record("Données", "application/vnd.example+x", valid), 0).accept[0].extensions, valid);
  assert.throws(() => decodeFileRequest(FILE_OPEN, record("bad\nlabel", "text/plain", valid), 0), /descriptor/);
  assert.throws(() => decodeFileRequest(FILE_OPEN, record("a", "text/*", valid), 0), /descriptor/);
  assert.throws(() => decodeFileRequest(FILE_OPEN, record("a", "text/plain\n", valid), 0), /descriptor/);
  assert.throws(() => decodeFileRequest(FILE_OPEN, record("a", "text/plain", [".bad\n"]), 0), /extension/);
  assert.throws(() => decodeFileRequest(FILE_OPEN, record("a", "text/plain", [".same", ".same"]), 0), /extension/);
});
