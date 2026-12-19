#!/usr/bin/env node
// Tests the parts of the sidebar that need no tmux: the icons, wrapText, and NO_COLOR.
// Run by test.sh; prints nothing and exits 0 when everything is right.
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const markdown = await import(join(here, "../markdown.mjs"));
const { widthOf } = markdown;
const failures = [];
const check = (ok, what) => ok || failures.push(what);

if (process.argv[2] === "--plain") {
  // Started by the run below with NO_COLOR set.
  check(markdown.plain === Boolean(process.env.NO_COLOR), `plain is ${markdown.plain} with NO_COLOR=${JSON.stringify(process.env.NO_COLOR)}`);
  if (markdown.plain) {
    const colors = () => Object.entries(markdown.color).filter(([, value]) => /(^|;)[34]8;[25];/.test(value));
    check(!colors().length, `colors with NO_COLOR: ${JSON.stringify(colors())}`);
    markdown.plainColors(); // a second call, as sidebar.mjs makes it
    check(!colors().length, "plainColors twice");
    const shown = ["text", "dim", "title", "bold", "link", "button"].map((style) =>
      markdown.line({ parts: [[style, "文字 text"]], right: [["dim", "idle"]], base: "card" }, 20));
    for (const text of [...shown, markdown.line({ fill: "─" }, 10)]) {
      check(!/\x1b\[[0-9;]*[34]8;[25];/.test(text), `color in a line with NO_COLOR: ${JSON.stringify(text)}`);
      check(!/\x1b\[;|;;|;m/.test(text), `empty color in a line: ${JSON.stringify(text)}`);
    }
  }
  if (failures.length) console.error(failures.join("\n"));
  process.exit(failures.length ? 1 : 0);
}

// All icons are in one table, each an emoji that is two columns wide, also in tmux.
const source = readFileSync(join(here, "../sidebar.mjs"), "utf8");
const table = source.match(/^const ICONS = (\{[\s\S]*?\n\});/m);
check(table, "no ICONS table in sidebar.mjs");
if (table) {
  const icons = Function(`return ${table[1]}`)();
  check(Object.keys(icons).length > 0, "ICONS is empty");
  for (const [name, icon] of Object.entries(icons)) {
    check(/^\p{Emoji_Presentation}$/u.test(icon), `ICONS.${name} is not one emoji with Emoji_Presentation: ${JSON.stringify(icon)}`);
    check(widthOf([["text", icon]]) === 2, `ICONS.${name} is not 2 columns wide: ${icon}`);
  }
  // Outside the table there are no emoji, and none of the old symbols of one column, in what
  // is drawn; comments may name a tab by its icon, such as 🌱 Evolve: a line that is one, or the
  // end of a line after " // " with no quote after it, so that a string with "//" is still read.
  const first = source.slice(0, table.index).split("\n").length;
  const last = first + table[0].split("\n").length - 1;
  for (const [index, text] of source.split("\n").entries()) {
    if ((index + 1 >= first && index + 1 <= last) || /^\s*\/\//.test(text)) continue;
    const code = text.replace(/\s\/\/ [^"'`]*$/u, "");
    const found = code.match(/\p{Emoji_Presentation}|[🏛⚙✎♛⚠✋\uf233]/u);
    check(!found, `sidebar.mjs:${index + 1}: ${found?.[0]} outside ICONS: ${text.trim()}`);
  }
}

// wrapText: lines fit, no line starts with closing punctuation, and words stay whole.
const punctuation = /^[，。、；：！？）》」』”’…]/;
const texts = [
  "重新设计侧边栏界面，按钮卡片状态都更好看，图标尽量用英文。",
  "负责整体设计：写设计文档，划分模块、接口和每人负责的文件，定完成标准，决定设计改动。",
  "按设计实现，只改 sidebar.mjs、markdown.mjs 和 docs/agent-msg.md，不改测试文件。",
  "（括号）「引号」“双引号”……省略！问号？分号；冒号：逗号，句号。顿号、",
  "开头说明文字很长，然后是（一段括号）和「一段引号」，再来《书名》与“双引号”以及 (round) [square] {curly} 结尾",
  "Words like configuration and implementation stay whole on narrow screens",
  "averyveryveryverylongwordwithoutanyspaceatallthatcannotfit 然后中文",
  "",
];
check(typeof markdown.wrapText === "function", "markdown.mjs exports no wrapText");
for (const text of typeof markdown.wrapText === "function" ? texts : [])
  for (const width of [8, 10, 17, 24, 36, 56])
    for (const hang of [0, 3]) {
      if (hang >= width / 2) continue;
      const lines = markdown.wrapText(text, width, hang);
      const where = `wrapText(${JSON.stringify(text)}, ${width}, ${hang})`;
      check(Array.isArray(lines) && lines.every((line) => typeof line === "string"), `${where} is not a list of strings`);
      if (!Array.isArray(lines)) continue;
      for (const [index, line] of lines.entries()) {
        check(widthOf([["text", line]]) <= width, `${where}: line ${index + 1} is wider than ${width}: ${JSON.stringify(line)}`);
        if (index < lines.length - 1)
          check(!/[（「『“‘《(\[{]$/.test(line), `${where}: line ${index + 1} ends with an opening bracket: ${JSON.stringify(line)}`);
        if (index === 0) continue;
        check(line.startsWith(" ".repeat(hang)), `${where}: line ${index + 1} is not indented by ${hang}: ${JSON.stringify(line)}`);
        // Unless it does not fit on the line before, as after a word that fills it.
        const full = (before, char) => widthOf([["text", before + char]]) > width;
        check(!punctuation.test(line.slice(hang)) || full(lines[index - 1], line[hang]), `${where}: line ${index + 1} starts with punctuation: ${JSON.stringify(line)}`);
      }
      const squeezed = (value) => value.replace(/\s+/g, "");
      check(squeezed(lines.join("")) === squeezed(text), `${where} lost or added text: ${JSON.stringify(lines)}`);
      for (const word of text.match(/[\x21-\x7e]+/g) ?? [])
        if (word.length <= width - hang)
          check(lines.some((line) => line.includes(word)), `${where} split the word ${word}: ${JSON.stringify(lines)}`);
    }

// NO_COLOR, also an empty one, which means colors.
for (const value of ["1", ""]) {
  try {
    execFileSync(process.execPath, [fileURLToPath(import.meta.url), "--plain"], { env: { ...process.env, NO_COLOR: value }, stdio: ["ignore", "inherit", "pipe"] });
  } catch (error) {
    failures.push(`with NO_COLOR=${JSON.stringify(value)}: ${error.stderr}`);
  }
}

if (failures.length) {
  console.error(failures.join("\n"));
  process.exit(1);
}
