import { type Completion, type CompletionContext, type CompletionResult, snippet } from "@codemirror/autocomplete";
import type { EditorView } from "@codemirror/view";
import type { ProjectWords } from "../../bridge.ts";
import { closeEnvironment, isEscaped, isHidden, openEnvironments } from "./closing.ts";

/** Entries of one list. More are found by typing more. */
const mostShown = 200;

/** Commands with their arguments: `{}` and `[]` are fields to fill in. Our own list. */
const commandList = `
part{} chapter{} section{} subsection{} subsubsection{} paragraph{} subparagraph{} appendix tableofcontents
listoffigures listoftables title{} author{} date{} maketitle thanks{} and today documentclass{} usepackage{}
begin{} end{} input{} include{} includeonly{} label{} ref{} eqref{} autoref{} cref{} Cref{} pageref{} nameref{}
cite{} citep{} citet{} citeauthor{} citeyear{} parencite{} textcite{} autocite{} footcite{} nocite{}
bibliography{} bibliographystyle{} addbibresource{} printbibliography bibitem{}
textbf{} textit{} texttt{} textsf{} textsc{} textrm{} textsl{} textmd{} textup{} textnormal{} emph{} underline{}
textsuperscript{} textsubscript{} bfseries itshape ttfamily sffamily scshape rmfamily mdseries upshape normalfont
tiny scriptsize footnotesize small normalsize large Large LARGE huge Huge centering raggedright raggedleft
footnote{} footnotemark footnotetext{} marginpar{} caption{} captionof{}{} item includegraphics{} url{}
href{}{} hypersetup{} hyperref[]{} color{} textcolor{}{} colorbox{}{} definecolor{}{}{}
newline linebreak pagebreak newpage clearpage cleardoublepage noindent indent par smallskip medskip bigskip
vspace{} hspace{} vfill hfill quad qquad hrule rule{}{} dotfill hrulefill phantom{} vphantom{} hphantom{}
mbox{} makebox{} fbox{} framebox{} parbox{}{} raisebox{}{} resizebox{}{}{} scalebox{}{} rotatebox{}{}
newcommand{}{} renewcommand{}{} providecommand{}{} newenvironment{}{}{} renewenvironment{}{}{} newtheorem{}{}
theoremstyle{} DeclareMathOperator{}{} def let setlength{}{} addtolength{}{} setcounter{}{} addtocounter{}{}
stepcounter{} value{} arabic{} roman{} Roman{} alph{} Alph{} numberwithin{}{} pagestyle{} thispagestyle{}
pagenumbering{} linewidth textwidth textheight columnwidth paperwidth paperheight baselineskip parindent parskip
hline cline{} toprule midrule bottomrule cmidrule{} multicolumn{}{}{} multirow{}{}{} arraystretch tabcolsep
alpha beta gamma delta epsilon varepsilon zeta eta theta vartheta iota kappa lambda mu nu xi pi varpi rho varrho
sigma varsigma tau upsilon phi varphi chi psi omega Gamma Delta Theta Lambda Xi Pi Sigma Upsilon Phi Psi Omega
frac{}{} dfrac{}{} tfrac{}{} binom{}{} sqrt{} sum prod coprod int iint iiint oint lim limsup liminf max min sup inf
arg det dim exp ker log ln sin cos tan cot sec csc arcsin arccos arctan sinh cosh tanh deg gcd hom Pr
infty partial nabla forall exists nexists emptyset varnothing in notin ni subset subseteq supset supseteq
cup cap bigcup bigcap setminus vee wedge bigvee bigwedge neg lor land oplus otimes odot bigoplus bigotimes
times div cdot circ bullet star ast pm mp leq geq le ge neq ne equiv approx sim simeq cong propto ll gg prec succ
perp parallel mid to mapsto rightarrow leftarrow leftrightarrow Rightarrow Leftarrow Leftrightarrow
longrightarrow longmapsto implies iff uparrow downarrow hookrightarrow ldots cdots vdots ddots dots prime hbar
ell Re Im aleph angle triangle square left right big Big bigg Bigg langle rangle lfloor rfloor lceil rceil
lvert rvert lVert rVert mathbb{} mathbf{} mathcal{} mathrm{} mathit{} mathsf{} mathtt{} mathfrak{} boldsymbol{}
operatorname{} text{} hat{} widehat{} tilde{} widetilde{} bar{} overline{} vec{} dot{} ddot{} overbrace{}
underbrace{} overset{}{} underset{}{} stackrel{}{} substack{} limits nonumber notag tag{} intertext{}
LaTeX TeX ensuremath{} protect verb textbackslash textasciitilde textasciicircum copyright dag ddag S P
`;

