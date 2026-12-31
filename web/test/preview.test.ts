import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { EditorState } from "@codemirror/state";
import { planBlocks, Planner, type Block, type Plan } from "../src/editor/preview/blocks.ts";
import type { TextLayout } from "../src/editor/preview/inline.ts";
import { collectContext } from "../src/render/context.ts";
import { renderBlock } from "../src/render/markdown.ts";

const folder = join(import.meta.dirname, "../../Fixtures/samples");
const samples = readdirSync(folder).filter((name) => name.endsWith(".md"))
  .map((name) => ({ name, text: readFileSync(join(folder, name), "utf8") }));

function plan(text: string, planner = new Planner()): Plan {
  const work = planner.plan(text);
  for (;;) {
    const step = work.next();
    if (step.done) return step.value;
  }
}
const kinds = (text: string) =>
  planBlocks(EditorState.create({ doc: text })).map(({ kind, as }) => `${kind} ${as}`);

/** What a reader sees of a block that is shown as its own text. */
function visible(source: string, { spans }: TextLayout): string {
  let shown = "", at = 0;
  for (const span of spans.filter(({ type }) => type !== "mark").sort((a, b) => a.from - b.from)) {
    assert.ok(span.from >= at, "two spans on the same letters");
    shown += source.slice(at, span.from) + (span.type === "text" ? span.text : "");
    at = span.to;
  }
  return shown + source.slice(at);
}

/** The letters of finished HTML. */
const letters = (html: string) => html.replace(/<!--[^]*?-->|<\/?[a-z][^>]*>/gi, "").replace(/&(lt|gt|quot|amp);/g,
  (_, name: "lt" | "gt" | "quot" | "amp") => ({ lt: "<", gt: ">", quot: '"', amp: "&" })[name]);
const squeezed = (text: string) => text.replace(/\s+/g, "");

function checkCover(text: string, blocks: Block[]) {
  const lines = text.split("\n");
  let at = 0;
  const times = lines.map((line) => {
    const from = at, to = at + line.length;
    at = to + 1;
    for (const block of blocks) {
      assert.ok(block.from >= to || block.to <= from || (block.from <= from && block.to >= to), "half a line");
    }
    return blocks.filter((block) => block.from <= from && block.to >= to).length;
  });
  lines.forEach((line, i) => assert.ok(line.trim() ? times[i] === 1 : times[i] <= 1, `line ${i + 1} is in ${times[i]} blocks`));
  blocks.forEach((block, i) => assert.equal(block.start, i ? blocks[i - 1].end + 1 : 0, "a gap between blocks"));
  if (blocks.length) assert.equal(blocks.at(-1)!.end, text.length);
}

/** The blocks one by one say the same as the whole document at once, and blocks as text the same as as HTML. */
function checkSame(text: string, blocks: Block[]) {
  const context = collectContext(text);
  const one = blocks.map(({ body }) => renderBlock(body.source, context, body.line));
  // A note is at the end of the one and at its place in the other, where the ways back from it are fewer.
  const sorted = (html: string) => [...squeezed(letters(html)).replace(/↩\uFE0E?/g, "")].sort().join("");
  // Of a note that is defined twice, the whole document shows the last, and Preview each where it is.
  // And a block doesn't know a note that is defined but nowhere in use, which decides how `^` and `~` in front of a
  // `[^n]` are read.
  const twice = /\[\^n\]:[^]*\[\^n\]:/.test(text);
  const unknown = /\[\^n\]:/.test(text) && /\[\^n\](?!:)/.test(text) && !context.footnotes.has("n");
  if (!twice && !unknown) assert.equal(sorted(one.join("")), sorted(renderBlock(text, context)));
  blocks.forEach(({ body }, i) => {
    if (body.text) assert.equal(squeezed(visible(body.source, body.text)), squeezed(letters(one[i])));
  });
}

for (const { name, text } of samples) {
  test(`${name}: blocks cover it and show what its HTML shows`, () => {
    const { blocks } = plan(text);
    assert.ok(blocks.length > 0);
    checkCover(text, blocks);
    checkSame(text, blocks);
  });
}

