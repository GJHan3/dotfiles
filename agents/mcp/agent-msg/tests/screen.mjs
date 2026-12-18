#!/usr/bin/env node
// Checks a screen of the sidebar, as "tmux capture-pane -p" gives it, for a pane <columns> wide:
//   node screen.mjs <columns> <what> [card] [edges] < screen
// No row is wider than the sidebar draws (columns - 1); the right edges of a card are in one
// column, the same for all cards (or <card> if given); and what stands at the right side of rows
// (states, buttons) ends in one column, too: a row that ends 1 to 3 columns off is misaligned,
// as by an emoji of the wrong width. One further off has nothing at its right side.
// With "edges", only the width of rows and the edges of cards are checked.
// Prints what is wrong, and exits 1 then.
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const { widthOf } = await import(join(dirname(fileURLToPath(import.meta.url)), "../markdown.mjs"));
const [columns, what = "screen", card] = [Number(process.argv[2]), process.argv[3], Number(process.argv[4]) || 0];
const width = columns - 1;
const rows = readFileSync(0, "utf8").replace(/\n$/, "").split("\n");
const size = (text) => widthOf([["text", text]]);
const failures = [];
const fail = (index, why) => failures.push(`${what}, row ${index + 1} (${why}): ${JSON.stringify(rows[index])}`);

// A card: from ╭ to ╰ at the left edge, with │ or ╮ ╯ at its right side. " │" is a line of the tree.
const edges = [];
for (const [index, row] of rows.entries()) {
  const shown = row.trimEnd();
  if (size(shown) > width) fail(index, `wider than ${width}`);
  if (/^[╭│╰]/.test(shown) && /[╮│╯]$/.test(shown)) edges.push([index, size(shown)]);
  else if (/^[╭│╰]/.test(shown)) fail(index, "a card without its right edge");
}
const edge = card || Math.max(0, ...edges.map(([, end]) => end));
for (const [index, end] of edges) if (end !== edge) fail(index, `right edge of a card at ${end}, not ${edge}`);

// The right side of a row: something after two spaces or a fill of · or ─, outside cards. Inside
// a card, the same, before its edge. Without colors, the "]" of a button stands where its
// colored version has a space, which is in that column or the one after it.
const right = [];
for (const [index, row] of rows.entries()) {
  if (/🔒.*🔓|📢.*🔓|➕.*➕|📜.*❓.*🔁|🔔.*🟢.*🔍/u.test(row)) continue; // buttons side by side: the levels of access and of member prompts, Member and Lead, the tabs and the sub-tabs of 🌱
  const inCard = /^│/.test(row);
  const inside = inCard ? row.trimEnd().replace(/\s*│$/, "") : row.trimEnd();
  if (/(\S  +|[·─] )\S/.test(inside.replace(/^[\s│├└╭╰]+/, "")) && !/[╮╯─]$/.test(inside)) right.push([index, size(inside), inCard, inside.endsWith("]")]);
}
for (const where of process.argv[5] === "edges" ? [] : [false, true]) {
  const ends = right.filter(([, , inCard]) => inCard === where);
  const count = (at) => ends.filter(([, end, , bracket]) => end - (bracket ? 1 : 0) === at).length;
  const most = ends.map(([, end, , bracket]) => end - (bracket ? 1 : 0)).sort((a, b) => count(b) - count(a))[0];
  for (const [index, end, , bracket] of ends) if (end !== most && !(bracket && end - 1 === most) && Math.abs(end - most) <= 3) fail(index, `the right side ends at ${end}, the others at ${most}`);
}

if (failures.length) {
  console.log(failures.join("\n"));
  process.exit(1);
}
