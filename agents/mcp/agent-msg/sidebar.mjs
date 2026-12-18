#!/usr/bin/env node
// Narrow tmux pane that shows what agent-msg is doing: which agents can take a message,
// questions without an answer, queued messages, and the latest history. It only reads the
// files of daemon.mjs. "agent-msg sidebar" opens and closes it. It also lets the user choose
// the other machines, and decide about a team that an agent proposes (see team.mjs).
import { execFile, spawn } from "node:child_process";
import { existsSync, mkdirSync, readdirSync, readFileSync, renameSync, writeFileSync, realpathSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join, resolve as resolvePath } from "node:path";
import { fileURLToPath } from "node:url";
import { clean, color, line, markdown, preview, widthOf, wrap } from "./markdown.mjs";
import { checkMirror, loadJobs } from "./repo.mjs";

const script = join(dirname(realpathSync(fileURLToPath(import.meta.url))), "agent-msg.sh");
const stateDir = process.env.AGENT_MSG_STATE_DIR || join(process.env.XDG_STATE_HOME || join(homedir(), ".local/state"), "agent-msg");
const own = process.env.TMUX_PANE;
const REFRESH_MS = 1000;
const QUIT_ROUNDS = 3; // rounds in a row that must say the sidebar is not needed
const SIDEBAR_WIDTH = 36; // as in agent-msg.sh
const MACHINES_MS = 10000; // how often to read the chosen machines, which rarely change
// An agent that is busy waits for the user: a dialog is open, or somebody is typing.
const states = { ready: ["good", "●", "dim", "idle"], working: ["question", "◐", "question", "work"], busy: ["wait", "○", "wait", "wait"] };

Object.assign(color, {
  on: "38;2;79;214;190", onCard: "48;2;27;61;69", onCount: "1;38;2;79;214;190",
  onButton: "1;38;2;27;29;43;48;2;79;214;190", warnButton: "1;38;2;27;29;43;48;2;255;199;119", offButton: "38;2;160;170;210;48;2;59;66;97",
  claude: "38;2;255;150;108", codex: "38;2;79;214;190", agy: "38;2;192;153;255",
  question: "38;2;134;225;252", reply: "38;2;195;232;141", notice: "38;2;130;139;184", user: "38;2;192;153;255",
  // Depth comes from the layers behind the text, from the darkest up: the floor of the pane, bars
  // for headings and the window you are in, cards (see markdown.mjs), and warm rows that need you.
  // A shadow is a dark half block under a card.
  floor: "48;2;26;27;38", bar: "48;2;36;40;64", here: "48;2;34;48;66", alert: "48;2;58;49;40", shadow: "38;2;12;13;21",
});
const typeNames = { question: "提问", reply: "回复", notice: "通知", user: "用户" };

// The daemon asks the other machines for us, so "list" need not do that each time.
const run = (command, args) => new Promise((resolve) => execFile(command, args, { timeout: 20000, env: { ...process.env, AGENT_MSG_CACHED: "1" } }, (error, stdout) => resolve(error ? null : stdout)));
const daemon = (args) =>
  new Promise((resolve) => execFile(process.execPath, [join(dirname(script), "daemon.mjs"), ...args], { timeout: 20000, env: { ...process.env, AGENT_MSG_TMUX: server } }, (error, stdout) => resolve(error ? null : stdout)));
const read2 = (path) => {
  try {
    return readFileSync(path, "utf8");
  } catch {
    return "";
  }
};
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
// "machine/session:name" -> "machine:name", and "session:name" -> "name".
const withoutSession = (label) => label.match(/^(?:([^/:]+)\/)?(?:[^:]*:)?(.*)$/).slice(1).filter(Boolean).join(":");
const kindOf = (label) => label.match(/(?:^|:)(claude|codex|agy)(?:-\d+)?$/)?.[1] ?? "text";
// What an agent is in its team, after its name.
const titles = ({ lead, architect, leader }) => [lead && " ★", architect && " 🏛", leader && " ♛ Leader"].filter(Boolean).join("");
// "session:name" with a quiet session and the color of the agent.
const colored = (label, kind = kindOf(label)) => {
  const at = label.indexOf(":") + 1;
  return [["dim", label.slice(0, at)], [kind, label.slice(at)]];
};

const ago = (since) => {
  const minutes = Math.floor((Date.now() - since) / 60000);
  return minutes < 1 ? "now" : minutes < 60 ? `${minutes}m` : `${Math.floor(minutes / 60)}h`;
};

let agents = [];
let session = "";
let ownWindow = ""; // index of the window with this sidebar
let server = "";
let rows = []; // what is on each screen row: the arguments of line(), and what a click does: { pane, act, rightAct }
let machines = []; // SSH names: { name, on }
let machinesTime = 0;
let remote = {}; // what the daemon knows about the allowed ones
let deciding; // id of the proposal for a team that is shown instead
let choosing = false; // show the list of machines instead
let first; // the message at the top of the list after scrolling; undefined follows the newest
let messagesOpen = false; // whether the recent messages are shown; a click on their title toggles it
let opened; // the message that is shown in full
let scrolled = 0; // lines of that message, or of the machines, above the pane
let copied = ""; // what the copy button says after a click
let pressed = 0; // the row where the mouse button went down
let scroll = () => {}; // what the mouse wheel does now: +1 is down, -1 is up
let asking = ""; // the machine that waits for a confirmation
const working = new Map(); // machine -> what is being done
const trouble = new Map(); // machine -> why that failed

function parseAgents(list) {
  const found = [];
  let group = "";
  let window; // an older version on another machine does not tell it
  for (const text of list.split("\n")) {
    if (text.startsWith("Session: ")) [group, window] = [clean(text.slice(9))];
    if (text.startsWith(" Window ")) window = clean(text.slice(8)).replace(": ", ":");
    const match = text.match(/^ {2}(%\d+) +(\S+) +(\S+) +(.*)$/);
    const [, name, host] = match?.[4].match(/^(.*?)(?:  \(on (\S+) through ssh\))?$/) ?? [];
    const role = text.match(/^ {8}role: (.*)$/);
    if (role && found.length) found.at(-1).role = clean(role[1]);
    const team = text.match(/^ {8}team: (.*?)( \(lead\))?$/);
    if (team && found.length) Object.assign(found.at(-1), { team: clean(team[1]), lead: Boolean(team[2]) });
    if (text.startsWith("        leader of: ") && found.length) found.at(-1).leader = true;
    if (text === "        architect of the team" && found.length) found.at(-1).architect = true;
    if (match) found.push({ session: group, window, pane: match[1], kind: match[2], state: match[3], name: clean(name), host });
  }
  return found;
}

// Sessions on other machines that are open in a pane of this tmux through SSH: { host, pane, name }.
let visits = [];
let sshPanes = new Map(); // pane -> { pane, window, index }, only where ssh still runs
async function loadVisits() {
  const prefix = `${server.split(",").at(-2)}:`;
  visits = Object.entries(remote).flatMap(([host, { visitors }]) =>
    (visitors ?? "").split("\n").flatMap((text) => {
      const [, place, name] = text.match(/^session (\d+:%\d+) (.+)$/) ?? [];
      return place?.startsWith(prefix) ? [{ host, pane: place.slice(prefix.length), name: clean(name) }] : [];
    }),
  );
  const list = visits.length ? await run(script, ["ssh-panes", ...new Set(visits.map(({ pane }) => pane))]) : "";
  sshPanes = new Map(
    (list ?? "").split("\n").flatMap((text) => {
      const [pane, window, index] = text.split(" ");
      return index ? [[pane, { pane, window, index }]] : [];
    }),
  );
}
const doorsTo = (host) => new Map(visits.filter((visit) => visit.host === host && sshPanes.has(visit.pane)).map(({ name, pane }) => [name, sshPanes.get(pane)]));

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

const heading = (title, count, right = []) => ({ base: "bar", parts: [["title", ` ◆ ${title}`], ["dim", count ? ` ${count}` : ""], ["text", " "]], right: right.length ? [["text", " "], ...right, ["text", " "]] : [] });
const back = { parts: [["button", " ← 返回 "]] };

// A frame around rows; a click anywhere on it does "act", unless the row has its own.
const frame = (rows, style, base, act) => [
  { base, act, parts: [[style, "╭"]], right: [[style, "╮"]], fill: "─", fillStyle: style },
  ...rows.map(({ parts = [], right = [], ...row }) => ({ base, act, ...row, parts: [[style, "│ "], ...parts], right: [...right, [style, " │"]] })),
  { base, act, parts: [[style, "╰"]], right: [[style, "╯"]], fill: "─", fillStyle: style },
  { parts: [["text", " "]], right: [["text", " "]], fill: "▀", fillStyle: "shadow" }, // the card stands on the floor
];

