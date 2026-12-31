import { type LanguageDescription, type LanguageSupport } from "@codemirror/language";
import { languages } from "@codemirror/language-data";
import { classHighlighter, highlightTree } from "@lezer/highlight";

const longest = 100_000;
/**
 * Milliseconds: for the rare text that a grammar is slow on, and for all the code that is asked for in one go. What
 * does not get its turn stays plain until it is asked for again.
 */
const patience = 70, turn = 20;
let spent = 0;
let nextTurn: Promise<unknown> | null = null;
/** Whether something was left out in this turn. */
let postponed = false;

/** What is done, or was too slow (""), so that asking again costs nothing. */
const known = new Map<string, string>();
let knownLength = 0;
const mostKnown = 5_000_000;

const loads = new Map<LanguageDescription, Promise<unknown>>();
let waiting = 0;

function find(name: string): LanguageDescription | undefined {
  const wanted = name.toLowerCase();
  return languages.find((language) => language.alias.includes(wanted))
    ?? languages.find((language) => language.extensions.includes(wanted));
}

/**
 * The code as HTML with `tok-…` classes, or "" when it is to be shown plain: an unknown language, too much code, or
 * a language that isn't loaded yet. Loading starts here; `languagesReady` tells when to render again.
 */
export function highlight(code: string, name: string): string {
  if (code.length > longest) return "";
  const language = find(name);
  if (!language) return "";
  if (!language.support) {
    // Once only: a language that fails to load stays plain.
    if (!loads.has(language)) {
      waiting++;
      loads.set(language, language.load().catch(() => {}).finally(() => waiting--));
    }
    return "";
  }

  const key = `${language.name}\n${code}`;
  const before = known.get(key);
  if (before !== undefined) return before;
  if (spent > turn) {
    postponed = true;
    return "";
  }
  nextTurn ??= new Promise((resolve) => setTimeout(() => {
    spent = 0;
    postponed = false;
    nextTurn = null;
    resolve(null);
  }));

  const start = performance.now();
  const html = color(code, language.support);
  spent += performance.now() - start;
  knownLength += key.length + html.length;
  if (knownLength > mostKnown) {
    known.clear();
    knownLength = 0;
  }
  known.set(key, html);
  return html;
}

function color(code: string, { language }: LanguageSupport): string {
  const parse = language.parser.startParse(code);
  const end = performance.now() + patience;
  let tree = parse.advance();
  while (!tree) {
    if (performance.now() > end) return "";
    tree = parse.advance();
  }
  let html = "";
  let done = 0;
  highlightTree(tree, classHighlighter, (from, to, classes) => {
    html += `${escape(code.slice(done, from))}<span class="${classes}">${escape(code.slice(from, to))}</span>`;
    done = to;
  });
  return html + escape(code.slice(done));
}

/** Resolves once the languages asked for so far are there and rendering again adds colour; null if none is missing. */
export function languagesReady(): Promise<unknown> | null {
  return waiting ? Promise.all(loads.values()) : postponed ? nextTurn : null;
}

function escape(text: string): string {
  return text.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;");
}
