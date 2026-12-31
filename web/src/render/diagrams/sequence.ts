import mermaid from "./mermaid.ts";
import type { DiagramRenderer } from "./index.ts";

/**
 * The language of js-sequence-diagrams, drawn by Mermaid, whose own is nearly the same. The one difference that
 * matters: `->` has an arrowhead there and none in Mermaid. The first line stays the first, for the messages.
 */
export default {
  languages: ["sequence"],
  render(source, dark, signal) {
    if (/^\s*sequenceDiagram\b/.test(source)) return mermaid.render(source, dark, signal);
    return mermaid.render(`sequenceDiagram;${source.replace(/^([^:\n]*?-)>(?!>)/gm, "$1>>")}`, dark, signal);
  },
} satisfies DiagramRenderer as DiagramRenderer;
