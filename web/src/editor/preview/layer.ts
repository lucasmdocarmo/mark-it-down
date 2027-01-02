import { isolateHistory } from "@codemirror/commands";
import { type LanguageDescription, LanguageDescription as Languages, syntaxHighlighting } from "@codemirror/language";
import { languages } from "@codemirror/language-data";
import {
  Annotation, Compartment, EditorState, type Extension, type Range, RangeSetBuilder, StateEffect, StateField, type Text,
} from "@codemirror/state";
import { Decoration, type DecorationSet, EditorView, showPanel, ViewPlugin, type WidgetType } from "@codemirror/view";
import { classHighlighter } from "@lezer/highlight";
import { parseBlock } from "../../render/markdown.ts";
import { writeMath } from "../../render/math.ts";
import { fromDisk, hasLongLine, relayout } from "../documents.ts";
import { currentMatch } from "../find.ts";
import { type Block, type Body, type Plan, Planner } from "./blocks.ts";
import { listen } from "./events.ts";
import { type Host, host } from "./host.ts";
import { showAddresses } from "./hover.ts";
import type { Span, TextLine } from "./inline.ts";
import { followLinks } from "./links.ts";
import { mediaInPreview } from "./media.ts";
import { codeTheme, markdownTheme, page, plainTheme } from "./theme.ts";
import { CheckboxWidget, GlyphWidget, markup, MarkupWidget, PictureWidget, TableWidget, taskOffset } from "./widgets.ts";
import { zoomPictures } from "./zoom.ts";

/** Longer documents start as plain text. */
const longDocument = 5_000_000;
/** Milliseconds. How long a document may be read before it is shown, and how long at a time after that. */
const atOnce = 40, atATime = 20;

/** The Preview of one file. It outlives switching to Contents and back, so what was read and measured stays known. */
export class Preview {
  readonly #kind: string;
  readonly #host: Host;
  readonly #planner = new Planner();
  #formatted = false;

  /** `kind` as the app names it: `markdown`, `plain`, `svg`, `code:Python`, `table:,`. */
  constructor(kind: string, file: Host) {
    this.#kind = kind;
    this.#host = file;
  }

