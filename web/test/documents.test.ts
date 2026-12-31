import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { insertNewlineKeepIndent, redo, undo } from "@codemirror/commands";
import { indentUnit } from "@codemirror/language";
import { Transaction, type TransactionSpec } from "@codemirror/state";
import { EditorView } from "@codemirror/view";
import type { PageMessage, TextEdit, ViewState } from "../src/bridge.ts";
import { type Doc, Documents } from "../src/editor/documents.ts";
import { countWords } from "../src/editor/words.ts";

const start: ViewState = { mode: "contents", anchor: 0, head: 0, topLine: 0, topOffset: 0, readOnly: false };

/** Documents without an `EditorView`, and what a mirror of them holds that knows only the messages. */
class Page {
  readonly messages: PageMessage[] = [];
  readonly docs = new Documents((message) => this.messages.push(message));
  readonly mirrors = new Map<string, { text: string; version: number }>();

  open(id: string, text: string, view: Partial<ViewState> = {}): Doc {
    this.mirrors.set(id, { text, version: 0 });
    return this.docs.open({ id, text, kind: "text", base: "", view: { ...start, ...view } });
  }

  dispatch(doc: Doc, spec: TransactionSpec) {
    this.docs.record(doc, [doc.state.update(spec)]);
  }

  run(doc: Doc, command: typeof undo): boolean {
    return command({ state: doc.state, dispatch: (tr) => this.docs.record(doc, [tr]) });
  }

  reload(doc: Doc, text: string, version = doc.version): number | null {
    const transactions = this.docs.reloading(doc, text, version);
    if (!transactions) return null;
    this.mirror(doc);
    this.docs.record(doc, transactions);
    this.mirrors.set(doc.id, { text, version: doc.version });
    return doc.version;
  }

  /** Applies the messages so far as the app would, checking what `TextBuffer.apply` checks. */
  mirror(doc: Doc) {
    const mirror = this.mirrors.get(doc.id)!;
    for (const message of this.messages.splice(0)) {
      if (message.type !== "edit" || message.id !== doc.id) continue;
      assert.equal(message.version, mirror.version + 1, "versions rise by one");
      mirror.version = message.version;
      mirror.text = apply(mirror.text, message.edits);
      assert.equal(message.length, mirror.text.length, "length");
    }
    return mirror;
  }
}

function apply(text: string, edits: TextEdit[]): string {
  const splitsPair = (at: number) => /[\ud800-\udbff]/.test(text[at - 1] ?? "") && /[\udc00-\udfff]/.test(text[at] ?? "");
  let result = "", end = 0;
  for (const { from, to, insert } of edits) {
    assert.ok(from >= end && to >= from && to <= text.length, "sorted, apart and inside the text");
    assert.ok(!splitsPair(from) && !splitsPair(to), "splits a surrogate pair");
    assert.ok(!insert.includes("\r") && insert.isWellFormed(), "insert");
    result += text.slice(end, from) + insert;
    end = to;
  }
  return result + text.slice(end);
}

const edits = (page: Page) => page.messages.flatMap((message) => (message.type === "edit" ? [message] : []));

test("one transaction with two changes is one edit message in old-text offsets", () => {
  const page = new Page(), doc = page.open("d1", "one two three");
  page.dispatch(doc, { changes: [{ from: 0, to: 3, insert: "1" }, { from: 8, insert: "and\r\n" }] });
  page.dispatch(doc, { changes: { from: 0, insert: "x" } });
  assert.deepEqual(page.messages, [
    { type: "edit", id: "d1", version: 1, length: 15, edits: [{ from: 0, to: 3, insert: "1" }, { from: 8, to: 8, insert: "and\n" }] },
    { type: "edit", id: "d1", version: 2, length: 16, edits: [{ from: 0, to: 0, insert: "x" }] },
  ]);
});

test("a change of selection alone sends no edit", () => {
  const page = new Page(), doc = page.open("d1", "abc");
  page.dispatch(doc, { selection: { anchor: 2 } });
  assert.deepEqual(page.messages, []);
  assert.equal(doc.version, 0);
});

