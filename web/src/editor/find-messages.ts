// What the find bar and the page say to each other. The app's side is Web/FindMessages.swift.
// The app numbers its searches, each higher than the one before. Requests and reports name the search they are
// about, and both sides ignore what is about an earlier one.

export interface FindQuery {
  /** Taken as it is, unless it is a regular expression. */
  text: string;
  matchCase: boolean;
  wholeWord: boolean;
  regexp: boolean;
}

/**
 * Where a new search goes: nowhere, to the first match at the cursor or after it, or from the selected text on to the
 * next or the previous one.
 */
export type FindMove = "stay" | "here" | "next" | "previous";

export type FindRequest =
  | { do: "search"; search: number; query: FindQuery; move: FindMove }
  | { do: "step"; search: number; forward: boolean }
  /** The current match, or all of them as one step to undo. */
  | { do: "replace"; search: number; with: string; all: boolean }
  /** Answers with the selected text. */
  | { do: "selection" }
  | { do: "close" };

export interface FindReport {
  search: number;
  /** `stopped`: it took too long. `changed`: done, but the text had changed before it could be replaced, so it wasn't. */
  state: "busy" | "done" | "changed" | "invalid" | "stopped";
  /** Up to `countLimit`; `more` says that there are others. */
  count: number;
  more: boolean;
  /** Which match is the current one, counted from 1, or 0. */
  current: number;
  /** After a Replace All, how many it replaced. */
  replaced: number | null;
}

export const countLimit = 10_000;

/** `value` as a request, or null if it is anything else. */
export function findRequest(value: unknown): FindRequest | null {
  const kind = typeof value === "object" && value !== null ? (value as { do?: unknown }).do : null;
  if (typeof kind !== "string" || !Object.hasOwn(shapes, kind)) return null;
  return fits(value, { do: isText, ...shapes[kind as FindRequest["do"]] }) ? value as FindRequest : null;
}

type Shape = Record<string, (value: unknown) => boolean>;

const isFlag = (value: unknown) => typeof value === "boolean";
const isMove = (value: unknown) => ["stay", "here", "next", "previous"].includes(value as string);
const isNumber = (value: unknown) => Number.isSafeInteger(value) && (value as number) > 0;
/** Text whose offsets are the same on both sides. */
const isText = (value: unknown) => typeof value === "string" && !value.includes("\r") && value.isWellFormed();
const isQuery = (value: unknown) =>
  fits(value, { text: isText, matchCase: isFlag, wholeWord: isFlag, regexp: isFlag });

const shapes: Record<FindRequest["do"], Shape> = {
  search: { search: isNumber, query: isQuery, move: isMove },
  step: { search: isNumber, forward: isFlag },
  replace: { search: isNumber, with: isText, all: isFlag },
  selection: {},
  close: {},
};

/** Whether `value` has these keys, with such values, and no others. */
function fits(value: unknown, shape: Shape): boolean {
  if (typeof value !== "object" || value === null) return false;
  const keys = Object.keys(shape);
  return Object.keys(value).length === keys.length
    && keys.every((key) => Object.hasOwn(value, key) && shape[key]((value as Record<string, unknown>)[key]));
}
