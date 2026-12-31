/**
 * What flowchart.js may take over from a document. build.mjs puts these two into the library, at the place where
 * every shape comes from and at the one where a line gets its style, so that nothing gets around them.
 */
export interface Shape {
  key: string;
  symbolType: string;
  link: string | null;
  target: string | null;
  function: string | null;
}

/** A message for the reader. */
export class Mistake extends Error {}

const types = new Set(["start", "end", "operation", "inputoutput", "input", "output", "subroutine", "condition", "parallel"]);

export function addShape(shapes: Record<string, Shape>, shape: Shape): void {
  if (!types.has(shape.symbolType)) throw new Mistake(`"${shape.symbolType}" is not a kind of shape in a flowchart.`);
  if (shape.key in shapes) throw new Mistake(`The shape "${shape.key}" is defined twice.`);
  // Would open addresses and call functions of the page.
  shape.link = shape.target = shape.function = null;
  shapes[shape.key] = shape;
}

/** Raphael would load a picture for some styles. */
export function lineStyle(style: unknown): Record<string, unknown> {
  const { stroke, "stroke-width": width } = Object(style);
  const clean: Record<string, unknown> = {};
  const color = typeof stroke === "string" ? hex(stroke) : null;
  if (color) clean.stroke = color;
  if (Number(width) > 0 && Number(width) < 20) clean["stroke-width"] = Number(width);
  return clean;
}

/** As `#rrggbb`: Raphael looks other names up by leaving an element in the page. */
function hex(color: string): string | null {
  const context = document.createElement("canvas").getContext("2d")!;
  // What is not a colour changes nothing.
  const none = context.fillStyle = "#010203";
  context.fillStyle = color;
  const found = context.fillStyle;
  return found !== none && /^#[0-9a-f]{6}$/.test(found) ? found : null;
}
