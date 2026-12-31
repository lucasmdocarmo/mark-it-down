import { isolateHistory } from "@codemirror/commands";
import {
  type EditorState, type Extension, RangeSetBuilder, StateEffect, StateField, type Text, type Transaction,
  type TransactionSpec,
} from "@codemirror/state";
import { Decoration, type DecorationSet, EditorView, ViewPlugin, type ViewUpdate, WidgetType } from "@codemirror/view";
import { countLimit, type FindMove, type FindQuery, type FindReport, type FindRequest } from "./find-messages.ts";
import type { Scan, ScanAnswer } from "./find-worker.ts";

/** How long after a change of the text it is searched again, and after how long the bar says that it is busy. */
const settledAfter = 150, busyAfter = 150;
/** Past this many, matches are not moved along with every key press but looked for again. */
const movable = 10_000;

/** How long an expression may be silent, which it is only while stuck in one place, and any search may take. */
export interface Patience {
  stuck: number;
  whole: number;
}

/** What `Find` needs of an `EditorView`. */
export interface FindView {
  readonly state: EditorState;
  dispatch(spec: TransactionSpec): void;
}

/** What `Find` needs of a `Worker`. */
export interface FindWorker {
  postMessage(scan: Scan): void;
  terminate(): void;
  onmessage: ((event: MessageEvent<ScanAnswer>) => void) | null;
  onerror: ((event: ErrorEvent) => void) | null;
}

// MARK: What was found

interface Found {
  /** The app's number for it, or 0 while nothing is searched for. */
  search: number;
  /** The text that was searched. The shown one can be newer until it is searched again. */
  doc: Text | null;
  state: FindReport["state"];
  /** Start and end of each match in turn. */
  matches: Int32Array;
  /** Which match is the current one, or -1. */
  current: number;
  replaced: number | null;
}

const nothing: Found = { search: 0, doc: null, state: "done", matches: new Int32Array(), current: -1, replaced: null };

const setFound = StateEffect.define<Found>();

const foundField = StateField.define<Found>({
  create: () => nothing,
  update(value, tr) {
    for (const effect of tr.effects) if (effect.is(setFound)) return effect.value;
    if (tr.docChanged && value.search) {
      // Not "no matches": they are about to be looked for again.
      if (value.matches.length > 2 * movable) return { ...nothing, search: value.search, doc: value.doc, state: "busy" };
      return { ...value, matches: moved(value.matches, tr), current: -1 };
    }
    // The next step then goes on from where the owner has put the cursor.
    if (tr.selection && value.current >= 0) return { ...value, current: -1 };
    return value;
  },
});

/** Where the matches are after `tr`, without those it reached into. */
function moved(matches: Int32Array, { changes }: Transaction): Int32Array {
  const kept: number[] = [];
  for (let i = 0; i < matches.length; i += 2) {
    const [from, to] = [matches[i], matches[i + 1]];
    if (!changes.touchesRange(from, to)) kept.push(changes.mapPos(from, 1), changes.mapPos(to, -1));
  }
  return Int32Array.from(kept);
}

/**
 * The match the owner is at, or null. A layer that draws something else in the place of the text, or hides some of
 * it, marks whatever of its own this range touches: `tr.state` and `tr.startState` tell when it has changed.
 */
export function currentMatch(state: EditorState): { from: number; to: number } | null {
  const { matches, current } = state.field(foundField, false) ?? nothing;
  return current < 0 ? null : { from: matches[2 * current], to: matches[2 * current + 1] };
}

/** The index of the first match whose start, or end, is at `position` or after it. */
function first(edge: "start" | "end", matches: Int32Array, position: number): number {
  const offset = edge === "start" ? 0 : 1;
  let low = 0, high = matches.length / 2;
  while (low < high) {
    const middle = (low + high) >> 1;
    if (matches[2 * middle + offset] >= position) high = middle; else low = middle + 1;
  }
  return low;
}

// MARK: Finding

/** Find and replace in the document a view shows. The bar is the app's. */
export class Find {
  /** Belongs into the state of every document. */
  readonly extension: Extension;
  readonly #post: (report: FindReport) => void;
  readonly #makeWorker: () => FindWorker;
  readonly #patience: Patience;
  #worker: FindWorker | null = null;
  /** Ends the wait for the worker. Null while it has nothing to do. */
  #endWait: (() => void) | null = null;
  #search = 0;
  #query: FindQuery | null = null;
  #settling = 0;
  #reported = "";

  constructor(
    post: (report: FindReport) => void,
    makeWorker: () => FindWorker = () => new Worker("editor/find-worker.js", { type: "module" }),
    patience: Patience = { stuck: 2_000, whole: 30_000 },
  ) {
    this.#post = post;
    this.#makeWorker = makeWorker;
    this.#patience = patience;
    this.extension = [foundField, marks, theme, EditorView.updateListener.of((update) => this.updated(update.view, update))];
  }

