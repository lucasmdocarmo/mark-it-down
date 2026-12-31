import type { Extension } from "@codemirror/state";
import { EditorView, ViewPlugin } from "@codemirror/view";
import { readable } from "./addresses.ts";
import { listen } from "./events.ts";

export const addressOf = (link: Element) => link.getAttribute("href") ?? (link as HTMLElement).dataset.address ?? "";

const lines = new WeakMap<EditorView, HTMLElement>();

function show(view: EditorView, target: EventTarget | null) {
  const line = lines.get(view), link = target instanceof Element ? target.closest("a") : null;
  if (!line) return;
  line.textContent = link ? readable(addressOf(link)) : "";
  line.hidden = !line.textContent;
}

/** A small line at the bottom says where the link under the pointer, or the one with the focus, leads. */
export const showAddresses: Extension = [
  ViewPlugin.define((view) => {
    const line = view.dom.appendChild(document.createElement("div"));
    line.className = "mid-address";
    line.hidden = true;
    // A screen reader says the link itself.
    line.ariaHidden = "true";
    lines.set(view, line);
    return {
      destroy() {
        lines.delete(view);
        line.remove();
      },
    };
  }),
  listen({
    mouseover: (event, view) => show(view, event.target),
    mouseout: (event, view) => show(view, event.relatedTarget),
    focusin: (event, view) => show(view, event.target),
    focusout: (event, view) => show(view, event.relatedTarget),
  }),
  EditorView.theme({
    ".mid-address": {
      position: "absolute", insetInlineStart: "0", bottom: "0", zIndex: "1", boxSizing: "border-box", maxWidth: "min(100%, 760px)",
      padding: "2px 10px", overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap", pointerEvents: "none",
      border: "solid color-mix(in srgb, CanvasText 16%, var(--page))", borderWidth: "1px 1px 0 0", borderStartEndRadius: "6px",
      backgroundColor: "var(--page)", color: "-apple-system-secondary-label", font: "12px/18px system-ui",
    },
  }),
];
