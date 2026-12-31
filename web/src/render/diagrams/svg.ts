import DOMPurify from "dompurify";
import { longestDrawing } from "./limits.ts";

/** Above it the source is shown, as with `longestDrawing`. */
const mostElements = 10_000;
/** Groups inside groups: each see-through one costs a picture as large as the drawing. */
const deepest = 60;
/** Every use of a clip or of an arrowhead draws all of it again. */
const mostRepeated = 4;
/** Characters, of any one attribute in there. */
const longestRepeated = 1000;
/** Pixels. */
const tallest = 10_000;
/** Units. Real diagrams stay far below it. */
const farthest = 100_000;
/** Units, of all dashed lines together: a dash is at least one long, and each is drawn for itself. */
const longestDashed = 1_000_000;

// Nothing that runs, loads, links, animates, embeds HTML or pictures, or repeats other parts without a limit.
const tags = `svg g path rect circle ellipse line polyline polygon text tspan title desc defs linearGradient
  radialGradient stop clipPath marker`;
// No `style`, `class` or `filter`: no renderer needs them for its drawing.
const attributes = `clip-path clip-rule clipPathUnits color cx cy d display dominant-baseline dx dy fill fill-opacity
  fill-rule font-family font-size font-style font-weight fr fx fy gradientTransform gradientUnits height id
  letter-spacing marker-end marker-start markerHeight markerUnits markerWidth offset opacity orient points
  preserveAspectRatio r refX refY rx ry spreadMethod stop-color stop-opacity stroke stroke-dasharray stroke-dashoffset
  stroke-linecap stroke-linejoin stroke-miterlimit stroke-opacity stroke-width text-anchor text-decoration transform
  viewBox width x x1 x2 xml:space y y1 y2`;

const names = (list: string) => list.trim().split(/\s+/);
const svgSpace = "http://www.w3.org/2000/svg";
/** Colours and movements. All others are dropped, because some load a file. */
const harmless = /^(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color|matrix|translate|scale|rotate|skewx|skewy)$/i;

const purifier = DOMPurify(window);
let drawn = 0;
/** In front of every id of the drawing being cleaned, so that it clashes with nothing in the page. */
let prefix = "";

purifier.addHook("uponSanitizeAttribute", (element, attribute) => {
  const value = allowed(element, attribute.attrName, attribute.attrValue);
  if (value === null) attribute.keepAttr = false;
  else attribute.attrValue = value;
});

