import { Facet } from "@codemirror/state";
import type { PageMessage } from "../../bridge.ts";

/** What Preview has to know to ask the app for something: which file it shows, and how to say it. */
export interface Host {
  readonly id: string;
  readonly post: (message: PageMessage) => void;
}

export const host = Facet.define<Host, Host | null>({ combine: ([first]) => first ?? null });