const environmentList = `document abstract itemize enumerate description figure figure* table table* tabular tabular*
tabularx longtable center flushleft flushright quote quotation verse verbatim lstlisting minted equation equation*
align align* alignat alignat* flalign gather gather* multline multline* split cases matrix pmatrix bmatrix Bmatrix
vmatrix Vmatrix smallmatrix array aligned gathered subequations displaymath math theorem lemma proof definition
corollary proposition example remark minipage multicols subfigure wrapfigure tikzpicture thebibliography titlepage
frame columns column block appendices comment`;

const packageList = `amsmath amssymb amsthm amsfonts mathtools graphicx xcolor hyperref cleveref geometry inputenc fontenc
babel csquotes microtype booktabs tabularx longtable multirow array caption subcaption float placeins wrapfig
enumitem listings minted verbatim fancyhdr titlesec setspace parskip natbib biblatex url siunitx physics bm
tikz pgfplots algorithm algorithmic algpseudocode appendix tocbibind makeidx glossaries lipsum todonotes xspace
etoolbox xparse fontspec unicode-math lmodern times mathptmx helvet courier newtxtext newtxmath
pdfpages rotating adjustbox framed mdframed tcolorbox footmisc multicol lineno authblk soul ulem`;

const classList = "article report book letter beamer memoir scrartcl scrreprt scrbook amsart IEEEtran acmart llncs revtex4-2 elsarticle standalone";

const words = (list: string) => list.trim().split(/\s+/);

/** Commands that take labels. Not every `…ref`: `\href` takes an address. */
const references = /^(?:ref|eqref|autoref|Autoref|pageref|nameref|cref|Cref|cpageref|labelcref|namecref|vref|subref)$/;

/** Commands whose first argument has a list of its own, which then opens. */
const listed = /^\\(?:begin|end|input|include|includegraphics|bibliography|addbibresource|usepackage|documentclass|[a-zA-Z]*ref|[a-zA-Z]*cite[a-zA-Z]*)$/;

