import { type ChangeDesc, type Extension, MapMode } from "@codemirror/state";
import { EditorView, ViewPlugin } from "@codemirror/view";
import { pictureOf } from "../../render/svg.ts";
import { chooseSource, fileAddress, type Kind, kindByName, readable, readAddress, webAddress } from "./addresses.ts";
import { type Host, host } from "./host.ts";
import { zoomable } from "./zoom.ts";

declare global {
  interface Window {
    /** Set by the app before the page runs. The page's policy says the same, so this only explains why nothing shows. */
    readonly loadsWebMedia?: boolean;
    /** Set by self-tests only, which must not fill the memory to see what then happens. */
    readonly mostPixels?: number;
  }
}

/** How far outside the view something is loaded, and from how many files at once. */
const margin = "800px 0px", filesAtOnce = 6;
/** Milliseconds. One that takes longer, on a disk far away, no longer keeps others from starting. */
const longestTurn = 10_000;
/** Pixels of all pictures near the view together. Drawn, each takes four bytes, however small it is shown. */
const mostPixels = () => window.mostPixels ?? 250_000_000;
/** In bytes. */
const longestDrawing = 5_000_000, longestPicture = 200_000_000;

// MARK: What a box of Preview holds

interface Part {
  /** Gives back all it has. It is not used again. */
  release(): void;
}
const parts = new WeakMap<HTMLElement, Part[]>();

/** Has `part` released together with what is drawn in `box`. */
export function keep(box: HTMLElement, part: Part) {
  const all = parts.get(box);
  if (all) all.push(part);
  else parts.set(box, [part]);
}

/** To be called when what is in `box` goes out of the page, or is drawn anew. */
export function release(box: HTMLElement) {
  for (const part of parts.get(box) ?? []) part.release();
  parts.delete(box);
}

/** Loads the pictures, video and sound in `box` once they come near the view. */
export function showMedia(box: HTMLElement, view: EditorView) {
  const file = view.state.facet(host);
  if (!file) return;
  for (const element of box.querySelectorAll<HTMLElement>("img, video, audio")) {
    const goingOn = [...playing].find((media) => media.comesBack(element, file));
    keep(box, goingOn ?? new Media(element, file, view));
  }
}

/** Looks at the files again, now that the app allows more of them or the disk has changed. */
export function retryMedia(): boolean {
  // A copy, because each may put something new in the page, which would then be tried, too, and so on for ever.
  for (const media of [...shown.values()]) void media.check();
  return true;
}

// MARK: One picture, video or sound

/** By the element that stands for each in the page. */
const shown = new Map<Element, Media>();
const observers = new WeakMap<EditorView, IntersectionObserver>();

function observerOf(view: EditorView): IntersectionObserver {
  let observer = observers.get(view);
  if (!observer) {
    observer = new IntersectionObserver((entries) => {
      for (const { target, isIntersecting } of entries) shown.get(target)?.moved(isIntersecting);
    }, { root: view.scrollDOM, rootMargin: margin });
    observers.set(view, observer);
  }
  return observer;
}

/** Why something doesn't show, and what its button does. */
interface Problem {
  reason: string;
  address: string;
  button?: "Show" | "Open" | "Open in Browser";
  /** Of a picture that only others keep from being shown. */
  size?: [width: number, height: number];
}

interface Found {
  kind: Kind;
  url: string;
}

/** The size of what a file has shown once. Drawn again, it takes the same place before it is loaded. */
const sizes = new WeakMap<Host, Map<string, [width: number, height: number]>>();
/** How far a video or sound had been played when it went out of the page. */
const times = new WeakMap<Host, Map<string, number>>();

let pixels = 0;
/** Pictures for which there was no room. */
const crowded = new Set<Media>();

function count(change: number) {
  pixels += change;
  if (change < 0 && crowded.size) queueMicrotask(fillRoom);
}

function fillRoom() {
  let room = mostPixels() - pixels;
  for (const media of [...crowded]) room -= media.takeRoom(room);
}

/** What is being played, in the page or parked outside the text. */
const playing = new Set<Media>();

