import type { Token } from "markdown-it";
import emoji from "markdown-it-emoji/lib/data/full.mjs";
import { md, noteOf, type Env } from "./markdown.ts";
import { formulaMacros, frontMatterMacros } from "./macros.ts";
import { isTag, tagsOf } from "./tags.ts";

/** What a block needs to know about the rest of its document. */
export interface RenderContext {
  refs: Record<string, { href: string; title?: string }>;
  /**
   * The Markdown of each note that is mentioned, by label, in the order of the first mentions: the place here is the
   * note's number. Notes written in place, `^[like this]`, are here as "^" and their text, which no label can be.
   */
  footnotes: Map<string, string>;
  abbreviations: Map<string, string>;
  /** `line` counts from 0. */
  headings: Heading[];
  /** The lines of each `[TOC]`. */
  contents: number[];
  /** From the front matter, and from `\newcommand` in any formula. By name with the `\`. */
  macros: Record<string, string>;
}

export interface Heading {
  level: number;
  text: string;
  /** As GitHub makes it, without the prefix that `sanitize` adds to every id. Empty if the text has no letters. */
  slug: string;
  line: number;
}

/** Reads the whole document. Only blocks are parsed, and the few lines whose inner structure matters. */
export function collectContext(text: string): RenderContext {
  return readDocument(text).context;
}

/** The same, with the blocks it is made from. */
export function readDocument(text: string): { tokens: Token[]; context: RenderContext } {
  const source = text.includes("\r") ? text.replace(/\r\n?/g, "\n") : text;
  const env: Env = { references: Object.create(null), footnotes: { refs: {} }, abbreviations: {}, line: 0 };
  const tokens: Token[] = [];
  md.block.parse(source, md, env, tokens);

  const headings: Heading[] = [];
  const contents: number[] = [];
  const macros: Record<string, string> = Object.create(null);
  const slugFor = slugger();
  const bodies = new Map<string, string>();
  let lines: string[] | undefined;
  for (let i = 0; i < tokens.length; i++) {
    const token = tokens[i];
    if (token.type === "footnote_reference_open") {
      lines ??= source.split("\n");
      bodies.set(noteOf(token).label, noteSource(tokens, i, lines));
    }
    if (token.type === "toc") contents.push(token.map![0]);
    if (token.type === "front_matter" && token.info === "yaml") frontMatterMacros(token.content, macros);
    if (token.type === "math_block" || (token.type === "fence" && token.info.trim() === "math")) formulaMacros(token.content, macros);
    if (token.type !== "inline") continue;
    const isHeading = tokens[i - 1].type === "heading_open";
    const plain = isHeading && !/[\\`*_~^=+:[<&!$\n]/.test(token.content);
    const defines = token.content.includes("command{") || token.content.includes("command\\");
    if (!plain && (isHeading || defines || /\[\^|\^\[/.test(token.content))) {
      md.inline.parse(token.content, md, env, token.children!);
      if (defines) for (const child of token.children!) if (child.type === "math_inline") formulaMacros(child.content, macros);
    }
    if (isHeading) {
      const { shown, named } = plain ? { shown: token.content, named: token.content } : headingText(token.children!);
      headings.push({
        level: Number(tokens[i - 1].tag.slice(1)), text: shown, slug: slugFor(named), line: tokens[i - 1].map![0],
      });
    }
  }

  const footnotes = new Map<string, string>();
  for (const note of env.footnotes.list ?? []) {
    const key = noteKey(note);
    if (!footnotes.has(key)) footnotes.set(key, bodies.get(key) ?? note.content ?? "");
  }
  const abbreviations = new Map(Object.entries(env.abbreviations).map(([key, title]) => [key.slice(1), title]));
  return { tokens, context: { refs: env.references, footnotes, abbreviations, headings, contents, macros } };
}

export function noteKey(note: { label?: string; content?: string }): string {
  return note.label ?? `^${note.content}`;
}

/** What a heading shows, and the text its slug is made from. They differ in emoji: GitHub uses the name there. */
export function headingText(tokens: Token[]): { shown: string; named: string } {
  let shown = "";
  let named = "";
  for (const { type, content } of tokens) {
    if (type === "softbreak" || type === "hardbreak") {
      shown += " ";
    } else if (type === "code_inline" || type === "math_inline" || type === "text_special") {
      shown += content;
      named += content;
    } else if (type === "html_inline") {
      // A tag that doesn't exist is shown as text. GitHub's slug leaves it out.
      const { value: tag } = tagsOf(content).next();
      if (tag && !isTag(tag.name)) shown += content;
    } else if (type === "text") {
      shown += content.replace(/:([\w+-]+):/g, (all, name) => Object.hasOwn(emoji, name) ? emoji[name] : all);
      named += content;
    }
  }
  return { shown: shown.trim(), named: named.trim() };
}

/** GitHub's rule: letters, digits and joining punctuation of every script stay, spaces become "-", repeats count up. */
function slugger(): (text: string) => string {
  const used = new Map<string, number>();
  return (text) => {
    const base = text.toLowerCase().replace(/[^\p{Alphabetic}\p{M}\p{Nd}\p{Pc}\- ]/gu, "").replaceAll(" ", "-");
    let slug = base;
    while (used.has(slug)) {
      const count = used.get(base)! + 1;
      used.set(base, count);
      slug = `${base}-${count}`;
    }
    used.set(slug, 0);
    return base && slug;
  };
}

/** The lines of a note's definition without its label and indentation. */
function noteSource(tokens: Token[], open: number, lines: string[]): string {
  let first: number | undefined;
  let last = 0;
  for (let i = open + 1, depth = 1; depth > 0; i++) {
    if (tokens[i].type === "footnote_reference_open") depth++;
    else if (tokens[i].type === "footnote_reference_close") depth--;
    else if (tokens[i].map) {
      first ??= tokens[i].map![0];
      last = Math.max(last, tokens[i].map![1]);
    }
  }
  if (first === undefined) return "";
  return lines.slice(first, last).join("\n").replace(/^.*?\]:[ \t]*/, "").replace(/\n(?: {1,4}|\t)/g, "\n");
}
