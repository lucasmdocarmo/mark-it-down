import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { checked, type Editor } from "../src/bridge.ts";

const sample = JSON.parse(readFileSync(new URL("../../Fixtures/view-state.json", import.meta.url), "utf8"));
const search = { do: "search", search: 2, move: "here", query: { text: "a", matchCase: true, wholeWord: false, regexp: false } };
const request = { id: "d1", text: "a\nb", kind: "markdown", view: sample, base: "" };
const words = {
  labels: ["a"], cites: [{ key: "k", title: "", author: "", year: "" }], files: ["b.tex"], macros: { "\\R": "x" },
  commands: ["R"], environments: [],
};

/** An editor that writes down every call that gets through the checks. */
function recorder() {
  const calls: unknown[][] = [];
  const editor = new Proxy({}, {
    get: (_, name) => (...args: unknown[]) => { calls.push([name, ...args]); return `answer to ${String(name)}`; },
  }) as Editor;
  return { api: checked(editor) as unknown as Record<string, (...args: unknown[]) => unknown>, calls };
}

test("well-formed calls reach the editor, and its answers come back", () => {
  const { api, calls } = recorder();
  const wellFormed: [string, ...unknown[]][] = [
    ["open", request], ["show", "d1"], ["show", null], ["setMode", "d1", "contents"], ["setReadOnly", "d1", true], ["reload", "d1", "x", 3],
    ["flush", "d1"], ["text", "d1"], ["view", "d1"], ["command", "undo", undefined], ["close", "d1"],
    ["find", "d1", search], ["find", "d1", { do: "step", search: 2, forward: false }],
    ["find", "d1", { do: "replace", search: 2, with: "", all: true }], ["find", "d1", { do: "selection" }],
    ["find", "d1", { do: "close" }], ["reveal", "d1", 0], ["setProject", "d1", words],
  ];
  for (const [name, ...args] of wellFormed) assert.equal(api[name](...args), `answer to ${name}`);
  assert.deepEqual(calls, wellFormed);
});

test("malformed calls are refused before they reach the editor", () => {
  const { api, calls } = recorder();
  const malformed: [string, ...unknown[]][] = [
    ["open"], ["open", null], ["open", { ...request, id: 1 }], ["open", { ...request, id: "" }],
    ["open", { ...request, text: undefined }], ["open", { ...request, kind: null }], ["open", { ...request, base: 0 }],
    // The app sends "\n" only; anything else would make its offsets and ours differ.
    ["open", { ...request, text: "a\r\nb" }], ["open", { ...request, text: "a\ud83d" }],
    ["open", { ...request, extra: 1 }],
    ["open", { ...request, view: null }], ["open", { ...request, view: { ...sample, mode: "both" } }],
    ["open", { ...request, view: { ...sample, anchor: -1 } }], ["open", { ...request, view: { ...sample, head: 1.5 } }],
    ["open", { ...request, view: { ...sample, topLine: "2" } }], ["open", { ...request, view: { ...sample, topOffset: NaN } }],
    ["open", { ...request, view: { ...sample, readOnly: 1 } }], ["open", { ...request, view: { ...sample, extra: 1 } }],
    ["show"], ["show", 1], ["close", null], ["setMode", "d1", "both"], ["setMode", "d1"],
    ["setReadOnly", "d1"], ["setReadOnly", "d1", 1], ["setReadOnly", "d1", "true"], ["setReadOnly", "", true],
    ["reload", "d1", "x"], ["reload", "d1", "x", -1], ["reload", "d1", "a\rb", 1], ["reload", "d1", null, 1],
    ["flush"], ["text", 7], ["view", {}], ["command"], ["command", 3],
    ["find", "d1"], ["find", "d1", {}], ["find", "", search], ["find", "d1", { do: "constructor" }],
    ["find", "d1", { ...search, search: 0 }], ["find", "d1", { ...search, extra: 1 }], ["find", "d1", { ...search, move: true }],
    ["find", "d1", { ...search, query: { ...search.query, text: "a\r" } }],
    ["find", "d1", { ...search, query: { ...search.query, text: "\ud83d" } }],
    ["find", "d1", { ...search, query: { ...search.query, regexp: null } }],
    ["find", "d1", { do: "replace", search: 2, with: "a\r\n", all: true }], ["find", "d1", { do: "step", search: 2 }],
    ["find", "d1", { do: "close", search: 2 }], ["reveal", "d1"], ["reveal", "d1", -1],
    ["setProject", "d1"], ["setProject", "d1", { ...words, extra: 1 }], ["setProject", "d1", { ...words, labels: [1] }],
    ["setProject", "d1", { ...words, cites: [{ key: "k" }] }], ["setProject", "d1", { ...words, macros: { R: "x" } }],
    ["setProject", "d1", { ...words, macros: [] }], ["setProject", "d1", { ...words, files: "b.tex" }],
  ];
  for (const [name, ...args] of malformed) {
    assert.throws(() => api[name](...args), TypeError, `${name} ${JSON.stringify(args)}`);
  }
  assert.deepEqual(calls, []);
});
