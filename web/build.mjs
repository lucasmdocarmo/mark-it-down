import { copyFile, readFile, rm } from "node:fs/promises";
import { join } from "node:path";
import * as esbuild from "esbuild";

const here = import.meta.dirname;

/** Changes a library's file while it is read. Fails if a text isn't there exactly once, or the file isn't used at all. */
function patch(name, file, changes) {
  return {
    name,
    setup({ onLoad, onEnd }) {
      let isDone = false;
      onLoad({ filter: new RegExp(`/node_modules/${RegExp.escape(file)}$`) }, async ({ path }) => {
        let contents = await readFile(path, "utf8");
        for (const [theirs, ours] of changes) {
          const parts = contents.split(theirs);
          if (parts.length !== 2) throw new Error(`${file} has changed, look for "${theirs}": ${name}`);
          contents = parts.join(ours);
        }
        isDone = true;
        return { contents, loader: "js" };
      });
      onEnd(() => {
        if (!isDone) throw new Error(`${file} is not in the bundle: ${name}`);
      });
    },
  };
}

/**
 * CodeMirror replaces most of a long line with empty boxes, and keeps some text drawn around the cursor because
 * WebKit can only put input into text. It forgets the cursor that is exactly where a box begins or ends, as it is
 * at either end of a line that is scrolled away: WebKit then puts the input at the other side of the box. This makes
 * CodeMirror count those two places as well.
 */
const textAroundCursor = patch("test long lines", "@codemirror/view/dist/index.js", [
  ["pos > from && pos < to) {\n                    addGap(", "pos >= from && pos <= to) {\n                    addGap("],
  ["!avoid.some(pos => gap.from < pos && gap.to > pos)", "!avoid.some(pos => gap.from <= pos && gap.to >= pos)"],
]);

/**
 * flowchart.js keeps shapes under the names that the document gives them, in objects where `__proto__` and
 * `constructor` mean parts of every object of the page. And a connection may have any name, so that it can take the
 * place of anything the library knows about a shape. The rest is explained in flowchart-shapes.ts.
 */
const ourShapes = `require(${JSON.stringify(join(here, "src/render/diagrams/flowchart-shapes.ts"))})`;
const shapesInFlowcharts = patch("test hostile flowcharts", "flowchart.js/src/flowchart.parse.js", [
  ["chart.symbols[symbol.key] = symbol;", `${ourShapes}.addShape(chart.symbols, symbol);`],
  ["symbols: {},", "symbols: Object.create(null),"],
  ["var dispSymbols = {};", "var dispSymbols = Object.create(null);"],
  ["lineStyle: {},", "lineStyle: Object.create(null),"],
  ["params: {}", "params: Object.create(null)"],
  ["if (iS + 1 < lenS) {", "if (iS + 1 < lenS && /^(?:next|yes|no|path[123])$/.test(next)) {"],
]);
const linesInFlowcharts = patch("test hostile flowcharts", "flowchart.js/src/flowchart.symbol.js", [
  ["line.attr(this.lineStyle[symbol.key]);", `line.attr(${ourShapes}.lineStyle(this.lineStyle[symbol.key]));`],
]);

/** KaTeX offers each font in three forms. WebKit takes the first, so only that one goes into the app. */
const oneFormOfEachFont = {
  name: "one-form-of-each-font",
  setup({ onLoad }) {
    onLoad({ filter: /katex\/dist\/katex\.min\.css$/ }, async ({ path }) => {
      const theirs = await readFile(path, "utf8");
      const contents = theirs.replace(/,url\([^)]+\.(?:woff|ttf)\) format\("(?:woff|truetype)"\)/g, "");
      if (contents === theirs || /\.(?:woff|ttf)\)/.test(contents)) throw new Error("katex.min.css has changed: look at its fonts");
      return { contents, loader: "css" };
    });
  },
};

export async function build(outdir) {
  await rm(outdir, { recursive: true, force: true });
  await esbuild.build({
    entryPoints: {
      main: join(here, "src/main.ts"),
      // For the self-test suites. index.html doesn't load it.
      selftest: join(here, "src/selftest.ts"),
      "diagram-worker": join(here, "src/render/diagrams/worker/worker.ts"),
      "editor/find-worker": join(here, "src/editor/find-worker.ts"),
      katex: join(here, "node_modules/katex/dist/katex.min.css"),
    },
    outdir,
    bundle: true,
    format: "esm",
    splitting: true,
    target: "safari18",
    chunkNames: "chunks/[name]-[hash]",
    assetNames: "fonts/[name]-[hash]",
    loader: { ".woff2": "file" },
    logLevel: "warning",
    plugins: [textAroundCursor, shapesInFlowcharts, linesInFlowcharts, oneFormOfEachFont],
  });
  await copyFile(join(here, "index.html"), join(outdir, "index.html"));
}

if (import.meta.main) await build(join(here, "dist"));
