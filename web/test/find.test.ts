import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { type TestContext, test } from "node:test";
import { Worker } from "node:worker_threads";
import { undo } from "@codemirror/commands";
import { StateField, Text, type TransactionSpec } from "@codemirror/state";
import { Decoration, type DecorationSet } from "@codemirror/view";
import type { PageMessage } from "../src/bridge.ts";
import { type Doc, Documents } from "../src/editor/documents.ts";
import { currentMatch, Find, type FindView, type FindWorker, type Patience } from "../src/editor/find.ts";
import { type FindMove, type FindQuery, type FindReport, findRequest } from "../src/editor/find-messages.ts";
import { scan } from "../src/editor/find-worker.ts";
import { type Heading, Outline, outlineMessage } from "../src/editor/outline.ts";

/** A document with a search and no `EditorView`. */
class Page implements FindView {
  readonly reports: FindReport[] = [];
  readonly messages: PageMessage[] = [];
  readonly find: Find;
  readonly docs: Documents;
  readonly doc: Doc;
  workers = 0;
  #search = 0;

  constructor(t: TestContext, text: string, { readOnly = false, patience, extension = [] }: {
    readOnly?: boolean; patience?: Patience; extension?: ConstructorParameters<typeof Documents>[1];
  } = {}) {
    const running = new Set<Worker>();
    t.after(() => this.find.close(this));
    t.after(() => Promise.all(Array.from(running, (worker) => worker.terminate())));
    this.find = new Find((report) => this.reports.push(report), () => {
      this.workers++;
      const thread = new Worker(new URL("./find-worker-in-node.ts", import.meta.url));
      running.add(thread);
      const worker: FindWorker = {
        postMessage: (scan) => thread.postMessage(scan), terminate: () => void thread.terminate(),
        onmessage: null, onerror: null,
      };
      thread.on("message", (data) => worker.onmessage?.({ data } as MessageEvent));
      thread.on("error", (error) => worker.onerror?.(error as unknown as ErrorEvent));
      return worker;
    }, patience);
    this.docs = new Documents((message) => this.messages.push(message), [this.find.extension, extension]);
    const view = { mode: "contents", anchor: 0, head: 0, topLine: 0, topOffset: 0, readOnly } as const;
    this.doc = this.docs.open({ id: "d1", text, kind: "text", base: "", view });
  }

  get state() { return this.doc.state; }
  get text() { return this.state.doc.toString(); }
  get selected() { const { from, to } = this.state.selection.main; return [from, to]; }
  get last() { return this.reports.at(-1); }

  dispatch(spec: TransactionSpec) {
    const tr = this.state.update(spec);
    this.docs.record(this.doc, [tr]);
    this.find.updated(this, tr);
  }

  reload(text: string) {
    const startState = this.state, transactions = this.docs.reloading(this.doc, text, this.doc.version)!;
    this.docs.record(this.doc, transactions);
    this.find.updated(this, { startState, state: this.state, docChanged: true });
  }

  /** Searches and waits for the result. */
  async search(text: string, query: Partial<FindQuery> = {}, move: FindMove = "here") {
    this.start(text, query, move);
    return this.settled();
  }

  start(text: string, query: Partial<FindQuery> = {}, move: FindMove = "here") {
    this.reports.length = 0;
    this.find.handle(this, {
      do: "search", search: ++this.#search, move, query: { text, matchCase: false, wholeWord: false, regexp: false, ...query },
    });
  }

