import { addLook } from "../look.ts";
import { problem } from "../problem.ts";
import { diagramFor } from "./index.ts";

export { documentOpened } from "./ended.ts";

/** Milliseconds, with loading the library. After that the source is shown. */
const patience = 5000;
/** The same for a diagram that nobody waits for any more. Ending it at once would cost a worker for every letter typed. */
const patienceWhenCancelled = 2000;
/** Pixels. */
const smallestText = 9;
/** Drawing starts this far before a diagram comes into view. */
const margin = "600px";

interface Diagram {
  language: string;
  source: string;
  changed: () => void;
  /** Ends the drawing in progress, if there is one. */
  cancel?: () => void;
}

const diagrams = new Map<Element, Diagram>();
const waiting = new Set<Element>();
let busy = false;

const near = new IntersectionObserver((entries) => {
  for (const { target, isIntersecting } of entries) {
    if (isIntersecting) waiting.add(target);
    else waiting.delete(target);
  }
  void drawWaiting();
  // The second is for places that scroll inside the page. Older systems don't know it and start at the edge.
}, { rootMargin: margin, scrollMargin: margin } as IntersectionObserverInit);

const appearance = matchMedia("(prefers-color-scheme: dark)");
appearance.addEventListener("change", () => {
  for (const box of diagrams.keys()) watch(box);
});

/** Asks again whether the box is near, also if it was before. */
function watch(box: Element): void {
  near.unobserve(box);
  near.observe(box);
}

/**
 * Draws into `box`, now or later: once it is in the page and near the visible part, one diagram after the other, and
 * again whenever the appearance changes. A mistake shows one line about it and the source. `changed` is called after
 * each change, for the editor to measure the height. Call `cancelDiagram(box)` when the box goes away.
 */
export function showDiagram(box: HTMLElement, language: string, source: string, changed = () => {}): void {
  addLook();
  cancelDiagram(box);
  box.classList.add("mid-diagram");
  diagrams.set(box, { language, source, changed });
  watch(box);
}

/** Forgets the box. A drawing in progress is thrown away, and ended if it takes longer than `patienceWhenCancelled`. */
export function cancelDiagram(box: HTMLElement): void {
  near.unobserve(box);
  diagrams.get(box)?.cancel?.();
  diagrams.delete(box);
  waiting.delete(box);
}

async function drawWaiting(): Promise<void> {
  if (busy) return;
  busy = true;
  try {
    for (let box; (box = waiting.values().next().value);) {
      waiting.delete(box);
      near.unobserve(box);
      const diagram = diagrams.get(box);
      if (!diagram) continue;
      const content = await draw(diagram);
      if (diagrams.get(box) === diagram) {
        box.replaceChildren(content);
        keepReadable(box);
        diagram.changed();
      }
      // Between two drawings the page gets to scroll and to answer.
      await new Promise((resolve) => setTimeout(resolve));
    }
  } finally {
    busy = false;
    // After a mistake in `changed`, the others still get their turn.
    if (waiting.size) void drawWaiting();
  }
}

async function draw(diagram: Diagram): Promise<Node> {
  const { language, source } = diagram;
  const stop = new AbortController();
  const tooLong = new Promise<never>((_, reject) => {
    stop.signal.addEventListener("abort", () => reject(new Error("This diagram takes too long to be drawn.")));
  });
  const start = performance.now();
  let timer = setTimeout(() => stop.abort(), patience);
  diagram.cancel = () => {
    clearTimeout(timer);
    timer = setTimeout(() => stop.abort(), patienceWhenCancelled - (performance.now() - start));
  };
  try {
    const renderer = await Promise.race([diagramFor(language), tooLong]);
    return await Promise.race([renderer!.render(source, appearance.matches, stop.signal), tooLong]);
  } catch (error) {
    return problem(error instanceof Error ? error.message : String(error), source);
  } finally {
    clearTimeout(timer);
    diagram.cancel = undefined;
  }
}

/** A wide drawing shrinks to its place until its smallest text gets too small. From there on it scrolls. */
function keepReadable(box: Element): void {
  const svg = box.querySelector<SVGSVGElement>(":scope > svg");
  const width = svg?.getBoundingClientRect().width;
  if (!svg || !width) return;
  let smallest = Infinity;
  for (const text of svg.querySelectorAll("text")) {
    const scale = text.getCTM();
    if (scale && text.textContent.trim()) {
      smallest = Math.min(smallest, parseFloat(getComputedStyle(text).fontSize) * Math.hypot(scale.c, scale.d));
    }
  }
  // Never larger than the drawing itself.
  svg.style.minWidth = `${Math.min(svg.width.baseVal.value, width * smallestText / smallest)}px`;
}
