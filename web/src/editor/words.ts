import type { Text } from "@codemirror/state";

const pieceLength = 4096;

/**
 * Counts words piece by piece, so that the caller can stop for a moment in a long text. The system's segmenter
 * also finds the words of scripts that put no spaces between them, such as Japanese and Thai.
 */
export function* countWords(doc: Text): Generator<number> {
  const segmenter = new Intl.Segmenter(undefined, { granularity: "word" });
  for (let from = 0; from < doc.length; ) {
    let piece = doc.sliceString(from, from + pieceLength);
    if (from + piece.length < doc.length) {
      // Not in the middle of a word. A stretch without any space is cut where it is: one word more or less.
      const space = piece.search(/\s\S*$/);
      if (space > 0) piece = piece.slice(0, space);
    }
    let words = 0;
    for (const segment of segmenter.segment(piece)) if (segment.isWordLike) words++;
    from += piece.length;
    yield words;
  }
}
