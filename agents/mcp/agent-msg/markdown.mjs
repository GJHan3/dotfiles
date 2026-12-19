#!/usr/bin/env node
// Text for a terminal: Markdown as colored rows, lines that fit a width, and the width of CJK
// text and emoji. It knows nothing about agent-msg, so other programs can import it, or run it:
//   node markdown.mjs [file]    show a file, or the standard input
import { readFileSync, realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";

// Add your own colors to this object. A part is [color, text], and a row is what line() takes: { parts, right, fill, base }.
export const color = {
  title: "1;38;2;130;170;255", dim: "38;2;130;139;184", text: "38;2;200;211;245", good: "38;2;195;232;141", wait: "38;2;255;199;119", bad: "38;2;255;117;127",
  rule: "38;2;122;136;207", button: "1;38;2;134;225;252;48;2;59;66;97", card: "48;2;43;48;80",
  bold: "1;38;2;255;255;255", code: "38;2;255;199;119", link: "4;38;2;130;170;255", mark: "38;2;134;225;252",
};

// NO_COLOR (https://no-color.org): only bold, underline and reverse stay.
export const plain = Boolean(process.env.NO_COLOR);
// Take the colors out of the color object, also out of those that a program added to it.
export function plainColors() {
  for (const [name, value] of Object.entries(color)) {
    const codes = value.split(";");
    const kept = [];
    for (let i = 0; i < codes.length; i++) {
      if ((codes[i] === "38" || codes[i] === "48") && codes[i + 1] === "2") i += 4;
      else if ((codes[i] === "38" || codes[i] === "48") && codes[i + 1] === "5") i += 2;
      else if (codes[i]) kept.push(codes[i]);
    }
    color[name] = kept.join(";");
  }
}
if (plain) plainColors();

// Checked against tmux 3.8.
const wide = /[\u2329\u232a\u2630-\u2637\u268a-\u268fᄀ-ᅟ⺀-꓏가-힣\uF900-\uFAFF︰-﹯＀-｠￠-￦\u{20000}-\u{3fffd}\ufe0f]|\p{Emoji_Presentation}|\p{Emoji_Modifier_Base}|\p{RI}{2}/u;
const segmenter = new Intl.Segmenter();
// What a reader sees as one character: an emoji can be several code points.
const characters = (text) => (/^[\x20-\x7e]*$/.test(text) ? [...text] : Array.from(segmenter.segment(text), ({ segment }) => segment));
// Control characters could change the terminal. \u200d joins the parts of an emoji.
const printable = (text) => text.replace(/[^\P{C}\u200d]/gu, "");
export const clean = (text) => printable(String(text ?? "").replace(/\s+/g, " ")).trim();

// One line of a message, without its Markdown marks.
export const preview = (text) => clean(String(text ?? "").replace(/^\s*(#{1,6}\s|```.*$)|\*\*|`/gm, ""));

const cells = (char) => (wide.test(char) ? 2 : /^\p{M}/u.test(char) ? 0 : 1);

// Split a text into lines that fit, keeping its own line breaks.
export function wrap(text, width) {
  const out = [];
  for (const source of String(text ?? "").split("\n")) {
    let shown = "";
    let used = 0;
    for (const char of characters(printable(source.replace(/\t/g, "  ")))) {
      if (used + cells(char) > width) {
        out.push(shown);
        shown = "";
        used = 0;
      }
      shown += char;
      used += cells(char);
    }
    out.push(shown);
  }
  return out;
}

// Split [color, text] parts into lines that fit. Words stay whole, closing punctuation stays
// with the character before it, and opening punctuation with the one after it. A word longer
// than a line, such as a path, breaks after a "/" where it can. Closing punctuation never starts
// a line: the word before it goes down with it. "hang" is the indentation of the second line and
// later ones.
const CLOSING = /[，。、；：！？）》」』”’…]/;
export function wrapParts(parts, width, hang = 0) {
  const units = [];
  let before = " ";
  for (const [style, text] of parts)
    for (const char of characters(text)) {
      // Opening brackets and quotes go with what follows them.
      const joined = char !== " " && before !== " " && (CLOSING.test(char) || /[（「『“‘《([{]/.test(before) || !(wide.test(char) || wide.test(before)));
      if (joined && widthOf(units.at(-1)) + cells(char) <= width - hang) units.at(-1).push([style, char]);
      else if (joined && !CLOSING.test(char) && units.at(-1).slice(0, -1).some(([, text]) => text === "/")) {
        // Too long for a line: the part after its last "/" starts the next piece.
        const last = units.at(-1);
        const at = last.findLastIndex(([, text]) => text === "/") + 1;
        units.push([...last.splice(at), [style, char]]); // whole, like a word of its own
      } else units.push(Object.assign([[style, char]], { piece: joined })); // a piece of a word longer than a line
      before = char;
    }
  const lines = [[]]; // the units of each line
  let used = 0;
  for (const unit of units) {
    const size = widthOf(unit);
    if (used + size > width) {
      const current = lines.at(-1);
      // A line does not start with closing punctuation: the unit before it comes along. When the
      // two do not fit in a line together, the unit gives only its last characters, but only if
      // it may be broken: a piece of a word that is longer than a line, or a group with Chinese
      // in it such as "（+160%）". A word that fits in a line is never broken: then, and only
      // then, the punctuation starts the line.
      let carried = [];
      if (CLOSING.test(unit[0][1]) && current.length > (lines.length > 1 ? 1 : 0)) {
        const previous = current.at(-1);
        if (widthOf(previous) + size <= width - hang) carried = [current.pop()];
        else if (previous.piece || previous.some(([, text]) => wide.test(text))) {
          let at = previous.length - 1;
          while (at > 0 && CLOSING.test(previous[at][1])) at--;
          if (at > 0) carried = [previous.splice(at)];
        }
      }
      lines.push([[["text", " ".repeat(hang)]], ...carried]);
      used = hang + carried.reduce((sum, item) => sum + widthOf(item), 0);
      if (unit[0][1] === " " && !carried.length) continue;
    }
    lines.at(-1).push(unit);
    used += size;
  }
  return lines.map((line) => line.flat());
}

// A text as lines that fit, by the rules of wrapParts; "hang" spaces start the second line and later ones.
export function wrapText(text, width, hang = 0) {
  width = Math.max(width, 1);
  return wrapParts([["text", String(text ?? "")]], width, Math.min(hang, width - 1)).map((row) => row.map(([, part]) => part).join("").trimEnd());
}

function inline(text, style = "text") {
  const out = [];
  let end = 0;
  for (const match of text.matchAll(/`([^`]+)`|\*\*(.+?)\*\*|!\[([^\]]*)\]\(([^)\s]+)[^)]*\)|\[([^\]]+)\]\((https?:[^)\s]+)\)/g)) {
    out.push([style, text.slice(end, match.index)]);
    if (match[1]) out.push(["code", match[1]]);
    else if (match[2]) out.push(...inline(match[2], "bold"));
    else if (match[4]) out.push(["mark", "[image] "], ["link", match[3] || match[4]], ["dim", match[3] ? ` (${match[4]})` : ""]);
    else out.push(["link", match[5]], ["dim", ` (${match[6]})`]);
    end = match.index + match[0].length;
  }
  return [...out, [style, text.slice(end)]];
}

// The usual Markdown of agents as rows: headings, lists, quotes, tables, code, bold and links.
export function markdown(body, width) {
  const out = [];
  let fence = "";
  const add = (parts, hang, base) => out.push(...wrapParts(parts, width, Math.min(hang ?? 0, width >> 1)).map((row) => ({ base, parts: [["text", " "], ...row] })));
  for (const source of body.split("\n")) {
    const text = printable(source.replace(/\t/g, "  ")).trimEnd();
    const mark = text.match(/^\s*(```+|~~~+)/)?.[1];
    let match;
    if (mark && (!fence || text.trim().startsWith(fence))) fence = fence ? "" : mark;
    else if (fence) add([["code", text]], 0, "card");
    else if (/^\s*([-*_])(\s*\1){2,}$/.test(text)) out.push({ fill: "─" });
    else if (/^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?$/.test(text)) continue; // below the head of a table
    else if ((match = text.match(/^#{1,6}\s+(.*)/))) add(inline(match[1], "title"));
    else if ((match = text.match(/^\s*\|(.*)\|$/))) add(match[1].split("|").flatMap((cell, i) => [["rule", i ? " │ " : ""], ...inline(cell.trim())]), 2);
    else if ((match = text.match(/^>\s?(.*)/))) add([["rule", "▎"], ...inline(match[1], "dim")], 1);
    else if ((match = text.match(/^(\s*)([-*+]|\d+[.)])\s+(.*)/))) {
      const label = `${match[1]}${/\d/.test(match[2]) ? match[2] : "•"} `;
      add([["mark", label], ...inline(match[3])], label.length);
    } else add(inline(text));
  }
  return out;
}

export const widthOf = (parts) => parts.reduce((sum, [, text]) => sum + characters(text).reduce((size, char) => size + cells(char), 0), 0);

// Cut [color, text] parts to a width; "…" marks what is missing.
function fit(parts, width) {
  if (widthOf(parts) <= width) return parts;
  const out = [];
  let left = width - 1;
  for (const [style, text] of parts) {
    let shown = "";
    for (const char of characters(text)) {
      if (cells(char) > left) return [...out, [style, `${shown}…`]];
      left -= cells(char);
      shown += char;
    }
    out.push([style, shown]);
  }
  return out;
}

// One full row: parts from the left, "right" at the other side, and "fill" between them. Without
// a "base" it has the color "floor", if the program defined one: the lowest layer.
export function line({ parts = [], right = [], fill = " ", fillStyle = "rule", base }, width) {
  const room = Math.max(width - widthOf(right), 0);
  const shown = fit(parts.filter(([, text]) => text), room);
  const all = [...shown, [fillStyle, fill.repeat(Math.max(room - widthOf(shown), 0))], ...right];
  const ground = color[base ?? "floor"];
  return all
    .map(([style, text]) => {
      const codes = [ground, color[style]].filter(Boolean).join(";");
      return `${codes ? `\x1b[${codes}m` : ""}${text}\x1b[0m`;
    })
    .join("");
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const width = Math.min(process.stdout.columns || 80, 100) - 1;
  for (const row of markdown(readFileSync(process.argv[2] ?? 0, "utf8").trimEnd(), width - 1)) console.log(line(row, width));
}
