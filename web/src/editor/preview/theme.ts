import type { Extension } from "@codemirror/state";
import { EditorView } from "@codemirror/view";

type Rules = Record<string, Record<string, string>>;

// Colors are the system's, or mixed from them, so they follow light and dark by themselves.
const mixed = (color: string, share: number) => `color-mix(in srgb, ${color} ${share}%, var(--page))`;
const accent = "-apple-system-control-accent";
const quiet = "-apple-system-secondary-label";
const hairline = mixed("CanvasText", 16);
const tint = mixed("CanvasText", 5);
const fixedWidth = "ui-monospace, monospace";

/** What all kinds of files have in common: one centered column. index.html sets --margin. */
export const page: Extension = EditorView.theme({
  ".cm-content": {
    boxSizing: "border-box",
    flex: "0 1 calc(760px + 2 * var(--margin))",
    minWidth: "0",
    margin: "0 auto",
    padding: "28px var(--margin) 64px",
  },
  ".cm-panels": { backgroundColor: "var(--page)", color: quiet, borderBottom: `1px solid ${hairline}` },
  ".mid-large": {
    display: "flex", flexWrap: "wrap", alignItems: "center", justifyContent: "center", gap: "4px 12px",
    padding: "8px var(--margin)", font: "13px/20px system-ui",
  },
  ".mid-large button": { font: "inherit" },
  ".mid-note": { margin: "0 0 12px", color: quiet, font: "13px/20px system-ui" },
} satisfies Rules);

export const plainTheme: Extension = EditorView.theme({
  ".cm-scroller": { font: "15px/24px system-ui" },
  ".cm-line": { padding: "0", whiteSpace: "pre-wrap" },
} satisfies Rules);

/** Colors of code, dark enough on white and light enough on black for small letters. */
const letter = (color: string) => ({ color: `color-mix(in srgb, -apple-system-${color} 72%, CanvasText)` });
export const colors: Rules = {
  ".tok-comment": { color: quiet },
  ".tok-meta": { color: quiet },
  ".tok-keyword": letter("pink"),
  ".tok-operator": letter("pink"),
  ".tok-string": letter("red"),
  ".tok-string2": letter("red"),
  ".tok-number": letter("blue"),
  ".tok-bool": letter("blue"),
  ".tok-atom": letter("blue"),
  ".tok-literal": letter("blue"),
  ".tok-typeName": letter("purple"),
  ".tok-className": letter("purple"),
  ".tok-namespace": letter("purple"),
  ".tok-macroName": letter("orange"),
  ".tok-propertyName": letter("blue"),
  ".tok-variableName.tok-definition": letter("blue"),
  ".tok-heading": { fontWeight: "600" },
  ".tok-strong": { fontWeight: "600" },
  ".tok-emphasis": { fontStyle: "italic" },
  ".tok-inserted": letter("green"),
  ".tok-deleted": letter("red"),
  ".tok-invalid": letter("red"),
};

export const codeTheme: Extension = EditorView.theme({
  ".cm-scroller": { font: `13px/20px ${fixedWidth}` },
  ".cm-line": { padding: "0", whiteSpace: "pre-wrap" },
  ...colors,
} satisfies Rules);

// The same measures for text with hidden signs and for finished HTML, which stand side by side in one document.
const text = "16px/26px system-ui";
const quoteStep = "18px", listStep = "26px";
const headings = [
  { fontSize: "28px", lineHeight: "36px" },
  { fontSize: "22px", lineHeight: "30px" },
  { fontSize: "18px", lineHeight: "26px" },
  { fontSize: "16px", lineHeight: "24px" },
  { fontSize: "15px", lineHeight: "22px" },
  { fontSize: "14px", lineHeight: "22px", color: quiet },
];
const headingRules: Rules = Object.fromEntries(headings.flatMap((look, i) => [
  [`.cm-line.mid-h${i + 1}`, { ...look, fontWeight: "600", "--top": i < 2 ? "14px" : "8px" }],
  [`.mid-block h${i + 1}`, { ...look, fontWeight: "600", margin: `${i < 2 ? 30 : 24}px 0 8px` }],
]));
const alertColors = { note: "blue", tip: "green", important: "purple", warning: "orange", caution: "red" };
const alertRules: Rules = Object.fromEntries(Object.entries(alertColors).flatMap(([name, color]) => [
  [`.markdown-alert-${name}`, { borderInlineStartColor: `-apple-system-${color}` }],
  [`.markdown-alert-${name} > .markdown-alert-title`, letter(color)],
]));
const bars = `repeating-linear-gradient(to right, ${mixed("CanvasText", 20)} 0 3px, transparent 3px ${quoteStep})`;

