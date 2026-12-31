import * as vega from "vega";
import { View, expressionFunction, parse, transforms, type Loader, type LoggerInterface } from "vega";
import { expressionInterpreter } from "vega-interpreter";
import { compile, type TopLevelSpec } from "vega-lite";

/** Characters. */
const longestSource = 200_000;
/** Rows that a chart may make up itself, and steps on a scale: a few characters could ask for a billion. */
const mostRows = 10_000;
const mostSteps = 1000;

const refuse = async (): Promise<never> => {
  throw new Error("MarkITDown loads nothing for charts.");
};
const loader = { load: refuse, sanitize: refuse, http: refuse, file: refuse } as unknown as Loader;

expressionFunction("sequence", (...numbers: number[]) => {
  const [start, stop, step] = numbers.length < 2 ? [0, numbers[0], 1] : [...numbers, 1];
  const length = Math.max(0, Math.ceil((stop - start) / step));
  if (!(length <= mostRows)) throw new Error(tooLarge);
  return Array.from({ length }, (_, i) => start + i * step);
});
expressionFunction("pad", (text: unknown, length: number, character = " ", align = "right") => {
  if (!(length <= mostRows)) throw new Error(tooLarge);
  const missing = String(character)[0]?.repeat(Math.max(0, length - String(text).length)) ?? "";
  const half = missing.length >> 1;
  return align === "left" ? missing + text
    : align === "center" ? missing.slice(0, half) + text + missing.slice(half) : text + missing;
});

interface Bins { start: number; stop: number; step: number }
// How many bins there are is known only once their data has been worked out.
const binning = (transforms as unknown as { bin: { prototype: { _bins(options: unknown): Bins } } }).bin.prototype;
const makeBins = binning._bins;
binning._bins = function (options) {
  const bins = makeBins.call(this, options);
  if (!((bins.stop - bins.start) / bins.step <= mostSteps)) throw new Error(tooLarge);
  return bins;
};

interface Text { limit?: number }
// Not in Vega's types.
const { font, textMetrics } = vega as unknown as {
  font(item: Text): string;
  textMetrics: { width(item: Text, text: unknown): number };
};
// Vega measures text with a canvas of the page, and there is none here. It would guess, much too wide.
const pen = new OffscreenCanvas(1, 1).getContext("2d")!;
textMetrics.width = (item, text) => {
  pen.font = font(item);
  const { width } = pen.measureText(String(text ?? ""));
  return item.limit! > 0 ? Math.min(width, item.limit!) : width;
};

export async function draw(source: string, dark: boolean): Promise<string> {
  if (source.length > longestSource) throw new Error(tooLarge);
  const spec = JSON.parse(source);
  if (typeof spec !== "object" || spec === null) throw new Error("A chart is an object: { … }.");
  check(spec);
  // There is no box to measure yet; the drawing is scaled down to its place.
  if (spec.width === "container") spec.width = 600;
  if (spec.height === "container") spec.height = 300;

  const ownBackground = spec.background ?? spec.config?.background;
  // Vega-Lite builds expressions as text. The interpreter reads them, so that nothing is ever run as code.
  const { spec: chart } = compile(spec as TopLevelSpec, { config: look(dark && !ownBackground), logger: quiet() });
  // Vega goes on after a mistake, with half a chart or until it trips over what is missing.
  const mistakes: unknown[] = [];
  const view = new View(parse(chart, undefined, { ast: true }), {
    expr: expressionInterpreter, loader, logger: quiet((mistake) => mistakes.push(mistake)), renderer: "none",
  });
  try {
    const svg = await view.toSVG().catch((error) => { mistakes.push(error); });
    if (mistakes.length) throw mistakes[0];
    return svg!;
  } finally {
    view.finalize();
  }
}

const tooLarge = "This chart is too large to be drawn.";

function quiet(error: (mistake: unknown) => void = () => {}): LoggerInterface {
  const logger: LoggerInterface = {
    level: ((level?: number) => level === undefined ? 0 : logger) as LoggerInterface["level"],
    error: (mistake) => (error(mistake), logger),
    warn: () => logger, info: () => logger, debug: () => logger,
  };
  return logger;
}

/** Refuses data from elsewhere, which would only show as an empty chart, and numbers that would never end. */
function check(part: unknown, name = ""): void {
  if (typeof part !== "object" || part === null) return;
  const values = part as Record<string, unknown>;
  if (name === "data" && "url" in values) throw new Error("This chart's data is in another file, which is not loaded.");
  if ("stop" in values) {
    const { start = 0, stop, step = 1 } = values;
    if (!(Math.abs((Number(stop) - Number(start)) / Number(step)) <= mostRows)) throw new Error(tooLarge);
  }
  // A net of lines over the globe, in degrees.
  if (name === "graticule") {
    const steps = [values.step, values.stepMinor, values.stepMajor, values.precision].flat();
    if (steps.some((step) => step !== undefined && !(Number(step) >= 1))) throw new Error(tooLarge);
  }
  for (const [key, value] of Object.entries(values)) {
    // The rows themselves say nothing about how the chart is made.
    if (name === "data" && key === "values") continue;
    if (/^(?:maxbins|steps|tickCount|count)$/i.test(key) && Number(value) > mostSteps) throw new Error(tooLarge);
    check(value, key);
  }
}

function look(dark: boolean) {
  const ink = dark ? "#e6e6e6" : "#1d1d1f";
  const line = dark ? "#48484a" : "#d9d9de";
  const labels = { labelColor: ink, titleColor: ink };
  return {
    background: "transparent",
    font: "system-ui, sans-serif",
    title: { color: ink, subtitleColor: ink },
    style: { "guide-label": { fill: ink }, "guide-title": { fill: ink } },
    axis: { ...labels, domainColor: line, gridColor: line, tickColor: line },
    header: labels,
    legend: labels,
    text: { color: ink },
    rule: { color: ink },
    view: { stroke: line },
  };
}