function allowed(element: Element, name: string, value: string): string | null {
  if (element.namespaceURI !== svgSpace) return null;
  if (name === "id") return value ? prefix + value : null;
  // On the drawing as a whole it would move it over its surroundings.
  if (name === "transform" && element.localName === "svg") return null;
  // Inside a part that is repeated, one that repeats another multiplies the work with every level.
  if (/^(?:clip-path|marker-|stroke-dash)/.test(name) && element.closest("marker, clipPath")) return null;
  if (name === "stroke-dasharray") {
    const dashes = value.trim().split(/\s*,\s*|\s+/);
    return dashes.every((dash) => /^\d+(?:\.\d+)?$/.test(dash) && Number(dash) >= 1) ? value : null;
  }
  // Attributes are read as CSS, where `\` can spell any name.
  if (value.includes("\\")) return null;
  const local = value.replace(/url\(\s*(["']?)#([\w.:-]+)\1\s*\)/gi, (_, _quote, id) => `url(#${prefix}${id})`);
  const before = local.replaceAll(`url(#${prefix}`, "").split("(").slice(0, -1);
  return before.every((text) => harmless.test(text.trimEnd().split(/[\s,()]/).at(-1)!)) ? local : null;
}

/**
 * The only way for a renderer's drawing into the page. Throws if there is nothing to see, or too much. Like `sanitize`
 * it is an allow list, but for what the diagram libraries draw. The result scales down to the width of its place.
 */
export function cleanDrawing(markup: string | Element, label: string): SVGSVGElement {
  if (typeof markup === "string" && markup.length > longestDrawing) throw new Error(tooLarge);
  prefix = `mid-diagram-${++drawn}-`;
  const fragment = purifier.sanitize(markup, {
    ALLOWED_TAGS: names(tags),
    ALLOWED_ATTR: names(attributes),
    ALLOW_DATA_ATTR: false,
    ALLOW_ARIA_ATTR: false,
    ADD_URI_SAFE_ATTR: ["id"],
    RETURN_DOM_FRAGMENT: true,
  })!;
  const svg = [...fragment.children].find((child) => child instanceof SVGSVGElement);
  if (!svg?.querySelector("path, rect, circle, ellipse, line, polyline, polygon, text")) {
    throw new Error("There is nothing to draw.");
  }
  measure(svg);
  fit(svg);
  svg.setAttribute("role", "img");
  svg.setAttribute("aria-label", label);
  return svg;
}

const tooLarge = "This diagram is too large to be drawn.";

const geometry = names(`cx cy d dx dy font-size height markerHeight markerWidth points r refX refY rx ry
  stroke-dashoffset stroke-width transform viewBox width x x1 x2 y y1 y2`);

function measure(svg: SVGSVGElement): void {
  if (svg.getElementsByTagName("*").length > mostElements) throw new Error(tooLarge);
  for (const repeated of svg.querySelectorAll("marker, clipPath")) {
    // Its parts would take these over from the groups around it.
    for (const name of ["stroke-dasharray", "marker-start", "marker-mid", "marker-end"]) repeated.setAttribute(name, "none");
    const parts = repeated.getElementsByTagName("*");
    if (parts.length > mostRepeated) throw new Error(tooLarge);
    for (const part of parts) {
      for (const { value } of part.attributes) if (value.length > longestRepeated) throw new Error(tooLarge);
    }
  }
  for (const element of [svg, ...svg.querySelectorAll("*")]) {
    for (const name of geometry) {
      for (const [number] of element.getAttribute(name)?.matchAll(/(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?/gi) ?? []) {
        if (!(Number(number) <= farthest)) throw new Error(tooLarge);
      }
    }
  }
  measureDashes(svg);
  let depth = 0;
  const walker = document.createTreeWalker(svg, NodeFilter.SHOW_ELEMENT);
  for (;;) {
    if (walker.firstChild()) {
      if (++depth > deepest) throw new Error(tooLarge);
      continue;
    }
    while (!walker.nextSibling()) {
      if (!walker.parentNode()) return;
      depth--;
    }
  }
}

function measureDashes(svg: SVGSVGElement): void {
  const dashed = new Set<Element>();
  for (const element of [svg, ...svg.querySelectorAll("*")]) {
    const dashes = element.getAttribute("stroke-dasharray");
    if (dashes ? dashes !== "none" : element.parentElement && dashed.has(element.parentElement)) dashed.add(element);
  }
  let length = 0;
  for (const element of dashed) {
    // The outline of letters can't be measured, and nobody dashes it.
    if (/^(?:text|tspan)$/.test(element.localName)) element.setAttribute("stroke-dasharray", "none");
    length += lengthOf(element);
    if (!(length <= longestDashed)) throw new Error(tooLarge);
  }
}

/** At least the length of a shape's line. Only paths can be measured by the system before they are in the page. */
function lengthOf(element: Element): number {
  if (element instanceof SVGPathElement) return element.getTotalLength();
  const number = (name: string) => Math.abs(parseFloat(element.getAttribute(name) ?? "") || 0);
  switch (element.localName) {
    case "line": return number("x1") + number("x2") + number("y1") + number("y2");
    case "rect": return 2 * (number("width") + number("height"));
    case "circle": return 7 * number("r");
    case "ellipse": return 7 * Math.max(number("rx"), number("ry"));
    case "polyline":
    case "polygon": {
      const points = (element.getAttribute("points")?.match(/[-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?/gi) ?? []).map(Number);
      let length = 0;
      for (let i = 0; i < points.length; i += 2) {
        const from = i ? i - 2 : points.length - points.length % 2 - 2;
        length += Math.hypot(points[i] - points[from], (points[i + 1] ?? 0) - points[from + 1]);
      }
      return length;
    }
    default: return 0;
  }
}

/** Gives the drawing its own size, as numbers that the page can scale. */
function fit(svg: SVGSVGElement): void {
  const box = svg.getAttribute("viewBox")?.trim().split(/[\s,]+/).map(Number) ?? [];
  let [, , width, height] = box;
  if (box.length !== 4 || !box.every(Number.isFinite)) {
    width = parseFloat(svg.getAttribute("width") ?? "");
    height = parseFloat(svg.getAttribute("height") ?? "");
    svg.setAttribute("viewBox", `0 0 ${width} ${height}`);
  }
  if (!(width > 0 && height > 0 && width < Infinity && height < Infinity)) throw new Error("This diagram has no size.");
  const scale = Math.min(1, tallest / height);
  svg.setAttribute("width", String(width * scale));
  svg.setAttribute("height", String(height * scale));
}
