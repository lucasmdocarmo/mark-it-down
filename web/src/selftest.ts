// The parts of the page that the self-test suites call one by one. The page itself never loads this file: a suite
// imports it, which no document can do, since none can run anything.
export { addCodeButtons, codeButtons } from "./render/code-buttons.ts";
export { highlight, languagesReady } from "./render/code.ts";
export { collectContext } from "./render/context.ts";
export { diagramFor, isDiagram } from "./render/diagrams/index.ts";
export { cancelDiagram, documentOpened, showDiagram } from "./render/diagrams/show.ts";
export { cleanDrawing } from "./render/diagrams/svg.ts";
export { renderBlock } from "./render/markdown.ts";
export { drawMath, mathFragment } from "./render/math.ts";
export { sanitize } from "./render/sanitize.ts";
export { pictureOf } from "./render/svg.ts";
