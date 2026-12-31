import { addCodeButtons } from "./code-buttons.ts";
import { addLook } from "./look.ts";

/** One line that says what is wrong with a formula or a diagram, and its source. */
export function problem(message: string, source: string, inline = false): DocumentFragment {
  addLook();
  const result = document.createDocumentFragment();
  const line = document.createElement(inline ? "span" : "p");
  line.className = "mid-problem";
  line.textContent = oneLine(message);
  const code = document.createElement("code");
  code.textContent = source;
  if (inline) {
    result.append(code, line);
  } else {
    const pre = document.createElement("pre");
    pre.append(code);
    result.append(line, pre);
    addCodeButtons(pre);
  }
  return result;
}

function oneLine(message: string): string {
  const line = message.split("\n").find((line) => line.trim())?.trim() ?? "";
  return line.length > 200 ? `${line.slice(0, 199)}…` : line;
}
