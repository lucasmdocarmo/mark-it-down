import DOMPurify from "dompurify";

const htmlTags = `a abbr article aside audio b bdi bdo blockquote br caption center cite code col colgroup dd del details
  dfn div dl dt em figcaption figure footer h1 h2 h3 h4 h5 h6 header hr i img input ins kbd li mark nav ol p picture pre
  q rp rt ruby s samp section small source span strike strong sub summary sup table tbody td tfoot th thead time tr tt u
  ul var video wbr`;
// Nothing that runs, loads, embeds HTML, moves or repeats other parts: a small file with nested `use` or `marker`, or
// one large `clipPath` used often, keeps the page busy for minutes.
const svgTags = `svg g path rect circle ellipse line polyline polygon text tspan title desc defs linearGradient
  radialGradient stop`;

const htmlAttributes = `align alt aria-hidden aria-label autoplay checked class colspan controls datetime dir disabled height href
  hreflang id lang loop media muted name open poster reversed rowspan scope sizes span src srcset start title type valign
  value width`;
// Without dashes: one long line with short ones keeps the page busy for minutes.
const svgAttributes = `color cx cy d dominant-baseline dx dy fill fill-opacity fill-rule
  font-family font-size font-style font-weight fr fx fy gradientTransform gradientUnits letter-spacing
  offset opacity orient pathLength points preserveAspectRatio r refX refY rotate rx ry spreadMethod stop-color
  stop-opacity stroke stroke-linecap stroke-linejoin stroke-miterlimit stroke-opacity stroke-width text-anchor
  text-decoration textLength transform vector-effect viewBox word-spacing x x1 x2 xlink:href y y1 y2`;

const names = (list: string) => list.trim().split(/\s+/);
const html = "http://www.w3.org/1999/xhtml";
const prefix = "user-content-";

/** The classes that renderBlock gives. Any other could pick up the look, and so the place, of the app's own parts. */
const knownClass = /^(?:language-[^\s]+|tok-\w+|markdown-alert(?:-\w+)?|footnotes?(?:-\w+)?|toc|front-matter|contains-task-list|task-list-item(?:-checkbox)?)$/;

/** Only once the reader decides are pictures, sound and video loaded: their addresses wait in `data-…`. */
const loading = ["src", "srcset", "poster"];

const purifier = DOMPurify(window);

purifier.addHook("uponSanitizeElement", (node, { tagName }) => {
  if (!(node instanceof Node) || node.nodeType !== Node.ELEMENT_NODE) return;
  const element = node as Element;
  if (tagName === "iframe" && element.namespaceURI === html) {
    const address = element.getAttribute("src");
    if (!address) return;
    const link = element.ownerDocument.createElement("a");
    link.setAttribute("href", address);
    link.textContent = element.getAttribute("title") || address;
    // Behind the frame, so that it is itself checked next.
    element.after(link);
  } else if (tagName === "input" && element.getAttribute("type")?.toLowerCase() !== "checkbox") {
    element.remove();
  }
});

purifier.addHook("uponSanitizeAttribute", (element, attribute) => {
  const { attrName: name, attrValue: value } = attribute;
  const allowed = element.namespaceURI === html ? htmlValue(element, name, value) : svgValue(element, name, value);
  if (allowed === null) attribute.keepAttr = false;
  else attribute.attrValue = allowed;
});

purifier.addHook("afterSanitizeAttributes", (element) => {
  if (element.namespaceURI !== html) return;
  for (const name of loading) {
    const address = element.getAttribute(name);
    if (address === null || (name === "src" && element.localName === "img" && scheme(address) === "data:")) continue;
    element.setAttribute(`data-${name}`, address);
    element.removeAttribute(name);
  }
  if (element.localName === "input") element.setAttribute("disabled", "");
  if (element.matches("audio, video")) element.setAttribute("controls", "");
  // Nothing makes a sound by itself.
  if (!element.matches("video[muted]")) element.removeAttribute("autoplay");
});