test("which blocks are text and which are finished HTML", () => {
  assert.deepEqual(kinds("# A *b*\n\nText `c`\nmore\n\n- a\n  - [ ] b\n\n  c\n\n1. x\n\n> q\n> > r\n>\n> - s\n\nT\n==="), [
    "heading text", "paragraph text", "list text", "list text", "quote text", "heading text",
  ]);
  assert.deepEqual(kinds("---\na: b\n---\n\n| a |\n|---|\n| b |\n\nT\n: d\n\n![p](q.png)\n\n---\n\n[TOC]\n\n> [!TIP]\n> x\n\n"
    + "```js\nx\n```\n\n```mermaid\nx\n```\n\n```math\nx\n```\n\n[a]: b\n*[c]: d\n\n[^n]\n\n[^n]: note\n[^m]: note"), [
    "front-matter widget", "table widget", "definitions widget", "picture widget", "rule widget", "contents widget",
    "alert widget", "code widget", "diagram widget", "math widget", "reference widget", "paragraph text", "notes widget", "unused-note widget",
  ]);
  // Text that has more in it than its own letters.
  assert.deepEqual(kinds("a <kbd>b</kbd>\n\na ![p](q.png)\n\n- a\n\n  ```\n  b\n  ```"), [
    "paragraph widget", "paragraph widget", "list widget",
  ]);
});

test("HTML goes up to its closing tag", () => {
  const details = "<details>\n<summary>More</summary>\n\nText with **Markdown**\n\n<details>\n\n- a\n\n</details>\n\nend\n\n</details>";
  assert.deepEqual(kinds(`${details}\n\nafter`), ["html widget", "paragraph text"]);
  assert.deepEqual(kinds("<div align=center>\n\n# T\n\n</div><div>\n\nx\n\n</div>\n\nafter"), ["html widget", "paragraph text"]);
  assert.deepEqual(kinds("<div>\n\none\n\n<details>\n\ntwo\n\n</details>\n\nthree"), [
    "html widget", "paragraph text", "html widget", "paragraph text",
  ]);
  assert.deepEqual(kinds("<div>\n\nin code: `</div>`\n\n```\n</div>\n```\n\n<!-- </div> -->"), [
    "html widget", "paragraph text", "code widget", "html widget",
  ]);
});

test("a note's label can stand alone, with empty lines after it", () => {
  const text = "a[^n]\n\n[^n]:\n\n    its text\n";
  assert.deepEqual(kinds(text), ["paragraph text", "notes widget"]);
  checkSame(text, plan(text).blocks);
});

test("tags in code spans of any length don't count", () => {
  assert.deepEqual(kinds("<div>\n\n``a ` </div>`` b\n\n</div>\n\nafter"), ["html widget", "paragraph text"]);
  assert.deepEqual(kinds("<div>\n\n`` a ` </div>\n\nafter"), ["html widget", "paragraph text"]);
});

test("many backticks don't hold up the page", () => {
  const all = Array.from({ length: 440 }, (_, i) => "`".repeat(i + 1)).join(" ");
  for (const text of ["`".repeat(100_000), "` ``".repeat(25_000), all]) {
    const start = performance.now();
    plan(`a </b> ${text}`);
    assert.ok(performance.now() - start < 1_000, `${text.slice(0, 9)}: ${performance.now() - start} ms`);
  }
});

test("a very long HTML table is one block", () => {
  assert.deepEqual(kinds(`<table>\n${"<tr><td>1</td><td>2</td></tr>\n".repeat(200_000)}</table>\n\nafter`), ["html widget", "paragraph text"]);
});

