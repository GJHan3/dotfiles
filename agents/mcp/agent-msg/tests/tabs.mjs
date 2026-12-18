#!/usr/bin/env node
// Reads the tab bar of the sidebar in a screen, as "tmux capture-pane -p" gives it:
//   node tabs.mjs bar < screen          the row of the tab bar, counted from 1
//   node tabs.mjs active < screen       the icon of the current tab: 📜, ❓ or 🔁
//   node tabs.mjs place <icon> < screen where to click that tab: "column;row", counted from 1
// The tab bar is the row with 📜, ❓ and 🔁; the current tab is the icon right after ▌ (colors)
// or [ (NO_COLOR). Exits 1 when there is no tab bar, or no such tab.
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const { widthOf } = await import(join(dirname(fileURLToPath(import.meta.url)), "../markdown.mjs"));
const ICONS = ["📜", "❓", "🔁"];
const rows = readFileSync(0, "utf8").split("\n");
const y = rows.findIndex((row) => ICONS.every((icon) => row.includes(icon)) && row.indexOf("📜") < row.indexOf("🔁"));
if (y < 0) process.exit(1);
const bar = rows[y];
const [what, icon] = process.argv.slice(2);
if (what === "bar") console.log(y + 1);
else if (what === "active") {
  const found = bar.match(/[▌[](📜|❓|🔁)/u);
  if (!found) process.exit(1);
  console.log(found[1]);
} else if (what === "place" && ICONS.includes(icon)) {
  // Its icon: inside the columns of the tab, and the bar has each icon once.
  console.log(`${widthOf([["text", bar.slice(0, bar.indexOf(icon))]]) + 1};${y + 1}`);
} else {
  console.error("usage: tabs.mjs bar | active | place <📜|❓|🔁>");
  process.exit(2);
}
