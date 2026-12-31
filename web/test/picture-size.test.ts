import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { pixelsOf } from "../src/render/picture-size.ts";

const sample = (name: string) => new Uint8Array(readFileSync(new URL(`../../Fixtures/samples/media/${name}`, import.meta.url)));

test("a picture's first bytes say how large it is", () => {
  for (const name of ["still.png", "still.jpg", "still.webp"]) assert.equal(pixelsOf(sample(name)), 240 * 160, name);
  assert.equal(pixelsOf(sample("wide.png")), 3000 * 200);
  assert.ok(pixelsOf(sample("moving.gif"))! > 0);
  assert.ok(pixelsOf(sample("moving.webp"))! > 0);
});

test("one that can't be told is not taken for a small one", () => {
  assert.equal(pixelsOf(new Uint8Array()), null);
  assert.equal(pixelsOf(sample("still.jpg").subarray(0, 20)), null);
  assert.equal(pixelsOf(sample("still.png").subarray(0, 18)), null);
  assert.equal(pixelsOf(sample("still.heic")), null);
  assert.equal(pixelsOf(new TextEncoder().encode("GIF")), null);
});