function machineCard({ name, on }, width) {
  const busy = working.get(name);
  const problem = explain(trouble.get(name) ?? "", width - 6);
  const confirm = asking === name;
  const style = busy || confirm ? "wait" : problem.length ? "bad" : on ? "on" : "rule";
  const rows = [
    {
      parts: [[style === "rule" ? "dim" : style, "\uf233 "], [on || busy || confirm ? "bold" : "text", clean(name)]],
      right: [["text", " "], busy ? ["wait", busy] : on ? ["onButton", " ✓ 已启用 "] : ["offButton", confirm ? " 确认？ " : " 未启用 "]],
    },
    ...problem.map((text) => ({ parts: [["bad", `   ${text}`]] })),
  ];
  if (confirm) {
    rows.push({}, { parts: [["text", "需要时会在那里安装 agent-msg"]] }, {});
    rows.push({ parts: [["offButton", "   取消   "]], right: [["onButton", "   确定连接   "]], rightAct: () => switchMachine(name, true) });
  }
  const act = busy ? undefined : on ? () => switchMachine(name, false) : () => (asking = confirm ? "" : name);
  return frame(rows, style, on ? "onCard" : confirm || busy ? "card" : undefined, act);
}

function buildMachines(height, width) {
  const cards = machines.flatMap((machine) => machineCard(machine, width));
  if (!cards.length) cards.push({ parts: [["dim", "  没有找到机器"]] });
  const top = [
    { ...back, act: () => ((choosing = false), (asking = "")) },
    {},
    heading("选择要互联的机器", 0, [["onCount", `${machines.filter(({ on }) => on).length}`], ["dim", ` / ${machines.length} `]]),
    { parts: [["dim", "  来自 ~/.ssh/config，点击卡片切换"]] },
    {},
  ];
  const room = Math.max(height - top.length, 1);
  const last = Math.max(cards.length - room, 0);
  scrolled = Math.min(Math.max(scrolled, 0), last);
  scroll = (step) => (scrolled += step * 3);
  if (last) top[0] = { ...top[0], right: [["dim", scrolled < last ? "滚轮查看更多 ↓ " : "↑ "]] };
  return [...top, ...cards.slice(scrolled, scrolled + room)].slice(0, height);
}

// --- teams from before a restart ---

let openTeams = new Set(); // the ids of the teams that are open
let teamIds = new Map(); // name of an open team -> its id; names are unique in a tmux
let planning = ""; // the id of the team whose plan is shown instead
let reviving = ""; // the team whose card is open
let revived = ""; // what happens to it, or why that failed
let forgetting = false; // the delete button waits for a second click
const closedTeams = () => parse(read("teams.json"), []).filter(({ id }) => !openTeams.has(id)).sort((a, b) => b.saved - a.saved);

async function loadOpenTeams() {
  const lines = ((await run("tmux", ["list-panes", "-a", "-F", "#{@team_id}\t#{@team_name}"])) ?? "").split("\n").map((text) => text.split("\t"));
  openTeams = new Set(lines.map(([id]) => id));
  teamIds = new Map(lines.filter(([id, name]) => id && name).map(([id, name]) => [name, id]));
}

// --- plans of teams, see update_team_plan in mcp.mjs ---

const PLAN_MARKS = { todo: ["dim", "○"], doing: ["question", "◐"], done: ["good", "✓"], blocked: ["bad", "⚠"] };
const STALE_MS = 30 * 60000;
const plans = () => parse(read("plans.json"), {});
const updatedAgo = (time) => (ago(time) === "now" ? "just now" : `${ago(time)} ago`);
const progressBar = (done, total, size = 5) => "▓".repeat(Math.round((done / total) * size)) + "░".repeat(size - Math.round((done / total) * size));

// The rows below a team in the list: its progress and what happens now. A click shows the plan.
function planRows(id, indent, width) {
  const plan = plans()[id];
  const act = () => ((planning = id), (scrolled = 0));
  if (!plan) return [{ act, parts: [["rule", indent], ["dim", "📋 组长还没写计划"]] }];
  const { steps, updated } = plan;
  const done = steps.filter(({ status }) => status === "done").length;
  const blocked = steps.some(({ status }) => status === "blocked");
  const stale = done < steps.length && Date.now() - updated > STALE_MS;
  const current = steps.find(({ status }) => status === "blocked") ?? steps.find(({ status }) => status === "doing");
  const rows = [{ act, parts: [["rule", indent], ["text", "📋 "], [blocked ? "bad" : "good", progressBar(done, steps.length)], ["text", ` ${done}/${steps.length}`]], right: [blocked ? ["bad", " ⚠ blocked "] : stale ? ["wait", " stale "] : ["dim", ` ${updatedAgo(updated)} `]] }];
  const text = current ? `${PLAN_MARKS[current.status][1]} ${clean(current.step)}` : done === steps.length ? "✓ 全部完成" : clean(plan.now);
  if (text) rows.push({ act, parts: [["rule", indent], [current ? PLAN_MARKS[current.status][0] : "dim", `   ${wrap(text, width - indent.length - 4)[0] ?? ""}`]] });
  return rows;
}

function buildPlan(height, width) {
  const plan = plans()[planning];
  const saved = parse(read("teams.json"), []).find(({ id }) => id === planning);
  const name = plan?.team ?? saved?.team ?? "";
  const top = [{ ...back, act: () => (planning = "") }, {}, heading(clean(name), 0, plan ? [["dim", `${updatedAgo(plan.updated)} `]] : [])];
  const list = [];
  const field = (title, text, style = "text") => wrap(clean(text), width - 7).forEach((line, index) => list.push({ parts: [["dim", index ? "       " : `  ${title} `], [style, line]] }));
  if (saved?.goal) field("目标", saved.goal);
  if (plan?.now) field("当前", plan.now);
  list.push({});
  if (!plan) list.push(...wrap("组长还没写计划。接到任务后它会写下步骤，每完成或卡住一步就更新", width - 2).map((text) => ({ parts: [["dim", `  ${text}`]] })));
  for (const { step, owner, status, why } of plan?.steps ?? []) {
    const [style, mark] = PLAN_MARKS[status] ?? ["dim", "·"];
    const lines = wrap(clean(step), width - 6 - (owner ? widthOf([["text", clean(owner)]]) + 1 : 0));
    lines.forEach((text, index) => list.push({ parts: [[style, index ? "    " : `  ${mark} `], [status === "done" ? "dim" : "text", text]], right: index ? [] : [["dim", owner ? ` ${clean(owner)} ` : " "]] }));
    if (why) list.push(...wrap(clean(why), width - 6).map((text) => ({ parts: [["bad", `    ${text}`]] })));
  }
  if (plan && Date.now() - plan.updated > STALE_MS && plan.steps.some(({ status }) => status !== "done")) list.push({}, { parts: [["wait", "  30 分钟没有更新，可以问问组长"]] });
  const room = Math.max(height - top.length, 1);
  const last = Math.max(list.length - room, 0);
  scrolled = Math.min(Math.max(scrolled, 0), last);
  scroll = (step) => (scrolled += step * 3);
  if (last) top[0] = { ...top[0], right: [["dim", scrolled < last ? "滚轮查看更多 ↓ " : "↑ "]] };
  return [...top, ...list.slice(scrolled, scrolled + room)].slice(0, height);
}

async function revive({ id }) {
  revived = "正在恢复…";
  draw();
  const size = (await run("tmux", ["display-message", "-p", "-t", own, "#{window_width} #{window_height}"])).trim().split(" ");
  const result = await new Promise((resolve) => execFile(script, ["team", "restore", id, ...size], { timeout: 60000 }, (error, stdout, stderr) => resolve(error ? { problem: clean(stderr).replace(/^agent-msg: /, "") || "失败" } : { leader: stdout.trim() })));
  revived = result.problem ?? "";
  await loadOpenTeams();
  if (!result.problem) reviving = "";
  draw();
  if (result.leader?.startsWith("%")) run("tmux", ["switch-client", "-t", result.leader]);
}

let pausing = ""; // the team that waits for a confirmation, as "session team"
let paused = ""; // what happens to it, or why that failed
async function pauseTeam(pane) {
  paused = "正在暂停…";
  draw();
  paused = await withInput(["team", "pause", pane], "");
  if (!paused) pausing = "";
  await loadOpenTeams();
  draw();
}

