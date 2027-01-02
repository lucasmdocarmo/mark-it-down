import type { KatexOptions } from "katex";
import { addLook } from "./look.ts";
import { prepare, usesChemistry, withDollars } from "./macros.ts";
import { problem } from "./problem.ts";

/** Characters. A longer formula is shown as its source, because KaTeX can't be stopped once it has begun. */
export const longestFormula = 10_000;
/** Characters, of all formulas in one block. Each counts as at least `leastFormula`, for its elements in the page. */
const mostInBlock = 50_000;
const leastFormula = 50;
/** Milliseconds of drawing, after which the page gets to scroll and to answer. */
const turn = 8;

/** KaTeX paints what it doesn't know, or isn't trusted with, in this colour. Nobody else asks for exactly this one. */
const unknown = { color: "#cc0102", computed: "rgb(204, 1, 2)" };

const options: KatexOptions = {
  throwOnError: false,
  errorColor: unknown.color,
  // No links, pictures, classes, ids or styles from the document.
  trust: false,
  strict: "ignore",
  maxSize: 50,
};

let library: Promise<typeof import("katex")["default"]> | undefined;
/** `\ce` and `\pu`, which add themselves to KaTeX. */
let chemistry: Promise<unknown> | undefined;

function load() {
  return library ??= Promise.all([import("katex"), styles()]).then(([{ default: katex }]) => katex);
}

/** KaTeX's own sheet, and through it its fonts, from the app. Without it formulas are plain but still there. */
function styles(): Promise<unknown> {
  const link = document.createElement("link");
  link.rel = "stylesheet";
  link.href = "katex.css";
  return new Promise((resolve) => {
    link.onload = link.onerror = resolve;
    document.head.append(link);
  });
}

/**
 * One formula, ready to put into the page: KaTeX's own elements, or one line about the mistake and the source.
 * `display` is a formula on a line of its own; it scrolls in its box if it is too wide. KaTeX is loaded on first use,
 * after that the result is there before the page is painted again. It must not go through `sanitize`, which would
 * remove the styles that KaTeX places everything with. `macros` are a project's or a document's own, by name with the
 * `\`.
 */
export async function mathFragment(
  source: string, display: boolean, macros: Record<string, string> = {},
): Promise<DocumentFragment> {
  if (source.length > longestFormula) return problem("This formula is too long to be shown.", source, !display);
  const katex = await load();
  const ready = prepare(source, macros);
  if (usesChemistry.test(source) || Object.keys(ready.macros).some((name) => usesChemistry.test(macros[name]))) {
    await (chemistry ??= import("katex/contrib/mhchem"));
  }
  addLook();
  const box = document.createElement(display ? "div" : "span");
  box.className = display ? "mid-math-display" : "mid-math";
  try {
    // Builds elements itself; no HTML is parsed.
    const own = ready.macros as KatexOptions["macros"];
    katex.render(source, box, { ...options, displayMode: display, maxExpand: ready.maxExpand, macros: own });
  } catch {
    const why = ready.overspent() ? "This formula’s macros repeat too much to be shown."
      : "This formula is too deep to be shown.";
    return problem(why, source, !display);
  }
  const mistake = mistakeIn(box);
  if (mistake) return problem(mistake, source, !display);
  // For copying it as it was written.
  box.dataset.tex = withDollars(source, display);
  const result = document.createDocumentFragment();
  result.append(box);
  return result;
}

function mistakeIn(box: HTMLElement): string | null {
  const error = box.querySelector<HTMLElement>(".katex-error");
  if (error) {
    return error.title.replace(/^ParseError: KaTeX parse error: /, "")
      .replace(/ at end of input: [\s\S]*$/, "").replace(/ at position (\d+): [\s\S]*$/, " at character $1");
  }
  for (const element of box.querySelectorAll<HTMLElement>(".katex-html [style*=color]")) {
    if (element.style.color === unknown.computed) return `${element.textContent} can't be used in a formula here.`;
  }
  return null;
}

/**
 * Puts formulas in the place of the code that math-rules.ts made for them, anywhere in a cleaned block. In a block
 * with very many of them it takes pauses, and leaves the rest as their source.
 */
export async function drawMath(root: ParentNode, macros?: Record<string, string>): Promise<void> {
  let left = mostInBlock;
  let start = performance.now();
  for (const code of root.querySelectorAll<HTMLElement>("code[class^=language-math]")) {
    const kind = code.className;
    const isBlock = kind === "language-math" && code.parentElement?.localName === "pre";
    if (!isBlock && kind !== "language-math-inline" && kind !== "language-math-display") continue;
    const source = code.textContent;
    const isDisplay = kind !== "language-math-inline";
    left -= Math.max(leastFormula, source.length);
    const place = isBlock ? code.parentElement! : code;
    if (left < 0) {
      place.replaceWith(problem("This part has too many formulas to show them all.", source, !isDisplay));
      return;
    }
    place.replaceWith(await mathFragment(source, isDisplay, macros));
    if (performance.now() - start > turn) {
      await new Promise((resolve) => setTimeout(resolve));
      start = performance.now();
    }
  }
}

const isDisplay = (code: Element) => code.className !== "language-math-inline";

/** The formulas that are not drawn yet, written out with their dollar signs, for text that is copied. */
export function writeMath(root: ParentNode): void {
  for (const code of root.querySelectorAll("code[class^=language-math]")) {
    code.textContent = withDollars(code.textContent, isDisplay(code));
  }
}
