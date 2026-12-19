// The integration team: a team that verifies the branches of the isolated teams, test-merges
// them in a temporary branch, and tells the leader whether they can be merged. agent-msg proposes
// it once, with the first isolated team of a leader, and registers each branch with it when the
// lead of an isolated team reports to its leader. The user still approves it, and merges.
// Nothing here runs when it is imported. See docs/integration-design.md.
import { execFile } from "node:child_process";
import { renameSync, statSync, writeFileSync } from "node:fs";
import { loadArchive, panes } from "./archive.mjs";
import { file, readJson, requestOrStart } from "./common.mjs";
import { expert } from "./experts.mjs";
import { KIND } from "./repo.mjs";

export const INTEGRATION_TEAM = "集成验证";
export const INTEGRATION_LEAD = "集成负责人"; // expert, the architect and lead of the team
export const INTEGRATION_CHECKER = "验证员"; // expert, runs the checks
export const INTEGRATION_GOAL =
  "对各团队完成的分支做统一验证：登记分支、收件检查、在干净副本里快检查（只跑语法检查和 git diff --check，团队自报的相关测试不重跑）、预测冲突、在临时 integration 分支里合并，全套测试只在集成合并后跑一次（同一轮又合进新分支时只在新的最终提交上再跑一次）、失败的那一项重跑分类，向领导汇报能不能合；推送后 GitHub CI 照常自动跑；不碰 main、不推送，合并由用户决定。";

/** @typedef {{
 *   kind: "git" | "repo",
 *   team: string, teamId: string,
 *   root: string,     // git: the leader's repository; repo: the leader's repo workspace
 *   path: string,     // the team's work tree or repo workspace
 *   project: string,  // repo: path of the project in the workspace; git: ""
 *   branch: string, commit: string,
 *   base: string,     // what it is merged into: main for git, the manifest revision for repo
 *   dirty: boolean | undefined, // undefined: the work tree is gone, or git failed
 * }} WorkItem */

const KEEP_MS = 30 * 24 * 3600 * 1000;
const REPORT_CHARS = 1500;
const TREE = "‖"; // separates the fields of "@team_worktree", as in team.mjs

const run = (command, args) =>
  new Promise((resolve, reject) => execFile(command, args, { timeout: 20000 }, (error, stdout, stderr) => (error ? reject(new Error(stderr.trim() || error.message)) : resolve(stdout.replace(/\n$/, "")))));
const git = (dir, ...args) => run("git", ["-C", dir, ...args]);
const show = (pane, format) => run("tmux", ["display-message", "-p", "-t", pane, format]);
const isDirectory = (path) => Boolean(path && statSync(path, { throwIfNoEntry: false })?.isDirectory());
const short = (commit) => String(commit).slice(0, 12);
const parseTree = (spec = "") => {
  const [root, path, branch, kind] = spec.split(TREE);
  return { root, path, branch, kind: kind === KIND ? "repo" : "git" };
};

// --- integration.json: { offered: { <leader key>: time }, handled: { <team id>@<commit>: { time, result } } } ---

const stateFile = () => file("integration.json");
function loadState() {
  const { offered, handled } = readJson(stateFile(), {}) ?? {};
  return { offered: offered && typeof offered === "object" ? offered : {}, handled: handled && typeof handled === "object" ? handled : {} };
}
// Read again right before writing, so that another process loses as little as possible.
function updateState(change) {
  const state = loadState();
  change(state);
  const now = Date.now();
  state.handled = Object.fromEntries(Object.entries(state.handled).filter(([, { time } = {}]) => now - Number(time) < KEEP_MS));
  const path = stateFile();
  const temporary = `${path}.${process.pid}.tmp`; // two processes may write at once
  writeFileSync(temporary, JSON.stringify(state), { mode: 0o600 });
  renameSync(temporary, path);
}

// The key of a leader in integration.json: its @leader_id, or "<server>|<pane>".
export async function leaderKey(server, leader) {
  const id = await show(leader, "#{@leader_id}").catch(() => "");
  return id || `${server}|${leader}`;
}

// Which expert is the architect of a new team called so.
export const architectFor = (team) => (team === INTEGRATION_TEAM ? INTEGRATION_LEAD : "架构");

// A team is the integration team when its lead is the expert INTEGRATION_LEAD, not by its name:
// the one of a second leader is renamed, such as 集成验证-2.
const isIntegrationLead = (pane) => pane.team_lead === "1" && pane.agent_expert === INTEGRATION_LEAD;
const isIntegrationTeam = (saved) => Boolean(saved.members?.some((member) => member.lead && member.expert === INTEGRATION_LEAD));

