import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { highlight, languagesReady } from "../src/render/code.ts";
import { collectContext } from "../src/render/context.ts";
import { frontMatter, renderBlock } from "../src/render/markdown.ts";

const samples = join(import.meta.dirname, "../../Fixtures/samples");
const read = (name: string) => readFileSync(join(samples, `${name}.md`), "utf8");
const whole = (text: string) => renderBlock(text, collectContext(text));

/** Renders a sample and checks that each part is there, in this order. */
function shows(name: string, ...parts: string[]): string {
  const html = whole(read(name));
  let at = 0;
  for (const part of parts) {
    const found = html.indexOf(part, at);
    assert.ok(found >= 0, `${name}: no ${JSON.stringify(part)} after ${at} in\n${html}`);
    at = found + part.length;
  }
  return html;
}

test("headings", () => {
  shows("headings", `<h1 id="one">One</h1>`, `<h2 id="two-words">Two <em>words</em></h2>`, `<h3 id="three">`,
    `<h4 id="four">`, `<h5 id="five">`, `<h6 id="six">`, `<h1 id="underlined">`, `<h2 id="also-underlined">`);
});

test("emphasis", () => {
  shows("emphasis", "<em>slanted</em>, <em>slanted</em>", "<strong>bold</strong>, <strong>bold</strong>",
    "<em><strong>both</strong></em>", "mid<em>dle</em> of a word, and snake_case_words stay");
});

test("lists", () => {
  shows("lists", "<ul>\n<li>apples</li>", "<li>pears\n<ul>\n<li>green</li>", "<li>\n<p>a loose item</p>",
    `<ol start="3">`, "<li>fourth\n<ol>\n<li>inner</li>");
});

test("quotes", () => {
  shows("quotes", "<blockquote>\n<p>A quote<br>\nof two lines.</p>\n<blockquote>\n<p>A quote in the quote.</p>");
});

test("rules", () => {
  assert.equal(shows("rules", "<p>Above</p>\n<hr>", "<hr>\n<p>Below</p>").match(/<hr>/g)?.length, 2);
});

test("links, with one whose address comes at the end of the file", () => {
  shows("links", `<a href="https://example.com/page" title="A title">A page</a>`, `<a href="notes/other%20file.md">`,
    `<a href="notes/a%20b.md">`, `<a href="https://example.com/auto">https://example.com/auto</a>`,
    ...["by name", "ref", "ref"].map((text) => `<a href="https://example.com/reference" title="At the end">${text}</a>`));
});

test("images", () => {
  shows("images", `<img src="pictures/cat.png" alt="A cat" title="The cat">`, `<img src="https://example.com/icon.svg"`,
    `<img src="pictures/dog.webp" alt="by name">`);
});

test("a large picture whose address stands at the end of the file, in a block alone", () => {
  const address = `data:image/png;base64,${"A".repeat(300_000)}`;
  const html = renderBlock("![][image1]", collectContext(`![][image1]\n\n[image1]: <${address}>`));
  assert.ok(html.includes(`<img src="${address}"`), html.slice(0, 100));
});

test("tables, with alignment that needs no style", () => {
  const html = shows("tables", "<th>Name</th>", `<th align="left">Left</th>`, `<th align="center">Middle</th>`,
    `<th align="right">Right</th>`, "<td><em>a</em></td>", "<td><code>|</code></td>", `<td align="left">x | y</td>`);
  assert.doesNotMatch(html, /style/);
});

test("task lists", () => {
  const box = `<input type="checkbox" class="task-list-item-checkbox" disabled`;
  const html = shows("tasks", `<ul class="contains-task-list">`, `<li class="task-list-item">${box}> to do</li>`,
    `${box} checked> done`, `${box} checked> <strong>also</strong> done`, "<li>not a task</li>", "<li>[y] neither</li>",
    `<ol class="contains-task-list">`, `${box}> numbered`);
  assert.equal(html.match(/<input/g)?.length, 4);
});

