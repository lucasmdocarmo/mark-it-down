import { parse } from "flowchart.js";
import { Mistake, type Shape } from "./flowchart-shapes.ts";
import type { DiagramRenderer } from "./index.ts";
import { cleanDrawing } from "./svg.ts";

/** Characters, about 200 shapes. */
const longestSource = 10_000;

export default {
  languages: ["flowchart"],
  async render(source, dark) {
    if (source.length > longestSource) throw new Error("This diagram is too large to be drawn.");
    const chart = read(source);
    const ink = dark ? "#e6e6e6" : "#1d1d1f";

    // The library measures text in the page. In a shadow tree the document's names for shapes don't become names in
    // the page.
    const host = document.createElement("div");
    host.style.cssText = "position: fixed; visibility: hidden; contain: strict; width: 1px; height: 1px";
    const place = document.createElement("div");
    host.attachShadow({ mode: "closed" }).append(place);
    document.body.append(host);
    try {
      chart.drawSVG(place, {
        "line-width": 1.5, "line-length": 40, "font-size": 14, "font-family": "system-ui, sans-serif",
        "font-color": ink, "line-color": ink, "element-color": ink, fill: dark ? "#2c2c2e" : "#ffffff",
        "arrow-end": "block-wide-long",
      });
      const svg = place.querySelector("svg")!;
      placeArrowheads(svg);
      return cleanDrawing(svg, "Diagram: flowchart");
    } catch (error) {
      if (error instanceof TypeError || error instanceof RangeError) throw new Error("This flowchart can't be drawn.");
      throw error;
    } finally {
      host.remove();
    }
  },
} satisfies DiagramRenderer as DiagramRenderer;

function read(source: string) {
  let chart;
  try {
    chart = parse(source) as ReturnType<typeof parse> & { start: Shape | null };
  } catch (error) {
    if (error instanceof Mistake) throw error;
    throw new Error("The flowchart uses a shape that it doesn't define, or a line can't be read.");
  }
  if (!chart.start) throw new Error("The flowchart connects no shapes.");
  return chart;
}

/** Raphael's arrowheads refer to a shape by `use`, which `cleanDrawing` doesn't let through. This copies the shape. */
function placeArrowheads(svg: SVGSVGElement): void {
  for (const use of svg.querySelectorAll("marker > use")) {
    const name = use.getAttribute("xlink:href") ?? use.getAttributeNS("http://www.w3.org/1999/xlink", "href");
    const shape = [...svg.querySelectorAll("defs > path")].find((path) => `#${path.id}` === name);
    if (!shape) continue;
    const copy = shape.cloneNode() as Element;
    copy.removeAttribute("id");
    for (const { name, value } of use.attributes) if (!name.endsWith("href")) copy.setAttribute(name, value);
    use.replaceWith(copy);
  }
}