// The question below a team whose pause button was clicked.
function pauseRows(team, inside, width) {
  const busy = paused.startsWith("正在");
  const active = inside.filter(({ state }) => state !== "ready").length;
  const text = paused || `${active ? `${active} 人还没空闲，会被打断。` : ""}关闭 ${inside.length} 个成员，对话保留，以后在“可恢复的团队”里恢复`;
  const rows = [
    { parts: [["bold", `暂停「${clean(team)}」？`]] },
    ...wrap(text, width - 6).map((part) => ({ parts: [[paused && !busy ? "bad" : active && !busy ? "wait" : "dim", part]] })),
    ...(busy ? [] : [{ parts: [["offButton", " 取消 "]], act: () => (pausing = ""), right: [["onButton", "   暂停   "]], rightAct: () => pauseTeam(inside[0].pane) }]),
  ];
  return frame(rows, "wait", "card");
}

async function forgetTeam({ id }) {
  if (!forgetting) return void (forgetting = true);
  await run(script, ["team", "forget", id]);
  reviving = "";
  draw();
}

function closedTeamRows(team, width) {
  const { id, team: name, members, saved } = team;
  const isOpen = reviving === id;
  const toggle = () => {
    if (revived.startsWith("正在")) return;
    [reviving, revived, forgetting] = [isOpen ? "" : id, "", false];
  };
  if (!isOpen) return [{ act: toggle, parts: [["text", " 👥 "], ["bold", clean(name)], ["dim", ` 领导 + ${members.length} 人`]], right: [["button", " 恢复 "], ["text", " "]] }];
  const busy = revived.startsWith("正在");
  const rows = [
    { parts: [["bold", clean(name)]], right: [["dim", ` ${team.paused ? "暂停于 " : ""}${new Date(saved).toLocaleString("sv-SE").slice(5, 16)}`]] },
    ...members.map(({ name, lead, architect, type, conversation }) => ({ parts: [[type, clean(name)], ["wait", titles({ lead, architect })]], right: [["dim", conversation ? "" : " 重新开始"]] })),
    ...wrap(revived || "接着原来的对话打开，每人消耗一点额度。没做完的任务要重新派", width - 6).map((text) => ({ parts: [[revived && !busy ? "bad" : "dim", text]] })),
    ...(busy ? [] : [{ parts: [["offButton", forgetting ? " 确认删除？ " : " 删除 "]], act: () => forgetTeam(team), right: [["onButton", "   恢复   "]], rightAct: () => revive(team) }]),
  ];
  return frame(rows, "on", "card", toggle);
}

// --- a proposed team ---

const editor = [join(dirname(script), "../../../tmux/rename-inline.sh"), join(homedir(), ".config/tmux/rename-inline.sh")].find(existsSync);
const typeLabels = { claude: "claude", codex: "codex", agy: "gemini·agy" };
let installed = ["claude", "codex"]; // what the user's shell can start, of the types that members can have
const drafts = new Map(); // proposal id -> { team, members } as the user changed them, until the decision
// How much new members may do without asking, as this user chose on this machine. Agents
// propose a team, but never this. Keep in step with ACCESS in team.mjs.
const LEVELS = { ask: ["dim", "✋", "询问", "照常询问"], auto: ["question", "🤖", "自动", "多数直接做，有风险时才问"], full: ["wait", "🔓", "完全", "什么都不问，能改任何文件"] };
// The three levels side by side; a click on one chooses it. The third element of a part is
// what a click on it does.
const choices = (chosen, choose, gap = " ") =>
  Object.entries(LEVELS).flatMap(([level, [, icon, name]], index) => [
    ...(index && gap ? [["text", gap]] : []),
    [level !== chosen ? "offButton" : level === "full" ? "warnButton" : "onButton", ` ${icon} ${name} `, () => choose(level)],
  ]);
const levelsOf = () => ["ask", "auto", "full"];
const settingsFile = join(process.env.XDG_CONFIG_HOME || join(homedir(), ".config"), "agent-msg/team.json");
const settings = () => parse(read2(settingsFile), {});
function saveSettings(change) {
  mkdirSync(dirname(settingsFile), { recursive: true });
  const { free, ...before } = settings();
  writeFileSync(`${settingsFile}.tmp`, JSON.stringify({ ...before, ...change }));
  renameSync(`${settingsFile}.tmp`, settingsFile);
}
const defaultAccess = () => {
  const { access, free } = settings();
  return access in LEVELS ? access : free ? "full" : "auto";
};
const accessFor = (type, access = defaultAccess()) => (levelsOf(type).includes(access) ? access : "auto");
const setDefaultAccess = (access) => saveSettings({ access });
// How many messages two agents may send each other, and in how many minutes; 0 is no limit.
// agent-msg.sh reads them, and has the same defaults.
const LIMITS = { minutes: 30, teamMessages: 0, messages: 30 };
const limits = () => {
  const saved = settings().limits ?? {};
  return Object.fromEntries(Object.entries(LIMITS).map(([key, value]) => [key, Number.isInteger(saved[key]) && saved[key] >= 0 ? saved[key] : value]));
};
let browsing; // { member, dir, note } while the user picks the directory of a member
let picking; // { member, back } while the user picks an expert for a member
let expertList = []; // { name, type, description, access, role }, see experts.mjs
// The roles that come with agent-msg, see team.mjs: every new team has the architect, and may
// have a team lead that only coordinates. They are not chosen like other experts.
const ARCHITECT = "架构";
const COORDINATOR = "组长";
const BUILT_IN = [ARCHITECT, COORDINATOR];
let teamStatus = ""; // what happens after the decision, or why it failed
let configuring = false; // show the settings instead
let settingStatus = ""; // what happened to the last change
let counted = 0; // pairs of agents whose messages are counted now
let limited = ""; // the two agents that reached the limit, until the user clears the counts

// Let the user edit a text in a box on a row of this pane; null when nothing changed.
async function edit(text, row) {
  if (!editor) return null;
  const top = Number(await run("tmux", ["display-message", "-p", "-t", own, "#{pane_top}"]));
  const client = (await run("tmux", ["display-message", "-p", "-t", own, "#{client_name}"])).trim();
  await run("tmux", ["set-option", "-p", "-t", own, "--", "@edit_text", text]);
  const done = new Promise((resolve) => execFile("tmux", ["wait-for", `edit-${own}`], resolve));
  execFile(editor, ["open", "text", client, own, "0", String(top + row)], (error) => error && execFile("tmux", ["wait-for", "-S", `edit-${own}`]));
  await done;
  const changed = clean(await run("tmux", ["display-message", "-p", "-t", own, "#{@edit_text}"]));
  return changed && changed !== text ? changed : null;
}

const withInput = (args, input) =>
  new Promise((resolve) => {
    const child = execFile(script, args, { timeout: 60000 }, (error, stdout, stderr) => resolve(error ? clean(stderr).replace(/^agent-msg: /, "") || "失败" : ""));
    child.stdin.on("error", () => {});
    child.stdin.end(input);
  });

async function changeRole({ pane, role }, row) {
  const changed = await edit(role ?? "", row);
  if (changed) await withInput(["team", "role", pane], changed);
}

async function settle(id, action, { team, members, isolate, mirror } = { members: [] }) {
  teamStatus = action === "open" ? "正在打开…" : "正在拒绝…";
  draw();
  const problem = await withInput(["team", action, String(id)], JSON.stringify({ team, isolate: Boolean(isolate), mirror: isolate ? mirror ?? "" : "", members: members.filter(({ on }) => on).map(({ name, type, role, dir, access, expert }) => ({ name, type, role, dir, access: accessFor(type, access), expert })) }));
  teamStatus = problem;
  if (!problem) deciding = undefined;
  draw();
}

function showTeam(id) {
  deciding = id;
  scrolled = 0;
  teamStatus = "";
  run(script, ["experts"]).then((list) => {
    expertList = (list ?? "").split("\n").flatMap((line) => {
      const [name, type, description, access, role] = line.split("\t");
      return name && type ? [{ name: clean(name), type, description: clean(description), access: access in LEVELS ? access : "", role: clean(role ?? "") }] : [];
    });
    // An expert that the lead proposed starts with its own access, until the user changes it.
    for (const member of drafts.get(id)?.members ?? []) {
      const known = expertList.find(({ name }) => name === member.expert);
      if (known?.access && !member.accessChosen) member.access = known.access;
    }
    draw();
  });
  run(script, ["team", "types"]).then((list) => {
    const found = clean(list).split(" ").filter((type) => type in typeLabels);
    if (found.length) installed = found;
    draw();
  });
}

const home = (dir) => dir.replace(new RegExp(`^${RegExp.escape?.(homedir()) ?? homedir().replace(/[^\w/]/g, "\\$&")}(?=/|$)`), "~");
const isDirectory = (dir) => Boolean(statSync(dir, { throwIfNoEntry: false })?.isDirectory());

// Pick a directory with the mouse, or type it.
function browse(member) {
  let { dir } = member;
  while (!isDirectory(dir)) dir = dirname(dir);
  browsing = { member, dir, note: "", back: scrolled };
  scrolled = 0;
}
function endBrowsing(dir) {
  if (dir) browsing.member.dir = dir;
  scrolled = browsing.back;
  browsing = undefined;
}