// CodeMirror joins changes that touch into one, so the app never sees two edits at one place.
test("two adjacent changes arrive as a single edit", () => {
  const page = new Page(), doc = page.open("d1", "abcdef");
  page.dispatch(doc, { changes: [{ from: 1, to: 3, insert: "X" }, { from: 3, to: 4, insert: "Y" }] });
  page.dispatch(doc, { changes: [{ from: 2, insert: "1" }, { from: 2, insert: "2" }] });
  assert.deepEqual(edits(page).map((message) => message.edits), [
    [{ from: 1, to: 4, insert: "XY" }],
    [{ from: 2, to: 2, insert: "12" }],
  ]);
});

test("each document keeps its own undo history and versions", () => {
  const page = new Page(), one = page.open("d1", "one"), two = page.open("d2", "two");
  page.dispatch(one, { changes: { from: 3, insert: "!" } });
  page.dispatch(two, { changes: { from: 3, insert: "?" } });
  page.dispatch(two, { changes: { from: 0, to: 1 }, userEvent: "delete" });
  assert.ok(page.run(one, undo));
  assert.ok(!page.run(one, undo));
  assert.equal(one.state.doc.toString(), "one");
  assert.equal(two.state.doc.toString(), "wo?");
  assert.deepEqual([one.version, two.version], [2, 2]);
  assert.ok(page.run(one, redo));
  assert.equal(one.state.doc.toString(), "one!");
});

test("ids: unknown, taken and closed ones are refused", () => {
  const page = new Page();
  page.open("d1", "");
  assert.throws(() => page.docs.get("d2"), /d2/);
  assert.throws(() => page.open("d1", ""), /d1/);
  page.docs.close("d1");
  assert.throws(() => page.docs.get("d1"), /d1/);
  assert.throws(() => page.docs.close("d1"), /d1/);
});

test("a reload sends one small change, no edit, and is not an undo step", () => {
  const page = new Page(), lines = Array.from({ length: 100 }, (_, i) => `line ${i}`);
  const doc = page.open("d1", lines.join("\n"), { anchor: 700, head: 700, topLine: 90, topOffset: 0.5 });
  page.dispatch(doc, { changes: { from: 0, insert: "typed " } });
  page.messages.length = 0;
  const cursorLine = doc.state.doc.lineAt(doc.state.selection.main.head).text;

  const text = doc.state.doc.toString().replace("line 5\n", "line 5 is five\nand more\n");
  const [{ changes }] = page.docs.reloading(doc, text, 1)!;
  const changed: number[][] = [];
  changes.iterChanges((from, to, _, __, insert) => changed.push([to - from, insert.length]));
  assert.deepEqual(changed, [[0, " is five\nand more".length]]);

  assert.equal(page.reload(doc, text), 2);
  assert.equal(doc.state.doc.toString(), text);
  assert.deepEqual(page.messages, []);
  assert.equal(doc.state.doc.lineAt(doc.state.selection.main.head).text, cursorLine);
  assert.deepEqual([doc.place.topLine, doc.place.topOffset], [91, 0.5]);

  assert.ok(page.run(doc, undo));
  assert.equal(doc.state.doc.toString(), text.replace("typed ", ""));
  assert.ok(!page.run(doc, undo));
});

test("a reload is refused when the page has moved on, and counts even when nothing differs", () => {
  const page = new Page(), doc = page.open("d1", "abc");
  page.dispatch(doc, { changes: { from: 3, insert: "d" } });
  assert.equal(page.reload(doc, "from disk", 0), null);
  assert.equal(doc.state.doc.toString(), "abcd");
  assert.equal(doc.version, 1);
  assert.equal(page.reload(doc, "abcd", 1), 2);
  assert.equal(doc.version, 2);
});

test("a reload between emoji that share half a pair changes whole characters", () => {
  const page = new Page(), doc = page.open("d1", "a😀b");
  const changed: unknown[] = [];
  page.docs.reloading(doc, "a😁b", 0)![0].changes
    .iterChanges((from, to, _, __, insert) => changed.push([from, to, insert.toString()]));
  assert.deepEqual(changed, [[1, 3, "😁"]]);
});

