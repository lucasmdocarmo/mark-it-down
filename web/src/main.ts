import { checked, type Editor, type PageMessage } from "./bridge.ts";
import { Contents } from "./editor/contents.ts";

declare global {
  interface Window {
    webkit: { messageHandlers: { mid: { postMessage(message: PageMessage): void } } };
    mid: Editor;
  }
}

const post = (message: PageMessage) => window.webkit.messageHandlers.mid.postMessage(message);
window.mid = checked(new Contents(document.getElementById("contents")!, post));
post({ type: "ready" });
