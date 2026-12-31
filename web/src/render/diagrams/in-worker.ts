import { mayUseWorker, workerEnded } from "./ended.ts";
import type { DiagramRenderer } from "./index.ts";
import { cleanDrawing } from "./svg.ts";
import type { Answer, Task } from "./worker/worker.ts";

let worker: Worker | null = null;

/** The drawing as text, not clean yet. When `signal` aborts, the worker ends, whatever it is doing. */
async function draw(task: Task, signal: AbortSignal): Promise<string> {
  signal.throwIfAborted();
  if (!mayUseWorker()) {
    throw new Error("Other diagrams took too long, so this one is not drawn. Open the file again to try once more.");
  }
  const current = worker ??= new Worker("diagram-worker.js", { type: "module" });
  const { port1: port, port2 } = new MessageChannel();
  const listeners = new AbortController();
  const { promise, resolve, reject } = Promise.withResolvers<string>();
  const end = () => {
    current.terminate();
    if (worker === current) worker = null;
  };
  port.onmessage = ({ data }: MessageEvent<Answer>) => {
    if ("svg" in data) return resolve(data.svg);
    if (data.isBroken) end();
    reject(new Error(data.error));
  };
  current.addEventListener("error", () => {
    end();
    reject(new Error("This diagram can't be drawn."));
  }, { signal: listeners.signal });
  signal.addEventListener("abort", () => {
    end();
    workerEnded();
    reject(signal.reason);
  }, { signal: listeners.signal });
  current.postMessage(task, [port2]);
  return promise.finally(() => {
    port.close();
    listeners.abort();
  });
}

export const graphviz: DiagramRenderer = {
  languages: ["dot", "graphviz"],
  async render(source, dark, signal) {
    return cleanDrawing(await draw({ language: "graphviz", source, dark }, signal), "Diagram: graph");
  },
};

export const vegaLite: DiagramRenderer = {
  languages: ["vega-lite"],
  async render(source, dark, signal) {
    return cleanDrawing(await draw({ language: "vega-lite", source, dark }, signal), "Chart");
  },
};
