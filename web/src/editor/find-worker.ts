import { EditorState, type Text } from "@codemirror/state";
import { RegExpCursor, type SearchCursor, SearchQuery } from "@codemirror/search";
import type { FindQuery } from "./find-messages.ts";

// Runs beside the page. Nothing can interrupt a regular expression at work on one line, and some never finish, so
// they must not run where the owner types: here the page can end them.

export interface Scan {
  text: string;
  query: FindQuery;
  /** Also says what to put in the place of the match that starts `at` an offset, or of all if that is null. */
  replacing: { with: string; at: number | null } | null;
}

export type ScanAnswer =
  /** Still at it, and not stuck. */
  | { type: "busy" }
  | { type: "invalid" }
  /** An expression took too long in one place, and what was found there can't be trusted. */
  | { type: "stopped" }
  /** Start and end of each match in turn. While replacing, only of what is to be replaced, and `inserts` for each. */
  | { type: "found"; matches: Int32Array<ArrayBuffer>; inserts: string[] };

/** How much is searched in one go, and after how many milliseconds the page hears again that the search goes on. */
const pieceLength = 100_000, tellEvery = 100;
/**
 * WebKit gives up on an expression after 300 to 650 ms in one place and says that nothing matches there. Whatever
 * takes this many milliseconds may be that. Going through 5 MB without a match takes less than 60.
 */
const tooLong = 200;
/** WebKit also gives up, and at once, where a group is repeated over some 900,000 letters. */
const longestTry = 500_000;

export function scan({ text, query, replacing }: Scan, busy: () => void): ScanAnswer {
  /** Without the difference between two spellings of a character, or of a letter if case doesn't matter. */
  const same = (text: string) => (query.matchCase ? text : text.normalize("NFC").toLowerCase()).normalize("NFC");
  const wanted = same(query.text);
  const search = new SearchQuery({
    search: query.text, caseSensitive: query.matchCase, wholeWord: query.wholeWord, regexp: query.regexp, literal: true,
    // CodeMirror also takes "ﬁ" for "fi" and "²" for "2". Finding is as strict as replacing has to be.
    test: query.regexp ? undefined : (match, _state, from, to) => same(match) === wanted && isWhole(text, from, to),
  });
  if (!search.valid) return { type: "invalid" };
  const state = EditorState.create({ doc: text });
  const matches: number[] = [], inserts: string[] = [];
  let told = performance.now();
  const tell = () => {
    if (performance.now() - told <= tellEvery) return;
    busy();
    told = performance.now();
  };
  const byLine = staysInLine(search, state);
  if (query.regexp && isTooMuch(query.text, state.doc, byLine)) return { type: "stopped" };
  scanning: for (const [from, to] of pieces(state.doc, byLine)) {
    let cursor = search.getCursor(state, from, to);
    for (let steps = 0; ; steps++) {
      tell();
      if (took(cursor) > tooLong && query.regexp) {
        // The Mac may just have been busy. A cursor can't go back, so another one goes the same way.
        cursor = search.getCursor(state, from, to);
        for (let i = 0; i < steps; i++) {
          cursor.next();
          tell();
        }
        busy();
        if (took(cursor) > tooLong) return { type: "stopped" };
      }
      const { done, value } = cursor as SearchCursor | RegExpCursor;
      if (done) break;
      const match = value as { from: number; to: number; match?: RegExpExecArray };
      if (query.regexp && !isWhole(text, match.from, match.to)) continue;
      if (replacing && replacing.at !== null) {
        if (match.from < replacing.at) continue;
        if (match.from > replacing.at) break scanning;
      }
      matches.push(match.from, match.to);
      if (replacing) inserts.push(match.match ? expanded(replacing.with, match.match) : replacing.with);
    }
  }
  return { type: "found", matches: Int32Array.from(matches), inserts };
}

/** How many milliseconds going to the next match takes. */
function took(cursor: ReturnType<SearchQuery["getCursor"]>): number {
  const started = performance.now();
  cursor.next();
  return performance.now() - started;
}

const characters = new Intl.Segmenter(undefined, { granularity: "grapheme" });

/** Not part of a character, such as the "e" of an "é" in two pieces, or a thumb without the color of its skin. */
function isWhole(text: string, from: number, to: number): boolean {
  // A non-joiner counts as part of the letter before it, but only says how that is drawn: Persian words have them.
  return isBetweenCharacters(text, from) && (text[to] === "\u200c" || isBetweenCharacters(text, to));
}

function isBetweenCharacters(text: string, at: number): boolean {
  const isPlain = (index: number) => text.charCodeAt(index) < 0x80;
  if (at === 0 || at === text.length || isPlain(at - 1) && isPlain(at)) return true;
  // Characters are told apart from a place on where one surely begins. None is as long as the most looked at here.
  let start = at - 1;
  while (start > 0 && at - start < 256 && !isPlain(start)) start--;
  // About the first half of a letter such as an emoji, WebKit names the character before.
  const inLetter = at - start + (text.codePointAt(at)! > 0xffff ? 1 : 0);
  return characters.segment(text.slice(start, at + 2)).containing(inLetter)!.index === at - start;
}

/** Whether the expression might be tried on more than WebKit can take. */
function isTooMuch(expression: string, doc: Text, byLine: boolean): boolean {
  if (doc.length <= longestTry) return false;
  if (!byLine && /\)[*+{]/.test(expression)) return true;
  for (const line of doc.iterLines()) if (line.length > longestTry) return true;
  return false;
}

/** CodeMirror searches line by line where it can. Its other cursor is for expressions that may match a line end. */
function staysInLine(search: SearchQuery, state: EditorState): boolean {
  return search.regexp ? search.getCursor(state) instanceof RegExpCursor : !search.search.includes("\n");
}

/** Whole lines, so that no match is cut, or all of it if a match may go from one line to the next. */
function* pieces(doc: Text, byLine: boolean): Generator<[from: number, to: number]> {
  for (let from = 0; from <= doc.length; ) {
    const { to } = byLine ? doc.lineAt(Math.min(from + pieceLength, doc.length)) : { to: doc.length };
    yield [from, to];
    from = to + 1;
  }
}

/** `$&` is the match, `$1` its first group and `$$` a dollar sign. */
function expanded(template: string, match: RegExpExecArray): string {
  return template.replace(/\$([$&]|\d+)/g, (whole, name: string) => {
    if (name === "$") return "$";
    if (name === "&") return match[0];
    // With three groups, "$12" is the first one and a 2.
    for (let length = name.length; length > 0; length--) {
      const group = Number(name.slice(0, length));
      if (group > 0 && group < match.length) return (match[group] ?? "") + name.slice(length);
    }
    return whole;
  });
}

globalThis.onmessage = ({ data }: MessageEvent<Scan>) => {
  const busy = () => postMessage({ type: "busy" } satisfies ScanAnswer);
  busy();
  const answer = scan(data, busy);
  postMessage(answer, { transfer: answer.type === "found" ? [answer.matches.buffer] : [] });
};
