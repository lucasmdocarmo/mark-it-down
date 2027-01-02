import { type EditorView, WidgetType } from "@codemirror/view";
import { addCodeButtons } from "../../render/code-buttons.ts";
import { languagesReady } from "../../render/code.ts";
import { isDiagram } from "../../render/diagrams/index.ts";
import { cancelDiagram, showDiagram } from "../../render/diagrams/show.ts";
import { parseBlock, renderParsed, type Parsed } from "../../render/markdown.ts";
import { drawMath } from "../../render/math.ts";
import { sanitize } from "../../render/sanitize.ts";
import { pictureOf } from "../../render/svg.ts";
import type { Body } from "./blocks.ts";
import { frontMatterEntries, readRows } from "./data.ts";
import { keep, release, showMedia } from "./media.ts";
import { zoomable } from "./zoom.ts";

// MARK: Blocks

const shown = new WeakMap<Element, { widget: LiveWidget; view: EditorView }>();
const sizes = new ResizeObserver((entries) => {
  const views = new Set<EditorView>();
  for (const { target } of entries) {
    const { widget, view } = shown.get(target) ?? {};
    if (widget && target.isConnected && widget.measured(target.getBoundingClientRect().height)) views.add(view!);
  }
  // CodeMirror then keeps the line at the top where it is.
  for (const view of views) view.requestMeasure();
});

/** A block that is drawn as a whole. It remembers how high it was, so that scrolling back to it doesn't jump. */
export abstract class LiveWidget extends WidgetType {
  #height = -1;

  /** For a block that has never been drawn. */
  protected abstract guess(): number;
  protected abstract draw(box: HTMLElement, view: EditorView): void;

  get estimatedHeight(): number {
    return this.#height < 0 ? this.guess() : this.#height;
  }

