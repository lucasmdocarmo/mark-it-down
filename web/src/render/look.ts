/** The look of formulas, drawings and the buttons on code. Everything else belongs to Preview's own theme. */
const css = `
.mid-math { display: inline-flex; max-width: 100%; overflow: auto hidden; }
.mid-math-display {
  display: block; overflow: auto hidden; margin: 1em 0; padding: 2px 0; text-align: center; contain: paint;
}
/* Wider than its box, a centred formula would begin where nobody can scroll to. */
.mid-math-display > .katex-display { display: block; width: max-content; min-width: 100%; margin: 0; }
.mid-math-display .katex, .mid-math .katex { font-size: 1.15em; }

.mid-diagram { min-height: 2em; margin: 1em 0; overflow: auto hidden; contain: paint; }
.mid-diagram > svg { display: block; max-width: 100%; height: auto; margin: 0 auto; overflow: hidden; }

.mid-problem { margin: 0 0 6px; color: color-mix(in srgb, CanvasText 65%, var(--page)); font: 12px system-ui; }
span.mid-problem { margin: 0 0 0 6px; }

.mid-code { position: relative; }
/* Its own ground, so that a long line of code doesn't show between the buttons. */
.mid-code-buttons {
  position: absolute; top: 0; right: 0; display: flex; gap: 4px; padding: 4px; border-radius: 5px; background: var(--page);
  opacity: 0; -webkit-user-select: none;
}
.mid-code:hover > .mid-code-buttons, .mid-code-buttons:focus-within { opacity: 1; }
.mid-code-buttons > button {
  padding: 2px 8px; border: 1px solid color-mix(in srgb, CanvasText 18%, var(--page)); border-radius: 5px;
  background: var(--page); color: CanvasText; font: 11px system-ui;
}
.mid-code-buttons > button[aria-pressed="true"] { border-color: AccentColor; }
.mid-code > pre { overflow-x: auto; }
.mid-code > pre.mid-wrapped, .mid-code > pre.mid-wrapped > code { white-space: pre-wrap; overflow-wrap: anywhere; }
`;

let added = false;

/** Called by each part before it first puts something into the page. */
export function addLook(): void {
  if (added) return;
  added = true;
  const sheet = new CSSStyleSheet();
  sheet.replaceSync(css);
  document.adoptedStyleSheets.push(sheet);
}
