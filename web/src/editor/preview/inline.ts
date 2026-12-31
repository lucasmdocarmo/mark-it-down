import { md, noteOf, type Parsed } from "../../render/markdown.ts";
import type { Token } from "markdown-it";

/** What Preview does with a piece of the source. Offsets count from the start of the block. */
export type Span =
  | { from: number; to: number; type: "hide" }
  /** Shows `text` in its place. */
  | { from: number; to: number; type: "text"; text: string; address?: string }
  | { from: number; to: number; type: "marker"; text: string }
  | { from: number; to: number; type: "checkbox"; checked: boolean }
  | { from: number; to: number; type: "mark"; look: Look; title?: string; address?: string };

export type Look = "em" | "strong" | "s" | "sub" | "sup" | "mark" | "ins" | "code" | "link" | "abbr";

/** One line of a block as text. Offsets count from the start of the block. */
export interface TextLine {
  from: number;
  /** 0 for everything but a heading. */
  heading: number;
  /** How many quotes, and how many lists, this line is in. */
  quotes: number;
  lists: number;
  /** The space above it, in pixels, and how many of the quotes go on through that space. */
  above: number;
  quotesAbove: number;
  rightToLeft: boolean;
}

export interface TextLayout {
  lines: TextLine[];
  spans: Span[];
}

/** Why a block can't be shown as its own text with the symbols hidden. It is then shown as finished HTML. */
class NotAsText extends Error {}
const giveUp = (why: string): never => { throw new NotAsText(why); };

/**
 * Where everything that markdown-it found is in the source. Each symbol that is hidden must be explained by a token
 * and each letter must be the one markdown-it shows, so a layout never shows something else than the finished HTML
 * would. Null when a part has no such place.
 */
export function layoutText(source: string, { tokens }: Parsed): TextLayout | null {
  try {
    return layout(source, tokens);
  } catch (error) {
    if (error instanceof NotAsText) return null;
    throw error;
  }
}

interface Item {
  line: number;
  marker: string;
  first: boolean;
  shown: boolean;
}

