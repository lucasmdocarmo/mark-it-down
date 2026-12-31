import type { MarkdownIt, StateBlock, StateInline } from "markdown-it";

/**
 * Finds formulas while Markdown is read, so that nothing inside them counts as Markdown. They come out as code with a
 * class that `sanitize` keeps, `language-math-inline`, `language-math-display` (inside a paragraph) or
 * `language-math` (a block, the same as a ```math one). `drawMath` in math.ts puts the formulas in their place.
 */
export function math(md: MarkdownIt): void {
  // Before "escape", which would eat the `\` of `\(`.
  md.inline.ruler.before("escape", "math_inline", inlineRule);
  md.block.ruler.before("fence", "math_block", blockRule, { alt: ["paragraph", "reference", "blockquote", "list"] });
  const { escapeHtml } = md.utils;
  md.renderer.rules.math_inline = (tokens, i) =>
    `<code class="language-math-${tokens[i].info}">${escapeHtml(tokens[i].content)}</code>`;
  md.renderer.rules.math_block = (tokens, i) =>
    `<pre><code class="language-math">${escapeHtml(tokens[i].content)}</code></pre>\n`;
}

const closers: Record<string, string> = { "$": "$", "$$": "$$", "\\(": "\\)", "\\[": "\\]" };

/** The delimiter at `pos` that can begin a formula. */
function openerAt(text: string, pos: number): string | null {
  const two = text.slice(pos, pos + 2);
  return Object.hasOwn(closers, two) ? two : two[0] === "$" ? "$" : null;
}

/** The place of `what` in `text`, not counting characters behind a `\`, or -1. */
function find(text: string, what: string, from: number, end: number): number {
  for (let pos = from; pos < end; pos++) {
    if (text.startsWith(what, pos)) return pos + what.length <= end ? pos : -1;
    if (text[pos] === "\\") pos++;
  }
  return -1;
}

/** What the last search of each kind found, so that a text full of open signs isn't read to its end for each one. */
const searches = new WeakMap<StateInline, Map<string, { from: number; end: number; at: number }>>();

function next(state: StateInline, what: string, from: number): number {
  let known = searches.get(state);
  if (!known) searches.set(state, known = new Map());
  const last = known.get(what);
  if (last && last.end === state.posMax && last.from <= from && (last.at < 0 || last.at >= from)) return last.at;
  const at = find(state.src, what, from, state.posMax);
  known.set(what, { from, end: state.posMax, at });
  return at;
}

function inlineRule(state: StateInline, silent: boolean): boolean {
  const { src, pos } = state;
  const open = openerAt(src, pos);
  if (!open) return false;
  const from = pos + open.length;
  const to = next(state, closers[open], from);
  if (to < 0) return false;
  const content = src.slice(from, to);
  if (!content.trim()) return false;
  // Money: "$5 and $10", "$5-$10", "100$/200$".
  if (open === "$" && (/^\s|\s$/.test(content) || isDigit(src[to + 1]) || isDigit(src[pos - 1]))) return false;
  // "$5, or 5$": a number and then a word.
  if (open === "$" && /^\d[\d.,]*\s+[a-z]{2,}\s/i.test(content)) return false;
  // Names in a command line: "$HOME/bin:$PATH".
  if (open === "$" && /[A-Z_]/.test(src[to + 1] ?? "")) return false;
  // Code wins over formulas, as it does over everything else in a line.
  const code = next(state, "`", from);
  if (code >= 0 && code < to) return false;

  if (!silent) {
    const token = state.push("math_inline", "code", 0);
    token.info = open === "$" || open === "\\(" ? "inline" : "display";
    token.content = content;
  }
  state.pos = to + closers[open].length;
  return true;
}

function isDigit(character: string | undefined): boolean {
  return character !== undefined && character >= "0" && character <= "9";
}

/** Lines from which no closer can be reached, or only one with text behind it, for the same reason as `searches`. */
const barren = new WeakMap<StateBlock, Map<string, { from: number; to: number }>>();

/** `$$` or `\[` at the start of a line, up to its closer at the end of a line, with no blank line between. */
function blockRule(state: StateBlock, start: number, end: number, silent: boolean): boolean {
  if (state.sCount[start] - state.blkIndent >= 4) return false;
  const first = state.bMarks[start] + state.tShift[start];
  const open = openerAt(state.src, first);
  if (open !== "$$" && open !== "\\[") return false;
  const close = closers[open];

  const known = barren.get(state)?.get(close);
  if (known && known.from <= start && start < known.to) return false;

  // The same answer for every line up to `to`.
  const none = (to: number) => {
    const lines = barren.get(state) ?? new Map();
    barren.set(state, lines.set(close, { from: start, to }));
    return false;
  };
  let line = start;
  for (; line < end; line++) {
    if (line > start && (state.isEmpty(line) || state.sCount[line] < state.blkIndent)) break;
    const from = line === start ? first + open.length : state.bMarks[line] + state.tShift[line];
    const at = find(state.src, close, from, state.eMarks[line]);
    if (at < 0) continue;
    // With text behind it, it is a formula inside a paragraph.
    if (state.src.slice(at + close.length, state.eMarks[line]).trim()) return none(line);
    const content = line === start
      ? state.src.slice(from, at)
      : [
          state.src.slice(first + open.length, state.eMarks[start]),
          state.getLines(start + 1, line, state.blkIndent, true) + state.src.slice(from, at),
        ].join("\n");
    if (!content.trim()) return false;
    if (silent) return true;
    const token = state.push("math_block", "code", 0);
    token.content = content;
    token.block = true;
    token.map = [start, line + 1];
    state.line = line + 1;
    return true;
  }
  return none(line);
}
