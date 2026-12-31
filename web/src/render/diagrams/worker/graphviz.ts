import { instance } from "@viz-js/viz";

/** Characters. */
const longestSource = 50_000;
/** A few characters can stand for thousands of lines, `{a b c} -> {d e f}`, so these are counted before the layout. */
const most = { nodes: 300, edges: 500 };
/** For all engines but `dot`: the slowest two, `circo` and `fdp`, need up to 2 s for as many. */
const mostElsewhere = { nodes: 150, edges: 200 };
/** Settings that only make Graphviz work longer. Refused here, so that nobody waits until the worker is ended. */
const slower = ["maxiter", "mclimit", "nslimit", "nslimit1", "searchsize"];

const viz = instance();

export async function draw(source: string, dark: boolean): Promise<string> {
  const graphviz = await viz;
  if (source.length > longestSource) throw new Error(tooLarge);
  // Reads the graph and places nothing, unless the source chooses another engine.
  const read = graphviz.render(source.replaceAll("layout", "layout_"), { format: "json0", engine: "nop2" });
  if (read.status === "failure") throw mistake(read.errors);
  const graph = JSON.parse(read.output);
  const nodes = (graph.objects?.length ?? 0) - (graph._subgraph_cnt ?? 0);
  // The second is there if the source wrote the name in parts, `"lay" + "out"`.
  const limit = /^(?:dot)?$/.test(graph.layout_ ?? graph.layout ?? "") ? most : mostElsewhere;
  if (nodes > limit.nodes || (graph.edges?.length ?? 0) > limit.edges) throw new Error(tooLarge);
  const setting = slower.find((name) => name in graph);
  if (setting) throw new Error(`"${setting}" can't be used here.`);

  // On a dark page a graph with colours of its own would get light text on them. It gets a white sheet instead.
  const ownColors = /color/i.test(source);
  const ink = dark && !ownColors ? "#e6e6e6" : "#1d1d1f";
  const paint = { color: ink, fontcolor: ink, fontname: "Helvetica" };
  const drawing = graphviz.render(source, {
    format: "svg_inline",
    graphAttributes: { bgcolor: dark && ownColors ? "white" : "transparent", fontcolor: ink, fontname: "Helvetica", pad: 0.1 },
    nodeAttributes: paint,
    edgeAttributes: paint,
  });
  if (drawing.status === "failure") throw mistake(drawing.errors);
  // The only styles that Graphviz writes. The colours in them are checked with all others.
  return drawing.output.replace(
    /style="stop-color:([^;"]*);stop-opacity:([^;"]*);"/g, 'stop-color="$1" stop-opacity="$2"');
}

const tooLarge = "This diagram is too large to be drawn.";

function mistake(errors: { message: string; level?: string }[]): Error {
  const first = errors.find(({ level }) => level === "error") ?? errors[0];
  return new Error(first ? sentence(first.message) : "Graphviz can't read this diagram.");
}

const sentence = (text: string) => text[0].toUpperCase() + text.slice(1);
