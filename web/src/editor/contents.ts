import {
  historyKeymap, indentLess, indentMore, insertNewlineKeepIndent, redo, selectAll, standardKeymap, undo,
} from "@codemirror/commands";
import { indentUnit } from "@codemirror/language";
import { EditorState, type StateCommand, type Text, type Transaction, type TransactionSpec } from "@codemirror/state";
import { type Command, EditorView, keymap, lineNumbers } from "@codemirror/view";
import { collectContext } from "../render/context.ts";
import { documentOpened } from "../render/diagrams/ended.ts";
import type { Editor, Mode, OpenRequest, PageMessage, ViewState, ProjectWords } from "../bridge.ts";
import { type Doc, Documents, type Place, relayout } from "./documents.ts";
import { Find } from "./find.ts";
import type { FindRequest } from "./find-messages.ts";
import { Outline } from "./outline.ts";
import { Preview } from "./preview/layer.ts";
import { goTo } from "./preview/links.ts";
import { retryMedia } from "./preview/media.ts";
import { loadTex, tex, texLayer } from "./tex/load.ts";
import { countWords } from "./words.ts";

/** How long nothing may happen before the app hears about a new cursor or reading place, and a new word count. */
const settledAfter = 300;
/** The longest the word count may hold up typing at a time. */
const countingSlice = 8;

const commands: Record<string, Command> = { undo, redo, selectAll, retryMedia };

/** The one `EditorView`, showing one document at a time: as plain text, or with the layer of Preview over it. */
export class Contents implements Editor {
  readonly #parent: HTMLElement;
  readonly #post: (message: PageMessage) => void;
  readonly #docs: Documents;
  readonly #view: EditorView;
  readonly #find: Find;
  readonly #outline: Outline;
  /** The open files in Markdown. Only they have an outline. */
  readonly #markdown = new Set<string>();
  /** The open TeX files, whose words are counted without their commands. */
  readonly #texFiles = new Set<string>();
  /** What each TeX document can refer to, for completion. */
  readonly #projects = new Map<string, ProjectWords>();
  #shown: Doc | null = null;
  /** Transactions the view has been given and that are not recorded yet. */
  #applying: readonly Transaction[] | null = null;
  /** The size the reading place was last read or restored at. */
  #size = "";
  /** Where `#restore` has scrolled to. */
  #restored = -1;
  #reported = "";
  #settling = 0;
  #counting = 0;

