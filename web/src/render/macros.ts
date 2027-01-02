/**
 * Macros that formulas share: where a Markdown document says them, and what of them one formula gets. Everything here
 * reads text that nobody has checked.
 */

/** What one document can share. */
const most = 200;
const longestBody = 500;
/** Characters and tokens that the macros of one formula may copy, once they put an argument in more than once. */
const budget = 100_000;

export const definesMacros = /\\(?:[gex]?def|let|futurelet|newcommand|renewcommand|providecommand)(?![a-zA-Z])/;
export const usesChemistry = /\\(?:ce|pu)(?![a-zA-Z])/;

const macroName = /^\\(?:[a-zA-Z@]+|[^a-zA-Z@\s])$/;
/** Every command in a text. `\\` is one, so that the letter behind it is not taken for another. */
const commands = /\\(?:[a-zA-Z@]+|[^])/g;

/** Takes a definition into `macros`, if it is one that can be shared. */
export function share(macros: Record<string, string>, name: string, body: string, keep = false): void {
  if (!macroName.test(name) || body.length > longestBody || definesMacros.test(body)) return;
  const known = Object.hasOwn(macros, name);
  if (known ? keep : Object.keys(macros).length >= most) return;
  macros[name] = body;
}

const quoted = /"(?:[^"\\\n]|\\.)*"|'(?:[^'\n]|'')*'/.source;

