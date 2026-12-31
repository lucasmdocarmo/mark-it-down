// What the addresses in a document mean to the page. It only sorts them: which file may be read, and where a link leads,
// the app decides (Web/FileAccess.swift, Web/LinkTarget.swift).

export type Address =
  /** `mayLoad` is false for what is neither encrypted nor free of a name and password. */
  | { place: "web"; url: string; mayLoad: boolean }
  | { place: "disk"; path: string }
  /** In the document itself: `data:`. */
  | { place: "document"; url: string }
  | { place: "none" };

/** Leaves out what would be read differently somewhere else. */
export function readAddress(written: string): Address {
  const address = written.trim();
  if (!address || /[\0-\x1f\x7f]/.test(address)) return { place: "none" };
  if (/^(?:https?:)?\/\//i.test(address)) {
    const url = URL.parse(address, "https://document.invalid/");
    if (!url) return { place: "none" };
    return { place: "web", url: url.href, mayLoad: url.protocol === "https:" && !url.username && !url.password };
  }
  if (/^data:/i.test(address)) return { place: "document", url: address };
  return /^[a-z][a-z\d+.-]*:/i.test(address) ? { place: "none" } : { place: "disk", path: address };
}

/**
 * Where the app serves the file. With less encoding, WebKit would drop a "../" at the start. `stamp` says which state of
 * the file is meant, because WebKit doesn't ask again for a picture it has already shown under the same address.
 */
export function fileAddress(id: string, path: string, stamp = ""): string {
  return `mid-file://${id}${stamp && `,${stamp}`}/${encodeURIComponent(path.toWellFormed())}`;
}

/** Where the app serves a picture from the web. */
export function webAddress(url: string): string {
  return `mid-web://picture/${encodeURIComponent(url)}`;
}

export type Kind = "picture" | "drawing" | "video" | "audio";

export function kindByName(address: string): Kind {
  const ending = /\.([a-z\d]+)$/i.exec(address.split(/[?#]/)[0])?.[1].toLowerCase() ?? "";
  if (/^svgz?$/.test(ending)) return "drawing";
  if (/^(?:mp4|m4v|mov|webm)$/.test(ending)) return "video";
  return /^(?:mp3|m4a|wav|flac)$/.test(ending) ? "audio" : "picture";
}

/** One address of a `srcset`, for a place `width` wide. */
export function chooseSource(srcset: string, width: number, density: number): { address: string; density: number } | null {
  const candidates = [...srcset.matchAll(/([^\s,](?:\S*[^\s,])?)(?:\s+([\d.]+)([wx]))?\s*(?:,|$)/g)]
    .map(([, address, number, unit]) => ({ address, density: number ? Number(number) / (unit === "w" ? width : 1) : 1 }))
    .sort((a, b) => a.density - b.density);
  return (candidates.find((each) => each.density >= density) ?? candidates.at(-1)) ?? null;
}

/** An address for the reader's eyes. Letters that look like others show in a web address as what they are. */
export function readable(address: string): string {
  let text = address.replace(/^#user-content-/, "#");
  const read = readAddress(text);
  if (read.place === "web") {
    text = read.url;
  } else {
    try {
      text = decodeURIComponent(text);
    } catch {
      // Then it is meant as it is written.
    }
  }
  // Those that can't be seen, or that turn the direction of what follows.
  text = text.replace(/[\0-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069]/g, "\ufffd");
  return text.length > 500 ? `${text.slice(0, 500)}…` : text;
}