function buildBrowser(project, height, width) {
  const { member, dir, note } = browsing;
  const go = (to) => () => {
    Object.assign(browsing, { dir: to, note: "" });
    scrolled = 0;
  };
  const type = async (row) => {
    const text = await edit(home(dir), row);
    if (text && browsing) {
      const typed = resolvePath(project, text.replace(/^~(?=\/|$)/, homedir()));
      if (isDirectory(typed)) endBrowsing(typed);
      else browsing.note = `没有这个目录：${home(typed)}`;
    }
    draw();
  };
  let names = [];
  let problem = "";
  try {
    const entries = readdirSync(dir, { withFileTypes: true }).filter(({ name }) => !name.startsWith("."));
    names = entries.filter((entry) => entry.isDirectory() || (entry.isSymbolicLink() && isDirectory(join(dir, entry.name)))).map(({ name }) => name);
    names.sort((a, b) => a.localeCompare(b, "zh", { numeric: true }));
  } catch {
    problem = "没有权限查看这个目录";
  }
  const top = [
    { ...back, act: () => endBrowsing() },
    {},
    heading(`${member.name} 的工作目录`),
    { parts: [["button", " 领导的目录 "]], act: go(project), right: [["button", " 主目录 "], ["text", " "]], rightAct: go(homedir()) },
    {},
    ...wrap(clean(home(dir)), width - 2).map((text) => ({ parts: [["bold", `  ${text}`]] })),
  ];
  const list = [
    ...(dirname(dir) === dir ? [] : [{ parts: [["link", "  ↑ 上一级"]], act: go(dirname(dir)) }]),
    ...names.map((name) => ({ parts: [["text", `  📁 ${clean(name)}`]], act: go(join(dir, name)) })),
    ...(names.length ? [] : [{ parts: [["dim", `  ${problem || "没有子目录"}`]] }]),
  ];
  const bottom = [
    ...wrap(note, width - 2).filter(Boolean).slice(0, 3).map((text) => ({ parts: [["bad", `  ${text}`]] })),
    { parts: [["offButton", " ✎ 输入路径 "]], act: type, right: [["onButton", "   选这里   "]], rightAct: () => endBrowsing(dir) },
  ];
  const room = Math.max(height - top.length - bottom.length - 1, 1);
  const last = Math.max(list.length - room, 0);
  scrolled = Math.min(Math.max(scrolled, 0), last);
  scroll = (step) => (scrolled += step * 3);
  if (last) top[0] = { ...top[0], right: [["dim", scrolled < last ? "滚轮查看更多 ↓ " : "↑ "]] };
  return [...top, ...list.slice(scrolled, scrolled + room), {}, ...bottom].slice(0, height);
}

async function changeText(member, field, row) {
  const text = await edit(member[field], row);
  if (text) member[field] = text;
  draw();
}

// Choose an expert for a member, or none. Its type, role and access come with it, as far as the
// user has not changed them.
function pickExpert(member, chosen) {
  const before = expertList.find(({ name }) => name === member.expert);
  if (chosen) {
    if (!member.role || member.role === before?.role) member.role = chosen.role ?? "";
    if (/^成员\d+$/.test(member.name) || member.name === before?.name) member.name = chosen.name;
    Object.assign(member, { expert: chosen.name, type: chosen.type, ...(chosen.access ? { access: chosen.access } : {}) });
  } else delete member.expert;
  scrolled = picking.back;
  picking = undefined;
}

function buildExperts(height, width) {
  const { member } = picking;
  const top = [{ ...back, act: () => pickExpert(member, expertList.find(({ name }) => name === member.expert)) }, {}, heading(`${member.name} 用哪个专家`, expertList.length)];
  const list = [
    { parts: [["text", "  不用专家"]], right: [["dim", member.expert ? "" : " ✓ "]], act: () => pickExpert(member) },
    {},
    ...expertList.filter(({ name }) => !BUILT_IN.includes(name)).flatMap((item) => [
      { parts: [["text", "  🎓 "], [item.type, item.name]], right: [["dim", item.name === member.expert ? " ✓ " : ` ${item.type} `]], act: () => pickExpert(member, item) },
      ...wrap(item.description, width - 5).map((text) => ({ parts: [["dim", `     ${text}`]], act: () => pickExpert(member, item) })),
    ]),
    ...(expertList.length ? [] : [{ parts: [["dim", "  还没有专家，见 agents/experts/README.md"]] }]),
  ];
  const room = Math.max(height - top.length, 1);
  const last = Math.max(list.length - room, 0);
  scrolled = Math.min(Math.max(scrolled, 0), last);
  scroll = (step) => (scrolled += step * 3);
  return [...top, ...list.slice(scrolled, scrolled + room)].slice(0, height);
}

// remove: undefined for the architect, which every new team has.
function memberCard(member, width, remove) {
  const { name, type, role, on, dir, lead, architect, coordinator } = member;
  const builtIn = architect || coordinator;
  const access = accessFor(type, member.access);
  const levels = levelsOf(type);
  const [style, , , text] = LEVELS[access];

  const change = (field) => (row) => changeText(member, field, row);
  const nextType = () => {
    member.type = installed[(installed.indexOf(type) + 1) % installed.length];
    if (!builtIn) delete member.expert; // an expert has its type, but the built-in roles run as either
  };
  const rows = [
    { parts: [[on ? "on" : "dim", on ? "✓ " : "  "], [on ? "bold" : "dim", name], ["wait", titles({ lead, architect })]], right: [["text", " "], [on ? "button" : "offButton", ` ${typeLabels[type] ?? type} ⇄ `]], act: builtIn ? undefined : () => (member.on = !on), rightAct: nextType },
    ...wrap(`✎ ${role || "点这里填写职责"}`, width - 6).map((text) => ({ parts: [[on ? "text" : "dim", text]], act: change("role") })),
    ...wrap(`📂 ${clean(home(dir))}`, width - 6).map((text) => ({ parts: [[isDirectory(dir) ? "dim" : "bad", text]], act: () => browse(member) })),
    ...(!builtIn && (expertList.length || member.expert)
      ? [{ parts: [[member.expert ? "wait" : "dim", member.expert ? `🎓 ${clean(member.expert)}` : "🎓 不用专家"]], right: [["offButton", member.expert ? " 更换 " : " 选专家 "]], act: () => (picking = { member, back: scrolled }), rightAct: () => (picking = { member, back: scrolled }) }]
      : []),
    { parts: choices(access, (level) => Object.assign(member, { access: level, accessChosen: true })) },
    { parts: [[style, text]] },
    {},
    { parts: [["offButton", " 改名字 "]], act: change("name") },
  ];
  if (builtIn) rows.splice(1, 0, { parts: [["dim", architect ? "团队自带，不能删除" : "删除后由架构兼任组长"]] });
  const [first, ...rest] = frame(rows, on ? "on" : "rule", on ? "onCard" : undefined);
  return [{ ...first, right: [...(remove ? [["bad", " ✕ "]] : []), ...first.right], rightAct: remove }, ...rest];
}

// In a git repository the team can work in a work tree of its own, on a branch of its own.
function isolation({ repo, worktree, dirty, shared, there = [] }, draft, width) {
  if (worktree) return wrap(`🌿 独立工作区 ${clean(worktree.split("‖")[2])}`, width - 2).map((text) => ({ parts: [["on", `  ${text}`]] }));
  if (!repo || there.length) return [];
  const toggle = () => (draft.isolate = !draft.isolate);
  const note = draft.isolate
    ? `团队在独立的工作区里，分支 team/${clean(draft.team)}，从当前提交开始；不会动你的目录。${dirty ? "你有没提交的改动，不会带过去。" : ""}`
    : `团队和领导共用这个目录。${shared ? "别的团队也在这个仓库里，建议隔离。" : ""}`;
  return [
    { parts: [["dim", "  🌿 "], [draft.isolate ? "on" : "text", "git 隔离"]], right: [[draft.isolate ? "onButton" : "offButton", draft.isolate ? " ✓ 已隔离 " : " 隔离 "], ["text", " "]], act: toggle, rightAct: toggle },
    ...wrap(note, width - 4).map((text) => ({ parts: [["dim", `    ${text}`]], act: toggle })),
  ];
}