function scalar(text: string): string {
  if (text.startsWith('"')) return text.slice(1, -1).replace(/\\(["\\])/g, "$1");
  if (text.startsWith("'")) return text.slice(1, -1).replaceAll("''", "'");
  return text.trim();
}

/**
 * `macros:` of YAML front matter, as `{"\\R": "\\mathbb{R}"}` or as one indented line for each. No other part of YAML
 * is known, and what doesn't look like this is passed over.
 */
export function frontMatterMacros(yaml: string, macros: Record<string, string>): void {
  const start = /^macros:[ \t]*/m.exec(yaml);
  if (!start) return;
  const rest = yaml.slice(start.index + start[0].length);
  if (rest.startsWith("{")) {
    const entry = new RegExp(`\\s*(${quoted}|[^\\s:,{}"']+)\\s*:\\s*(${quoted}|[^,{}\\n"']*)\\s*(?:,|(?=\\}))`, "y");
    entry.lastIndex = 1;
    for (let found; (found = entry.exec(rest));) share(macros, scalar(found[1]), scalar(found[2]));
    return;
  }
  const lines = rest.split("\n");
  if (!/^(?:#.*)?$/.test(lines[0])) return;
  const entry = new RegExp(`^[ \\t]+(${quoted}|[^\\s:"'#][^\\s:]*)[ \\t]*:[ \\t]+(?:(${quoted})|(.*?))[ \\t]*(?:[ \\t]#.*)?$`);
  for (const line of lines.slice(1)) {
    if (/^\s*(?:#.*)?$/.test(line)) continue;
    if (!/^[ \t]/.test(line)) break;
    // No macro is this long, and the pattern would take the square of a long run of spaces.
    if (line.length > 1200) continue;
    const found = entry.exec(line);
    if (found) share(macros, scalar(found[1]), scalar(found[2] ?? found[3]));
  }
}

const definition = /\\(new|renew|provide)command(?![a-zA-Z])\*?\s*(?:\{\s*(\\[a-zA-Z@]+)\s*\}|(\\[a-zA-Z@]+))\s*/g;

/** The `{…}` that starts at `from`, without its braces, unless it is longer than a shared body may be. */
function group(text: string, from: number): string | null {
  if (text[from] !== "{") return null;
  for (let at = from, depth = 0; at < text.length && at - from <= longestBody + 1; at++) {
    if (text[at] === "\\") at++;
    else if (text[at] === "{") depth++;
    else if (text[at] === "}" && --depth === 0) return text.slice(from + 1, at);
  }
  return null;
}

/** The `\newcommand`s of one formula. One with a default for an argument stays the formula's own. */
export function formulaMacros(source: string, macros: Record<string, string>): void {
  for (const found of source.matchAll(definition)) {
    const [all, kind, braced, bare] = found;
    let at = found.index + all.length;
    const count = /^\[\s*([1-9])\s*\]\s*/.exec(source.slice(at, at + 20));
    at += count?.[0].length ?? 0;
    let body = group(source, at);
    if (body === null) continue;
    // KaTeX counts the arguments by what the body uses. One that it leaves out is taken and dropped.
    for (let n = argumentsOf(body) + 1; n <= Number(count?.[1] ?? 0); n++) body += `\\@firstoftwo{}{#${n}}`;
    share(macros, braced ?? bare, body, kind === "provide");
  }
}

function argumentsOf(body: string): number {
  const plain = body.replaceAll("##", "");
  let count = 0;
  while (plain.includes(`#${count + 1}`)) count++;
  return count;
}

/** Those of `macros` that `source` names, and those that they name. */
export function usedMacros(source: string, macros: Record<string, string>): Record<string, string> {
  const used: Record<string, string> = {};
  const texts = [source];
  for (const text of texts) {
    for (const [name] of text.matchAll(commands)) {
      if (!Object.hasOwn(macros, name) || Object.hasOwn(used, name)) continue;
      used[name] = macros[name];
      texts.push(macros[name]);
    }
  }
  return used;
}

interface Token { text: string }
interface Expander {
  future(): Token;
  consumeArgs(count: number): Token[][];
  pushTokens(tokens: Token[]): void;
}

/**
 * A macro that puts an argument in more than once. KaTeX limits how often macros are replaced, not how much that
 * makes, and these can double it each time. So each use is counted, and the arguments are put back for KaTeX.
 */
function counted(body: string, uses: number[], spent: { left: number }) {
  return (context: Expander) => {
    const args = context.consumeArgs(uses.length);
    spent.left -= args.reduce((sum, arg, i) => sum + arg.length * uses[i], body.length);
    if (spent.left < 0) throw new Error("macros repeat too much");
    const Token = context.future().constructor as new (text: string) => Token;
    // Last first: KaTeX reads from the end of what is pushed, and gives each argument that way round.
    for (const arg of args.reverse()) context.pushTokens([new Token("}"), ...arg, new Token("{")]);
    return body;
  };
}

/**
 * How often macros may be replaced. A document's own macro can be nearly as long as the formula, and each use puts
 * all of it in, so the two are limited together.
 */
function expansions(source: string): number {
  return definesMacros.test(source) ? Math.min(1000, Math.max(20, Math.floor(100_000 / source.length))) : 1000;
}

/** What KaTeX is given for one formula: the shared macros it needs, and how often it may replace any. */
export function prepare(source: string, shared: Record<string, string>) {
  // A macro that defines others would get past `expansions`.
  const own = Object.entries(usedMacros(source, shared))
    .filter(([, body]) => body.length <= 1000 && !definesMacros.test(body));
  // `\newcommand` refuses a name that is there already. The formula that says it keeps its own.
  const redefined = new Set([...source.matchAll(definition)].filter(([, kind]) => kind === "new")
    .map(([, , braced, bare]) => braced ?? bare));
  const spent = { left: budget };
  const macros = Object.fromEntries(own.filter(([name]) => !redefined.has(name)).map(([name, body]) => {
    const uses = Array.from({ length: argumentsOf(body) }, (_, i) => body.replaceAll("##", "").split(`#${i + 1}`).length - 1);
    return [name, uses.some((n) => n > 1) ? counted(body, uses, spent) : body];
  }));
  const longest = own.reduce((length, [, body]) => Math.max(length, body.length), 0);
  const maxExpand = Math.min(expansions(source), longest ? Math.max(20, Math.floor(100_000 / longest)) : 1000);
  return { macros, maxExpand, overspent: () => spent.left < 0 };
}

/** A formula as it is written in Markdown. */
export function withDollars(source: string, display: boolean): string {
  const formula = source.trim();
  if (!display) return `$${formula}$`;
  return formula.includes("\n") ? `$$\n${formula}\n$$` : `$$${formula}$$`;
}
