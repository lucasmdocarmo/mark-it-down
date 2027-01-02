import { insertBracket } from "@codemirror/autocomplete";
import { isolateHistory } from "@codemirror/commands";
import type { EditorState, Text, TransactionSpec } from "@codemirror/state";

/** How far back a look for what is open goes, so that no key reads a whole long document. */
const lookBack = 100_000;

const hidden = /\\(?:begin\{((?:v|V)erbatim\*?|lstlisting|minted|comment|alltt)\}|verb\*?([^a-zA-Z*\s])[^\n]*?\2|[\s\S])|%[^\n]*/g;

/** The text with comments and verbatim text blanked out, so that nothing in them counts. Offsets stay. */
export function masked(text: string): string {
  let result = "", done = 0;
  const blank = (from: number, to: number) => {
    result += text.slice(done, from) + text.slice(from, to).replace(/[^\n]/g, " ");
    done = to;
  };
  hidden.lastIndex = 0;
  for (let match; (match = hidden.exec(text)); ) {
    const [found, environment, verb] = match;
    if (found[0] === "%" || verb !== undefined) blank(match.index, hidden.lastIndex);
    else if (environment !== undefined) {
      const end = text.indexOf(`\\end{${environment}}`, hidden.lastIndex);
      blank(hidden.lastIndex, end < 0 ? text.length : end);
      hidden.lastIndex = done;
    }
  }
  return result + text.slice(done);
}

/** Whether what is written at `pos` is in a comment or in verbatim text. */
export function isHidden(doc: Text, pos: number): boolean {
  return masked(`${doc.sliceString(Math.max(0, pos - lookBack), pos)}x`).endsWith(" ");
}

/** The environments that are open at `pos`, the innermost last. */
export function openEnvironments(doc: Text, pos: number): string[] {
  const open: string[] = [];
  const text = masked(doc.sliceString(Math.max(0, pos - lookBack), pos));
  for (const [, which, name] of text.matchAll(/\\(begin|end)\{([^{}\n]*)\}/g)) {
    if (which === "begin") open.push(name);
    else if (open.lastIndexOf(name) >= 0) open.length = open.lastIndexOf(name);
  }
  return open;
}

/** Whether an odd number of `\` is at the end of `text`, so that what comes next is escaped. */
export const isEscaped = (text: string) => /(?:^|[^\\])(?:\\\\)*\\$/.test(text);

/**
 * What to add after the `\begin{name}` that ends at the cursor: `\end{name}` on the next line, as a step to undo of
 * its own. The cursor stays behind the `}`, where `[h]` or `{cc}` may follow; Return then makes the body line. Null if the text goes on in the line, in a comment or verbatim text, or if the end is there already.
 */
export function closeEnvironment(state: EditorState): TransactionSpec | null {
  if (state.readOnly || state.selection.ranges.length > 1) return null;
  const { head } = state.selection.main, line = state.doc.lineAt(head);
  const before = line.text.slice(0, head - line.from), after = line.text.slice(head - line.from);
  const match = /\\begin\{([^{}\\\n]+)\}$/.exec(before);
  if (!match || !/^\s*(?:%.*)?$/.test(after) || isEscaped(before.slice(0, match.index))) return null;
  if (isHidden(state.doc, head - match[0].length)) return null;
  const name = match[1].replace(/[*]/g, "\\*").replace(/[.+?^$()|[\]]/g, "\\$&");
  const text = masked(state.doc.toString());
  const count = (which: string, of = name) => [...text.matchAll(new RegExp(`\\\\${which}\\{${of}\\}`, "g"))].length;
  // As many ends as begins of any name: the name was changed, and its end is still to be renamed.
  if (count("end") >= count("begin") || count("end", "[^{}\\n]*") >= count("begin", "[^{}\\n]*")) return null;
  const indent = /^[ \t]*/.exec(line.text)![0];
  return {
    // At the line's end, so that a comment stays beside its `\begin`.
    changes: { from: line.to, insert: `\n${indent}\\end{${match[1]}}` },
    selection: { anchor: head },
    annotations: isolateHistory.of("full"),
    userEvent: "input.complete",
    scrollIntoView: true,
  };
}

/**
 * Whether the `}` behind the cursor is to be typed over: the line lacks none. A command put in from the list has braces
 * that CodeMirror's closing of brackets knows nothing of.
 */
function closes(state: EditorState, head: number): boolean {
  const line = state.doc.lineAt(head), text = masked(line.text);
  if (text[head - line.from] !== "}" || isHidden(state.doc, head)) return false;
  const signs = text.replace(/\\[\s\S]/g, "");
  return signs.split("{").length === signs.split("}").length;
}

/**
 * What typing `text` does that CodeMirror's own closing of brackets doesn't, as transactions one after the other;
 * null to leave the key to it.
 */
export function typed(state: EditorState, text: string): TransactionSpec[] | null {
  if (state.readOnly || state.selection.ranges.length > 1 || !state.selection.main.empty) return null;
  const { head } = state.selection.main, line = state.doc.lineAt(head);
  const before = line.text.slice(0, head - line.from);
  const plain = (): TransactionSpec => ({ ...state.replaceSelection(text), userEvent: "input.type", scrollIntoView: true });
  if (text === "}") {
    if (isEscaped(before)) return null;
    const over = closes(state, head);
    if (!over && !/\\begin\{[^{}\\\n]+$/.test(before)) return null;
    // Over the `}` that is there, or a new one.
    const first = over
      ? state.update({
        changes: { from: head, to: head + 1, insert: "}" }, selection: { anchor: head + 1 },
        userEvent: "input.type", scrollIntoView: true,
      })
      : insertBracket(state, "}") ?? state.update(plain());
    const closing = closeEnvironment(first.state);
    return closing ? [first, closing] : over ? [first] : null;
  }
  // `\{`, `\[` and `\$` are signs of their own, and a `$` that ends a formula gets no second one.
  if (text !== "{" && text !== "[" && text !== "$") return null;
  if (isEscaped(before)) return [plain()];
  if (text === "$" && state.sliceDoc(head, head + 1) !== "$") {
    // A formula may go over several lines, but not over a blank one.
    const paragraph = masked(state.sliceDoc(Math.max(0, head - 3000), head)).split(/\n[ \t]*\n/).at(-1)!;
    const dollars = paragraph.replace(/\\[\s\S]/g, "").split("$").length - 1;
    if (dollars % 2) return [plain()];
  }
  return null;
}
