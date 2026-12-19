#!/usr/bin/env node
// Narrow tmux pane that shows what agent-msg is doing: which agents can take a message,
// questions without an answer, queued messages, and the latest history. It only reads the
// files of daemon.mjs. "agent-msg sidebar" opens and closes it. It also lets the user choose
// the other machines, and decide about a team that an agent proposes (see team.mjs).
import { execFile, spawn } from "node:child_process";
import { existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join, resolve as resolvePath } from "node:path";
import { fileURLToPath } from "node:url";
import { clean, color, line, markdown, plain, plainColors, preview, widthOf, wrap, wrapText } from "./markdown.mjs";
import { readSettings, settingsFile } from "./common.mjs";
import { updateJson, writeAtomic } from "./state-io.mjs";
import { freeSpace, loadJobs } from "./repo.mjs";
import { buildMirrors, buildRecipe, mirrorsOpen, recipeFor, repoProposalRows, repoRows } from "./repo-view.mjs";
import { clearConfirm, evolveCards, evolveCount, evolveLeftOver, evolveLink, evolveNotice, evolveTabs } from "./retro-view.mjs";
import { reviewingNow } from "./reviewing.mjs";
import { memberModelCell, modelPayload, modelsSection } from "./sidebar-models.mjs";
import { SQUEEZED_WIDTH } from "./size.mjs";

const script = join(dirname(realpathSync(fileURLToPath(import.meta.url))), "agent-msg.sh");
const stateDir = process.env.AGENT_MSG_STATE_DIR || join(process.env.XDG_STATE_HOME || join(homedir(), ".local/state"), "agent-msg");
const own = process.env.TMUX_PANE;
const REFRESH_MS = 1000;
const QUIT_ROUNDS = 3; // rounds in a row that must say the sidebar is not needed
const SIDEBAR_WIDTH = 36; // as in agent-msg.sh
const MACHINES_MS = 10000; // how often to read the chosen machines, which rarely change
// Every emoji of the sidebar; only these, because each of them is 2 columns wide everywhere
// (Emoji_Presentation). Words say the rest, so that it reads without colors, too.
const ICONS = {
  session: "💼", currentSession: "🚀", window: "🪟", hereWindow: "📍", team: "👥",
  idle: "🟢", work: "⏳", wait: "🔔", unknown: "❔",
  plan: "📋", todo: "⬜", doing: "⏳", done: "✅", blocked: "⛔",
  git: "🌿", dir: "📂", subdir: "📁", up: "🔼", role: "🎯", expert: "🎓",
  machine: "💻", on: "🟢", off: "⚪", connecting: "⏳", error: "❌",
  sent: "✅", queued: "⏳", expired: "⌛", failed: "❌",
  question: "❓", reply: "💬", notice: "📢", user: "👤",
  settings: "🔧", add: "➕", remove: "➖", back: "🔙", copy: "📎", edit: "📝",
  reset: "🔄", resume: "🔁", refuse: "🚫", open: "🚀",
  ask: "🔒", auto: "🤖", full: "🔓",
  lead: "⭐", arch: "📐", owner: "👑",
  history: "📜", proposal: "📨", idleTeam: "💤", checked: "✅", unchecked: "⬜", limit: "💬",
  repo: "📦", mirror: "🪞", sync: "📥", center: "🤖", planning: "📥", background: "🌀",
  prompts: "🙋", lowRisk: "🤝", retro: "🌱", retroList: "🔍", browsing: "📖", reviewing: "🛂",
};
// An agent that is busy waits for the user: a dialog is open, or somebody is typing. "bg" is idle at
// its prompt while commands run in the background, such as tests; it takes messages.
// "browsing" shows a read-only view over its input box, such as the transcript of Codex: it takes
// no messages until the user leaves it. "reviewing" waits for the review of a command in Codex,
// with no time: the one that Codex shows is that of the whole turn (#1577), see reviewing.mjs.
const states = { ready: ["good", ICONS.idle, "dim", "idle"], working: ["question", ICONS.work, "question", "work"], busy: ["wait", ICONS.wait, "wait", "wait"], bg: ["question", ICONS.background, "question", "bg"], browsing: ["bad", ICONS.browsing, "bad", "browse"], reviewing: ["wait", ICONS.reviewing, "wait", "reviewing"] };
// Why a pane cannot take messages, see "undeliverable" in daemon.mjs.
const BLOCKED_WORDS = { browsing: "browsing", asks: "prompt" };

Object.assign(color, {
  on: "38;2;79;214;190", onCard: "48;2;27;61;69", onCount: "1;38;2;79;214;190",
  onButton: "1;38;2;27;29;43;48;2;79;214;190", warnButton: "1;38;2;27;29;43;48;2;255;199;119", offButton: "38;2;160;170;210;48;2;59;66;97",
  dangerButton: "1;38;2;27;29;43;48;2;255;117;127",
  claude: "38;2;255;150;108", codex: "38;2;100;200;230", agy: "38;2;192;153;255",
  question: "38;2;134;225;252", reply: "38;2;195;232;141", notice: "38;2;130;139;184", user: "38;2;192;153;255",
  // Depth comes from the layers behind the text, from the darkest up: the floor of the pane, bars
  // for headings and the window you are in, cards (see markdown.mjs), and warm rows that need you.
  // A shadow is a dark half block under a card.
  floor: "48;2;26;27;38", bar: "48;2;36;40;64", here: "48;2;30;54;72", alert: "48;2;58;49;40", shadow: "38;2;12;13;21", dangerCard: "48;2;60;34;44",
});
if (plain) plainColors();
const typeNames = { question: "question", reply: "reply", notice: "notice", user: "user" };
const typeLabel = (type) => (type in typeNames ? `${ICONS[type]} ${typeNames[type]}` : "message");

// When a row does not fit, its parts with a "step" give way in the order of that step: 1 the
// time, 3 the words of titles, 4 current and here, 5 the machine, 6 "Default" before the levels
// of access on the page of a proposal, 7 the words of secondary
// buttons, of the levels and of the tabs that are not chosen, 8 what a card can do without and
// the words of the chosen tab, 9 numbers above 9 in tabs, as "9+", 10 the spaces inside tabs,
// 11 without colors the number of failed messages in a tab, 12 the columns between tabs. A part with "short" is shown so
// instead, without it it goes; "then" lists the [step, short] that follow, for a part that
// shortens more than once. Names are cut last: a part marked with "name" is cut where it is,
// so that what comes after it stays; others lose their end.
const giving = (part, step, short) => Object.assign(part, { step, short });
const named = (part) => Object.assign(part, { name: true });
function compact(row, width) {
  let { parts = [], right = [] } = row;
  const over = () => widthOf(parts) + widthOf(right) - width;
  for (let step = 1; step <= 12 && over() > 0; step++) {
    const shorter = (part) => Object.assign([part[0], part.short, ...part.slice(2)], part.then?.length ? { step: part.then[0][0], short: part.then[0][1], then: part.then.slice(1) } : {});
    const give = (list) => list.flatMap((part) => (part.step !== step ? [part] : part.short === undefined ? [] : [shorter(part)]));
    [parts, right] = [give(parts), give(right)];
  }
  const at = parts.findIndex((part) => part.name);
  if (over() > 0 && at >= 0) {
    const [style, text, ...rest] = parts[at];
    const first = widthOf([["text", [...text][0] ?? ""]]) + 1; // its first character stays
    parts = parts.map((part, index) => (index === at ? [style, cut(text, Math.max(widthOf([part]) - over(), first)), ...rest] : part));
  }
  return { ...row, parts, right };
}

// kind: primary, secondary, danger (its label starts with "! "), warn, or on and off for a switch.
// "act" is what a click on the button does, when a row has more than one; see the mouse below.
const BUTTONS = { primary: "onButton", secondary: "offButton", danger: "dangerButton", warn: "warnButton", on: "onButton", off: "offButton" };
const BUTTON_STYLES = Object.fromEntries(Object.values(BUTTONS).map((style) => [style, true]));
const button = (kind, label, { icon = "", act } = {}) => {
  const shown = (text) => (plain ? `[${text}]` : ` ${text} `);
  const part = [BUTTONS[kind], shown(`${icon && `${icon} `}${label}`), ...(act ? [act] : [])];
  // Narrow, a secondary button keeps its icon, and a primary one its first word, or its icon
  // when it has one word. A dangerous one stays whole, so that its "?" is never lost.
  if (icon && kind === "secondary") giving(part, 7, shown(icon));
  else if (icon && kind === "primary") giving(part, 7, shown(label.includes(" ") ? `${icon} ${label.split(" ")[0]}` : icon));
  return part;
};
// The width of the pane, as the builders below get it, from which on it counts as wide.
const isWide = (width) => width + 1 >= 50;
// Notes are not wider than this, so that they stay easy to read in a wide pane.
const noteWidth = (width) => Math.min(width, 56);
// A text cut to a width, with "…" where it was cut.
function cut(text, width) {
  const size = (part) => widthOf([["text", part]]);
  if (size(text) <= width) return text;
  let shown = "";
  for (const char of text) {
    if (size(`${shown}${char}…`) > width) break;
    shown += char;
  }
  return `${shown}…`;
}
// At most "count" lines; the last one then holds the rest, which line() cuts with "…".
// Wrapped lines lost the space between two words, so it comes back there.
const clip = (lines, count) => (lines.length <= count ? lines : [...lines.slice(0, count - 1), lines.slice(count - 1).reduce((all, text) => {
  const next = text.trimStart();
  return `${all}${/[!-~]$/.test(all) && /^[!-~]/.test(next) ? " " : ""}${next}`;
})]);
// A path in lines that break after a "/", and inside a name only when it is too long.
function wrapPath(path, width) {
  const out = [""];
  for (const name of path.split(/(?<=\/)/)) {
    if (widthOf([["text", out.at(-1) + name]]) <= width) out[out.length - 1] += name;
    else if (widthOf([["text", name]]) <= width) out.push(name);
    else out.push(...wrap(name, width).filter((text, index) => index === 0 || text));
  }
  return out.filter((text, index) => index === 0 || text);
}
// A directory on one line: ~ for the home directory, and the middle left out where needed.
function shortPath(dir, width) {
  const path = clean(home(dir));
  const size = (text) => widthOf([["text", text]]);
  if (size(path) <= width) return path;
  // As many of the last names as fit.
  const names = path.split("/");
  for (let keep = names.length - 2; keep >= 1; keep--) {
    const middle = `${names[0]}/…/${names.slice(-keep).join("/")}`;
    if (size(middle) <= width) return middle;
  }
  let end = "";
  for (const char of [...path].reverse()) {
    if (size(`…${char}${end}`) > width) break;
    end = char + end;
  }
  return `…${end}`;
}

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
// What an agent is in its team, after its name: emoji, and in a wide pane their words.
const titles = ({ lead, architect, leader }, width) => {
  const found = [lead && [ICONS.lead, "lead"], architect && [ICONS.arch, "arch"], leader && [ICONS.owner, "owner"]].filter(Boolean);
  const short = found.length ? ` ${found.map(([icon]) => icon).join("")}` : "";
  if (!found.length || width + 1 < 44) return ["dim", short];
  return giving(["dim", ` ${found.map(([icon, word]) => icon + word).join(" ")}`], 3, short);
};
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
    // "bg:2": in the background, with the number of commands.
    const [state, background] = match?.[3].split(":") ?? [];
    if (match) found.push({ session: group, window, pane: match[1], kind: match[2], state, background, name: clean(name), host });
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
  working.set(name, on ? "connecting" : "stopping");
  draw();
  const error = await new Promise((resolve) => execFile(script, ["hosts", on ? "on" : "off", name], { timeout: 90000 }, (error, stdout, stderr) => resolve(error && (clean(stderr).replace(/^agent-msg: /, "") || "timeout"))));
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
  return text ? wrapText(text, width) : [];
}

