import { frontMatter } from "../../render/markdown.ts";

export interface Rows {
  rows: string[][];
  /** With those that are not in `rows`. */
  total: number;
  columns: number;
}

/** The first `limit` rows of comma or tab separated text. Quoted cells may hold separators, line ends and `""`. */
export function readRows(text: string, separator: string, limit: number): Rows {
  const rows: string[][] = [];
  let total = 0, columns = 0, at = 0;
  while (at < text.length) {
    const row: string[] = [];
    for (;;) {
      let cell = "";
      if (text[at] === '"') {
        for (at++; at < text.length; at++) {
          const end = text.indexOf('"', at);
          cell += text.slice(at, end < 0 ? text.length : end);
          at = end < 0 ? text.length : end + 1;
          if (text[at] !== '"') break;
          cell += '"';
        }
      }
      let end = at;
      while (end < text.length && text[end] !== separator && text[end] !== "\n") end++;
      row.push(cell + text.slice(at, end));
      at = end + 1;
      if (text[end] !== separator) break;
    }
    if (row.length === 1 && !row[0].trim()) continue;
    total++;
    columns = Math.max(columns, row.length);
    if (rows.length < limit) rows.push(row);
  }
  return { rows, total, columns };
}

/** The entries of a document's front matter, or null for one with more in it than names, values and lists of values. */
export function frontMatterEntries(source: string): [name: string, value: string][] | null {
  // The patterns below take quadratic time on long runs of spaces or quotes.
  if (source.length > 5_000) return null;
  const found = frontMatter(source);
  if (!found) return null;
  if (found.language === "json") {
    const entries = Object.entries(JSON.parse(found.body) as Record<string, unknown>);
    const values = entries.map(([name, value]) => [name, flat(value)] as const);
    return values.every(([, value]) => value !== null) ? (values as [string, string][]) : null;
  }
  const entry = found.language === "yaml" ? /^([^\s#:\-[{][^:]*?|"[^"]+"|'[^']+')\s*:(?:\s+(.*))?$/ : /^([\w-]+)\s*=\s*(.+)$/;
  const entries: { name: string; values: string[] }[] = [];
  for (const line of found.body.split("\n")) {
    if (!line.trim() || line.trimStart().startsWith("#")) continue;
    const item = found.language === "yaml" ? /^\s*-\s+(.*)$/.exec(line) : null;
    if (item && entries.length) {
      const value = scalar(item[1]);
      if (value === null || /^[^\s"'][^"']*:(?:\s|$)/.test(item[1])) return null;
      entries.at(-1)!.values.push(value);
      continue;
    }
    const [, name, written] = entry.exec(line) ?? [];
    if (!name) return null;
    const values = list(written ?? "");
    if (!values) return null;
    entries.push({ name: scalar(name) ?? name, values });
  }
  return entries.map(({ name, values }) => [name, values.join(", ")]);
}

function flat(value: unknown): string | null {
  if (Array.isArray(value)) return value.every((item) => typeof item !== "object") ? value.join(", ") : null;
  return typeof value === "object" && value !== null ? null : String(value ?? "");
}

function list(written: string): string[] | null {
  const text = written.trim();
  if (!text) return [];
  const inner = /^\[(.*)\](?:\s+#.*)?$/.exec(text)?.[1];
  if (inner === undefined) {
    const value = scalar(text);
    return value === null ? null : [value];
  }
  const items = inner.match(/"(?:[^"\\]|\\.)*"|'[^']*'|[^,\s"'][^,"']*/g) ?? [];
  const values = items.map((item) => scalar(item.trim()));
  return values.includes(null) ? null : (values as string[]);
}

/** Null for what isn't a plain value: text on several lines, a map, a reference. */
function scalar(written: string): string | null {
  const text = written.trim();
  const quoted = /^("(?:[^"\\]|\\.)*"|'(?:[^']|'')*')(?:\s+#.*)?$/.exec(text)?.[1];
  if (quoted?.startsWith("'")) return quoted.slice(1, -1).replaceAll("''", "'");
  if (quoted) {
    try {
      return JSON.parse(quoted) as string;
    } catch {
      return null;
    }
  }
  if (/^[|>{[&*!"'%@`]/.test(text)) return null;
  // Found by the one sign before the `#`: `\s+#` tries each place in a long run of spaces again.
  const comment = text.search(/\s#/);
  return comment < 0 ? text : text.slice(0, comment).trimEnd();
}