function layout(source: string, tokens: Token[]): TextLayout {
  const lines: TextLine[] = [];
  const spans: Span[] = [];
  const texts = source.split("\n");
  const starts: number[] = [];
  let at = 0;
  for (const text of texts) {
    starts.push(at);
    at += text.length + 1;
  }

  const lists: { next: number | null; count: number }[] = [];
  const items: Item[] = [];
  let quotes = 0;
  let loose = false;
  let done = 0;
  /** Everything between two texts must be made of the signs of quotes, or nothing. */
  const skipTo = (line: number) => {
    if (done === line) return;
    for (let i = done; i < line; i++) if (!/^[\s>]*$/.test(texts[i])) giveUp("a line without a place");
    if (!done) giveUp("a block that starts with nothing");
    // From the end of the line before, so that no empty line stays.
    spans.push({ from: starts[done] - 1, to: starts[line] - 1, type: "hide" });
    done = line;
  };

  for (let i = 0; i < tokens.length; i++) {
    const token = tokens[i];
    switch (token.type) {
      case "blockquote_open":
        if (lists.length) giveUp("a quote in a list");
        quotes++;
        break;
      case "blockquote_close":
        quotes--;
        break;
      case "bullet_list_open":
        lists.push({ next: null, count: 0 });
        break;
      case "ordered_list_open":
        lists.push({ next: Number(token.attrGet("start") ?? 1), count: 0 });
        break;
      case "bullet_list_close":
      case "ordered_list_close":
        lists.pop();
        break;
      case "list_item_open": {
        const list = lists.at(-1)!;
        const marker = list.next === null ? ["•", "◦", "▪"][Math.min(lists.length, 3) - 1] : `${list.next++}.`;
        items.push({ line: token.map![0], marker, first: list.count++ === 0, shown: false });
        break;
      }
      case "list_item_close":
        if (!items.pop()!.shown) giveUp("an empty item");
        break;
      case "paragraph_open":
      case "heading_open": {
        const heading = token.type === "heading_open" ? Number(token.tag.slice(1)) : 0;
        const inline = tokens[i + 1];
        const [first, end] = token.map!;
        skipTo(first);
        const opened = items.filter((item) => !item.shown);
        if (opened.length > 1 || (opened.length && opened[0].line !== first)) giveUp("a marker somewhere else");
        const item = opened[0];
        if (item) item.shown = true;
        const isLoose = !token.hidden;
        const above = !lines.length ? 0 : isLoose || loose ? 16 : item && !item.first ? 4 : 0;
        loose = isLoose;

        const content = inline.content.split("\n");
        const places: Place[] = [];
        let offset = 0;
        content.forEach((text, k) => {
          const place = placeOf(texts[first + k], text, heading > 0 && content.length === 1 && /^#/.test(token.markup));
          const start = starts[first + k];
          places.push({ content: offset + text.length - text.trimStart().length, source: start + place.from });
          offset += text.length + 1;
          const line = {
            from: start, heading, quotes, lists: lists.length, above: k ? 0 : above,
            quotesAbove: Math.min(quotes, lines.at(-1)?.quotes ?? 0), rightToLeft: token.attrGet("dir") === "rtl",
          };
          lines.push(line);
          const prefix = texts[first + k].slice(0, place.from);
          if (!(k || !item ? /^[\s>#]*$/ : /^[\s>]*(?:[-+*]|\d{1,9}[.)])[\s#]*$/).test(prefix)) giveUp("unknown signs");
          const isTask = !k && inline.children![0]?.type === "html_inline";
          if (!k && item && !isTask) spans.push({ from: start, to: start + place.from, type: "marker", text: item.marker });
          else if (place.from) spans.push({ from: start, to: start + place.from, type: "hide" });
          if (place.to < texts[first + k].length) {
            spans.push({ from: start + place.to, to: start + texts[first + k].length, type: "hide" });
          }
        });
        done = first + content.length;
        if (heading && /^[=-]/.test(token.markup)) {
          // The line under it.
          spans.push({ from: starts[done] - 1, to: starts[done] + texts[done].length, type: "hide" });
          done++;
        }
        if (done !== end) giveUp("lines left over");
        alignInline(inline, places, spans);
        i += 2;
        break;
      }
      default:
        giveUp(token.type);
    }
  }
  for (let i = done; i < texts.length; i++) if (texts[i].trim()) giveUp("something after the text");
  return { lines, spans };
}

/** Where the content of a line, which has lost its signs and the space around it, is in the source. */
function placeOf(line: string, content: string, hasSigns: boolean): { from: number; to: number } {
  const text = content.trim();
  if (hasSigns) {
    const signs = /#{1,6}(?:[ \t]+|$)/.exec(line);
    if (!signs || line.slice(signs.index + signs[0].length).trimStart().slice(0, text.length) !== text) giveUp("a heading");
    const from = signs!.index + signs![0].length;
    return { from, to: from + text.length };
  }
  const shown = line.trimEnd();
  if (!shown.endsWith(text)) giveUp("a line that was changed");
  return { from: shown.length - text.length, to: shown.length };
}

// MARK: Inside a text

/** The first letter of each line, in the content and in the source. */
interface Place {
  content: number;
  source: number;
}

const looks: Record<string, Look> = {
  em_open: "em", strong_open: "strong", s_open: "s", sub_open: "sub", sup_open: "sup", mark_open: "mark", ins_open: "ins",
};
const taskBox = /^<input type="checkbox" class="task-list-item-checkbox" disabled( checked)?>$/;

function alignInline(inline: Token, places: Place[], spans: Span[]): void {
  const { content } = inline;
  let i = 0;
  let line = 0;
  const source = (offset: number) => {
    while (line + 1 < places.length && places[line + 1].content <= offset) line++;
    while (line > 0 && places[line].content > offset) line--;
    return places[line].source + offset - places[line].content;
  };
  const span = (from: number, to: number, look: { type: "hide" } | { type: "text"; text: string; address?: string }) => {
    if (content.slice(from, to).includes("\n")) giveUp("signs on two lines");
    if (to > from) spans.push({ from: source(from), to: source(to), ...look });
  };
  const hide = (length: number) => {
    span(i, i + length, { type: "hide" });
    i += length;
  };
  const expect = (text: string) => {
    if (!content.startsWith(text, i)) giveUp(`no ${text}`);
  };
  const open: { at: number; look: Look | null; markup: string; address?: string; title?: string }[] = [];
  const close = () => {
    const { at, look, address, title } = open.pop()!;
    if (look && i > at) spans.push({ from: source(at), to: source(i), type: "mark", look, address, title });
  };
  i = content.length - content.trimStart().length;

  for (const token of inline.children!) {
    const inAddress = open.at(-1)?.markup === "autolink";
    switch (token.type) {
      case "text":
      case "text_special":
        for (let p = 0; p < token.content.length;) {
          const here = content[i];
          if (!inAddress && here === "\\" && /[!-/:-@[-`{-~]/.test(content[i + 1] ?? "")) {
            hide(1);
          } else if (!inAddress && here === "&") {
            const entity = /&(?:#x[a-f0-9]{1,6}|#[0-9]{1,7}|[a-z][a-z0-9]{1,31});/iy;
            entity.lastIndex = i;
            const written = entity.exec(content)?.[0];
            const text = written && md.utils.unescapeAll(written);
            if (written && text && text !== written) {
              if (!token.content.startsWith(text, p)) giveUp("another character");
              span(i, i + written.length, { type: "text", text });
              i += written.length;
              p += text.length;
              continue;
            }
          }
          if (content[i] !== token.content[p]) giveUp("another letter");
          i++;
          p++;
        }
        break;
      case "softbreak":
      case "hardbreak": {
        // Spaces around a line are hidden with its signs.
        const [, sign, rest] = /^(\\?)([ \t]*\n[ \t]*)/.exec(content.slice(i)) ?? giveUp("no line end");
        hide(sign.length);
        i += rest.length;
        break;
      }
      case "code_inline": {
        const ticks = /^`+/.exec(content.slice(i))?.[0] ?? giveUp("no code");
        const end = new RegExp(`(?<!\`)${ticks}(?!\`)`, "g");
        end.lastIndex = i + ticks.length;
        const inner = content.slice(i + ticks.length, end.exec(content)?.index ?? giveUp("open code"));
        const space = /^ .+ $/.test(inner) && inner.length > token.content.length ? 1 : 0;
        if (inner.slice(space, inner.length - space) !== token.content) giveUp("other code");
        hide(ticks.length + space);
        const at = i;
        i += token.content.length;
        spans.push({ from: source(at), to: source(i), type: "mark", look: "code" });
        hide(ticks.length + space);
        break;
      }
      case "emoji":
        expect(`:${token.markup}:`);
        span(i, i + token.markup.length + 2, { type: "text", text: token.content });
        i += token.markup.length + 2;
        break;
      case "footnote_ref": {
        const label = /^\[\^[^\]\s]+\]/.exec(content.slice(i))?.[0] ?? giveUp("a note in place");
        const number = noteOf(token).id + 1;
        span(i, i + label.length, { type: "text", text: String(number), address: `#fn${number}` });
        i += label.length;
        break;
      }
      case "abbr_open":
        open.push({ at: i, look: "abbr", markup: "", title: String(token.attrGet("title") ?? "") });
        break;
      case "abbr_close":
        close();
        break;
      case "link_open": {
        const { markup } = token;
        if (markup !== "linkify") {
          expect(markup === "autolink" ? "<" : "[");
          hide(1);
        }
        const title = token.attrGet("title");
        open.push({
          at: i, look: "link", markup, address: String(token.attrGet("href") ?? ""), title: title ? String(title) : undefined,
        });
        break;
      }
      case "link_close": {
        const { markup } = open.at(-1)!;
        close();
        if (markup === "autolink") {
          expect(">");
          hide(1);
        } else if (markup !== "linkify") {
          expect("]");
          hide(1 + addressLength(content, i + 1));
        }
        break;
      }
      case "html_inline": {
        const box = taskBox.exec(token.content);
        if (!box || !/^\[[ xX]\]/.test(content.slice(i)) || inline.children![0] !== token) giveUp("HTML");
        spans.push({ from: source(i), to: source(i + 3), type: "checkbox", checked: box![1] !== undefined });
        i += 3;
        break;
      }
      default: {
        if (Object.hasOwn(looks, token.type)) {
          expect(token.markup);
          hide(token.markup.length);
          open.push({ at: i, look: looks[token.type], markup: token.markup });
        } else if (token.type.endsWith("_close") && open.length) {
          expect(token.markup);
          close();
          hide(token.markup.length);
        } else {
          giveUp(token.type);
        }
      }
    }
  }
  if (content.slice(i).trim() || open.length) giveUp("text left over");
}

/** The length of what follows the `]` of a link: `(address "title")`, `[label]`, `[]` or nothing. */
function addressLength(content: string, start: number): number {
  const { parseLinkDestination, parseLinkTitle } = md.helpers;
  const skipSpace = (pos: number) => pos + /^[ \t\n]*/.exec(content.slice(pos))![0].length;
  if (content[start] === "(") {
    let pos = skipSpace(start + 1);
    const address = parseLinkDestination(content, pos, content.length);
    if (address.ok) {
      const next = skipSpace(address.pos);
      const title = parseLinkTitle(content, next, content.length);
      pos = next > address.pos && title.ok ? skipSpace(title.pos) : next;
    }
    if (content[pos] === ")") return pos + 1 - start;
  }
  return /^\[(?:[^[\]\\]|\\[^])*\]/.exec(content.slice(start))?.[0].length ?? 0;
}