// The title of a section or page, on a bar that starts with a stripe.
// A button on the right ends with its own space.
const heading = (title, count, right = []) => ({
  base: "bar",
  parts: [["title", "▌"], ["title", title], ["dim", count ? ` ${count}` : ""], ["text", " "]],
  right: right.length ? [["text", " "], ...right, ...(right.at(-1)[0] in BUTTON_STYLES ? [] : [["text", " "]])] : [],
});
const back = { parts: [button("secondary", "Back", { icon: ICONS.back })] };
// The hint at the top of a page that is longer than the pane.
const moreHint = (more) => [["dim", more ? "v more " : "^ top "]];

// A card taller than the room it has: its start and its end, with "⋯ N more lines" between them.
// The end starts at the first row marked "tail" (a note that asks for a second click, or the
// buttons), else at the last row inside the frame, so that the buttons can always be clicked.
function folded(card, room) {
  const rows = Object.keys(card.at(-1)).length ? card : card.slice(0, -1);
  if (rows.length <= room) return rows;
  const bottom = rows.findLastIndex((row) => row.parts?.[0]?.[1] === "╰");
  const marked = rows.findIndex((row) => row.tail);
  const from = marked > 0 ? marked : bottom > 1 ? bottom - 1 : rows.length - 1;
  const tail = rows.slice(from);
  const head = room - tail.length - 1;
  if (head < 0) return tail.slice(0, Math.max(room, 0)); // too low even for that: the buttons first
  const inside = rows[head - 1]?.parts?.[0]?.[1] === "│ " ? rows[head - 1] : tail[0];
  const boxed = inside.parts?.[0]?.[1] === "│ ";
  const hidden = from - head;
  const fold = boxed
    ? { base: inside.base, parts: [inside.parts[0], ["dim", `⋯ ${hidden} more lines`]], right: [inside.right.at(-1)] }
    : { parts: [["dim", `  ⋯ ${hidden} more lines`]] };
  return [...rows.slice(0, head), fold, ...tail];
}

// A frame around rows; a click anywhere on it does "act", unless the row has its own.
const frame = (rows, style, base, act) => [
  { base, act, parts: [[style, "╭"]], right: [[style, "╮"]], fill: "─", fillStyle: style },
  ...rows.map(({ parts = [], right = [], ...row }) => ({ base, act, ...row, parts: [[style, "│ "], ...parts], right: [...right, [style, " │"]] })),
  { base, act, parts: [[style, "╰"]], right: [[style, "╯"]], fill: "─", fillStyle: style },
  // The card stands on the floor; without colors, a shadow would be a bright line.
  plain ? {} : { parts: [["text", " "]], right: [["text", " "]], fill: "▀", fillStyle: "shadow" },
];

// One row for a machine, with its switch; why it failed below it, and a card while it asks.
function machineRows({ name, on }, width) {
  const busy = working.get(name);
  const problem = explain(trouble.get(name) ?? "", noteWidth(width) - 4);
  const confirm = asking === name;
  const act = busy ? undefined : on ? () => switchMachine(name, false) : () => (asking = confirm ? "" : name);
  if (confirm) {
    const rows = [
      { parts: [["bold", `Connect ${ICONS.machine} `], named(["bold", clean(name)]), ["bold", "?"]] },
      ...wrapText("需要时会在那里安装 agent-msg", noteWidth(width) - 4).map((line) => ({ parts: [["dim", line]] })),
      { parts: [button("secondary", "Cancel")], right: [button("primary", "Connect")], rightAct: () => switchMachine(name, true) },
    ];
    return frame(rows, "wait", "card", act);
  }
  const state = busy
    ? ["wait", ` ${ICONS.connecting} ${busy} `]
    : problem.length
      ? ["bad", ` ${ICONS.error} error `]
      : button(on ? "on" : "off", on ? "on" : "off", { icon: on ? ICONS.on : ICONS.off });
  return [
    { act, parts: [["text", ` ${ICONS.machine} `], [on || busy ? "bold" : "text", clean(name)]], right: [["text", " "], state] },
    ...problem.map((text) => ({ act, parts: [["bad", `    ${text}`]] })),
  ];
}

function buildMachines(height, width) {
  const cards = machines.flatMap((machine) => machineRows(machine, width));
  if (!cards.length) cards.push({ parts: [["dim", "  no machines"]] });
  const top = [
    { ...back, act: () => ((choosing = false), (asking = "")) },
    {},
    heading(`${ICONS.machine} Machines`, 0, [["onCount", `${machines.filter(({ on }) => on).length}`], ["dim", ` / ${machines.length}`]]),
    ...wrapText("来自 ~/.ssh/config，点一行切换", noteWidth(width) - 2).map((line) => ({ parts: [["dim", `  ${line}`]] })),
    {},
  ];
  const room = Math.max(height - top.length, 1);
  const last = Math.max(cards.length - room, 0);
  scrolled = Math.min(Math.max(scrolled, 0), last);
  scroll = (step) => (scrolled += step * 3);
  if (last) top[0] = { ...top[0], right: moreHint(scrolled < last) };
  return [...top, ...cards.slice(scrolled, scrolled + room)].slice(0, height);
}

// --- teams from before a restart ---

let openTeams = new Set(); // the ids of the teams that are open
let teamIds = new Map(); // name of an open team -> its id; names are unique in a tmux
let planning = ""; // the id of the team whose plan is shown instead
let reviving = ""; // the team whose card is open
let revived = ""; // what happens to it, or why that failed
let reviveBusy = false; // while the team is being opened
let forgetting = false; // the delete button waits for a second click
const closedTeams = () => parse(read("teams.json"), []).filter(({ id }) => !openTeams.has(id)).sort((a, b) => b.saved - a.saved);

async function loadOpenTeams() {
  const lines = ((await run("tmux", ["list-panes", "-a", "-F", "#{@team_id}\t#{@team_name}"])) ?? "").split("\n").map((text) => text.split("\t"));
  openTeams = new Set(lines.map(([id]) => id));
  teamIds = new Map(lines.filter(([id, name]) => id && name).map(([id, name]) => [name, id]));
}

// --- plans of teams, see update_team_plan in mcp.mjs ---

const PLAN_MARKS = { todo: ["dim", ICONS.todo], doing: ["question", ICONS.doing], done: ["good", ICONS.done], blocked: ["bad", ICONS.blocked] };
const STALE_MS = 30 * 60000;
const plans = () => parse(read("plans.json"), {});
const updatedAgo = (time) => (ago(time) === "now" ? "just now" : `${ago(time)} ago`);
const progressBar = (done, total, size = 5) => "▓".repeat(Math.round((done / total) * size)) + "░".repeat(size - Math.round((done / total) * size));

// A new task reached the team lead, which has not written a plan for it yet ("stale" in
// plans.json): the planning icon, "planning #12", and the time on the right. Narrow, the time goes first, then the
// number. No progress, steps, or "全部完成" of the old plan.
function planningRows(plan, start, inline, act) {
  const time = giving(["dim", ` ${updatedAgo(plan.stale.since)} `], 1);
  const parts = [...start, ["text", `${ICONS.planning} `], ["question", "planning"], giving(["dim", ` #${plan.stale.question}`], 2)];
  return { progress: { act, parts: [...parts, ...(inline ? [time] : [])], right: inline ? [] : [time] }, rows: [] };
}

// The progress of a team below it, or in a wide pane on its row ("inline"), and what happens now.
// A click shows the plan.
function planRows(id, indent, width, inline) {
  const plan = plans()[id];
  const act = () => ((planning = id), (scrolled = 0));
  const start = inline ? [["text", " "]] : [["rule", indent]];
  if (plan?.stale) return planningRows(plan, start, inline, act);
  if (!plan) return { progress: { act, parts: [...start, ["dim", `${ICONS.plan} no plan yet`]] }, rows: [] };
  const { steps, updated } = plan;
  const done = steps.filter(({ status }) => status === "done").length;
  const blocked = steps.some(({ status }) => status === "blocked");
  const stale = done < steps.length && Date.now() - updated > STALE_MS;
  const current = steps.find(({ status }) => status === "blocked") ?? steps.find(({ status }) => status === "doing");
  // A narrow pane leaves out the time first, and then the step below.
  const state = blocked ? ["bad", " blocked "] : stale ? ["wait", " stale "] : width + 1 >= 30 ? giving(["dim", ` ${updatedAgo(updated)} `], 1) : ["dim", ""];
  const progress = { act, parts: [...start, ["text", `${ICONS.plan} `], [blocked ? "bad" : "good", progressBar(done, steps.length)], ["text", ` ${done}/${steps.length}`], ...(inline ? [state] : [])], right: inline ? [] : [state] };
  const rows = [];
  const text = current ? `${PLAN_MARKS[current.status][1]} ${clean(current.step)}` : done === steps.length ? `${ICONS.done} all done` : clean(plan.now);
  if (text && width + 1 >= 24) rows.push({ act, parts: [["rule", indent], [current ? PLAN_MARKS[current.status][0] : "dim", `   ${text}`]] });
  return { progress, rows };
}

function buildPlan(height, width) {
  const plan = plans()[planning];
  const saved = parse(read("teams.json"), []).find(({ id }) => id === planning);
  const name = plan?.team ?? saved?.team ?? "";
  const old = plan?.stale && plan.steps.length ? " · old plan" : "";
  const top = [{ ...back, act: () => (planning = "") }, {}, heading(`${ICONS.plan} ${clean(name)}${old}`, 0, plan ? [giving(["dim", updatedAgo(plan.updated)], 1)] : [])];
  const list = [];
  // A new task, for which the lead writes a plan; the old steps below are only for reference.
  if (plan?.stale) list.push({ parts: [["question", `  ${ICONS.planning} new task #${plan.stale.question}, planning…`]] }, {});
  const field = (title, text, style = "text") => wrapText(clean(text), noteWidth(width) - 7).forEach((line, index) => list.push({ parts: [["dim", index ? "       " : `  ${title} `], [style, line]] }));
  if (saved?.goal) field("goal", saved.goal);
  if (plan?.now) field("now ", plan.now);
  list.push({});
  if (!plan) list.push(...wrapText("组长还没写计划。接到任务后它会写下步骤，每完成或卡住一步就更新", noteWidth(width) - 2).map((text) => ({ parts: [["dim", `  ${text}`]] })));
  for (const { step, owner, status, why } of plan?.steps ?? []) {
    const [style, mark] = PLAN_MARKS[status] ?? ["dim", ICONS.unknown];
    const lines = wrapText(clean(step), width - 6 - (owner ? widthOf([["text", clean(owner)]]) + 1 : 0));
    lines.forEach((text, index) => list.push({ parts: [[style, index ? "     " : `  ${mark} `], [status === "done" ? "dim" : "text", text]], right: index ? [] : [["dim", owner ? ` ${clean(owner)} ` : " "]] }));
    if (why) list.push(...wrapText(clean(why), noteWidth(width) - 5).map((text) => ({ parts: [["bad", `     ${text}`]] })));
  }
  if (plan && !plan.stale && Date.now() - plan.updated > STALE_MS && plan.steps.some(({ status }) => status !== "done")) list.push({}, { parts: [["wait", "  30 分钟没有更新，可以问问组长"]] });
  const room = Math.max(height - top.length, 1);
  const last = Math.max(list.length - room, 0);
  scrolled = Math.min(Math.max(scrolled, 0), last);
  scroll = (step) => (scrolled += step * 3);
  if (last) top[0] = { ...top[0], right: moreHint(scrolled < last) };
  return [...top, ...list.slice(scrolled, scrolled + room)].slice(0, height);
}

