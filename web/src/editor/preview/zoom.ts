import type { Extension } from "@codemirror/state";
import { EditorView, ViewPlugin } from "@codemirror/view";
import { listen } from "./events.ts";

/** Lets a click on a loaded picture enlarge it. In a link the click belongs to the link. */
export function zoomable(picture: HTMLImageElement, words: string) {
  if (picture.closest("a")) return;
  picture.classList.add("mid-picture");
  picture.tabIndex = 0;
  picture.setAttribute("role", "button");
  picture.setAttribute("aria-label", words ? `Enlarge picture: ${words}` : "Enlarge picture");
}

/** Small ones grow to at most this many times their size. */
const mostGrowth = 2;
/** Wider than any picture that is shown, but a drawing can say that it is any size. */
const widest = 16_000;
const edge = 16;

const open = new WeakMap<EditorView, HTMLDialogElement>();

function enlarge(picture: HTMLImageElement, view: EditorView) {
  open.get(view)?.close();
  // The system's own dialog keeps the keyboard inside, closes with Escape and then gives the focus back.
  const dialog = document.createElement("dialog"), button = dialog.appendChild(document.createElement("button"));
  dialog.className = "mid-zoom";
  dialog.setAttribute("aria-label", picture.getAttribute("aria-label")!.replace("Enlarge picture", "Picture"));
  const large = button.appendChild(document.createElement("img"));
  large.className = picture.classList.contains("mid-drawing") ? "mid-drawing" : "";
  large.alt = "";
  large.src = picture.src;

  const width = picture.naturalWidth || 300, height = picture.naturalHeight || 150, full = Math.min(width, widest);
  let isFull = false;
  const fitting = () => Math.min((dialog.clientWidth - 2 * edge) / width, (dialog.clientHeight - 2 * edge) / height, mostGrowth) * width;
  const layOut = () => {
    large.style.width = `${isFull ? full : fitting()}px`;
    button.setAttribute("aria-label", !isFull && full > fitting() + 1 ? "Show in full size" : "Close");
  };
  const sizes = new ResizeObserver(layOut);
  dialog.addEventListener("click", ({ clientX, clientY }) => {
    const before = large.getBoundingClientRect();
    if (isFull || full <= fitting() + 1) return dialog.close();
    isFull = true;
    layOut();
    // What was under the pointer stays there. From the keyboard, that is the corner.
    const after = large.getBoundingClientRect();
    dialog.scrollLeft += after.left - clientX + (clientX - before.left) / before.width * after.width;
    dialog.scrollTop += after.top - clientY + (clientY - before.top) / before.height * after.height;
  });
  dialog.addEventListener("close", () => {
    sizes.disconnect();
    dialog.remove();
    open.delete(view);
  });
  view.dom.append(dialog);
  open.set(view, dialog);
  dialog.showModal();
  sizes.observe(dialog);
}

const pictureAt = ({ target }: Event) => (target as Element).closest?.("img.mid-picture") as HTMLImageElement | null | undefined;

export const zoomPictures: Extension = [
  listen({
    click(event, view) {
      const picture = pictureAt(event);
      if (!picture || event.button !== 0) return;
      // In a heading that folds, it would fold, too.
      event.preventDefault();
      enlarge(picture, view);
    },
    keydown(event, view) {
      const picture = pictureAt(event);
      if (!picture || (event.key !== "Enter" && event.key !== " ") || event.metaKey) return;
      event.preventDefault();
      enlarge(picture, view);
    },
  }),
  // Another file, or Contents.
  ViewPlugin.define((view) => ({ destroy: () => open.get(view)?.close() })),
  EditorView.theme({
    ".mid-block .mid-picture": { cursor: "zoom-in" },
    ".mid-zoom": {
      boxSizing: "border-box", width: "100%", height: "100%", maxWidth: "none", maxHeight: "none", margin: "0", padding: "0", border: "0",
      display: "flex", overflow: "auto", outline: "none", backgroundColor: "color-mix(in srgb, var(--page) 94%, transparent)", cursor: "zoom-in",
    },
    ".mid-zoom button": {
      display: "block", flex: "none", margin: "auto", padding: "0", border: "0", background: "none", cursor: "inherit",
    },
    ".mid-zoom button[aria-label=Close]": { cursor: "zoom-out" },
    ".mid-zoom img": { display: "block", height: "auto" },
    ".mid-zoom .mid-drawing": { backgroundColor: "white" },
  }),
];
