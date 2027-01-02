/** What of a piece of TeX is read as words. */
export interface Prose {
  text: string;
  /** `\begin{document}` was in it: what came before was the preamble and counts for nothing. */
  restart: boolean;
}

const tokens = /\\(begin|end)\{([^{}\n]*)\}|\\verb\*?([^a-zA-Z*\s])[^\n]*?\3|\\([a-zA-Z@]+)\*?|\\([\s\S])|%[^\n]*|(\$\$?)|([{}[\]])|(\s+)|([^\\%${}[\]\s]+|\\)/g;

const mathEnvironments = /^(?:math|displaymath|equation|align|alignat|flalign|gather|multline|eqnarray)\*?$/;
const skippedEnvironments = /^(?:(?:v|V)erbatim\*?|lstlisting|minted|comment|alltt|tikzpicture)$/;

/** Arguments in braces after `\begin{…}` that are no text. */
const environmentArguments: Record<string, number> = {
  tabular: 1, "tabular*": 2, tabularx: 2, longtable: 1, array: 1, minipage: 1, multicols: 1, subfigure: 1,
  thebibliography: 1, wrapfigure: 2,
};

/** Commands and how many of their first arguments are no text. */
const commandArguments: Record<string, number> = {};
for (const [count, names] of [
  [1, "label ref eqref autoref cref Cref pageref nameref vref cite citep citet citeauthor citeyear parencite textcite "
    + "autocite footcite nocite input include includegraphics usepackage RequirePackage documentclass bibliography "
    + "bibliographystyle addbibresource url href vspace hspace pagestyle thispagestyle color textcolor colorbox index "
    + "graphicspath hypersetup usetikzlibrary geometry lstset pagenumbering includeonly bibitem"],
  [2, "setlength addtolength setcounter addtocounter newcommand renewcommand providecommand DeclareMathOperator "
    + "numberwithin newtheorem"],
  [3, "newenvironment renewenvironment definecolor"],
] as const) for (const name of names.split(" ")) commandArguments[name] = count;

/** Reads a TeX source piece by piece; each should end at the end of a line. */
export function prose(): (piece: string) => Prose {
  /** What ends the math or the verbatim text that is being skipped. */
  let math = "", verbatim = "";
  /** Open braces or brackets of an argument that is skipped. */
  let braces = 0, brackets = 0;
  /** Arguments still to be skipped, and whether a `[` would be an option. */
  let skip = 0, option = false;
  let done = false;

  return (piece) => {
    let text = "", restart = false;
    for (let at = 0; at < piece.length && !done; ) {
      if (verbatim) {
        const end = piece.indexOf(verbatim, at);
        if (end < 0) break;
        at = end + verbatim.length;
        verbatim = "";
        continue;
      }
      tokens.lastIndex = at;
      const match = tokens.exec(piece)!;
      at = tokens.lastIndex;
      const [token, which, environment, , command, sign, dollars, bracket, space, run] = match;
      if (token[0] === "%") continue;
      if (math) {
        if (token === math) math = "";
      } else if (braces) {
        if (bracket === "{") braces++;
        else if (bracket === "}" && --braces === 0) option = true;
      } else if (brackets) {
        if (bracket === "[") brackets++;
        else if (bracket === "]") brackets--;
      } else if (bracket === "[" && option) {
        brackets = 1;
      } else if (bracket === "{" && skip) {
        skip--;
        braces = 1;
      } else if (bracket) {
        option = false;
        // Braces don't part a word: `Schr{\"o}dinger`.
        if (bracket === "[" || bracket === "]") text += bracket;
      } else if (space) {
        text += space;
      } else if (run) {
        option = false;
        skip = 0;
        text += run;
      } else if (command) {
        text += " ";
        option = true;
        skip = commandArguments[command] ?? 0;
      } else if (which === "begin") {
        text += " ";
        option = true;
        skip = environmentArguments[environment] ?? 0;
        if (environment === "document") {
          text = "";
          restart = true;
        } else if (mathEnvironments.test(environment)) {
          math = `\\end{${environment}}`;
        } else if (skippedEnvironments.test(environment)) {
          verbatim = `\\end{${environment}}`;
        }
      } else if (which === "end") {
        text += " ";
        option = false;
        done = environment === "document";
      } else if (dollars) {
        math = dollars;
        text += " ";
      } else if (sign === "(" || sign === "[") {
        math = sign === "(" ? "\\)" : "\\]";
        text += " ";
      } else if (sign !== undefined && !/["'`^~=.]/.test(sign)) {
        text += " ";
      }
    }
    return { text, restart };
  };
}