async function revive({ id }) {
  [revived, reviveBusy] = ["resuming…", true];
  draw();
  const size = (await run("tmux", ["display-message", "-p", "-t", own, "#{window_width} #{window_height}"])).trim().split(" ");
  const result = await new Promise((resolve) => execFile(script, ["team", "restore", id, ...size], { timeout: 60000 }, (error, stdout, stderr) => resolve(error ? { problem: clean(stderr).replace(/^agent-msg: /, "") || "failed" } : { leader: stdout.trim() })));
  [revived, reviveBusy] = [result.problem ?? "", false];
  await loadOpenTeams();
  if (!result.problem) reviving = "";
  draw();
  if (result.leader?.startsWith("%")) run("tmux", ["switch-client", "-t", result.leader]);
}

let pausing = ""; // the team that waits for a confirmation, as "session team"
let paused = ""; // what happens to it, or why that failed
let pauseBusy = false; // while the team is being paused
async function pauseTeam(pane) {
  [paused, pauseBusy] = ["pausing…", true];
  draw();
  [paused, pauseBusy] = [await withInput(["team", "pause", pane], ""), false];
  if (!paused) pausing = "";
  await loadOpenTeams();
  draw();
}

// The question below a team whose pause button was clicked.
function pauseRows(team, inside, width) {
  const busy = pauseBusy;
  const active = inside.filter(({ state }) => state !== "ready").length;
  const text = paused || `${active ? `${active} 人还没空闲，会被打断。` : ""}关闭 ${inside.length} 个成员，对话保留，以后在 ${ICONS.resume} Resume 页里打开`;
  const rows = [
    { parts: [["text", `${ICONS.team} `], ["bold", `Pause ${clean(team)}?`]] },
    ...wrapText(text, noteWidth(width) - 4).map((part) => ({ parts: [[paused && !busy ? "bad" : active && !busy ? "wait" : "dim", part]] })),
    ...(busy ? [] : [{ parts: [button("secondary", "Cancel")], act: () => (pausing = ""), right: [button("danger", "! Pause")], rightAct: () => pauseTeam(inside[0].pane) }]),
  ];
  return frame(rows, "wait", "dangerCard");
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
    if (reviveBusy) return;
    [reviving, revived, forgetting] = [isOpen ? "" : id, "", false];
  };
  if (!isOpen) return [{ act: toggle, parts: [["text", ` ${ICONS.team} `], ["bold", clean(name)], ["dim", ` ${ICONS.owner}+${members.length}`]], right: [["text", " "], button("secondary", "Resume", { icon: ICONS.resume })] }];
  const busy = reviveBusy;
  const rows = [
    { parts: [["text", `${ICONS.team} `], ["bold", clean(name)]], right: [giving(["dim", ` ${team.paused ? "paused " : ""}${new Date(saved).toLocaleString("sv-SE").slice(5, 16)}`], 1)] },
    ...members.flatMap((member) => {
      const { cell, rows: below } = memberModelCell(member, width, `restore:${id}`);
      return [{ parts: [[member.type, clean(member.name)], titles(member, width)], right: [["dim", member.conversation ? "" : " new"], ...cell] }, ...below];
    }),
    ...wrapText(revived || "接着原来的对话打开，每人消耗一点额度。没做完的任务要重新派", noteWidth(width) - 4).map((text) => ({ parts: [[revived && !busy ? "bad" : "dim", text]] })),
    ...(busy ? [] : [{ parts: [button("danger", forgetting ? "! Delete?" : "! Delete")], act: () => forgetTeam(team), right: [button("primary", "Resume", { icon: ICONS.resume })], rightAct: () => revive(team) }]),
  ];
  const card = frame(rows, "on", "card", toggle);
  if (forgetting) card[1].focus = true; // "! Delete?" waits for its second click
  return card;
}

// --- a proposed team ---

const editor = [join(dirname(script), "../../../tmux/rename-inline.sh"), join(homedir(), ".config/tmux/rename-inline.sh")].find(existsSync);
const typeLabels = { claude: "claude", codex: "codex", agy: "gemini·agy" };
let installed = ["claude", "codex"]; // what the user's shell can start, of the types that members can have
const drafts = new Map(); // proposal id -> { team, members } as the user changed them, until the decision
// How much new members may do without asking, as this user chose on this machine. Agents
// propose a team, but never this. Keep in step with ACCESS in team.mjs.
const LEVELS = { ask: ["dim", ICONS.ask, "ask", "照常询问"], auto: ["question", ICONS.auto, "auto", "多数直接做，有风险时才问"], full: ["wait", ICONS.full, "full", "什么都不问，能改任何文件"] };
// The three levels side by side; a click on one chooses it. The third element of a part is
// what a click on it does.
// Without colors, only the chosen one has brackets, and they part it from the others. "levels"
// is a table like LEVELS, and "warn" the one of them that is shown as a warning when chosen.
const choices = (chosen, choose, levels = LEVELS, warn = "full") =>
  Object.entries(levels).flatMap(([level, [, icon, name]], index) => {
    const part = button(level !== chosen ? "secondary" : level === warn ? "warn" : "primary", name, { icon, act: () => choose(level) });
    if (plain && level !== chosen) part[1] = ` ${icon} ${name} `;
    // Narrow, the others keep only their icon; all three can still be clicked.
    const shown = level === chosen ? [part[0], part[1], part[2]] : giving([part[0], part[1], part[2]], 7, ` ${icon} `);
    return [...(index && !plain ? [["text", " "]] : []), shown];
  });
const levelsOf = () => ["ask", "auto", "full"];
const settings = readSettings; // the daemon reads them the same way, see common.mjs
function saveSettings(change) {
  mkdirSync(dirname(settingsFile), { recursive: true });
  updateJson(settingsFile, {}, ({ free, ...before }) => ({ ...before, ...change }));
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
let teamBusy = false; // while the decision is carried out
let configuring = false; // show the settings instead
let settingsFocus = ""; // a part of the settings to scroll to once, such as "repo", see buildSettings
const focusSettings = (part) => ((configuring = true), (settingsFocus = part));
let settingStatus = ""; // what happened to the last change
let settingFailed = false; // whether that change failed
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
    const child = execFile(script, args, { timeout: 60000 }, (error, stdout, stderr) => resolve(error ? clean(stderr).replace(/^agent-msg: /, "") || "failed" : ""));
    child.stdin.on("error", () => {});
    child.stdin.end(input);
  });

async function changeRole({ pane, role }, row) {
  const changed = await edit(role ?? "", row);
  if (changed) await withInput(["team", "role", pane], changed);
}

