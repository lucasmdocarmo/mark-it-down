import { alert } from "@mdit/plugin-alert";
import MarkdownIt, { type Env as BaseEnv, type StateBlock, type StateCore, type Token } from "markdown-it";
import abbreviations from "markdown-it-abbr";
import definitionLists from "markdown-it-deflist";
import { full as emoji } from "markdown-it-emoji";
import footnotes from "markdown-it-footnote";
import inserted from "markdown-it-ins";
import marked from "markdown-it-mark";
import subscript from "markdown-it-sub";
import superscript from "markdown-it-sup";
import { highlight } from "./code.ts";
import { headingText, noteKey, type Heading, type RenderContext } from "./context.ts";
import { math } from "./math-rules.ts";
import { comment, isTag, tagsOf } from "./tags.ts";

/** What markdown-it and its plugins pass around while reading one text. */
export interface Env extends BaseEnv {
  references: NonNullable<BaseEnv["references"]>;
  /** `refs` has the labels with a ":" in front, and so has `abbreviations`. */
  footnotes: { refs: Record<string, number>; list?: { label?: string; content?: string; tokens?: Token[] }[] };
  abbreviations: Record<string, string>;
  /** The document's line that the text starts at. */
  line: number;
  document?: Lookups;
  /** How many `[TOC]` the context didn't know. */
  newContents?: number;
}

/** What the footnote plugin writes on its tokens. `id` is the note's number, counted from 0. */
export const noteOf = (token: Token) => token.meta as { label: string; id: number; subId: number };

/**
 * The one parser. Diagrams need nothing: they arrive on the page as `pre > code.language-…`, to be drawn there after
 * `sanitize`. So do formulas, see math-rules.ts.
 */
export const md = new MarkdownIt({ html: true, breaks: true, linkify: true, highlight })
  .use(math)
  .use(footnotes)
  .use(definitionLists)
  .use(abbreviations)
  .use(inserted)
  .use(marked)
  .use(subscript)
  .use(superscript)
  .use(emoji, { shortcuts: {} })
  .use(alert, { titleRenderer: (tokens, i) => `<p class="markdown-alert-title">${alertTitle(tokens[i].markup)}</p>\n` });

// `sanitize` decides which addresses are allowed. Refused here, a link would show as its source.
md.validateLink = () => true;

// Bare links as on GitHub: "README.md" is a file there, not a site, though ".md" is a country.
md.linkify.set({ fuzzyLink: false }).add("//", null).add("ftp:", null).add("www.", {
  validate: (text, pos, self) => Math.max(0, self.testSchemaAt(`http://www.${text.slice(pos)}`, "http:", 5) - 6),
  normalize: (match) => { match.url = `http://${match.url}`; },
});

md.block.ruler.before("table", "front_matter", frontMatterRule);
md.block.ruler.before("lheading", "toc", tocRule);
md.core.ruler.at("footnote_tail", placeNotes);
md.core.ruler.after("inline", "finish_blocks", finishBlocks);
// markdown-it's own rule, which limits the addresses that references may add to a text, so that a small file can't
// grow without end. A block rendered alone gets room for each address of its document once.
md.core.ruler.at("inline", ({ tokens, src, env }) => {
  env.referenceBudget = Math.max(100_000, src.length, (env as Env).document?.referencesLength ?? 0);
  for (const { type, content, children } of tokens) if (type === "inline") md.inline.parse(content, md, env, children!);
});

function alertTitle(kind: string): string {
  return kind[0].toUpperCase() + kind.slice(1);
}

const rules = md.renderer.rules;
rules.front_matter = (tokens, i) => {
  const { info, content } = tokens[i];
  const code = highlight(content, info) || md.utils.escapeHtml(content);
  return `<pre class="front-matter"><code class="language-${info}">${code}</code></pre>\n`;
};
rules.html_inline = (tokens, i) => withoutUnknownTags(tokens[i].content);
rules.html_block = (tokens, i) => {
  const { content } = tokens[i];
  const { value: first } = tagsOf(content).next();
  if (!first || isTag(first.name) || content.slice(0, first.from).trim()) return withoutUnknownTags(content);
  const component = content.trimEnd();
  // An end alone is a mistake to the grammar, which would mark it red.
  return `<pre><code class="language-jsx">${(!first.closes && highlight(component, "jsx")) || md.utils.escapeHtml(component)}</code></pre>\n`;
};
rules.toc = (tokens, i, _options, env) => contentsFor(tokens[i], env as Env);
rules.footnote_caption = (tokens, i) => String(noteOf(tokens[i]).id + 1);
rules.footnote_block_open = () => `<section class="footnotes">\n<ol class="footnotes-list">\n`;
rules.footnote_open = (tokens, i) => {
  const number = noteOf(tokens[i]).id + 1;
  return `<li id="fn${number}" value="${number}" class="footnote-item">`;
};

