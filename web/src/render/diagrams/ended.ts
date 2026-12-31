/** WebKit lets WebAssembly compute on in a worker that was ended, so a document may cost only this many. */
const mostEnded = 2;
let ended = 0;

export function workerEnded(): void {
  ended++;
}

export function mayUseWorker(): boolean {
  return ended < mostEnded;
}

/** To be called when a document is opened: its diagrams may take their time again. */
export function documentOpened(): void {
  ended = 0;
}