async function settle(id, action, { team, members, isolate, mirror } = { members: [] }) {
  [teamStatus, teamBusy] = [action === "open" ? "opening…" : "refusing…", true];
  draw();
  const problem = await withInput(["team", action, String(id)], JSON.stringify({ team, isolate: Boolean(isolate), mirror: isolate ? mirror ?? "" : "", members: members.filter(({ on }) => on).map((member) => ({ name: member.name, type: member.type, role: member.role, dir: member.dir, access: accessFor(member.type, member.access), expert: member.expert, ...modelPayload(member, String(id)) })) }));
  [teamStatus, teamBusy] = [problem, false];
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

// The member may have check(dir), why dir cannot be chosen; hint, a line at the bottom, or a
// function of dir that gives it; action(dir), a button on the row of why dir cannot be chosen;
// mark(dir), an icon before the subdirectories that it takes (the first 200 are asked); free, to
// show the free space; and global, to browse without a proposal (see draw).
function buildBrowser(project, height, width) {
  const { member, dir, note } = browsing;
  const blocked = member.check?.(dir) || "";
  const hint = typeof member.hint === "function" ? member.hint(dir) : (member.hint ?? "");
  const go = (to) => () => {
    Object.assign(browsing, { dir: to, note: "" });
    scrolled = 0;
  };
  const type = async (row) => {
    const text = await edit(home(dir), row);
    if (text && browsing) {
      const typed = resolvePath(project, text.replace(/^~(?=\/|$)/, homedir()));
      const why = isDirectory(typed) ? member.check?.(typed) : `没有这个目录：${home(typed)}`;
      if (why) browsing.note = why;
      else endBrowsing(typed);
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
    heading(member.title ?? `${ICONS.dir} Folder · ${member.name}`),
    { parts: [button("secondary", "Leader dir")], act: go(project), right: [button("secondary", "Home")], rightAct: go(homedir()) },
    {},
    ...wrapPath(clean(home(dir)), width - 2).map((text) => ({ parts: [["bold", `  ${text}`]] })),
    ...(member.free && freeSpace(dir) !== null ? [{ parts: [["dim", `  可用 ${Math.floor(freeSpace(dir) / 2 ** 30)} GB`]] }] : []),
  ];
  const list = [
    ...(dirname(dir) === dir ? [] : [{ parts: [["text", `  ${ICONS.up} `], ["link", ".."]], act: go(dirname(dir)) }]),
    ...names.map((name, index) => ({ parts: [["text", `${(index < 200 && member.mark?.(join(dir, name))) || "  "}${ICONS.subdir} ${clean(name)}`]], act: go(join(dir, name)) })),
    ...(names.length ? [] : [{ parts: [["dim", `  ${problem || "no subfolders"}`]] }]),
  ];
  const bottom = [
    ...wrapText(hint, width - 2).filter(Boolean).map((text) => ({ parts: [["dim", `  ${text}`]] })),
    ...wrapText((note || blocked) && `${ICONS.error} ${note || blocked}`, width - 2).filter(Boolean).slice(0, 3).map((text) => ({ parts: [["bad", `  ${text}`]] })),
    ...(blocked && !note && member.action?.(dir) ? [{ parts: [], right: [member.action(dir)], rightAct: member.action(dir)[2] }] : []),
    { parts: [button("secondary", "Type path", { icon: ICONS.edit })], act: type, right: [button(blocked ? "secondary" : "primary", "Use this")], rightAct: () => blocked || endBrowsing(dir) },
  ];
  const room = Math.max(height - top.length - bottom.length - 1, 1);
  const last = Math.max(list.length - room, 0);
  scrolled = Math.min(Math.max(scrolled, 0), last);
  scroll = (step) => (scrolled += step * 3);
  if (last) top[0] = { ...top[0], right: moreHint(scrolled < last) };
  return [...top, ...list.slice(scrolled, scrolled + room), {}, ...bottom].slice(0, height);
}

async function changeText(member, field, row) {
  const text = await edit(member[field], row);
  if (text) member[field] = text;
  if (text && field === "name") member.placeholder = false;
  draw();
}

// Choose an expert for a member, or none. Its type, role and access come with it, as far as the
// user has not changed them.
function pickExpert(member, chosen) {
  const before = expertList.find(({ name }) => name === member.expert);
  if (chosen) {
    if (!member.role || member.role === before?.role) member.role = chosen.role ?? "";
    if (member.placeholder || member.name === before?.name) [member.name, member.placeholder] = [chosen.name, false];
    Object.assign(member, { expert: chosen.name, type: chosen.type, ...(chosen.access ? { access: chosen.access } : {}) });
  } else delete member.expert;
  scrolled = picking.back;
  picking = undefined;
}

function buildExperts(height, width) {
  const { member } = picking;
  const top = [{ ...back, act: () => pickExpert(member, expertList.find(({ name }) => name === member.expert)) }, {}, heading(`${ICONS.expert} Expert · ${member.name}`, expertList.length)];
  const list = [
    { base: member.expert ? undefined : "onCard", parts: [["text", "  none"]], right: [["text", member.expert ? "" : ` ${ICONS.checked} `]], act: () => pickExpert(member) },
    {},
    ...expertList.filter(({ name }) => !BUILT_IN.includes(name)).flatMap((item) => {
      const base = item.name === member.expert ? "onCard" : undefined;
      return [
        { base, parts: [["text", `  ${ICONS.expert} `], [item.type, item.name]], right: [item.name === member.expert ? ["text", ` ${ICONS.checked} `] : ["dim", ` ${item.type} `]], act: () => pickExpert(member, item) },
        ...wrapText(item.description, noteWidth(width) - 5).map((text) => ({ base, parts: [["dim", `     ${text}`]], act: () => pickExpert(member, item) })),
      ];
    }),
    ...(expertList.length ? [] : [{ parts: [["dim", "  no experts · see agents/experts/README.md"]] }]),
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
  const [style, , , text] = LEVELS[access];
  const inside = width - 4; // between the sides of the frame

  const change = (field) => (row) => changeText(member, field, row);
  const nextType = () => {
    member.type = installed[(installed.indexOf(type) + 1) % installed.length];
    if (!builtIn) delete member.expert; // an expert has its type, but the built-in roles run as either
  };
  // The role on two rows at most; line() ends a longer one with "…".
  const roleLines = clip(wrapText(`${ICONS.role} ${role || "+ role"}`, inside, 3), 2);
  const pick = () => (picking = { member, back: scrolled });
  // Narrow, the type loses its ">" first, and then the card its titles; the name is cut last,
  // and its pencil stays.
  const typeButton = button("secondary", `${typeLabels[type] ?? type} >`);
  giving(typeButton, 7, plain ? `[${typeLabels[type] ?? type}]` : ` ${typeLabels[type] ?? type} `);
  const title = titles({ lead, architect }, width);
  if (!title.step) giving(title, 8);
  const model = memberModelCell(member, inside, String(deciding)); // on a row with room, see sidebar-models.mjs
  const rows = [
    {
      parts: [["text", `${on ? ICONS.checked : ICONS.unchecked} `], named([on ? "bold" : "dim", name]), title, ["text", " "], ["text", ICONS.edit, change("name")]],
      right: [["text", " "], typeButton],
      act: builtIn ? undefined : () => (member.on = !on),
      rightAct: nextType,
    },
    ...roleLines.map((text) => ({ parts: [[role && on ? "text" : "dim", text]], act: change("role") })),
    { parts: [["text", `${ICONS.dir} `], [isDirectory(dir) ? "dim" : "bad", shortPath(dir, inside - 3)]], act: () => browse(member) },
    ...(!builtIn && (expertList.length || member.expert)
      ? [{ parts: [["text", `${ICONS.expert} `], named([member.expert ? "wait" : "dim", member.expert ? clean(member.expert) : "none"])], right: [...model.cell, ["text", " "], button("secondary", member.expert ? "Change" : "Pick", { act: pick })], act: pick, rightAct: pick }]
      : builtIn ? [] : [{ parts: [["text", `${ICONS.auto} `]], right: model.cell }]),
    ...model.rows,
    { parts: choices(access, (level) => Object.assign(member, { access: level, accessChosen: true })) },
    ...wrapText(text, inside).map((line) => ({ parts: [[style, line]] })),
  ];
  if (builtIn) rows.splice(1, 0, ...wrapText(architect ? "团队自带，不能删除" : "删除后由架构兼任组长", inside).map((line, at) => ({ parts: [["dim", line]], ...(at ? {} : { right: model.cell }) })));
  const [first, ...rest] = frame(rows, on ? "on" : "rule", on ? "onCard" : undefined);
  return [{ ...first, right: [...(remove ? [[on ? "on" : "rule", ` ${ICONS.remove} `]] : []), ...first.right], rightAct: remove }, ...rest];
}

// In a git repository the team can work in a work tree of its own, on a branch of its own.
function isolation({ repo, worktree, dirty, shared, there = [] }, draft, width) {
  if (worktree) return wrapText(`${ICONS.git} git worktree ${clean(worktree.split("‖")[2])}`, width - 2, 3).map((text) => ({ parts: [["on", `  ${text}`]] }));
  if (!repo || there.length) return [];
  const toggle = () => (draft.isolate = !draft.isolate);
  const note = draft.isolate
    ? `团队在独立的工作区里，分支 team/${clean(draft.team)}，从当前提交开始；不会动你的目录。${dirty ? "你有没提交的改动，不会带过去。" : ""}`
    : `团队和领导共用这个目录。${shared ? "别的团队也在这个仓库里，建议隔离。" : ""}`;
  return [
    { parts: [["text", `  ${ICONS.git} `], [draft.isolate ? "on" : "text", "git worktree"]], right: [["text", " "], button(draft.isolate ? "on" : "off", draft.isolate ? "on" : "off", { icon: draft.isolate ? ICONS.on : ICONS.off })], act: toggle, rightAct: toggle },
    ...wrapText(note, noteWidth(width) - 5).map((text) => ({ parts: [["dim", `     ${text}`]], act: toggle })),
  ];
}

// In a repo workspace the team can work in a repo workspace of its own, made with a mirror that
// the user downloaded; see repo.mjs. draft.mirror is the chosen one, "" for none.
function repoIsolation(proposal, draft, width) {
  return repoProposalRows(proposal, draft, width); // see repo-view.mjs
}

// The repo workspaces that are being made for teams, see team.mjs: one card each.
const syncStatus = new Map(); // job id -> why its last click failed
// Job id -> its status when a click on it started, while that click is carried out. "working…"
// shows only while the status stays: once it changes, the card says so itself. A cancel tells the
// leader after it marks the job canceled, which may take seconds; a "working…" line that went away
// only then would move [Close] up under a click aimed at it.
const syncBusy = new Map();
async function syncAction(id) {
  syncStatus.delete(id);
  syncBusy.set(id, loadJobs(server).find((job) => job.id === id)?.status);
  draw();
  const problem = await withInput(["team", "cancel", id], "");
  syncBusy.delete(id);
  syncStatus.set(id, problem);
  draw();
}
// Why a sync failed, without what the card says already: "repo sync 失败：", "error:" and the like.
// Why a sync failed, for its card: without the prefixes of agent-msg, repo and git, and without
// addresses, which are long and say little here. The log and the leader have it in full.
const reason = (error) =>
  clean(error)
    .replace(/^repo \S+ (?:失败|没能运行)(?:（[^）]*）)?：\s*/, "")
    .replace(/Repo command failed:\s*(?:\w+Error\b)?/gi, " ")
    .replace(/\b(?:fatal|error):/gi, " ")
    .replace(/[a-z][a-z0-9+.-]*:\/\/\S+/gi, "…")
    .replace(/\s+/g, " ")
    .trim();
function syncRows(width) {
  const STEPS = { init: "init", sync: "sync", start: "branch", open: "open" };
  const inside = noteWidth(width) - 4;
  return loadJobs(server).flatMap(({ id, team, status, step, progress, error, path, log }) => {
    const done = status === "failed" || status === "canceled";
    const said = syncBusy.has(id) ? (syncBusy.get(id) === status ? "working…" : "") : syncStatus.get(id);
    const lines = (text, style) => wrapText(text, inside, 3).map((line) => ({ parts: [[style, line]] }));
    const rows = [
      { parts: [["text", `${ICONS.repo} `], ["bold", "「"], named(["bold", clean(team)]), ["bold", "」"]], right: [[done ? "bad" : "wait", ` ${clean(status)}`]] },
      ...(status === "syncing" ? lines(`${ICONS.sync} ${STEPS[step] ?? clean(step)} ${clean(progress ?? "")}`.trimEnd(), "wait") : []),
      ...(status === "opening" ? lines(`${ICONS.work} opening members…`, "wait") : []),
      ...(status === "failed" ? clip(wrapText(`${ICONS.error} ${reason(error)}`, inside, 3), 3).map((text) => ({ parts: [["bad", text]] })) : []),
      ...(status === "canceled" ? lines(`${ICONS.refuse} canceled`, "bad") : []),
      { parts: [["text", `${ICONS.dir} `], ["dim", shortPath(path, inside - 3)]] },
      ...(done ? [{ parts: [["text", "   "], ["dim", shortPath(log, inside - 3)]] }] : []),
      ...(said ? wrapText(said, inside).map((text) => ({ parts: [[syncBusy.has(id) ? "wait" : "bad", text]] })) : []),
      ...(status === "syncing" || done ? [{ right: [button("secondary", done ? "Close" : "Cancel")], rightAct: () => syncAction(id) }] : []),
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
  const busy = teamBusy;
  const top = [{ ...back, act: () => (deciding = undefined) }, {}, heading(`${ICONS.proposal} ${there.length ? "Add members" : "New team"}`, 0, [["onCount", `${chosen.length}`], ["dim", ` / ${members.length}`]])];
  const addMember = () => members.push({ name: `member ${members.length + 1}`, placeholder: true, type: installed[0], role: "", dir, on: true, access: defaultAccess() });
  const adding = [
    ...(members.length + there.length < 4 ? [button("secondary", "Member", { icon: ICONS.add, act: addMember })] : []),
    ...(!there.length && !coordinator && builtIn && members.length < 4 ? [button("secondary", "Lead", { icon: ICONS.add, act: addCoordinator })] : []),
  ];
  const body = [
    there.length
      ? { parts: [["text", `  ${ICONS.team} `], ["bold", team]] }
      : { parts: [["text", `  ${ICONS.team} `], ["bold", team]], right: [["text", " "], button("secondary", "Rename", { icon: ICONS.edit })], act: (row) => changeText(draft, "team", row), rightAct: (row) => changeText(draft, "team", row) },
    ...(there.length ? wrapText(`already: ${there.map(clean).join(", ")}`, width - 5).map((text) => ({ parts: [["dim", `     ${text}`]] })) : []),
    { parts: [["text", `  ${ICONS.owner} `], ["text", withoutSession(clean(proposal.from))]] },
    {
      // The new default applies to this proposal, too.
      parts: [giving(["dim", "  Default "], 6, " "), ...choices(defaultAccess(), (level) => {
        setDefaultAccess(level);
        for (const member of members) member.access = level;
      })],
    },
    { parts: [["text", `  ${ICONS.dir} `], ["dim", shortPath(dir, width - 5)]] },
    ...(proposal.workspace ? repoIsolation(proposal, draft, width) : isolation(proposal, draft, width)),
    ...wrapText(clean(proposal.goal), noteWidth(width) - 2).map((text) => ({ parts: [["text", `  ${text}`]] })),
    {},
    ...members.flatMap((member) => memberCard(member, width, member.architect ? undefined : () => members.splice(members.indexOf(member), 1))),
    ...(adding.length ? [{ parts: adding.flatMap((part, index) => [...(index ? [["text", "  "]] : []), part]) }] : []),
  ];
  // What has to be corrected first; a click on the hint does that.
  const noRole = chosen.find(({ role }) => !role);
  const noDirectory = chosen.find(({ dir }) => !isDirectory(dir));
  const missing = noRole ? `${noRole.name} 还没有职责，点这里填写` : noDirectory ? `${noDirectory.name} 的目录不存在，点这里修改` : draft.badMirror ? "镜像不对，点镜像行重选或点 Clear" : "";
  const correct = noRole ? (row) => changeText(noRole, "role", row) : noDirectory && (() => browse(noDirectory));
  const status = teamStatus || missing || `点名字选择或取消，点 ${ICONS.remove} 删除。每个成员都会消耗额度`;
  const ready = chosen.length && !missing;
  const bottom = [
    ...wrapText(status, noteWidth(width) - 2).slice(0, 3).map((text) => ({ parts: [[busy ? "wait" : teamStatus ? "bad" : missing ? "wait" : "dim", `  ${text}`]], act: !teamStatus && correct ? correct : undefined })),
    busy
      ? {}
      : {
          parts: [button("secondary", "Refuse", { icon: ICONS.refuse })],
          act: () => settle(proposal.id, "refuse"),
          right: [ready ? button("primary", `Open ${chosen.length}`, { icon: ICONS.open }) : Object.assign(button("secondary", "Open", { icon: ICONS.open }), { step: undefined })],
          rightAct: () => ready && settle(proposal.id, "open", draft),
        },
  ];
  const room = Math.max(height - top.length - bottom.length - 1, 1);
  const last = Math.max(body.length - room, 0);
  scrolled = Math.min(Math.max(scrolled, 0), last);
  scroll = (step) => (scrolled += step * 3);
  if (last) top[0] = { ...top[0], right: moreHint(scrolled < last) };
  return [...top, ...body.slice(scrolled, scrolled + room), {}, ...bottom].slice(0, height);
}
async function changeLimit(key, row) {
  const text = await edit(String(limits()[key]), row);
  if (text === null) return;
  const number = Number(text.trim());
  if (!/^\d+$/.test(text.trim()) || (key === "minutes" && number < 1)) [settingStatus, settingFailed] = [key === "minutes" ? "计数时长要填 1 以上的整数" : "要填整数，0 表示不限制", true];
  else {
    saveSettings({ limits: { ...limits(), [key]: number } });
    [settingStatus, settingFailed] = ["saved, applies to new msgs", false];
  }
  draw();
}

async function clearCounts() {
  settingFailed = (await run(script, ["reset"])) === null;
  settingStatus = settingFailed ? "reset failed" : "reset";
  [counted, limited] = [0, ""];
}

// Whether leaders may answer the confirmation boxes of their members, see prompts.mjs, and the
// last answers they gave.
// The keys are the saved values; the rows are like those of LEVELS, for choices().
const PROMPT_LEVELS = {
  notify: ["dim", ICONS.notice, "Notify", "成员停在确认框上时通知领导，由你去回答"],
  low: ["question", ICONS.lowRisk, "Low risk", "领导可代答低风险的：信任团队自己的工作区、内容已信任过的钩子"],
  all: ["wait", ICONS.full, "All", "领导可代答所有确认框，每次都会通知你"],
};
function promptRows(width) {
  const saved = settings().prompts;
  const level = saved in PROMPT_LEVELS ? saved : "notify";
  const answers = read("prompt-answers.jsonl").split("\n").filter(Boolean).slice(-3).map((line) => parse(line, {})).reverse();
  const [style, , , note] = PROMPT_LEVELS[level];
  // The last answers of the leaders, newest first: ICONS.checked or ICONS.error, and the lines after it under the text.
  const answer = ({ time = "", by, team, member, choice, option = "", result }) => {
    const ok = result === "ok";
    const text = `${ok ? ICONS.checked : ICONS.error} ${String(time).slice(11, 16)} ${clean(by)} answered ${clean(team)}:${clean(member)} → ${clean(choice)}. ${clean(option)}${ok ? "" : " failed"}`;
    return wrapText(text, noteWidth(width) - 2, 3).map((line) => ({ parts: [[ok ? "dim" : "bad", `  ${line}`]] }));
  };
  return [
    {},
    { parts: [["text", `  ${ICONS.prompts} `], ["bold", "Member prompts"]] },
    { parts: [["text", "  "], ...choices(level, (key) => saveSettings({ prompts: key }), PROMPT_LEVELS, "all")] },
    ...wrapText(note, noteWidth(width) - 2).map((line) => ({ parts: [[style, `  ${line}`]] })),
    ...answers.flatMap(answer),
  ];
}

// Whether the daemon may press, once, the key that a read-only view names to leave it, when a
// message waits and nobody uses that pane; see "leaveBrowse" in daemon.mjs. On by default.
const LEAVE_LEVELS = {
  on: ["good", ICONS.on, "On", "成员停在记录浏览界面 5 分钟、没人操作那个面板时，agent-msg 替你按一次界面上写的退出键"],
  off: ["dim", ICONS.off, "Off", "只通知发送者和组长，不按键"],
};
function leaveRows(width) {
  const level = settings().leaveBrowse === false ? "off" : "on";
  const [style, , , note] = LEAVE_LEVELS[level];
  return [
    {},
    { parts: [["text", `  ${ICONS.browsing} `], ["bold", "Auto-leave browse"]] },
    { parts: [["text", "  "], ...choices(level, (key) => saveSettings({ leaveBrowse: key === "on" }), LEAVE_LEVELS, "")] },
    ...wrapText(note, noteWidth(width) - 2).map((line) => ({ parts: [[style, `  ${line}`]] })),
  ];
}

// After how many minutes of Codex waiting for the review of a command its leader is told, see
// reviewing.mjs; 0 is off, and the sidebar still shows the state.
const REVIEW_MINUTES = [[2, "2m"], [5, "5m"], [10, "10m"], [15, "15m"], [0, "off"]];
const reviewButton = (value, label, chosen) => {
  const part = button(chosen ? "primary" : "secondary", label, { act: () => saveSettings({ reviewNotify: value }) });
  if (plain && !chosen) part[1] = ` ${label} `; // as in choices()
  return part;
};
function reviewRows(width) {
  const saved = settings().reviewNotify;
  const minutes = typeof saved === "number" ? saved : 5;
  const note = minutes ? "Tells the lead when Codex waits this long for a review" : "Only shows the state, tells nobody";
  return [
    {},
    { parts: [["text", `  ${ICONS.reviewing} `], ["bold", "Review alert"]] },
    { parts: [["text", "  "], ...REVIEW_MINUTES.flatMap(([value, label], index) => [...(index && !plain ? [giving(["text", " "], 1)] : []), reviewButton(value, label, value === minutes)])] },
    ...wrapText(note, noteWidth(width) - 2).map((line) => ({ parts: [[minutes ? "dim" : "wait", `  ${line}`]] })),
  ];
}

function buildSettings(height, width) {
  const { minutes, teamMessages, messages } = limits();
  const most = (count) => (count ? `${count}` : "unlimited");
  const rows = [["Window", `${minutes}m`, "minutes"], ["Same team", most(teamMessages), "teamMessages"], ["Others", most(messages), "messages"]];
  // The three Edit buttons are shortened together, when one of the rows needs it.
  const edit = button("secondary", "Edit", { icon: ICONS.edit });
  // A name keeps a column before its value; narrow, "unlimited" is written "off".
  const fits = (title, value, shown) => widthOf([["text", `  ${title} ${value} `], shown]) <= width;
  const short = rows.some(([title, value]) => !fits(title, value, edit));
  const shownEdit = short ? [edit[0], edit.short] : [edit[0], edit[1]];
  const limit = ([title, value, key]) => {
    const shown = value === "unlimited" && !fits(title, value, shownEdit) ? "off" : value;
    return { parts: [["text", `  ${title} `]], right: [["bold", shown], ["text", " "], shownEdit], act: (row) => changeLimit(key, row), rightAct: (row) => changeLimit(key, row) };
  };
  const [style, , , text] = LEVELS[defaultAccess()];
  const failed = settingFailed;
  const list = [
    { ...back, act: () => ((configuring = false), (settingStatus = "")) },
    {},
    heading(`${ICONS.settings} Settings`, 0),
    {},
    { parts: [["text", `  ${ICONS.limit} `], ["bold", "Msg limit"]] },
    ...wrapText("两个 agent 之间，一段时间内最多互发几条消息。0 表示不限制", noteWidth(width) - 2).map((line) => ({ parts: [["dim", `  ${line}`]] })),
    ...rows.map(limit),
    {},
    { parts: [["text", "  counting "], ["bold", String(counted)], ["text", " pairs"]], right: [button("secondary", "Reset", { icon: ICONS.reset })], rightAct: clearCounts },
    ...(limited ? [...wrapText(`${ICONS.blocked} ${limited} hit msg limit`, width - 2, 3), "点 Reset 后才能继续"].map((line) => ({ parts: [["bad", `  ${line}`]] })) : []),
    ...(settingStatus ? wrapText(`${failed ? ICONS.error : ICONS.checked} ${settingStatus}`, width - 2, 3).map((line) => ({ parts: [[failed ? "bad" : "good", `  ${line}`]] })) : []),
    {},
    { parts: [["text", `  ${ICONS.team} `], ["bold", "Default access"]] },
    { parts: [["text", "  "], ...choices(defaultAccess(), setDefaultAccess)] },
    ...wrapText(text, noteWidth(width) - 2).map((line) => ({ parts: [[style, `  ${line}`]] })),
    ...modelsSection(width),
    ...promptRows(width),
    ...leaveRows(width),
    ...reviewRows(width),
    ...repoRows(width),
    // Rules and skills are seen and revoked in 🌱 Evolve only.
    ...evolveLink(width, () => ((configuring = false), (settingStatus = ""), chooseTab("evolve", "settings"))),
  ];
  if (settingsFocus) {
    const at = list.findIndex(({ focus }) => focus === settingsFocus);
    if (at >= 0) scrolled = at;
    settingsFocus = "";
  }
  const last = Math.max(list.length - height, 0);
  scrolled = Math.min(Math.max(scrolled, 0), last);
  scroll = (step) => (scrolled += step * 3);
  return list.slice(scrolled, scrolled + height);
}

const proposals = () => (parse(read("queue.json"), {}).proposals ?? []).filter(({ tmux }) => tmux === server).sort((a, b) => Boolean(a.companion) - Boolean(b.companion)); // a companion proposal after the leader's own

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

const statusOf = (entry) => ({ delivered: ["good", ICONS.sent, "sent"], queued: ["wait", ICONS.queued, "queued"], expired: ["bad", ICONS.expired, "expired"] })[entry.status] ?? ["bad", ICONS.failed, "failed"];

// Copy the message as it was sent, without the line breaks of this narrow pane. tmux passes it
// on to the clipboard of the terminal, also over SSH.
function copyMessage(text) {
  const child = spawn("tmux", ["load-buffer", "-w", "-"], { stdio: ["pipe", "ignore", "ignore"] });
  const done = (ok) => {
    copied = ok ? "ok" : "failed";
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
    { parts: [bar, ["title", `${typeLabel(entry.type)} #${entry.id}`], ["dim", entry.replyTo ? `  re #${entry.replyTo}` : ""]], right: [[style, `${mark} ${status} `]] },
    { parts: [bar, ["dim", "from "], ...colored(clean(entry.from))] },
    { parts: [bar, ["dim", "to   "], ...colored(clean(entry.to))] },
    { parts: [bar, ["dim", new Date(entry.time).toLocaleString("sv-SE")]] },
    ...(entry.detail ? wrapText(clean(entry.detail), width - 1).map((text) => ({ parts: [bar, ["bad", text]] })) : []),
  ];
  const lines = [...top.map((row) => ({ ...row, base: "card" })), {}, ...markdown(String(entry.body ?? "").trimEnd(), width - 1)];
  const room = Math.max(height - 2, 1);
  const last = Math.max(lines.length - room, 0);
  scrolled = Math.min(Math.max(scrolled, 0), last);
  scroll = (step) => (scrolled += step * 3);
  const more = last ? `${scrolled + 1}-${Math.min(scrolled + room, lines.length)}/${lines.length}` : "";
  const copy = copied === "ok" ? button("secondary", "Copied", { icon: ICONS.checked }) : copied ? button("secondary", "Copy failed", { icon: ICONS.error }) : button("secondary", "Copy", { icon: ICONS.copy });
  return [{ parts: [...back.parts, giving(["dim", ` ${more}`], 1)], right: [copy], rightAct: () => copyMessage(String(entry.body ?? "").trimEnd().replace(/[^\P{C}\n\t\u200d]/gu, "")) }, {}, ...lines.slice(scrolled, scrolled + room)].slice(0, height);
}

// On the title of 等待回复: empties the list after a second click. Like the right side of
// heading(): a space before the button, whose own spaces are its margin.
let clearing = false;
function clearWaitingButton(count) {
  if (!count) return (clearing = false), {};
  const act = async () => {
    if (!clearing) return void (clearing = true);
    clearing = false;
    await run(script, ["clear-waiting"]);
    draw();
  };
  return { right: [["text", " "], button("danger", clearing ? "! Clear?" : "! Clear")], rightAct: act };
}

// The tabs, and what the user saw: { tab, seen, sub, pendingSeen } in sidebar.json, shared by all
// sidebars. "seen" is the newest message id that the user had in front of them; "sub" the
// sub-tab of 🌱 Evolve that the user last chose by hand, and "pendingSeen" the ids that waited
// in its Pending page when the user last had it in front of them.
const TABS = { agents: [ICONS.team, "Agents"], evolve: [ICONS.retro, "Evolve"], history: [ICONS.history, "Msgs"], waiting: [ICONS.question, "Wait"], resume: [ICONS.resume, "Resume"] }; // in this order on the bar, for 1 to 5 and Tab
const SUBS = ["pending", "active", "retros"];
const tabsFile = join(stateDir, "sidebar.json");
let tabs; // read once; then only this sidebar changes its tab
let saved = "";
let evolveSub; // the sub-tab shown now, which may have been chosen for the user
const offsets = {}; // tab, or "evolve:" and its sub-tab -> its first card, for all but the messages
// The tab and the seen ids, written only when they change. Another sidebar may have seen more.
function remember(newest, pending) {
  const before = parse(read("sidebar.json"), {});
  const seenBefore = Array.isArray(before.pendingSeen) ? before.pendingSeen : [];
  tabs ??= { tab: before.tab in TABS ? before.tab : "agents", seen: Number(before.seen ?? newest) || 0, sub: SUBS.includes(before.sub) ? before.sub : undefined, pendingSeen: seenBefore, collapsed: Array.isArray(before.collapsed) ? before.collapsed.filter((key) => typeof key === "string") : [] };
  tabs.seen = Math.max(tabs.seen, Number(before.seen) || 0, tabs.tab === "history" ? newest : 0);
  if (tabs.tab === "evolve" && evolveSub === "pending") tabs.pendingSeen = pending;
  else tabs.pendingSeen = [...new Set([...tabs.pendingSeen, ...seenBefore])].filter((id) => pending.includes(id));
  const text = JSON.stringify(tabs);
  if (text === saved || text === JSON.stringify({ tab: before.tab, seen: before.seen, sub: before.sub, pendingSeen: before.pendingSeen, collapsed: before.collapsed })) return void (saved = text);
  try {
    mkdirSync(stateDir, { recursive: true });
    writeAtomic(tabsFile, text);
    saved = text;
  } catch {} // the next draw tries again
}
// Which sub-tab 🌱 opens with: Pending when the notice on the main page was clicked, or when
// something waits that the user has not seen there; else the last one the user chose.
function enterEvolve(how) {
  const { pending, ids } = evolveCount();
  const fresh = ids.some((id) => !tabs.pendingSeen?.includes(id));
  if (how === "notice") [evolveSub, offsets["evolve:pending"]] = ["pending", 0];
  else if (how === "settings") evolveSub = "active";
  else if (fresh) evolveSub = "pending";
  else evolveSub = tabs.sub === "pending" && !pending ? "active" : tabs.sub ?? (pending ? "pending" : "active");
}
function chooseTab(tab, how) {
  if (!tabs) return;
  if (tab === "evolve" && (tabs.tab !== tab || how)) enterEvolve(how);
  if (tabs.tab === tab) return;
  tabs.tab = tab;
  first = undefined;
}
// A sub-tab that the user chose, by a click or with the arrow keys.
function chooseSub(sub) {
  if (!SUBS.includes(sub)) return;
  evolveSub = sub;
  tabs.sub = sub;
  clearConfirm();
}
// The bar of tabs, from the second column, with a column between them that cannot be clicked.
// counts: tab -> [count, failed, messages]; the messages show the unread ones and how many of
// the newest 20 failed, and no number when all are read.
function tabBar(counts) {
  const number = (count, most) => (count > most ? `${most}+` : String(count));
  const parts = Object.entries(TABS).flatMap(([tab, [icon, name]], index) => {
    const [count, failed = 0, messages] = counts[tab];
    // Read messages leave no number; with none at all, and on the other tabs, 0 is shown. 👥
    // Agents has no number (null).
    const counted = (most) => (count === null ? "" : count || messages === undefined || !messages ? number(count, most) : "");
    const failures = (most) => (failed ? `${ICONS.failed}${number(failed, most)}` : "");
    const long = [counted(99), failures(99)].filter(Boolean).map((text) => ` ${text}`).join("");
    const chosen = tab === tabs.tab;
    const style = chosen ? "onButton" : count === null || count || failed || messages ? "offButton" : "dim";
    const text = (body, spaced = true) => (chosen ? (plain ? `[${body}]` : `▌${body}${spaced ? " " : ""}`) : spaced ? ` ${body} ` : body);
    const part = giving([style, text(`${icon} ${name}${long}`), () => chooseTab(tab)], chosen ? 8 : 7, text(`${icon}${counted(99)}${failures(99)}`));
    part.then = [
      [9, text(`${icon}${counted(9)}${failures(9)}`)],
      [10, text(`${icon}${counted(9)}${failures(9)}`, false)],
      ...(plain && failed ? [[11, text(`${icon}${counted(9)}${ICONS.failed}`, false)]] : []),
    ];
    return [index ? giving(["text", " "], 12, "") : ["text", " "], part];
  });
  return { base: "bar", parts };
}

// Sessions, teams and machines in 👥 Agents fold to their title row: "session:<name>",
// "team:<name>" and "machine:<name>" in sidebar.json's "collapsed".
const isCollapsed = (key) => Boolean(tabs?.collapsed?.includes(key));
const fold = (key) => [isCollapsed(key) ? "text" : "dim", isCollapsed(key) ? "▸ " : "▾ ", () => {
  if (!tabs) return;
  tabs.collapsed = isCollapsed(key) ? tabs.collapsed.filter((other) => other !== key) : [...tabs.collapsed, key];
}];
// On a folded title row: how many agents are below it, left out first where narrow, and how many
// of them wait for the user (🔔N, always shown).
const NEEDS_USER = new Set(["busy", "reviewing", "browsing"]);
function summary(list, blocked) {
  const waiting = list.filter((agent) => NEEDS_USER.has(agent.state) || blocked.has(agent.pane)).length;
  // The number takes its spaces along when it goes.
  return waiting ? [["text", " "], giving(["dim", `${list.length} `], 1), ["wait", `${ICONS.wait}${waiting} `]] : [giving(["dim", ` ${list.length} `], 1)];
}

function build(height, width) {
  const state = parse(read("queue.json"), {});
  const here = (entry) => entry.tmux === server;
  const jobs = (state.jobs ?? []).filter(here);
  const blocked = new Map(Object.values(state.undeliverable ?? {}).filter(here).map((entry) => [entry.pane, entry])); // panes that cannot take messages
  const reviews = reviewingNow(server); // the leader was told of those with "notified"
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
  // The saved tab and folds first: the rows below depend on them, also on the first draw.
  const entries = [...history.values()].reverse();
  const newest = Math.max(0, ...entries.map(({ id }) => Number(id) || 0));
  const evolving = evolveCount();
  remember(newest, evolving.ids);
  const out = [];
  const section = (title, count, right, act) => {
    if (out.length) out.push({});
    out.push({ ...heading(title, count, right), act });
  };
  // Agents below their session and window. Those of another machine cannot be clicked.
  // A session that is open in a pane here through SSH leads to that pane. A wide pane fills the
  // rows with dots, and has roles and the progress of a team on the rows of their owners.
  const wide = isWide(width);
  const dots = wide ? { fill: "·", fillStyle: "dim" } : {};
  const tree = (list, indent, doors) => {
    const local = !doors;
    for (const group of new Set(list.map((agent) => agent.session))) {
      const members = list.filter((agent) => agent.session === group);
      const current = local && group === session;
      const door = doors?.get(group);
      const sessionKey = `session:${group}`;
      const shut = isCollapsed(sessionKey);
      out.push({
        pane: door?.pane,
        parts: [["rule", indent], fold(sessionKey), ["text", `${current ? ICONS.currentSession : ICONS.session} `], named([current ? "bold" : "text", group]), ["text", " "]],
        fill: "─",
        right: [...(door ? [["rule", "─ "], ["link", `-> ${door.window}.${door.index}`], ["text", " "]] : current ? [["rule", "──"], giving(["dim", " current "], 4)] : [["rule", "──"]]), ...(shut ? summary(members, blocked) : [])],
      });
      if (shut) continue;
      const rows = (agents, indent) =>
        agents.forEach((agent, index) => {
          const { pane, state, background, kind, name, host, role, leader } = agent;
          const [, mark, usual, text] = states[state] ?? ["dim", ICONS.unknown, "dim", "?"]; // another machine may have a newer version
          const late = local && state === "reviewing" && Boolean(reviews.get(pane)?.notified); // waited past "reviewNotify"
          const quiet = late ? "bad" : usual;
          const branch = index === agents.length - 1 ? "└ " : "├ ";
          const below = `${indent}${index === agents.length - 1 ? "  " : "│ "}   `; // under the name
          const changing = local ? (row) => changeRole(agent, row) : undefined;
          const roleText = role || (leader && local ? "+ role" : "");
          const roleStyle = role ? "dim" : "link";
          const parts = [["rule", `${indent}${branch}`], ["text", `${mark} `], [kind, name], titles(agent, width), giving(["dim", host ? ` · ${clean(host)}` : ""], 5)];
          // Narrow, the number of commands in the background goes first.
          const stopped = local && blocked.get(pane);
          const right = stopped
            ? [["bad", " blocked"], giving(["bad", ` · ${BLOCKED_WORDS[stopped.reason] ?? clean(stopped.reason)}`], 3), ["bad", " "]]
            : background
              ? [[quiet, ` ${text}`], giving([quiet, ` ${background}`], 1), [quiet, " "]]
              : [[quiet, ` ${text} `]];
          // In a wide pane the role is cut before anything else, and some dots stay.
          const room = width - widthOf(parts) - widthOf(right) - 8;
          if (wide && roleText && room > 4) parts.push([roleStyle, `  ${cut(roleText, room)}`, ...(changing ? [changing] : [])]);
          out.push({ base: state === "busy" || stopped || late ? "alert" : undefined, pane: local ? pane : door?.pane, parts: [...parts, ["text", " "]], ...dots, right });
          if (!(wide && parts.length > 5) && roleText) out.push({ act: changing, parts: [["rule", below], [roleStyle, roleText]] });
        });
      const windows = [...new Set(members.map((agent) => agent.window))];
      windows.forEach((window, index) => {
        const inside = members.filter((agent) => agent.window === window).sort((a, b) => Boolean(b.lead) - Boolean(a.lead)); // the team lead first
        if (window === undefined) return rows(inside, indent);
        const last = index === windows.length - 1;
        const under = `${indent}${last ? "  " : "│ "}`;
        const here = current && window.startsWith(`${ownWindow}:`);
        const { team } = inside[0];
        const isTeam = Boolean(team) && inside.every((agent) => agent.team === team);
        const key = `${group} ${team}`;
        const hereWord = here ? [giving(["dim", " here "], 4)] : [];
        const teamKey = isTeam && `team:${team}`;
        const shut = isTeam && isCollapsed(teamKey);
        const pause = local && isTeam && { right: [...hereWord, ...(shut ? summary(inside, blocked) : []), button("secondary", "Pause")], rightAct: () => ([pausing, paused] = [pausing === key ? "" : key, ""]) };
        const plan = local && isTeam && teamIds.has(team) ? planRows(teamIds.get(team), under, width, wide) : undefined;
        const icon = isTeam ? ICONS.team : here ? ICONS.hereWindow : ICONS.window;
        const cannot = local && isTeam ? inside.filter((agent) => blocked.has(agent.pane)).length : 0;
        const row = { base: here ? "here" : undefined, pane: local ? inside[0].pane : door?.pane, parts: [["rule", `${indent}${last ? "└ " : "├ "}`], ...(isTeam ? [fold(teamKey)] : []), ["text", `${icon} `], [here ? "bold" : "text", window], ...(cannot ? [giving(["bad", ` ${ICONS.blocked}${cannot}`], 6)] : []), ["text", " "]], right: hereWord, ...(here && !pause ? dots : {}), ...pause };
        // In a wide pane the progress is on the row of the team, and a click on it shows the plan.
        if (shut && !pause) row.right = [...row.right, ...summary(inside, blocked)];
        if (plan && wide && !shut) row.parts.push(...plan.progress.parts.map((part) => Object.assign([...part.slice(0, 2), plan.progress.act], { step: part.step, short: part.short })));
        out.push(row);
        if (pause && pausing === key) out.push(...pauseRows(team, inside, width));
        if (shut) return;
        if (plan) out.push(...(wide ? [] : [plan.progress]), ...plan.rows);
        // Nobody works and nobody waits for the user. With steps of the plan left, the members wait
        // for something, such as a command in the background; else only the user can go on.
        // Not while the lead plans a new task: the team has one then.
        if (pause && inside.every((agent) => agent.state === "ready") && !plans()[teamIds.get(team)]?.stale) {
          const steps = plans()[teamIds.get(team)]?.steps ?? [];
          const hint = steps.some(({ status }) => status !== "done") ? `${ICONS.work} idle, plan open` : `${ICONS.idleTeam} idle, needs a task`;
          out.push({ parts: [["rule", under], ["wait", cut(hint, width - widthOf([["rule", under]]))]] });
        }
        rows(inside, under);
      });
    }
  };
  const card = (entry, time, late) => [
    { base: "card", pane: entry.target, parts: [["wait", "▎"], ["text", `${entry.type in typeNames ? ICONS[entry.type] : ICONS.question} #${entry.id} `], ...route(entry)], right: [giving([late ? "bad" : "dim", ` ${ago(time)} `], 1)] },
    { base: "card", pane: entry.target, parts: [["wait", "▎"], ["dim", preview(entry.body ?? history.get(entry.id)?.body)]], right: [["dim", " "]] },
  ];

  out.push(...syncRows(width));
  for (const { id, from, goal, team, there, members } of proposals()) {
    const rows = [
      { parts: [["text", `${ICONS.proposal} `], ["wait", there?.length ? "Add members " : "New team "], ["bold", clean(team ?? withoutSession(clean(from)))]], right: [["wait", ` ${members.length}`], giving(["wait", " members"], 3)] },
      ...clip(wrapText(clean(goal), noteWidth(width) - 4), 2).map((text) => ({ parts: [["text", text]] })),
      { right: [button("primary", "Review")] },
    ];
    out.push(...frame(rows, "wait", "card", () => showTeam(id)));
  }
  // What waits in 🌱 Evolve for the user, on one row; see retro-view.mjs.
  // Not while 🌱 is the tab: it shows all of that already.
  const openSettings = () => ((configuring = true), (scrolled = 0));
  const warning = limited ? wrapText(`${ICONS.blocked} ${limited} hit msg limit`, width - 2, 3) : [];
  if (limited) out.push(...[...warning, "点这里处理"].map((text) => ({ parts: [["bad", `  ${text}`]], act: openSettings })));
  if (tabs?.tab !== "evolve") out.push(...evolveNotice(width, () => chooseTab("evolve", "notice")));
  // Above, what always shows; the agents, made here, go to the tab 👥 Agents below.
  const top = out.length;
  section("Agent", agents.length, [button("secondary", "Settings", { icon: ICONS.settings })]);
  out[out.length - 1].rightAct = openSettings;
  if (!agents.length) out.push({ parts: [["dim", "  no agents"]] });
  tree(agents, " ");

  const allowed = machines.filter(({ on }) => on);
  section("Machines", allowed.length, [button("secondary", "Machine", { icon: ICONS.add })], () => {
    choosing = true;
    scrolled = 0;
    trouble.clear();
    loadMachines().then(draw);
  });
  for (const { name: host } of allowed) {
    const { list, problem } = remote[host] ?? {};
    const there = parseAgents(list ?? "");
    const known = list !== undefined;
    const machineKey = `machine:${host}`;
    const shut = isCollapsed(machineKey);
    out.push({ parts: [["text", " "], fold(machineKey), ["text", `${ICONS.machine} `], ["bold", clean(host)]], right: [...(shut && there.length ? summary(there, new Map()) : []), problem ? ["bad", " error "] : !known ? ["wait", " … "] : there.length ? ["good", " on "] : ["dim", " no agents "]] });
    if (shut) continue;
    if (problem) for (const text of explain(clean(problem), noteWidth(width) - 4).slice(0, 3)) out.push({ parts: [["dim", `    ${text}`]] });
    else tree(there, "   ", doorsTo(host));
  }

  const agentRows = out.splice(top);
  if (!Object.keys(agentRows[0] ?? { x: 1 }).length) agentRows.shift(); // the row that section() left above

  // The tabs below what always shows, down to the bottom: the agents, the messages, the
  // questions that wait for a reply with the queued messages, the teams to resume and 🌱 Evolve.
  // At least 6 rows stay for them.
  if (tabs.tab === "evolve" && !evolveSub) enterEvolve();
  const closed = closedTeams();
  const failed = entries.slice(0, 20).filter(({ status }) => status === "failed" || status === "expired").length;
  const unread = entries.filter(({ id }) => Number(id) > tabs.seen).length;
  const reserve = tabs.tab === "evolve" ? 8 : 7;
  if (out.length > height - reserve) out.length = Math.max(height - reserve, 0);
  if (out.length) out.push({});
  out.push(tabBar({ agents: [null], history: [unread, failed, entries.length], waiting: [questions.length + jobs.length], resume: [closed.length], evolve: [evolving.pending] }));

  // Each page is a list of cards, of one row or more; the wheel moves it by one card.
  let cards, title, count, tool = {}, empty;
  if (tabs.tab === "agents") cards = agentRows.map((row) => [row]); // it scrolls by rows; no title row
  else if (tabs.tab === "history") {
    [title, count, empty] = ["Recent", entries.length, "no messages"];
    cards = entries.map((entry) => {
      const [, mark] = statusOf(entry);
      const failed = entry.status === "failed" || entry.status === "expired";
      const bar = [failed ? "bad" : entry.type in typeNames ? entry.type : "text", "▎"];
      const time = new Date(entry.time).toLocaleString("sv-SE");
      const today = time.slice(0, 10) === new Date().toLocaleString("sv-SE").slice(0, 10);
      const act = () => {
        opened = entry.id;
        scrolled = 0;
      };
      return [
        { base: "card", act, parts: [bar, ["text", `${mark} #${entry.id} `], [bar[0], typeLabel(entry.type)]], right: [giving(["dim", ` ${today ? time.slice(11, 16) : time.slice(5, 16)} `], 1)] },
        { base: "card", act, parts: [bar, ...route(entry)], right: [["dim", " "]] },
        { base: "card", act, parts: [bar, [failed ? "bad" : "dim", failed ? clean(entry.detail) : preview(entry.body)]], right: [["dim", " "]] },
        {},
      ];
    });
  } else if (tabs.tab === "waiting") {
    [title, count, empty] = ["Waiting", questions.length + jobs.length, "nothing waiting"];
    const both = jobs.length && questions.length;
    const label = (text) => [{ parts: [["dim", `  ${text}`]] }];
    cards = [
      ...(both ? [label(`${ICONS.queued} queued`)] : []),
      ...jobs.map((job) => card(job, job.created)),
      ...(both ? [[{}, ...label(`${ICONS.question} waiting`)]] : []),
      ...questions.map((question) => card(question, question.delivered, question.reminded)),
    ];
    tool = clearWaitingButton(questions.length);
  } else if (tabs.tab === "resume") {
    [title, count, empty] = ["Resumable", closed.length, "no paused teams"];
    cards = closed.map((team) => closedTeamRows(team, width));
  } else {
    // The sub-tabs and the line below them take the place of the tool row; the row after a
    // choice comes below them.
    const evolved = evolveCards(evolveSub, width);
    cards = evolved.cards;
    tool = { evolve: [...evolveTabs(width, evolveSub, chooseSub), ...evolveLeftOver(evolved.shown, width)] };
  }
  const titled = tabs.tab !== "agents";
  // 👥 has no title row, but "^ N above" at the top once it was scrolled down.
  const above = !titled && offsets.agents > 0 ? 1 : 0;
  const room = Math.max(height - out.length - (tool.evolve?.length ?? (titled ? 1 : above)), 1); // below the tool row
  // The first card of the last page: from there on, all cards fit.
  let last = cards.length;
  for (let used = 0; last > 0 && used + cards[last - 1].length <= room; ) used += cards[--last].length;
  last = Math.min(last, Math.max(cards.length - 1, 0));
  let start;
  if (tabs.tab === "history") {
    start = first === undefined ? 0 : Math.min(Math.max(entries.findIndex(({ id }) => id === first), 0), last);
    scroll = (step) => {
      const next = Math.min(Math.max(start + step, 0), last);
      first = next ? entries[next].id : undefined;
    };
    if (start) tool = { right: [["wait", `^ ${start} new `]], rightAct: () => (first = undefined) };
  } else {
    const key = tabs.tab === "evolve" ? `evolve:${evolveSub}` : tabs.tab;
    start = Math.min(Math.max(offsets[key] ?? 0, 0), last);
    offsets[key] = start;
    scroll = (step) => (offsets[key] = Math.min(Math.max(start + step, 0), last));
  }
  // A card whose button waits for its second click shows whole: the page starts later where it
  // does not fit, or at that card when it is taller than the page. It stays there afterwards.
  const focus = cards.findIndex((card) => card.some((row) => row.focus));
  if (focus >= start) {
    const size = (from) => cards.slice(from, focus + 1).reduce((sum, card, index, list) => sum + card.length - (index === list.length - 1 && !Object.keys(card.at(-1)).length ? 1 : 0), 0) + (focus < cards.length - 1 ? 1 : 0);
    let moved = start;
    while (moved < focus && size(moved) > room) moved++;
    if (moved !== start) {
      start = moved;
      if (tabs.tab === "history") first = entries[start]?.id;
      else offsets[tabs.tab === "evolve" ? `evolve:${evolveSub}` : tabs.tab] = start;
    }
  }
  // In 👥, "^ N above" and "v N more" scroll by the rows that show between the two of them.
  const page = Math.max(height - out.length - 2, 1);
  if (tool.evolve) out.push(...tool.evolve);
  else if (!titled) start && out.push({ parts: [["dim", `  ^ ${start} above`]], act: () => scroll(-page) });
  else if (titled) out.push({ parts: [["dim", `  ${title}`], ["dim", count ? ` ${count}` : ""], ["text", " "]], ...tool });
  if (!cards.length) out.push({ parts: [["dim", `  ${empty}`]] });
  // A card that does not fit whole waits for the next page; below, how many there are. The
  // empty row at the end of a card is left out where it does not fit.
  let index = start;
  for (; index < cards.length; index++) {
    const more = index < cards.length - 1 ? 1 : 0;
    const spaced = !Object.keys(cards[index].at(-1)).length;
    const body = spaced ? cards[index].slice(0, -1) : cards[index];
    if (body.length + more > height - out.length) break;
    out.push(...body);
    if (spaced && height - out.length > more) out.push({});
  }
  if (index === start && index < cards.length) out.push(...folded(cards[index++], height - out.length - (index < cards.length ? 1 : 0)));
  if (index < cards.length) out.push({ parts: [["dim", `  v ${cards.length - index} more`]], ...(titled ? {} : { act: () => scroll(page) }) });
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
// The width that the pages are laid out in: no wider than 80 columns, so that in a wide pane,
// such as one that fills its window alone, buttons stay near what they belong to. The floor
// fills the rest.
let layoutWidth = 35;
function draw() {
  const { columns = 36, rows: height = 24 } = process.stdout;
  const width = Math.min(columns - 1, 79);
  layoutWidth = width;
  loadHistory();
  if (!history.has(opened)) opened = undefined;
  scroll = () => {};
  const proposal = deciding !== undefined && proposals().find(({ id }) => id === deciding);
  if (!proposal) deciding = picking = undefined;
  if (!proposal && !browsing?.member.global) browsing = undefined;
  const built = recipeFor ? buildRecipe(height, width) : picking ? buildExperts(height, width) : browsing ? buildBrowser(proposal?.dir ?? homedir(), height, width) : configuring ? (mirrorsOpen ? buildMirrors : buildSettings)(height, width) : proposal ? buildTeam(proposal, height, width) : (choosing ? buildMachines : opened !== undefined ? buildMessage : planning ? buildPlan : build)(height, width);
  rows = built.map((row) => compact(row, width));
  const floor = color.floor ? `\x1b[${color.floor}m` : ""; // also behind the last column and below the rows
  // After a resize (shown is empty), clear first: tmux may keep half of a wide character from
  // the old width, which would then hide a character that is written over it.
  const screen = `${shown ? "" : "\x1b[2J"}\x1b[H${rows.map((row) => `${line(row, width)}${floor}\x1b[K\x1b[0m`).join("\r\n")}${floor}\x1b[J\x1b[0m`;
  if (screen !== shown) process.stdout.write(screen);
  shown = screen;
}

// After an update, such as a git pull, start again in the same pane. Wait until the files
// stay the same for one round, because an update replaces them one by one. Every module counts,
// as the sidebar imports most of them, some through retro-view.mjs (rules.mjs, skills.mjs).
const codeVersion = () => {
  try {
    const dir = dirname(script);
    return readdirSync(dir).filter((name) => name.endsWith(".mjs")).sort().map((name) => statSync(join(dir, name)).mtimeMs).join();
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
// "gone", "here", or "unknown" when the tmux command failed: for a pane that is not there, tmux
// prints nothing and succeeds.
const paneState = async () => {
  const info = await run("tmux", ["display-message", "-p", "-t", own, "#{pane_id}\t#{pane_pid}"]);
  if (info === null) return "unknown";
  const [pane, panePid] = info.trimEnd().split("\t");
  return pane !== own || notOurs(panePid) ? "gone" : "here";
};
const paneGone = async () => (await paneState()) !== "here";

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
  const done = await run("tmux", ["set-option", "-p", "-t", own, "@pane_name", alone ? `${ICONS.center} AI Hub · q hide` : `${ICONS.center} AI Hub`]);
  if (done !== null) wasAlone = alone; // else the next round tries again
}

// A window narrower than the sidebar squeezes it to a column or so. When the window grows
// again, tmux leaves it that narrow or shares out the new width, so set the width again.
let squeezed = false;
async function restoreWidth(paneWidth, windowWidth) {
  const width = Number(paneWidth);
  if (width < SQUEEZED_WIDTH) squeezed = true;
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
    }
    // Draw also when nobody sees the pane, from the files and the agents as last seen: a capture
    // of the pane, and the first look after attaching, then show the messages, proposals and
    // rules of now, not those from when the window was last in front.
    draw();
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
  // On the main page, 1 to 5 choose a tab, Tab the next one and Shift-Tab the one before; in
  // 🌱 Evolve, left and right choose a sub-tab, up to the first and down to the last; up and down
  // scroll like the wheel. Shift-Tab and the arrows start like Esc, so they come first.
  const main = deciding === undefined && !choosing && opened === undefined && !configuring && !planning;
  const order = Object.keys(TABS);
  const tab = /^[1-5]$/.test(data) ? order[data - 1] : data === "\t" || data === "\x1b[Z" ? order[(order.indexOf(tabs?.tab) + (data === "\t" ? 1 : order.length - 1)) % order.length] : undefined;
  if (tab) return main && (chooseTab(tab), draw());
  // Keys that come together, such as a held arrow key, count one by one.
  const arrows = [...data.matchAll(/\x1b\[([ABCD])/g)];
  if (arrows.length && arrows.map(([text]) => text).join("") === data) {
    if (!main) return;
    for (const [, key] of arrows) {
      if (key === "A" || key === "B") scroll(key === "B" ? 1 : -1);
      else if (tabs?.tab === "evolve") chooseSub(SUBS[Math.min(Math.max(SUBS.indexOf(evolveSub) + (key === "C" ? 1 : -1), 0), SUBS.length - 1)]);
      draw(); // scroll() is set again by each draw
    }
    return;
  }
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
  // What was clicked: a part with its own action, on the left or on the right (both by the
  // same rule, see hitPart), else rightAct anywhere on the right, else the row's act.
  const x = click ? Number(click[1]) : 0;
  const rightFrom = layoutWidth - widthOf(row.right ?? []) + 1;
  const onRight = click && row.right?.length && x >= rightFrom && x <= layoutWidth;
  const own = (part) => (typeof part?.[2] === "function" ? part[2] : undefined);
  const chosen = click && (own(hitPart(row.parts, 1, x)) ?? (onRight ? own(hitPart(row.right, rightFrom, x)) ?? row.rightAct : undefined));
  // A click on anything but a button that waits for its second click turns that one back.
  if (click && !chosen?.confirm) clearConfirm();
  if (chosen) {
    chosen(click[2] - 1);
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
// The part of a row that column x is on, counting from column "from"; for parts and right alike.
function hitPart(list = [], from, x) {
  let column = from;
  for (const part of list) {
    const width = widthOf([[part[0], part[1]]]);
    if (x >= column && x < column + width) return part;
    column += width;
  }
}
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
// A hangup, or the end of the input, says the pane may be gone: then quit. Both can come before
// tmux removed the pane (kill-session ends the input before the hangup), so look again every half
// second, 10 times. tmux also sends a hangup when a client leaves: the pane stays, and so does
// this. A tmux command that failed, as when tmux is busy, is no sign: only 10 failures quit.
let checkingGone = false;
async function quitWhenGone() {
  if (checkingGone) return;
  checkingGone = true;
  try {
    let failed = 0;
    for (let tries = 0; tries < 10; tries++) {
      if (tries) await new Promise((resolve) => setTimeout(resolve, 500));
      const state = await paneState();
      if (state === "gone") quit();
      if (state === "unknown") failed++;
    }
    if (failed === 10) quit();
  } finally {
    checkingGone = false;
  }
}
process.on("SIGHUP", quitWhenGone);
process.stdin.on("end", quitWhenGone);
process.stdin.on("error", quitWhenGone);
refresh();

// For retro-view.mjs and repo-view.mjs, which draw their rows with these.
export { ICONS, back, browse, button, choices, compact, cut, draw, edit, focusSettings, frame, giving, heading, home, named, noteWidth, own, shortPath, withInput };