test("changes that split a surrogate pair are widened to all of it, in undo and redo too", () => {
  const page = new Page(), doc = page.open("d1", "a😀b");
  // What reading the page's own DOM gives: the shortest difference, here the second half only.
  page.dispatch(doc, { changes: { from: 2, to: 3, insert: "\ude01" } });
  page.run(doc, undo);
  page.run(doc, redo);
  assert.deepEqual(edits(page).map((message) => message.edits), [
    [{ from: 1, to: 3, insert: "😁" }], [{ from: 1, to: 3, insert: "😀" }], [{ from: 1, to: 3, insert: "😁" }],
  ]);
  // The first half of one and the second half of the other make one new character.
  const pair = page.open("d2", "😀-😁");
  page.messages.length = 0;
  page.dispatch(pair, { changes: { from: 1, to: 4 } });
  assert.deepEqual(edits(page)[0].edits, [{ from: 0, to: 5, insert: "😁" }]);
});

test("a reload that only inserts keeps undo and redo", () => {
  const page = new Page(), doc = page.open("d1", "one two three");
  page.dispatch(doc, { changes: { from: 4, to: 8 } });
  assert.notEqual(page.reload(doc, "zero one three"), null);
  assert.ok(page.run(doc, undo));
  assert.equal(doc.state.doc.toString(), "zero one two three");
  assert.notEqual(page.reload(doc, "zero one two three four"), null);
  assert.ok(page.run(doc, redo));
  assert.equal(doc.state.doc.toString(), "zero one three four");
  assert.equal(page.mirror(doc).text, "zero one three four");
});

// Its steps would no longer know where their text belongs.
test("a reload that takes away any old text drops undo and redo", () => {
  for (const [name, disk] of [["replaces", "One  threE"], ["removes", "one three"]]) {
    const page = new Page(), doc = page.open("d1", "one two three");
    page.dispatch(doc, { changes: { from: 0, insert: "x" } });
    page.run(doc, undo);
    page.dispatch(doc, { changes: { from: 4, to: 7 } });
    assert.notEqual(page.reload(doc, disk), null);
    assert.ok(!page.run(doc, undo), `${name}: undo`);
    assert.equal(doc.state.doc.toString(), disk);

    page.dispatch(doc, { changes: { from: 0, insert: "new " } });
    assert.ok(page.run(doc, undo), `${name}: later steps can be undone`);
    assert.equal(doc.state.doc.toString(), disk);
    assert.notEqual(page.reload(doc, disk.slice(1)), null);
    assert.ok(!page.run(doc, redo), `${name}: redo`);
    assert.equal(page.mirror(doc).text, disk.slice(1));
  }
});

test("typing before and after a reload is two undo steps", () => {
  const page = new Page(), doc = page.open("d1", "");
  const type = (from: number, insert: string) => page.dispatch(doc, { changes: { from, insert }, userEvent: "input.type" });
  type(0, "a");
  type(1, "b");
  page.reload(doc, "ab\nfrom disk");
  type(2, "c");
  page.run(doc, undo);
  assert.equal(doc.state.doc.toString(), "ab\nfrom disk");
  page.run(doc, undo);
  assert.equal(doc.state.doc.toString(), "\nfrom disk");
});

test("an undo step moved by a reload cannot leave half a character", () => {
  // Two changes that meet inside the emoji, and then a reload that puts text at that place.
  const page = new Page(), doc = page.open("d1", "a😀b");
  page.dispatch(doc, { changes: [{ from: 1, to: 2, insert: "x" }, { from: 2, to: 3 }] });
  page.reload(doc, "axNEWb");
  page.run(doc, undo);
  assert.equal(doc.state.doc.toString(), "a😀NEWb");
});