  /** What makes the editor show Preview. Without it, nothing of Preview is there. */
  layer(doc: Text): Extension {
    if (doc.length <= longDocument || this.#formatted || !/^(?:markdown|code|table)/.test(this.#kind)) {
      return [locked, page, this.#content(doc)];
    }
    const content = new Compartment();
    const format = (view: EditorView) => {
      this.#formatted = true;
      view.dispatch({ effects: content.reconfigure(this.#content(view.state.doc)), annotations: relayout.of(true) });
    };
    return [locked, page, content.of([plainTheme, showPanel.of((view) => ({ top: true, dom: formatPanel(() => format(view)) }))])];
  }

  #content(doc: Text): Extension {
    const [name, detail] = [this.#kind.split(":", 1)[0], this.#kind.slice(this.#kind.indexOf(":") + 1)];
    switch (name) {
      case "markdown": return [
        markdownTheme, mediaInPreview, EditorView.lineWrapping, host.of(this.#host), markdown(this.#planner), zoomPictures, showAddresses,
      ];
      case "svg": return [markdownTheme, zoomPictures, whole((text) => new PictureWidget(text))];
      case "table": return [markdownTheme, whole((text) => new TableWidget(text, detail))];
      case "code": return hasLongLine(doc) ? codeTheme : [codeTheme, coloring(detail)];
      default: return plainTheme;
    }
  }
}

function formatPanel(format: () => void): HTMLElement {
  const panel = document.createElement("div");
  panel.className = "mid-large";
  const text = panel.appendChild(document.createElement("span"));
  text.textContent = "This file is large, so it is shown as plain text.";
  const button = panel.appendChild(document.createElement("button"));
  button.textContent = "Format";
  button.onclick = format;
  return panel;
}

// MARK: Not typed in

/** Marks the one change that Preview makes itself. */
const ticked = Annotation.define<true>();

const locked: Extension = [
  EditorView.editable.of(false),
  // It still has the focus, for scrolling and copying with the keyboard.
  EditorView.contentAttributes.of({ tabindex: "0" }),
  // `readOnly` stays what the app has set for the file, and has its own filter.
  EditorState.changeFilter.of((tr) => tr.annotation(ticked) === true || tr.annotation(fromDisk) === true
    || tr.isUserEvent("undo") || tr.isUserEvent("redo")),
  listen({
    dragstart: refuse,
    dragover: refuse,
    drop: refuse,
    paste: refuse,
    cut: refuse,
    // Without a cursor on screen, keys scroll as in any page. CodeMirror gets only shortcuts.
    keydown: (event) => { if (!event.metaKey) event.stopPropagation(); },
  }),
];

function refuse(event: Event) {
  event.preventDefault();
  event.stopPropagation();
}

// MARK: Markdown

interface Shown {
  /** Null until the document has been read for the first time. */
  plan: Plan | null;
  decorations: DecorationSet;
  /** Not null while the document, or a change to it, is still being read. */
  work: Generator<void, Read> | null;
}
type Read = Pick<Shown, "plan" | "decorations">;

const read = StateEffect.define<{ work: Shown["work"]; result: Read }>();

function markdown(planner: Planner): Extension {
  const begin = (state: EditorState, before: Read): Shown => {
    const work = readDocument(planner, state.doc.toString());
    const result = run(work, atOnce);
    return result ? { ...result, work: null } : { ...before, work };
  };
  const field = StateField.define<Shown>({
    create: (state) => begin(state, { plan: null, decorations: Decoration.none }),
    update(shown, tr) {
      if (tr.docChanged) return begin(tr.state, { plan: shown.plan, decorations: shown.decorations.map(tr.changes) });
      for (const effect of tr.effects) {
        if (effect.is(read) && effect.value.work === shown.work) return { ...effect.value.result, work: null };
      }
      return shown;
    },
    provide: (field) => EditorView.decorations.from(field, ({ decorations }) => decorations),
  });

  const reader = ViewPlugin.define((view) => {
    let timer = 0;
    const step = () => {
      timer = 0;
      const { work } = view.state.field(field);
      const result = work && run(work, atATime);
      if (result) view.dispatch({ effects: read.of({ work, result }), annotations: relayout.of(true) });
      else goOn();
    };
    const goOn = () => {
      if (!timer && view.state.field(field).work) timer = setTimeout(step);
    };
    goOn();
    return { update: goOn, destroy: () => clearTimeout(timer) };
  });

  return [
    field, reader, showMatch((state) => state.field(field).plan),
    followLinks((view) => view.state.field(field).plan),
    listen({
      click: (event, view) => tick(event, view, view.state.field(field)),
      copy: (event, view) => copy(event, view, view.state.field(field).plan),
      contextmenu: offerFormula,
    }),
  ];
}

/**
 * Marks the block that the match the reader is at lies in, if it is drawn as a whole: there the text itself, which
 * carries the usual mark, is not in the page.
 */
function showMatch(planOf: (state: EditorState) => Plan | null): Extension {
  return ViewPlugin.define((view) => {
    let marked: Element | null = null;
    const find = () => {
      const match = currentMatch(view.state);
      const block = match && planOf(view.state)?.blocks.find(({ from, to }) => from <= match.to && to >= match.from);
      if (!block || block.body.text) return null;
      return [...view.contentDOM.querySelectorAll(":scope > .mid-block")].find((box) => view.posAtDOM(box) === block.start) ?? null;
    };
    const show = () => view.requestMeasure({
      key: show,
      read: find,
      write: (found) => {
        if (found === marked) return;
        marked?.classList.remove("mid-found");
        found?.classList.add("mid-found");
        marked = found;
      },
    });
    show();
    // The view gives a box to another block when it scrolls, so any update can move the mark.
    return { update: () => { if (marked || currentMatch(view.state)) show(); }, destroy: () => marked?.classList.remove("mid-found") };
  });
}

function run<T>(work: Generator<void, T>, milliseconds: number): T | null {
  const end = performance.now() + milliseconds;
  do {
    const step = work.next();
    if (step.done) return step.value;
  } while (performance.now() < end);
  return null;
}

function* readDocument(planner: Planner, text: string): Generator<void, Read> {
  const plan = yield* planner.plan(text);
  const builder = new RangeSetBuilder<Decoration>();
  for (const block of plan.blocks) {
    decorate(block, builder);
    yield;
  }
  return { plan, decorations: builder.finish() };
}

const hidden = Decoration.replace({});
const parts = new WeakMap<Body, Decoration | Range<Decoration>[]>();

function decorate(block: Block, builder: RangeSetBuilder<Decoration>) {
  const { body, start, from, to, end } = block;
  let part = parts.get(body);
  if (!part) parts.set(body, part = body.text ? textParts(body) : Decoration.replace({ widget: new MarkupWidget(body), block: true }));
  if (part instanceof Decoration) {
    // An empty document has nothing to replace, and no block either.
    builder.add(start, end, part);
    return;
  }
  part.forEach(({ from: a, to: b, value }, i) => {
    // The empty lines before the first block belong to its first line.
    if (i === 1 && start < from) builder.add(start, from, hidden);
    builder.add(i ? from + a : start, i ? from + b : start, value);
  });
  if (part.length === 1 && start < from) builder.add(start, from, hidden);
  if (end > to) builder.add(to, end, hidden);
}

/** In the order that they lie in the text. The first is the look of the first line. */
function textParts({ text }: Body): Range<Decoration>[] {
  const { lines, spans } = text!;
  const ranges = lines.map((line, i) => lineLook(line, i === lines.length - 1).range(line.from));
  for (const span of spans) ranges.push(spanLook(span).range(span.from, span.to));
  return ranges.sort((a, b) => a.from - b.from || a.value.startSide - b.value.startSide);
}

const lineLooks = new Map<string, Decoration>();

function lineLook({ heading, quotes, lists, above, quotesAbove, rightToLeft }: TextLine, last: boolean): Decoration {
  const key = [heading, quotes, lists, above, quotesAbove, rightToLeft, last].join();
  let look = lineLooks.get(key);
  if (!look) {
    const names = [heading && `mid-h${heading}`, quotes && "mid-quote", lists && "mid-list", last && "mid-last"];
    const numbers = { "--quotes": quotes, "--lists": lists, "--above": `${above}px`, "--quotes-above": quotesAbove };
    look = Decoration.line({
      class: names.filter(Boolean).join(" "),
      attributes: {
        style: Object.entries(numbers).map(([name, value]) => `${name}: ${value}`).join("; "),
        ...(heading ? { role: "heading", "aria-level": String(heading) } : {}),
        ...(rightToLeft ? { dir: "rtl" } : {}),
      },
    });
    lineLooks.set(key, look);
  }
  return look;
}

const tags = {
  em: "em", strong: "strong", s: "s", sub: "sub", sup: "sup", mark: "mark", ins: "ins", code: "code", link: "a", abbr: "abbr",
};

// What a document says gets into attributes here only as an address or title that nothing reads as HTML, and that
// goes nowhere by itself: the link has no `href`.
function spanLook(span: Span): Decoration {
  switch (span.type) {
    case "hide": return hidden;
    case "marker": return Decoration.replace({ widget: new GlyphWidget(span.text, "marker") });
    case "checkbox": return Decoration.replace({ widget: new CheckboxWidget(span.checked) });
    case "text": return Decoration.replace({ widget: new GlyphWidget(span.text, "glyph", span.address) });
    case "mark": {
      const attributes: Record<string, string> = {};
      if (span.title) attributes.title = span.title;
      if (span.look === "link") Object.assign(attributes, { role: "link", tabindex: "0", "data-address": span.address ?? "" });
      return Decoration.mark({ tagName: tags[span.look], attributes });
    }
  }
}

// MARK: Checkboxes

/** One letter changes, the one in the brackets, and it can be undone like any other change. */
function tick(event: MouseEvent, view: EditorView, { plan, work }: Shown) {
  const box = event.target as Element;
  if (!box.matches("input.task-list-item-checkbox")) return;
  // What it shows comes from the text, which stays as it is in a read-only file.
  event.preventDefault();
  const whole = box.closest(".mid-block");
  let position = view.posAtDOM(whole ?? box) + 1;
  if (whole) {
    // What is drawn, and the plan, belong to the text before the change that is still being read.
    if (work) return;
    const block = plan?.blocks.find(({ start }) => start === position - 1), offset = taskOffset(box);
    if (!block || offset === undefined) return;
    position = block.from + offset;
  }
  const written = /^\[([ xX])\]$/.exec(view.state.sliceDoc(position - 1, position + 2))?.[1];
  if (!written) return;
  view.dispatch({
    changes: { from: position, to: position + 1, insert: written === " " ? "x" : " " },
    annotations: [ticked.of(true), isolateHistory.of("full")],
  });
}

// MARK: Copying

function copy(event: ClipboardEvent, view: EditorView, plan: Plan | null) {
  if (copyFormulas(event)) return;
  const { from, to } = view.state.selection.main;
  // What is selected inside one block, WebKit copies as it is shown.
  if (!plan || from === to || !event.clipboardData || (event.target as Element).closest?.(".mid-block")) return;
  refuse(event);
  event.clipboardData.setData("text/plain", readableText(plan, from, to));
}

const drawnFormula = "[data-tex]";
const elementOf = (node: Node) => node instanceof Element ? node : node.parentElement;

/**
 * Drawn formulas copy as nothing that could be typed again. A selection inside one block that touches one gets their
 * LaTeX in their place, with the dollar signs. Any other is copied as WebKit does it.
 */
function copyFormulas(event: ClipboardEvent): boolean {
  const selection = document.getSelection();
  if (!selection?.rangeCount || selection.isCollapsed || !event.clipboardData) return false;
  const range = selection.getRangeAt(0).cloneRange();
  // A formula of which only a part is selected counts as a whole.
  const first = elementOf(range.startContainer)?.closest(drawnFormula);
  const last = elementOf(range.endContainer)?.closest(drawnFormula);
  if (first) range.setStartBefore(first);
  if (last) range.setEndAfter(last);
  if (!elementOf(range.commonAncestorContainer)?.closest(".mid-block")) return false;
  const place = document.createElement("div");
  place.append(range.cloneContents());
  const formulas = place.querySelectorAll<HTMLElement>(drawnFormula);
  if (!formulas.length) return false;
  for (const formula of formulas) {
    const text = document.createElement(formula.localName);
    text.textContent = formula.dataset.tex!;
    // Its line ends are kept, so that a `%` comment does not take what follows.
    text.style.whiteSpace = "pre";
    formula.replaceWith(text);
  }
  // Only in the page does it have lines.
  Object.assign(place.style, { position: "fixed", insetInlineStart: "-10000px", width: "760px" });
  document.body.append(place);
  refuse(event);
  event.clipboardData.setData("text/plain", place.innerText.trim());
  place.remove();
  return true;
}

/** For "Copy as LaTeX" in the menu that the app is about to open. */
function offerFormula(event: MouseEvent, view: EditorView) {
  const latex = (event.target as Element).closest?.<HTMLElement>(drawnFormula)?.dataset.tex;
  const file = view.state.facet(host);
  if (latex && file) file.post({ type: "formula", id: file.id, latex });
}

/** What the reader sees between two places, without the signs of Markdown. */
function readableText({ blocks }: Plan, from: number, to: number): string {
  // Finished HTML says what it reads as only while it is in the page. A little at a time, because HTML can be much
  // longer than its source.
  const place = document.body.appendChild(document.createElement("div"));
  Object.assign(place.style, { position: "fixed", insetInlineStart: "-10000px", width: "760px" });
  const pieces = blocks.filter((block) => block.from < to && block.to > from).map(({ body, from: start }) => {
    if (body.text) return visibleText(body, Math.max(0, from - start), Math.min(body.source.length, to - start));
    place.replaceChildren(markup(body, parseBlock(body.source, body.context, body.line)));
    writeMath(place);
    return place.innerText.trim();
  });
  place.remove();
  return pieces.filter(Boolean).join("\n\n");
}

function visibleText({ source, text }: Body, from: number, to: number): string {
  let result = "", at = from;
  const depthAt = (offset: number) => text!.lines.findLast((line) => line.from <= offset)?.lists ?? 0;
  for (const span of text!.spans.filter(({ type }) => type !== "mark").sort((a, b) => a.from - b.from)) {
    if (span.to <= from) continue;
    if (span.from >= to) break;
    result += source.slice(at, Math.max(at, span.from));
    at = Math.min(to, span.to);
    if (span.type === "text") result += span.text;
    if (span.type === "checkbox") result += span.checked ? "☑" : "☐";
    if (span.type === "marker") result += `${"  ".repeat(depthAt(span.from) - 1)}${span.text} `;
  }
  return result + source.slice(at, to);
}

// MARK: Other files

/** The whole file as one widget. */
function whole(widget: (text: string) => WidgetType): Extension {
  const show = ({ doc }: EditorState) => doc.length
    ? Decoration.set(Decoration.replace({ widget: widget(doc.toString()), block: true }).range(0, doc.length))
    : Decoration.none;
  return StateField.define<DecorationSet>({
    create: show,
    update: (decorations, tr) => tr.docChanged ? show(tr.state) : decorations,
    provide: (field) => EditorView.decorations.from(field),
  });
}

/** Colors for source code. CodeMirror reads it in small pieces, only as far as it is in view. */
function coloring(name: string): Extension {
  const found: LanguageDescription | null = Languages.matchLanguageName(languages, name, false);
  if (!found) return [];
  const language = new Compartment();
  return [
    syntaxHighlighting(classHighlighter),
    language.of(found.support ?? []),
    ViewPlugin.define((view) => {
      let gone = false;
      // One that can't be loaded stays plain.
      if (!found.support) {
        found.load().then((support) => { if (!gone) view.dispatch({ effects: language.reconfigure(support) }); }, () => {});
      }
      return { destroy: () => { gone = true; } };
    }),
  ];
}
