#!/usr/bin/env node
// Reads the tabs of the sidebar in a screen, as "tmux capture-pane -p" gives it:
//   node tabs.mjs bar < screen              the row of the tab bar, counted from 1
//   node tabs.mjs active < screen           the icon of the current tab: 👥, 🌱, 📜, ❓ or 🔁
//   node tabs.mjs place <icon> < screen     where to click that tab: "column;row", counted from 1
//   node tabs.mjs sub < screen              the icon of the current sub-tab of 🌱: 🔔, 🟢 or 🔍
//   node tabs.mjs subplace <icon> < screen  where to click that sub-tab
// The tab bar is the row with 🌱, 📜, ❓ and 🔁 in this order, and 👥 Agents before them where there is that tab
// (docs/sidebar-design.md §12); the current tab is the icon right after ▌ (colors) or [ (NO_COLOR). The sub-tabs are the row above the underline of ─ and ━; the current
// one is the one above the ━. Exits 1 when there is no such row, or no such tab.
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const { widthOf } = await import(join(dirname(fileURLToPath(import.meta.url)), "../markdown.mjs"));
const width = (text) => widthOf([["text", text]]);
const ICONS = ["🌱", "📜", "❓", "🔁"]; // in this order on the bar
const AGENTS = "👥"; // the first tab; a team in the tree has this icon too, but not on the row of the bar
const SUBS = ["🔔", "🟢", "🔍"];
const rows = readFileSync(0, "utf8").split("\n");
const [what, icon] = process.argv.slice(2);
// Where an icon of a row starts, counted from 1.
const column = (row, icon) => width(row.slice(0, row.indexOf(icon))) + 1;

if (["bar", "active", "place"].includes(what)) {
  const inOrder = (row) => ICONS.every((icon, index) => row.includes(icon) && (index === 0 || row.indexOf(ICONS[index - 1]) < row.indexOf(icon)));
  const y = rows.findIndex(inOrder);
  if (y < 0) process.exit(1);
  const bar = rows[y];
  if (what === "bar") console.log(y + 1);
  else if (what === "active") {
    const found = bar.match(/[▌[](👥|🌱|📜|❓|🔁)/u);
    if (!found) process.exit(1);
    console.log(found[1]);
  } else if (ICONS.includes(icon) || (icon === AGENTS && bar.indexOf(AGENTS) >= 0 && bar.indexOf(AGENTS) < bar.indexOf(ICONS[0]))) console.log(`${column(bar, icon)};${y + 1}`);
  else if (icon === AGENTS) process.exit(1);
  else process.exit(2);
} else if (what === "sub" || what === "subplace") {
  // The underline: only ─ and ━, with at least one ━; the sub-tabs above it.
  const y = rows.findIndex((row, index) => index > 0 && /^\s*[─━]+\s*$/.test(row) && row.includes("━") && SUBS.some((icon) => rows[index - 1].includes(icon)));
  if (y < 0) process.exit(1);
  const tabs = rows[y - 1];
  if (what === "subplace") {
    if (!SUBS.includes(icon) || !tabs.includes(icon)) process.exit(1);
    console.log(`${column(tabs, icon)};${y}`);
  } else {
    // The columns of the ━, and the sub-tab whose icon is among them.
    let at = 0;
    const thick = [];
    for (const char of rows[y]) {
      at += width(char);
      if (char === "━") thick.push(at);
    }
    const found = SUBS.filter((icon) => tabs.includes(icon)).find((icon) => thick.includes(column(tabs, icon)));
    if (!found) process.exit(1);
    console.log(found);
  }
} else {
  console.error("usage: tabs.mjs bar | active | place <👥|🌱|📜|❓|🔁> | sub | subplace <🔔|🟢|🔍>");
  process.exit(2);
}