test("a document becomes read-only and back, with its text, undo and place", () => {
  const page = new Page(), doc = page.open("d1", "abc", { anchor: 1, head: 2 });
  const setReadOnly = (on: boolean) => page.dispatch(doc, page.docs.settingReadOnly(on));
  page.dispatch(doc, { changes: { from: 3, insert: "d" } });
  setReadOnly(true);
  assert.deepEqual(page.docs.view(doc), { ...start, anchor: 1, head: 2, readOnly: true });
  page.dispatch(doc, { changes: { from: 0, insert: "x" } });
  page.run(doc, insertNewlineKeepIndent);
  page.run(doc, undo);
  assert.equal(doc.state.doc.toString(), "abcd");
  setReadOnly(false);
  assert.equal(page.docs.view(doc).readOnly, false);
  assert.ok(page.run(doc, undo));
  assert.equal(page.mirror(doc).text, "abc");
  assert.equal(doc.version, 2);
});

test("half a character is never typed or pasted into the text", () => {
  const page = new Page(), doc = page.open("d1", "ab");
  page.dispatch(doc, { changes: { from: 1, insert: "\ud83dx\ude00😀\ud83d" }, selection: { anchor: 7 } });
  assert.equal(doc.state.doc.toString(), "ax😀b");
  assert.equal(doc.state.selection.main.head, 4);
  page.dispatch(doc, { changes: [{ from: 0, insert: "\ud83d" }, { from: 5, insert: "\ude00" }] });
  assert.equal(page.mirror(doc).text, "ax😀b");

  const repaired = doc.state.update({
    changes: { from: 0, insert: "\ud83d" }, userEvent: "input.paste", scrollIntoView: true,
    annotations: Transaction.addToHistory.of(false),
  });
  assert.ok(repaired.isUserEvent("input.paste") && repaired.scrollIntoView, "the rest of the transaction stays");
  assert.equal(repaired.annotation(Transaction.addToHistory), false);
});

test("line ends typed or pasted in any form become \\n", () => {
  const page = new Page(), doc = page.open("d1", "");
  page.dispatch(doc, doc.state.replaceSelection("a\r\nb\rc\n"));
  assert.equal(page.mirror(doc).text, "a\nb\nc\n");
});

test("the view state goes in and out under the names the app uses", () => {
  const sample = JSON.parse(readFileSync(new URL("../../Fixtures/view-state.json", import.meta.url), "utf8"));
  const page = new Page();
  assert.deepEqual(page.docs.view(page.open("d1", "zero\none\ntwo two\n", sample)), sample);
});

test("a view state beyond the text is limited to it", () => {
  const page = new Page();
  const doc = page.open("d1", "ab\n😀", { anchor: 4, head: 900, topLine: 70, topOffset: 3 });
  const { anchor, head, topLine, topOffset } = page.docs.view(doc);
  // Offset 4 is inside the emoji, where a cursor cannot be.
  assert.deepEqual([anchor, head, topLine, topOffset], [3, 5, 1, 1]);
});

// Not every CodeMirror command asks whether the document is read-only; the one behind Return does not.
test("a read-only document takes no change from anyone, but does take a reload", () => {
  const page = new Page(), doc = page.open("d1", "abc", { readOnly: true });
  assert.ok(doc.state.readOnly);
  page.dispatch(doc, { changes: { from: 0, insert: "x" }, userEvent: "input" });
  page.run(doc, insertNewlineKeepIndent);
  assert.equal(doc.state.doc.toString(), "abc");
  assert.deepEqual(page.messages, []);
  assert.equal(page.reload(doc, "abcd"), 1);
  assert.ok(!page.run(doc, undo));
});

test("a line over 50,000 characters turns wrapping off, whether opened, pasted or grown", () => {
  const wraps = (doc: Doc) => doc.state.facet(EditorView.contentAttributes).some((attributes) =>
    typeof attributes === "object" && attributes.class === "cm-lineWrapping");
  const page = new Page(), limit = "x".repeat(50_000);
  assert.ok(wraps(page.open("many", `${limit}\n${limit}`)));
  assert.ok(!wraps(page.open("long", `a\n${limit}x\nb`)));

  const pasted = page.open("pasted", "a\n\nb");
  page.dispatch(pasted, { changes: { from: 2, insert: `\n${limit}\n` } });
  assert.ok(wraps(pasted));
  page.dispatch(pasted, { changes: { from: 9, insert: "y" } });
  assert.ok(!wraps(pasted));
});

