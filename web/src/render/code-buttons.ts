import { addLook } from "./look.ts";

/**
 * Copy and Wrap for one piece of code. Copy puts `source` on the clipboard as it is; `setWrap` is told whenever the
 * reader switches wrapping. Nothing takes the focus away from the text.
 */
export function codeButtons(source: string, setWrap: (on: boolean) => void): HTMLElement {
  addLook();
  const bar = document.createElement("div");
  bar.className = "mid-code-buttons";
  bar.contentEditable = "false";
  bar.addEventListener("mousedown", (event) => event.preventDefault());

  const button = (label: string, action: (button: HTMLButtonElement) => void) => {
    const element = document.createElement("button");
    element.type = "button";
    element.textContent = label;
    element.addEventListener("click", () => action(element));
    bar.append(element);
    return element;
  };
  let timer = 0;
  button("Copy", (copy) => {
    copy.textContent = copyText(source) ? "Copied" : "Not copied";
    clearTimeout(timer);
    timer = setTimeout(() => { copy.textContent = "Copy"; }, 1500);
  });
  button("Wrap", (wrap) => {
    const on = wrap.getAttribute("aria-pressed") !== "true";
    wrap.setAttribute("aria-pressed", String(on));
    setWrap(on);
  }).setAttribute("aria-pressed", "false");
  return bar;
}

/** Puts `pre` into a box with the two buttons, in the same place, and returns the box. */
export function addCodeButtons(pre: HTMLElement, source = pre.textContent): HTMLElement {
  const box = document.createElement("div");
  box.className = "mid-code";
  pre.replaceWith(box);
  box.append(pre, codeButtons(source, (on) => pre.classList.toggle("mid-wrapped", on)));
  return box;
}

/** `navigator.clipboard` needs a secure address, and the app's own scheme doesn't count as one. */
function copyText(text: string): boolean {
  let copied = false;
  const answer = (event: ClipboardEvent) => {
    event.clipboardData!.setData("text/plain", text);
    // Before the editor, which would put its own selection there.
    event.preventDefault();
    event.stopImmediatePropagation();
    copied = true;
  };
  window.addEventListener("copy", answer, true);
  document.execCommand("copy");
  window.removeEventListener("copy", answer, true);
  return copied;
}