  /** `parent` is hidden while no document is shown. */
  constructor(parent: HTMLElement, post: (message: PageMessage) => void) {
    this.#parent = parent;
    this.#post = post;
    this.#find = new Find((report) => post({ type: "found", id: this.#shown!.id, ...report }));
    this.#outline = new Outline(post, (text) => collectContext(text).headings);
    this.#docs = new Documents(post, [
      this.#find.extension,
      keymap.of([
        { key: "Enter", run: insertNewlineKeepIndent, shift: insertNewlineKeepIndent },
        // Where nothing can be indented, as in a read-only file, Tab must still not move the focus out of the text.
        { key: "Tab", run: insertIndent, shift: indentLess, preventDefault: true },
        ...historyKeymap,
        ...standardKeymap,
      ]),
      EditorView.domEventHandlers({ compositionstart: (_event, view) => deleteSelection(view) }),
      theme,
    ], (kind, id) => {
      const preview = new Preview(kind, { id, post });
      const isTex = kind === "code:LaTeX" || kind === "code:BibTeX";
      return (mode, doc) => mode === "preview" ? preview.layer(doc)
        : isTex ? [plainText, texLayer(kind, () => this.#projects.get(id), doc)] : plainText;
    });
    this.#view = new EditorView({ parent, dispatchTransactions: (transactions) => this.#apply(transactions) });
    this.#view.scrollDOM.addEventListener("scroll", () => this.#scrolled());
    // On the window, because a drop beside the text would otherwise still be WebKit's to handle.
    for (const type of ["dragover", "drop"] as const) window.addEventListener(type, refuseFiles, { capture: true });
    window.addEventListener("paste", refuseFiles, { capture: true });
    new ResizeObserver(() => this.#resized()).observe(this.#view.scrollDOM);
  }

  open(request: OpenRequest) {
    this.#docs.open(request);
    if (request.kind === "markdown") this.#markdown.add(request.id);
    if (request.kind === "code:LaTeX") this.#texFiles.add(request.id);
    documentOpened();
  }

  show(id: string | null) {
    const doc = id === null ? null : this.#docs.get(id);
    if (doc === this.#shown) return;
    if (this.#shown) {
      this.#shown.place = this.#place();
      this.#settle();
      this.#find.close(this.#view);
    }
    this.#shown = doc;
    this.#parent.hidden = !doc;
    this.#view.setState(doc?.state ?? EditorState.create());
    clearTimeout(this.#counting);
    this.#outline.stop();
    if (!doc) return;
    // First, because WebKit may scroll to the cursor when the text gets the focus.
    this.#view.focus();
    this.#view.scrollDOM.scrollLeft = 0;
    this.#restore();
    this.#reported = JSON.stringify(this.view(doc.id));
    this.#count();
    this.#readOutline(0);
  }

  close(id: string) {
    if (this.#docs.get(id) === this.#shown) this.show(null);
    this.#docs.close(id);
    this.#markdown.delete(id);
    this.#texFiles.delete(id);
    this.#projects.delete(id);
  }

  setProject(id: string, words: Partial<ProjectWords>) {
    this.#docs.get(id);
    const had = this.#projects.get(id) ?? { labels: [], cites: [], files: [], macros: {}, commands: [], environments: [] };
    this.#projects.set(id, { ...had, ...words });
  }

  setMode(id: string, mode: Mode) {
    const doc = this.#docs.get(id);
    if (doc.mode === mode) return;
    const spec = this.#docs.settingMode(doc, mode);
    doc.mode = mode;
    if (doc !== this.#shown) {
      this.#docs.record(doc, [doc.state.update(spec)]);
      return;
    }
    const { hasFocus, scrollDOM } = this.#view;
    this.#view.dispatch(spec);
    if (hasFocus) this.#view.focus();
    scrollDOM.scrollLeft = 0;
    this.#settleSoon();
  }

  setReadOnly(id: string, on: boolean) {
    const doc = this.#docs.get(id), spec = this.#docs.settingReadOnly(on);
    if (doc === this.#shown) this.#view.dispatch(spec);
    else this.#docs.record(doc, [doc.state.update(spec)]);
  }

  reload(id: string, text: string, version: number): number | null {
    const doc = this.#docs.get(id);
    const transactions = this.#docs.reloading(doc, text, version);
    if (!transactions) return null;
    if (doc === this.#shown) {
      doc.place = this.#place();
      this.#view.dispatch(transactions);
      this.#restore();
    } else {
      this.#docs.record(doc, transactions);
    }
    return doc.version;
  }

  // Typed text, that of an unfinished composition included, becomes a change as soon as the page's DOM has it,
  // so there is never anything to wait for here.
  flush(id: string): number {
    return this.#docs.get(id).version;
  }

  text(id: string) {
    const { state, version } = this.#docs.get(id);
    return { text: state.doc.toString(), version };
  }

  view(id: string): ViewState {
    const doc = this.#docs.get(id);
    if (doc === this.#shown) doc.place = this.#place();
    return this.#docs.view(doc);
  }

  command(name: string, argument?: unknown) {
    if (name === "goTo" && typeof argument === "string" && this.#shown) {
      this.#view.dispatch({ effects: goTo.of(argument) });
      return;
    }
    if (!Object.hasOwn(commands, name) || (argument ?? null) !== null) throw new Error(`unknown command ${name}`);
    if (!this.#shown) throw new Error(`no document to ${name} in`);
    commands[name](this.#view);
  }

  find(id: string, request: FindRequest): string | null {
    if (request.do === "replace" && this.#docs.get(id).mode !== "contents") throw new Error("replacing works in Contents only");
    this.#mustShow(id);
    return this.#find.handle(this.#view, request);
  }

  reveal(id: string, line: number) {
    this.#mustShow(id);
    const { doc } = this.#view.state, topLine = Math.min(line, doc.lines - 1);
    this.#view.dispatch({ selection: { anchor: doc.line(topLine + 1).from } });
    this.#shown!.place = { topLine, topOffset: 0 };
    this.#restore();
  }

  #mustShow(id: string) {
    if (this.#docs.get(id) !== this.#shown) throw new Error(`document ${id} is not shown`);
  }

  // MARK: Changes

  #apply(transactions: readonly Transaction[]) {
    // Something that reacts to an update may start the next one before the first is over.
    this.#recordApplied();
    const isRelayout = this.#shown && transactions.some((tr) => tr.annotation(relayout));
    if (isRelayout) this.#shown!.place = this.#place();
    this.#applying = transactions;
    try {
      this.#view.update(transactions);
    } finally {
      // Even if drawing failed half way: what counts is which text the view holds now.
      this.#recordApplied();
    }
    if (isRelayout) this.#restore();
  }

  #recordApplied() {
    const transactions = this.#applying;
    this.#applying = null;
    if (!this.#shown || !transactions?.length || transactions.at(-1)!.state !== this.#view.state) return;
    this.#docs.record(this.#shown, transactions);
    if (transactions.some((tr) => tr.docChanged)) {
      this.#count();
      this.#readOutline();
      // Lines may have come or gone above the top one without any scrolling.
      this.#view.requestMeasure({ key: this, read: () => { if (this.#shown) this.#shown.place = this.#place(); } });
    }
    if (transactions.some((tr) => tr.docChanged || tr.selection)) this.#settleSoon();
  }

  #readOutline(pause?: number) {
    const { id, state } = this.#shown!;
    if (this.#markdown.has(id)) this.#outline.update(id, state.doc, pause);
  }

  // MARK: Reading place

  /** The line at the top of the view and how much of it is hidden above. */
  #place(): Place {
    const { scrollDOM } = this.#view;
    // Until it has been laid out at its present size, the view cannot say more than was last known.
    if (!scrollDOM.clientHeight || this.#size !== sizeOf(scrollDOM)) return this.#shown!.place;
    this.#measure();
    // Where the view was put by `#restore` and still is, that place is the exact one: a line that Preview doesn't show,
    // or one that can't be at the top because the document ends, would otherwise turn into another.
    if (scrollDOM.scrollTop === this.#restored) return this.#shown!.place;
    this.#restored = -1;
    const top = scrollDOM.scrollTop - this.#view.documentPadding.top;
    if (top <= 0) return { topLine: 0, topOffset: 0 };
    // WebKit scrolls to whole pixels only, so a line put at the top may begin a fraction of one below it.
    const block = this.#view.lineBlockAtHeight(top + 1);
    const { first, count } = linesOf(this.#view.state.doc, block);
    const lines = count * Math.min(1, Math.max(0, (top - block.top) / block.height));
    const topLine = Math.min(Math.floor(lines), count - 1);
    return { topLine: first + topLine, topOffset: lines - topLine };
  }

  /** Scrolls to the shown document's place, up and down only. */
  #restore() {
    const { topLine, topOffset } = this.#shown!.place;
    const { scrollDOM, state } = this.#view, { scrollLeft } = scrollDOM;
    this.#size = sizeOf(scrollDOM);
    this.#restored = -1;
    if (!scrollDOM.clientHeight) return;
    if (topLine === 0 && topOffset === 0) {
      scrollDOM.scrollTop = 0;
      return;
    }
    // Heights are guesses until a line is drawn. So the line comes into view first, and then every measuring that
    // finds other heights corrects the position.
    const { from } = state.doc.line(topLine + 1);
    this.#view.dispatch({ effects: EditorView.scrollIntoView(from, { y: "start" }) });
    for (let tries = 0; tries < 5; tries++) {
      this.#measure();
      const block = this.#view.lineBlockAt(from);
      const { first, count } = linesOf(state.doc, block);
      const share = Math.min(1, Math.max(0, (topLine - first + topOffset) / count));
      const top = Math.round(this.#view.documentPadding.top + block.top + share * block.height);
      if (Math.abs(scrollDOM.scrollTop - top) < 1) break;
      scrollDOM.scrollTop = top;
    }
    scrollDOM.scrollLeft = scrollLeft;
    this.#restored = scrollDOM.scrollTop;
    // On the way there it may have been read from a view that was not there yet.
    this.#shown!.place = { topLine, topOffset };
  }

  /** Has the view do now what it would do before the next frame. Asking it for a height is what makes it. */
  #measure() {
    this.#view.requestMeasure();
    this.#view.lineBlockAtHeight(0);
  }

  #scrolled() {
    if (!this.#shown) return;
    this.#shown.place = this.#place();
    this.#fillBlank();
    this.#settleSoon();
  }

  /**
   * CodeMirror draws a very long line only near the view, with empty boxes of at most 2,000,000 px for the rest. In
   * a line longer than that, dragging the scroll bar can end inside a box, or behind one that has just become
   * smaller, where nothing would ever be drawn. The view then goes to the same share of the line.
   */
  #fillBlank() {
    const { lineWrapping, contentDOM, scrollDOM, state } = this.#view;
    if (lineWrapping) return;
    const view = scrollDOM.getBoundingClientRect(), range = document.createRange();
    for (const box of contentDOM.querySelectorAll(":scope > .cm-line > div:first-of-type")) {
      const drawn = box.parentElement!, { top, bottom } = drawn.getBoundingClientRect();
      if (bottom <= view.top || top >= view.bottom) continue;
      // An IMG is only what CodeMirror puts on each side of a box.
      const inView = Array.from(drawn.childNodes).filter((node) => {
        range.selectNode(node);
        const { left, right } = range.getBoundingClientRect();
        return node.nodeName !== "IMG" && left < view.right && right > view.left;
      });
      if (inView.some((node) => node.nodeName !== "DIV")) continue;
      const line = state.doc.lineAt(this.#view.posAtDOM(box));
      range.selectNodeContents(drawn);
      let { left, width } = range.getBoundingClientRect();
      if (!inView.length) {
        // The other lines simply end before the view does. Only the longest gives the scroll bar its length.
        if (line.length < longestLine(state.doc)) continue;
        width = scrollDOM.scrollWidth;
      }
      const share = Math.min(1, ((view.left + view.right) / 2 - left) / width);
      const effects = EditorView.scrollIntoView(line.from + Math.round(share * line.length), { x: "center" });
      this.#view.dispatch({ effects });
      return;
    }
  }

  #resized() {
    if (this.#shown && this.#size !== sizeOf(this.#view.scrollDOM)) this.#restore();
  }

  // MARK: Reports

  #settleSoon() {
    clearTimeout(this.#settling);
    this.#settling = setTimeout(() => this.#settle(), settledAfter);
  }

  #settle() {
    clearTimeout(this.#settling);
    if (!this.#shown) return;
    const view = this.view(this.#shown.id), report = JSON.stringify(view);
    if (report === this.#reported) return;
    this.#reported = report;
    this.#post({ type: "view", id: this.#shown.id, view });
  }

  #count() {
    clearTimeout(this.#counting);
    const { id, state } = this.#shown!;
    const isTex = this.#texFiles.has(id);
    if (isTex && !tex) {
      loadTex().then(() => { if (this.#shown?.id === id) this.#count(); }, () => {});
      return;
    }
    const pieces = countWords(state.doc, isTex ? tex!.prose() : undefined);
    let words = 0;
    const slice = () => {
      const end = performance.now() + countingSlice;
      while (performance.now() < end) {
        const piece = pieces.next();
        if (piece.done) {
          this.#post({ type: "stats", id, words });
          return;
        }
        words += piece.value;
      }
      this.#counting = setTimeout(slice);
    };
    this.#counting = setTimeout(slice, settledAfter);
  }
}

/** Preview draws several lines as one block. Empty ones around it are part of the block but take no space. */
function linesOf(doc: Text, block: { from: number; to: number }): { first: number; count: number } {
  let first = doc.lineAt(block.from).number, last = doc.lineAt(block.to).number;
  while (last > first && !doc.line(last).text.trim()) last--;
  while (first < last && !doc.line(first).text.trim()) first++;
  return { first: first - 1, count: last - first + 1 };
}

const sizeOf = ({ clientWidth, clientHeight }: HTMLElement) => `${clientWidth} ${clientHeight}`;

function longestLine(doc: Text): number {
  let longest = 0;
  for (const line of doc.iterLines()) longest = Math.max(longest, line.length);
  return longest;
}

const insertIndent: StateCommand = ({ state, dispatch }) => {
  if (state.readOnly) return false;
  if (state.selection.ranges.some((range) => !range.empty)) return indentMore({ state, dispatch });
  dispatch(state.update(state.replaceSelection(state.facet(indentUnit)), { userEvent: "input", scrollIntoView: true }));
  return true;
};

/**
 * Files are the app's to open. CodeMirror would read them, and put what they contain into whichever document is shown
 * by the time that is done.
 */
function refuseFiles(event: DragEvent | ClipboardEvent) {
  const data = "dataTransfer" in event ? event.dataTransfer : (event as ClipboardEvent).clipboardData;
  if (!data?.types.includes("Files")) return;
  // Text copied from some programs comes with a picture of it, which counts as a file. That is still text.
  if (event.type === "paste" && data.types.includes("text/plain")) return;
  event.preventDefault();
  event.stopPropagation();
  if (event.type !== "paste") data.dropEffect = "none";
}

/**
 * Before an input method puts its text in the place of the selection. Left to WebKit, which deletes across what is
 * not drawn of a long line, CodeMirror takes the wrong text for the unfinished one and draws the line wrong from
 * then on.
 */
function deleteSelection({ state, dispatch }: EditorView) {
  if (state.readOnly || state.selection.main.empty) return;
  dispatch(state.replaceSelection(""), { userEvent: "input.type", scrollIntoView: true });
}

// The colors are the system's, so they follow light, dark and the Mac's accent color by themselves. The selection
// is the system's own drawing for the same reason. index.html sets --margin.
const theme = EditorView.theme({
  "&": { height: "100%", backgroundColor: "var(--page)", color: "CanvasText" },
  "&.cm-focused": { outline: "none" },
} satisfies Record<string, Record<string, string>>);

const plainText = [lineNumbers(), EditorView.theme({
  ".cm-scroller": { fontFamily: "ui-monospace, monospace", fontSize: "13px", lineHeight: "1.5" },
  ".cm-content": {
    flex: "0 0 auto",
    marginRight: "auto",
    padding: "16px var(--margin) 16px 16px",
    caretColor: "-apple-system-control-accent",
  },
  ".cm-lineWrapping": { flex: "0 1 calc(760px + 16px + var(--margin))", minWidth: "0" },
  ".cm-line": { padding: "0" },
  ".cm-gutters": {
    marginLeft: "auto",
    minWidth: "var(--margin)",
    justifyContent: "flex-end",
    border: "none",
    backgroundColor: "var(--page)",
    color: "-apple-system-tertiary-label",
  },
} satisfies Record<string, Record<string, string>>)];
