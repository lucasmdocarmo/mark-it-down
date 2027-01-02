// The only messages between the app and the page. The app's side is Web/EditorBridge.swift.
// What the find bar says is in editor/find-messages.ts. Text crosses with "\n" line ends and offsets are UTF-16 units.

import { type FindReport, type FindRequest, findRequest } from "./editor/find-messages.ts";
import type { outlineMessage } from "./editor/outline.ts";

export type Mode = "contents" | "preview";

/** The same names as `ViewState` in Workspace.swift. */
export interface ViewState {
  mode: Mode;
  anchor: number;
  head: number;
  /** The line at the top of the view, counted from 0. */
  topLine: number;
  /** How much of that line has scrolled past the top, from 0 to 1. A share survives another window width. */
  topOffset: number;
  readOnly: boolean;
}

/** `from` and `to` count from the text before the change. */
export interface TextEdit {
  from: number;
  to: number;
  insert: string;
}

export interface OpenRequest {
  /** Made up by the app. The page knows nothing about files. */
  id: string;
  text: string;
  kind: string;
  view: ViewState;
  base: string;
}

/** What the app can call, on `window.mid`. A call that cannot be carried out throws, which the app sees as an error. */
/** What a TeX document can refer to. Sent when it has changed, and when a TeX file is shown. */
export interface ProjectWords {
  labels: string[];
  cites: { key: string; title: string; author: string; year: string }[];
  files: string[];
  macros: Record<string, string>;
  commands: string[];
  environments: string[];
}

export interface Editor {
  open(request: OpenRequest): void;
  show(id: string | null): void;
  close(id: string): void;
  setMode(id: string, mode: Mode): void;
  setReadOnly(id: string, on: boolean): void;
  /**
   * Takes over text the app has from the disk. `version` is the last one the app saw. Returns the new version,
   * or null, having done nothing, when there have been changes since. Undo and redo stay only if no old text goes.
   */
  reload(id: string, text: string, version: number): number | null;
  /** The version of the last change. */
  flush(id: string): number;
  text(id: string): { text: string; version: number };
  view(id: string): ViewState;
  command(name: string, argument?: unknown): void;
  /** Of the shown document only. Returns the text a "selection" asks for, else null. */
  find(id: string, request: FindRequest): string | null;
  /** Puts the cursor into this line, counted from 0, and the line at the top. Of the shown document only. */
  reveal(id: string, line: number): void;
  /** What completion offers in this document. */
  setProject(id: string, words: Partial<ProjectWords>): void;
}

export type PageMessage =
  | { type: "ready" }
  /** `length` is that of the whole text after the change. */
  | { type: "edit"; id: string; version: number; length: number; edits: TextEdit[] }
  | { type: "view"; id: string; view: ViewState }
  | { type: "stats"; id: string; words: number }
  | { type: "found"; id: string } & FindReport
  | ReturnType<typeof outlineMessage>
  /** Clicked. `href` is as the document has it: only the app says what it means. */
  | { type: "link"; id: string; href: string }
  /** The owner wants to see a file from outside the open folder. When the app allows it, it calls `retryMedia`. */
  | { type: "askAccess"; id: string; path: string }
  /** A formula of Preview was clicked with the right button. */
  | { type: "formula"; id: string; latex: string };

/** `editor` behind a check of everything the app passes in. */
export function checked(editor: Editor): Editor {
  return Object.freeze({
    open: (request: unknown) => editor.open(openRequest(request)),
    show: (id: unknown) => editor.show(id === null ? null : string(id, "id")),
    close: (id: unknown) => editor.close(string(id, "id")),
    setMode: (id: unknown, to: unknown) => editor.setMode(string(id, "id"), mode(to)),
    setReadOnly: (id: unknown, on: unknown) => editor.setReadOnly(string(id, "id"), flag(on, "readOnly")),
    reload: (id: unknown, text: unknown, version: unknown) =>
      editor.reload(string(id, "id"), documentText(text), whole(version, "version")),
    flush: (id: unknown) => editor.flush(string(id, "id")),
    text: (id: unknown) => editor.text(string(id, "id")),
    view: (id: unknown) => editor.view(string(id, "id")),
    command: (name: unknown, argument?: unknown) => editor.command(string(name, "name"), argument),
    find: (id: unknown, request: unknown) => editor.find(string(id, "id"), find(request)),
    reveal: (id: unknown, line: unknown) => editor.reveal(string(id, "id"), whole(line, "line")),
    setProject: (id: unknown, words: unknown) => editor.setProject(string(id, "id"), projectWords(words)),
  });
}

