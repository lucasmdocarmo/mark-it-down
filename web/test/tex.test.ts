import assert from "node:assert/strict";
import { test } from "node:test";
import { acceptCompletion, CompletionContext, insertBracket, type CompletionResult } from "@codemirror/autocomplete";
import { history, undo } from "@codemirror/commands";
import { ensureSyntaxTree, language } from "@codemirror/language";
import { EditorState, type Extension, Text, type TransactionSpec } from "@codemirror/state";
import { type EditorView, keymap } from "@codemirror/view";
import { classHighlighter, highlightTree } from "@lezer/highlight";
import { checked, type Editor, type ProjectWords } from "../src/bridge.ts";
import { closeEnvironment, typed } from "../src/editor/tex/closing.ts";
import { opensList, texCompletions } from "../src/editor/tex/completion.ts";
import { formulaAt } from "../src/editor/tex/hover.ts";
import { support, writing } from "../src/editor/tex/support.ts";
import { prose } from "../src/editor/tex/words.ts";
import { countWords } from "../src/editor/words.ts";
import { frontMatterMacros } from "../src/render/macros.ts";

const project: ProjectWords = {
  labels: ["fig:one", "eq:energy", ...Array.from({ length: 3000 }, (_, i) => `sec:${i}`)],
  cites: [{ key: "k84", author: "Donald Knuth", year: "1984", title: "The TeXbook" }, { key: "l94", author: "Lamport", year: "1994", title: "" }],
  files: ["ch/intro.tex", "img/a.png", "refs.bib"],
  macros: {}, commands: ["myvec"], environments: ["myenv"],
};

/** A state with the cursor at `|`. */
function at(marked: string, extensions: Extension = []): EditorState {
  const pos = marked.indexOf("|");
  return EditorState.create({ doc: marked.replace("|", ""), selection: { anchor: pos }, extensions });
}

function list(marked: string, explicit = false, extensions: Extension = []): CompletionResult | null {
  const state = at(marked, extensions);
  return texCompletions(() => project)(new CompletionContext(state, state.selection.main.head, explicit));
}

const labels = (marked: string, explicit = false) => list(marked, explicit)?.options.map((option) => option.label) ?? null;

test("TeX and BibTeX have colors, except in a very long file", () => {
  const classes = (code: string, isBib: boolean) => {
    const state = EditorState.create({ doc: code, extensions: support(isBib, () => undefined, Text.of([code])) });
    const found: string[] = [];
    highlightTree(ensureSyntaxTree(state, code.length, 1000)!, classHighlighter, (from, to, name) => {
      found.push(`${code.slice(from, to)} ${name}`);
    });
    return found;
  };
  assert.ok(classes("\\section{A} % note", false).includes("\\section tok-macroName"));
  assert.ok(classes("\\section{A} % note", false).includes("% note tok-comment"));
  const bib = classes("@book{k84, title = {50% {TeX}}, year = 1984}", true);
  for (const one of ["@book tok-keyword", "k84 tok-labelName", "title tok-propertyName", "1984 tok-number"]) {
    assert.ok(bib.includes(one), `${one} in ${bib.join(", ")}`);
  }
  assert.ok(!bib.some((one) => one.endsWith("tok-comment")));
  const long = Text.of(Array(60_000).fill("x".repeat(100)));
  assert.equal(EditorState.create({ extensions: support(false, () => undefined, long) }).facet(language), null);
});

test("commands are listed after two letters, and not in ordinary text", () => {
  assert.equal(list("some words|"), null);
  assert.equal(list("\\s|"), null);
  assert.equal(list("line\\\\se|"), null);
  assert.equal(list("% \\se|"), null);
  assert.equal(list("\\item|"), null, "typed in full, so that Return makes a line");
  assert.ok(labels("\\se|")!.includes("\\section"));
  assert.deepEqual(labels("\\my|"), ["\\myvec"]);
  assert.equal(list("\\se|")!.from, 0);
  assert.ok(labels("word |", true)!.length > 300);
  assert.equal(list("\\se|", true, EditorState.readOnly.of(true)), null);
  assert.ok(opensList({ label: "\\citep" }) && opensList({ label: "\\begin" }) && !opensList({ label: "\\textbf" }));
});

