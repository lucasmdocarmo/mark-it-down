import {
  acceptCompletion, autocompletion, closeBrackets, closeCompletion, moveCompletionSelection, startCompletion,
} from "@codemirror/autocomplete";
import { EditorState, type Extension, Prec, type Text } from "@codemirror/state";
import { EditorView, keymap } from "@codemirror/view";
import type { ProjectWords } from "../../bridge.ts";
import { hasLongLine } from "../documents.ts";
import { typed } from "./closing.ts";
import { opensList, texCompletions } from "./completion.ts";
import { formulaHover } from "./hover.ts";
import { coloring, longestColored } from "./language.ts";

export { prose } from "./words.ts";

/** All that a TeX file, or a BibTeX one, has in the editor besides its text. */
export function support(isBib: boolean, words: () => ProjectWords | undefined, doc: Text): Extension {
  const colors = doc.length > longestColored || hasLongLine(doc) ? [] : coloring(isBib);
  if (isBib) return colors;
  return [colors, writing(words), formulaHover(words), look];
}

/** Completion and closing. None of it does anything in a read-only file. */
export function writing(words: () => ProjectWords | undefined): Extension {
  return [
    // Before the editor's own Return and Tab. Each of these does nothing while no list is open.
    Prec.highest(keymap.of([
      { key: "Ctrl-Space", run: startCompletion },
      { key: "Escape", run: closeCompletion },
      { key: "ArrowDown", run: moveCompletionSelection(true) },
      { key: "ArrowUp", run: moveCompletionSelection(false) },
      { key: "PageDown", run: moveCompletionSelection(true, "page") },
      { key: "PageUp", run: moveCompletionSelection(false, "page") },
      { key: "Enter", run: acceptCompletion },
      { key: "Tab", run: acceptCompletion },
    ])),
    Prec.high(EditorView.inputHandler.of((view, from, to, text) => {
      const { main } = view.state.selection;
      if (view.composing || from !== main.from || to !== main.to) return false;
      const transactions = typed(view.state, text);
      for (const transaction of transactions ?? []) view.dispatch(transaction);
      return transactions !== null;
    })),
    closeBrackets(),
    EditorState.languageData.of(() => [{ closeBrackets: { brackets: ["{", "[", "$"] } }]),
    autocompletion({
      override: [texCompletions(words)], defaultKeymap: false, icons: false, activateOnCompletion: opensList,
    }),
  ];
}

// CodeMirror's own colors are for a light page only.
const look = EditorView.theme({
  ".cm-tooltip": {
    backgroundColor: "var(--page)",
    color: "CanvasText",
    border: "1px solid color-mix(in srgb, CanvasText 18%, var(--page))",
    borderRadius: "6px",
    boxShadow: "0 4px 14px rgb(0 0 0 / 18%)",
  },
  ".cm-tooltip.cm-tooltip-autocomplete > ul": { fontFamily: "ui-monospace, monospace", fontSize: "12px" },
  ".cm-tooltip.cm-tooltip-autocomplete > ul > li[aria-selected]": {
    backgroundColor: "-apple-system-selected-content-background", color: "white",
  },
  ".cm-completionDetail": { fontStyle: "normal", opacity: "0.65" },
  ".mid-formula-tip": { padding: "4px 10px", maxWidth: "min(720px, 90vw)", maxHeight: "50vh", overflow: "auto" },
  ".mid-formula-tip .mid-math-display": { margin: "0" },
} satisfies Record<string, Record<string, string>>);
