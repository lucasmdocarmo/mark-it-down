import { StreamLanguage, syntaxHighlighting } from "@codemirror/language";
import { stex } from "@codemirror/legacy-modes/mode/stex";
import type { Extension } from "@codemirror/state";
import { EditorView } from "@codemirror/view";
import { classHighlighter } from "@lezer/highlight";
import { colors } from "../preview/theme.ts";
import { bibtex } from "./bibtex.ts";

/** Characters. A longer file goes without colors. */
export const longestColored = 5_000_000;

// stex calls commands "tag", for which Preview's classes have no name, and marks much math as an error.
const tex = StreamLanguage.define({
  ...stex,
  token(stream, state) {
    const token = stex.token(stream, state);
    return token === "tag" ? "macroName" : token === "error" ? null : token;
  },
});

const bib = StreamLanguage.define(bibtex);

/** The colors of a TeX file or of BibTeX, the same as Preview's code has. */
export function coloring(isBib: boolean): Extension {
  return [isBib ? bib : tex, syntaxHighlighting(classHighlighter), EditorView.theme(colors)];
}