  /** Throws if the view's document must not be changed and the request would. */
  handle(view: FindView, request: FindRequest): string | null {
    const { state } = view, found = state.field(foundField);
    switch (request.do) {
      case "search":
        if (request.search <= this.#search) return null;
        this.#search = request.search;
        this.#query = request.query;
        if (request.query.text) {
          this.#start(view, { move: request.move });
        } else {
          this.#stop();
          view.dispatch({ effects: setFound.of({ ...nothing, search: request.search }) });
        }
        return null;
      case "step":
        if (request.search === found.search && !this.#endWait) step(view, found, request.forward);
        return null;
      case "replace":
        if (state.readOnly) throw new Error("the document is read-only");
        if (request.search !== this.#search || !this.#query?.text) return null;
        // After a Replace the search for the next match is on its way, and not to be begun anew by pressing again.
        if (!request.all && (request.search !== found.search || this.#endWait)) return null;
        // The bar doesn't show yet what is in this text.
        if (found.doc && found.doc !== state.doc) this.#start(view, { move: "stay", isLate: true });
        else if (request.all) this.#replace(view, request.with, null);
        else if (found.current < 0) step(view, found, true);
        else this.#replace(view, request.with, found.matches[2 * found.current]);
        return null;
      case "selection": {
        const { from, to } = state.selection.main;
        return state.sliceDoc(from, to);
      }
      case "close":
        this.close(view);
        return null;
    }
  }

  /** Also to be called before the view shows another document: the app then searches in that one if it wants to. */
  close(view: FindView) {
    this.#stop();
    this.#query = null;
    if (view.state.field(foundField, false)?.search) view.dispatch({ effects: setFound.of(nothing) });
  }

  /** The view calls this after each update. */
  updated(view: FindView, { startState, state, docChanged }: Pick<ViewUpdate, "startState" | "state" | "docChanged">) {
    const found = state.field(foundField, false);
    if (!found?.search) return;
    if (found !== startState.field(foundField, false)) this.#report(found);
    // An expression that took too long is not tried again with every key press.
    if (!docChanged || !this.#query || this.#endWait || found.state === "stopped") return;
    clearTimeout(this.#settling);
    this.#settling = setTimeout(() => this.#start(view, { move: "stay" }), settledAfter);
  }

  #report({ search, state, matches, current, replaced }: Found) {
    const count = Math.min(matches.length / 2, countLimit), more = matches.length / 2 > countLimit;
    const report = { search, state, count, more, current: current + 1, replaced };
    const text = JSON.stringify(report);
    if (text === this.#reported) return;
    this.#reported = text;
    this.#post(report);
  }

  /** `isLate` is whether the text has changed under a replacing, which then was not done. */
  #start(view: FindView, { move, replaced = null, isLate = false }: { move: FindMove; replaced?: number | null; isLate?: boolean }) {
    const search = this.#search;
    this.#scan(view, null, busyAfter, (answer, isCurrent) => {
      // The text has changed meanwhile.
      if (!isCurrent) return this.#start(view, { move, replaced, isLate });
      if (answer.type !== "found") {
        return view.dispatch({ effects: setFound.of({ ...nothing, search, doc: view.state.doc, state: answer.type, replaced }) });
      }
      const { matches } = answer, { from, to } = view.state.selection.main;
      const found: Found = { search, doc: view.state.doc, state: isLate ? "changed" : "done", matches, current: -1, replaced };
      const index = first("start", matches, from);
      if (move === "here" && matches.length) return go(view, found, index % (matches.length / 2));
      if (matches[2 * index] === from && matches[2 * index + 1] === to) found.current = index;
      view.dispatch({ effects: setFound.of(found) });
      if (move === "next" || move === "previous") step(view, { ...found, current: -1 }, move === "next");
    });
  }

  #replace(view: FindView, text: string, at: number | null) {
    const all = at === null, search = this.#search;
    // All at once can hold up the page itself at the end, when it is too late to say so.
    this.#scan(view, { with: text, at }, all ? 0 : busyAfter, (answer, isCurrent) => {
      // There may be matches now that the owner hasn't seen.
      if (!isCurrent) return this.#start(view, { move: "stay", isLate: true });
      if (answer.type !== "found") {
        return view.dispatch({ effects: setFound.of({ ...nothing, search, doc: view.state.doc, state: answer.type }) });
      }
      // Locked meanwhile.
      if (view.state.readOnly) return this.#start(view, { move: "stay" });
      const { matches, inserts } = answer;
      if (inserts.length) {
        const changes = inserts.map((insert, i) => ({ from: matches[2 * i], to: matches[2 * i + 1], insert }));
        view.dispatch({
          changes,
          // Behind what was put in, so that the search goes on there and doesn't find it.
          selection: all ? undefined : { anchor: changes[0].from + inserts[0].length },
          effects: all ? setFound.of({ ...nothing, search, doc: view.state.doc, state: "busy" }) : [],
          annotations: isolateHistory.of("full"),
          userEvent: "input.replace",
        });
      }
      clearTimeout(this.#settling);
      this.#start(view, { move: all ? "stay" : "here", replaced: all ? inserts.length : null });
    });
  }

  // MARK: The worker

  /** Ends the search before, if it is still going on. `isCurrent` is whether the view still has the searched text. */
  #scan(
    view: FindView, replacing: Scan["replacing"], sayBusyAfter: number,
    done: (answer: Exclude<ScanAnswer, { type: "busy" }>, isCurrent: boolean) => void,
  ) {
    this.#stop();
    const query = this.#query!, doc: Text = view.state.doc, search = this.#search;
    const worker = this.#worker ??= this.#makeWorker();
    const finish = (answer: Parameters<typeof done>[0]) => {
      this.#endWait!();
      done(answer, view.state.doc === doc);
    };
    const giveUp = () => {
      this.#endWorker();
      finish({ type: "stopped" });
    };
    const sayBusy = () => view.dispatch({ effects: setFound.of({ ...nothing, search, doc, state: "busy" }) });
    const whole = setTimeout(giveUp, this.#patience.whole);
    // Counted from its first sign of life, since it may have to be loaded first.
    let stuck = 0;
    const busy = sayBusyAfter ? setTimeout(sayBusy, sayBusyAfter) : 0;
    this.#endWait = () => {
      [whole, stuck, busy].forEach(clearTimeout);
      this.#endWait = null;
    };
    worker.onmessage = ({ data }) => {
      // Sent before it was ended.
      if (worker !== this.#worker) return;
      clearTimeout(stuck);
      if (data.type !== "busy") return finish(data);
      if (query.regexp) stuck = setTimeout(giveUp, this.#patience.stuck);
    };
    worker.onerror = giveUp;
    worker.postMessage({ text: doc.toString(), query, replacing });
    if (!sayBusyAfter) sayBusy();
  }

  #stop() {
    clearTimeout(this.#settling);
    if (!this.#endWait) return;
    this.#endWait();
    this.#endWorker();
  }

  /** The only way to interrupt it. */
  #endWorker() {
    this.#worker?.terminate();
    this.#worker = null;
  }
}

/** To the next match, or the one before, from the current one or else from the cursor. After the last comes the first. */
function step(view: FindView, found: Found, forward: boolean) {
  const { matches, current } = found, count = matches.length / 2, { from, to } = view.state.selection.main;
  if (!count) return;
  let index: number;
  if (current >= 0) index = current + (forward ? 1 : -1);
  else if (forward) index = first("start", matches, to);
  else index = first("end", matches, from + 1) - 1;
  go(view, found, (index + count) % count);
}

function go(view: FindView, found: Found, index: number) {
  const anchor = found.matches[2 * index], head = found.matches[2 * index + 1];
  view.dispatch({
    selection: { anchor, head },
    effects: [
      setFound.of({ ...found, state: "done", current: index, replaced: null }),
      EditorView.scrollIntoView(anchor, { y: "nearest", yMargin: 60 }),
    ],
    userEvent: "select.search",
  });
}

// MARK: Marking

const mark = (className: string) => {
  const widget = new class extends WidgetType {
    toDOM() {
      const line = document.createElement("span");
      line.className = `${className} cm-found-empty`;
      return line;
    }
  }();
  // The second is for a match without any text, such as one of `^`.
  return [Decoration.mark({ class: className }), Decoration.widget({ widget })];
};
const match = mark("cm-found"), current = mark("cm-found cm-found-current");

/** Marks what is in view and no more: there can be a million matches. */
const marks = ViewPlugin.fromClass(class {
  decorations: DecorationSet;

  constructor(view: EditorView) {
    this.decorations = marksIn(view);
  }

  update({ view, startState, state, docChanged, viewportChanged }: ViewUpdate) {
    if (docChanged || viewportChanged || state.field(foundField, false) !== startState.field(foundField, false)) {
      this.decorations = marksIn(view);
    }
  }
}, { decorations: (plugin) => plugin.decorations });

function marksIn({ state, visibleRanges }: EditorView): DecorationSet {
  const found = state.field(foundField, false) ?? nothing, marks = new RangeSetBuilder<Decoration>();
  let index = 0;
  for (const range of visibleRanges) {
    // A match can reach into two of the ranges.
    index = Math.max(index, first("end", found.matches, range.from));
    for (; 2 * index < found.matches.length && found.matches[2 * index] <= range.to; index++) {
      const from = found.matches[2 * index], to = found.matches[2 * index + 1];
      marks.add(from, to, (index === found.current ? current : match)[from < to ? 0 : 1]);
    }
  }
  return marks.finish();
}

const theme = EditorView.baseTheme({
  ".cm-found": { backgroundColor: "color-mix(in srgb, -apple-system-yellow 35%, transparent)", borderRadius: "2px" },
  // It takes no room, so that the text stays where it is.
  ".cm-found-empty": { padding: "1px 0 1px 2px", marginRight: "-2px" },
  ".cm-found-current": { backgroundColor: "-apple-system-yellow", color: "black" },
});