/**
 * Shows tags that don't exist as text: `sanitize` would drop them, and the reader would never know. Comments go here
 * already, because WebKit takes quadratic time to read many of them.
 */
function withoutUnknownTags(html: string): string {
  let result = "", done = 0;
  for (const { name, from, to } of tagsOf(html)) {
    if (isTag(name) && name !== comment) continue;
    result += html.slice(done, from) + (name === comment ? "" : md.utils.escapeHtml(html.slice(from, to)));
    done = to;
  }
  return result + html.slice(done);
}

/**
 * One block, or a whole document, as HTML that is NOT safe yet: only `sanitize` may bring it into the page.
 * `line` is the document's line that `source` starts at. Front matter exists at line 0 only, and with it a repeated
 * heading gets its own id. A note is shown where its definition is, so at the end when `source` is everything.
 */
export function renderBlock(source: string, ctx: RenderContext, line = 0): string {
  return renderParsed(parseBlock(source, ctx, line));
}

export interface Parsed {
  tokens: Token[];
  env: Env;
}

/** The first half of `renderBlock`, for whoever also needs to know which line is what. */
export function parseBlock(source: string, ctx: RenderContext, line = 0): Parsed {
  const document = lookups(ctx);
  const env: Env = {
    // On top of the document's, so that a block never changes the context.
    references: Object.create(ctx.refs),
    footnotes: { refs: Object.create(document.notes) },
    abbreviations: { ...document.abbreviations },
    line,
    document,
  };
  return { tokens: md.parse(source, env), env };
}

/** The second half. This HTML is not safe yet either. */
export function renderParsed({ tokens, env }: Parsed): string {
  return md.renderer.render(tokens, md.options, env);
}

interface Lookups {
  notes: Record<string, number>;
  numbers: Map<string, number>;
  abbreviations: Record<string, string>;
  referencesLength: number;
  /** Made on first use. */
  tableOfContents?: string;
  headings: Heading[];
  /** Which `[TOC]`, counted from 0, is on a line. */
  contentsAt: Map<number, number>;
  headingAt: Map<number, Heading>;
  headingOf: Map<string, Heading>;
}

const known = new WeakMap<RenderContext, Lookups>();

function lookups(ctx: RenderContext): Lookups {
  let found = known.get(ctx);
  if (!found) {
    const keys = [...ctx.footnotes.keys()];
    found = {
      notes: Object.fromEntries(keys.map((key) => [`:${key}`, -1])),
      numbers: new Map(keys.map((key, i) => [key, i + 1])),
      abbreviations: Object.fromEntries([...ctx.abbreviations].map(([key, title]) => [`:${key}`, title])),
      referencesLength: Object.values(ctx.refs)
        .reduce((sum, { href, title }) => sum + href.length + (title?.length ?? 0), 0),
      headings: ctx.headings,
      contentsAt: new Map(ctx.contents.map((line, i) => [line, i])),
      headingAt: new Map(ctx.headings.map((heading) => [heading.line, heading])),
      headingOf: new Map(ctx.headings.toReversed().map((heading) => [heading.text, heading])),
    };
    known.set(ctx, found);
  }
  return found;
}

