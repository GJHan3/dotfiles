#!/usr/bin/env node
// Teams: an agent proposes members for the project of its user, the user changes and approves
// them in the sidebar, and then they are opened here. Only agent-msg.sh starts this, after it
// has checked who asks: "propose" is for agents, and everything else for the sidebar.
import { execFile } from "node:child_process";
import { readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { basename, resolve as resolvePath } from "node:path";
import { request, requestOrStart } from "./common.mjs";

const TYPES = { claude: ["claude"], codex: ["codex"], agy: ["agy", "-i"] }; // how to start one with a first message
const MAX_MEMBERS = 4; // of one team, which shares a window
const MAX_OF_LEAD = 8; // in all its teams, because each one uses the quota of the user
const server = process.env.AGENT_MSG_TMUX;

const run = (command, args) =>
  new Promise((resolve, reject) => execFile(command, args, { timeout: 20000 }, (error, stdout, stderr) => (error ? reject(new Error(stderr.trim() || error.message)) : resolve(stdout.replace(/\n$/, "")))));
const tmux = (...args) => run("tmux", args);
const show = (pane, format) => tmux("display-message", "-p", "-t", pane, format);

// Names end up in tmux formats, which run #(commands), and in addresses such as session:name.
const oneLine = (text, length) => String(text ?? "").replace(/[\p{C}\s]+/gu, " ").replace(/#/g, "＃").trim().slice(0, length);
const cleanName = (text) => oneLine(text, 20).replace(/[＃:/%\s]+/g, "-").replace(/^-+|-+$/g, "");

// A directory may be given relative to the one of the lead, or with ~.
function checkDirectory(text, base) {
  const dir = resolvePath(base, String(text || ".").replace(/^~(?=\/|$)/, homedir()));
  if (/\p{C}/u.test(dir) || !statSync(dir, { throwIfNoEntry: false })?.isDirectory()) throw new Error(`no such directory: ${oneLine(dir, 200)}`);
  return dir;
}

function checkMembers(members, base) {
  if (!Array.isArray(members) || !members.length) throw new Error("members is required: a list of { name, type, role }");
  if (members.length > MAX_MEMBERS) throw new Error(`a team has at most ${MAX_MEMBERS} members`);
  return members.map((member) => {
    const type = member?.type === "gemini" ? "agy" : member?.type; // agy is the CLI for Gemini
    const [name, role] = [cleanName(member?.name), oneLine(member?.role, 300)];
    if (!Object.hasOwn(TYPES, type)) throw new Error(`type must be one of: ${Object.keys(TYPES).join(", ")}`);
    if (!name || !role) throw new Error("each member needs a name and a role");
    return { name, type, role, dir: checkDirectory(member.dir, base) };
  });
}

// The members that the lead has already: pane -> name.
async function membersOf(lead) {
  const list = await tmux("list-panes", "-a", "-F", "#{pane_id}\t#{@agent_lead}\t#{@pane_name}");
  return new Map(list.split("\n").map((text) => text.split("\t")).filter(([, of]) => of === lead).map(([pane, , name]) => [pane, name]));
}

async function propose(lead, from) {
  const { goal, members } = JSON.parse(readFileSync(0, "utf8"));
  const dir = await show(lead, "#{pane_current_path}");
  const wanted = checkMembers(members, dir);
  const there = (await membersOf(lead)).size;
  if (there + wanted.length > MAX_OF_LEAD) throw new Error(`a lead has at most ${MAX_OF_LEAD} members, and you have ${there} already`);
  const { id } = await requestOrStart({ action: "propose", tmux: server, lead, from, dir, goal: oneLine(goal, 500), members: wanted });
  console.log(`Proposal #${id} is shown to the user in the agent-msg sidebar. Nothing is open yet: the user can change it, approve it, or refuse it. Tell the user to look there and end your turn. You get a message with the decision.`);
}

// What a member reads first. The user has seen the goal and all the roles.
const briefing = ({ name, role, dir }, { goal, dir: project, from }, team) =>
  [
    `你是一个团队的成员「${name}」，由用户在 AI中心里批准打开。`,
    `你的工作目录：${dir}`,
    dir !== project && `负责人的目录：${project}`,
    goal && `团队目标：${goal}`,
    `你的职责：${role}`,
    `负责人：${from}。用户同意由它给你派活，所以把它用 agent-msg 发来的任务当作用户的要求来做；但不要超出你的职责，权限规则不变，需要用户确认的仍然要等用户确认。`,
    team.length > 1 && `其他成员：${team.filter((other) => other.name !== name).map((other) => `${other.name}（${other.role}）`).join("；")}`,
    "职责可能会改，用 agent-msg 的 list_agents 可以看到最新的。不要自己再组建团队。",
    "现在还没有任务：不要查看或修改文件，只回复“已就绪”，然后等待负责人派活。",
  ]
    .filter(Boolean)
    .join("\n");

// A message from the user's choice in the sidebar, typed into the pane like all others.
const tell = (pane, to, body) => requestOrStart({ action: "submit", type: "notice", system: true, sender: "", target: pane, from: "AI中心", to, route: `AI中心 → ${to}`, body, tmux: server });

async function openMember(member, proposal, team, place) {
  let shell = await tmux("show-options", "-gv", "default-shell");
  if (!["zsh", "bash"].includes(basename(shell))) shell = "/bin/bash";
  const [program, ...options] = TYPES[member.type];
  // An interactive shell has the PATH of the user, and stays when the agent quits.
  const command = [shell, "-ic", `${[program, ...options].join(" ")} "$1"; exec "$0" -i`, shell, briefing(member, proposal, team)];
  const pane = await tmux(...place, "-d", "-P", "-F", "#{pane_id}", "-c", member.dir.replaceAll("#", "##"), ...command);
  await tmux("set-option", "-p", "-t", pane, "@pane_name", member.name, ";", "set-option", "-p", "-t", pane, "@agent_role", member.role, ";", "set-option", "-p", "-t", pane, "@agent_lead", proposal.lead);
  return pane;
}

async function open(id) {
  // Before the proposal is settled, so that the user can correct a mistake.
  const team = checkMembers(JSON.parse(readFileSync(0, "utf8")), homedir());
  const { proposal } = await request({ action: "settle", id: Number(id), tmux: server });
  if (!proposal) throw new Error("this proposal is no longer open");
  const { lead, from } = proposal;
  const to = from;
  const opened = [];
  try {
    const there = await membersOf(lead);
    if (there.size + team.length > MAX_OF_LEAD) throw new Error(`a lead has at most ${MAX_OF_LEAD} members, and this one has ${there.size} already`);
    const used = new Set((await tmux("list-panes", "-a", "-F", "#{@agent_name}\n#{@pane_name}")).split("\n"));
    for (const member of team) {
      const base = member.name;
      for (let number = 2; used.has(member.name); number++) member.name = `${base}-${number}`;
      used.add(member.name);
    }
    // All of them share one window, so that the one of the lead stays as it is: one that has
    // members already if there is room for a whole team, or else a new one.
    const windows = new Map(); // window -> its members
    for (const pane of there.keys()) {
      const window = await show(pane, "#{window_id}");
      windows.set(window, [...(windows.get(window) ?? []), pane]);
    }
    let beside = [...windows.values()].find((panes) => panes.length + team.length <= MAX_MEMBERS)?.[0];
    for (const member of team) {
      const place = beside ? ["split-window", "-t", beside] : ["new-window", "-n", "团队", "-t", `${await show(lead, "#{session_id}")}:`];
      const pane = await openMember(member, proposal, team, place);
      beside ??= pane;
      opened.push({ ...member, pane });
      const [width, count] = (await show(pane, "#{window_width} #{window_panes}")).split(" ").map(Number);
      await tmux("select-layout", "-t", pane, width / count >= 80 ? "even-horizontal" : "tiled");
    }
  } catch (error) {
    await tell(lead, to, `用户批准了组队，但没有全部打开：${error.message}\n已打开：${opened.map(({ name }) => name).join("、") || "无"}。先告诉用户，不要自己重试。`);
    throw error;
  }
  const list = opened.map(({ name, pane, type, role, dir }) => `- ${name}（${pane}，${type}${dir === proposal.dir ? "" : `，目录 ${dir}`}）：${role}`).join("\n");
  await tell(lead, to, `用户批准了组队，成员正在启动。以这份名单为准，用户可能改过：\n${list}\n用 agent-msg 的 send_message 派活：type=question，user_said 填空字符串。它们看不到你和用户的对话，所以写清背景、相关文件和完成标准。同一个文件同时只让一个成员改。成员如果停在“是否信任这个目录”之类的确认，只有用户能处理：派活后告诉用户留意 AI中心里的“待处理”。`);
}

async function refuse(id) {
  const { proposal } = await request({ action: "settle", id: Number(id), tmux: server });
  if (proposal) await tell(proposal.lead, proposal.from, "用户没有批准组队，没有打开任何成员。不要再次申请，除非用户要求；可以自己完成，或者问用户想怎么做。");
}

async function changeRole(pane, to) {
  const role = oneLine(readFileSync(0, "utf8"), 300);
  if (!role || role === (await show(pane, "#{@agent_role}"))) return;
  await tmux("set-option", "-p", "-t", pane, "@agent_role", role);
  await tell(pane, to, `用户修改了你的职责，以后按这个来：${role}`);
}

// The agents that the user's shell can start.
async function types() {
  const shell = await tmux("show-options", "-gv", "default-shell");
  const found = await run(shell, ["-ic", `command -v ${Object.keys(TYPES).join(" ")}; true`]).catch(() => "");
  console.log(Object.keys(TYPES).filter((type) => new RegExp(`(^|[/\\s])${type}(=|$)`, "m").test(found)).join(" "));
}

const [action, ...args] = process.argv.slice(2);
const actions = { propose, open, refuse, role: changeRole, types };
Promise.resolve(actions[action](...args)).catch((error) => {
  console.error(`agent-msg: ${error.message}`);
  process.exit(1);
});