function openRequest(value: unknown): OpenRequest {
  const { id, text, kind, view, base } = record(value, "open", ["id", "text", "kind", "view", "base"]);
  return {
    id: string(id, "id"),
    text: documentText(text),
    kind: string(kind, "kind"),
    view: viewState(view),
    base: string(base, "base", true),
  };
}

function find(value: unknown): FindRequest {
  const request = findRequest(value);
  if (!request) throw wrong("find request");
  return request;
}

/** Only the lists that changed are sent; the page keeps the others. */
function projectWords(value: unknown): Partial<ProjectWords> {
  const keys = ["labels", "cites", "files", "macros", "commands", "environments"];
  const sent = keys.filter((key) => typeof value === "object" && value !== null && key in value);
  const words = record(value, "words", sent);
  const names = (value: unknown, what: string) => list(value, what).map((name) => string(name, what));
  const checks: { [K in keyof ProjectWords]: (value: unknown) => ProjectWords[K] } = {
    labels: (value) => names(value, "labels"),
    cites: (value) => list(value, "cites").map((value) => {
      const cite = record(value, "cite", ["key", "title", "author", "year"]);
      return {
        key: string(cite.key, "key"),
        title: string(cite.title, "title", true),
        author: string(cite.author, "author", true),
        year: string(cite.year, "year", true),
      };
    }),
    files: (value) => names(value, "files"),
    macros: (macros) => {
      if (typeof macros !== "object" || macros === null || Array.isArray(macros)) throw wrong("macros");
      return Object.fromEntries(Object.entries(macros).map(([name, body]) => {
        if (!name.startsWith("\\")) throw wrong("macros");
        return [name, string(body, "macros", true)];
      }));
    },
    commands: (value) => names(value, "commands"),
    environments: (value) => names(value, "environments"),
  };
  return Object.fromEntries((sent as (keyof ProjectWords)[]).map((key) => [key, checks[key](words[key])]));
}

function list(value: unknown, what: string): unknown[] {
  if (!Array.isArray(value)) throw wrong(what);
  return value;
}

function viewState(value: unknown): ViewState {
  const names = ["mode", "anchor", "head", "topLine", "topOffset", "readOnly"];
  const view = record(value, "view", names);
  if (typeof view.topOffset !== "number" || !(view.topOffset >= 0)) throw wrong("topOffset");
  return {
    mode: mode(view.mode),
    anchor: whole(view.anchor, "anchor"),
    head: whole(view.head, "head"),
    topLine: whole(view.topLine, "topLine"),
    topOffset: view.topOffset,
    readOnly: flag(view.readOnly, "readOnly"),
  };
}

/** An object with these keys and no others. */
function record(value: unknown, what: string, keys: string[]): Record<string, unknown> {
  if (typeof value !== "object" || value === null) throw wrong(what);
  const found = Object.keys(value);
  if (found.length !== keys.length || !keys.every((key) => found.includes(key))) throw wrong(what);
  return value as Record<string, unknown>;
}

function string(value: unknown, what: string, mayBeEmpty = false): string {
  if (typeof value !== "string" || (value === "" && !mayBeEmpty)) throw wrong(what);
  return value;
}

/** Text whose offsets are the same on both sides. */
function documentText(value: unknown): string {
  const text = string(value, "text", true);
  if (text.includes("\r") || !text.isWellFormed()) throw wrong("text");
  return text;
}

function whole(value: unknown, what: string): number {
  if (!Number.isSafeInteger(value) || (value as number) < 0) throw wrong(what);
  return value as number;
}

function flag(value: unknown, what: string): boolean {
  if (typeof value !== "boolean") throw wrong(what);
  return value;
}

function mode(value: unknown): Mode {
  if (value !== "contents" && value !== "preview") throw wrong("mode");
  return value;
}

function wrong(what: string): TypeError {
  return new TypeError(`unacceptable ${what}`);
}