// The integration team of a leader: { open: { pane, name, team } } when it is open,
// { paused: true } when it is paused, or {}.
export async function findIntegrationTeam(leader, key) {
  const live = await panes();
  const head = live.find((pane) => pane.agent_lead === leader && isIntegrationLead(pane));
  if (head) return { open: { pane: head.pane, name: head.pane_name, team: head.team_name } };
  const paused = loadArchive().some((team) => isIntegrationTeam(team) && team.paused && team.leader?.id === key && !live.some((pane) => pane.team_id === team.id));
  return paused ? { paused: true } : {};
}

// After an isolated team was opened: propose the integration team once for this leader, as a
// companion proposal. Returns a sentence for the leader, or "".
export async function offerIntegration({ server, leader, from, dir, team, isolated }) {
  if (!isolated || team === INTEGRATION_TEAM) return "";
  if (process.env.AGENT_MSG_NO_INTEGRATION_OFFER === "1") return ""; // tests only: see 4.3 in docs/integration-design.md
  const [lead, checker] = [expert(INTEGRATION_LEAD), expert(INTEGRATION_CHECKER)];
  if (!lead || !checker) return ""; // the user removed them on this machine
  const key = await leaderKey(server, leader);
  if (loadState().offered[key]) return "";
  const found = await findIntegrationTeam(leader, key);
  if (found.open || found.paused) return "";
  // Also when the leader proposed it itself already.
  const { proposals = [] } = await requestOrStart({ action: "status" });
  if (proposals.some((other) => other.tmux === server && other.lead === leader && (other.companion || other.team === INTEGRATION_TEAM))) return "";
  const members = [
    { name: "架构", type: lead.type, role: lead.role, dir, lead: true, architect: true, coordinator: false, expert: INTEGRATION_LEAD },
    { name: "测试", type: checker.type, role: checker.role, dir, lead: false, architect: false, coordinator: false, expert: INTEGRATION_CHECKER },
  ];
  const { id } = await requestOrStart({ action: "propose", tmux: server, lead: leader, from, dir, goal: INTEGRATION_GOAL, team: INTEGRATION_TEAM, there: [], members, repo: "", dirty: false, shared: false, worktree: "", companion: true });
  updateState((state) => (state.offered[key] = Date.now()));
  return `\n这是你的第一个隔离团队，agent-msg 按默认流程连带提出了「${INTEGRATION_TEAM}」团队（申请 #${id}），由用户在 AI Hub 里决定：它常驻，在合并前统一验证各团队完成的分支，告诉你能不能合；合并仍由你和用户决定。不要自己再申请它；用户没批准的话，以后有两条以上分支要合时会再提醒你。`;
}

// What a git repository merges into: main, else master, else its current branch.
async function baseOf(root) {
  for (const name of ["main", "master"]) if (await git(root, "show-ref", "--verify", "--quiet", `refs/heads/${name}`).then(() => true, () => false)) return name;
  return git(root, "rev-parse", "--abbrev-ref", "HEAD").catch(() => "HEAD");
}

// What a team has to be merged. A repo workspace gives none yet: see §7 of the design.
/** @returns {Promise<WorkItem[]>} */
export async function itemsOf({ teamId, team, spec }) {
  const { root, path, branch, kind } = parseTree(spec);
  if (!root || !branch) return [];
  // TODO(§7 of docs/integration-design.md): one WorkItem for each project with new commits, from
  // `repo forall -c 'git rev-list --count $REPO_RREV..HEAD'` in the team's workspace.
  if (kind === "repo") return [];
  const commit = await git(root, "rev-parse", "--verify", "--quiet", `refs/heads/${branch}^{commit}`).catch(() => "");
  if (!commit) return [];
  const status = isDirectory(path) ? await git(path, "status", "--porcelain").catch(() => undefined) : undefined;
  const dirty = status === undefined ? undefined : Boolean(status);
  return [{ kind: "git", team, teamId, root, path, project: "", branch, commit, base: await baseOf(root), dirty }];
}

// Everything that waits to be merged in a repository: the teams with a work tree there, open or
// paused, whose branch has commits that the base has not; never the integration team.
/** @returns {Promise<WorkItem[]>} */
export async function pendingItems(root, kind) {
  const teams = new Map(); // id → { team, spec }
  const live = (await panes()).filter((pane) => pane.agent_lead && pane.team_name && pane.team_id);
  const integration = new Set(live.filter(isIntegrationLead).map((pane) => pane.team_id));
  for (const pane of live) if (pane.team_worktree && !integration.has(pane.team_id) && !teams.has(pane.team_id)) teams.set(pane.team_id, { team: pane.team_name, spec: pane.team_worktree });
  for (const saved of loadArchive()) {
    const spec = saved.paused && !teams.has(saved.id) && !isIntegrationTeam(saved) && saved.members?.find(({ worktree }) => worktree)?.worktree;
    if (spec) teams.set(saved.id, { team: saved.team, spec });
  }
  const items = [];
  for (const [teamId, { team, spec }] of teams) {
    const tree = parseTree(spec);
    if (tree.root !== root || tree.kind !== kind) continue;
    for (const item of await itemsOf({ teamId, team, spec })) {
      const ahead = Number(await git(root, "rev-list", "--count", `${item.base}..${item.commit}`).catch(() => "0"));
      if (ahead > 0) items.push(item);
    }
  }
  return items;
}

