import { longestDrawing } from "../limits.ts";

/**
 * Runs beside the page, for the libraries that a short source can keep busy for hours. It knows nothing but the
 * source it is sent, and gives back text. The page ends it when it takes too long; see in-worker.ts.
 */
export interface Task {
  language: "graphviz" | "vega-lite";
  source: string;
  dark: boolean;
}

/** `isBroken`: the library may not work any more, so this worker must not get another task. */
export type Answer = { svg: string } | { error: string; isBroken: boolean };

const libraries: Record<Task["language"], () => Promise<{ draw(source: string, dark: boolean): string | Promise<string> }>> = {
  graphviz: () => import("./graphviz.ts"),
  "vega-lite": () => import("./vega-lite.ts"),
};

addEventListener("message", async ({ data, ports: [port] }: MessageEvent<Task>) => {
  port.postMessage(await answer(data));
});

async function answer({ language, source, dark }: Task): Promise<Answer> {
  try {
    const svg = await (await libraries[language]()).draw(source, dark);
    if (svg.length > longestDrawing) return { error: "This diagram is too large to be drawn.", isBroken: false };
    return { svg };
  } catch (error) {
    // Out of memory, out of its own memory, or out of stack.
    if (!(error instanceof Error) || error instanceof WebAssembly.RuntimeError || error instanceof RangeError) {
      return { error: "This diagram can't be drawn.", isBroken: true };
    }
    return { error: error.message, isBroken: false };
  }
}
