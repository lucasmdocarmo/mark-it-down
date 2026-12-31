import { history, isolateHistory } from "@codemirror/commands";
import { indentUnit } from "@codemirror/language";
import {
  Annotation, type AnnotationType, ChangeSet, type ChangeSpec, Compartment, EditorSelection, EditorState,
  type Extension, StateEffect, type Text, Transaction, type TransactionSpec,
} from "@codemirror/state";
import { EditorView } from "@codemirror/view";
import type { Mode, OpenRequest, PageMessage, TextEdit, ViewState } from "../bridge.ts";

/** Where the reader is, as in `ViewState`. */
export type Place = Pick<ViewState, "topLine" | "topOffset">;

/** One open file. While it is on screen its `state` is the one the view shows. */
export interface Doc {
  readonly id: string;
  state: EditorState;
  /** Goes up by one with every change of the text. */
  version: number;
  mode: Mode;
  place: Place;
  /** What makes the editor show a view of this file. */
  readonly layer: Layer;
}

export type Layer = (mode: Mode, doc: Text) => Extension;

/** The states of all open files and the edit messages about them. Works without a view. */
export class Documents {
  readonly #docs = new Map<string, Doc>();
  readonly #post: (message: PageMessage) => void;
  readonly #extensions: Extension;
  readonly #layerFor: (kind: string, id: string) => Layer;

  constructor(
    post: (message: PageMessage) => void, extensions: Extension = [], layerFor: (kind: string, id: string) => Layer = () => () => [],
  ) {
    this.#post = post;
    this.#extensions = extensions;
    this.#layerFor = layerFor;
  }

  get(id: string): Doc {
    const doc = this.#docs.get(id);
    if (!doc) throw new Error(`no open document ${id}`);
    return doc;
  }

  open({ id, text, kind, view }: OpenRequest): Doc {
    if (this.#docs.has(id)) throw new Error(`document ${id} is already open`);
    const empty = EditorState.create();
    const content = empty.toText(text), layer = this.#layerFor(kind, id);
    const state = EditorState.create({
      doc: content,
      selection: EditorSelection.single(cursorOffset(content, view.anchor), cursorOffset(content, view.head)),
      extensions: [
        undoHistory.of(history()),
        wholeCharacters,
        readOnly.of(EditorState.readOnly.of(view.readOnly)),
        EditorState.changeFilter.of((tr) => !tr.startState.readOnly || tr.annotation(fromDisk) === true),
        indentUnit.of(indentationOf(text)),
        formatting.of(hasLongLine(content) ? [] : EditorView.lineWrapping),
        stopFormattingLongLines,
        this.#extensions,
        shownLayer.of(layer(view.mode, content)),
      ],
    });
    const place = view.topLine < content.lines
      ? { topLine: view.topLine, topOffset: Math.min(view.topOffset, 1) }
      : { topLine: content.lines - 1, topOffset: 1 };
    const doc: Doc = { id, state, version: 0, mode: view.mode, place, layer };
    this.#docs.set(id, doc);
    return doc;
  }

  close(id: string) {
    this.get(id);
    this.#docs.delete(id);
  }

  view({ mode, state, place }: Doc): ViewState {
    const { anchor, head } = state.selection.main;
    return { mode, anchor, head, ...place, readOnly: state.readOnly };
  }

  /** Takes over the result of `transactions`, which start from the document's state, and tells the app. */
  record(doc: Doc, transactions: readonly Transaction[]) {
    for (const tr of transactions) {
      doc.state = tr.state;
      const reloaded = tr.annotation(fromDisk);
      if (!tr.docChanged && !reloaded) continue;
      doc.version += 1;
      doc.place.topLine = lineAfter(tr, doc.place.topLine);
      if (reloaded) continue;
      this.#post({
        type: "edit", id: doc.id, version: doc.version, length: tr.newDoc.length, edits: editsOf(tr),
      });
    }
  }

  /** The transactions that turn the document into `text`, or null when it has changed since `version`. */
  reloading(doc: Doc, text: string, version: number): Transaction[] | null {
    if (doc.version !== version) return null;
    const reload = doc.state.update({
      changes: smallestChange(doc.state.doc.toString(), text),
      // What is typed before and what is typed after it are two undo steps.
      annotations: [fromDisk.of(true), Transaction.addToHistory.of(false), isolateHistory.of("before")],
    });
    let replaces = false;
    reload.changes.iterChangedRanges((from, to) => { replaces ||= to > from; });
    if (!replaces) return [reload];
    // An undo step that lies where old text went could put its own back in the wrong place. Taking the history out
    // and in again is the only way to empty it.
    const without = reload.state.update({ effects: undoHistory.reconfigure([]) });
    return [reload, without, without.state.update({ effects: undoHistory.reconfigure(history()) })];
  }

  settingReadOnly(on: boolean): TransactionSpec {
    return { effects: readOnly.reconfigure(EditorState.readOnly.of(on)) };
  }

  /** The same text, cursor and undo history under another view. */
  settingMode(doc: Doc, mode: Mode): TransactionSpec {
    return { effects: shownLayer.reconfigure(doc.layer(mode, doc.state.doc)), annotations: relayout.of(true) };
  }
}

const undoHistory = new Compartment(), readOnly = new Compartment(), shownLayer = new Compartment();

/** Marks a change that brings in what the app already has. */
export const fromDisk = Annotation.define<true>();

/** Marks what changes how high everything is, so that the reading place has to be found again. */
export const relayout = Annotation.define<true>();