test("symbols of every kind are hidden, and only they", () => {
  const shown = (text: string) => {
    const { blocks } = plan(text);
    checkSame(text, blocks);
    assert.ok(blocks[0].body.text, `shown as HTML: ${text}`);
    return visible(blocks[0].body.source, blocks[0].body.text);
  };
  assert.equal(shown("## Two *words* ##"), "Two words");
  assert.equal(shown("***a*** __b__ ~~c~~ ==d== ++e++ H~2~O x^2^ `` ` `` \\*f\\* &copy; &amp; :smile: :+1:"),
    "a b c d e H2O x2 ` *f* © & 😄 👍");
  assert.equal(shown(`[a (b)](<x (y> "t (") [c][r] [r][] [r] <https://e.x/a_b_> https://e.x/c_d_e.\n\n[r]: /z`),
    "a (b) c r r https://e.x/a_b_ https://e.x/c_d_e.");
  assert.equal(shown("a[^n].\n\n[^n]: note"), "a1.");
  assert.equal(shown("a  \nb\\\n   c   "), "a\nb\nc");
  assert.equal(shown("a_b_c 2 * 3 * 4 \\a & b < c"), "a_b_c 2 * 3 * 4 \\a & b < c");
});

test("lists and quotes know their markers and depth", () => {
  const { lines, spans } = plan("> 3. a\n> 1. b\n>    - c\n>\n> d").blocks[0].body.text!;
  assert.deepEqual(spans.flatMap((span) => span.type === "marker" ? [span.text] : []), ["3.", "4.", "◦"]);
  assert.deepEqual(lines.map(({ quotes, lists }) => [quotes, lists]), [[1, 1], [1, 1], [1, 2], [1, 0]]);
});

test("any text is covered and shows what its HTML shows", () => {
  const parts = ["a", "b c", " ", "\n", "\n\n", "  ", "    ", "*", "**", "_", "`", "``", "~", "~~", "==", "^", "[", "]", "](x)", "[r]", "(",
    ")", "\\", "&amp;", "&", "#", "# ", "- ", "- [ ] ", "1. ", "> ", "|", "---", ":", "<", ">", "<b>", "</b>", "<div>", "</div>", "<T>", "</T>", "<!--", "!",
    "```", "\t", ":smile:", "[^n]", "\n[^n]: ", "\n[r]: /u\n", "é", "😀", "https://e.x/a", "\"", "$"];
  const seed = Number(process.env.SEED ?? Date.now() % 1e9), rounds = Number(process.env.STEPS ?? 300);
  let state = seed;
  const below = (limit: number) => {
    // `Math.imul`, because a plain product is too large to be exact, and then the texts soon repeat.
    state = (Math.imul(state, 1103515245) + 12345) >>> 0;
    return (state >>> 16) % limit;
  };
  for (let round = 0; round < rounds; round++) {
    const text = Array.from({ length: 1 + below(25) }, () => parts[below(parts.length)]).join("");
    try {
      const { blocks } = plan(text);
      checkCover(text, blocks);
      checkSame(text, blocks);
    } catch (error) {
      throw new Error(`SEED=${seed}, round ${round}: ${JSON.stringify(text)}`, { cause: error });
    }
  }
});

test("a change makes new bodies only where the source or what it needs has changed", () => {
  const planner = new Planner();
  const before = "# One\n\nplain\n\n[a][r] and HTML\n\n| x |\n|---|\n\n[TOC]\n\n[r]: /one\n";
  const old = plan(before, planner).blocks;
  const kept = (text: string) => {
    const was = new Set(old.map(({ body }) => body));
    const result = plan(text, planner).blocks.flatMap(({ body, kind }) => was.has(body) ? [] : [kind]);
    plan(before, planner).blocks.forEach(({ body }) => assert.ok(body));
    return result;
  };
  assert.deepEqual(kept(before.replace("plain", "other")), ["paragraph"]);
});

test("a changed address, heading or abbreviation reaches the blocks that show it", () => {
  const text = "# One\n\nplain\n\n[a][r]\n\n[TOC]\n\n[r]: /one";
  const changed = (to: string) => {
    const planner = new Planner();
    const old = new Set(plan(text, planner).blocks.map(({ body }) => body));
    return plan(to, planner).blocks.filter(({ body }) => !old.has(body)).map(({ body }) => body.source.split("\n")[0]);
  };
  assert.deepEqual(changed(text.replace("/one", "/two")), ["[a][r]", "[r]: /two"]);
  assert.deepEqual(changed(text.replace("One", "Two")), ["# Two", "[TOC]"]);
  assert.deepEqual(changed(`\n${text}`), []);
});
