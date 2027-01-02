import type { EditorState } from "@codemirror/state";
import type { Token } from "markdown-it";
import { readDocument, type RenderContext } from "../../render/context.ts";
import { usedMacros } from "../../render/macros.ts";
import { isDiagram } from "../../render/diagrams/index.ts";
import { noteOf, parseBlock } from "../../render/markdown.ts";
import { comment, isTag, tagsOf } from "../../render/tags.ts";
import { layoutText, type TextLayout } from "./inline.ts";

/** Whole lines, without the empty ones after them. */
export type BlockPlan = { from: number; to: number; kind: string; as: "text" | "widget" };

export interface Block extends BlockPlan {
  /** `from` and `to` with the empty lines after the block, and for the first block those before it. */
  start: number;
  end: number;
  body: Body;
}

/** What a block shows. The same object as long as its source and what it needs of the document stay the same. */
export interface Body {
  readonly source: string;
  /** Counts from 0. It and the context are always those of the last plan. */
  line: number;
  context: RenderContext;
  readonly kind: string;
  /** Null for a widget. */
  readonly text: TextLayout | null;
}

export interface Plan {
  blocks: Block[];
  context: RenderContext;
}

const kinds: Record<string, string> = {
  paragraph_open: "paragraph", heading_open: "heading", bullet_list_open: "list", ordered_list_open: "list",
  blockquote_open: "quote", alert_open: "alert", table_open: "table", dl_open: "definitions", html_block: "html",
  hr: "rule", code_block: "code", math_block: "math", front_matter: "front-matter", toc: "contents", footnote_reference_open: "notes",
  // Addresses for links and long forms of abbreviations. They show nothing.
  reference_definition: "reference",
};
const beginsWithText = new Set(["paragraph", "heading", "definitions", "table"]);
const asText = new Set(["paragraph", "heading", "list", "quote"]);

/** All blocks of a document in Markdown: whole lines, in order, each line that isn't empty in exactly one of them. */
export function planBlocks(state: EditorState): BlockPlan[] {
  const work = new Planner().plan(state.doc.toString());
  for (;;) {
    const step = work.next();
    if (step.done) return step.value.blocks.map(({ from, to, kind, as }) => ({ from, to, kind, as }));
  }
}

/** Plans one document again and again. What has not changed keeps its body, and with it what is on screen. */
export class Planner {
  #bodies = new Map<string, Body>();
  readonly #parts = { links: "", abbreviations: "", headings: "" };
  readonly #versions = { links: 0, abbreviations: 0, headings: 0 };

  /** Stops at each block, so that the caller can let the page breathe. */
  *plan(text: string): Generator<void, Plan> {
    const { tokens, context } = readDocument(text);
    const lines = text.split("\n");
    const starts: number[] = [];
    let at = 0;
    for (const line of lines) {
      starts.push(at);
      at += line.length + 1;
    }
    this.#compare(context);
    yield;

    const groups = joinHtml(findGroups(tokens, lines, context));
    const bodies = new Map<string, Body>();
    const blocks: Block[] = [];
    // Two blocks with the same text are two bodies.
    const seen = new Map<string, number>();
    for (const [i, { first, last, kind }] of groups.entries()) {
      const from = starts[first], to = starts[last] + lines[last].length;
      const next = groups[i + 1]?.first ?? lines.length;
      const source = text.slice(from, to);
      const same = this.#key(source, kind, context.macros), count = seen.get(same) ?? 0;
      seen.set(same, count + 1);
      const key = `${count}\0${same}`;
      const body = this.#bodies.get(key) ?? readBody(source, first, kind, context);
      bodies.set(key, body);
      blocks.push({
        from, to, kind: body.kind, as: body.text ? "text" : "widget", body,
        start: i ? from : 0, end: starts[next - 1] + lines[next - 1].length,
      });
      yield;
    }
    this.#bodies = bodies;
    // Only now, because until here what is on screen still belongs to the plan before.
    blocks.forEach(({ body }, i) => {
      body.line = groups[i].first;
      body.context = context;
    });
    return { blocks, context };
  }

  /** Counts up the version of each part of the context that is not as it was. */
  #compare(context: RenderContext) {
    const parts = {
      links: JSON.stringify([context.refs, [...context.footnotes.keys()]]),
      abbreviations: JSON.stringify([...context.abbreviations]),
      headings: JSON.stringify(context.headings.map(({ level, text, slug }) => [level, text, slug])),
    };
    for (const name of ["links", "abbreviations", "headings"] as const) {
      if (parts[name] !== this.#parts[name]) this.#versions[name]++;
      this.#parts[name] = parts[name];
    }
  }

