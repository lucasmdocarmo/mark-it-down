import type { StreamParser } from "@codemirror/language";

interface State {
  /** How many braces are open. */
  depth: number;
  /** In a `"…"` value. */
  quoted: boolean;
  /** In an entry that began with `@`. In a `.bst` file there are none, and its braces hold code. */
  entry: boolean;
  /** The entry's key comes next. */
  key: boolean;
}

/** BibTeX's entries (`.bib`) and, roughly, its style language (`.bst`). */
export const bibtex: StreamParser<State> = {
  name: "bibtex",
  startState: () => ({ depth: 0, quoted: false, entry: false, key: false }),
  token(stream, state) {
    // A value: everything in it is text, `%` too.
    if (state.quoted || (state.entry && state.depth > 1)) {
      const next = stream.next();
      if (next === "\\") stream.next();
      else if (next === "{") state.depth++;
      else if (next === "}") state.depth--;
      else if (next === '"' && state.quoted && state.depth <= 1) state.quoted = false;
      else stream.eatWhile(/[^\\{}"]/);
      return "string";
    }
    if (stream.eatSpace()) return null;
    if (state.key) {
      state.key = false;
      if (stream.match(/^[^,=}\s]+(?=\s*,)/)) return "labelName";
    }
    if (stream.match(/^@\s*[a-zA-Z]+/)) {
      state.entry = true;
      state.depth = 0;
      return "keyword";
    }
    if (stream.match(/^%.*/)) return "comment";
    if (stream.match(/^(?:ENTRY|EXECUTE|FUNCTION|INTEGERS|ITERATE|MACRO|READ|REVERSE|SORT|STRINGS)\b/)) return "keyword";
    if (stream.match(/^[^\s{}()"#%=,@']+(?=\s*=)/)) return "propertyName";
    if (stream.match(/^#?-?\d+/)) return "number";
    if (stream.match(/^[^\s{}()"#%=,@']+/)) return null;
    const next = stream.next();
    if (next === '"') {
      state.quoted = true;
      return "string";
    }
    if (next === "{" || next === "(") {
      if (state.entry && state.depth === 0) state.key = true;
      state.depth++;
    } else if ((next === "}" || next === ")") && state.depth > 0) {
      if (--state.depth === 0) state.entry = false;
    }
    return null;
  },
};
