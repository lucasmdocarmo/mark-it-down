// These plugins ship without types.
declare module "markdown-it-abbr" { export { default } from "markdown-it-plugin"; }
declare module "markdown-it-deflist" { export { default } from "markdown-it-plugin"; }
declare module "markdown-it-emoji" { export { default as full } from "markdown-it-plugin"; }
declare module "markdown-it-footnote" { export { default } from "markdown-it-plugin"; }
declare module "markdown-it-ins" { export { default } from "markdown-it-plugin"; }
declare module "markdown-it-mark" { export { default } from "markdown-it-plugin"; }
declare module "markdown-it-sub" { export { default } from "markdown-it-plugin"; }
declare module "markdown-it-sup" { export { default } from "markdown-it-plugin"; }
declare module "markdown-it-plugin" {
  import type { MarkdownIt } from "markdown-it";
  export default function plugin(md: MarkdownIt, options?: object): void;
}
declare module "markdown-it-emoji/lib/data/full.mjs" {
  const emoji: Record<string, string>;
  export default emoji;
}