test("braces list what belongs in them", () => {
  assert.deepEqual(labels("\\ref{fig|"), ["fig:one"]);
  assert.equal(list("\\href{fig|"), null);
  assert.deepEqual(labels("\\cref{fig:one,eq|}"), ["eq:energy"]);
  assert.equal(labels("\\eqref{sec|")!.length, 200);
  assert.deepEqual(labels("\\cite{knu|"), ["k84"]);
  assert.deepEqual(labels("\\citep[p.~2]{k84, 1994|"), ["l94"]);
  assert.deepEqual(labels("\\cite{texbook|"), ["k84"]);
  assert.deepEqual(labels("\\input{|"), ["ch/intro"]);
  assert.deepEqual(labels("\\includegraphics[width=2cm]{|"), ["img/a.png"]);
  assert.deepEqual(labels("\\bibliography{|"), ["refs"]);
  assert.deepEqual(labels("\\addbibresource{|"), ["refs.bib"]);
  assert.ok(labels("\\usepackage{amsm|")!.includes("amsmath"));
  assert.ok(labels("\\documentclass{|")!.includes("article"));
  assert.deepEqual(labels("\\begin{mye|"), ["myenv"]);
  assert.equal(labels("\\begin{quote}\n\\begin{itemize}\n\\end{itemize}\n\\end{|")![0], "quote");
});

/** What typing `text` leaves, with `|` at the cursor, and what one undo leaves of that. */
function type(marked: string, text: string): { after: string; undone: string } | null {
  let state = at(marked, [history(), writing(() => project)]);
  const transactions = typed(state, text);
  if (!transactions) return null;
  const apply = (spec: TransactionSpec) => { state = state.update(spec).state; };
  transactions.forEach(apply);
  const marks = () => `${state.sliceDoc(0, state.selection.main.head)}|${state.sliceDoc(state.selection.main.head)}`;
  const after = marks();
  undo({ state, dispatch: (tr) => { state = tr.state; } });
  return { after, undone: marks() };
}

test("the } of \\begin{x adds its end, as one step to undo", () => {
  const done = type("  \\begin{itemize|", "}")!;
  assert.equal(done.after, "  \\begin{itemize}|\n  \\end{itemize}");
  assert.equal(done.undone, "  \\begin{itemize}|");
  // With the `}` that was put in for `{`, which is typed over.
  let state = at("\\begin|\n", writing(() => project));
  state = insertBracket(state, "{")!.state;
  state = state.update(state.replaceSelection("a*")).state;
  for (const spec of typed(state, "}")!) state = state.update(spec).state;
  assert.equal(state.doc.toString(), "\\begin{a*}\n\\end{a*}\n");
  const nested = "\\begin{x}\n\\begin{x|\n\\end{x}";
  assert.equal(type(nested, "}")!.after, "\\begin{x}\n\\begin{x}|\n\\end{x}\n\\end{x}");
});

test("no \\end where it is not wanted", () => {
  for (const marked of [
    "\\begin{x|\ntext\n\\end{x}", "% \\begin{x|", "\\begin{verbatim}\n\\begin{x|\n\\end{verbatim}", "\\verb+\\begin{x|+",
    "\\begin{x| and text", "\\\\begin{x|", "a{b|",
  ]) assert.equal(type(marked, "}"), null, marked);
  assert.equal(type("\\begin{verbatim|", "}")!.after, "\\begin{verbatim}|\n\\end{verbatim}");
  assert.equal(closeEnvironment(at("\\begin{x}|", EditorState.readOnly.of(true))), null);
});

test("signs after \\ and the $ that ends a formula get no partner", () => {
  assert.equal(type("\\|", "{")!.after, "\\{|");
  assert.equal(type("costs \\|", "$")!.after, "costs \\$|");
  assert.equal(type("$x |", "$")!.after, "$x $|");
  assert.equal(type("x |", "$"), null);
  assert.equal(type("$x|$", "$"), null, "typed over by CodeMirror");
});