  #key(source: string, kind: string, macros: Record<string, string>): string {
    const { links, abbreviations, headings } = this.#versions;
    const needsLinks = source.includes("[") && kind !== "contents", needsHeadings = /\[toc\]/i.test(source);
    // A formula is drawn again when a macro that it uses is not as it was, and no other one is.
    const needsMacros = /\$|\\[([]|math/.test(source);
    const used = needsMacros ? JSON.stringify(usedMacros(source, macros)) : "";
    return [kind, abbreviations, needsLinks ? links : "", needsHeadings ? headings : "", used, source].join("\0");
  }
}

function readBody(source: string, line: number, kind: string, context: RenderContext): Body {
  const body = { source, line, context, kind, text: null };
  if (!asText.has(kind)) return body;
  const parsed = parseBlock(source, context, line);
  const text = layoutText(source, parsed);
  if (text) return { ...body, text };
  return { ...body, kind: kind === "paragraph" && isPicture(parsed.tokens) ? "picture" : kind };
}

/** A paragraph of nothing but pictures. */
function isPicture(tokens: Token[]): boolean {
  const parts = tokens[1]?.children;
  return !!parts?.length && parts.every(({ type, content }) => type === "image" || type.endsWith("break") || (type === "text" && !content.trim()));
}

// MARK: From tokens to lines

interface Group {
  first: number;
  /** The last line that isn't empty. */
  last: number;
  kind: string;
  /** Tags of HTML in it, in order: the name, with a "/" in front if it closes. */
  tags: string[];
}

function findGroups(tokens: Token[], lines: string[], { footnotes }: RenderContext): Group[] {
  const groups: Group[] = [];
  let covered = 0;
  const isEmpty = (line: number) => !lines[line].trim();
  const add = (group: Group) => {
    const before = groups.at(-1);
    const joins = before && before.kind === group.kind && ["reference", "notes", "unused-note"].includes(group.kind);
    if (joins) {
      before.last = group.last;
    } else if (before?.kind === "reference" && beginsWithText.has(group.kind)
      && /^(?: {4}| {0,3}[\t\d*+<-])/.test(lines[group.first])) {
      // Right after an address this is text. Read on its own it would be code, a list or HTML.
      groups[groups.length - 1] = { ...group, first: before.first };
    } else {
      groups.push(group);
    }
    covered = group.last + 1;
  };
  /** Lines that no token has: definitions of abbreviations. */
  const coverUpTo = (line: number) => {
    while (covered < line) {
      if (isEmpty(covered)) covered++;
      else add({ first: covered, last: covered, kind: "reference", tags: [] });
    }
  };

  for (let i = 0; i < tokens.length; i++) {
    const open = i;
    let first = Infinity, end = 0, depth = 0;
    const tags: string[] = [];
    do {
      const token = tokens[i];
      depth += token.nesting;
      if (token.map) {
        first = Math.min(first, token.map[0]);
        end = Math.max(end, token.map[1]);
      }
      if (depth === 0 && token.type === "html_block") {
        for (const tag of tagsIn(token.content)) tags.push(tag);
      } else if (token.type === "inline" && tokens[open].type === "paragraph_open" && token.content.includes("</")) {
        for (const tag of tagsIn(withoutCode(token.content))) tags.push(tag);
      }
    } while (depth > 0 && ++i < tokens.length);
    const { type, info } = tokens[open];
    const language = info.trim().split(/\s+/)[0].toLowerCase();
    const kind = type === "footnote_reference_open" && !footnotes.has(noteOf(tokens[open]).label) ? "unused-note"
      : type !== "fence" ? kinds[type] ?? type
      : language === "math" ? "math" : isDiagram(language) ? "diagram" : "code";
    if (first === Infinity) continue;
    // The label of a note can be on a line of its own, with empty lines after it.
    if (type === "footnote_reference_open") {
      let label = first - 1;
      while (label > covered && isEmpty(label)) label--;
      if (label >= covered && /^ {0,3}\[\^[^\]]+\]:\s*$/.test(lines[label])) first = label;
    }
    coverUpTo(first);
    let last = Math.max(end, first + 1) - 1;
    while (last > first && isEmpty(last)) last--;
    if (last >= covered) add({ first: Math.max(first, covered), last, kind, tags });
  }
  coverUpTo(lines.length);
  return groups;
}

const empty = new Set([comment, ..."area base br col embed hr img input link meta param source track wbr".split(" ")]);

/** A text without its code spans, which go from one run of backticks to the next of the same length. */
function withoutCode(text: string): string {
  const runs = [...text.matchAll(/`+/g)];
  const seen = new Map<number, number>();
  const next = runs.map(() => -1);
  for (let i = runs.length - 1; i >= 0; i--) {
    const { length } = runs[i][0];
    next[i] = seen.get(length) ?? -1;
    seen.set(length, i);
  }
  let result = "", done = 0;
  for (let i = 0; i < runs.length; i++) {
    if (next[i] < 0) continue;
    result += text.slice(done, runs[i].index);
    i = next[i];
    done = runs[i].index + runs[i][0].length;
  }
  return result + text.slice(done);
}

/** The names of the tags in a piece of HTML that have to be closed. A tag that doesn't exist is text. */
function* tagsIn(html: string): Generator<string> {
  for (const { name, closes, to } of tagsOf(html)) {
    const tag = name.toLowerCase();
    if (!empty.has(tag) && isTag(tag) && html[to - 2] !== "/") yield (closes ? "/" : "") + tag;
  }
}

/** One block from each opening tag to its closing tag. A tag that is never closed takes only its own block. */
function joinHtml(groups: Group[]): Group[] {
  const open: { tag: string; group: number }[] = [];
  const openOf = new Map<string, number>();
  /** For the first group of each joined one, the last. */
  const joined = new Map<number, number>();
  const pop = () => {
    const { tag, group } = open.pop()!;
    openOf.set(tag, openOf.get(tag)! - 1);
    return { tag, group };
  };
  groups.forEach(({ tags }, group) => {
    for (const tag of tags) {
      if (!tag.startsWith("/")) {
        open.push({ tag, group });
        openOf.set(tag, (openOf.get(tag) ?? 0) + 1);
      } else if (openOf.get(tag.slice(1))) {
        let last = pop();
        while (last.tag !== tag.slice(1)) last = pop();
        if (last.group < group) joined.set(last.group, group);
      }
    }
  });
  if (!joined.size) return groups;
  const result: Group[] = [];
  for (let i = 0; i < groups.length; i++) {
    if (!joined.has(i)) {
      result.push(groups[i]);
      continue;
    }
    let end = i;
    // The last one can itself begin something that ends later.
    while (joined.has(end)) end = joined.get(end)!;
    result.push({ ...groups[i], last: groups[end].last, kind: "html" });
    i = end;
  }
  return result;
}