  step(forward = true) { this.find.handle(this, { do: "step", search: this.#search, forward }); }

  async replace(text: string, all: boolean) {
    this.startReplacing(text, all);
    // The change itself is reported, too, before the search that follows it.
    await this.until(() => this.last && (this.last.replaced !== null || this.last.current > 0));
    return this.last!;
  }

  startReplacing(text: string, all: boolean) {
    this.reports.length = 0;
    this.find.handle(this, { do: "replace", search: this.#search, with: text, all });
  }

  async settled(): Promise<FindReport> {
    await this.until(() => this.last && this.last.state !== "busy");
    return this.last!;
  }

  async until(condition: () => unknown) {
    const end = performance.now() + 20_000;
    while (!condition()) {
      assert.ok(performance.now() < end, "it never came");
      await new Promise((resolve) => setTimeout(resolve, 2));
    }
  }

  /** The matched texts, one step after the other. */
  steps(count: number): string[] {
    return Array.from({ length: count }, () => {
      const text = this.state.sliceDoc(...this.selected);
      this.step();
      return text;
    });
  }
}

const regexp = { regexp: true };

test("the sample messages mean the same here as in the app", () => {
  const { requests, report } = JSON.parse(readFileSync(new URL("../../Fixtures/find.json", import.meta.url), "utf8"));
  for (const request of requests) assert.deepEqual(findRequest(request), request);
  const own: FindReport = { search: 7, state: "done", count: 41, more: false, current: 3, replaced: null };
  assert.deepEqual(report, own);
});

test("matching case, whole words and plain text", async (t) => {
  const page = new Page(t, "Cat cat concat $1.cat CAT\n(a.b)");
  assert.equal((await page.search("cat")).count, 5);
  assert.equal((await page.search("cat", { matchCase: true })).count, 3);
  assert.equal((await page.search("cat", { wholeWord: true })).count, 4);
  assert.equal((await page.search("cat", { matchCase: true, wholeWord: true })).count, 2);
  assert.equal((await page.search("a.b")).count, 1);
  assert.equal((await page.search("\\n")).count, 0, "a backslash is a backslash");
  assert.equal((await page.search("CAT\n(")).count, 1, "over a line's end");
  assert.equal((await page.search("")).count, 0);
});

test("accents: one spelling finds the other, but a part of a letter is no match", async (t) => {
  const page = new Page(t, "caf\u00e9 cafe\u0301 cafe");
  assert.equal((await page.search("caf\u00e9")).count, 2);
  await page.search("e");
  assert.deepEqual(await page.replace("E", true).then((report) => [report.replaced, page.text]), [1, "caf\u00e9 cafe\u0301 cafE"]);
});

test("a match neither begins nor ends within a character", async (t) => {
  const page = new Page(t, "cafe\u0301 x\u00b2 2 cafe");
  await page.search("cafe", { matchCase: true, wholeWord: true });
  await page.replace("tea", true);
  assert.equal(page.text, "cafe\u0301 x\u00b2 2 tea");
  const count = (text: string, query: string, options = {}) => new Page(t, text).search(query, options).then((report) => report.count);
  assert.equal(await count("\u{1F44D}\u{1F3FD} \u{1F44D}", "\u{1F44D}"), 1);
  assert.equal(await count("\u{1F1E9}\u{1F1EA}\u{1F1EA}\u{1F1F8}", "\u{1F1EA}\u{1F1EA}"), 0, "half of each of two flags");
  assert.equal(await count("\u{1F44D}\u{1F3FD}", "\u{1F3FD}"), 0);
  assert.equal(await count("e\u0301e", "e", regexp), 1, "expressions, too");
  assert.equal(await count("\u4f60\u597d\u4f60", "\u4f60"), 2);
  const home = "\u062e\u0627\u0646\u0647";
  assert.equal(await count(`${home}\u200c\u0647\u0627 ${home}`, home), 2, "a non-joiner belongs to the word, not to the letter");
  assert.equal(await count("\u{1F468}\u200d\u{1F469}", "\u{1F468}"), 0, "a joiner holds an emoji together");
});

test("only the same characters match, not those that look alike", async (t) => {
  const page = new Page(t, "x\u00b2 2 \u2026 ... \ufb01n Fin a\u00a0b a b \u212b \u00c5");
  for (const [query, matches] of [["2", 1], ["...", 1], ["fin", 1], ["a b", 1], ["\u2026", 1], ["\u00e5", 2]] as const) {
    assert.equal((await page.search(query)).count, matches, query);
  }
  assert.equal((await page.search("fin", { matchCase: true })).count, 0);
  assert.equal((await new Page(t, "\u00a0a a ").search(" a ")).count, 1, "what is refused doesn't hide what begins in it");
});

test("next and previous go around, and on from the cursor", async (t) => {
  const page = new Page(t, "one two one two one");
  page.dispatch({ selection: { anchor: 5 } });
  assert.deepEqual([(await page.search("one")).current, page.selected], [2, [8, 11]]);
  page.step();
  assert.deepEqual([page.last!.current, page.selected], [3, [16, 19]]);
  page.step();
  assert.deepEqual([page.last!.current, page.selected], [1, [0, 3]]);
  page.step(false);
  assert.deepEqual([page.last!.current, page.selected], [3, [16, 19]]);
  // The owner clicks elsewhere.
  page.dispatch({ selection: { anchor: 13 } });
  assert.deepEqual([page.last!.current, page.last!.count], [0, 3]);
  page.step(false);
  assert.deepEqual(page.selected, [8, 11]);
  page.dispatch({ selection: { anchor: 13 } });
  page.step();
  assert.deepEqual(page.selected, [16, 19]);
  await page.search("two", {}, "stay");
  assert.deepEqual([page.last!.current, page.selected], [0, [16, 19]], "a search that must not move");
  await page.search("one", {}, "stay");
  assert.deepEqual([page.last!.current, page.selected], [3, [16, 19]], "the selected match is the current one");
  await page.search("one", {}, "next");
  await page.until(() => page.last!.current === 1);
  await page.search("one", {}, "previous");
  await page.until(() => page.last!.current === 3);
});

test("regular expressions", async (t) => {
  const page = new Page(t, "a1 b22\n\nc333 a\u{1F44B}\n");
  await page.search("[a-c]\\d+", regexp);
  assert.deepEqual(page.steps(4), ["a1", "b22", "c333", "a1"]);
  assert.equal((await page.search("\\d\\n+c", regexp)).count, 1, "over a line's end");
  assert.equal((await page.search("a.$", regexp)).count, 1, "an emoji is one character");
  for (const wrong of ["(", "[", "a{2,1}", "\\"]) {
    assert.deepEqual(await page.search(wrong, regexp).then(({ state, count }) => [state, count]), ["invalid", 0], wrong);
  }
  assert.equal((await page.search("b", regexp)).state, "done");
});

test("expressions that match nothing somewhere end, and steps get past such places", async (t) => {
  const page = new Page(t, "aab\n\nba\n");
  assert.equal((await page.search("^", regexp)).count, 4);
  const places = [0, 1, 2, 3].map(() => { const [from] = page.selected; page.step(); return from; });
  assert.deepEqual(places, [0, 4, 5, 8]);
  assert.ok((await page.search("a*", regexp)).count >= 4);
  assert.ok((await page.search("\\s*", regexp)).count >= 4);
  assert.equal((await page.search("$", regexp)).count, 4);
  await page.search("^", regexp);
  await page.replace("> ", true);
  assert.equal(page.text, "> aab\n> \n> ba\n> ");
});

test("counting stops, going there does not", async (t) => {
  const page = new Page(t, "a ".repeat(10_002));
  assert.deepEqual(await page.search("a").then(({ count, more }) => [count, more]), [10_000, true]);
  page.step(false);
  assert.deepEqual([page.last!.current, page.selected[0]], [10_002, 20_002]);
  assert.deepEqual(await page.search("a ", { matchCase: true }).then(({ count, more }) => [count, more]), [10_000, true]);
  page.dispatch({ changes: { from: 0, insert: "b" } });
  assert.equal(page.last!.state, "busy", "not 'no matches' until they are found again");
  const exact = new Page(t, "a ".repeat(10_000));
  assert.deepEqual(await exact.search("a").then(({ count, more }) => [count, more]), [10_000, false]);
});

test("an expression that never ends is stopped, and the next search works", async (t) => {
  const page = new Page(t, `${"a".repeat(60)}b\nword`, { patience: { stuck: 300, whole: 20_000 } });
  let ticks = 0;
  const ticking = setInterval(() => ticks++, 10);
  t.after(() => clearInterval(ticking));
  assert.deepEqual(await page.search("(a+)+$", regexp).then(({ state, count }) => [state, count]), ["stopped", 0]);
  assert.ok(ticks > 5, "the page went on meanwhile");
  assert.equal(page.reports[0].state, "busy");
  // Typing doesn't try it again.
  page.dispatch({ changes: { from: 0, insert: "a" } });
  await new Promise((resolve) => setTimeout(resolve, 250));
  assert.equal(page.last!.state, "stopped");
  // One that is still at it makes way for the next at once.
  page.start("(a+)+$", regexp);
  assert.equal((await page.search("word")).count, 1);
  assert.equal(page.workers, 3);
});

test("an engine that gives up is noticed, one that was only held up is not", (t) => {
  // WebKit's says "no match" after about half a second. Node's never does, so time is made to pass here.
  const { exec } = RegExp.prototype, now = performance.now();
  let passed = 0, calls = 0, isHeldUp = (_call: number) => false;
  t.mock.method(performance, "now", () => now + passed);
  t.mock.method(RegExp.prototype, "exec", function (this: RegExp, text: string) {
    if (this.source === "a+;") passed += isHeldUp(++calls) ? 400 : 1;
    return exec.call(this, text);
  });
  const run = (at: (call: number) => boolean) => {
    [calls, isHeldUp] = [0, at];
    const query = { text: "a+;", matchCase: false, wholeWord: false, regexp: true };
    const answer = scan({ text: "a;\naa; a;\nb\n", query, replacing: { with: "x", at: null } }, () => {});
    return answer.type === "found" ? [...answer.matches] : answer.type;
  };
  const all = [0, 2, 3, 6, 7, 9];
  assert.deepEqual(run(() => false), all);
  const last = calls;
  for (let call = 1; call <= last; call++) assert.deepEqual(run((n) => n === call), all, `held up once, in call ${call}`);
  assert.equal(run((n) => n >= 3), "stopped");
  assert.equal(run((n) => n >= last), "stopped", "also where nothing more is found");
});

test("an expression isn't tried where WebKit gives up without taking any time", () => {
  const answer = (text: string, query: string, isExpression = true) => {
    const found = scan({
      text, query: { text: query, matchCase: false, wholeWord: false, regexp: isExpression }, replacing: null,
    }, () => {});
    return found.type === "found" ? found.matches.length / 2 : found.type;
  };
  const long = "a".repeat(500_000), lines = "abababa\n".repeat(70_000);
  assert.equal(answer(`b\n${long}\nb`, "b"), 2);
  assert.equal(answer(`b\n${long}a\nb`, "b"), "stopped");
  assert.equal(answer(`b\n${long}a\nb`, "b", false), 2, "plain text is looked for everywhere");
  assert.equal(answer(lines, "(a|b|\\s)+"), "stopped", "a group can also go on from line to line");
  assert.equal(answer(lines, "(ab)+a"), 70_000, "but not this one");
  assert.equal(answer(lines, "a\\nab"), 69_999);
});

test("replacing one, then going on", async (t) => {
  const page = new Page(t, "cat cat cat");
  await page.search("cat");
  await page.replace("cat!", false);
  assert.deepEqual([page.text, page.selected, page.last!.current, page.last!.count], ["cat! cat cat", [5, 8], 2, 3]);
  // Without a current match it only goes to one.
  page.dispatch({ selection: { anchor: 0 } });
  await page.replace("dog", false);
  assert.deepEqual([page.text, page.selected], ["cat! cat cat", [0, 3]]);
});

test("replacing all is one step to undo and one edit for the app", async (t) => {
  const page = new Page(t, "cat Cat\n\u{1F44B}cat");
  page.dispatch({ changes: { from: 0, insert: "x " }, userEvent: "input.type" });
  await page.search("cat");
  page.messages.length = 0;
  const report = await page.replace("$1 $& \\n", true);
  assert.equal(page.text, "x $1 $& \\n $1 $& \\n\n\u{1F44B}$1 $& \\n", "a plain replacement goes in as it is");
  assert.deepEqual([report.replaced, report.count], [3, 0]);
  assert.deepEqual(page.messages.map((message) => message.type), ["edit"]);
  page.dispatch({ changes: { from: 0, insert: "y" }, userEvent: "input.type" });
  const undone = () => { undo({ state: page.state, dispatch: (tr) => page.docs.record(page.doc, [tr]) }); return page.text; };
  assert.ok(undone().startsWith("x $1"));
  assert.equal(undone(), "x cat Cat\n\u{1F44B}cat");
  assert.equal(undone(), "cat Cat\n\u{1F44B}cat");
});

test("groups in a replacement", async (t) => {
  const page = new Page(t, "2026-12 2027-01");
  await page.search("(\\d+)-(\\d+)(x)?", regexp);
  await page.replace("$2/$1 [$&] $$1 $3$9$12", true);
  assert.equal(page.text, "12/2026 [2026-12] $1 $920262 01/2027 [2027-01] $1 $920272");
  const behind = new Page(t, "ab b");
  await behind.search("(?<=a)(b)", regexp);
  await behind.replace("$1$1", false);
  assert.equal(behind.text, "abb b", "what stands before the match counts for one, too");
});

test("a read-only document is searched but not changed", async (t) => {
  const page = new Page(t, "cat", { readOnly: true });
  assert.equal((await page.search("cat")).count, 1);
  assert.throws(() => page.find.handle(page, { do: "replace", search: 1, with: "x", all: true }), /read-only/);
  assert.equal(page.text, "cat");
  const late = new Page(t, "cat");
  await late.search("cat");
  late.startReplacing("x", true);
  late.dispatch(late.docs.settingReadOnly(true));
  await late.settled();
  assert.deepEqual([late.text, late.last!.replaced, late.last!.count], ["cat", null, 1], "locked while it was on its way");
});

test("changes to the text", async (t) => {
  const page = new Page(t, "cat dog cat");
  await page.search("cat");
  page.dispatch({ changes: { from: 0, insert: "a cat and a " } });
  assert.equal(page.last!.current, 0);
  page.step();
  assert.deepEqual(page.state.sliceDoc(...page.selected), "cat", "until it is searched again, matches move along");
  await page.until(() => page.last!.count === 3);
  // Typed while a Replace All is on its way: the owner hasn't seen that match.
  page.startReplacing("cow", true);
  page.dispatch({ changes: { from: 0, insert: "cat " } });
  await page.settled();
  assert.deepEqual([page.last!.state, page.last!.count, page.last!.replaced], ["changed", 4, null]);
  assert.equal(page.text, "cat a cat and a cat dog cat");
  page.step();
  assert.equal(page.last!.state, "done");
  await page.replace("cow", true);
  assert.equal(page.text, "cow a cow and a cow dog cow");
});

test("replacing right after the text has changed only searches again", async (t) => {
  for (const all of [true, false]) {
    for (const change of ["a reload", "typing"]) {
      const page = new Page(t, "cat one");
      await page.search("cat");
      const text = "cat from disk, cat one";
      if (change === "typing") page.dispatch({ changes: { from: 0, insert: "cat from disk, " }, userEvent: "input.type" });
      else page.reload(text);
      page.startReplacing("dog", all);
      await page.until(() => page.last?.state === "changed");
      assert.deepEqual([page.text, page.last!.count, page.last!.replaced], [text, 2, null], `${change}, ${all ? "all" : "one"}`);
      // Now the owner has seen both.
      await page.replace("dog", true);
      assert.equal(page.text, "dog from disk, dog one");
    }
  }
});

test("pressing Replace All twice replaces once", async (t) => {
  const page = new Page(t, "cat");
  await page.search("cat");
  // The second press comes before the search after the first one is done.
  const dispatch = page.dispatch.bind(page);
  let presses = 0;
  page.dispatch = (spec) => {
    dispatch(spec);
    if (spec.changes && ++presses === 1) queueMicrotask(() => page.startReplacing("cats", true));
  };
  page.startReplacing("cats", true);
  await page.until(() => page.last?.state === "changed");
  assert.equal(page.text, "cats");
});

test("what is about an earlier search is ignored", async (t) => {
  const page = new Page(t, "cat dog");
  await page.search("cat");
  await page.search("dog");
  page.find.handle(page, { do: "step", search: 1, forward: true });
  page.find.handle(page, { do: "replace", search: 1, with: "x", all: true });
  page.find.handle(page, { do: "search", search: 1, move: "here", query: { text: "cat", matchCase: false, wholeWord: false, regexp: false } });
  await new Promise((resolve) => setTimeout(resolve, 100));
  assert.deepEqual([page.text, page.selected, page.last!.search], ["cat dog", [4, 7], 2]);
  assert.equal(page.find.handle(page, { do: "selection" }), "dog");
  page.find.handle(page, { do: "close" });
  assert.equal(currentMatch(page.state), null);
});

test("another layer can mark its whole block when the current match lies in it", async (t) => {
  const block = { from: 6, to: 22 };
  // Stands in for a table that Preview draws in the place of its text.
  const table = StateField.define<DecorationSet>({
    create: () => Decoration.none,
    update(_, { state }) {
      const match = currentMatch(state), found = match !== null && match.from < block.to && match.to > block.from;
      return Decoration.set(Decoration.replace({ block: true, found }).range(block.from, block.to));
    },
  });
  const page = new Page(t, "intro\n| cell | cell |\noutro", { extension: table });
  const isMarked = () => page.state.field(table).iter().value!.spec.found;
  await page.search("cell");
  assert.deepEqual([isMarked(), page.last!.current, page.selected], [true, 1, [8, 12]]);
  page.step();
  assert.deepEqual([isMarked(), page.last!.current], [true, 2]);
  await page.search("outro");
  assert.equal(isMarked(), false);
});

test("over 5 MB: right, and it says when it is busy", async (t) => {
  const line = "The quick brown fox \u{1F98A} jumps.\n", count = 170_000;
  const page = new Page(t, line.repeat(count));
  assert.ok(page.text.length > 5_000_000);
  assert.deepEqual(await page.search("fox").then((report) => [report.count, report.more]), [10_000, true]);
  assert.equal((await page.replace("cat", true)).replaced, count);
  assert.ok(page.text === line.replace("fox", "cat").repeat(count));
  assert.equal(page.reports[0].state, "busy");
  assert.equal(page.messages.length, 1);
});

test("the outline message has short, whole text and only what the app reads", () => {
  const headings = [{ level: 1, text: `${"x".repeat(499)}\u{1F44B}`, slug: "x", line: 0 }, { level: 2, text: "b", slug: "b", line: 4 }];
  assert.deepEqual(outlineMessage("d1", headings as Heading[]), {
    type: "outline", id: "d1", headings: [{ level: 1, text: `${"x".repeat(499)}\ufffd`, line: 0 }, { level: 2, text: "b", line: 4 }],
  });
});

test("the outline of Contents is read after a pause, and not of a very long text", async () => {
  const messages: ReturnType<typeof outlineMessage>[] = [], read: string[] = [];
  const outline = new Outline((message) => messages.push(message), (text) => {
    read.push(text.slice(0, 5));
    return [{ level: 1, text, line: 0 }];
  }, 20);
  const pause = () => new Promise((resolve) => setTimeout(resolve, 60));
  for (const text of ["a", "ab", "abc"]) outline.update("d1", Text.of([text]));
  assert.equal(read.length, 0, "nothing is read while the owner types");
  await pause();
  assert.deepEqual([read, messages.map(({ id, headings }) => [id, headings[0].text])], [["abc"], [["d1", "abc"]]]);
  outline.update("d2", Text.of(["x".repeat(5_000_001)]));
  await pause();
  assert.deepEqual([read.length, messages.at(-1)], [1, { type: "outline", id: "d2", headings: [] }]);
  outline.update("d2", Text.of(["x"]));
  outline.stop();
  await pause();
  assert.equal(messages.length, 2);
});