test("a chosen environment gets its brace and end", () => {
  let state = at("\\begin{ite|}", [history(), writing(() => project)]);
  const result = texCompletions(() => project)(new CompletionContext(state, state.selection.main.head, false))!;
  const option = result.options.find((one) => one.label === "itemize")!;
  const view = { get state() { return state; }, dispatch: (spec: TransactionSpec) => { state = state.update(spec).state; } };
  (option.apply as (...args: unknown[]) => void)(view as EditorView, option, result.from, state.selection.main.head);
  assert.equal(state.doc.toString(), "\\begin{itemize}\n\\end{itemize}");
  assert.equal(state.selection.main.head, "\\begin{itemize}".length, "behind the }, for what may follow");
  undo({ state, dispatch: (tr) => { state = tr.state; } });
  assert.equal(state.doc.toString(), "\\begin{itemize}");
});

test("while no list is open, its keys are left alone", () => {
  const state = at("\\se|", writing(() => project));
  const ours = state.facet(keymap).flat().filter((binding) => ["Enter", "Tab", "Escape", "ArrowDown", "ArrowUp"].includes(binding.key!));
  assert.equal(ours.find((binding) => binding.key === "Enter")!.run, acceptCompletion);
  for (const binding of ours) assert.equal(binding.run!({ state } as EditorView), false, binding.key);
});

test("words of TeX are counted without commands, math, comments and preamble", () => {
  const count = (source: string) => [...countWords(Text.of(source.split("\n")), prose())].reduce((sum, n) => sum + n, 0);
  assert.equal(count([
    "\\documentclass[11pt]{article}", "\\title{Not counted here}", "\\newcommand{\\x}[1]{nor this}",
    "\\begin{document}", "\\section[short one]{Two words} % not these", "\\label{sec:a}\\cite[p.~2]{k84}",
    "\\textbf{Bold}\\footnote{and foot} $a + b$ \\(c\\) 100\\% Schr{\\\"o}dinger", "\\[ d = e \\]",
    "\\begin{equation}", "  f = g", "\\end{equation}", "\\begin{tabular}{cc}", "cell \\\\", "\\end{tabular}",
    "\\begin{verbatim}", "code here", "\\end{verbatim}", "\\end{document}", "after the end",
  ].join("\n")), 8);
  assert.equal(count("A chapter \\emph{of its own}."), 5);
  assert.equal(count("word ".repeat(2000) + "\n\\begin{document}\nonly"), 1, "a preamble of several pieces");
});

test("the formula under the pointer", () => {
  const found = (marked: string) => {
    const pos = marked.indexOf("|"), formula = formulaAt(Text.of(marked.replace("|", "").split("\n")), pos);
    return formula && [formula.source, formula.display];
  };
  assert.deepEqual(found("a $x^|2$ b"), ["x^2", false]);
  assert.deepEqual(found("\\(y|\\) and \\[z\\]"), ["y", false]);
  assert.deepEqual(found("\\[\nz|\n\\]"), ["z", true]);
  assert.deepEqual(found("\\begin{equation}\\label{e}\nE|=m\n\\end{equation}"), ["E=m", true]);
  assert.deepEqual(found("\\begin{align*}\na&|=b\n\\end{align*}"), ["\\begin{align*}\na&=b\n\\end{align*}", true]);
  assert.equal(found("$a$ bet|ween $b$"), null);
  assert.equal(found("% $x|$"), null);
  assert.equal(found("costs \\$5 |and \\$6"), null);
  assert.equal(found(`$${"x".repeat(10_001)}|$`), null);
});

test("a typed } goes over the one that is there, if the line lacks none", () => {
  assert.equal(type("\\textbf{bold|}", "}")!.after, "\\textbf{bold}|");
  assert.equal(type("\\frac{a|}{}", "}")!.after, "\\frac{a}|{}");
  const begun = type("\\begin{itemize|}", "}")!;
  assert.equal(begun.after, "\\begin{itemize}|\n\\end{itemize}");
  assert.equal(begun.undone, "\\begin{itemize}|");
  for (const marked of ["{a{b|}", "% x|}", "\\verb+x|}+", "\\begin{verbatim}\nx|}\n\\end{verbatim}", "x\\|}"]) {
    assert.equal(type(marked, "}"), null, marked);
  }
});