/** The front matter that `text`, a whole document, starts with, and the number of lines it takes. */
export function frontMatter(text: string): { language: "yaml" | "toml" | "json"; body: string; lines: number } | null {
  const marked = /^(---|\+\+\+)[ \t]*\n([\s\S]*?)\n(---|\+\+\+|\.\.\.)[ \t]*(?:\n|$)/.exec(text);
  if (marked) {
    const [all, open, body, close] = marked;
    const lines = all.trimEnd().split("\n").length;
    if (open === "+++") return close === open ? { language: "toml", body, lines } : null;
    // Two rules with text between them look the same but for the first entry. After an empty line, where such text
    // usually starts, that has to be a single word, and no other line may be empty.
    const isYaml = close !== "+++" && !/^[ \t]*\n(?:.*\n)*?[ \t]*(?:\n|$)/.test(body)
      && /^(?:(?:#.*\n)*[^\s#:][^:\n]*|(?:[ \t]*(?:#.*)?\n)*[^\s#:]+):(?:\s|$)/.test(body);
    return isYaml ? { language: "yaml", body, lines } : null;
  }
  const json = /^\{[ \t]*\n[\s\S]*?\n\}(?=[ \t]*(?:\n|$))/.exec(text)?.[0];
  if (!json) return null;
  try {
    JSON.parse(json);
  } catch {
    return null;
  }
  return { language: "json", body: json, lines: json.split("\n").length };
}

function frontMatterRule(state: StateBlock, start: number, _end: number, silent: boolean): boolean {
  if (start !== 0 || state.env.line !== 0 || state.level !== 0) return false;
  const found = frontMatter(state.src);
  if (!found) return false;
  if (silent) return true;
  const token = state.push("front_matter", "", 0);
  token.info = found.language;
  token.content = found.body;
  token.map = [0, found.lines];
  state.line = found.lines;
  return true;
}

/** `[TOC]` alone in its paragraph. */
function tocRule(state: StateBlock, start: number, end: number, silent: boolean): boolean {
  if (state.sCount[start] - state.blkIndent >= 4) return false;
  const text = state.src.slice(state.bMarks[start] + state.tShift[start], state.eMarks[start]).trimEnd();
  if (text !== "[TOC]" && text !== "[toc]") return false;
  if (start + 1 < end && !state.isEmpty(start + 1)) return false;
  if (silent) return true;
  const token = state.push("toc", "", 0);
  token.content = text;
  token.map = [start, start + 1];
  state.line = start + 1;
  return true;
}

/** Characters of HTML that all tables of contents of a document may take. */
const contentsLimit = 1_000_000;

/**
 * A small file with many headings and many `[TOC]` would otherwise grow without end. The place in the document decides
 * and not what was rendered before, so that a block rendered alone, or again, gives the same.
 */
function contentsFor(token: Token, env: Env): string {
  const document = env.document!;
  let place = document.contentsAt.get(env.line + token.map![0]);
  if (place === undefined) {
    env.newContents = (env.newContents ?? 0) + 1;
    place = document.contentsAt.size + env.newContents - 1;
  }
  const html = document.tableOfContents ??= tableOfContents(document.headings);
  return html && html.length * (place + 1) <= contentsLimit ? html : `<p>${token.content}</p>\n`;
}

/** Empty if it would be too long. */
function tableOfContents(headings: Heading[]): string {
  let html = "";
  const open: number[] = [];
  for (const { level, text, slug } of headings) {
    if (html.length > contentsLimit) return "";
    while (open.length > 1 && open.at(-1)! > level) {
      html += "</li></ul>";
      open.pop();
    }
    if (!open.length || open.at(-1)! < level) {
      html += "<ul>";
      open.push(level);
    } else {
      html += "</li>";
      open[open.length - 1] = level;
    }
    const direction = isRightToLeft(text) ? ' dir="rtl"' : "";
    html += `<li${direction}><a href="#${encodeURIComponent(slug.toWellFormed())}">${md.utils.escapeHtml(text)}</a>`;
  }
  return `<nav class="toc">${html}${"</li></ul>".repeat(open.length)}</nav>\n`;
}

/** Ids on headings, boxes on tasks, alignment without a style, and the direction of right-to-left text. */
function finishBlocks(state: StateCore): void {
  const { line, document } = state.env as Env;
  const { tokens } = state;
  const lists: Token[] = [];
  for (let i = 0; i < tokens.length; i++) {
    const token = tokens[i];
    if (/^(?:bullet|ordered)_list_/.test(token.type)) {
      if (token.nesting > 0) lists.push(token);
      else lists.pop();
    } else if (token.type === "heading_open") {
      const { shown } = headingText(tokens[i + 1].children!);
      const here = document!.headingAt.get(line + token.map![0]);
      const heading = here?.text === shown ? here : document!.headingOf.get(shown);
      if (heading?.slug) token.attrSet("id", heading.slug);
    } else if (token.type === "th_open" || token.type === "td_open") {
      const align = /^text-align:(\w+)$/.exec(String(token.attrGet("style")))?.[1];
      token.attrs = align ? [["align", align]] : null;
    } else if (token.type === "inline" && tokens[i - 2]?.type === "list_item_open") {
      makeTask(state, i, lists.at(-1)!);
    }
  }
  if (rightToLeft.test(state.src)) setDirections(tokens);
}

function makeTask(state: StateCore, i: number, list: Token): void {
  const { content, children } = state.tokens[i];
  const text = children![0];
  if (!/^\[[ xX]\][ \t]/.test(content) || text?.type !== "text" || !text.content.startsWith(content.slice(0, 3))) return;
  text.content = text.content.slice(3);
  const box = new state.Token("html_inline", "", 0);
  const checked = content[1] === " " ? "" : " checked";
  box.content = `<input type="checkbox" class="task-list-item-checkbox" disabled${checked}>`;
  children!.unshift(box);
  state.tokens[i - 2].attrSet("class", "task-list-item");
  list.attrSet("class", "contains-task-list");
}

const rightToLeft = /[\u0590-\u08ff\ufb1d-\ufdff\ufe70-\ufefc\u{10800}-\u{10fff}\u{1e800}-\u{1efff}]/u;
const directed = new Set([
  "paragraph_open", "heading_open", "bullet_list_open", "ordered_list_open", "list_item_open", "blockquote_open",
  "alert_open", "dl_open", "dt_open", "dd_open", "table_open", "th_open", "td_open",
]);

/** The first letter decides, as in `dir="auto"`, which doesn't look into blocks that have a direction themselves. */
function isRightToLeft(text: string): boolean {
  return rightToLeft.test(/\p{L}/u.exec(text)?.[0] ?? "");
}

function setDirections(tokens: Token[]): void {
  let next = "ltr";
  for (let i = tokens.length - 1; i >= 0; i--) {
    const token = tokens[i];
    if (token.type === "inline" && /\p{L}/u.test(token.content)) next = isRightToLeft(token.content) ? "rtl" : "ltr";
    else if (directed.has(token.type)) token.attrSet("dir", next);
  }
}

/** In place of the plugin's rule: numbers come from the document, and only notes defined in this text are shown. */
function placeNotes(state: StateCore): void {
  const { footnotes, document } = state.env as Env;
  const { numbers } = document!;
  const list = footnotes.list ?? [];
  // A note the context doesn't know yet counts on from the last one.
  const numberOf = (i: number) => numbers.get(noteKey(list[i])) ?? numbers.size + i + 1;
  const shown = new Map<number, Token[]>();
  const mentions = new Map<number, number>();

  list.forEach((note, i) => {
    if (note.label !== undefined) return;
    const open = new state.Token("paragraph_open", "p", 1);
    const inline = new state.Token("inline", "", 0);
    inline.content = note.content!;
    inline.children = note.tokens!;
    shown.set(numberOf(i), [open, inline, new state.Token("paragraph_close", "p", -1)]);
  });

  const labels = new Map(list.map((note, i) => [note.label, numberOf(i)]));
  const outer: Token[][] = [];
  let current: Token[] = [];
  for (const token of state.tokens) {
    if (token.type === "footnote_reference_open") {
      outer.push(current);
      current = [];
      const number = labels.get(noteOf(token).label) ?? numbers.get(noteOf(token).label);
      // A note that nobody mentions isn't shown, as on GitHub.
      if (number) shown.set(number, current);
    } else if (token.type === "footnote_reference_close") {
      current = outer.pop()!;
    } else {
      current.push(token);
    }
  }

  const renumber = (tokens: Token[]) => {
    for (const token of tokens) {
      if (token.children) renumber(token.children);
      if (token.type !== "footnote_ref") continue;
      const number = numberOf(noteOf(token).id);
      const subId = mentions.get(number) ?? 0;
      mentions.set(number, subId + 1);
      token.meta = { id: number - 1, subId };
    }
  };
  renumber(current);
  for (const body of shown.values()) renumber(body);

  state.tokens = current;
  if (!shown.size) return;
  const add = (type: string, nesting: -1 | 0 | 1, meta: Token["meta"] = null) => {
    const token = new state.Token(type, "", nesting);
    token.meta = meta;
    state.tokens.push(token);
  };
  add("footnote_block_open", 1);
  for (const [number, body] of [...shown].sort(([a], [b]) => a - b)) {
    add("footnote_open", 1, { id: number - 1 });
    const end = body.at(-1)?.type === "paragraph_close" ? body.pop() : undefined;
    for (const token of body) state.tokens.push(token);
    for (let subId = 0; subId < (mentions.get(number) ?? 1); subId++) add("footnote_anchor", 0, { id: number - 1, subId });
    if (end) state.tokens.push(end);
    add("footnote_close", -1);
  }
  add("footnote_block_close", -1);
}
