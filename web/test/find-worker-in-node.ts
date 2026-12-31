// Gives the worker's code, inside a thread of Node, what a browser's worker has.
import { parentPort } from "node:worker_threads";

const port = parentPort!;
Object.assign(globalThis, {
  postMessage: (message: unknown, options?: { transfer: ArrayBuffer[] }) => port.postMessage(message, options?.transfer),
});
await import("../src/editor/find-worker.ts");
port.on("message", (data) => globalThis.onmessage!({ data } as MessageEvent));
