import assert from "node:assert/strict";
import { test } from "node:test";
import { collectContext } from "../src/render/context.ts";
import { renderBlock } from "../src/render/markdown.ts";

const whole = (text: string) => renderBlock(text, collectContext(text));

/** The formulas of a text, in order: "inline", "display" (inside a paragraph) or "block", and the source. */
function formulas(text: string): string[] {
  const found = whole(text).matchAll(/(<pre>)?<code class="language-math(?:-(inline|display))?">([\s\S]*?)<\/code>/g);
  return [...found].map(([, pre, kind, source]) => `${pre ? "block" : kind}: ${unescape(source).trim()}`);
}

const unescape = (html: string) =>
  html.replaceAll("&lt;", "<").replaceAll("&gt;", ">").replaceAll("&quot;", '"').replaceAll("&amp;", "&");

test("the four delimiters", () => {
  assert.deepEqual(formulas(String.raw`a $x_1*y*z_2$ b \(a_1 < b\) c`), ["inline: x_1*y*z_2", "inline: a_1 < b"]);
  assert.deepEqual(formulas("a $$x$$ b"), ["display: x"]);
  assert.deepEqual(formulas(String.raw`a \[x\] b`), ["display: x"]);
  assert.deepEqual(formulas("$$x$$"), ["block: x"]);
  assert.deepEqual(formulas(String.raw`\[x\]`), ["block: x"]);
});

test("formulas over several lines keep every character", () => {
  const body = String.raw`\begin{aligned}
# a &= b \\[2pt]
- c &= *d* \\
===
\end{aligned}`;
  assert.deepEqual(formulas(`$$\n${body}\n$$`), [`block: ${body}`]);
  assert.deepEqual(formulas(`\\[\n${body}\n\\]`), [`block: ${body}`]);
  assert.deepEqual(formulas(`before\n$$\n${body}\n$$\nafter`), [`block: ${body}`]);
  assert.deepEqual(formulas("> $$\n> a\n> b\n> $$\n\n- $$\n  c\n  $$"), ["block: a\nb", "block: c"]);
  assert.deepEqual(formulas("a $x +\ny$ b"), ["inline: x +\ny"]);
});

test("math blocks", () => {
  assert.deepEqual(formulas("```math\nx^2\n```"), ["block: x^2"]);
});

test("money and escaped signs stay text", () => {
  for (const [text, shown] of [
    ["$5 and $10", "$5 and $10"],
    ["$5-$10", "$5-$10"],
    ["100$/200$", "100$/200$"],
    ["$5, or 5$", "$5, or 5$"],
    ["$HOME/bin:$PATH", "$HOME/bin:$PATH"],
    ["$A$_B", "$A$_B"],
    ["a $ x$ b", "a $ x$ b"],
    ["a $x $ b", "a $x $ b"],
    [String.raw`\$x$ and \$5`, "$x$ and $5"],
    [String.raw`\\(x\\)`, String.raw`\(x\)`],
    ["$$ alone", "$$ alone"],
    ["$$$$", "$$$$"],
    [String.raw`\(\) and \( open`, "() and ( open"],
  ]) assert.equal(whole(text), `<p>${shown}</p>\n`);
  assert.deepEqual(formulas("$2x, y$ and $5 + 5$-fold"), ["inline: 2x, y", "inline: 5 + 5"]);
  assert.deepEqual(formulas(String.raw`$5 and $x$, $a\$b$`), ["inline: x", String.raw`inline: a\$b`]);
});

test("a blank line ends an open formula", () => {
  assert.deepEqual(formulas("$$\na\n\nb\n$$\n\ntext"), []);
});

test("math inside code stays code", () => {
  assert.equal(whole("`$x$` and `\\(y\\)`"), "<p><code>$x$</code> and <code>\\(y\\)</code></p>\n");
  assert.equal(whole("costs $5 `a$b`"), "<p>costs $5 <code>a$b</code></p>\n");
  assert.deepEqual(formulas("    $$x$$\n\n```\n$$\nx\n$$\n```"), []);
});

test("a formula in a heading is in its name and its id", () => {
  const text = "# The $x^2$ term\n\n[TOC]";
  assert.equal(collectContext(text).headings[0].slug, "the-x2-term");
  assert.match(whole(text), /<h1 id="the-x2-term">/);
  assert.match(whole(text), /<a href="#the-x2-term">The x\^2 term<\/a>/);
});

test("many open signs don't take long", () => {
  const start = performance.now();
  whole("\\[ a\n".repeat(16_000) + "\\] b");
  for (const sign of ["$$ a\n", "\\[ a\n", "\\( a ", "$a ", "$$a "]) whole(sign.repeat(30_000));
  assert.ok(performance.now() - start < 3000, `${performance.now() - start} ms`);
});
