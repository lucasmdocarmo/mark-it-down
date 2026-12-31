import { pixelsOf } from "./picture-size.ts";

// A drawing of 1 KB can name parts of itself so often that the browser draws millions. Shown in an `<img>` it can't run
// or load anything, but it would hold up the page all the same.

const longest = 5_000_000, mostElements = 50_000, mostFiltered = 200, mostDashes = 50_000;
/** Names of parts that one element can have, with those of the elements around it. */
const mostNames = 100;
/** So pictures of a hundred million pixels are as much as all the elements a drawing may have. */
const pixelsLikeAnElement = 2_000;
const svg = "http://www.w3.org/2000/svg";

type Property = [name: string, value: string];

/** Parts of the drawing that an element uses: these once, or at each point of its line. */
interface Uses {
  once: string[];
  perPoint: string[];
}
const nothing: Uses = { once: [], perPoint: [] };

interface Own extends Uses {
  /** At least as many as the points of its line. */
  points: number;
  /** What is drawn for it besides itself: filters, and the drawings it holds as `data:`. */
  cost: Cost;
}
interface Cost {
  elements: number;
  filtered: number;
}

/** Thrown for a drawing that takes too long, or that can't be told. */
class TooMuch extends Error {}

/** An SVG file for an `<img>`, or null when it can't be read or would take too long to draw. */
export function pictureOf(text: string): Blob | null {
  try {
    costOf(text, 0, new Map());
  } catch (error) {
    // The browser's own errors are for CSS nested without end.
    if (error instanceof TooMuch || error instanceof RangeError) return null;
    throw error;
  }
  return new Blob([text], { type: "image/svg+xml" });
}