test("strikethrough and subscript don't take each other's sign", () => {
  shows("strikethrough", "This is <s>wrong</s> right.");
  shows("subscript", "H<sub>2</sub>O is water, <s>not</s> earth.");
});

test("bare links", () => {
  const html = shows("bare-links", `<a href="https://example.com/a_b?c=d">https://example.com/a_b?c=d</a>. Or`,
    `<a href="http://www.example.com/x">www.example.com/x</a>, or`, `<a href="mailto:someone@example.com">`,
    "README.md and example.com are only text", "<code>https://example.com/code</code>");
  assert.equal(html.match(/<a /g)?.length, 3);
});

test("alerts", () => {
  const html = shows("alerts", ...["note", "tip", "important", "warning", "caution"].flatMap((kind) => [
    `<div class="markdown-alert markdown-alert-${kind}">`, `<p class="markdown-alert-title">${kind[0].toUpperCase()}${kind.slice(1)}</p>`,
  ]), "<blockquote>\n<p>[!OTHER]");
  assert.match(html, /Do it <em>better<\/em>/);
});

test("footnotes are numbered by first mention and stand at the end", () => {
  const html = shows("footnotes",
    `text<sup class="footnote-ref"><a href="#fn1" id="fnref1">1</a></sup>, then another<sup class="footnote-ref"><a href="#fn2" id="fnref2">2</a></sup>`,
    `again<sup class="footnote-ref"><a href="#fn1" id="fnref1:1">1</a></sup>`, `<a href="#fn3" id="fnref3">3</a>`,
    `<section class="footnotes">`, `<li id="fn1"`, "The note called b", "with a second line", "<p>And a second paragraph.",
    `<a href="#fnref1" class="footnote-backref">`, `<a href="#fnref1:1"`, `<li id="fn2"`, "called a", `<li id="fn3"`,
    "Like <em>this</em>.");
  assert.doesNotMatch(html, /Nobody|unused/);
});

test("a block on its own keeps the document's footnote numbers", () => {
  const ctx = collectContext(read("footnotes"));
  assert.deepEqual([...ctx.footnotes.keys()], ["b", "a", "^Like *this*."]);
  assert.equal(ctx.footnotes.get("a"), "The note called a.");
  assert.equal(ctx.footnotes.get("b"), "The note called b,\nwith a second line.\n\nAnd a second paragraph.");
  assert.equal(renderBlock("Only[^a].", ctx),
    `<p>Only<sup class="footnote-ref"><a href="#fn2" id="fnref2">2</a></sup>.</p>\n`);
  assert.match(renderBlock("[^a]: The note called a.", ctx), /<li id="fn2" value="2".*>.*The note called a\./s);
  assert.match(renderBlock("One written in place^[Like *this*.].", ctx), /href="#fn3"[^]*<li id="fn3" value="3"/);
});

test("front matter in YAML, TOML and JSON, and only at the start", () => {
  shows("front-matter-yaml", `<pre class="front-matter"><code class="language-yaml">`, "title", `<h1 id="text">`);
  shows("front-matter-toml", `<code class="language-toml">`, "title", `<h1 id="text">`);
  shows("front-matter-json", `<code class="language-json">`, "title", `<h1 id="text">`);
  assert.doesNotMatch(shows("not-front-matter", "<hr>", "<p>Text between", "<hr>"), /front-matter/);
  assert.deepEqual(frontMatter(read("front-matter-yaml"))?.lines, 4);
  assert.deepEqual(frontMatter("---\na: 1\n...\n\n\nb"), { language: "yaml", body: "a: 1", lines: 3 });
  assert.deepEqual(frontMatter("---\n\ntitle: 1\n---\n"), { language: "yaml", body: "\ntitle: 1", lines: 4 });
  for (const other of ["---\n---\n", "---\na: 1\n", "+++\na = 1\n---\n", "{\nnot json\n}\n", "a\n---\nb: 1\n---\n",
    "---\n\nNote: this is prose.\n\n---\n"]) {
    assert.equal(frontMatter(other), null, other);
  }
  const ctx = collectContext("text");
  assert.doesNotMatch(renderBlock("---\na: 1\n---\n", ctx, 5), /front-matter/);
  assert.doesNotMatch(whole("> ---\n> a: 1\n> ---\n"), /front-matter/);
});