/** Takes `label` from the list at `|`, and what one undo leaves of that. */
function take(marked: string, label: string): { after: string; undone: string } {
  let state = at(marked, [history(), writing(() => project)]);
  const head = state.selection.main.head;
  const result = texCompletions(() => project)(new CompletionContext(state, head, false))!;
  const option = result.options.find((one) => one.label === label)!;
  const to = result.to ?? head;
  const view = { get state() { return state; }, dispatch: (spec: TransactionSpec) => { state = state.update(spec).state; } };
  if (typeof option.apply === "function") option.apply(view as EditorView, option, result.from, to);
  else view.dispatch({ changes: { from: result.from, to, insert: option.apply ?? option.label }, selection: { anchor: result.from + label.length } });
  const marks = () => `${state.sliceDoc(0, state.selection.main.head)}|${state.sliceDoc(state.selection.main.head)}`;
  const after = marks();
  undo({ state, dispatch: (tr) => { state = tr.state; } });
  return { after, undone: marks() };
}

test("a completion before existing text, or in place of a name, leaves it right", () => {
  assert.equal(take("\\textb|{word}", "\\textbf").after, "\\textbf|{word}");
  assert.equal(take("\\textb|{word}", "\\textbf").undone, "\\textb|{word}");
  assert.equal(take("\\textb|word", "\\textbf").after, "\\textbf{|}word");
  assert.equal(take("\\text|it{x}", "\\textbf").after, "\\textbf|{x}");
  assert.equal(take("\\al|pha", "\\alpha").after, "\\alpha|");
  assert.equal(take("\\begin{equ|ation}", "equation").after, "\\begin{equation}|\n\\end{equation}");
  assert.equal(take("\\ref{fig|:one}", "fig:one").after, "\\ref{fig:one|}");
  assert.equal(take("\\ref{fig|:one, eq:energy}", "fig:one").after, "\\ref{fig:one|, eq:energy}");
  assert.equal(take("\\ref{fig| and text}", "fig:one").after, "\\ref{fig:one| and text}");
  // A key of its own behind the cursor stays.
  assert.equal(take("\\cite{l9|k84}", "l94").after, "\\cite{l94|k84}");
  assert.equal(take("\\cite{k|84}", "k84").after, "\\cite{k84|}");
});

test("renaming an environment from the list adds no \\end", () => {
  assert.equal(take("\\begin{equation|}\na\n\\end{equation}", "equation*").after, "\\begin{equation*}|\na\n\\end{equation}");
  assert.equal(closeEnvironment(at("\\begin{enumerate}|\n\\item a\n\\end{itemize}")), null);
});

test("Return is left alone after a command that is typed in full and takes nothing more", () => {
  assert.equal(list("\\myvec|"), null);
  assert.ok(list("\\myvec|", true));
  assert.equal(list("\\textbf|{word}"), null);
  assert.ok(list("\\textbf|"));
});

test("the $ that ends a formula of two lines gets no partner", () => {
  assert.equal(type("$a +\nb_{1}|", "$")!.after, "$a +\nb_{1}$|");
  assert.equal(type("$a\n\nx}|", "$"), null, "a paragraph ends a formula");
});

test("a very long line of the front matter's macros is passed over", () => {
  const macros: Record<string, string> = {};
  frontMatterMacros(`macros:\n  \\a: x${" ".repeat(1300)}y\n  \\b: z`, macros);
  assert.deepEqual(macros, { "\\b": "z" });
});

test("the page takes the project's words that changed, without the others", () => {
  const sent: unknown[] = [];
  const editor = { setProject: (_: string, words: unknown) => sent.push(words) } as unknown as Editor;
  (checked(editor) as unknown as { setProject(id: string, words: unknown): void }).setProject("d1", { labels: ["a"] });
  assert.deepEqual(sent, [{ labels: ["a"] }]);
});