class Media {
  /** The document's own element, without any address that would load. */
  readonly #element: HTMLElement;
  readonly #host: Host;
  readonly #view: EditorView;
  readonly #words: string;
  /** What is in the page: the element, a player in its place, or a note. */
  #current: HTMLElement;
  #state: "waiting" | "loading" | "shown" | "absent" = "waiting";
  /** Ends the loading, or the listening of what is shown. */
  #attempt = new AbortController();
  #isNear = false;
  #pixels = 0;
  /** The pixels it would take, if there was no room for it. */
  #wanted = 0;
  /** Of a picture from a `srcset`. */
  #density = 1;
  /** What the app said about each of its files. */
  readonly #seen = new Map<string, string>();
  #isStale = false;
  #isChecking = false;
  /** How the document writes it. */
  readonly #written: string;
  /** Holds the player while its block is not drawn. */
  #parking: HTMLElement | null = null;
  /** Where its block starts. Null once that is deleted. */
  #place: number | null = null;

  constructor(element: HTMLElement, file: Host, view: EditorView) {
    this.#written = element.outerHTML.slice(0, 2_000);
    this.#element = this.#current = element;
    this.#host = file;
    this.#view = view;
    if (element.hasAttribute("src")) {
      element.dataset.src = element.getAttribute("src")!;
      element.removeAttribute("src");
    }
    const words = element.classList.contains("mid-unnamed") ? null : element.getAttribute("alt") ?? element.getAttribute("title");
    this.#words = words ?? "";
    const size = this.#remembered(this.#addresses()[0]);
    if (size) holdPlace(element, ...size);
    this.#watch(element);
  }

