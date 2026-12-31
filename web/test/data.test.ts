import assert from "node:assert/strict";
import { test } from "node:test";
import { frontMatterEntries, readRows } from "../src/editor/preview/data.ts";

test("rows are read with quotes, separators and line ends in them", () => {
  assert.deepEqual(readRows('a,"b, c","say ""hi"""\n\n1,"two\nlines",\n', ",", 10), {
    rows: [["a", "b, c", 'say "hi"'], ["1", "two\nlines", ""]], total: 2, columns: 3,
  });
  assert.deepEqual(readRows("a\tb,c", "\t", 10).rows, [["a", "b,c"]]);
  assert.deepEqual(readRows('a,"never closed\nb', ",", 10).rows, [["a", "never closed\nb"]]);
});

test("rows over the limit are only counted", () => {
  const { rows, total } = readRows("a\n".repeat(7), ",", 5);
  assert.deepEqual([rows.length, total], [5, 7]);
});

test("simple front matter becomes names and values", () => {
  assert.deepEqual(frontMatterEntries('---\ntitle: "A: b" # why\ntags: [x, \'y z\']\nmore:\n  - one\n  - two\n---\n'),
    [["title", "A: b"], ["tags", "x, y z"], ["more", "one, two"]]);
});

test("front matter with more in it is left to be shown as code", () => {
  for (const body of ["a:\n  b: c", "a: |\n  text", "a: {b: c}", "a:\n  - b: c", "a: &x 1", "no entry"]) {
    assert.equal(frontMatterEntries(`---\n${body}\n---\n`), null, body);
  }
});

test("front matter made to be slow doesn't hold up the page", () => {
  const worst = (length: number) => ["a: b" + " ".repeat(length) + "c", `a: "${'"\\'.repeat(length / 2)}`, `a: [${"' ".repeat(length / 2)}`,
    `a: [${'"\\'.repeat(length / 2)}`, "a" + " ".repeat(length) + "b", "- " + " ".repeat(length) + "x", "a: 'b'" + " ".repeat(length) + "c",
    "a: [b]" + " ".repeat(length) + "c"].map((body) => `---\n${body}\n---\n`);
  for (const length of [4_900, 60_000]) {
    for (const source of worst(length)) {
      // The best of three, because a busy Mac can stop any of them for a moment.
      const time = Math.min(...[1, 2, 3].map(() => {
        const start = performance.now();
        frontMatterEntries(source);
        return performance.now() - start;
      }));
      assert.ok(time < 50, `${source.slice(0, 20)} ${length}: ${time} ms`);
    }
  }
});