// In a repo workspace the team can work in a repo workspace of its own, made with a mirror that
// the user downloaded; see repo.mjs. draft.mirror is the chosen one, "" for none.
function repoIsolation({ workspace, worktree, shared, there = [] }, draft, width) {
  if (worktree) return wrap(`📦 repo 工作区 ${clean(worktree.split("‖")[2])}`, width - 2).map((text) => ({ parts: [["on", `  ${text}`]] }));
  if (there.length) return [];
  if (workspace.problem) {
    draft.isolate = false;
    return wrap(`读不出 repo 工作区：${clean(workspace.problem)}`, width - 2).map((text) => ({ parts: [["bad", `  ${text}`]] }));
  }
  const { url, branch, manifest } = workspace;
  const saved = settings();
  if (draft.mirror === undefined) {
    const last = saved.repoMirrors?.[url] ?? saved.repoMirror ?? "";
    draft.mirror = last && checkMirror(last, url).ok ? last : ""; // never a bad one without telling
  }
  // A mirror picked in the directory browser, see browse().
  if (draft.picker && browsing?.member !== draft.picker) {
    const { picked } = draft.picker;
    if (picked !== undefined) {
      draft.mirror = picked;
      if (checkMirror(picked, url).ok) saveSettings({ repoMirrors: { ...saved.repoMirrors, [url]: picked }, repoMirror: picked });
    }
    delete draft.picker;
  }
  const toggle = () => (draft.isolate = !draft.isolate);
  const pick = () => {
    const from = draft.mirror || saved.repoMirror || dirname(workspace.root);
    // browse() starts at dir, and sets it only when the user chooses one; going back sets nothing.
    draft.picker = {
      name: "repo 镜像",
      picked: undefined,
      get dir() {
        return from;
      },
      set dir(value) {
        this.picked = value;
      },
    };
    browse(draft.picker);
  };
  const note = draft.isolate
    ? `团队在独立的 repo 工作区里，按领导工作区的 manifest（${clean(url)} ${clean(branch)} ${clean(manifest)}）同步，每个项目开分支 team/${clean(draft.team)}；同步完才打开成员。`
    : `团队和领导共用这个目录。${shared ? "别的团队也在这个工作区里，建议隔离。" : ""}`;
  const rows = [
    { parts: [["dim", "  📦 "], [draft.isolate ? "on" : "text", "repo 工作区隔离"]], right: [[draft.isolate ? "onButton" : "offButton", draft.isolate ? " ✓ 已隔离 " : " 隔离 "], ["text", " "]], act: toggle, rightAct: toggle },
    ...wrap(note, width - 4).map((text) => ({ parts: [["dim", `    ${text}`]], act: toggle })),
  ];
  draft.badMirror = false;
  if (!draft.isolate) return rows;
  const { mirror } = draft;
  const { ok, note: why } = mirror ? checkMirror(mirror, url) : { ok: true, note: "" };
  draft.badMirror = !ok;
  const hint = mirror ? why : "没选镜像：从服务器完整下载，更慢、更占空间";
  return [
    ...rows,
    { parts: [["dim", "    镜像 "], [mirror ? (ok ? "text" : "bad") : "dim", mirror ? clean(home(mirror)) : "未选择"]], right: [["offButton", mirror ? " 不用镜像 " : " 选择 "], ["text", " "]], act: pick, rightAct: mirror ? () => (draft.mirror = "") : pick },
    ...wrap(hint, width - 6).filter(Boolean).map((text) => ({ parts: [[ok ? "dim" : "bad", `      ${text}`]], act: pick })),
  ];
}

// The repo workspaces that are being made for teams, see team.mjs: one card each.
const syncStatus = new Map(); // job id -> what a click did, or why it failed
async function syncAction(id) {
  syncStatus.set(id, "正在处理…");
  draw();
  syncStatus.set(id, await withInput(["team", "cancel", id], ""));
  draw();
}
function syncRows(width) {
  const STEPS = { init: "初始化", sync: "同步", start: "开分支", open: "打开成员" };
  return loadJobs(server).flatMap(({ id, team, status, step, progress, error, path, log }) => {
    const done = status === "failed" || status === "canceled";
    const said = syncStatus.get(id);
    const rows = [
      status === "syncing"
        ? { parts: [["text", "📦 "], ["bold", `「${clean(team)}」`], ["wait", `同步工作区 ${STEPS[step] ?? clean(step)} ${clean(progress ?? "")}`]], right: [["offButton", " 取消 "]], rightAct: () => syncAction(id) }
        : status === "opening"
          ? { parts: [["text", "📦 "], ["bold", `「${clean(team)}」`], ["wait", "正在打开成员"]] }
          : { parts: [["text", "📦 "], ["bold", `「${clean(team)}」`]], right: [["offButton", " 关闭 "]], rightAct: () => syncAction(id) },
      ...(done ? wrap(status === "canceled" ? "已取消" : `同步失败：${clean(error)}`, width - 6).map((text) => ({ parts: [["bad", text]] })) : []),
      ...(done ? wrap(`工作区 ${clean(home(path))}，日志 ${clean(home(log))}`, width - 6).map((text) => ({ parts: [["dim", text]] })) : []),
      ...(said ? wrap(said, width - 6).map((text) => ({ parts: [[said.startsWith("正在") ? "wait" : "bad", text]] })) : []),
    ];
    return frame(rows, done ? "bad" : "wait", "card");
  });
}

function buildTeam(proposal, height, width) {
  const { there = [], dir } = proposal; // there: names of those who are in the team already
  if (!drafts.has(proposal.id)) drafts.set(proposal.id, { team: proposal.team ?? basename(dir), members: proposal.members.map((member) => ({ dir, ...member, on: true, access: defaultAccess() })) });
  const draft = drafts.get(proposal.id);
  draft.isolate ??= Boolean(proposal.isolate ?? proposal.shared); // suggested when another team works in the same repository
  const { team, members } = draft;
  const chosen = members.filter(({ on }) => on);
  // The lead is the team lead that only coordinates, if there is one, and else the architect.
  const coordinator = members.find((member) => member.coordinator);
  for (const member of members) member.lead = !there.length && member === (coordinator ?? members.find(({ architect }) => architect));
  const builtIn = expertList.find(({ name }) => name === COORDINATOR);
  const addCoordinator = () => {
    const at = members.findIndex(({ architect }) => architect) + 1;
    members.splice(at, 0, { name: COORDINATOR, expert: COORDINATOR, coordinator: true, type: installed.includes(builtIn.type) ? builtIn.type : installed[0], role: builtIn.role, dir, on: true, access: builtIn.access || defaultAccess() });
  };
  const busy = teamStatus.startsWith("正在");
  const top = [{ ...back, act: () => (deciding = undefined) }, {}, heading(there.length ? "团队加人申请" : "组队申请", 0, [["onCount", `${chosen.length}`], ["dim", ` / ${members.length} 人 `]])];
  const body = [
    there.length
      ? { parts: [["text", "  团队 "], ["bold", team]] }
      : { parts: [["text", "  团队 "], ["bold", team]], right: [["offButton", " 改团队名 "], ["text", " "]], act: (row) => changeText(draft, "team", row), rightAct: (row) => changeText(draft, "team", row) },
    ...(there.length ? wrap(`已有 ${there.map(clean).join("、")}`, width - 2).map((text) => ({ parts: [["dim", `  ${text}`]] })) : []),
    { parts: [["dim", "  领导 "], ["text", withoutSession(clean(proposal.from))]] },
    {
      // The new default applies to this proposal, too.
      parts: [["dim", "  默认 "], ...choices(defaultAccess(), (level) => {
        setDefaultAccess(level);
        for (const member of members) member.access = level;
      }, "")],
    },
    ...wrap(`目录 ${clean(home(dir))}`, width - 2).map((text) => ({ parts: [["dim", `  ${text}`]] })),
    ...(proposal.workspace ? repoIsolation(proposal, draft, width) : isolation(proposal, draft, width)),
    ...wrap(clean(proposal.goal), width - 2).map((text) => ({ parts: [["text", `  ${text}`]] })),
    {},
    ...members.flatMap((member) => memberCard(member, width, member.architect ? undefined : () => members.splice(members.indexOf(member), 1))),
    ...(!there.length && !coordinator && builtIn && members.length < 4 ? [{ parts: [["button", " ＋ 加专门的组长 "]], act: addCoordinator }] : []),
    ...(members.length + there.length < 4 ? [{ parts: [["button", " ＋ 加一个成员 "]], act: () => members.push({ name: `成员${members.length + 1}`, type: installed[0], role: "", dir, on: true, access: defaultAccess() }) }] : []),
  ];
  // What has to be corrected first; a click on the hint does that.
  const noRole = chosen.find(({ role }) => !role);
  const noDirectory = chosen.find(({ dir }) => !isDirectory(dir));
  const missing = noRole ? `${noRole.name} 还没有职责，点这里填写` : noDirectory ? `${noDirectory.name} 的目录不存在，点这里修改` : draft.badMirror ? "镜像不对，点镜像行重选或点‘不用镜像’" : "";
  const correct = noRole ? (row) => changeText(noRole, "role", row) : noDirectory && (() => browse(noDirectory));
  const status = teamStatus || missing || "点名字选择或取消，点 ✕ 删除。每个成员都会消耗额度";
  const bottom = [
    ...wrap(status, width - 2).slice(0, 3).map((text) => ({ parts: [[busy || missing ? "wait" : teamStatus ? "bad" : "dim", `  ${text}`]], act: !teamStatus && correct ? correct : undefined })),
    busy
      ? {}
      : { parts: [["offButton", "   拒绝   "]], act: () => settle(proposal.id, "refuse"), right: chosen.length && !missing ? [["onButton", `   打开 ${chosen.length} 个   `]] : [["offButton", "   打开   "]], rightAct: () => chosen.length && !missing && settle(proposal.id, "open", draft) },
  ];
  const room = Math.max(height - top.length - bottom.length - 1, 1);
  const last = Math.max(body.length - room, 0);
  scrolled = Math.min(Math.max(scrolled, 0), last);
  scroll = (step) => (scrolled += step * 3);
  if (last) top[0] = { ...top[0], right: [["dim", scrolled < last ? "滚轮查看更多 ↓ " : "↑ "]] };
  return [...top, ...body.slice(scrolled, scrolled + room), {}, ...bottom].slice(0, height);
}
async function changeLimit(key, row) {
  const text = await edit(String(limits()[key]), row);
  if (text === null) return;
  const number = Number(text.trim());
  if (!/^\d+$/.test(text.trim()) || (key === "minutes" && number < 1)) settingStatus = key === "minutes" ? "计数时长要填 1 以上的整数" : "要填整数，0 表示不限制";
  else {
    saveSettings({ limits: { ...limits(), [key]: number } });
    settingStatus = "已保存，下一条消息起生效";
  }
  draw();
}

