import { StateEffect } from "@codemirror/state";
import { EditorView, ViewPlugin } from "@codemirror/view";
import type { Block, Plan } from "./blocks.ts";
import { listen } from "./events.ts";
import { host } from "./host.ts";
import { addressOf } from "./hover.ts";

/** Leads to a place in the shown document that a link of another one named, as soon as the document has been read. */
export const goTo = StateEffect.define<string>();

/**
 * The one place for clicks on links. None of them ever takes the page somewhere else: `#anchors` scroll, and all others
 * go to the app as they are written, which decides what they mean.
 */
export function followLinks(planOf: (view: EditorView) => Plan | null) {
  const follow = (link: Element, { isTrusted }: Event, view: EditorView) => {
    const address = addressOf(link), plan = planOf(view), file = view.state.facet(host);
    if (address.startsWith("#")) {
      if (plan) jump(view, plan, address.slice(1));
    } else if (address && file && isTrusted) {
      // Only the owner can send anything out of the page, never a script.
      file.post({ type: "link", id: file.id, href: address });
    }
  };
  const click = (event: MouseEvent, view: EditorView) => {
    const target = event.target as Element, link = target.closest?.("a");
    if (!link) return;
    event.preventDefault();
    // The end of a selection isn't a click, and a player or button in a link has its own.
    if (event.type !== "click" || event.button !== 0 || !view.dom.ownerDocument.getSelection()?.isCollapsed) return;
    if (!target.closest("button, video, audio")) follow(link, event, view);
  };
  const arrive = ViewPlugin.define((view) => {
    let goal = "", timer = 0;
    return {
      update({ transactions }) {
        for (const { effects } of transactions) for (const effect of effects) if (effect.is(goTo)) goal = effect.value;
        if (!goal || !planOf(view)) return;
        const fragment = goal;
        goal = "";
        // The view can't scroll during an update.
        timer = setTimeout(() => jump(view, planOf(view)!, fragment));
      },
      destroy: () => clearTimeout(timer),
    };
  });
  return [arrive, listen({
    click,
    auxclick: click,
    // One with an `href` turns this key into a click by itself.
    keydown(event, view) {
      const link = event.target as Element;
      if (event.key === "Enter" && !event.metaKey && link.matches?.("a:not([href])")) follow(link, event, view);
    },
  })];
}

const prefix = "user-content-";

/** Scrolls to the heading, note or named place, whether or not it is drawn. Does nothing if there is none. */
function jump(view: EditorView, plan: Plan, fragment: string) {
  let id = fragment.startsWith(prefix) ? fragment.slice(prefix.length) : fragment;
  try {
    id = decodeURIComponent(id);
  } catch {
    // Then it is meant as it is written.
  }
  const target = id && find(plan, view, id);
  if (!target) return;
  view.dispatch({ effects: EditorView.scrollIntoView(target.position, { y: "start", yMargin: 8 }) });
  view.requestMeasure({
    read: () => {
      const name = CSS.escape(prefix + id);
      const drawn = [...view.contentDOM.querySelectorAll(`.mid-block :is([id="${name}"], [name="${name}"])`)]
        .find((element) => target.block.start === view.posAtDOM(element.closest(".mid-block")!));
      return drawn ?? null;
    },
    write: (element) => {
      if (!element) return;
      for (let outer = element.closest("details"); outer; outer = outer.parentElement!.closest("details")) outer.open = true;
      view.scrollDOM.scrollTop += element.getBoundingClientRect().top - view.scrollDOM.getBoundingClientRect().top - 8;
    },
  });
}

function find({ blocks, context }: Plan, view: EditorView, id: string): { block: Block; position: number } | null {
  const at = (position: number) => {
    const block = blocks.find(({ from, to }) => position >= from && position <= to);
    return block ? { block, position } : null;
  };
  const inSource = (pattern: RegExp, filter: (block: Block) => boolean) => {
    for (const block of blocks) {
      const found = filter(block) ? pattern.exec(block.body.source) : null;
      if (found) return { block, position: block.from + found.index };
    }
    return null;
  };

  const heading = context.headings.find(({ slug }) => slug === id);
  if (heading && heading.line < view.state.doc.lines) return at(view.state.doc.line(heading.line + 1).from);

  const [, back, number] = /^fn(ref)?(\d+)(?::\d+)?$/.exec(id) ?? [];
  const label = number && [...context.footnotes.keys()][Number(number) - 1];
  if (label) {
    // One written in place, `^[like this]`, is shown under the text it is in.
    if (label.startsWith("^")) return inSource(new RegExp(literally(`^[${label.slice(1)}]`)), () => true);
    const mark = literally(`[^${label}]`);
    return back ? inSource(new RegExp(`${mark}(?!:)`), ({ kind }) => kind !== "code")
      : inSource(new RegExp(`^[ >]*${mark}:`, "m"), ({ kind }) => kind !== "code");
  }
  const isPlace = new RegExp(`<[a-z][^>]*\\s(?:id|name)\\s*=\\s*["']?${literally(id)}["'\\s>]`, "i");
  return inSource(isPlace, ({ as, kind }) => as === "widget" && kind !== "code");
}

const literally = (text: string) => text.replace(/[\\^$.*+?()[\]{}|]/g, "\\$&");