function editsOf(tr: Transaction): TextEdit[] {
  const edits: TextEdit[] = [];
  tr.changes.iterChanges((from, to, _fromB, _toB, insert) => edits.push({ from, to, insert: insert.toString() }));
  return edits;
}

function lineAfter(tr: Transaction, line: number): number {
  const start = tr.startState.doc.line(line + 1).from;
  return tr.newDoc.lineAt(tr.changes.mapPos(start, 1)).number - 1;
}

// MARK: Whole characters

const isLead = (unit: number) => unit >= 0xd800 && unit < 0xdc00;
const isTrail = (unit: number) => unit >= 0xdc00 && unit < 0xe000;

/**
 * Keeps every change to whole characters. One that covers half of a surrogate pair, as the difference between two
 * emoji can, is widened to all of it, and half a pair on its own is taken out: no file can hold it. Because this
 * happens before a change enters the undo history, undoing and redoing are made of whole characters too, even
 * after a reload has moved them.
 */
const wholeCharacters = EditorState.transactionFilter.of((tr) => {
  if (!tr.docChanged) return tr;
  const repairs = ChangeSet.of(repairsOf(tr), tr.newDoc.length);
  let touching = false, end = -1;
  tr.changes.iterChangedRanges((from, to) => { touching ||= from === end; end = to; }, true);
  if (repairs.empty && !touching) return tr;

  // Changes that touch become one. They could meet inside a pair, and once they are in the undo history a reload
  // could put its text right there.
  const changes: ChangeSpec[] = [];
  tr.changes.compose(repairs).iterChanges((from, to, _fromB, _toB, insert) => changes.push({ from, to, insert }));
  return {
    changes,
    selection: tr.selection?.map(repairs),
    effects: StateEffect.mapEffects(tr.effects, repairs),
    annotations: [
      ...copied(tr, Transaction.userEvent), ...copied(tr, Transaction.addToHistory),
      ...copied(tr, Transaction.remote), ...copied(tr, isolateHistory),
    ],
    scrollIntoView: tr.scrollIntoView,
  };
});

/** Changes to the text after `tr` that rewrite each pair it touched half of, and delete each half left alone. */
function repairsOf(tr: Transaction): ChangeSpec[] {
  const repairs: ChangeSpec[] = [];
  tr.changes.iterChangedRanges((_fromA, _toA, from, to) => {
    // With the units on both sides, which this change did not touch.
    const start = Math.max(0, from - 1);
    const text = tr.newDoc.sliceString(start, to + 1);
    for (let i = 0; i < text.length; i++) {
      const unit = text.charCodeAt(i), at = start + i;
      if (isLead(unit) && isTrail(text.charCodeAt(i + 1))) {
        if (at < from || at + 1 === to) repairs.push({ from: at, to: at + 2, insert: text.slice(i, i + 2) });
        i++;
      } else if ((isLead(unit) && at < to) || (isTrail(unit) && at >= from)) {
        repairs.push({ from: at, to: at + 1 });
      }
    }
  });
  return repairs;
}

function copied<T>(tr: Transaction, type: AnnotationType<T>): Annotation<T>[] {
  const value = tr.annotation(type);
  return value === undefined ? [] : [type.of(value)];
}

function smallestChange(old: string, text: string): { from: number; to: number; insert: string } | [] {
  if (old === text) return [];
  const shorter = Math.min(old.length, text.length);
  let start = 0;
  while (start < shorter && old.charCodeAt(start) === text.charCodeAt(start)) start++;
  if (start > 0 && isLead(old.charCodeAt(start - 1))) start--;
  let end = 0;
  while (end < shorter - start && old.charCodeAt(old.length - 1 - end) === text.charCodeAt(text.length - 1 - end)) end++;
  if (end > 0 && isTrail(old.charCodeAt(old.length - end))) end--;
  return { from: start, to: old.length - end, insert: text.slice(start, text.length - end) };
}

/** The nearest offset at or before `offset` where a cursor can be. */
function cursorOffset(doc: Text, offset: number): number {
  if (offset >= doc.length) return doc.length;
  return isTrail(doc.sliceString(offset, offset + 1).charCodeAt(0)) ? offset - 1 : offset;
}

// MARK: Long lines

const longLine = 50_000;

/** What is too slow for a document with a very long line, so it goes without: wrapping, and later highlighting. */
const formatting = new Compartment();

export function hasLongLine(doc: Text, from = 0, to = doc.length): boolean {
  if (doc.length <= longLine) return false;
  for (const line of doc.iterLines(doc.lineAt(from).number, doc.lineAt(to).number + 1)) {
    if (line.length > longLine) return true;
  }
  return false;
}

/** In the same step that brings the long line in, before anything tries to lay it out. */
const stopFormattingLongLines = EditorState.transactionExtender.of((tr) => {
  if (!tr.docChanged) return null;
  let long = false;
  tr.changes.iterChangedRanges((_fromA, _toA, from, to) => { long ||= hasLongLine(tr.newDoc, from, to); });
  return long ? { effects: formatting.reconfigure([]) } : null;
});

// MARK: Indentation

/** What one step of indentation is in this text, as far as its beginning shows. */
function indentationOf(text: string): string {
  const indents = Array.from(text.slice(0, 100_000).matchAll(/^(?:\t| {2,8}(?! ))/gm), ([indent]) => indent);
  const spaces = indents.filter((indent) => indent !== "\t");
  if (spaces.length * 2 <= indents.length) return "\t";
  return spaces.reduce((shortest, indent) => (indent.length < shortest.length ? indent : shortest));
}
