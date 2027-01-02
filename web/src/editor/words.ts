import type { Text } from "@codemirror/state";
import type { Prose } from "./tex/words.ts";

const pieceLength = 4096;

/**
 * Counts words piece by piece, so that the caller can stop for a moment in a long text. The system's segmenter
 * also finds the words of scripts that put no spaces between them, such as Japanese and Thai. What `read` takes
 * out of a piece is not counted; when it starts over, what was counted so far is taken back.
 */
export function* countWords(doc: Text, read?: (piece: string) => Prose): Generator<number> {
  const segmenter = new Intl.Segmenter(undefined, { granularity: "word" });
  let counted = 0;
  for (let from = 0; from < doc.length; ) {
    let piece = doc.sliceString(from, from + pieceLength);
    if (from + piece.length < doc.length) {
      // Not in the middle of a word. A stretch without any space is cut where it is: one word more or less.
      // TeX is read to the end of a line, so that no command or comment is cut in two.
      const line = read ? piece.lastIndexOf("\n") + 1 : 0;
      const space = line || piece.search(/\s\S*$/);
      if (space > 0) piece = piece.slice(0, space);
    }
    from += piece.length;
    const prose = read?.(piece);
    let words = 0;
    for (const segment of segmenter.segment(prose?.text ?? piece)) if (segment.isWordLike) words++;
    if (prose?.restart) {
      words -= counted;
      counted = 0;
    }
    counted += words;
    yield words;
  }
}
