#!/usr/bin/env node
// Teams. The leader is the agent that the user talks to. It proposes a team: one team lead, who
// gets the tasks of the leader, and members, who work for the team lead. The user changes and
// approves the proposal in the sidebar, and then the team is opened here. Only agent-msg.sh starts this, after it
// has checked who asks: "propose" is for agents, and everything else for the sidebar.
import { execFile, spawn } from "node:child_process";
import { appendFileSync, existsSync, mkdirSync, readFileSync, realpathSync, rmdirSync, statSync } from "node:fs";
import { createHash, randomUUID } from "node:crypto";
import { homedir } from "node:os";
import { basename, dirname, join, relative, resolve as resolvePath } from "node:path";
import { fileURLToPath } from "node:url";
import { PLAN_STATUS, conversationExists, firstLine, loadArchive, loadPlans, panes, planSummary, saveTeams, saveTeamsLocked, withArchiveLock, writeArchive, writePlans } from "./archive.mjs";
import { file, readJson, request, requestOrStart, sleep, SYSTEM_SENDER } from "./common.mjs";
import { updateJson, withFileLockSync } from "./state-io.mjs";
import { expert, expertOptions, experts } from "./experts.mjs";
import { arrangeTeam, sessionSize } from "./size.mjs";
import { INTEGRATION_LEAD, architectFor, offerIntegration, onTeamDone } from "./integration.mjs";
import { KIND, alive, checkMirror, findWorkspace, leaderWorkspaces, loadJob, readWorkspace, removeJob, syncWorkspace, teamSlug, workspacePath, workspaceSpec, writeJob } from "./repo.mjs";
import { buildrootEnv } from "./repo-settings.mjs";
import { installedTypes, memberType } from "./roles.mjs";
import { checkModel, cliSupports, modelArgs, modelFor, modelLabel, modelProblem, roleKey } from "./models.mjs";
import { sweepClaudeTrust, trustClaude, untrustClaude } from "./claude-trust.mjs";
import { codexSandboxArgs } from "./codex-sandbox.mjs";
import { briefingRules, rulesFor } from "./rules.mjs";
import { installFor } from "./skills.mjs";

// How to start one with a first message ($1), and how to go on with a conversation ($2). The
// arguments from the fourth on set up an expert, see experts.mjs.
const TYPES = {
  claude: ['claude "${@:4}" "$1"', 'claude "${@:4}" --resume "$2" "$1"'],
  // It would ask to be updated first; it still updates itself later.
  codex: ['codex -c check_for_update_on_startup=false "${@:4}" "$1"', 'codex -c check_for_update_on_startup=false "${@:4}" resume "$2" "$1"'],
  agy: ['agy -i "$1"', 'agy --conversation "$2" -i "$1"'],
};
// What the user allows a member in the sidebar: "ask" as usual, "auto" where the agent decides
// itself and asks only before risky steps, or "full" without any question. $3 holds settings
// for agy for this run only, not saved, in which the directory is trusted. Codex still asks once
// in a new git project whether to trust it, but not in a project of its team's own repo workspace
// (see codexTrust); Claude asks in a directory that the user did not trust before, nor one above
// it, except in its team's own repo workspace (see trustClaudeMembers). That is kept on purpose.
const ACCESS = {
  claude: { auto: "--permission-mode auto", full: "--dangerously-skip-permissions" }, // full: no checks at all
  codex: { auto: "--approve-for-me", full: "--dangerously-bypass-approvals-and-sandbox" }, // auto stays in its sandbox
  agy: { auto: '--mode auto --settings "$3"', full: '--dangerously-skip-permissions --settings "$3"' },
};
// Gemini (agy) can lead teams, and is in TYPES and ACCESS for teams that were saved before,
// but new members are only these.
const MEMBER_TYPES = ["claude", "codex"];
export const accessOf = (type, access) => (ACCESS[type]?.[access] ? access : "ask");
const MAX_MEMBERS = 4; // of a team with its lead, and
// of a leader, because each agent uses the quota of the user. AGENT_MSG_MAX_TEAMS can only lower
// it, for the tests, so that an agent cannot raise the limit through it.
const MAX_TEAMS = Math.min(10, Number(process.env.AGENT_MSG_MAX_TEAMS) || 10);
const server = process.env.AGENT_MSG_TMUX;
const script = join(dirname(realpathSync(fileURLToPath(import.meta.url))), "agent-msg.sh");

const run = (command, args) =>
  new Promise((resolve, reject) => execFile(command, args, { timeout: 20000 }, (error, stdout, stderr) => (error ? reject(new Error(stderr.trim() || error.message)) : resolve(stdout.replace(/\n$/, "")))));
const tmux = (...args) => run("tmux", args);
const show = (pane, format) => tmux("display-message", "-p", "-t", pane, format);

// --- a git work tree for a team ---
// Teams that work in the same repository would change the same files, switch the branch under each
// other, and run tests on half-written code. So a team can get a work tree of its own, with a branch
// of its own, which shares the repository but not the files. Each member keeps "@team_worktree":
// "<repository>‖<work tree>‖<branch>", which is saved with the team. Not a tab, which separates the
// fields when the panes are listed. A repo workspace, see repo.mjs, has a fourth field: "repo".
const TREE = "‖";
const parseTree = (spec = "") => {
  const [root, path, branch, kind] = spec.split(TREE);
  return { root, path, branch, kind: kind === KIND ? KIND : undefined };
};
const git = (dir, ...args) => run("git", ["-C", dir, ...args]);
const repoOf = (dir) => git(dir, "rev-parse", "--show-toplevel").then((root) => realpathSync(root), () => "");
const isDirectory = (path) => Boolean(path && statSync(path, { throwIfNoEntry: false })?.isDirectory());
const inside = (dir, root) => dir === root || dir.startsWith(`${root}/`);

// A work tree at a new place, in the state directory, so that it does not dirty the project.
async function createWorktree(root, team) {
  const slug = teamSlug(team);
  const base = join(file("worktrees"), `${basename(root)}-${createHash("sha1").update(root).digest("hex").slice(0, 8)}`);
  mkdirSync(base, { recursive: true, mode: 0o700 });
  for (let number = 1; number < 100; number++) {
    const name = number === 1 ? slug : `${slug}-${number}`;
    const [path, branch] = [join(base, name), `team/${name}`];
    const taken = existsSync(path) || (await git(root, "show-ref", "--verify", "--quiet", `refs/heads/${branch}`).then(() => true, () => false));
    if (taken) continue;
    await git(root, "worktree", "add", "-b", branch, path, "HEAD");
    return { path: realpathSync(path), branch };
  }
  throw new Error("too many work trees with this name");
}

// The work tree of a team that was saved is gone, such as after its folder was cleaned: make it again
// from the branch, which a work tree leaves in the repository. A repo workspace is not synced again:
// that takes long, and the team would lose what it did not upload.
async function ensureWorktree(spec) {
  const { root, path, branch, kind } = parseTree(spec);
  if (kind === KIND || statSync(path, { throwIfNoEntry: false })?.isDirectory()) return;
  await git(root, "worktree", "prune").catch(() => {});
  await git(root, "worktree", "add", path, branch).catch(() => {});
}

// A member works in the same subdirectory of the work tree as of the repository, or else at its top.
function moveMember(member, root, tree, spec) {
  const moved = join(tree.path, relative(root, realpathSync(member.dir)));
  member.worktree = spec;
  member.dir = statSync(moved, { throwIfNoEntry: false })?.isDirectory() ? moved : tree.path;
}

