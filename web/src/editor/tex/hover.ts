import type { Text } from "@codemirror/state";
import { type Tooltip, hoverTooltip } from "@codemirror/view";
import type { ProjectWords } from "../../bridge.ts";
import { longestFormula, mathFragment } from "../../render/math.ts";
import { isHidden, masked } from "./closing.ts";

export interface Formula {
  from: number;
  to: number;
  /** What KaTeX is given. */
  source: string;
  display: boolean;
}

const delimiters = /\\\\|\\\$|\$\$?|\\[()[\]]|\\(begin|end)\{((?:equation|align|alignat|flalign|gather|multline|eqnarray|displaymath|math)\*?)\}/g;

/** The formula around `pos`, looked for in its paragraph, since no formula goes over an empty line. */
export function formulaAt(doc: Text, pos: number): Formula | null {
  const reach = 2 * longestFormula;
  let first = doc.lineAt(pos), last = first;
  if (!first.text.trim()) return null;
  while (first.number > 1 && pos - first.from < reach && doc.line(first.number - 1).text.trim()) first = doc.line(first.number - 1);
  while (last.number < doc.lines && last.to - pos < reach && doc.line(last.number + 1).text.trim()) last = doc.line(last.number + 1);
  if (last.to - first.from > 3 * reach || isHidden(doc, first.from)) return null;
  const text = masked(doc.sliceString(first.from, last.to)), at = pos - first.from;

  let open: { from: number; inner: number; closer: string; environment: string } | null = null;
  for (const match of text.matchAll(delimiters)) {
    const [token, which, environment] = match, end = match.index + token.length;
    if (!open) {
      if (match.index > at) break;
      const closer = token === "$" || token === "$$" ? token : token === "\\(" ? "\\)" : token === "\\[" ? "\\]"
        : which === "begin" ? `\\end{${environment}}` : "";
      if (closer) open = { from: match.index, inner: end, closer, environment: environment ?? "" };
    } else if (token === open.closer) {
      if (at >= open.from && at < end) return formula(text, open, match.index, end, first.from);
      open = null;
    }
  }
  return null;
}

function formula(
  text: string, open: { from: number; inner: number; closer: string; environment: string }, closing: number, end: number,
  offset: number,
): Formula | null {
  // These KaTeX draws as a whole; of the others only what is inside.
  const whole = /^(?:align|alignat|gather)/.test(open.environment);
  // A label draws nothing, and KaTeX doesn't know it.
  const source = text.slice(whole ? open.from : open.inner, whole ? end : closing).replace(/\\label\s*\{[^{}]*\}/g, "").trim();
  if (!source || source.length > longestFormula) return null;
  const display = !(open.closer === "$" || open.closer === "\\)" || /^math\*?$/.test(open.environment));
  return { from: offset + open.from, to: offset + end, source, display };
}

/** The formula under the pointer, drawn with the project's macros. What KaTeX can't draw shows nothing. */
export function formulaHover(words: () => ProjectWords | undefined) {
  return hoverTooltip(async (view, pos): Promise<Tooltip | null> => {
    const { doc } = view.state, found = formulaAt(doc, pos);
    if (!found) return null;
    const drawn = await mathFragment(found.source, found.display, words()?.macros);
    if (view.state.doc !== doc || drawn.querySelector(".mid-problem")) return null;
    return {
      pos: found.from,
      end: found.to,
      above: true,
      create: () => {
        const dom = document.createElement("div");
        dom.className = "mid-formula-tip";
        dom.append(drawn);
        return { dom };
      },
    };
  }, { hoverTime: 300, hideOnChange: true });
}