  moved(isNear: boolean) {
    if (isNear === this.#isNear) return;
    this.#isNear = isNear;
    count(isNear ? this.#pixels : -this.#pixels);
    if (isNear) {
      if (this.#state === "waiting") void this.#load();
      else if (this.#isStale) void this.check();
      else if (this.#wanted) fillRoom();
      return;
    }
    // WebKit forgets by itself what a picture out of sight looks like, but not what a player holds.
    const player = this.#current instanceof HTMLMediaElement ? this.#current : null;
    if (this.#state === "loading" || (this.#state === "shown" && player?.paused && !player.played.length)) this.#unload();
  }

  /** Loads it anew if one of its files is no longer what it was. What stays the same doesn't even flicker. */
  async check() {
    this.#isStale = true;
    // Otherwise later: once it is near, or loaded.
    if (!this.#isNear || this.#isChecking || (this.#state !== "shown" && this.#state !== "absent")) return;
    // Nobody wants to be interrupted while listening.
    if (this.#current instanceof HTMLMediaElement && this.#current.played.length) return;
    const { signal } = this.#attempt;
    this.#isChecking = true;
    try {
      while (this.#isStale) {
        this.#isStale = false;
        for (const [path, seen] of [...this.#seen]) {
          const now = await inTurn(() => this.#ask(path, signal), signal);
          if (now.seen !== seen) return this.#again();
        }
      }
    } catch {
      // It went away, or is being loaded anew already.
    } finally {
      this.#isChecking = false;
    }
  }

  /** How much of the room it takes. */
  takeRoom(room: number): number {
    const wanted = this.#wanted;
    if (!this.#isNear || wanted > room) return 0;
    this.#again();
    return wanted;
  }

  /** Someone who reads on goes on listening. */
  release() {
    const player = this.#current;
    if (player instanceof HTMLMediaElement && playing.has(this) && !player.muted && this.#view.state.facet(host) === this.#host) {
      this.#parking = document.createElement("div");
      this.#parking.hidden = true;
      this.#parking.append(player);
      this.#view.dom.append(this.#parking);
    } else {
      this.#end();
    }
  }

  /** Whether `element` stands for what is parked here. Then the player is put in its place. */
  comesBack(element: HTMLElement, file: Host): boolean {
    if (!this.#parking || file !== this.#host || element.outerHTML.slice(0, 2_000) !== this.#written) return false;
    element.replaceWith(this.#current);
    this.#parking.remove();
    this.#parking = null;
    return true;
  }

  follow(changes: ChangeDesc) {
    if (this.#place !== null) this.#place = changes.mapPos(this.#place, 1, MapMode.TrackAfter);
  }

  /** For a player whose block is drawn without it, so it is no longer in the document. */
  endIfGone({ from, to }: { from: number; to: number }) {
    if (this.#parking && (this.#place === null || (this.#place >= from && this.#place <= to))) this.#end();
  }

  endIfParked() {
    if (this.#parking) this.#end();
  }

  #end() {
    this.#unload();
    observerOf(this.#view).unobserve(this.#current);
    shown.delete(this.#current);
    this.#parking?.remove();
    this.#parking = null;
  }

  /** Back to the document's element, with nothing loaded. */
  #unload() {
    this.#attempt.abort();
    this.#attempt = new AbortController();
    this.#state = "waiting";
    if (this.#isNear) count(-this.#pixels);
    this.#pixels = this.#wanted = 0;
    crowded.delete(this);
    playing.delete(this);
    this.#put(this.#element);
  }

  #watch(element: HTMLElement) {
    this.#current = element;
    shown.set(element, this);
    observerOf(this.#view).observe(element);
  }

  #put(element: HTMLElement) {
    if (element === this.#current) return;
    observerOf(this.#view).unobserve(this.#current);
    shown.delete(this.#current);
    this.#current.replaceWith(element);
    this.#watch(element);
  }

  // MARK: Loading

  /** Of a picture the one that fits, of video and sound all, to be tried in order. */
  #addresses(): string[] {
    const element = this.#element, own = element.dataset.src;
    if (!(element instanceof HTMLImageElement)) {
      const sources = [...element.querySelectorAll<HTMLElement>("source")].map(({ dataset }) => dataset.src);
      return [own, ...sources].filter((address) => address !== undefined);
    }
    const width = this.#view.contentDOM.clientWidth || 760, density = devicePixelRatio;
    const before = [...element.closest("picture")?.querySelectorAll<HTMLSourceElement>("source") ?? []]
      .filter((source) => source.compareDocumentPosition(element) & Node.DOCUMENT_POSITION_FOLLOWING);
    const sources = before.filter(({ media, type }) => (!media || matchMedia(media).matches)
      && (!type || /^image\/(?:png|apng|jpeg|gif|webp|avif|heic|heif|bmp|svg\+xml)$/i.test(type)));
    const chosen = [...sources, element].map(({ dataset }) => chooseSource(dataset.srcset ?? "", width, density)).find(Boolean);
    this.#density = chosen?.density || 1;
    return [chosen?.address ?? own].filter((address) => address !== undefined);
  }

  async #load() {
    this.#state = "loading";
    this.#isStale = false;
    this.#seen.clear();
    const { signal } = this.#attempt;
    // Another picture may be meant for dark windows, or for narrow ones.
    for (const { media } of this.#element.closest("picture")?.querySelectorAll<HTMLSourceElement>("source") ?? []) {
      if (media) matchMedia(media).addEventListener("change", () => this.#again(), { signal });
    }
    let first: Problem | null = null;
    for (const address of this.#addresses()) {
      const problem = await this.#show(address, signal).catch((): Problem => ({ reason: "Can’t be shown", address }));
      if (signal.aborted) return;
      if (!problem) {
        this.#state = "shown";
        if (this.#isStale) void this.check();
        return;
      }
      first ??= problem;
    }
    this.#state = "absent";
    const note = this.#note(first ?? { reason: "Can’t be shown", address: "" });
    if (first?.size) {
      const [width, height] = first.size, element = this.#element;
      this.#wanted = width * height;
      crowded.add(this);
      // Room may have come free since it was turned away. Nobody would tell it.
      queueMicrotask(fillRoom);
      // As large as the picture. Otherwise others would come near, or go away, whenever one is shown after all.
      if (!element.hasAttribute("width") && !element.hasAttribute("height")) holdPlace(note, width / this.#density, height / this.#density);
    }
    this.#put(note);
    if (this.#isStale) void this.check();
  }

  #again() {
    this.#unload();
    if (this.#isNear) void this.#load();
  }

  /** Null when it shows. Throws when `signal` says so. */
  async #show(address: string, signal: AbortSignal): Promise<Problem | null> {
    return inTurn(async () => {
      const found = await this.#find(address, signal);
      if ("reason" in found) return found;
      const { kind, url } = found;
      if (kind === "video" || kind === "audio") return this.#play(kind, url, address, signal);
      return this.#fill(kind, url, address, signal);
    }, signal);
  }

  async #find(address: string, signal: AbortSignal): Promise<Found | Problem> {
    const read = readAddress(address);
    switch (read.place) {
      case "none": return { reason: "Can’t be shown", address };
      case "document": return { kind: "picture", url: read.url };
      case "web": return read.mayLoad && window.loadsWebMedia === true ? this.#findOnWeb(read.url, address, signal)
        : { reason: "Not loaded", address, button: buttonFor(address) };
      case "disk": return this.#findOnDisk(read.path, signal);
    }
  }

  /**
   * A picture comes through the app. WebKit alone would show whatever the site sends, and a drawing has to be looked
   * through first, whatever its address looks like.
   */
  async #findOnWeb(url: string, address: string, signal: AbortSignal): Promise<Found | Problem> {
    const problem = (reason: string): Problem => ({ reason, address, button: buttonFor(address) });
    const kind = kindByName(new URL(url).pathname);
    if (kind === "video" || kind === "audio") return { kind, url };
    try {
      const answer = await fetch(webAddress(url), { signal });
      if (answer.status === 413) return problem("Too large to show");
      if (!answer.ok) return problem("Can’t be loaded");
      if (answer.headers.get("Content-Type") !== "image/svg+xml") return this.#hold(await answer.blob(), "picture", signal);
      const drawing = pictureOf(await answer.text());
      return drawing ? this.#hold(drawing, "drawing", signal) : problem("Can’t be shown");
    } catch {
      return problem("Can’t be loaded");
    }
  }

  async #findOnDisk(path: string, signal: AbortSignal): Promise<Found | Problem> {
    const problem = (reason: string, button?: Problem["button"]): Problem => ({ reason, address: path, button });
    const { status, type, length, seen, url } = await this.#ask(path, signal);
    this.#seen.set(path, seen);
    if (status === 403) return problem("Outside this folder", "Show");
    if (status === 404) return problem("Not found");
    if (status === 415) return problem("Can’t be shown", "Open");
    if (status !== 200) return problem("Can’t be read");
    // What the file is, whatever it is called here: the app goes by its real name.
    if (type.startsWith("video/")) return { kind: "video", url };
    if (!type.startsWith("image/")) return { kind: "audio", url };
    const isDrawing = type === "image/svg+xml";
    if (length > (isDrawing ? longestDrawing : longestPicture)) return problem("Too large to show", "Open");
    if (!isDrawing) return { kind: "picture", url };
    const answer = await fetch(url, { headers: { Accept: type }, signal, cache: "no-store" });
    const drawing = answer.ok ? pictureOf(await answer.text()) : null;
    return drawing ? this.#hold(drawing, "drawing", signal) : problem("Can’t be shown", "Open");
  }

  /** What the app says about a file. `seen` is the same as long as the file is. */
  async #ask(path: string, signal: AbortSignal) {
    const { status, headers } = await fetch(fileAddress(this.#host.id, path), { method: "HEAD", signal, cache: "no-store" });
    const stamp = (headers.get("ETag") ?? "").replace(/[^\w-]/g, "");
    return {
      status, type: headers.get("Content-Type") ?? "", length: Number(headers.get("Content-Length")), seen: `${status} ${stamp}`,
      url: fileAddress(this.#host.id, path, stamp),
    };
  }

  /** Keeps the bytes for as long as they are shown. */
  #hold(bytes: Blob, kind: Kind, signal: AbortSignal): Found {
    signal.throwIfAborted();
    const url = URL.createObjectURL(bytes);
    signal.addEventListener("abort", () => URL.revokeObjectURL(url));
    return { kind, url };
  }

  /** Puts the picture at `url` in the place of the element. */
  async #fill(kind: Kind, url: string, address: string, signal: AbortSignal): Promise<Problem | null> {
    const element = this.#element, button = buttonFor(address);
    if (!(element instanceof HTMLImageElement)) return { reason: "Can’t be played", address, button };
    signal.addEventListener("abort", () => {
      element.removeAttribute("src");
      element.classList.remove("mid-loading", "mid-drawing");
    });
    element.decoding = "async";
    // Not drawn before its size is known. WebKit makes room for all of its pixels only when it draws it.
    element.classList.add("mid-loading");
    element.classList.toggle("mid-drawing", kind === "drawing");
    element.src = url;
    try {
      await event(element, "load", signal);
      const { naturalWidth: width, naturalHeight: height } = element;
      if (kind === "picture" && !this.#takes(width * height)) {
        element.removeAttribute("src");
        if (width * height > mostPixels()) return { reason: "Too large to show", address, button };
        return { reason: "Too many large pictures here", address, button, size: [width, height] };
      }
      this.#remember(address, width / this.#density, height / this.#density);
      holdPlace(element, width / this.#density, height / this.#density);
    } catch {
      return { reason: readAddress(address).place === "web" ? "Can’t be loaded" : "Can’t be shown", address, button };
    } finally {
      element.classList.remove("mid-loading");
    }
    zoomable(element, this.#words);
    return null;
  }

  /** False, and nothing is taken, if there is no room for so many more pixels. */
  #takes(more: number): boolean {
    if (pixels + more > mostPixels()) return false;
    this.#pixels += more;
    if (this.#isNear) count(more);
    return true;
  }

  async #play(kind: "video" | "audio", url: string, address: string, signal: AbortSignal): Promise<Problem | null> {
    let player: HTMLMediaElement;
    if (this.#element instanceof HTMLMediaElement) {
      player = this.#element;
    } else {
      player = document.createElement(kind);
      player.controls = true;
      const size = this.#remembered(address);
      if (size) holdPlace(player, ...size);
      for (const name of ["title", "width"]) if (this.#element.hasAttribute(name)) player.setAttribute(name, this.#element.getAttribute(name)!);
    }
    player.setAttribute("aria-label", this.#words || readable(address));
    player.preload = "metadata";
    player.muted = player.defaultMuted;
    if (player instanceof HTMLVideoElement) {
      player.playsInline = true;
      const { poster } = player.dataset;
      // It may take longer than the video, or never come.
      if (poster) void inTurn(() => this.#showPoster(player as HTMLVideoElement, poster, signal), signal).catch(() => {});
    }
    signal.addEventListener("abort", () => {
      this.#rememberTime(address, player);
      player.pause();
      player.removeAttribute("src");
      player.removeAttribute("poster");
      // Only this lets go of the file and of what is decoded.
      player.load();
    });
    player.addEventListener("play", () => {
      playing.add(this);
      if (!this.#parking) this.#place = this.#view.posAtDOM(player);
    }, { signal });
    for (const name of ["pause", "ended"]) {
      player.addEventListener(name, () => {
        playing.delete(this);
        this.endIfParked();
      }, { signal });
    }
    this.#put(player);
    player.src = url;
    try {
      await event(player, "loadedmetadata", signal);
    } catch {
      return { reason: "Can’t be played", address, button: buttonFor(address) };
    }
    const time = times.get(this.#host)?.get(address);
    if (time && time < player.duration) player.currentTime = time;
    if (player instanceof HTMLVideoElement && player.videoWidth) {
      this.#remember(address, player.videoWidth, player.videoHeight);
      holdPlace(player, player.videoWidth, player.videoHeight);
    }
    return null;
  }

  /** Looked at like any other picture before the player gets it. */
  async #showPoster(player: HTMLVideoElement, address: string, signal: AbortSignal) {
    const found = await this.#find(address, signal);
    if ("reason" in found || (found.kind !== "picture" && found.kind !== "drawing")) return;
    const picture = new Image();
    picture.src = found.url;
    await event(picture, "load", signal);
    if (found.kind === "drawing" || this.#takes(picture.naturalWidth * picture.naturalHeight)) player.poster = found.url;
  }

  // MARK: Sizes

  #remembered(address: string | undefined): [number, number] | undefined {
    return address === undefined ? undefined : sizes.get(this.#host)?.get(address);
  }

  #remember(address: string, width: number, height: number) {
    let all = sizes.get(this.#host);
    if (!all) sizes.set(this.#host, all = new Map());
    if (address.length < 1_000 && width && height) all.set(address, [width, height]);
  }

  #rememberTime(address: string, { currentTime, ended }: HTMLMediaElement) {
    let all = times.get(this.#host);
    if (!all) times.set(this.#host, all = new Map());
    if (currentTime && !ended) all.set(address, currentTime);
    else all.delete(address);
  }

  // MARK: Notes

  #note({ reason, address, button }: Problem): HTMLElement {
    const note = document.createElement("span");
    note.className = "mid-absent";
    const add = (name: string, text: string) => {
      const part = note.appendChild(document.createElement("span"));
      part.className = name;
      part.textContent = text;
      return part;
    };
    if (this.#words) add("mid-absent-words", this.#words);
    const place = readable(address.startsWith("data:") ? "" : address);
    if (place) add("mid-absent-address", place).title = place;
    add("mid-absent-reason", reason);
    if (button) {
      const element = note.appendChild(document.createElement("button"));
      element.type = "button";
      element.textContent = button;
      element.setAttribute("aria-label", `${button}: ${this.#words || place}`);
      element.addEventListener("click", ({ isTrusted }) => {
        // The app may ask the owner now, or open another program, so only the owner can set this off.
        if (!isTrusted) return;
        const { id, post } = this.#host;
        post(button === "Show" ? { type: "askAccess", id, path: address } : { type: "link", id, href: address });
      });
    }
    return note;
  }
}

/** The document's own bytes can't be opened anywhere else. */
function buttonFor(address: string): Problem["button"] {
  const { place } = readAddress(address);
  return place === "web" ? "Open in Browser" : place === "disk" ? "Open" : undefined;
}

/** Gives the element the size it has when loaded, unless the document says another. */
function holdPlace(element: HTMLElement, width: number, height: number) {
  if (!width || !height) return;
  element.style.aspectRatio = `${width} / ${height}`;
  if (!element.hasAttribute("width") && !element.hasAttribute("height")) element.style.width = `${width}px`;
}

/** Throws if it fails instead, or when `signal` aborts. */
function event(element: HTMLElement, name: string, signal: AbortSignal): Promise<void> {
  return new Promise((resolve, reject) => {
    const over = new AbortController(), options = { signal: over.signal };
    const end = (finish: () => void) => () => {
      over.abort();
      finish();
    };
    signal.addEventListener("abort", end(() => reject(signal.reason)), options);
    element.addEventListener("error", end(() => reject(new Error("not loaded"))), options);
    element.addEventListener(name, end(resolve), options);
  });
}

let free = filesAtOnce;
const waiting: (() => void)[] = [];

/** A folder of a thousand photos in one table must not ask for all of them in one go. */
async function inTurn<T>(work: () => Promise<T>, signal: AbortSignal): Promise<T> {
  if (free > 0) free--;
  else await new Promise<void>((go) => waiting.push(go));
  let isOver = false;
  const end = () => {
    if (isOver) return;
    isOver = true;
    const next = waiting.shift();
    if (next) next();
    else free++;
  };
  const timer = setTimeout(end, longestTurn);
  try {
    signal.throwIfAborted();
    return await work();
  } finally {
    clearTimeout(timer);
    end();
  }
}

// MARK: Looks

const quiet = "-apple-system-secondary-label", hairline = "color-mix(in srgb, CanvasText 16%, var(--page))";

const theme = EditorView.theme({
  ".mid-loading": { visibility: "hidden" },
  ".mid-block img[height]:not([width])": { objectFit: "contain" },
  ".mid-block audio": { width: "360px" },
  ".mid-absent": {
    display: "inline-flex", flexWrap: "wrap", alignItems: "center", gap: "2px 10px", boxSizing: "border-box", maxWidth: "100%",
    padding: "5px 10px", border: `1px solid ${hairline}`, borderRadius: "6px", color: quiet, font: "13px/20px system-ui",
    verticalAlign: "middle", textAlign: "start",
  },
  ".mid-absent > span": { minWidth: "0", overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" },
  ".mid-absent-words": { color: "CanvasText" },
  ".mid-absent button": { font: "inherit", flex: "none" },
});

/** What is played goes on while its block is scrolled away, but not once it is deleted or another file is shown. */
const players = ViewPlugin.define((view) => ({
  update({ docChanged, viewportChanged, changes }) {
    if (!playing.size || (!docChanged && !viewportChanged)) return;
    for (const media of playing) media.follow(changes);
    // By then the blocks in view are drawn, and have taken back their players.
    view.requestMeasure({ key: playing, read: () => {}, write: () => [...playing].forEach((media) => media.endIfGone(view.viewport)) });
  },
  destroy: () => [...playing].forEach((media) => media.endIfParked()),
}));

export const mediaInPreview: Extension = [theme, players];