// Members whose directory is in a repository work in the work tree of the team instead; "create"
// makes it when the team has none yet. Returns the work trees that were made. A repo workspace of
// the team, in trees, takes the members whose directory is in the leader's workspace.
async function useWorktrees(members, trees, team, create) {
  const made = [];
  for (const member of members) {
    const workspace = [...trees.values()].find(({ kind, root }) => kind === KIND && inside(realpathSync(member.dir), root));
    if (workspace) {
      moveMember(member, workspace.root, workspace, workspaceSpec(workspace.root, workspace.path, workspace.branch));
      continue;
    }
    const root = await repoOf(member.dir);
    if (!root) continue;
    let tree = trees.get(root);
    if (!tree && create) {
      tree = await createWorktree(root, team);
      trees.set(root, tree);
      made.push({ root, ...tree });
    }
    if (!tree) continue;
    moveMember(member, root, tree, [root, tree.path, tree.branch].join(TREE));
  }
  return made;
}
const dropWorktrees = (made) => Promise.all(made.map(({ root, path, branch }) => git(root, "worktree", "remove", "--force", path).then(() => git(root, "branch", "-D", branch)).catch(() => {})));

// Names end up in tmux formats, which run #(commands), and in addresses such as session:name.
const oneLine = (text, length) => String(text ?? "").replace(/[\p{C}\s]+/gu, " ").replace(/#/g, "＃").trim().slice(0, length);
const cleanName = (text) => oneLine(text, 20).replace(/[＃:/%\s]+/g, "-").replace(/^-+|-+$/g, "");

// A directory may be given relative to the one of the lead, or with ~.
function checkDirectory(text, base) {
  const dir = resolvePath(base, String(text || ".").replace(/^~(?=\/|$)/, homedir()));
  if (/\p{C}/u.test(dir) || !statSync(dir, { throwIfNoEntry: false })?.isDirectory()) throw new Error(`no such directory: ${oneLine(dir, 200)}`);
  return dir;
}

// Two roles come with agent-msg, as experts: the architect, which every new team has, and the
// team lead that only coordinates, which a leader may ask for. Without one, the architect leads.
const ARCHITECT = "架构";
const COORDINATOR = "组长";
const BUILT_IN = [ARCHITECT, COORDINATOR];

function checkMembers(members, base) {
  if (!Array.isArray(members) || !members.length) throw new Error("members is required: a list of { name, type, role }");
  if (members.length > MAX_MEMBERS) throw new Error(`a team has at most ${MAX_MEMBERS} members`);
  const installed = installedTypes();
  return members.map((member) => {
    const known = member?.expert ? expert(String(member.expert)) : undefined;
    if (member?.expert && !known) throw new Error(`there is no expert called ${oneLine(member.expert, 40)}; see: agent-msg experts`);
    const asked = member?.type === "gemini" ? "agy" : member?.type; // agy is the CLI for Gemini
    const [name, role] = [cleanName(member?.name || known?.name), oneLine(member?.role || known?.role, 300)];
    // The architect and the team lead may run as either type; other experts have their own.
    const type = memberType({ asked: known && !(BUILT_IN.includes(known.name) || known.architect) ? undefined : asked, expertType: known?.type, member: { name, role }, installed });
    if (type === "agy") throw new Error("Gemini (agy) can lead a team, but cannot be a member; choose claude or codex");
    if (!MEMBER_TYPES.includes(type)) throw new Error(`type must be one of: ${MEMBER_TYPES.join(", ")}`);
    if (!name || !role) throw new Error("each member needs a name and a role");
    // Only the sidebar may set access, see open().
    const [architect, coordinator] = [known?.name === ARCHITECT || Boolean(known?.architect), known?.name === COORDINATOR];
    return { name, type, role, dir: checkDirectory(member.dir, base), lead: Boolean(member.lead), architect, coordinator, access: accessOf(type, member.access), expert: member.expert, key: roleKey({ name, role, architect, coordinator }) };
  });
}

// --- the model of a member, see models.mjs ---
// What the user chose for single members, by the sidebar's "model" action, until the proposal is
// settled or the team restored: { "<proposal id>" or "restore:<team id>": { <name>: { model, effort } } }.
const onceFile = () => file("model-once.json");
const MODEL_NAME = /^[\w.:\[\]-]{0,64}$/;
function onceChoices(key) {
  const all = readJson(onceFile(), {});
  return all && typeof all[key] === "object" && all[key] ? all[key] : {};
}
function writeOnce(change) {
  updateJson(onceFile(), {}, (all) => change(all ?? {}), { mode: 0o600 });
}
const dropOnce = (key) => {
  try {
    writeOnce(({ [key]: _, ...others }) => others);
  } catch {}
};

// The model and effort for a member: { model, effort, modelSource, modelNote, modelSet }. once:
// what the user chose for it on the proposal or the restore page. A model that may not start is
// kept, as the user chose it, but said; an effort that the model does not take is replaced.
function chooseModel(member, once) {
  const known = member.expert ? expert(String(member.expert)) : undefined;
  const chosen = modelFor({ key: member.key ?? roleKey(member), type: member.type, expert: known && { type: known.type, model: known.model, effort: known.effort }, once });
  const checked = checkModel(member.type, chosen);
  const notes = checked.ok ? [] : [checked.note];
  if (!checked.ok && checked.effort !== chosen.effort && chosen.effort) chosen.effort = checked.effort;
  if (chosen.model || chosen.effort) {
    const supports = cliSupports(member.type);
    if (chosen.model && !supports.model) notes.push(`这个版本的 ${member.type} 不支持指定模型，用默认`);
    if (chosen.effort && !supports.effort) notes.push(`这个版本的 ${member.type} 不支持指定强度，用默认`);
  }
  return { model: chosen.model, effort: chosen.effort, modelSource: chosen.source, modelNote: notes.join("；"), modelSet: MEMBER_TYPES.includes(member.type) };
}
// "，模型 opus·high" for the lists of members, with what is wrong with it.
const modelText = (member) => (member.modelSet ? `，模型 ${modelLabel(member)}${member.modelNote ? `（${member.modelNote}）` : ""}` : "");

// From the sidebar: the model and effort of one member, for this proposal ("<id>") or this restore
// ("restore:<team id>") only; "" is the agent's default. The settings stay as they are.
async function setModel(key, name, model = "", effort = "") {
  if (!/^(\d+|restore:[\w-]+)$/.test(String(key))) throw new Error("unknown proposal");
  if (!MODEL_NAME.test(model) || !MODEL_NAME.test(effort)) throw new Error("模型或强度的名字不对");
  const who = cleanName(name);
  if (!who) throw new Error("which member?");
  writeOnce((all) => ({ ...all, [key]: { ...(all[key] ?? {}), [who]: { model, effort } } }));
  console.log(modelLabel({ model, effort }));
}

// After the members started: one that quits within a minute, or whose screen says that the model
// is the problem, is told to the leader, with what the screen shows. In a process of its own, so
// that the sidebar does not wait. Each start, and each problem, is logged in model-launches.jsonl.
const logLaunch = (entry) => {
  try {
    appendFileSync(file("model-launches.jsonl"), `${JSON.stringify({ time: Date.now(), ...entry })}\n`, { mode: 0o600 });
  } catch {}
};
function watchStarts(leader, from, team, members) {
  const watched = members.filter(({ pane, modelSet }) => pane && modelSet).map(({ pane, name, type, model, effort, modelSource }) => ({ pane, name, type, model, effort, source: modelSource }));
  for (const member of watched) logLaunch({ event: "start", team, ...member });
  if (!watched.length) return;
  try {
    spawn(process.execPath, [fileURLToPath(import.meta.url), "watch", JSON.stringify({ leader, from, team, members: watched })], { detached: true, stdio: "ignore", env: process.env }).unref();
  } catch {}
}
const WATCH_MS = Number(process.env.AGENT_MSG_MODEL_WATCH_MS) || 60000;
async function watch(spec) {
  const { leader, from, team, members } = JSON.parse(spec);
  const left = new Set(members);
  for (const started = Date.now(); left.size && Date.now() - started < WATCH_MS; await sleep(Math.min(5000, WATCH_MS / 4))) {
    for (const member of [...left]) {
      const status = await show(member.pane, "#{pane_id}\t#{@agent_exit}").catch(() => "");
      const [pane, exit] = status.split("\t");
      if (pane !== member.pane) {
        left.delete(member); // closed: by the user, or the team was paused
        continue;
      }
      const screen = await tmux("capture-pane", "-p", "-J", "-t", member.pane, "-S", "-40").catch(() => "");
      const problem = modelProblem(screen);
      if (!exit && !problem) continue;
      left.delete(member);
      const last = screen.split("\n").map((line) => line.trimEnd()).filter(Boolean).slice(-8).join("\n");
      logLaunch({ event: "problem", team, ...member, exit: exit || undefined, problem: problem || undefined });
      await tell(
        leader,
        from,
        `「${team}」的成员 ${member.name}（${member.pane}，${member.type}，模型 ${modelLabel(member)}）启动后${exit ? `退出了（退出码 ${exit}）` : "报了错"}，可能是模型或强度不能用${problem ? `：${problem}` : ""}。屏幕最后几行：\n${last || "（空）"}\n` +
          "告诉用户：可以在 AI中心 的设置 → Models 里换这个角色的模型，或者关掉这个成员、用 Default 重新组队或恢复。不要自己重试。",
      ).catch(() => {});
    }
  }
}

// All members of teams: { pane, leader, team, name, lead, architect }.
async function everybody() {
  const list = await tmux("list-panes", "-a", "-F", "#{pane_id}\t#{@agent_lead}\t#{@team_name}\t#{@team_lead}\t#{@pane_name}\t#{@team_architect}");
  return list
    .split("\n")
    .map((text) => text.split("\t"))
    .filter(([, leader, team]) => leader && team)
    .map(([pane, leader, team, lead, name, architect]) => ({ pane, leader, team, name, lead: lead === "1", architect: architect === "1" }));
}

// The members that a team of this leader has already, after checking that the new ones fit.
async function checkTeam(leader, team, wanted) {
  if (!team) throw new Error("team is required: a short name for the team");
  const own = (await everybody()).filter((member) => member.leader === leader);
  const there = own.filter((member) => member.team === team);
  if (there.length + wanted.length > MAX_MEMBERS) throw new Error(`a team has at most ${MAX_MEMBERS} members, and 「${team}」 has ${there.length} already`);
  const teams = new Set(own.map((member) => member.team)).add(team);
  if (teams.size > MAX_TEAMS) throw new Error(`a leader has at most ${MAX_TEAMS} teams; the user can close one first`);
  if (there.length) {
    if (wanted.some(({ architect, coordinator, lead }) => architect || coordinator || lead)) throw new Error(`「${team}」 has its architect and its lead already; add only members who do the work`);
    return there;
  }
  // A new team: one architect, at most one team lead who only coordinates, and else the
  // architect leads. Nobody else can lead.
  const architects = wanted.filter(({ architect }) => architect);
  const coordinators = wanted.filter(({ coordinator }) => coordinator);
  if (architects.length !== 1) throw new Error(`a new team has exactly one ${ARCHITECT}`);
  if (coordinators.length > 1) throw new Error(`a team has at most one ${COORDINATOR}`);
  for (const member of wanted) member.lead = member === (coordinators[0] ?? architects[0]);
  return there;
}

async function propose(leader, from) {
  const { goal, team: called, members, lead } = JSON.parse(readFileSync(0, "utf8"));
  const dir = await show(leader, "#{pane_current_path}");
  const team = cleanName(called);
  if (!Array.isArray(members) || !members.length) throw new Error("members is required: a list of { name, type, role }");
  if (members.some((member) => [...BUILT_IN, INTEGRATION_LEAD].includes(member?.expert) || BUILT_IN.includes(member?.name)))
    throw new Error(`agent-msg adds the ${ARCHITECT} to a new team itself, and the ${COORDINATOR} when you set lead=true; list only the members who do the work`);
  // Only agent-msg sets these.
  const workers = members.map(({ lead: _lead, architect: _architect, ...member } = {}) => member);
  const isNew = !(await everybody()).some((member) => member.leader === leader && member.team === team);
  if (!isNew && lead) throw new Error(`「${team}」 is open already; a ${COORDINATOR} can only come with a new team`);
  const roles = isNew ? [{ expert: architectFor(team) }, ...(lead ? [{ expert: COORDINATOR }] : [])] : [];
  // The user decides access and the model; a leader cannot set them.
  const wanted = checkMembers([...roles, ...workers], dir).map(({ access, ...member }) => ({ ...member, ...chooseModel(member) }));
  const there = await checkTeam(leader, team, wanted);
  // In a git repository the user can give the team a work tree of its own. It is suggested when
  // another team already works in the same repository. A team that has one, keeps it. A repo
  // workspace comes first: each of its projects is a git repository, but a team in one project
  // would still share all the others.
  const root = findWorkspace(dir);
  const workspace = root ? await readWorkspace(root) : undefined;
  const repo = root ? "" : await repoOf(dir);
  const dirty = repo ? Boolean(await git(repo, "status", "--porcelain").catch(() => "")) : false;
  const top = root || repo;
  const shared = Boolean(top) && (await panes()).some((other) => other.agent_lead && other.team_name && other.team_name !== team && other.dir && inside(other.dir, top));
  const worktree = there.length ? await show(there[0].pane, "#{@team_worktree}").catch(() => "") : "";
  const { id, replaced = [] } = await requestOrStart({ action: "propose", tmux: server, lead: leader, from, dir, goal: oneLine(goal, 500), team, there: there.map(({ name }) => name), members: wanted, repo, dirty, shared, worktree, workspace });
  const models = wanted.map((member) => `\n- ${member.name}：${modelLabel(member)}${member.modelNote ? `（${member.modelNote}）` : ""}`).join("");
  console.log(`Proposal #${id} is shown to the user in the agent-msg sidebar. Nothing is open yet: the user can change it, approve it, or refuse it. Tell the user to look there and end your turn. You get a message with the decision.` + `\nModels (set by the user in the sidebar; you cannot choose them):${models}` + replaced.map((old) => `\n这条申请替换了你之前的「${old.team}」申请（#${old.id}），那条已作废。`).join(""));
}

// What a team in a repo workspace has to know: where it works, what it must not do, and how to
// build with Buildroot without getting in the way of others.
function repoBriefing({ root, path, branch }, lead) {
  return [
    `你们在独立的 repo 工作区 ${path} 里工作，它按领导工作区 ${root} 的 manifest 同步而来，每个项目都开了分支 ${branch}。只在这个工作区里改，只在 ${branch} 上提交；不要改领导的目录，不要切换分支、stash、reset --hard，也不要再 repo sync（它会动大家的分支，需要时先问组长）。`,
    "不要 repo upload、git push，也不要改 Gerrit 上的任何东西；上传由用户做。",
    "Buildroot：BR2_DL_DIR（共享下载目录）和 BR2_CCACHE_DIR（共享 ccache）已经在你的环境里设好（默认在团队工作区根目录的 buildroot/ 下），echo 一下就能看到，所有团队共用，不要改。" +
      "要用 ccache，就在你们自己输出目录的 .config 里打开 BR2_CCACHE 和 BR2_CCACHE_USE_BASEDIR（make O=<输出目录> menuconfig 或 scripts/config），不要改 defconfig；BR2_CCACHE_USE_BASEDIR 让不同工作区也能命中同一份缓存。" +
      `输出目录只用你们工作区里的：工程默认的输出目录如果在工作区外，就用 make O=${path}/output/<名字>，不要和领导或别的团队共用。` +
      "改某个软件包的源码时，在输出目录里放 local.mk，写 <包名>_OVERRIDE_SRCDIR = <工作区里的源码路径>，再用 make O=<输出目录> <包名>-rebuild 只重编这个包。",
    lead &&
      `全部完成后向领导汇报：改了哪些项目（repo status、repo forall -p -c 'git log --oneline @{upstream}..HEAD'）、每个项目的分支和提交，以及建议的 Gerrit topic 名（只用 ASCII，例如 team-<英文短名>）。上传由用户做。`,
  ]
    .filter(Boolean)
    .join("\n");
}

// The rules that the user accepted for the roles of a member, see rules.mjs. openMembers marks the
// pane with them (@agent_rules), so that a round knows which rules its members had.
function shownRules(member) {
  let rules = [];
  try {
    rules = rulesFor(member);
  } catch {} // a broken rules.json must not keep a team from opening
  member.rules = rules.map(({ id }) => id);
  return rules;
}
// The skills that the user accepted for the roles of a member, see skills.mjs: the text for the
// briefing. openMembers marks the pane with them (@agent_skills), and openAgent passes a Claude
// member the plugin with them.
function shownSkills(member) {
  let found = { ids: [], args: [], text: "" };
  try {
    found = installFor(member);
  } catch {} // a broken skills.json must not keep a team from opening
  member.skills = found.ids;
  member.skillArgs = found.args;
  return found.text;
}

// What a member reads first. The user has seen the goal and all the roles.
function briefing(member, { goal, dir: project, from }, team, all) {
  const { name, role, dir, lead, architect } = member;
  const others = all.filter((other) => other !== member);
  const head = others.find((other) => other.lead);
  const list = others.map((other) => `- ${other.name}${[other.lead && "组长", other.architect && "架构"].filter(Boolean).map((title) => `（${title}）`).join("")}${other.role ? `：${other.role}` : ""}`).join("\n");
  const designer = others.find((other) => other.architect);
  const tree = parseTree(member.worktree);
  const { root, branch } = tree;
  return [
    `${firstLine(team, lead, name)}，由用户在 AI Hub 里批准打开。`,
    `你的工作目录：${dir}`,
    dir !== project && `领导的目录：${project}`,
    tree.kind === KIND && repoBriefing(tree, lead),
    branch &&
      tree.kind !== KIND &&
      `你们在独立的 git 工作区里工作，分支是 ${branch}，和领导的 ${root} 互不影响：它从当时最新的提交开始，没提交的改动和 .env 这类没提交的文件都不在里面。整个团队共用这一个分支，所以只在这个分支上提交，不要切换分支、不要 stash、不要 reset --hard、不要强制推送，也不要改领导的目录。${lead ? "全部完成后，向领导汇报分支名和提交，怎么合并回去由领导和用户决定。" : ""}`,
    member.type === "codex" && branch && tree.kind !== KIND && "提交用 agent-msg 的 commit 工具（列出你改的文件和提交信息），不要在 shell 里 git commit。",
    goal && `团队目标：${goal}`,
    `你的职责：${role}`,
    architect
      ? `你是团队的架构：负责整体设计、模块和接口的划分、技术选型，其他人按你的设计做。${lead ? "你同时是组长。" : "设计好后交给组长，由组长派活；有人偏离设计时告诉组长。"}`
      : designer && `架构是${designer.name}：整体设计、接口和技术选型听它的，有疑问先问它。`,
    list && `${lead ? "你的组员" : "团队其他人"}：\n${list}`,
    ...(lead
      ? [
          `领导：${from}。用户同意由它给你的团队派任务，所以把它用 agent-msg 发来的任务当作用户的要求来做。`,
          "收到任务后由你负责到底：拆分，给组员派活，检查结果，有问题就退回去改。派活用 send_message：type=question，to=组员的名字，user_said 填空字符串。组员看不到你收到的任务，所以写清背景、相关文件和完成标准。同一个文件同时只让一个人改。",
          "接到任务后第一件事是用 update_team_plan 写下计划：当前在做什么，以及每一步、负责人和状态；写出之前，AI Hub 显示团队正在规划（planning）。之后每当一步开始、完成或受阻就更新一次，用户和领导靠它了解进度。",
          "派完就结束这一轮，组员的回复会自动送来。全部完成后，用 type=reply 回复领导那条任务的编号，只回复一次：结果、依据（例如测试结果、改了哪些文件）、没解决的问题。缺人就告诉领导，你不能自己组队。",
          "测试交给负责测试的成员跑，整理每个测试的最后一行和退出码；你和架构只看结果、做决定、汇报，不要自己占着时间等测试。在团队分支上只跑和本次改动相关的测试，不跑全套：改了哪个模块就跑对应的测试文件，改 bootstrap 跑 syntax.sh、smoke.sh 和对应的 --dry-run，一律加 git diff --check；派活时写明要跑哪几项、在哪个提交上跑、要贴最后一行和退出码。real-agents.sh 只在改了投递、屏幕识别或真实 agent 启动的代码时跑。全套测试只在集成合并后跑一次，推送后 GitHub CI 照常自动跑。研发改完后由测试成员在最终提交上重跑这几项。只有没有测试成员或它不可用（暂停、卡住）时才自己跑，并在汇报里说明原因。",
        ]
      : [
          `组长：${head?.name ?? "还没有"}。用户同意由组长给你派活，所以把组长用 agent-msg 发来的任务当作用户的要求来做，完成后回复组长。`,
          "其他团队或 agent 直接找你时，可以回答问题，但不要替它们改东西，请它们去找你的组长。",
          "如果你负责测试：只跑和本次改动相关的测试（组长指定的那几项），不跑全套（全套测试只在集成合并后跑一次）；在组长指定的最终提交上跑，结果注明提交号、每个测试的最后一行和退出码。别的团队可能同时在跑测试，机器忙时可能出偶发失败：只对失败的那一项在机器空闲时重跑确认（最多 3 次，3 次都过记偶发，每次都失败才算真问题）。",
        ]),
    "不要超出你的职责。权限规则不变，需要用户确认的仍然要等用户确认。职责可能会改，用 agent-msg 的 list_agents 可以看到最新的。",
    briefingRules(shownRules(member)),
    shownSkills(member),
    `现在还没有任务：不要查看或修改文件，只回复“已就绪”，然后等待${lead ? "领导" : "组长"}派活。`,
  ]
    .filter(Boolean)
    .join("\n");
}

// A message from the user's choice in the sidebar, typed into the pane like all others.
const tell = (pane, to, body) => requestOrStart({ action: "submit", type: "notice", system: true, sender: "", target: pane, from: SYSTEM_SENDER, to, route: `${SYSTEM_SENDER} → ${to}`, body, tmux: server });

// Codex trusts a folder by its git root and asks once in a new one, and each project of a repo
// workspace is one: a member of a team in its own repo workspace trusts its project, for this run
// only (not saved in config.toml). Nothing when the workspace is gone, or the member is outside it.
async function codexTrust(dir, worktree) {
  const { path, kind } = parseTree(worktree);
  if (kind !== KIND || !isDirectory(path) || !isDirectory(dir)) return [];
  const [space, here] = [realpathSync(path), realpathSync(dir)];
  if (!inside(here, space)) return [];
  const top = await repoOf(here);
  // JSON escapes a path the way a TOML basic string needs it.
  return ["-c", `projects={${JSON.stringify(top && inside(top, space) ? top : here)}={trust_level="trusted"}}`];
}

// Claude asks the same in each project, and inherits trust from a folder above: its members in a
// team's own repo workspace get the workspace trusted in its config, see claude-trust.mjs. Never
// stops the members; the leader learns what failed. "" or that sentence.
function trustClaudeMembers(members) {
  const roots = new Set(members.filter(({ type }) => type === "claude").map(({ worktree }) => parseTree(worktree)).filter(({ kind, path }) => kind === KIND && isDirectory(path)).map(({ path }) => realpathSync(path)));
  const notes = [...roots].map((root) => {
    try {
      return trustClaude(root);
    } catch (error) {
      return { ok: false, note: error.message };
    }
  }).filter(({ ok }) => !ok).map(({ note }) => note);
  return notes.length ? `没能预先信任 Claude 成员的工作区：${notes.join("；")}；成员会弹信任框。` : "";
}
const untrust = (root) => {
  try {
    untrustClaude(root);
  } catch {}
};
// The keys of team workspaces that are gone; reads only when there are none.
const sweep = () => {
  try {
    sweepClaudeTrust();
  } catch {}
};

// Open an agent in a pane at a place, such as ["split-window", "-t", "%3"], and set its options.
async function openAgent({ type, dir, conversation, access, free, expert: called, lead, worktree, skillArgs, model, effort, modelSet }, text, place, options) {
  access = accessOf(type, free ? "full" : access); // free: saved by the first version
  let shell = await tmux("show-options", "-gv", "default-shell");
  if (!["zsh", "bash"].includes(basename(shell))) shell = "/bin/bash";
  // An interactive shell has the PATH of the user, and stays when the agent quits.
  // The model and effort, see chooseModel: for an expert they go where its own would, and
  // only what this CLI takes. Without modelSet, such as for a leader, nothing is added.
  const chosen = modelSet ? { model: model ?? "", effort: effort ?? "" } : undefined;
  const supports = chosen && (chosen.model || chosen.effort) ? cliSupports(type) : { model: true, effort: true };
  const setup = called ? expertOptions(called, type, chosen, supports) : { args: chosen ? modelArgs(type, chosen, supports) : [] };
  // A team lead that runs Claude checks its plan before it ends a turn; the others are reminded
  // by agent-msg.sh when they send or get a message.
  if (type === "claude" && skillArgs?.length) setup.args = [...setup.args, ...skillArgs]; // the team's skills, see skills.mjs
  if (lead && type === "claude") setup.args = [...setup.args, "--settings", JSON.stringify({ hooks: { Stop: [{ hooks: [{ type: "command", command: `'${script.replaceAll("'", "'\\''")}' plan-check` }] }] } })];
  if (type === "codex") setup.args = [...setup.args, ...(await codexTrust(dir, worktree))];
  if (type === "codex" && access === "auto") setup.args = [...setup.args, ...codexSandboxArgs()]; // tmux in its sandbox, see codex-sandbox.mjs
  let start = TYPES[type][conversation ? 1 : 0];
  if (access !== "ask") start = start.replace(/^\S+ /, (program) => `${program}${ACCESS[type][access]} `);
  if (setup.home) start = `CODEX_HOME="$3" ${start}`; // $3: settings for agy, or this for Codex
  if (parseTree(worktree).kind === KIND) start = `${buildrootEnv()} ${start}`;
  // @agent_exit: that the agent quit, and how, for the check after the start (see watch). The cd
  // first: once the directory of the tmux server is deleted, tmux 3.8a ignores -c, and the new pane
  // is in the deleted one (#1606); a failed cd sets @agent_exit, and the agent does not start.
  const command = [shell, "-ic", `cd -- '${dir.replaceAll("'", "'\\''")}' && ${start}; tmux set-option -p -t "$TMUX_PANE" @agent_exit "$?" 2>/dev/null; exec "$0" -i`, shell, text, conversation ?? "", setup.home ?? JSON.stringify({ trustedWorkspaces: [dir] }), ...setup.args];
  const pane = await tmux(...place, "-d", "-P", "-F", "#{pane_id}", "-c", dir.replaceAll("#", "##"), ...command);
  // "Default" for the agent's own, so that a restore tells it from a pane of an older version.
  const started = chosen && { "@agent_model": (supports.model && chosen.model) || "Default", "@agent_effort": (supports.effort && chosen.effort) || "Default" };
  const set = Object.entries({ ...options, "@agent_type": type, "@agent_conversation": conversation, "@agent_access": access, "@agent_expert": called, ...started }).filter(([, value]) => value);
  await tmux(...set.flatMap(([option, value], index) => [...(index ? [";"] : []), "set-option", "-p", "-t", pane, option, value]));
  return pane;
}

// Open members in the window of their team: a new one, so that the one of the leader stays as it
// is, or beside a member. Calls "opened" for each. Then all members there get the same size, see
// size.mjs.
async function openMembers({ id, team, leader, beside }, members, text, opened) {
  const session = await show(leader, "#{session_id}");
  // A session without a terminal gives new windows only 80x24, or the size of a terminal of
  // another session: its default-size is set for the first frame, and the window of the team is
  // made large enough once it is there; see size.mjs.
  const there = beside ? (await tmux("list-panes", "-t", beside, "-F", "#{@team_name}")).split("\n").filter(Boolean).length : 0;
  const count = there + members.length;
  await sessionSize(tmux, beside ?? leader, count, { grow: Boolean(beside) });
  for (const member of members) {
    const place = beside ? ["split-window", "-t", beside] : ["new-window", "-n", team, "-t", `${session}:`];
    delete member.rules;
    delete member.skills;
    delete member.skillArgs;
    const body = text(member); // sets member.rules and member.skills when it is a briefing
    const options = { "@agent_rules": member.rules?.join(" "), "@agent_skills": member.skills?.join(" "), "@pane_name": member.name, "@agent_role": member.role, "@agent_lead": leader, "@team_name": team, "@team_lead": member.lead ? "1" : "", "@team_architect": member.architect ? "1" : "", "@team_id": id, "@team_worktree": member.worktree };
    const pane = await openAgent(member, body, place, options).catch(async (error) => {
      if (!beside || !/no space/i.test(error.message)) throw error;
      await tmux("select-layout", "-t", beside, "tiled"); // room for one more until all are arranged
      return openAgent(member, body, place, options);
    });
    if (!beside) {
      await tmux("set-option", "-w", "-t", pane, "@agent_msg_team_window", "1");
      await sessionSize(tmux, pane, count, { grow: true }); // before the others are opened beside it
    }
    beside ??= pane;
    opened(member, pane);
  }
  if (beside) await arrangeTeam(tmux, beside, { force: true }).catch(() => {});
}

const numbered = (name, used) => {
  let result = name;
  for (let number = 2; used.has(result); number++) result = `${name}-${number}`;
  return result;
};

async function open(id) {
  sweep();
  // Before the proposal is settled, so that the user can correct a mistake.
  const input = JSON.parse(readFileSync(0, "utf8"));
  const members = checkMembers(input.members, homedir());
  // The model of each member: what the user chose for it on the proposal, else as set.
  const once = onceChoices(String(id));
  members.forEach((member, index) => {
    const asked = input.members[index];
    const chosen = asked?.modelOnce ? { model: String(asked.model ?? ""), effort: String(asked.effort ?? "") } : once[member.name];
    Object.assign(member, chooseModel(member, chosen && MODEL_NAME.test(chosen.model ?? "") && MODEL_NAME.test(chosen.effort ?? "") ? chosen : undefined));
  });
  const { proposals = [] } = await request({ action: "status" });
  const waiting = proposals.find((other) => other.id === Number(id) && other.tmux === server);
  if (!waiting) throw new Error("this proposal is no longer open");
  // Members without their leader would wait for tasks that never come. The proposal stays, so
  // that the user sees why; Refuse closes it.
  const leaderThere = await show(waiting.lead, "#{pane_id}").then((pane) => pane === waiting.lead, () => false);
  if (!leaderThere) throw new Error("领导已经不在了，点 Refuse 关掉这条申请");
  // Other agents find a team by its name, so two leaders cannot use the same one.
  const taken = new Set((await everybody()).filter(({ leader }) => leader !== waiting.lead).map(({ team }) => team));
  const team = numbered(cleanName(input.team), taken);
  const there = await checkTeam(waiting.lead, team, members);
  if (input.isolate && waiting.workspace && !there.length) return openWorkspace(id, input, waiting, team, members);
  // Before the proposal is settled, so that the user can try again when git refuses.
  const trees = new Map();
  const kept = there[0] ? await show(there[0].pane, "#{@team_worktree}") : "";
  if (kept) trees.set(parseTree(kept).root, parseTree(kept));
  const made = await useWorktrees(members, trees, team, Boolean(input.isolate) && !there.length);
  const { proposal } = await request({ action: "settle", id: Number(id), tmux: server });
  if (!proposal) {
    await dropWorktrees(made);
    throw new Error("this proposal is no longer open");
  }
  Object.assign(proposal, { team });
  dropOnce(String(id));
  await launch(proposal, members, there, made);
}

// Open the members of a settled proposal, and tell the leader. made: the work trees that were
// made for the team, or its repo workspace. id: of the team, when it has one already.
async function launch(proposal, members, there, made, id) {
  const { lead: leader, from, team } = proposal;
  const trustNote = trustClaudeMembers(members);
  const opened = [];
  try {
    const used = new Set(there.map(({ name }) => name));
    for (const member of members) used.add((member.name = numbered(member.name, used)));
    const beside = there[0]?.pane;
    const teamId = id || (beside && (await show(beside, "#{@team_id}"))) || randomUUID();
    const text = (member) => briefing(member, proposal, team, [...there, ...members]);
    await openMembers({ id: teamId, team, leader, beside }, members, text, (member, pane) => opened.push({ ...member, pane }));
  } catch (error) {
    await tell(leader, from, `用户批准了「${team}」的组队申请（#${proposal.id}），但没有全部打开：${error.message}\n已打开：${opened.map(({ name }) => name).join("、") || "无"}。先告诉用户，不要自己重试。`);
    throw error;
  }
  await saveTeams(server, { [team]: proposal.goal }).catch(() => {}); // the daemon does it again in a minute
  const workspace = made.find(({ kind }) => kind === KIND);
  watchStarts(leader, from, team, opened);
  const list = opened.map((member) => { const { name, pane, type, role, dir, lead, architect } = member; return `- ${name}${architect ? "（架构）" : ""}${lead ? "（组长）" : ""}（${pane}，${type}${modelText(member)}${dir === proposal.dir ? "" : `，目录 ${dir}`}）：${role}`; }).join("\n") +
    (workspace
      ? `\n团队在独立的 repo 工作区 ${workspace.path}，每个项目都开了分支 ${workspace.branch}，不会动你的工作区。完成后组长会汇报改了哪些项目和提交，上传由用户做。`
      : made.length ? `\n团队在独立的 git 工作区里，不会动你的目录：${made.map(({ path, branch }) => `${path}（分支 ${branch}）`).join("、")}。${proposal.dirty ? "你的目录有没提交的改动，它们不在团队的工作区里。" : ""}完成后组长会汇报分支，由你和用户决定怎么合并。` : "");
  const old = there.find(({ lead }) => lead);
  if (old) await tell(old.pane, `${team}:${old.name}`, `你的团队来了新组员，由用户批准，正在启动：\n${list}`);
  // The first isolated team of a leader brings the integration team along; see integration.mjs.
  const offered = made.length && !there.length ? await offerIntegration({ server, leader, from, dir: proposal.dir, team, isolated: true }).catch(() => "") : "";
  await tell(
    leader,
    from,
    `用户批准了「${team}」的组队申请（#${proposal.id}），正在启动。以这份名单为准，用户可能改过：\n${list}\n` +
      `把整个任务交给组长，不要绕过它给组员派活：send_message，type=question，to=${team}，user_said 填空字符串。组长看不到你和用户的对话，所以写清目标、背景、限制和完成标准，怎么拆分由它决定。它全部完成后会回复你一次，由你验收并告诉用户。\n` +
      "成员如果停在“是否信任这个目录”之类的确认，只有用户能处理：派活后告诉用户留意 AI Hub 的 agent 树里标 🔔 wait 的成员。" +
      (trustNote ? `\n${trustNote}` : "") +
      offered,
  );
}

// --- a repo workspace for a new team, see repo.mjs ---
// It can take many minutes, so "build" makes it in a process of its own, and opens the members
// when it is done. The sidebar shows the job meanwhile, and "cancel" stops it.

async function openWorkspace(id, input, waiting, team, members) {
  const { workspace } = waiting;
  if (workspace.problem) throw new Error(`读不出 repo 工作区：${workspace.problem}`);
  const mirror = String(input.mirror ?? "");
  if (mirror) {
    const { ok, note } = checkMirror(mirror, workspace.url);
    if (!ok) throw new Error(`镜像 ${mirror} 不能用：${note}`);
  }
  // Everything that can fail comes before the proposal is settled: then the user still sees the
  // error on the proposal, and can change it and try again.
  let path, branch, job;
  try {
    ({ path, branch } = workspacePath(workspace.root, team)); // makes the empty directory
    // pid 0 until the worker runs: a cancel must never stop another process.
    job = { id: randomUUID(), tmux: server, team, branch, root: workspace.root, path, mirror, log: `${path}.sync.log`, status: "syncing", step: "init", progress: "", error: "", pid: 0, started: Date.now(), open: { proposal: { ...waiting, team }, members, there: [] } };
    writeJob(job);
  } catch (error) {
    if (job) removeJob(job.id);
    if (path) {
      try {
        rmdirSync(path); // only the empty directory made above
      } catch {}
    }
    // The proposal is still open, and the user sees why on it; the leader need not know.
    throw new Error(`建不了团队的 repo 工作区：${oneLine(error.message, 300)}`);
  }
  const { proposal } = await request({ action: "settle", id: Number(id), tmux: server }).catch(() => ({}));
  if (!proposal) {
    removeJob(job.id);
    try {
      rmdirSync(path);
    } catch {}
    throw new Error("this proposal is no longer open");
  }
  Object.assign(proposal, { team });
  job.open.proposal = proposal;
  try {
    // The worker owns the job file from its start: write the settled proposal before it runs.
    writeJob(job);
    const child = spawn(process.execPath, [fileURLToPath(import.meta.url), "build", job.id], { detached: true, stdio: "ignore", env: process.env });
    child.unref();
    // The worker has not started when spawn fails; then this process writes the job.
    await new Promise((resolve, reject) => {
      child.once("spawn", resolve);
      child.once("error", reject);
    });
  } catch (error) {
    const problem = `同步进程没能启动：${oneLine(error.message, 280)}`;
    writeJob({ ...job, status: "failed", error: problem });
    await tell(proposal.lead, proposal.from, `「${team}」的组队申请（#${proposal.id}）已批准，但 repo 工作区同步失败：${problem}\n工作区留在 ${path}。没有打开任何成员。先告诉用户，不要自己重试。`).catch(() => {});
    return;
  }
  await tell(
    proposal.lead,
    proposal.from,
    `用户批准了「${team}」的组队申请（#${proposal.id}）。正在后台给它同步独立的 repo 工作区 ${path}（${mirror ? `从镜像 ${mirror} 借用对象` : "没选镜像，从服务器完整下载，会更慢"}），同步完会自动打开成员，到时你会收到名单。用户可以在 AI Hub 里看进度或取消。在那之前不要给这个团队派活。`,
  );
}

async function build(id) {
  const job = loadJob(id);
  if (!job || job.status !== "syncing") throw new Error("there is no such job");
  job.pid = process.pid; // it leads its process group, so a cancel stops repo and git too
  // The only writer from here on; until this write a cancel sees pid 0 and waits 5 seconds.
  writeJob(job);
  let stopping = false;
  process.on("SIGTERM", () => {
    if (stopping) return;
    stopping = true;
    // repo and the git commands it started are in the group of this process.
    try {
      process.kill(-process.pid, "SIGTERM");
    } catch {}
    process.exit(143);
  });
  const { proposal, members, there } = job.open;
  const workspace = proposal.workspace;
  try {
    await syncWorkspace({ workspace, path: job.path, branch: job.branch, mirror: job.mirror, log: job.log }, ({ step, progress }) => writeJob(Object.assign(job, { step, progress })));
  } catch (error) {
    await sleep(300); // a cancel kills the commands first, and this process right after
    if (stopping) return;
    writeJob(Object.assign(job, { status: "failed", error: oneLine(error.message, 300) }));
    await tell(proposal.lead, proposal.from, `「${job.team}」的组队申请（#${proposal.id}）已批准，但 repo 工作区同步失败：${oneLine(error.message, 300)}\n日志在 ${job.log}，工作区留在 ${job.path}。没有打开任何成员。先告诉用户，不要自己重试。`).catch(() => {});
    return;
  }
  // Members without their leader would wait for tasks that never come; and nobody is there to tell.
  const leaderThere = await show(proposal.lead, "#{pane_id}").then((pane) => pane === proposal.lead, () => false);
  if (!leaderThere) {
    writeJob(Object.assign(job, { status: "failed", error: "领导已经不在了" }));
    return;
  }
  writeJob(Object.assign(job, { status: "opening", step: "open", progress: "" }));
  const tree = { root: workspace.root, path: realpathSync(job.path), branch: job.branch, kind: KIND };
  for (const member of members) if (existsSync(member.dir) && inside(realpathSync(member.dir), tree.root)) moveMember(member, tree.root, tree, workspaceSpec(tree.root, tree.path, tree.branch));
  try {
    await launch(proposal, members, there, [tree], job.id);
  } catch (error) {
    writeJob(Object.assign(job, { status: "failed", error: `打开成员失败：${oneLine(error.message, 280)}` }));
    return;
  }
  removeJob(job.id);
}

// From the sidebar: stop a job that syncs, or remove one that failed or was canceled.
async function cancel(id) {
  const job = loadJob(id);
  if (!job) throw new Error("没有这个同步任务");
  if (job.status === "opening" && alive(job.pid)) throw new Error("正在打开成员，不能取消");
  if (job.status === "syncing" && !job.pid && Date.now() - job.started <= 5000) throw new Error("同步正在启动，请稍后再取消");
  if (job.status !== "syncing" || !alive(job.pid)) return removeJob(id);
  try {
    process.kill(-job.pid, "SIGTERM");
  } catch {}
  for (let waited = 0; waited < 3000 && alive(job.pid); waited += 100) await sleep(100);
  if (alive(job.pid)) process.kill(-job.pid, "SIGKILL");
  writeJob({ ...loadJob(id), status: "canceled", error: "" });
  const { lead, from, id: asked } = job.open.proposal;
  await tell(lead, from, `用户取消了「${job.team}」（组队申请 #${asked}）的 repo 工作区同步，没有打开任何成员。工作区留在 ${job.path}，不需要可以手动删除。`);
}

// Open a team from the archive again, with the conversations that still exist.
async function restore(id, width, height) {
  sweep();
  const archive = loadArchive();
  const saved = archive.find((other) => other.id === id);
  if (!saved?.members.length || !saved.leader) throw new Error("this team is not in the archive");
  const live = await panes();
  if (live.some(({ team_id }) => team_id === id)) throw new Error("this team is open already");
  const taken = new Set(live.filter(({ agent_lead }) => agent_lead).map(({ team_name }) => team_name));
  const team = numbered(saved.team, taken);
  // One after another: members that share a work tree would run git worktree prune and add on the
  // same repository at once, and then it is not made again.
  for (const spec of new Set(saved.members.map(({ worktree }) => worktree).filter(Boolean))) await ensureWorktree(spec);
  const again = (agent) => ({ ...agent, dir: statSync(agent.dir, { throwIfNoEntry: false })?.isDirectory() ? agent.dir : (parseTree(agent.worktree).root ?? homedir()), conversation: conversationExists(agent.type, agent.conversation) ? agent.conversation : undefined });
  // The model each one had, as long as it can still start; else the current settings, and said so.
  const once = onceChoices(`restore:${id}`);
  const members = saved.members.map(again).map((member) => {
    const key = roleKey(member);
    if (once[member.name]) return { ...member, key, ...chooseModel({ ...member, key }, once[member.name]) };
    if (member.model === undefined) return { ...member, key, ...chooseModel({ ...member, key }) };
    const before = { model: member.model, effort: member.effort ?? "" };
    const checked = checkModel(member.type, before);
    if (checked.ok) return { ...member, key, ...before, modelSource: "saved", modelNote: "", modelSet: MEMBER_TYPES.includes(member.type) };
    const now = chooseModel({ ...member, key });
    return { ...member, key, ...now, modelNote: [`原来的模型 ${modelLabel(before)} 不能用（${checked.note}），改用当前设置 ${modelLabel(now)}`, now.modelNote].filter(Boolean).join("；") };
  });
  dropOnce(`restore:${id}`);
  // A repo workspace that is gone is not made again: the members work in the leader's directory.
  const gone = [...new Set(saved.members.map(({ worktree }) => parseTree(worktree)).filter(({ kind, path }) => kind === KIND && !isDirectory(path)).map(({ path }) => path))];
  for (const path of gone) untrust(path);
  const trustNote = trustClaudeMembers(members);
  const list = members.map((member) => `- ${member.name}${member.lead ? "（组长）" : ""}（${member.type}${modelText(member)}）：${member.role}${member.conversation ? "" : "（找不到原来的对话，重新开始）"}`).join("\n");
  const reason = saved.paused ? "团队之前被用户暂停了，现在" : saved.leader.server === server ? "团队之前关闭了，现在" : "电脑或 tmux 重启过，";
  const missing = gone.length ? `团队的 repo 工作区 ${gone.join("、")} 不在了，成员暂时回到你的目录；需要隔离就重新组队。\n` : "";
  const news = `${reason}用户在 AI Hub 里恢复了「${team}」团队。你是它的领导，成员正在启动：\n${list}\n${missing}之前发出、还没有回复的任务都已作废。现在先不要派活：看一下项目的实际进度，告诉用户做到哪了、接下来打算怎么安排，等用户同意后再把任务交给组长（to=${team}，user_said 填空字符串）。${trustNote ? `\n${trustNote}` : ""}`;
  const lost = gone.length ? "团队的 repo 工作区不在了，你暂时在领导的目录里：先不要改文件，等组长安排。" : "";

  // Several teams can have the same leader, who is there already after the first one.
  let leader = live.find(({ leader_id }) => leader_id === saved.leader.id)?.pane;
  if (leader) {
    const name = (await show(leader, "#{@agent_name}")) || "领导";
    await tell(leader, name, news);
  } else {
    const head = again(saved.leader);
    const exists = await tmux("has-session", "-t", `=${head.session}`).then(() => true, () => false);
    const size = width > 0 && height > 0 ? ["-x", width, "-y", height] : [];
    const place = exists ? ["new-window", "-t", `=${head.session}:`] : ["new-session", "-s", head.session, ...size];
    leader = await openAgent(head, news, place, { "@pane_name": head.name, "@agent_role": head.role, "@leader_id": head.id });
  }
  const text = (member) => {
    if (!member.conversation) {
      // Not about a workspace that is gone; the pane keeps its spec all the same.
      const told = gone.includes(parseTree(member.worktree).path) ? { ...member, worktree: undefined } : member;
      return [briefing(told, { goal: saved.goal, dir: saved.leader.dir, from: "领导" }, team, members.map((other) => (other === member ? told : other))), lost].filter(Boolean).join("\n");
    }
    const head = members.find(({ lead }) => lead);
    return [
      `${reason}用户在 AI Hub 里恢复了你的团队。${firstLine(team, member.lead, member.name)}，职责：${member.role}`,
      member.lead ? "之前领导给你的任务和你派出去的活都已作废，等领导重新安排。" : `组长：${head?.name ?? "还没有"}。之前没做完的任务已经作废，等组长重新安排。`,
      lost,
      "现在不要继续之前的任务，也不要修改文件，只回复“已恢复”。",
    ]
      .filter(Boolean)
      .join("\n");
  };
  const opened = [];
  await openMembers({ id, team, leader }, members, text, (member, pane) => opened.push({ ...member, pane }));
  watchStarts(leader, (await show(leader, "#{@agent_name}").catch(() => "")) || "领导", team, opened);
  await saveTeams(server);
  console.log(leader);
}

// Close the agents of a team and keep it in the archive. "restore" opens it again.
async function pause(pane) {
  const id = await show(pane, "#{@team_id}");
  if (!id) await saveTeams(server); // gives a team from an older version its id
  const team_id = id || (await show(pane, "#{@team_id}"));
  const members = (await panes()).filter((member) => team_id && member.team_id === team_id && member.agent_lead);
  if (!members.length) throw new Error("this is not a member of a team");
  const saved = await withArchiveLock(async () => {
    await saveTeamsLocked(server);
    const found = loadArchive().find((team) => team.id === team_id);
    if (found?.members.length !== members.length) throw new Error("the team could not be saved, so it stays open");
    return found;
  });
  // The task it was planning for is void now.
  withFileLockSync(file("plans.json"), () => {
    const { [team_id]: planned, ...others } = loadPlans();
    if (planned?.stale) {
      const { stale: _, ...kept } = planned;
      writePlans(kept.steps.length ? { ...others, [team_id]: kept } : others);
    }
  });
  await requestOrStart({ action: "drop", tmux: server, panes: members.map((member) => member.pane) });
  // In one command, so that the daemon never saves half of the team. Its record is marked only
  // then: a save that comes later finds no pane of it and keeps the record as it is.
  await tmux(...members.flatMap((member, index) => [...(index ? [";"] : []), "kill-pane", "-t", member.pane]));
  await withArchiveLock(() => writeArchive(loadArchive().map((team) => (team.id === team_id ? { ...team, paused: true } : team))));
  const [{ agent_lead: leader }] = members;
  const name = await show(leader, "#{@agent_name}").catch(() => "");
  if (name) await tell(leader, name, `用户在 AI Hub 里暂停了「${saved.team}」团队，成员已关闭，对话都保留着。没做完的任务已作废，不会再有回复。用户恢复团队时你会收到通知，在那之前不要找他们，也不要重新申请这个团队。`);
}

async function forget(id) {
  sweep();
  // What its agents asked or were asked waits no longer, as when a team is paused.
  const team = loadArchive().find((other) => other.id === id);
  // Its repo workspace is not trusted any more, whether it is still there or not.
  for (const path of new Set((team?.members ?? []).map(({ worktree }) => parseTree(worktree)).filter(({ kind, path }) => kind === KIND && path).map(({ path }) => path))) untrust(path);
  const byServer = new Map();
  for (const { server, pane } of team ? [team.leader, ...team.members] : []) if (server && pane) byServer.set(server, [...(byServer.get(server) ?? []), pane]);
  for (const [tmux, panes] of byServer) await request({ action: "drop", tmux, panes }).catch(() => null); // no daemon: nothing waits
  await withArchiveLock(() => writeArchive(loadArchive().filter((team) => team.id !== id)));
  withFileLockSync(file("plans.json"), () => {
    const { [id]: gone, ...plans } = loadPlans();
    if (gone) writePlans(plans);
  });
}

// The team lead writes the plan of its team: what happens now, and the steps.
async function plan(pane) {
  const { now, steps } = JSON.parse(readFileSync(0, "utf8"));
  if (!Array.isArray(steps) || !steps.length) throw new Error("steps is required: the whole plan, also the steps that are done");
  if (steps.length > 20) throw new Error("a plan has at most 20 steps; join small ones");
  const checked = steps.map(({ step, owner, status, why } = {}) => {
    if (!oneLine(step, 120)) throw new Error("each step needs a text in step");
    if (!Object.hasOwn(PLAN_STATUS, status)) throw new Error(`status must be one of: ${Object.keys(PLAN_STATUS).join(", ")}`);
    if (status === "blocked" && !oneLine(why, 200)) throw new Error("a blocked step needs why: what it waits for");
    return { step: oneLine(step, 120), owner: oneLine(owner, 30), status, ...(status === "blocked" ? { why: oneLine(why, 200) } : {}) };
  });
  if (!(await show(pane, "#{@team_id}"))) await saveTeams(server); // gives a team from an older version its id
  const [id, team] = (await show(pane, "#{@team_id}\t#{@team_name}")).split("\t");
  if (!id) throw new Error("your team has no id yet; try again in a minute");
  await tmux("set-option", "-p", "-t", pane, "@plan_saved", String(Math.floor(Date.now() / 1000)), ";", "set-option", "-p", "-u", "-t", pane, "@plan_due");
  const plans = withFileLockSync(file("plans.json"), () => {
    const all = loadPlans();
    // The whole plan is written again, so a mark of a new task ("stale") goes with the old one.
    all[id] = { team, now: oneLine(now, 200), steps: checked, updated: Date.now() };
    writePlans(all);
    return all;
  });
  console.log(`Plan of 「${team}」 saved: ${planSummary(plans[id])}. The user and your leader see it. Update it whenever a step starts, ends, or is blocked.`);
}

// The lead in "pane" of team "id" got the task "question" from its leader: until the lead writes
// a plan for it, the old one is out of date. Only agent-msg.sh runs this, see "task-arrived".
async function stale(id, question, pane) {
  const mark = { since: Date.now(), question: Number(question) };
  // Asked before the lock, which waits for no tmux; used only when the team has no plan.
  const name = loadPlans()[id]?.team ?? (await show(pane, "#{@team_name}").catch(() => ""));
  withFileLockSync(file("plans.json"), () => {
    const plans = loadPlans();
    const team = plans[id]?.team ?? name;
    plans[id] = plans[id] ? { ...plans[id], stale: mark } : { team, now: "", steps: [], updated: Date.now(), stale: mark };
    writePlans(plans);
  });
}

// "id<tab>summary" of the plans of the open teams, for "agent-msg list".
async function plans() {
  const all = loadPlans();
  const ids = new Set((await tmux("list-panes", "-a", "-F", "#{@team_id}")).split("\n").filter(Boolean));
  for (const id of ids) console.log(`${id}\t${planSummary(all[id])}`);
}

async function refuse(id) {
  dropOnce(String(id));
  const { proposal } = await request({ action: "settle", id: Number(id), tmux: server });
  if (proposal) await tell(proposal.lead, proposal.from, `用户拒绝了「${proposal.team}」的组队申请（#${proposal.id}），没有打开任何成员。不要再次申请，除非用户要求；可以自己完成，或者问用户想怎么做。`);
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
  const found = await run(shell, ["-ic", `command -v ${MEMBER_TYPES.join(" ")}; true`]).catch(() => "");
  console.log(MEMBER_TYPES.filter((type) => new RegExp(`(^|[/\\s])${type}(=|$)`, "m").test(found)).join(" "));
}

const [action, ...args] = process.argv.slice(2);
// For agents and the sidebar: name, type, what it is for, and its default access, one per line.
async function listExperts() {
  for (const { name, type, description, access, role } of experts()) console.log(`${name}\t${type}\t${description}\t${access}\t${role}`);
}

// From agent-msg.sh, after the lead of a team replied to its leader: the report is on stdin.
async function done(pane) {
  console.log(await onTeamDone({ server, pane, report: readFileSync(0, "utf8"), tell }));
}

const actions = { experts: listExperts, propose, open, build, cancel, refuse, role: changeRole, types, pause, restore, forget, plan, plans, stale, done, model: setModel, watch, save: () => saveTeams(server), "claude-trust-sweep": () => {
  const { removed, notes } = sweepClaudeTrust();
  for (const path of removed) console.log(`removed ${path}`);
  for (const note of notes) console.error(note);
}, "repo-workspaces": (root) => {
  // The team workspaces made for one leader's repo workspace, for repo-demo.sh.
  if (!root) throw new Error("usage: team.mjs repo-workspaces <leader workspace root>");
  for (const path of leaderWorkspaces(findWorkspace(root) || root)) console.log(path);
} };
Promise.resolve(actions[action](...args)).catch((error) => {
  console.error(`agent-msg: ${error.message}`);
  process.exit(1);
});
