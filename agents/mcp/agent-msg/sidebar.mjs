#!/usr/bin/env node
// Narrow tmux pane that shows what agent-msg is doing: which agents can take a message,
// questions without an answer, queued messages, and the latest history. It only reads the
// files of daemon.mjs. "agent-msg sidebar" opens and closes it. It also lets the user choose
// the other machines, which is the only thing it changes.
import { execFile } from "node:child_process";
import { readFileSync, realpathSync, statSync } from "node:fs";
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
const daemon = (args) =>
  new Promise((resolve) => execFile(process.execPath, [join(dirname(script), "daemon.mjs"), ...args], { timeout: 20000, env: { ...process.env, AGENT_MSG_TMUX: server } }, (error, stdout) => resolve(error ? null : stdout)));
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

const cells = (char) => (/\p{M}/u.test(char) ? 0 : wide.test(char) ? 2 : 1);

// Split a text into lines that fit, keeping its own line breaks.
function wrap(text, width) {
  const out = [];
  for (const source of String(text ?? "").split("\n")) {
    let shown = "";
    let used = 0;
    for (const char of source.replace(/\t/g, "  ").replace(/\p{C}/gu, "")) {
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

// Join [color, text] parts into one line that fits the pane.
function line(parts, width) {
  let left = width;
  let out = "";
  for (const [style, text] of parts) {
    let shown = "";
    for (const char of text) {
      const size = cells(char);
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
let rows = []; // what is on each screen row: { parts, pane, act }
let machines = []; // SSH names: { name, on }
let remote = {}; // what the daemon knows about the allowed ones
let choosing = false; // show the list of machines instead
let first; // the message at the top of the list after scrolling; undefined follows the newest
let opened; // the message that is shown in full
let scrolled = 0; // lines of that message above the pane
let scroll = () => {}; // what the mouse wheel does now: +1 is down, -1 is up
let asking = ""; // the machine that waits for a confirmation
const working = new Map(); // machine -> what is being done
const trouble = new Map(); // machine -> why that failed

function parseAgents(list) {
  const found = [];
  let group = "";
  for (const text of list.split("\n")) {
    if (text.startsWith("Session: ")) group = clean(text.slice(9));
    const match = text.match(/^ {2}(%\d+) +\S+ +(ready|busy) +(.*)$/);
    if (match) found.push({ session: group, pane: match[1], ready: match[2] === "ready", name: clean(match[3]) });
  }
  return found;
}

async function loadMachines() {
  const list = await run(script, ["hosts"]);
  if (list === null) return;
  machines = list.split("\n").flatMap((text) => (/^(on|off) +\S/.test(text) ? [{ on: text.startsWith("on "), name: text.slice(5) }] : []));
}

async function switchMachine(name, on) {
  asking = "";
  trouble.delete(name);
  working.set(name, on ? "正在连接…" : "正在停用…");
  draw();
  const error = await new Promise((resolve) => execFile(script, ["hosts", on ? "on" : "off", name], { timeout: 90000 }, (error, stdout, stderr) => resolve(error && (clean(stderr).replace(/^agent-msg: /, "") || "超时"))));
  working.delete(name);
  if (error) trouble.set(name, error);
  await loadMachines();
  draw();
}

// Why a machine cannot be used, on as many rows as it needs.
function explain(text, width) {
  const missing = text.match(/(\S+) is not installed on/);
  if (missing) text = `那里没有安装 ${missing[1]}`;
  else if (text.includes("another version of agent-msg")) text = "版本不同，请更新那里的 dotfiles";
  else if (text.includes("Permission denied")) text = "SSH 密钥登录失败";
  else if (text.includes("Host key verification failed")) text = "请先手动 ssh 登录一次";
  else if (/timed out/i.test(text)) text = "SSH 连接超时";
  return text ? wrap(text, width) : [];
}

function buildMachines(height, width) {
  const out = [];
  const add = (act, ...parts) => out.push({ parts, act });
  add(() => ((choosing = false), (asking = "")), ["title", "← 返回"]);
  add();
  add(undefined, ["title", "选择要互联的机器"]);
  add(undefined, ["dim", " 来自 ~/.ssh/config，点击切换"]);
  add();
  if (!machines.length) add(undefined, ["dim", " 没有找到机器"]);
  for (const { name, on } of machines) {
    const busy = working.get(name);
    add(busy ? undefined : on ? () => switchMachine(name, false) : () => (asking = asking === name ? "" : name), [on ? "good" : "dim", on ? " ☑ " : " ☐ "], ["text", clean(name)], ["wait", busy ? `  ${busy}` : ""]);
    if (asking === name) {
      add(undefined, ["dim", "   需要时会在那里安装 agent-msg"]);
      add(() => switchMachine(name, true), ["good", "   ▸ 确定连接"]);
      add(() => (asking = ""), ["text", "   ▸ 取消"]);
    }
    for (const text of explain(trouble.get(name) ?? "", width - 4)) add(undefined, ["bad", `   ${text}`]);
  }
  return out.slice(0, height);
}

// The last entry of each message, which has its final status, oldest first. Scrolling draws
// often, so the file is read again only after a change.
let history = new Map();
let historyVersion;
function loadHistory() {
  let version;
  try {
    const { mtimeMs, size } = statSync(join(stateDir, "history.jsonl"));
    version = `${mtimeMs} ${size}`;
  } catch {}
  if (version === historyVersion) return;
  historyVersion = version;
  history = new Map();
  for (const text of read("history.jsonl").split("\n")) {
    const entry = text && parse(text, null);
    if (entry) {
      history.delete(entry.id);
      history.set(entry.id, entry);
    }
  }
}

const statusOf = (entry) => ({ delivered: ["good", "✓", "已送达"], queued: ["wait", "…", "排队中"], expired: ["bad", "✗", "已过期"] })[entry.status] ?? ["bad", "✗", "失败"];

function buildMessage(height, width) {
  const entry = history.get(opened);
  const [style, mark, status] = statusOf(entry);
  const lines = [
    [["title", `${typeNames[entry.type] ?? "消息"} #${entry.id}`], ["dim", entry.replyTo ? `  回答 #${entry.replyTo}` : ""]],
    [[style, `${mark} ${status}`], ["dim", `  ${new Date(entry.time).toLocaleString("sv-SE")}`]],
    ...wrap(`${clean(entry.from)} → ${clean(entry.to)}`, width).map((text) => [["text", text]]),
    ...(entry.detail ? wrap(clean(entry.detail), width).map((text) => [["dim", text]]) : []),
    [],
    ...wrap(String(entry.body ?? "").trimEnd(), width).map((text) => [["text", text]]),
  ];
  const room = Math.max(height - 2, 1);
  const last = Math.max(lines.length - room, 0);
  scrolled = Math.min(Math.max(scrolled, 0), last);
  scroll = (step) => (scrolled += step * 3);
  const more = last ? `  ${scrolled + 1}-${Math.min(scrolled + room, lines.length)}/${lines.length} 行` : "";
  return [{ parts: [["title", "← 返回"], ["dim", more]] }, { parts: [] }, ...lines.slice(scrolled, scrolled + room).map((parts) => ({ parts }))].slice(0, height);
}

function build(height, width) {
  const state = parse(read("queue.json"), {});
  const here = (entry) => entry.tmux === server;
  const jobs = (state.jobs ?? []).filter(here);
  const questions = (state.questions ?? []).filter((question) => here(question) && question.delivered && !question.answered);
  const name = (label) => clean(label?.startsWith(`${session}:`) ? label.slice(session.length + 1) : label);
  const route = (entry) => `${name(entry.from)} → ${name(entry.to)}`;
  const out = [];
  const add = (pane, ...parts) => out.push({ parts, pane });
  const choose = () => {
    choosing = true;
    trouble.clear();
    loadMachines().then(draw);
  };
  const heading = (title, count) => {
    if (out.length) add();
    add(undefined, ["title", title], ["dim", count ? ` ${count}` : ""]);
  };

  heading("Agent", agents.length);
  if (!agents.length) add(undefined, ["dim", " 没有打开的 agent"]);
  for (const agent of agents)
    add(agent.pane, [agent.ready ? "good" : "wait", agent.ready ? " ● " : " ○ "], ["text", agent.session === session ? agent.name : `${agent.session}:${agent.name}`], ["dim", agent.ready ? "  空闲" : "  忙碌"]);

  const allowed = machines.filter(({ on }) => on);
  heading("其他机器", allowed.length);
  for (const { name: host } of allowed) {
    const { list, problem } = remote[host] ?? {};
    const there = parseAgents(list ?? "");
    const known = list !== undefined;
    add(undefined, [problem ? "bad" : known ? "good" : "wait", " ⇄ "], ["text", clean(host)], ["dim", problem ? "  不可用" : !known ? "  连接中…" : there.length ? "" : "  没有 agent"]);
    if (problem) for (const text of explain(clean(problem), width - 4).slice(0, 3)) add(undefined, ["dim", `   ${text}`]);
    else for (const agent of there) add(undefined, [agent.ready ? "good" : "wait", agent.ready ? "   ● " : "   ○ "], ["text", `${agent.session}:${agent.name}`], ["dim", agent.ready ? "  空闲" : "  忙碌"]);
  }
  out.push({ act: choose, parts: [["title", " ＋ 选择机器"]] });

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

  // Leave room for at least one message below the parts that stay in place.
  if (history.size && out.length > height - 5) out.length = Math.max(height - 5, 0);
  const entries = [...history.values()].reverse();
  const page = Math.max(Math.floor((height - out.length - 2) / 3), 1);
  const last = Math.max(entries.length - page, 0);
  const start = first === undefined ? 0 : Math.min(Math.max(entries.findIndex(({ id }) => id === first), 0), last);
  scroll = (step) => {
    const next = Math.min(Math.max(start + step, 0), last);
    first = next ? entries[next].id : undefined;
  };
  heading("最近消息");
  if (start) {
    out[out.length - 1].parts.push(["wait", ` ↑ ${start} 条更新的`]);
    out[out.length - 1].act = () => (first = undefined);
  }
  if (!history.size) add(undefined, ["dim", " 还没有消息"]);
  for (const entry of entries.slice(start)) {
    if (out.length >= height - 1) break;
    const [style, mark] = statusOf(entry);
    const from = out.length;
    const time = new Date(entry.time).toLocaleString("sv-SE");
    const today = time.slice(0, 10) === new Date().toLocaleString("sv-SE").slice(0, 10);
    add(undefined, [style, ` ${mark} `], ["text", `#${entry.id} ${typeNames[entry.type] ?? "消息"} `], ["dim", today ? time.slice(11, 16) : time.slice(5, 16)]);
    add(undefined, ["text", `   ${route(entry)}`]);
    add(undefined, ["dim", `   ${clean(entry.status === "failed" || entry.status === "expired" ? entry.detail : entry.body)}`]);
    for (const row of out.slice(from))
      row.act = () => {
        opened = entry.id;
        scrolled = 0;
      };
  }
  return out.slice(0, height);
}

let shown = "";
function draw() {
  const { columns = 36, rows: height = 24 } = process.stdout;
  loadHistory();
  if (!history.has(opened)) opened = undefined;
  scroll = () => {};
  rows = (choosing ? buildMachines : opened !== undefined ? buildMessage : build)(height, columns - 1);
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
      agents = parseAgents(list);
      agents.sort((a, b) => (b.session === session) - (a.session === session)); // this session first
    }
    if (!working.size) await loadMachines();
    const allowed = machines.filter(({ on }) => on).map(({ name }) => name);
    remote = allowed.length ? parse((await daemon(["hosts", ...allowed])) ?? "", {}) : {};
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
  const wheel = [...data.matchAll(/\x1b\[<6([45]);/g)]; // 64 is up, 65 is down
  if (wheel.length) {
    for (const [, direction] of wheel) {
      scroll(direction === "5" ? 1 : -1);
      draw();
    }
    return;
  }
  const click = data.match(/\x1b\[<0;\d+;(\d+)M/);
  if (opened !== undefined && (click || data === "\x1b")) {
    opened = undefined;
    return draw();
  }
  const { pane, act } = (click && rows[click[1] - 1]) || {};
  if (act) {
    act();
    draw();
  }
  if (pane?.startsWith("%")) run("tmux", ["switch-client", "-t", pane]);
});
process.stdout.on("resize", () => {
  shown = "";
  draw();
});
for (const signal of ["SIGTERM", "SIGHUP"]) process.on(signal, quit);
refresh();
