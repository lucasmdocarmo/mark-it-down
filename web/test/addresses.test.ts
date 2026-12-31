import assert from "node:assert/strict";
import { test } from "node:test";
import { chooseSource, fileAddress, kindByName, readable, readAddress } from "../src/editor/preview/addresses.ts";

test("an address is of the web, the disk or the document itself", () => {
  const web = { place: "web", url: "https://example.com/a.png", mayLoad: true };
  assert.deepEqual(readAddress("https://example.com/a.png"), web);
  assert.deepEqual(readAddress(" //example.com/a.png "), web);
  assert.deepEqual(readAddress("HTTPS://EXAMPLE.com/a.png"), web);
  for (const address of ["http://example.com/a.png", "https://name:word@example.com/a.png", "https://name@example.com/a.png"]) {
    const read = readAddress(address);
    assert.ok(read.place === "web" && !read.mayLoad, address);
  }
  for (const path of ["a.png", "../a b.png", "/a/b.png", "./a:b.png", "\\\\example.com\\a.png", "a.png?x#y", "%2e%2e/a.png"]) {
    assert.deepEqual(readAddress(path), { place: "disk", path }, path);
  }
  assert.equal(readAddress("data:image/png;base64,AA").place, "document");
  for (const address of ["", " ", "file:///a.png", "javascript:x", "mid-file://d1/a.png", "mid-app://app/a.png", "blob:x", "https:a.png",
    "https://", "java\nscript:x", "\u0001https://example.com/"]) {
    assert.equal(readAddress(address).place, "none", address);
  }
});

test("a path is one piece of the address, whatever is in it", () => {
  const paths = ["../../a b.png", "a/b.png?x=1#y", "//host/a.png", "%2e%2e/a.png", "é\\:@.png"];
  for (const path of paths) {
    const url = new URL(fileAddress("d1", path));
    assert.equal(url.host, "d1");
    assert.equal(decodeURIComponent(url.pathname.slice(1)), path);
    assert.equal(url.search + url.hash, "");
    assert.equal(url.pathname.split("/").length, 2);
  }
  assert.equal(fileAddress("d1", "a\ud800.png"), "mid-file://d1/a%EF%BF%BD.png");
});

test("what a name says", () => {
  assert.deepEqual(["a.mp4", "A.MOV?x", "a.webm#t=1", "a.mp3", "a.flac", "a.svg", "a.svgz", "a.png", "mp4", ""].map(kindByName),
    ["video", "video", "video", "audio", "audio", "drawing", "drawing", "picture", "picture", "picture"]);
});

test("the smallest picture that is sharp enough", () => {
  const byDensity = "a.png, b.png 2x, c.png 3x", byWidth = "s.png 400w, m.png 800w,l.png 1600w";
  assert.equal(chooseSource(byDensity, 760, 1)?.address ?? null, "a.png");
  assert.equal(chooseSource(byDensity, 760, 2)?.address ?? null, "b.png");
  assert.equal(chooseSource(byDensity, 760, 5)?.address ?? null, "c.png");
  assert.equal(chooseSource(byWidth, 760, 1)?.address ?? null, "m.png");
  assert.equal(chooseSource(byWidth, 760, 2)?.address ?? null, "l.png");
  assert.equal(chooseSource("a,b.png 1x", 760, 1)?.address ?? null, "a,b.png");
  assert.equal(chooseSource("  ", 760, 1)?.address ?? null, null);
});

test("an address is shown so that it can't pretend to be another", () => {
  assert.equal(readable("#user-content-a%20b"), "#a b");
  assert.equal(readable("notes/a%20b.md"), "notes/a b.md");
  assert.equal(readable("https://ex\u0430mple.com/a b"), "https://xn--exmple-4nf.com/a%20b");
  assert.equal(readable("a\u202Egnp.exe"), "a\ufffdgnp.exe");
  assert.equal(readable("a%E2%80%AEgnp.exe\n"), "a\ufffdgnp.exe\ufffd");
  assert.equal(readable("%zz.md"), "%zz.md");
  assert.ok(readable("a".repeat(5_000)).length <= 501);
});