async function clearCounts() {
  settingStatus = (await run(script, ["reset"])) === null ? "清零失败" : "已清零";
  [counted, limited] = [0, ""];
}

// Whether leaders may answer the confirmation boxes of their members, see prompts.mjs, and the
// last answers they gave.
const PROMPT_LEVELS = { notify: [" 只通知 ", "成员停在确认框上时通知领导，由你去回答"], low: [" 低风险 ", "领导可代答低风险的：信任团队自己的工作区、内容已信任过的钩子"], all: [" 全部 ", "领导可代答所有确认框，每次都会通知你"] };
function promptRows(width) {
  const saved = settings().prompts;
  const level = saved in PROMPT_LEVELS ? saved : "notify";
  const answers = read("prompt-answers.jsonl").split("\n").filter(Boolean).slice(-3).map((line) => parse(line, {})).reverse();
  return [
    {},
    { parts: [["bold", "  成员确认框"]] },
    { parts: [["text", "  "], ...Object.entries(PROMPT_LEVELS).flatMap(([key, [name]], i) => [...(i ? [["text", " "]] : []), [key !== level ? "offButton" : key === "all" ? "warnButton" : "onButton", name, () => saveSettings({ prompts: key })]])] },
    ...wrap(PROMPT_LEVELS[level][1], width - 2).map((line) => ({ parts: [["dim", `  ${line}`]] })),
    ...answers.flatMap(({ time = "", by, team, member, choice, option = "", result }) =>
      wrap(`${time.slice(11, 16)} ${by} 代答 ${team}:${member} → ${choice}. ${option}${result === "ok" ? "" : "（失败）"}`, width - 4).map((line, i) => ({ parts: [[result === "ok" ? "dim" : "bad", `  ${i ? "  " : ""}${line}`]] })),
    ),
  ];
}

function buildSettings(height, width) {
  const { minutes, teamMessages, messages } = limits();
  const most = (count) => (count ? `${count} 条 ` : "不限制 ");
  const limit = (title, value, key) => ({ parts: [["text", `  ${title}`]], right: [["bold", value], ["offButton", " 改 "]], act: (row) => changeLimit(key, row), rightAct: (row) => changeLimit(key, row) });
  const [style, , , text] = LEVELS[defaultAccess()];
  const list = [
    { ...back, act: () => ((configuring = false), (settingStatus = "")) },
    {},
    heading("设置", 0),
    {},
    { parts: [["bold", "  消息上限"]] },
    ...wrap("两个 agent 之间，一段时间内最多互发几条消息。Team：同一团队，含领导；Other：其余", width - 2).map((line) => ({ parts: [["dim", `  ${line}`]] })),
    {},
    limit("计数时长", `${minutes} 分钟 `, "minutes"),
    limit("Team", most(teamMessages), "teamMessages"),
    limit("Other", most(messages), "messages"),
    { parts: [["dim", "  填 0 表示不限制"]] },
    {},
    { parts: [["text", "  正在计数 "], ["bold", String(counted)], ["text", " 对"]], right: [["offButton", " 清零 "]], rightAct: clearCounts },
    ...(limited ? [...wrap(`⚠ ${limited} 已到上限`, width - 2), "清零后才能继续"].map((line) => ({ parts: [["bad", `  ${line}`]] })) : []),
    ...(settingStatus ? wrap(settingStatus, width - 2).map((line) => ({ parts: [[/失败|要填/.test(settingStatus) ? "bad" : "good", `  ${line}`]] })) : []),
    {},
    { parts: [["bold", "  组队默认权限"]] },
    { parts: [["text", "  "], ...choices(defaultAccess(), setDefaultAccess)] },
    { parts: [[style, `  ${text}`]] },
    ...promptRows(width),
  ];
  const last = Math.max(list.length - height, 0);
  scrolled = Math.min(Math.max(scrolled, 0), last);
  scroll = (step) => (scrolled += step * 3);
  return list.slice(scrolled, scrolled + height);
}

const proposals = () => (parse(read("queue.json"), {}).proposals ?? []).filter(({ tmux }) => tmux === server);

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

const statusOf = (entry) => ({ delivered: ["good", "✓", "sent"], queued: ["wait", "…", "queued"], expired: ["bad", "✗", "expired"] })[entry.status] ?? ["bad", "✗", "failed"];

// Copy the message as it was sent, without the line breaks of this narrow pane. tmux passes it
// on to the clipboard of the terminal, also over SSH.
function copyMessage(text) {
  const child = spawn("tmux", ["load-buffer", "-w", "-"], { stdio: ["pipe", "ignore", "ignore"] });
  const done = (ok) => {
    copied = ok ? " ✓ 已复制 " : " ✗ 复制失败 ";
    draw();
    setTimeout(() => ((copied = ""), draw()), 2000);
  };
  child.on("error", () => done(false));
  child.on("exit", (code) => done(code === 0));
  child.stdin.on("error", () => {});
  child.stdin.end(text);
}

function buildMessage(height, width) {
  const entry = history.get(opened);
  const [style, mark, status] = statusOf(entry);
  const bar = [entry.type in typeNames ? entry.type : "text", "▎"];
  const top = [
    { parts: [bar, ["title", `${typeNames[entry.type] ?? "消息"} #${entry.id}`], ["dim", entry.replyTo ? `  回答 #${entry.replyTo}` : ""]], right: [[style, `${mark} ${status} `]] },
    { parts: [bar, ["dim", "从 "], ...colored(clean(entry.from))] },
    { parts: [bar, ["dim", "到 "], ...colored(clean(entry.to))] },
    { parts: [bar, ["dim", new Date(entry.time).toLocaleString("sv-SE")]] },
    ...(entry.detail ? wrap(clean(entry.detail), width - 1).map((text) => ({ parts: [bar, ["bad", text]] })) : []),
  ];
  const lines = [...top.map((row) => ({ ...row, base: "card" })), {}, ...markdown(String(entry.body ?? "").trimEnd(), width - 1)];
  const room = Math.max(height - 2, 1);
  const last = Math.max(lines.length - room, 0);
  scrolled = Math.min(Math.max(scrolled, 0), last);
  scroll = (step) => (scrolled += step * 3);
  const more = last ? `${scrolled + 1}-${Math.min(scrolled + room, lines.length)}/${lines.length} 行` : "";
  return [{ parts: [...back.parts, ["dim", ` ${more}`]], right: [["button", copied || " 复制全文 "]], rightAct: () => copyMessage(String(entry.body ?? "").trimEnd().replace(/[^\P{C}\n\t\u200d]/gu, "")) }, {}, ...lines.slice(scrolled, scrolled + room)].slice(0, height);
}