/** The value to keep, or null to drop the attribute. */
function htmlValue(element: Element, name: string, value: string): string | null {
  switch (name) {
    case "id":
      return value ? prefixed(value) : null;
    case "name":
      // Old anchors, and groups of `details`. Elsewhere a name puts the element into `window` or `document`.
      return element.matches("a, details") && value ? prefixed(value) : null;
    case "class":
      return value.split(/\s+/).filter((name) => knownClass.test(name)).join(" ") || null;
    case "href":
      if (value.startsWith("#")) return `#${prefixed(value.slice(1))}`;
      return ["https:", "http:", "mailto:", "tel:"].includes(scheme(value)) ? value : null;
    case "src":
    case "poster":
      return isMedia(value) || (element.localName === "img" && isPicture(value)) ? value : null;
    case "srcset":
      return value.split(/[\s,]+/).every((piece) => !piece || isMedia(piece)) ? value : null;
    case "rowspan": {
      // Each row costs time, whether it exists or not. 0 means all that follow.
      const rows = parseInt(value, 10);
      return rows > 0 ? String(Math.min(rows, 50)) : null;
    }
    default:
      return value;
  }
}

function svgValue(element: Element, name: string, value: string): string | null {
  switch (name) {
    case "id":
      return value ? prefixed(value) : null;
    case "class":
      return null;
    case "href":
    case "xlink:href":
      return value.startsWith("#") ? `#${prefixed(value.slice(1))}` : null;
    case "transform":
      // On the drawing as a whole it would move it over its surroundings.
      if (element.localName === "svg") return null;
  }
  // These are read as CSS, where `\` can spell any name and several functions load something.
  const local = value.replace(/url\(\s*(["']?)#([\w.:-]+)\1\s*\)/gi, (_, _quote, id) => `url(#${prefixed(id)})`);
  const before = local.replaceAll(`url(#${prefix}`, "").split("(").slice(0, -1);
  const harmless = /^(?:rgba?|hsla?|matrix|translate|scale|rotate|skewx|skewy)$/i;
  return value.includes("\\") || before.some((text) => !harmless.test(text.trimEnd().split(/[\s,()]/).at(-1)!)) ? null : local;
}

/** Unless the document wrote the prefix itself, as pages copied from GitHub do. */
function prefixed(name: string): string {
  return name.startsWith(prefix) ? name : prefix + name;
}

/** Read by the browser's own rules, which skip tabs and line breaks. An address without a scheme counts as "https:". */
function scheme(address: string): string {
  return URL.parse(address, "https://document.invalid/")?.protocol ?? "";
}

function isMedia(address: string): boolean {
  return ["https:", "http:"].includes(scheme(address));
}

/** Any kind but a drawing, which can hold what is refused above. */
function isPicture(address: string): boolean {
  const type = URL.parse(address)?.pathname.split(/[;,]/, 1)[0].trim() ?? "";
  return scheme(address) === "data:" && /^image\/[\w.+-]+$/i.test(type) && !/svg|xml/i.test(type);
}

/**
 * The only way for a document's HTML into the page. What comes back is never turned into text and parsed again here,
 * because that can change its meaning. It loads nothing. Every id in it, and every link to one, starts with
 * "user-content-". Addresses of pictures and media are in `data-src`, `data-srcset` and `data-poster`, as written.
 */
export function sanitize(html: string): DocumentFragment {
  const clean: DocumentFragment | null = purifier.sanitize(html, {
    ALLOWED_TAGS: names(`${htmlTags} ${svgTags}`),
    ALLOWED_ATTR: names(`${htmlAttributes} ${svgAttributes}`),
    // Otherwise their shapes would be drawn where they stand.
    ADD_FORBID_CONTENTS: ["marker", "clippath"],
    ALLOW_DATA_ATTR: false,
    ALLOW_ARIA_ATTR: false,
    // Their values are text, or checked above.
    ADD_URI_SAFE_ATTR: ["aria-label", "datetime", "id"],
    RETURN_DOM_FRAGMENT: true,
  });
  // Null for a `<frameset>`, which takes the place of the whole body.
  return clean ?? document.createDocumentFragment();
}
