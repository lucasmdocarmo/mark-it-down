import type { Text } from "@codemirror/state";

/** A line of the outline. `line` counts from 0. */
export interface Heading {
  /** From 1 to 6. */
  level: number;
  text: string;
  line: number;
}

/** No sidebar shows more of a heading, and a document can be one single heading. */
const longestText = 500;

/** The message about the headings of a document, given `RenderContext.headings`. */
export function outlineMessage(id: string, headings: readonly Heading[]) {
  return {
    type: "outline" as const,
    id,
    headings: headings.map(({ level, text, line }) => ({ level, text: text.slice(0, longestText).toWellFormed(), line })),
  };
}

/** Above this many letters a document has no outline: reading it would hold up the page for too long. */
const longestDocument = 5_000_000;

/** The outline of a document that is shown as plain text, where nothing else reads its headings. */
export class Outline {
  readonly #post: (message: ReturnType<typeof outlineMessage>) => void;
  readonly #read: (text: string) => readonly Heading[];
  readonly #pause: number;
  #waiting = 0;

  constructor(post: (message: ReturnType<typeof outlineMessage>) => void, read: (text: string) => readonly Heading[], pause = 300) {
    this.#post = post;
    this.#read = read;
    this.#pause = pause;
  }

  /** The document is shown or has changed. Its headings are read once this hasn't been called for a while. */
  update(id: string, doc: Text, pause = this.#pause) {
    clearTimeout(this.#waiting);
    this.#waiting = setTimeout(() => {
      this.#post(outlineMessage(id, doc.length > longestDocument ? [] : this.#read(doc.toString())));
    }, pause);
  }

  /** Another document is shown, or none. */
  stop() {
    clearTimeout(this.#waiting);
  }
}
