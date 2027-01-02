import { Compartment, type Extension, type Text } from "@codemirror/state";
import { ViewPlugin } from "@codemirror/view";
import type { ProjectWords } from "../../bridge.ts";

let library: Promise<typeof import("./support.ts")> | undefined;
/** What is there once it is loaded, so that a file opened later has it from the start. */
export let tex: typeof import("./support.ts") | undefined;

/** Everything for TeX is in a part of its own, loaded on first use. */
export function loadTex() {
  return library ??= import("./support.ts").then((module) => tex = module);
}

const loaded = new Compartment();

/** What a TeX or BibTeX file has besides its text. */
export function texLayer(kind: string, words: () => ProjectWords | undefined, doc: Text): Extension {
  const isBib = kind === "code:BibTeX";
  return [
    loaded.of(tex?.support(isBib, words, doc) ?? []),
    ViewPlugin.define((view) => {
      let gone = false;
      const now = loaded.get(view.state);
      if (Array.isArray(now) && !now.length) {
        loadTex().then((module) => {
          if (!gone) view.dispatch({ effects: loaded.reconfigure(module.support(isBib, words, view.state.doc)) });
        }, () => {});
      }
      return { destroy: () => { gone = true; } };
    }),
  ];
}
