import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { build } from "../build.mjs";

// The app's content policy refuses inline code, so a page that has any would fail only at run time.
test("the built page loads its code only from module files that exist", async (t) => {
  const out = mkdtempSync(join(tmpdir(), "mid-web-"));
  t.after(() => rmSync(out, { recursive: true }));
  await build(out);

  const page = readFileSync(join(out, "index.html"), "utf8");
  const scripts = [...page.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/g)];
  assert.ok(scripts.length > 0, "the page loads no script");
  for (const [, attributes, body] of scripts) {
    assert.equal(body, "", "inline script");
    assert.match(attributes, /\btype="module"/);
    const source = /\bsrc="([^"]+)"/.exec(attributes)?.[1];
    assert.ok(source && existsSync(join(out, source)), `missing script ${source}`);
  }
  assert.doesNotMatch(page, /\son\w+=/, "inline event handler");
});