test("[TOC]", () => {
  shows("contents-table", `<nav class="toc"><ul><li><a href="#book">Book</a><ul><li><a href="#part-one">Part one</a>`
    + `<ul><li><a href="#detail">Detail</a></li></ul></li><li><a href="#part-two">Part two</a></li></ul></li></ul></nav>`);
  assert.match(whole("### Deep\n\n# Top\n\n[toc]"), /<nav class="toc"><ul><li>.*Deep<\/a><\/li><li>.*Top<\/a><\/li><\/ul><\/nav>/);
  assert.doesNotMatch(whole("# A\n\nSee [TOC] here\n\n[TOC]\nmore"), /<nav/);
});

test("many [TOC] stay small, also when each block is rendered alone", () => {
  const text = `# ${"x".repeat(32_000)}\n\n` + "[TOC]\n\n".repeat(5_000);
  const ctx = collectContext(text);
  assert.match(renderBlock("[TOC]", ctx, 2), /<nav/);
  assert.ok(renderBlock(text, ctx).length < 3_000_000);
  let total = 0;
  for (let i = 0; i < 5_000; i++) total += renderBlock("[TOC]", ctx, 2 + 2 * i).length;
  assert.ok(total < 3_000_000, String(total));
});

test("marked, inserted, superscript", () => {
  shows("highlight", "is <mark>marked</mark> text, and a == b is not");
  shows("inserted", "is <ins>new</ins> text, and C++ is not");
  shows("superscript", "29<sup>th</sup> of x<sup>2</sup>.");
});

test("definition lists", () => {
  shows("definition-lists", "<dl>\n<dt>Term</dt>\n<dd>What it means.</dd>", "<dd>One meaning.</dd>",
    "<dd>Another <em>meaning</em>.</dd>");
});

