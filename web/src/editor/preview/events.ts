import type { Extension } from "@codemirror/state";
import { type EditorView, ViewPlugin } from "@codemirror/view";

type Handlers = { [Type in keyof HTMLElementEventMap]?: (event: HTMLElementEventMap[Type], view: EditorView) => void };

/** Handlers that come before CodeMirror's own, and that also hear what happens inside a widget. */
export function listen(handlers: Handlers): Extension {
  return ViewPlugin.define((view) => {
    const leaving = new AbortController();
    for (const [type, handler] of Object.entries(handlers)) {
      const heard = (event: Event) => (handler as (event: Event, view: EditorView) => void)(event, view);
      view.scrollDOM.addEventListener(type, heard, { capture: true, signal: leaving.signal });
    }
    return { destroy: () => leaving.abort() };
  });
}