function command(written: string): Completion {
  const label = `\\${/^[a-zA-Z]+/.exec(written)![0]}`;
  const template = `\\${written.replace(/\{\}/g, "{${}}").replace(/\[\]/g, "[${}]")}`;
  if (template === label) return { label };
  const fill = snippet(template);
  return {
    label,
    detail: written.slice(label.length - 1),
    apply(view: EditorView, completion: Completion, from: number, to: number) {
      // Its braces are there already: only the name.
      if (!/^[{[]/.test(view.state.sliceDoc(to, to + 1))) return fill(view, completion, from, to);
      view.dispatch({
        changes: { from, to, insert: label }, selection: { anchor: from + label.length },
        userEvent: "input.complete", scrollIntoView: true,
      });
    },
  };
}

const commands = words(commandList).map(command).sort((a, b) => a.label < b.label ? -1 : a.label > b.label ? 1 : 0);
const commandNames = new Set(commands.map((entry) => entry.label));
/** Typed in full they are done: no list, so that Return makes a new line. */
const complete = new Set(commands.filter((entry) => !entry.apply).map((entry) => entry.label));

export const opensList = (completion: Completion) => listed.test(completion.label);

/** What of a project is looked through. */
interface Entries {
  labels: Entry[];
  cites: Entry[];
  files: Entry[];
  commands: Completion[];
  environments: Entry[];
}

interface Entry {
  option: Completion;
  /** What typed text is looked for in, in lower case. */
  text: string;
}

const entry = (label: string, detail?: string): Entry =>
  ({ option: detail ? { label, detail } : { label }, text: `${label} ${detail ?? ""}`.toLowerCase() });

/** By the list it was made from: a list that the app didn't send again is not prepared again. */
const known = new WeakMap<object, unknown>();

function once<List extends object, Made>(list: List, make: (list: List) => Made): Made {
  let made = known.get(list) as Made | undefined;
  if (!made) known.set(list, made = make(list));
  return made;
}

function entries(project: ProjectWords | undefined): Entries {
  if (!project) return { labels: [], cites: [], files: [], commands: [], environments: [] };
  return {
    labels: once(project.labels, (labels) => labels.map((label) => entry(label))),
    cites: once(project.cites, (cites) =>
      cites.map(({ key, author, year, title }) => entry(key, [author, year, title].filter(Boolean).join(" · ")))),
    files: once(project.files, (files) => files.map((file) => entry(file))),
    commands: once(project.commands, (names) =>
      names.filter((name) => !commandNames.has(`\\${name}`)).map((name) => ({ label: `\\${name}` }))),
    environments: once(project.environments, (names) => names.map((name) => entry(name))),
  };
}

/** Those that hold every word typed, the ones that begin with it first. */
function matching(all: Iterable<Entry>, typed: string): Completion[] {
  const needle = typed.toLowerCase().trim(), parts = needle.split(/\s+/);
  const first: Completion[] = [], others: Completion[] = [];
  for (const { option, text } of all) {
    if (text.startsWith(needle)) first.push(option);
    else if (others.length < mostShown && parts.every((part) => text.includes(part))) others.push(option);
    if (first.length === mostShown) break;
  }
  return first.concat(others).slice(0, mostShown);
}

/** Puts in an environment's name and `}`, and after `\begin` its end. */
function environment(option: Completion, begins: boolean): Completion {
  return {
    ...option,
    apply(view: EditorView, _completion: Completion, from: number, to: number) {
      const closed = view.state.sliceDoc(to, to + 1) === "}";
      view.dispatch({
        changes: { from, to, insert: closed ? option.label : `${option.label}}` },
        selection: { anchor: from + option.label.length + 1 },
        userEvent: "input.complete",
        scrollIntoView: true,
      });
      const closing = begins ? closeEnvironment(view.state) : null;
      if (closing) view.dispatch(closing);
    },
  };
}

/** The files a command takes, named as it wants them. */
function filesFor(name: string, files: Entry[]): Entry[] {
  const [kinds, drop] = name === "includegraphics" ? [/\.(?:png|jpe?g|pdf|eps)$/i, null]
    : name === "bibliography" ? [/\.bib$/i, /\.bib$/i]
    : name === "addbibresource" ? [/\.bib$/i, null]
    : [/\.(?:tex|ltx)$/i, /\.tex$/i];
  const fitting = files.filter(({ option }) => kinds.test(option.label));
  return drop ? fitting.map(({ option }) => entry(option.label.replace(drop, ""))) : fitting;
}

/** The list for the place of the cursor. Looks at its line only. */
export function texCompletions(project: () => ProjectWords | undefined) {
  return (context: CompletionContext): CompletionResult | null => {
    const { state, pos, explicit } = context;
    if (state.readOnly) return null;
    const line = state.doc.lineAt(pos), before = line.text.slice(Math.max(0, pos - line.from - 2000), pos - line.from);
    const behind = line.text.slice(pos - line.from);
    // The list of a place whose text has `typed` in it, filtered here, and asked for again with every change.
    // What is taken replaces `typed` and the `rest` of the name behind the cursor.
    const list = (typed: string, rest: string, options: Completion[]): CompletionResult | null =>
      options.length ? { from: pos - typed.length, to: pos + rest.length, options, filter: false } : null;

    const argument = /\\([a-zA-Z]+)\*?(?:\[[^\][{}]*\]){0,2}\{([^{}\\]*)$/.exec(before);
    if (argument && !isEscaped(before.slice(0, argument.index))) {
      const [, name, inside] = argument, last = inside.slice(inside.lastIndexOf(",") + 1).trimStart();
      const own = () => entries(project());
      let options: Completion[] | null = null, typed = inside, all: Entry[] | null = null;
      if (name === "begin" || name === "end") {
        const open = name === "end" ? openEnvironments(state.doc, pos - argument[0].length).reverse() : [];
        const all = new Set([...open.slice(0, 1), ...words(environmentList), ...own().environments.map((e) => e.option.label)]);
        options = matching([...all].map((label) => entry(label)), typed).map((option) => environment(option, name === "begin"));
      } else if (references.test(name)) {
        typed = last;
        options = matching(all = own().labels, typed);
      } else if (/cite/i.test(name)) {
        typed = last;
        options = matching(all = own().cites, typed);
      } else if (/^(?:input|include|includegraphics|bibliography|addbibresource)$/.test(name)) {
        if (name === "bibliography") typed = last;
        options = matching(all = [...filesFor(name, own().files)], typed);
      } else if (/^(?:usepackage|RequirePackage|documentclass)$/.test(name)) {
        typed = last;
        all = words(name === "documentclass" ? classList : packageList).map((label) => entry(label));
        options = matching(all, typed);
      }
      // A name only if `,` or `}` ends it: otherwise it is text that the name is put before.
      let rest = /^[^\s,{}\\%]*(?=[,}])/.exec(behind)?.[0] ?? "";
      // Nor if it is a name of its own, which the cursor was put in front of to add another.
      if (all && rest && !(typed && all.some(({ option }) => option.label === typed + rest))) rest = "";
      if (options) return !explicit && isHidden(state.doc, pos) ? null : list(typed, rest, options);
    }

    const match = /\\([a-zA-Z]*)$/.exec(before);
    const name = match && !isEscaped(before.slice(0, match.index)) ? match[0] : "";
    if (!explicit && (name.length < 3 || complete.has(name) || isHidden(state.doc, pos))) return null;
    const fits = (option: Completion) => option.label.startsWith(name || "\\");
    const options = [...commands.filter(fits), ...entries(project()).commands.filter(fits)];
    const [only] = options;
    // Typed in full, with no arguments to add: Return makes a new line.
    if (!explicit && options.length === 1 && only.label === name && (!only.apply || /^[{[]/.test(behind))) return null;
    // Letters behind the cursor are the rest of the name if arguments follow or they make one; otherwise text.
    const letters = /^[a-zA-Z]*/.exec(behind)![0];
    const whole = /^[{[]/.test(behind.slice(letters.length)) || options.some((option) => option.label === name + letters);
    return list(name, whole ? letters : "", options);
  };
}

