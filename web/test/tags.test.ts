import assert from "node:assert/strict";
import { test } from "node:test";
import { languagesReady } from "../src/render/code.ts";
import { collectContext } from "../src/render/context.ts";
import { renderBlock } from "../src/render/markdown.ts";

const html = (source: string) => renderBlock(source, collectContext(source));

test("tags that don't exist are text", () => {
  assert.equal(html("A Vec<T> and a List<String> here"), "<p>A Vec&lt;T&gt; and a List&lt;String&gt; here</p>\n");
  assert.equal(html("a <Badge color=\"x&y\">new</Badge>"), "<p>a &lt;Badge color=&quot;x&amp;y&quot;&gt;new&lt;/Badge&gt;</p>\n");
  assert.equal(html("<div>\na <T> b <!-- <T> -->\n</div>"), "<div>\na &lt;T&gt; b \n</div>");
});

test("tags of HTML, SVG and MathML stay tags", () => {
  for (const source of ["a <B>b</B> <kbd>c</kbd> <font color=red>d</font>", "<svg><linearGradient id=a></linearGradient><feBlend/></svg>",
    "<math><mi>x</mi></math>", "<p title=\"Vec<T>\">a</p>", "<svg>\n<sodipodi:namedview id=\"a\"/>\n</svg>"]) {
    assert.ok(html(source).includes(source), html(source));
  }
});

test("comments go, up to where a browser ends them, and only comments", () => {
  assert.equal(html("<div>a<!-- b -->c<!-->d<!--->e<!-- f --!>g</div>"), "<div>acdeg</div>");
  assert.equal(html("a <i title=\"<!-- b -->\">c</i> <!-- d -->e"), "<p>a <i title=\"<!-- b -->\">c</i> e</p>\n");
  assert.equal(html("<div>\na\n<!-- b"), "<div>\na\n<!-- b");
});

test("components of MDX are code", () => {
  assert.equal(html("<Chart year={2018} />"), '<pre><code class="language-jsx">&lt;Chart year={2018} /&gt;</code></pre>\n');
  assert.equal(html("<Note>\n\nIn *it*\n\n</Note>"), '<pre><code class="language-jsx">&lt;Note&gt;</code></pre>\n<p>In <em>it</em></p>\n'
    + '<pre><code class="language-jsx">&lt;/Note&gt;</code></pre>\n');
});

test("a heading's name in the list of contents has such text in it too", () => {
  assert.deepEqual(collectContext("# Vec<T>\n").headings.map(({ text, slug }) => [text, slug]), [["Vec<T>", "vec"]]);
});

test("many tags in front of an open quote don't hold up the page", () => {
  const start = performance.now();
  html(`<div>\n${'<a "'.repeat(100_000)}'\n</div>`);
  collectContext(`# ${'<a "'.repeat(20_000)}`);
  assert.ok(performance.now() - start < 1_000, `${performance.now() - start} ms`);
});

// Last, because it loads the language.
test("a component that only ends isn't colored", async () => {
  html("<Note>");
  await languagesReady();
  assert.match(html("<Note>"), /tok-/);
  assert.equal(html("</Note>"), '<pre><code class="language-jsx">&lt;/Note&gt;</code></pre>\n');
});
