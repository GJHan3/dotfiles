#!/usr/bin/env node
// Narrow tmux pane that shows what agent-msg is doing: which agents can take a message,
// questions without an answer, queued messages, and the latest history. It only reads the
// files of daemon.mjs. "agent-msg sidebar" opens and closes it.
import { execFile } from "node:child_process";
import { readFileSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const script = join(dirname(realpathSync(fileURLToPath(import.meta.url))), "agent-msg.sh");
const stateDir = process.env.AGENT_MSG_STATE_DIR || join(process.env.XDG_STATE_HOME || join(homedir(), ".local/state"), "agent-msg");
const own = process.env.TMUX_PANE;
const REFRESH_MS = 2000;

const color = { title: "1;38;2;130;170;255", dim: "38;2;130;139;184", text: "38;2;200;211;245", good: "38;2;195;232;141", wait: "38;2;255;199;119", bad: "38;2;255;117;127" };
const typeNames = { question: "提问", reply: "回复", notice: "通知", user: "用户" };

const run = (command, args) => new Promise((resolve) => execFile(command, args, { timeout: 20000 }, (error, stdout) => resolve(error ? null : stdout)));
const read = (name) => {
  try {
    return readFileSync(join(stateDir, name), "utf8");
  } catch {
    return "";
  }
};
const parse = (text, fallback) => {
  try {
    return JSON.parse(text);
  } catch {
    return fallback;
  }
};
const wide = /[ᄀ-ᅟ⺀-꓏가-힣豈-﫿︰-﹯＀-｠￠-￦\u{1f000}-\u{1faff}\u{20000}-\u{3fffd}]/u;
const clean = (text) => String(text ?? "").replace(/\s+/g, " ").replace(/\p{C}/gu, "").trim();

// Join [color, text] parts into one line that fits the pane.
function line(parts, width) {
  let left = width;
  let out = "";
  for (const [style, text] of parts) {
    let shown = "";
    for (const char of text) {
      const size = /\p{M}/u.test(char) ? 0 : wide.test(char) ? 2 : 1;
      if (size > left) {
        left = 0;
        break;
      }
      left -= size;
      shown += char;
    }
    out += `\x1b[${color[style]}m${shown}\x1b[0m`;
    if (left <= 0) break;
  }
  return out;
}

const ago = (since) => {
  const minutes = Math.floor((Date.now() - since) / 60000);
  return minutes < 1 ? "刚刚" : minutes < 60 ? `${minutes} 分钟` : `${Math.floor(minutes / 60)} 小时`;
};

let agents = [];
let session = "";
let server = "";
let rows = []; // what is on each screen row: { parts, pane }

function build(height) {
  const state = parse(read("queue.json"), {});
  const here = (entry) => entry.tmux === server;
  const jobs = (state.jobs ?? []).filter(here);
  const questions = (state.questions ?? []).filter((question) => here(question) && question.delivered && !question.answered);
  const history = new Map(); // the last entry of a message has its final status
  for (const text of read("history.jsonl").split("\n")) {
    const entry = text && parse(text, null);
    if (entry) {
      history.delete(entry.id);
      history.set(entry.id, entry);
    }
  }
  const name = (label) => clean(label?.startsWith(`${session}:`) ? label.slice(session.length + 1) : label);
  const route = (entry) => `${name(entry.from)} → ${name(entry.to)}`;
  const out = [];
  const add = (pane, ...parts) => out.push({ parts, pane });
  const heading = (title, count) => {
    if (out.length) add();
    add(undefined, ["title", title], ["dim", count ? ` ${count}` : ""]);
  };

  heading("Agent", agents.length);
  if (!agents.length) add(undefined, ["dim", " 没有打开的 agent"]);
  for (const agent of agents)
    add(agent.pane, [agent.ready ? "good" : "wait", agent.ready ? " ● " : " ○ "], ["text", agent.session === session ? agent.name : `${agent.session}:${agent.name}`], ["dim", agent.ready ? "  空闲" : "  忙碌"]);

  heading("等待回复", questions.length);
  if (!questions.length) add(undefined, ["dim", " 没有"]);
  for (const question of questions) {
    add(question.target, ["wait", ` #${question.id} `], ["text", route(question)], [question.reminded ? "bad" : "dim", `  ${ago(question.delivered)}`]);
    add(question.target, ["dim", `   ${clean(history.get(question.id)?.body)}`]);
  }

  if (jobs.length) {
    heading("排队中", jobs.length);
    for (const job of jobs) {
      add(job.target, ["wait", ` #${job.id} `], ["text", route(job)], ["dim", `  ${ago(job.created)}`]);
      add(job.target, ["dim", `   ${clean(job.body)}`]);
    }
  }

  heading("最近消息");
  if (!history.size) add(undefined, ["dim", " 还没有消息"]);
  for (const entry of [...history.values()].reverse()) {
    if (out.length >= height - 1) break;
    const [style, mark] = { delivered: ["good", "✓"], queued: ["wait", "…"] }[entry.status] ?? ["bad", "✗"];
    const time = new Date(entry.time).toLocaleString("sv-SE");
    const today = time.slice(0, 10) === new Date().toLocaleString("sv-SE").slice(0, 10);
    add(undefined, [style, ` ${mark} `], ["text", `#${entry.id} ${typeNames[entry.type] ?? "消息"} `], ["dim", today ? time.slice(11, 16) : time.slice(5, 16)]);
    add(undefined, ["text", `   ${route(entry)}`]);
    add(undefined, ["dim", `   ${clean(entry.status === "failed" || entry.status === "expired" ? entry.detail : entry.body)}`]);
  }
  return out.slice(0, height);
}

let shown = "";
function draw() {
  const { columns = 36, rows: height = 24 } = process.stdout;
  rows = build(height);
  const screen = `\x1b[H${rows.map(({ parts }) => `${line(parts, columns - 1)}\x1b[K`).join("\r\n")}\x1b[J`;
  if (screen !== shown) process.stdout.write(screen);
  shown = screen;
}

async function refresh() {
  const info = await run("tmux", ["display-message", "-p", "-t", own, "#{window_panes}\t#{socket_path},#{pid},0\t#{session_name}"]);
  if (info === null) quit();
  let panes;
  [panes, server, session] = info.trimEnd().split("\t");
  if (panes === "1") quit(); // the panes next to it are gone
  // Nobody sees a window in the background, so leave the agents alone meanwhile.
  const visible = await run("tmux", ["display-message", "-p", "-t", own, "#{&&:#{window_active},#{session_attached}}"]);
  if (visible?.trim() !== "0" || !shown) {
    const list = await run(script, ["list", "--all"]);
    if (list !== null) {
      let group = "";
      agents = [];
      for (const text of list.split("\n")) {
        if (text.startsWith("Session: ")) group = text.slice(9);
        const match = text.match(/^ {2}(%\d+) +\S+ +(ready|busy) +(.*)$/);
        if (match) agents.push({ session: group, pane: match[1], ready: match[2] === "ready", name: clean(match[3]) });
      }
      agents.sort((a, b) => (b.session === session) - (a.session === session)); // this session first
    }
    draw();
  }
  setTimeout(refresh, REFRESH_MS);
}

function quit() {
  process.stdout.write("\x1b[?1000l\x1b[?1006l\x1b[?7h\x1b[?25h\x1b[?1049l");
  process.exit(0);
}

if (!own || !process.stdin.isTTY) {
  console.error("agent-msg: the sidebar runs in a tmux pane; use: agent-msg sidebar");
  process.exit(1);
}
process.stdout.write("\x1b[?1049h\x1b[?25l\x1b[?7l\x1b[?1000h\x1b[?1006h");
process.stdin.setRawMode(true);
process.stdin.setEncoding("utf8");
process.stdin.on("data", (data) => {
  if (data === "q" || data === "\x03") return run(script, ["sidebar"]); // closes this pane
  const click = data.match(/\x1b\[<0;\d+;(\d+)M/);
  const pane = click && rows[click[1] - 1]?.pane;
  if (pane?.startsWith("%")) run("tmux", ["switch-client", "-t", pane]);
});
process.stdout.on("resize", () => {
  shown = "";
  draw();
});
for (const signal of ["SIGTERM", "SIGHUP"]) process.on(signal, quit);
refresh();