test("Tab inserts what the file is indented with, else a tab", () => {
  const page = new Page();
  const unit = (id: string, text: string) => page.open(id, text).state.facet(indentUnit);
  assert.equal(unit("none", "a\nb"), "\t");
  assert.equal(unit("tabs", "a\n\tb\n\t\tc\n  d"), "\t");
  assert.equal(unit("two", "a:\n    deep: 1\n  b: 1\n  c: 2"), "  ");
  assert.equal(unit("four", "def f():\n    a\n        b"), "    ");
  // The space before the star of a block comment is no indentation.
  assert.equal(unit("comment", "/*\n * a\n */\n{\n    b\n}"), "    ");
});

test("words are counted in any script, across the pieces a long text is counted in", () => {
  const count = (text: string) => {
    const doc = new Page().open("d", text).state.doc;
    let words = 0;
    for (const piece of countWords(doc)) words += piece;
    return words;
  };
  assert.equal(count(""), 0);
  assert.equal(count("# It's 3.14 — not *four*!\n\n- - -\n"), 4);
  assert.equal(count("مرحبا بالعالم"), 2);
  assert.equal(count("吾輩は猫である。"), [...new Intl.Segmenter("ja", { granularity: "word" }).segment("吾輩は猫である。")]
    .filter((part) => part.isWordLike).length);
  assert.equal(count("👩‍💻 😀"), 0);
  assert.equal(count("word ".repeat(50_000)), 50_000);
  assert.equal(count("some words\n".repeat(50_000)), 100_000);
});

function mulberry(seed: number) {
  return () => {
    seed = (seed + 0x6d2b79f5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

// The app saves its mirror, so the mirror has to equal the page's text whatever happens.
test("the mirror equals the page after many random changes, undos, redos and reloads", () => {
  const seeds = process.env.SEED ? [Number(process.env.SEED)] : [1, 2, 3, 4, Date.now() % 1_000_000];
  const steps = Number(process.env.STEPS ?? 300);
  for (const seed of seeds) {
    const random = mulberry(seed), below = (n: number) => Math.floor(random() * n);
    // These emoji share their first or their second half with another one; the last entries are halves.
    const inserts = ["", "", "x", "\n", "\r\n", "é\r", "😀", "😁", "🈁", "👩‍💻", "\ud83d", "\ude00", "\ude01"];
    const insert = () => Array.from({ length: below(3) }, () => inserts[below(inserts.length)]).join("");
    const page = new Page();
    const doc = page.open("d1", "one\ntwo 😀😁\n\n👩‍💻 three\n");
    for (let step = 0; step < steps; step++) {
      const kind = below(10), text = doc.state.doc.toString();
      if (kind < 6) {
        const changes = [];
        // Offsets may fall inside a pair, and changes may touch.
        for (let at = below(text.length + 1), n = 1 + below(3); n > 0 && at <= text.length; n--) {
          const to = Math.min(text.length, at + below(4));
          changes.push({ from: at, to, insert: insert() });
          at = to + below(3);
        }
        page.dispatch(doc, { changes, userEvent: random() < 0.5 ? "input.type" : undefined });
      } else if (kind < 8) {
        page.run(doc, undo);
      } else if (kind < 9) {
        page.run(doc, redo);
      } else {
        const at = below(text.length + 1);
        // Half of them only insert, which keeps the undo history.
        const disk = (text.slice(0, at) + insert() + text.slice(at + below(2) * below(5))).toWellFormed().replace(/\r\n?/g, "\n");
        assert.notEqual(page.reload(doc, disk), null);
      }
      const now = doc.state.doc.toString(), where = `SEED=${seed}, step ${step}`;
      assert.ok(now.isWellFormed(), `half a character, ${where}`);
      const mirror = page.mirror(doc);
      assert.equal(mirror.text, now, where);
      assert.equal(mirror.version, doc.version, where);
    }
  }
});
