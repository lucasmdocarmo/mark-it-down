import mermaid, { MermaidError } from "mermaid";
import type { DiagramRenderer } from "./index.ts";
import { longestDrawing } from "./limits.ts";
import { cleanDrawing } from "./svg.ts";

/** Characters. Mermaid checks this and the work of its layout itself. */
const longestSource = 50_000;

mermaid.initialize({
  startOnLoad: false,
  // With these, a document can't ask for scripts, links or pictures. It can change none of them: Mermaid ignores them
  // in front matter and in %%{init}%%. HTML labels, which older versions had to be told to leave out, are gone.
  securityLevel: "strict",
  linkSchemes: [],
  imageLabels: false,
  fontFamily: "system-ui, sans-serif",
  // Colours as values, so that the drawing needs no styles.
  output: { cssVariables: false },
  limits: { maxSourceLength: longestSource, maxOutputLength: longestDrawing },
});

export default {
  languages: ["mermaid"],
  async render(source, dark) {
    try {
      const { svg, diagramType } = await mermaid.render("drawing", source, { config: { theme: dark ? "dark" : "default" } });
      return cleanDrawing(svg, `Diagram: ${diagramType}`);
    } catch (error) {
      if (!(error instanceof MermaidError)) throw error;
      if (error.code === "LIMIT") throw new Error("This diagram is too large to be drawn.");
      if (error.code === "UNSUPPORTED_DIAGRAM") throw new Error("This is not a kind of diagram that Mermaid knows.");
      // The first line, without the advice behind it.
      throw new Error(error.message.split("\n", 1)[0].split("; ", 1)[0]);
    }
  },
} satisfies DiagramRenderer as DiagramRenderer;