const line = ({ team, branch, commit, root }) => `- 「${team}」 ${branch} @ ${short(commit)}（${root}）`;

// §4.5 of the design.
async function registration(item, report, pending, leaderName) {
  const fork = await git(item.root, "merge-base", item.base, item.commit).catch(() => "");
  return [
    `[集成登记] 「${item.team}」完成了，按集成验证流程处理。`,
    `团队：${item.team}`,
    `类型：${item.kind}`,
    `仓库：${item.root}`,
    `团队工作区：${item.path}`,
    `分支：${item.branch}`,
    `提交：${item.commit}`,
    `合入目标：${item.base}（分叉点 ${short(fork) || "未知"}）`,
    `未提交改动：${item.dirty === undefined ? "未知" : item.dirty ? `有（先退回给「${item.team}」提交）` : "无"}`,
    `团队自报（组长给领导的回复，前 ${REPORT_CHARS} 字）：`,
    String(report ?? "").slice(0, REPORT_CHARS).trim() || "（无）",
    "现在等待集成的全部分支（含本条）：",
    ...pending.map(line),
    `结论用 send_message type=notice 发给领导 ${leaderName}，不要回复这条通知。`,
  ].join("\n");
}

// The lead of a team replied to its leader. Register the branch with the integration team, or
// remind the leader, once for each commit. Returns what was done: registered, reminded, paused,
// single, repo-todo, failed (a notice was not taken; tried again next time), or skipped.
export async function onTeamDone({ server, pane, report, tell }) {
  const [teamId, team, spec, leader, lead, called] = (await show(pane, "#{@team_id}\t#{@team_name}\t#{@team_worktree}\t#{@agent_lead}\t#{@team_lead}\t#{@agent_expert}")).split("\t");
  if (!teamId || !spec || !leader || lead !== "1" || called === INTEGRATION_LEAD) return "skipped";
  const tree = parseTree(spec);
  if (tree.kind === "repo") return "repo-todo"; // TODO(§7 of docs/integration-design.md)
  const [own] = await itemsOf({ teamId, team, spec });
  if (!own) return "skipped";
  const handled = `${teamId}@${own.commit}`;
  if (loadState().handled[handled]) return "skipped";
  const pending = await pendingItems(tree.root, tree.kind);
  if (!pending.some((item) => item.teamId === teamId)) return "skipped"; // nothing new on its branch
  const record = (result) => {
    updateState((state) => (state.handled[handled] = { time: Date.now(), result }));
    return result;
  };
  if (pending.length < 2) return record("single");
  const name = (await show(leader, "#{@agent_name}").catch(() => "")) || "领导";
  const found = await findIntegrationTeam(leader, await leaderKey(server, leader));
  const list = pending.map(line).join("\n");
  // A notice that was not taken is not recorded, so that the next reply of the lead tries again.
  const sent = async (...args) => (await tell(...args))?.status !== "failed";
  if (found.open) {
    if (!(await sent(found.open.pane, `${found.open.team}:${found.open.name}`, await registration(own, report, pending, name)))) return "failed";
    await tell(leader, name, `「${team}」的分支 ${own.branch} @ ${short(own.commit)} 已登记给「${found.open.team}」团队；合并前等它的结论。`);
    return record("registered");
  }
  const waiting = `同一仓库现在有 ${pending.length} 条分支等待合并：\n${list}\n`;
  if (found.paused) {
    if (!(await sent(leader, name, `${waiting}「${INTEGRATION_TEAM}」团队暂停着，请用户在 AI Hub 的 🔁 Resume 页里恢复它，恢复后把上面的分支交给它。`))) return "failed";
    return record("paused");
  }
  const reminded = await sent(
    leader,
    name,
    `${waiting}建议用 propose_team 提出「${INTEGRATION_TEAM}」团队（team="${INTEGRATION_TEAM}"，members=[{expert:"${INTEGRATION_CHECKER}"}]），由用户批准；或者你自己按 docs/agent-msg.md 的集成流程合并。`,
  );
  return reminded ? record("reminded") : "failed";
}