// On the title of 等待回复: empties the list after a second click.
// TODO when merged with the new style (docs/sidebar-design.md): button("danger", "! Clear").
let clearing = false;
function clearWaitingButton(count) {
  if (!count) return (clearing = false), {};
  const act = async () => {
    if (!clearing) return void (clearing = true);
    clearing = false;
    await run(script, ["clear-waiting"]);
    draw();
  };
  return { right: [["text", " "], ["warnButton", clearing ? " ! Clear? " : " ! Clear "], ["text", " "]], rightAct: act };
}

function build(height, width) {
  const state = parse(read("queue.json"), {});
  const here = (entry) => entry.tmux === server;
  const jobs = (state.jobs ?? []).filter(here);
  const questions = (state.questions ?? []).filter((question) => here(question) && question.delivered && !question.answered && !question.superseded);
  // Who asks whom; a session that both share is shown once, and this session not at all.
  // With another machine, only its name is shown; the full names are in the message itself.
  const route = (entry) => {
    let [from, to] = [clean(entry.from), clean(entry.to)];
    if (from.includes("/") !== to.includes("/")) [from, to] = [from, to].map(withoutSession);
    const place = from.slice(0, from.indexOf(":") + 1);
    if (place && to.startsWith(place)) {
      to = to.slice(place.length);
      if (place === `${session}:`) from = from.slice(place.length);
    }
    return [...colored(from), ["dim", " → "], ...colored(to)];
  };
  const out = [];
  const section = (title, count, right, act) => {
    if (out.length) out.push({});
    out.push({ ...heading(title, count, right), act });
  };
  // Agents below their session and window. Those of another machine cannot be clicked.
  // A session that is open in a pane here through SSH leads to that pane.
  const tree = (list, indent, doors) => {
    const local = !doors;
    for (const group of new Set(list.map((agent) => agent.session))) {
      const members = list.filter((agent) => agent.session === group);
      const current = local && group === session;
      const door = doors?.get(group);
      out.push({ pane: door?.pane, parts: [["rule", indent], ["text", current ? "🚀 " : "📁 "], [current ? "bold" : "text", group]], right: door ? [["link", `↗ 窗口 ${door.window} 面板 ${door.index}`], ["text", " "]] : [["dim", current ? " current " : ""]] });
      const rows = (agents, indent) =>
        agents.forEach((agent, index) => {
          const { pane, state, kind, name, host, role, leader } = agent;
          const [style, mark, quiet, text] = states[state] ?? ["dim", "·", "dim", state]; // another machine may have a newer version
          const branch = index === agents.length - 1 ? "└ " : "├ ";
          out.push({ base: state === "busy" ? "alert" : undefined, pane: local ? pane : door?.pane, parts: [["rule", `${indent}${branch}`], [style, `${mark} `], [kind, name], ["wait", titles(agent)], ["dim", host ? ` · ${clean(host)}` : ""]], right: [[quiet, ` ${text} `]] });
          if (role || (leader && local)) out.push({ act: local ? (row) => changeRole(agent, row) : undefined, parts: [["rule", `${indent}${index === agents.length - 1 ? "  " : "│ "}  `], ["dim", role || "✎ 写职责，例如听谁安排"]] });
        });
      const windows = [...new Set(members.map((agent) => agent.window))];
      windows.forEach((window, index) => {
        const inside = members.filter((agent) => agent.window === window).sort((a, b) => Boolean(b.lead) - Boolean(a.lead)); // the team lead first
        if (window === undefined) return rows(inside, indent);
        const last = index === windows.length - 1;
        const here = current && window.startsWith(`${ownWindow}:`);
        const { team } = inside[0];
        const isTeam = Boolean(team) && inside.every((agent) => agent.team === team);
        const key = `${group} ${team}`;
        const pause = local && isTeam && { right: [["dim", here ? " here" : ""], ["link", " 暂停 "]], rightAct: () => ([pausing, paused] = [pausing === key ? "" : key, ""]) };
        out.push({ base: here ? "here" : undefined, pane: local ? inside[0].pane : door?.pane, parts: [["rule", `${indent}${last ? "└ " : "├ "}`], ["text", isTeam ? "👥 " : "🪟 "], [here ? "bold" : "text", window]], right: [["dim", here ? " here " : ""]], ...pause });
        if (pause && pausing === key) out.push(...pauseRows(team, inside, width));
        // Nobody works and nobody waits for the user: say so, because then only the user can go on.
        if (pause && inside.every((agent) => agent.state === "ready")) out.push({ parts: [["rule", `${indent}${last ? "  " : "│ "}`], ["wait", "💤 全队待命，等你派任务"]] });
        if (local && isTeam && teamIds.has(team)) out.push(...planRows(teamIds.get(team), `${indent}${last ? "  " : "│ "}`, width));
        rows(inside, `${indent}${last ? "  " : "│ "}`);
      });
    }
  };
  const card = (entry, time, late) => [
    { base: "card", pane: entry.target, parts: [["wait", `▎#${entry.id} `], ...route(entry)], right: [[late ? "bad" : "dim", ` ${ago(time)} `]] },
    { base: "card", pane: entry.target, parts: [["wait", "▎"], ["dim", preview(entry.body ?? history.get(entry.id)?.body)]], right: [["dim", " "]] },
  ];

  out.push(...syncRows(width));
  for (const { id, from, goal, team, there, members } of proposals()) {
    const rows = [
      { parts: [["wait", there?.length ? "团队加人 " : "组队申请 "], ["bold", clean(team ?? withoutSession(clean(from)))]], right: [["wait", ` ${members.length} 人`]] },
      ...wrap(clean(goal), width - 6).slice(0, 2).map((text) => ({ parts: [["text", text]] })),
      { right: [["onButton", " 查看并决定 "]] },
    ];
    out.push(...frame(rows, "wait", "card", () => showTeam(id)));
  }
  const openSettings = () => ((configuring = true), (scrolled = 0));
  section("Agent", agents.length, [["button", " ⚙ 设置 "]]);
  out[out.length - 1].rightAct = openSettings;
  if (!agents.length) out.push({ parts: [["dim", "  没有打开的 agent"]] });
  tree(agents, " ");

  const closed = closedTeams();
  if (closed.length) {
    section("可恢复的团队", closed.length);
    const shown = closed.slice(0, 5);
    for (const team of shown) out.push(...closedTeamRows(team, width));
  }

  const allowed = machines.filter(({ on }) => on);
  section("其他机器", allowed.length, [["button", " ＋ 选择机器 "]], () => {
    choosing = true;
    scrolled = 0;
    trouble.clear();
    loadMachines().then(draw);
  });
  for (const { name: host } of allowed) {
    const { list, problem } = remote[host] ?? {};
    const there = parseAgents(list ?? "");
    const known = list !== undefined;
    out.push({ parts: [["text", " 💻 "], ["bold", clean(host)]], right: [problem ? ["bad", " off "] : !known ? ["wait", " … "] : ["good", there.length ? " on " : " 没有 agent "]] });
    if (problem) for (const text of explain(clean(problem), width - 4).slice(0, 3)) out.push({ parts: [["dim", `   ${text}`]] });
    else tree(there, "   ", doorsTo(host));
  }

  section("等待回复", questions.length, questions.length ? [] : [["dim", "没有 "]]);
  Object.assign(out.at(-1), clearWaitingButton(questions.length));
  for (const question of questions) out.push(...card(question, question.delivered, question.reminded));

  if (jobs.length) {
    section("排队中", jobs.length);
    for (const job of jobs) out.push(...card(job, job.created));
  }

  // Leave room for at least one message below the parts that stay in place.
  // Folded, keep the title and the hint about the limit, so that no failure is hidden.
  const reserve = messagesOpen ? (history.size ? 5 : 0) : 2 + (limited ? wrap(`⚠ ${limited} 已到消息上限`, width - 2).length + 1 : 0);
  if (out.length > height - reserve) out.length = Math.max(height - reserve, 0);
  const entries = [...history.values()].reverse();
  const page = Math.max(Math.floor((height - out.length - 1) / 4), 1);
  const last = Math.max(entries.length - page, 0);
  const start = first === undefined ? 0 : Math.min(Math.max(entries.findIndex(({ id }) => id === first), 0), last);
  const failed = entries.slice(0, 20).filter(({ status }) => status === "failed" || status === "expired").length;
  const right = [...(failed ? [["bad", ` ✗ ${failed} `]] : []), ["dim", messagesOpen ? " ▾ " : " ▸ "]];
  section("最近消息", history.size, right, () => ((messagesOpen = !messagesOpen), (first = undefined)));
  if (messagesOpen && start) out[out.length - 1].parts.push(["wait", `↑ ${start} 条更新的 `, () => (first = undefined)]);
  if (limited) out.push(...[...wrap(`⚠ ${limited} 已到消息上限`, width - 2), "点这里处理"].map((text) => ({ parts: [["bad", `  ${text}`]], act: openSettings })));
  if (!messagesOpen) return out.slice(0, height);
  scroll = (step) => {
    const next = Math.min(Math.max(start + step, 0), last);
    first = next ? entries[next].id : undefined;
  };
  if (!history.size) out.push({ parts: [["dim", "  还没有消息"]] });
  for (const entry of entries.slice(start)) {
    if (out.length >= height) break;
    const [style, mark] = statusOf(entry);
    const failed = entry.status === "failed" || entry.status === "expired";
    const bar = [failed ? "bad" : entry.type in typeNames ? entry.type : "text", "▎"];
    const time = new Date(entry.time).toLocaleString("sv-SE");
    const today = time.slice(0, 10) === new Date().toLocaleString("sv-SE").slice(0, 10);
    const act = () => {
      opened = entry.id;
      scrolled = 0;
    };
    out.push(
      { base: "card", act, parts: [bar, [style, `${mark} `], ["text", `#${entry.id} `], [bar[0], typeNames[entry.type] ?? "消息"]], right: [["dim", ` ${today ? time.slice(11, 16) : time.slice(5, 16)} `]] },
      { base: "card", act, parts: [bar, ...route(entry)], right: [["dim", " "]] },
      { base: "card", act, parts: [bar, [failed ? "bad" : "dim", failed ? clean(entry.detail) : preview(entry.body)]], right: [["dim", " "]] },
      {},
    );
  }
  return out.slice(0, height);
}