export const markdownTheme: Extension = EditorView.theme({
  ".cm-scroller": { font: text },

  // Lines of text with their signs hidden.
  ".cm-line": {
    whiteSpace: "normal",
    paddingInlineEnd: "0",
    paddingTop: "calc(var(--above, 0px) + var(--top, 0px))",
    paddingBottom: "var(--after, 0px)",
    paddingInlineStart: `calc(var(--quotes, 0) * ${quoteStep} + var(--lists, 0) * ${listStep})`,
  },
  ".cm-line.mid-last": { "--after": "16px" },
  ...headingRules,
  ".cm-line[role=heading].mid-last": { "--after": "8px" },
  ".cm-line.mid-quote": {
    color: quiet,
    backgroundImage: `${bars}, ${bars}`,
    backgroundRepeat: "no-repeat",
    backgroundPosition: "0 var(--above), 0 0",
    backgroundSize: `calc(var(--quotes) * ${quoteStep}) calc(100% - var(--above) - var(--after, 0px)), `
      + `calc(var(--quotes-above) * ${quoteStep}) var(--above)`,
  },
  ".cm-line.mid-quote[dir=rtl]": {
    backgroundImage: `${bars.replace("right", "left")}, ${bars.replace("right", "left")}`,
    backgroundPosition: "100% var(--above), 100% 0",
  },
  ".mid-marker": {
    display: "inline-flex", justifyContent: "flex-end", boxSizing: "border-box",
    width: listStep, marginInlineStart: `-${listStep}`, paddingInlineEnd: "5px", whiteSpace: "nowrap",
  },
  // Bullets as WebKit draws them in a list, which are not the letters of the font.
  ".mid-marker[data-bullet]": { fontSize: "0", lineHeight: "0", verticalAlign: "3px", paddingInlineEnd: "12px" },
  ".mid-marker[data-bullet]::before": {
    content: "''", boxSizing: "border-box", width: "6px", height: "6px", border: "1px solid", borderRadius: "50%",
  },
  ".mid-marker[data-bullet='•']::before": { border: "0", backgroundColor: "currentColor" },
  ".mid-marker[data-bullet='▪']::before": { border: "0", backgroundColor: "currentColor", borderRadius: "0" },
  // Drawn here, because in a window that isn't in front the system's own is a faint tick with almost no box.
  "input[type=checkbox]": {
    appearance: "none", boxSizing: "border-box", width: "14px", height: "14px", border: `1px solid ${mixed("CanvasText", 40)}`,
    borderRadius: "4px", backgroundColor: "var(--page)",
  },
  "input[type=checkbox]:checked": { borderColor: accent, backgroundColor: accent },
  "input[type=checkbox]:checked::before": {
    content: "''", display: "block", boxSizing: "border-box", width: "5px", height: "9px", margin: "0 auto",
    border: "solid white", borderWidth: "0 2px 2px 0", transform: "rotate(45deg)",
  },
  "input.task-list-item-checkbox": {
    width: "14px", height: "14px", margin: "0", marginInline: "-22px 4px", verticalAlign: "-2px",
  },

  // Parts of text, in both.
  "em": { fontStyle: "italic" },
  "strong": { fontWeight: "600" },
  "a": { color: accent, textDecoration: "none", cursor: "pointer" },
  "a:hover": { textDecoration: "underline" },
  "code": {
    fontFamily: fixedWidth, fontSize: "0.86em", backgroundColor: mixed("CanvasText", 7), borderRadius: "4px", padding: "2px 4px",
  },
  "mark": { backgroundColor: "color-mix(in srgb, -apple-system-yellow 40%, transparent)", color: "inherit", borderRadius: "2px" },
  "ins": { textDecoration: "underline", textDecorationColor: quiet },
  "s": { color: quiet },
  "del": { color: quiet },
  "abbr": { textDecoration: `underline dotted ${quiet}`, cursor: "help" },
  // Without raising the line they are in.
  "sub": { fontSize: "0.75em", lineHeight: "0" },
  "sup": { fontSize: "0.75em", lineHeight: "0" },

  // Finished HTML. Nothing in a block reaches past it.
  ".mid-block": { contain: "layout paint", whiteSpace: "normal", wordBreak: "normal", overflowWrap: "break-word", cursor: "auto" },
  ".mid-block > *": { marginBottom: "16px" },
  ".mid-block > :first-child": { marginTop: "0" },
  ".mid-block p, .mid-block ul, .mid-block ol, .mid-block dl, .mid-block blockquote, .mid-block details, .mid-block section": {
    margin: "0 0 16px",
  },
  ".mid-block > p > img": { verticalAlign: "bottom" },
  ".mid-block li": { margin: "0" },
  ".mid-block li + li": { marginTop: "4px" },
  ".mid-block li > p": { margin: "0" },
  ".mid-block li > * + p, .mid-block li:has(> p) + li": { marginTop: "16px" },
  ".mid-block li > pre, .mid-block li > table, .mid-block li > blockquote": { margin: "12px 0" },
  ".mid-block ul, .mid-block ol": { paddingInlineStart: listStep },
  ".mid-block li > ul, .mid-block li > ol": { margin: "0" },
  ".mid-block .task-list-item": { listStyle: "none" },
  ".mid-block blockquote": {
    marginInline: "0", paddingInlineStart: "15px", borderInlineStart: `3px solid ${mixed("CanvasText", 20)}`, color: quiet,
  },
  ".mid-block blockquote > :last-child, .markdown-alert > :last-child, .mid-block details > :last-child, .mid-block dd > :last-child, .mid-block td > :last-child": {
    marginBottom: "0",
  },
  ".markdown-alert": { paddingInlineStart: "15px", borderInlineStart: "3px solid" },
  ".mid-block .markdown-alert-title": { margin: "0 0 4px", fontWeight: "600" },
  ...alertRules,
  ".mid-block pre": {
    margin: "0 0 16px", padding: "12px 14px", overflowX: "auto", borderRadius: "6px", backgroundColor: tint,
    font: `13px/20px ${fixedWidth}`, whiteSpace: "pre", overflowWrap: "normal",
  },
  ".mid-block pre code": { font: "inherit", padding: "0", background: "none", borderRadius: "0" },
  ".mid-block table": {
    display: "block", width: "max-content", maxWidth: "100%", overflowX: "auto", margin: "0 0 16px",
    borderCollapse: "collapse", fontSize: "15px", lineHeight: "24px",
  },
  ".mid-block th, .mid-block td": {
    padding: "6px 12px", border: `1px solid ${hairline}`, textAlign: "start", verticalAlign: "top",
  },
  ".mid-block th": { fontWeight: "600" },
  ".mid-block :is(th, td) code": { whiteSpace: "nowrap" },
  ".mid-block [align=center]": { textAlign: "center" },
  ".mid-block [align=right]": { textAlign: "right" },
  ".mid-block [align=left]": { textAlign: "left" },
  ".mid-block table.front-matter": { color: quiet, fontSize: "13px", lineHeight: "20px" },
  ".mid-block table.front-matter th, .mid-block table.front-matter td": { padding: "3px 0", border: "0" },
  ".mid-block table.front-matter th": { paddingInlineEnd: "20px", fontWeight: "500" },
  ".mid-block table.front-matter td": { color: "CanvasText" },
  ".mid-block hr": { height: "1px", margin: "12px 0 28px", border: "0", backgroundColor: hairline },
  ".mid-block dt": { fontWeight: "600" },
  ".mid-block dd": { margin: "0 0 8px", marginInlineStart: listStep },
  ".mid-block summary": { cursor: "pointer", fontWeight: "500" },
  ".mid-block details[open] > summary": { marginBottom: "8px" },
  ".mid-block kbd": {
    font: `12px/18px ${fixedWidth}`, padding: "1px 5px", border: `1px solid ${mixed("CanvasText", 22)}`, borderRadius: "4px",
    backgroundColor: tint,
  },
  ".mid-block img, .mid-block video, .mid-block svg": { maxWidth: "100%" },
  // With only a height, as many READMEs write it, that height counts.
  ".mid-block :is(img, video, svg):is([width], :not([height]))": { height: "auto" },
  // Most drawings are black on nothing, made for a white page.
  ".mid-found": { outline: "2px solid AccentColor", outlineOffset: "3px", borderRadius: "3px" },
  ".mid-block .mid-drawing": { boxSizing: "border-box", padding: "8px", borderRadius: "6px", backgroundColor: "white" },
  ".mid-block .mid-unnamed": { color: quiet, fontSize: "14px" },
  ".mid-block .mid-source": { color: quiet, whiteSpace: "pre-wrap", overflowWrap: "anywhere" },
  ".mid-block audio": { maxWidth: "100%" },
  ".mid-block .footnotes": { paddingTop: "12px", borderTop: `1px solid ${hairline}`, fontSize: "14px", lineHeight: "22px", color: quiet },
  ".mid-block .footnotes ol": { margin: "0" },
  ".mid-block .toc > ul": { paddingInlineStart: "0" },
  ".mid-block .toc ul": { listStyle: "none" },
  ".mid-block .toc li + li": { marginTop: "0" },
  ...Object.fromEntries(Object.entries(colors).map(([selector, look]) => [`.mid-block ${selector}`, look])),

  // A file that is a table.
  ".mid-scroller": { overflowX: "auto", border: `1px solid ${hairline}`, borderRadius: "6px" },
  ".mid-rows": { minWidth: "100%" },
  ".mid-rows > div": { contentVisibility: "auto" },
  ".mid-rows table": {
    display: "table", width: "100%", maxWidth: "none", margin: "0", overflow: "visible", tableLayout: "fixed",
    borderCollapse: "separate", borderSpacing: "0", fontSize: "13px", lineHeight: "20px",
  },
  ".mid-rows th, .mid-rows td": { border: "0", borderBottom: `1px solid ${hairline}`, overflowWrap: "anywhere" },
  ".mid-rows div:last-child tr:last-child > *": { borderBottom: "0" },
} satisfies Rules);
