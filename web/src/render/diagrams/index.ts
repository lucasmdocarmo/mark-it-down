/** Draws the diagrams of the languages it lists. What `render` returns is clean and new each time. */
export interface DiagramRenderer {
  languages: string[];
  /**
   * Rejects with a message for the reader if the source has a mistake or is too large. `signal` ends the work at once
   * where a library runs beside the page.
   */
  render(source: string, dark: boolean, signal: AbortSignal): Promise<SVGElement>;
}

// Each of these is a file of its own in the bundle, together with its library.
const loaders: Record<string, () => Promise<DiagramRenderer>> = {
  mermaid: () => import("./mermaid.ts").then((module) => module.default),
  sequence: () => import("./sequence.ts").then((module) => module.default),
  dot: () => import("./in-worker.ts").then((module) => module.graphviz),
  graphviz: () => import("./in-worker.ts").then((module) => module.graphviz),
  flowchart: () => import("./flowchart.ts").then((module) => module.default),
  "vega-lite": () => import("./in-worker.ts").then((module) => module.vegaLite),
};

/** Whether a code block of this language is a diagram. Loads nothing. */
export function isDiagram(language: string): boolean {
  return Object.hasOwn(loaders, language.toLowerCase());
}

/** The renderer for a language, or null if it is not a diagram's. */
export async function diagramFor(language: string): Promise<DiagramRenderer | null> {
  if (!isDiagram(language)) return null;
  return loaders[language.toLowerCase()]();
}