// The pairs that agent-msg.sh counts, as "@agent_msg_<pane>_<pane> <start> <marks>".
async function loadCounts() {
  const options = await run("tmux", ["show-options", "-g"]);
  if (options === null) return;
  const lines = options.split("\n");
  counted = lines.filter((text) => /^@agent_msg_\d+_\S+ \S/.test(text)).length;
  limited = clean((await run("tmux", ["show-options", "-gqv", "@agent_msg_limited"])) ?? "").trim();
}

let shown = "";
function draw() {
  const { columns = 36, rows: height = 24 } = process.stdout;
  loadHistory();
  if (!history.has(opened)) opened = undefined;
  scroll = () => {};
  const proposal = deciding !== undefined && proposals().find(({ id }) => id === deciding);
  if (!proposal) deciding = browsing = picking = undefined;
  rows = picking ? buildExperts(height, columns - 1) : browsing ? buildBrowser(proposal.dir, height, columns - 1) : proposal ? buildTeam(proposal, height, columns - 1) : (choosing ? buildMachines : opened !== undefined ? buildMessage : configuring ? buildSettings : planning ? buildPlan : build)(height, columns - 1);
  const floor = `\x1b[${color.floor}m`; // also behind the last column and below the rows
  const screen = `\x1b[H${rows.map((row) => `${line(row, columns - 1)}${floor}\x1b[K\x1b[0m`).join("\r\n")}${floor}\x1b[J\x1b[0m`;
  if (screen !== shown) process.stdout.write(screen);
  shown = screen;
}

// After an update, such as a git pull, start again in the same pane. Wait until the files
// stay the same for one round, because an update replaces them one by one.
const codeVersion = () => {
  try {
    return ["sidebar.mjs", "markdown.mjs"].map((name) => statSync(join(dirname(script), name)).mtimeMs).join();
  } catch {
    return "";
  }
};
const startedWith = codeVersion();
let lastVersion = startedWith;
async function reloadAfterUpdate() {
  const version = codeVersion();
  const settled = version && version === lastVersion;
  lastVersion = version;
  if (settled && version !== startedWith) await run("tmux", ["respawn-pane", "-k", "-t", own]);
}

// Whether the pane no longer runs this program: it was closed, or respawned after an update.
// tmux starts the program directly, or through strace and the like.
const notOurs = (panePid) => panePid !== String(process.pid) && panePid !== String(process.ppid);
const paneGone = async () => {
  const info = await run("tmux", ["display-message", "-p", "-t", own, "#{pane_id}\t#{pane_pid}"]);
  const [pane, panePid] = (info ?? "").trimEnd().split("\t");
  return pane !== own || notOurs(panePid);
};

// A tmux command can fail once, such as when tmux is slow, so only give up after
// QUIT_ROUNDS rounds in a row. Returns whether to quit.
let failedRounds = 0;
async function shouldQuit(info) {
  if (info !== null && notOurs(info.trimEnd().split("\t")[6])) return true;
  failedRounds = info === null ? failedRounds + 1 : 0;
  if (failedRounds >= QUIT_ROUNDS) return paneGone();
  return false;
}

// Left alone in its window, the sidebar stays, and its label says how to close it. The names
// are those of open_sidebar in agent-msg.sh. tmux is only asked when this changes.
let wasAlone = false;
async function markAlone(alone) {
  if (alone === wasAlone) return;
  const done = await run("tmux", ["set-option", "-p", "-t", own, "@pane_name", alone ? "🤖 AI中心 · q 收起" : "🤖 AI中心"]);
  if (done !== null) wasAlone = alone; // else the next round tries again
}

// A window narrower than the sidebar squeezes it to a column or so. When the window grows
// again, tmux leaves it that narrow or shares out the new width, so set the width again.
let squeezed = false;
async function restoreWidth(paneWidth, windowWidth) {
  const width = Number(paneWidth);
  if (width < 12) squeezed = true;
  if (!squeezed || Number(windowWidth) < 56) return;
  squeezed = false;
  if (width !== SIDEBAR_WIDTH) await run("tmux", ["resize-pane", "-t", own, "-x", String(SIDEBAR_WIDTH)]);
}

async function refresh() {
  try {
    await reloadAfterUpdate();
    const info = await run("tmux", ["display-message", "-p", "-t", own, "#{window_panes}\t#{socket_path},#{pid},0\t#{window_index}\t#{session_name}\t#{pane_width}\t#{window_width}\t#{pane_pid}"]);
    if (await shouldQuit(info)) quit();
    if (info === null) return; // try again next round
    let panes, paneWidth, windowWidth;
    [panes, server, ownWindow, session, paneWidth, windowWidth] = info.trimEnd().split("\t");
    await markAlone(panes === "1");
    await restoreWidth(paneWidth, windowWidth);
    // Nobody sees a window in the background, so leave the agents alone meanwhile.
    const visible = await run("tmux", ["display-message", "-p", "-t", own, "#{&&:#{window_active},#{session_attached}}"]);
    if (visible?.trim() !== "0" || !shown) {
      const list = await run(script, ["list", "--all"]);
      if (!working.size && Date.now() - machinesTime > MACHINES_MS) {
        machinesTime = Date.now();
        await loadMachines();
      }
      const allowed = machines.filter(({ on }) => on).map(({ name }) => name);
      remote = allowed.length ? parse((await daemon(["hosts", ...allowed])) ?? "", {}) : {};
      if (list !== null) agents = parseAgents(list);
      await loadVisits();
      await loadOpenTeams();
      await loadCounts();
      agents.sort((a, b) => (b.session === session) - (a.session === session)); // this session first
      draw();
    }
  } catch {
    // skip this round; the next one tries again
  } finally {
    setTimeout(refresh, REFRESH_MS);
  }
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
  // A click counts when the button is released, so that dragging can select text.
  const press = data.match(/\x1b\[<0;\d+;(\d+)M/);
  if (press) pressed = press[1];
  const release = data.match(/\x1b\[<0;(\d+);(\d+)m/);
  const click = release && release[2] === pressed && release;
  if (release) pressed = 0;
  const row = (click && rows[click[2] - 1]) || {};
  let column = 1;
  for (const [style, text, choose] of row.parts ?? []) {
    const width = widthOf([[style, text]]);
    if (choose && click[1] >= column && click[1] < column + width) {
      choose();
      return draw();
    }
    column += width;
  }
  if (row.rightAct && click[1] >= process.stdout.columns - widthOf(row.right)) {
    row.rightAct(click[2] - 1);
    return draw();
  }
  if (opened !== undefined && (click || data === "\x1b")) {
    opened = undefined;
    return draw();
  }
  const { pane, act } = row;
  if (act) {
    act(click[2] - 1);
    draw();
  }
  if (pane?.startsWith("%")) run("tmux", ["switch-client", "-t", pane]);
});
// Drawing at an odd size must not end the sidebar; the next resize or round draws again.
function safeDraw() {
  try {
    draw();
  } catch {
    shown = "";
  }
}
process.stdout.on("resize", () => {
  shown = "";
  safeDraw();
});
// Writing fails once the pane is gone; otherwise the next draw writes again.
process.stdout.on("error", async () => {
  if (await paneGone()) quit();
});
process.on("SIGTERM", quit);
// tmux also sends a hangup when a client leaves, so check that the pane is really gone.
process.on("SIGHUP", async () => {
  if (await paneGone()) quit();
});
refresh();