test("abbreviations, also in a block far from their definition", () => {
  shows("abbreviations", `<abbr title="Hyper Text Markup Language">HTML</abbr> is a language. XHTML is not`);
  assert.match(renderBlock("HTML", collectContext(read("abbreviations"))), /<abbr title="Hyper/);
});

test("emoji", () => {
  shows("emoji", "A 😄 and a 👍, but not :nosuchemoji:, <code>:smile:</code> or :) either.");
});

test("heading anchors are GitHub's", () => {
  const ctx = collectContext(read("heading-anchors"));
  assert.deepEqual(ctx.headings.map(({ slug }) => slug), ["same", "same-1", "same-2", "same-1-1", "whats-new-in-v20",
    "rocket-start", "überschrift--straße", "日本語の見出し", "привет-мир", "a_b---c", ""]);
  assert.deepEqual(ctx.headings[2], { level: 3, text: "Same", slug: "same-2", line: 4 });
  assert.equal(ctx.headings[5].text, "🚀 Start");
  shows("heading-anchors", ...ctx.headings.filter(({ slug }) => slug).map(({ slug }) => `id="${slug}"`), `href="#same-2"`);
  // A repeated heading on its own.
  assert.match(renderBlock("### Same", ctx, 4), /id="same-2"/);
  assert.match(renderBlock("> ## Not known", ctx, 4), /<h2>/);
});

test("right-to-left text", () => {
  shows("right-to-left", ` dir="rtl">שלום עולם</h1>`, `<p dir="rtl">مرحبا`, `<p dir="ltr">Left`, `<ul dir="rtl">`,
    `<li dir="rtl">פריט`, `<li dir="ltr">second`);
  assert.doesNotMatch(whole(read("lists")), /dir=/);
});

test("HTML in Markdown passes through, with Markdown inside", () => {
  shows("html", "<details open>", "<strong>Markdown</strong>", "<li>a list</li>", "</details>", "<kbd>⌘</kbd>",
    "H<sub>2</sub>O", `<p align="center"><img`, "<picture>", "<video", "<audio", `<th colspan="2">`);
  shows("frame", "<iframe");
});

test("a line break in the file is a line break on the page", () => {
  shows("line-breaks", "First line<br>\nsecond line", "Two spaces<br>\nor a backslash<br>\nare");
});

test("prices stay text", () => {
  shows("dollars", "<p>It costs $5 and $10, or $20.</p>");
});

test("code, with colours once the language is there", async () => {
  shows("code", "<code>inline &lt;code&gt;</code>", `<pre><code class="language-js">`, "&lt;b&gt;",
    `<code class="language-nosuchlanguage">plain &amp; simple\n</code>`, "<pre><code>indented\n</code></pre>",
    `<code class="language-mermaid">graph TD\n  A --&gt; B\n</code>`);
  await languagesReady();
  assert.equal(languagesReady(), null);
  shows("code", `<pre><code class="language-js"><span class="tok-keyword">const</span>`,
    `<span class="tok-string">&quot;&lt;b&gt;&quot;</span>`.replaceAll("&quot;", `"`), "</code></pre>");
  for (const name of ["py", "Python", "c++", "c#", "sh", "ts", "yml", "rs"]) highlight("x", name);
  await languagesReady();
  for (const name of ["py", "Python", "c++", "c#", "sh", "ts", "yml", "rs"]) assert.notEqual(highlight("x", name), "", name);
});

test("a lot of code is shown plain, and quickly", async () => {
  highlight("", "js");
  await languagesReady();
  assert.notEqual(highlight("a;".repeat(100), "js"), "");
  assert.equal(highlight("a".repeat(100_001), "js"), "");
  const start = performance.now();
  highlight("[({".repeat(33_000), "js");
  assert.ok(performance.now() - start < 1000);
});

test("rendering a block leaves the context as it was", () => {
  const ctx = collectContext("[a]: /one\n\n# H");
  renderBlock("[b]: /two\n\n*[X]: y\n\n[^n]: z\n\n[a][b] X[^n] ^[in]", ctx);
  assert.deepEqual(ctx, collectContext("[a]: /one\n\n# H"));
});

test("names that exist on every object are only names", () => {
  const html = whole("[constructor] [toString] [^constructor] constructor :constructor: :toString:\n\n"
    + "# constructor\n\n# valueOf\n\n# `__proto__`\n\n```constructor\nx\n```\n");
  assert.match(html, /<p>\[constructor\] \[toString\] \[\^constructor\] constructor :constructor: :toString:<\/p>/);
  assert.match(html, /<h1 id="constructor">[^]*<h1 id="valueof">[^]*<h1 id="__proto__">/);
  const defined = whole("[__proto__]: /x\n\n[__proto__] [^__proto__] __proto__\n\n[^__proto__]: note\n\n*[__proto__]: title");
  assert.match(defined, /<a href="\/x">/);
  assert.match(defined, /<li id="fn1"/);
});

test("other line ends give the same", () => {
  for (const name of ["footnotes", "front-matter-json", "headings"]) {
    const text = read(name);
    assert.deepEqual(collectContext(text.replaceAll("\n", "\r\n")), collectContext(text));
    assert.equal(whole(text.replaceAll("\n", "\r\n")), whole(text));
  }
});

test("the context of 1 MB takes well under 100 ms", () => {
  const all = ["headings", "emphasis", "lists", "quotes", "code", "links", "tables", "tasks", "footnotes", "html",
    "abbreviations", "definition-lists", "alerts", "heading-anchors", "right-to-left"].map(read).join("\n\n");
  const text = all.repeat(Math.ceil(1_000_000 / all.length));
  // The quickest counts, since other work on this Mac only ever adds. When it is busy, that takes more tries.
  const times: number[] = [];
  while (times.length < 40 && !(Math.min(...times) < 100)) {
    const start = performance.now();
    collectContext(text);
    times.push(performance.now() - start);
  }
  assert.ok(Math.min(...times) < 100, times.map(Math.round).join(" "));
});