/** `depth` counts the drawings around this one, and `known` has those that were met before. */
function costOf(text: string, depth: number, known: Map<string, Cost>): Cost {
  if (text.length > longest || depth > 2 || isNestedDeeply(text)) throw new TooMuch();
  const document = new DOMParser().parseFromString(text, "image/svg+xml");
  if (document.querySelector("parsererror")) throw new TooMuch();
  // Each of these would bring in CSS, or a drawing, that nobody has counted.
  for (const node of document.childNodes) {
    if (node instanceof ProcessingInstruction
      && (node.data.length > 1_000 || !/^[^&]*\bhref=["'][\w./ -]+["'][^&]*$/.test(node.data))) throw new TooMuch();
  }
  const all = [...document.getElementsByTagName("*")];
  if (all.length > mostElements) throw new TooMuch();

  const rules = rulesOf(document, all.length);
  const properties = new Map(all.map((element) => [element, [...attributesOf(element), ...rules.of.get(element) ?? []]]));
  checkDashes(all, [...rules.dashes, ...[...properties.values()].flat().filter(([name]) => name === "stroke-dasharray").map(([, value]) => value)]);

  const drawingsIn = (value: string): Cost[] => addressesIn(value).map((address) => {
    let cost = known.get(address);
    if (!cost) known.set(address, cost = isDrawing(address) ? costOf(decoded(address), depth + 1, known) : costOfPicture(address));
    return cost;
  });
  return drawn(document, all, properties, drawingsIn);
}

/** WebKit takes quadratic time to read brackets in brackets, in every style. So this is looked for before it reads any. */
function isNestedDeeply(text: string): boolean {
  let open = 0;
  // Opening ones can also be written by their number.
  for (const [sign] of text.matchAll(/[()[\]{}]|&#(?:0*(?:40|91|123)|x0*(?:28|5b|7b));/gi)) {
    open = ")]}".includes(sign) ? Math.max(0, open - 1) : open + 1;
    if (open > 1_000) return true;
  }
  return false;
}

// MARK: What elements say

/** Of a style, what names other parts, holds a drawing, or is slow. */
function propertiesOf(style: CSSStyleDeclaration): Property[] {
  return Array.from(style, (name): Property => [name, unescaped(style.getPropertyValue(name))])
    .filter(([name, value]) => isFilter(name, value) || name === "stroke-dasharray" || /url\(|path\(|data:/i.test(value));
}

const isFilter = (name: string, value: string) => /^(?:-webkit-)?filter$/.test(name) && value.trim() !== "none";

const unescaped = (css: string) => css.replace(/\\(?:([\da-f]{1,6})\s?|([^]))/gi,
  (_, code?: string, sign?: string) => code ? String.fromCodePoint(Math.min(parseInt(code, 16), 0x10ffff)) : sign!);

function attributesOf(element: Element): Property[] {
  const properties: Property[] = [];
  // The browser reads it, comments and quotes and all. A style that is set this way is not one of the page.
  const scratch = document.createElement("i").style;
  const moved = element.getAttribute("attributeName") ?? "";
  for (const { name, localName, value } of element.attributes) {
    if (name === "style") {
      scratch.cssText = value;
      for (const property of propertiesOf(scratch)) properties.push(property);
    } else if (localName === "href" || (/href$/i.test(moved) && value.includes("#"))) {
      // `set` and `animate` can change an address too. Links and the way of a movement draw nothing.
      if (!["a", "mpath"].includes(element.localName)) properties.push(["href", value]);
    } else if (moved === "stroke-dasharray" && ["from", "to", "by", "values"].includes(name)) {
      for (const dashes of value.split(";")) properties.push([moved, dashes]);
    } else {
      const plain = unescaped(value);
      if (isFilter(name, plain) || name === "stroke-dasharray" || /url\(|data:/i.test(plain)) properties.push([name, plain]);
    }
  }
  return properties;
}

/** What style sheets say of each element, and all dashes in them. */
function rulesOf(document: Document, all: number): { of: Map<Element, Property[]>; dashes: string[] } {
  const of = new Map<Element, Property[]>(), dashes: string[] = [];
  let left = 5_000_000;
  const read = (rules: CSSRuleList) => {
    for (const rule of rules) {
      if (rule instanceof CSSStyleRule) {
        const properties = propertiesOf(rule.style), { selectorText } = rule;
        // It is compared with each neighbor of each element.
        if (/~(?!=)/.test(selectorText) && all > 2_000) throw new TooMuch();
        if (properties.length) {
          // `&` stands for the rule around it.
          if ((left -= all) < 0 || selectorText.includes("&")) throw new TooMuch();
          const size = properties.reduce((sum, [name, value]) => sum + name.length + value.length, 0);
          for (const element of document.querySelectorAll(selectorText)) {
            if ((left -= size) < 0) throw new TooMuch();
            const before = of.get(element);
            if (before) for (const property of properties) before.push(property);
            else of.set(element, [...properties]);
          }
        }
      } else if (rule instanceof CSSKeyframeRule) {
        for (const [name, value] of propertiesOf(rule.style)) {
          if (name === "stroke-dasharray") dashes.push(value);
          else if (/url\(|data:/i.test(value)) throw new TooMuch();
        }
      }
      if ("cssRules" in rule) read(rule.cssRules as CSSRuleList);
    }
  };
  for (const element of document.querySelectorAll("style")) {
    const sheet = new CSSStyleSheet();
    sheet.replaceSync(element.textContent);
    read(sheet.cssRules);
  }
  return { of, dashes };
}

// MARK: Dashes

const number = /[-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?/gi;
const numbersIn = (text: string) => Array.from(text.matchAll(number), ([each]) => Math.abs(Number(each)));
const measures = "d points x y x1 y1 x2 y2 cx cy r rx ry width height viewBox pathLength".split(" ");

/** A long line with very short dashes takes minutes. */
function checkDashes(all: Element[], dashes: string[]) {
  const largest = (numbers: number[]) => numbers.reduce((most, each) => Math.max(most, each), 0);
  const shortest = dashes.map((each) => numbersIn(each).reduce((sum, length) => sum + length, 0)).filter((sum) => sum > 0)
    .reduce((least, sum) => Math.min(least, sum), Infinity);
  if (shortest === Infinity) return;
  for (const element of all) {
    for (const name of measures) {
      if (largest(numbersIn(element.getAttribute(name) ?? "")) / shortest > mostDashes) throw new TooMuch();
    }
  }
}

// MARK: Drawings in it

const isDrawing = (address: string) => /^data:\s*image\/svg\+xml/i.test(address);

/** A picture's bytes may be few, but not what it takes once drawn: four for each pixel. */
function costOfPicture(address: string): Cost {
  const pixels = pixelsOf(bytesOf(address));
  if (pixels === null) throw new TooMuch();
  return { elements: Math.ceil(pixels / pixelsLikeAnElement), filtered: 0 };
}

/** The addresses in a value that hold another drawing or a picture. */
function addressesIn(value: string): string[] {
  if (!/data:/i.test(value)) return [];
  const pieces = /^\s*data:/i.test(value) ? [value]
    : Array.from(value.matchAll(/"([^"]*)"|'([^']*)'|\(([^"'()]*)\)/g), ([, a, b, c]) => a ?? b ?? c);
  return pieces.map((piece) => piece.replace(/[\t\n\r]/g, "").trim()).filter((address) => {
    if (!/^data:/i.test(address)) return false;
    const [type] = address.split(",", 1);
    if (/^data:\s*image\/svg\+xml\s*(?:;|$)/i.test(type) || /^data:\s*image\/(?!svg)/i.test(type)) return true;
    if (/svg|xml|html|css/i.test(type)) throw new TooMuch();
    return false;
  });
}

const decoded = (address: string) => new TextDecoder().decode(bytesOf(address));

function bytesOf(address: string): Uint8Array {
  const comma = address.indexOf(",");
  // What comes after a "#" is no part of it.
  const written = address.slice(comma + 1).split("#", 1)[0];
  try {
    const text = decodeURIComponent(written);
    if (!/;\s*base64\s*$/i.test(address.slice(0, comma))) return new TextEncoder().encode(text);
    return Uint8Array.from(atob(text), (sign) => sign.charCodeAt(0));
  } catch {
    throw new TooMuch();
  }
}

// MARK: Counting

/** Counts what is drawn, with everything that is drawn again and again. Something that contains itself never ends. */
function drawn(document: Document, all: Element[], properties: Map<Element, Property[]>, drawingsIn: (value: string) => Cost[]): Cost {
  const byId = new Map<string, Element>();
  /** What an element and those around it say about lines and areas. It holds for all that is in it. */
  const inherited = new Map<Element, Uses>();
  const own = new Map<Element, Own>();
  for (const element of all) {
    if (element.id && !byId.has(element.id)) byId.set(element.id, element);
    const said = properties.get(element)!;
    const { itself, passedOn } = usesOf(said);
    const cost = { elements: 0, filtered: said.some(([name, value]) => isFilter(name, value)) ? 1 : 0 };
    for (const [, value] of said) for (const drawing of drawingsIn(value)) addTo(cost, drawing);
    own.set(element, { ...itself, points: pointsOf(element, said), cost });
    const around = inherited.get(element.parentElement!) ?? nothing;
    const isMore = passedOn.once.length || passedOn.perPoint.length;
    const uses = isMore ? {
      once: [...new Set([...around.once, ...passedOn.once])], perPoint: [...new Set([...around.perPoint, ...passedOn.perPoint])],
    } : around;
    if (uses.once.length + uses.perPoint.length > mostNames) throw new TooMuch();
    inherited.set(element, uses);
  }

  const total = { elements: 0, filtered: 0 };
  const waiting: { element: Element; from: Uses }[] = [{ element: document.documentElement, from: nothing }];
  const draw = (id: string, times: number, by: Element, from?: Uses) => {
    const element = byId.get(id);
    // What a pattern or marker says about itself, browsers leave out.
    if (!element || !times || (!from && element.contains(by))) return;
    if (total.elements + waiting.length + times > mostElements) throw new TooMuch();
    for (let i = 0; i < times; i++) waiting.push({ element, from: from ?? nothing });
  };
  for (let next = waiting.pop(); next; next = waiting.pop()) {
    const { element, from } = next;
    const { once, perPoint, points, cost } = own.get(element)!;
    addTo(total, { elements: cost.elements + 1, filtered: cost.filtered });
    const around = inherited.get(element)!;
    const onward = element.localName === "use"
      ? { once: [...around.once, ...from.once], perPoint: [...around.perPoint, ...from.perPoint] } : from;
    if (onward.once.length + onward.perPoint.length > mostNames) throw new TooMuch();
    once.forEach((id) => draw(id, 1, element, onward));
    perPoint.forEach((id) => draw(id, points, element));
    if (points || shapes.has(element.localName)) {
      for (const uses of [around, from]) {
        uses.once.forEach((id) => draw(id, 1, element));
        uses.perPoint.forEach((id) => draw(id, points, element));
      }
    }
    for (const child of element.children) waiting.push({ element: child, from });
  }
  return total;
}

function addTo(sum: Cost, { elements, filtered }: Cost) {
  sum.elements += elements;
  sum.filtered += filtered;
  if (sum.elements > mostElements || sum.filtered > mostFiltered) throw new TooMuch();
}

const shapes = new Set(["path", "rect", "circle", "ellipse", "line", "polyline", "polygon", "text"]);
/** Of the properties that name a part, those that hold for the elements inside too. */
const forAll = /^(?:marker|marker-start|marker-mid|marker-end|fill|stroke|--.*)$/;

function usesOf(properties: Property[]): { itself: Uses; passedOn: Uses } {
  const itself: Uses = { once: [], perPoint: [] }, passedOn: Uses = { once: [], perPoint: [] };
  let names = 0;
  for (const [name, value] of properties) {
    const uses = forAll.test(name) ? passedOn : itself;
    const list = ["marker", "marker-mid"].includes(name) || name.startsWith("--") ? uses.perPoint : uses.once;
    if (name === "href" && /^\s*data:/i.test(value)) continue;
    for (const [, id] of value.matchAll(name === "href" ? /#([^\s;]+)/g : /url\(\s*["']?#([^"')(\s]+)/gi)) {
      if (++names > mostNames) throw new TooMuch();
      list.push(id);
    }
  }
  return { itself, passedOn };
}

/** Numbers that each command takes for one point. An arc can be written with five, its flags run together. */
const numbersFor: Record<string, number> = { h: 1, v: 1, m: 2, l: 2, t: 2, s: 4, q: 4, a: 5, c: 6 };

function pointsOf(element: Element, properties: Property[]): number {
  if (element.namespaceURI !== svg) return 0;
  const count = (numbers: string) => numbers.match(/\d*\.\d+|\d+/g)?.length ?? 0;
  if (element.localName === "line") return 2;
  if (/^poly/.test(element.localName)) return Math.ceil(count(element.getAttribute("points") ?? "") / 2);
  if (element.localName !== "path") return 0;
  let points = 0;
  // CSS can give a line too, as `d: path("…")`.
  for (const line of [element.getAttribute("d") ?? "", ...properties.flatMap(([name, value]) => name === "d" ? [value.replace(/^path/, "")] : [])]) {
    for (const [, command, numbers] of line.matchAll(/([mlhvtsqacz])([^mlhvtsqacz]*)/gi)) {
      points += Math.max(1, Math.ceil(count(numbers) / (numbersFor[command.toLowerCase()] ?? 1)));
    }
  }
  return points;
}