  measured(height: number): boolean {
    if (Math.abs(height - this.#height) < 0.5) return false;
    this.#height = height;
    return true;
  }

  toDOM(view: EditorView): HTMLElement {
    const box = document.createElement("div");
    box.className = "mid-block";
    this.fill(box, view);
    return box;
  }

  protected fill(box: HTMLElement, view: EditorView) {
    release(box);
    this.draw(box, view);
    shown.set(box, { widget: this, view });
    sizes.observe(box);
  }

  destroy(box: HTMLElement) {
    release(box);
    sizes.unobserve(box);
    shown.delete(box);
  }

  /** Text in it is selected, and its buttons work, as in any page. */
  ignoreEvent(): boolean {
    return true;
  }
}

const lineHeights: Record<string, number> = { code: 20, diagram: 20, math: 20, table: 37, "front-matter": 28, reference: 0 };

/** A block of Markdown as finished HTML. */
export class MarkupWidget extends LiveWidget {
  readonly body: Body;
  /** Which `details` the reader has opened. */
  #open: boolean[] | null = null;

  constructor(body: Body) {
    super();
    this.body = body;
  }

  eq(other: WidgetType): boolean {
    return other instanceof MarkupWidget && other.body === this.body;
  }

  protected guess(): number {
    const { kind, source } = this.body;
    const lineHeight = lineHeights[kind] ?? 26;
    return lineHeight && source.split("\n").length * lineHeight + 16;
  }

  /** The same place in the document with other text: what the reader opened stays open. */
  updateDOM(box: HTMLElement, view: EditorView, from: WidgetType): boolean {
    if (!(from instanceof MarkupWidget) || from.body.kind !== this.body.kind) return false;
    // CodeMirror also gives the box of a block that is out of sight to any other.
    if (from.body.line === this.body.line) this.#open ??= from.#open;
    this.fill(box, view);
    return true;
  }

  protected draw(box: HTMLElement, view: EditorView) {
    const parsed = parseBlock(this.body.source, this.body.context, this.body.line);
    box.dataset.kind = this.body.kind;
    box.replaceChildren(markup(this.body, parsed));
    showMedia(box, view);
    enableTasks(box, this.body.source, parsed);
    const codes = codeIn(box);
    this.#addColor(box, codes);
    for (const code of codes) addCodeButtons(code.parentElement!);
    drawDiagrams(box, view);
    void drawMath(box, this.body.context.macros);

    const details = [...box.querySelectorAll("details")];
    if (this.#open?.length === details.length) details.forEach((element, i) => { element.open = this.#open![i]; });
    details.forEach((element) => element.addEventListener("toggle", () => {
      this.#open = details.map(({ open }) => open);
    }));
  }

  /** The colors of code come when its language is loaded, and never so many at once that the page would stop. */
  #addColor(box: HTMLElement, codes: HTMLElement[]) {
    const ready = languagesReady();
    if (!ready || !codes.length) return;
    void ready.then(() => oneByOne(() => {
      if (!box.isConnected || shown.get(box)?.widget !== this) return;
      const parsed = parseBlock(this.body.source, this.body.context, this.body.line);
      const colored = codeIn(markup(this.body, parsed));
      if (colored.length === codes.length) codes.forEach((code, i) => code.replaceChildren(...colored[i].childNodes));
      this.#addColor(box, codes);
    }));
  }
}

const languageOf = (code: Element) => /(?:^|\s)language-(\S+)/.exec(code.className)?.[1] ?? "";

/** The code that stays code: neither a formula nor a diagram. */
function codeIn(root: ParentNode): HTMLElement[] {
  return [...root.querySelectorAll<HTMLElement>("pre > code")].filter((code) => {
    const language = languageOf(code);
    return language !== "math" && !isDiagram(language);
  });
}

/** Each diagram shows its source until it is drawn. */
function drawDiagrams(box: HTMLElement, view: EditorView) {
  for (const code of box.querySelectorAll<HTMLElement>("pre > code")) {
    const language = languageOf(code), pre = code.parentElement!;
    if (!isDiagram(language)) continue;
    const place = document.createElement("div");
    pre.replaceWith(place);
    place.append(pre);
    showDiagram(place, language, code.textContent, () => view.requestMeasure());
    keep(box, { release: () => cancelDiagram(place) });
  }
}

const jobs: (() => void)[] = [];

/** Each in its own turn, and after a long one a pause, so that the page can draw and scroll in between. */
function oneByOne(job: () => void) {
  const next = (pause: number) => setTimeout(() => {
    const start = performance.now();
    try {
      jobs[0]();
    } finally {
      jobs.shift();
      if (jobs.length) next(performance.now() - start > 10 ? 30 : 0);
    }
  }, pause);
  if (jobs.push(job) === 1) next(0);
}

/** A block's content, safe to put into the page. */
export function markup({ kind, source }: Body, parsed: Parsed): DocumentFragment {
  const entries = kind === "front-matter" ? frontMatterEntries(source) : null;
  if (entries?.length) {
    const rows = entries.map(([name, value]) => `<tr><th scope="row">${escape(name)}</th><td>${escape(value)}</td></tr>`);
    return sanitize(`<table class="front-matter"><tbody>${rows.join("")}</tbody></table>`);
  }
  const content = sanitize(renderParsed(parsed));
  if (canBeEmpty.has(kind) && isEmpty(content) && !isMeantToBeInvisible(source)) return sourceOf(source);
  for (const picture of content.querySelectorAll("img")) if (!picture.alt) nameByFile(picture);
  return content;
}

const canBeEmpty = new Set(["html", "paragraph", "unused-note"]);

function isEmpty(content: DocumentFragment): boolean {
  return !content.textContent.trim() && !content.querySelector("img, picture, video, audio, svg, input, hr, table");
}

/** Nothing but comments, line breaks, and empty elements that are only there to be led to. */
function isMeantToBeInvisible(source: string): boolean {
  const attribute = /\s+(?:id|name)\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'<>=`]+)/.source;
  const target = new RegExp(`<([a-z][\\w-]*)(?:${attribute})+\\s*>(?:\\s*</\\1\\s*>)?`, "gi");
  // One that is never closed is no comment. It reaches to the end, so that the search doesn't begin again after it.
  const left = source.replace(/<!--[^]*?(-->|$)/g, (_, end: string) => end ? "" : "<!--");
  const breaks = /<(p|div)\b[^<>]*>(?:\s*<br\s*\/?>)+\s*<\/\1\s*>/gi;
  return !left.replace(breaks, "").replace(/<br\s*\/?>/gi, "").replace(target, "").trim();
}

/** For what draws nothing, such as a comment that is never closed: the reader has to know that there is something. */
function sourceOf(source: string): DocumentFragment {
  const content = document.createDocumentFragment();
  const code = content.appendChild(document.createElement("pre"));
  code.className = "mid-source";
  code.textContent = source;
  return content;
}

/** A picture without words shows its file's name for as long as it isn't loaded. */
function nameByFile(picture: HTMLImageElement) {
  const address = picture.dataset.src ?? "";
  const name = address.split(/[?#]/)[0].split("/").filter(Boolean).at(-1) ?? "Picture";
  try {
    picture.alt = decodeURIComponent(name);
  } catch {
    picture.alt = name;
  }
  picture.classList.add("mid-unnamed");
}

const escape = (text: string) => text.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;");

// MARK: Tasks

/** Where in its block the letter in the brackets of a checkbox is. */
const taskOffsets = new WeakMap<Element, number>();
export const taskOffset = (box: Element) => taskOffsets.get(box);

function enableTasks(box: HTMLElement, source: string, { tokens }: Parsed) {
  const boxes = box.querySelectorAll<HTMLInputElement>("input.task-list-item-checkbox");
  if (!boxes.length) return;
  const lines = source.split("\n");
  const offsets: number[] = [];
  tokens.forEach(({ type, children, map }, i) => {
    if (type !== "inline" || children![0]?.type !== "html_inline" || tokens[i - 2]?.type !== "list_item_open") return;
    const signs = /^(?:[\s>]|[-+*](?=\s)|\d{1,9}[.)](?=\s))*\[(?=[ xX]\])/.exec(lines[map![0]]);
    if (!signs || !children![0].content.includes("task-list-item-checkbox")) return;
    offsets.push(lines.slice(0, map![0]).join("\n").length + (map![0] ? 1 : 0) + signs[0].length);
  });
  // A document can write such boxes itself. Then nobody can tell which is which, and none of them works.
  if (offsets.length !== boxes.length) return;
  boxes.forEach((element, i) => {
    element.disabled = false;
    taskOffsets.set(element, offsets[i]);
  });
}

// MARK: Inside a line

/** Text in the place of its source: a letter for its name, or a number that leads to its note. */
export class GlyphWidget extends WidgetType {
  readonly text: string;
  readonly look: "glyph" | "marker";
  readonly address: string | undefined;
  constructor(text: string, look: "glyph" | "marker", address?: string) {
    super();
    this.text = text;
    this.look = look;
    this.address = address;
  }
  eq(other: WidgetType): boolean {
    return other instanceof GlyphWidget && other.text === this.text && other.look === this.look && other.address === this.address;
  }
  toDOM(): HTMLElement {
    const element = document.createElement(this.address ? "sup" : "span");
    element.className = `mid-${this.look}`;
    if (this.address) {
      const link = element.appendChild(document.createElement("a"));
      link.setAttribute("role", "link");
      link.tabIndex = 0;
      link.dataset.address = this.address;
      link.textContent = this.text;
    } else {
      element.textContent = this.text;
      if (this.look === "marker" && !this.text.endsWith(".")) element.dataset.bullet = this.text;
    }
    return element;
  }
  ignoreEvent(): boolean {
    return false;
  }
}

export class CheckboxWidget extends WidgetType {
  readonly checked: boolean;
  constructor(checked: boolean) {
    super();
    this.checked = checked;
  }
  eq(other: WidgetType): boolean {
    return other instanceof CheckboxWidget && other.checked === this.checked;
  }
  toDOM(): HTMLElement {
    const box = document.createElement("input");
    box.type = "checkbox";
    box.className = "task-list-item-checkbox";
    box.checked = this.checked;
    return box;
  }
}

// MARK: Whole files

/** An SVG file as a picture. In an `<img>` it can neither run nor load anything, and `pictureOf` refuses the slow ones. */
export class PictureWidget extends LiveWidget {
  readonly #source: string;
  constructor(source: string) {
    super();
    this.#source = source;
  }
  eq(other: WidgetType): boolean {
    return other instanceof PictureWidget && other.#source === this.#source;
  }
  protected guess(): number {
    return 300;
  }
  protected draw(box: HTMLElement) {
    box.dataset.kind = "picture";
    const refuse = () => box.replaceChildren(
      note("This picture can’t be shown: it has a mistake in it, or it is too large. Contents shows its text."),
    );
    const content = pictureOf(this.#source);
    if (!content) return refuse();
    const picture = document.createElement("img");
    picture.className = "mid-drawing";
    const address = URL.createObjectURL(content);
    keep(box, { release: () => URL.revokeObjectURL(address) });
    picture.onload = () => zoomable(picture, "");
    picture.onerror = refuse;
    picture.src = address;
    box.replaceChildren(picture);
  }
}

const mostRows = 5_000, mostColumns = 200, rowsAtOnce = 50, rowHeight = 32;

/** A file of comma or tab separated text as a table. */
export class TableWidget extends LiveWidget {
  readonly #source: string;
  readonly #separator: string;
  constructor(source: string, separator: string) {
    super();
    this.#source = source;
    this.#separator = separator;
  }
  eq(other: WidgetType): boolean {
    return other instanceof TableWidget && other.#source === this.#source;
  }
  protected guess(): number {
    return Math.min(mostRows, this.#source.split("\n").length) * rowHeight;
  }
  protected draw(box: HTMLElement) {
    box.dataset.kind = "data";
    const { rows, total, columns } = readRows(this.#source, this.#separator, mostRows);
    const width = Math.min(columns, mostColumns);
    const widths = Array.from({ length: width }, (_, i) =>
      rows.reduce((widest, row) => Math.max(widest, Math.min(row[i]?.length ?? 0, 40)), 3) + 3);

    // Many tables that look like one: of those out of sight, WebKit has nothing to lay out.
    const all = document.createElement("div");
    all.className = "mid-rows";
    all.style.width = `${widths.reduce((sum, each) => sum + each, 0)}ch`;
    const parts: { place: HTMLElement; first: number }[] = [];
    for (let first = 0; first < rows.length; first += rowsAtOnce) {
      const place = document.createElement("div");
      place.style.containIntrinsicBlockSize = `auto ${Math.min(rowsAtOnce, rows.length - first) * rowHeight}px`;
      all.append(place);
      parts.push({ place, first });
    }
    const scroller = document.createElement("div");
    scroller.className = "mid-scroller";
    scroller.append(all);
    box.replaceChildren(scroller);
    if (total > rows.length || columns > width) {
      const count = (number: number) => number.toLocaleString("en");
      const cut = [
        total > rows.length ? `the first ${count(rows.length)} of ${count(total)} rows` : "",
        columns > width ? `the first ${count(width)} of ${count(columns)} columns` : "",
      ];
      box.prepend(note(`This table shows ${cut.filter(Boolean).join(" and ")}. Contents shows everything.`));
    }

    const fill = () => {
      const end = performance.now() + 15;
      do {
        const part = parts.shift();
        if (!part) return;
        const cells = rows.slice(part.first, part.first + rowsAtOnce).map((row, i) => {
          const tag = part.first + i === 0 ? "th" : "td";
          return `<tr>${widths.map((_, c) => `<${tag}>${escape(row[c] ?? "")}</${tag}>`).join("")}</tr>`;
        });
        const table = sanitize(`<table><tbody>${cells.join("")}</tbody></table>`).firstElementChild!;
        const group = document.createElement("colgroup");
        for (const each of widths) group.appendChild(document.createElement("col")).style.width = `${each}ch`;
        table.prepend(group);
        part.place.append(table);
      } while (performance.now() < end);
      setTimeout(() => { if (box.isConnected) fill(); });
    };
    fill();
  }
}

function note(text: string): HTMLElement {
  const element = document.createElement("p");
  element.className = "mid-note";
  element.textContent = text;
  return element;
}
