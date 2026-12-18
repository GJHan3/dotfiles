// What is needed to open the teams again after tmux or the computer was restarted: who was in
// them, and the conversation of each agent. The daemon saves this every minute while the teams
// are open; team.mjs opens them again when the user asks for it in the sidebar.
import { execFile } from "node:child_process";
import { closeSync, existsSync, mkdirSync, openSync, readdirSync, readSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { homedir } from "node:os";
import { join } from "node:path";
import { file, readJson } from "./common.mjs";

const KEEP_MS = 30 * 24 * 3600 * 1000;
const START_BYTES = 1024 * 1024; // the first message is in this part of a conversation
const codexHome = process.env.CODEX_HOME || join(homedir(), ".codex");
const agyHome = join(homedir(), ".gemini/antigravity-cli");

const run = (command, args) => new Promise((resolve) => execFile(command, args, { timeout: 20000, maxBuffer: 1e7 }, (error, stdout) => resolve(error ? "" : stdout)));
const list = (dir) => {
  try {
    return readdirSync(dir);
  } catch {
    return [];
  }
};

export const loadArchive = () => readJson(file("teams.json"), []);

// Runs fn while no other process changes teams.json: whoever reads, changes and writes it does so
// in here, so that one never writes back what it read before another one wrote (the daemon saves
// every minute while a team is paused, for one). The lock is a directory, as mkdir is atomic; one
// older than 30 seconds was left by a process that ended, and goes. Waits 10 seconds at most.
const LOCK_STALE_MS = 30000;
const LOCK_WAIT_MS = 10000;
export async function withArchiveLock(fn) {
  const lock = `${file("teams.json")}.lock`;
  for (const start = Date.now(); ; ) {
    try {
      mkdirSync(lock);
      break;
    } catch (error) {
      if (error.code !== "EEXIST") throw error;
      const since = statSync(lock, { throwIfNoEntry: false })?.mtimeMs;
      if (since !== undefined && Date.now() - since > LOCK_STALE_MS) rmSync(lock, { recursive: true, force: true });
      else if (Date.now() - start > LOCK_WAIT_MS) throw new Error("the archive of the teams is locked by another process");
      else await new Promise((resolve) => setTimeout(resolve, 50));
    }
  }
  try {
    return await fn();
  } finally {
    rmSync(lock, { recursive: true, force: true });
  }
}
export function writeArchive(teams) {
  const path = file("teams.json");
  writeFileSync(`${path}.tmp`, JSON.stringify(teams), { mode: 0o600 });
  renameSync(`${path}.tmp`, path);
}

// The plan of each team, by its id, which the team lead keeps: { team, now, steps, updated }.
// A step is { step, owner, status, why }. It stays when the team is paused or restored.
// "stale": { since, question } once the lead got a new task from its leader and has not written
// a plan for it yet; the old steps stay for reference. A team without a plan then has one with no
// steps.
export const PLAN_STATUS = { todo: "○", doing: "◐", done: "✓", blocked: "⚠" };
export const loadPlans = () => readJson(file("plans.json"), {});
export function writePlans(plans) {
  const path = file("plans.json");
  writeFileSync(`${path}.tmp`, JSON.stringify(plans), { mode: 0o600 });
  renameSync(`${path}.tmp`, path);
}
// "3/5 done; blocked: x; now: y", for agents.
export function planSummary(plan) {
  if (plan?.stale) return `planning a new task (#${plan.stale.question}) since ${Math.round((Date.now() - plan.stale.since) / 60000)} min; the old plan is out of date`;
  if (!plan?.steps?.length) return "no plan yet";
  const done = plan.steps.filter(({ status }) => status === "done").length;
  const blocked = plan.steps.filter(({ status }) => status === "blocked").map(({ step }) => step);
  const minutes = Math.round((Date.now() - plan.updated) / 60000);
  return [`${done}/${plan.steps.length} steps done`, blocked.length && `blocked: ${blocked.join(", ")}`, plan.now && `now: ${plan.now}`, `updated ${minutes} min ago`].filter(Boolean).join("; ");
}

// --- conversations ---

const startOf = (path) => {
  try {
    const descriptor = openSync(path, "r");
    const buffer = Buffer.alloc(START_BYTES);
    const size = readSync(descriptor, buffer, 0, START_BYTES, 0);
    closeSync(descriptor);
    return buffer.toString("utf8", 0, size);
  } catch {
    return "";
  }
};
// The files of all conversations of a type since a time: { id, path }.
function conversations(type, since) {
  const found = [];
  if (type === "codex")
    for (const year of list(join(codexHome, "sessions")))
      for (const month of list(join(codexHome, "sessions", year)))
        for (const day of list(join(codexHome, "sessions", year, month)))
          for (const name of list(join(codexHome, "sessions", year, month, day))) {
            const id = name.match(/^rollout-.*-([0-9a-f]{8}-[0-9a-f-]{27})\.jsonl$/)?.[1];
            if (id) found.push({ id, path: join(codexHome, "sessions", year, month, day, name) });
          }
  if (type === "agy") for (const id of list(join(agyHome, "brain"))) found.push({ id, path: join(agyHome, "brain", id, ".system_generated/logs/transcript.jsonl") });
  return found.filter(({ path }) => (statSync(path, { throwIfNoEntry: false })?.mtimeMs ?? 0) >= since);
}

export function conversationExists(type, id) {
  if (!id) return false;
  if (type === "claude") return list(join(homedir(), ".claude/projects")).some((project) => existsSync(join(homedir(), ".claude/projects", project, `${id}.jsonl`)));
  return conversations(type, 0).some((other) => other.id === id);
}

// Claude tells the conversation of each process. The others do not, but theirs begins with the
// briefing, whose first line has the names of the team and the member.
function findConversation({ type, pid }, processes, briefing) {
  if (type === "claude") {
    for (const child of [pid, ...(processes.get(pid) ?? [])]) {
      const { sessionId, cwd } = readJson(join(homedir(), ".claude/sessions", `${child}.json`), {});
      if (sessionId) return { conversation: sessionId, dir: cwd };
    }
    return {};
  }
  if (!briefing) return {};
  const newest = conversations(type, Date.now() - KEEP_MS).sort((a, b) => statSync(b.path).mtimeMs - statSync(a.path).mtimeMs);
  return { conversation: newest.find(({ path }) => startOf(path).includes(briefing))?.id };
}

// --- saving ---

const typeOf = (command) => (/^codex/.test(command) ? "codex" : /^(agy|antigravity)$/.test(command) ? "agy" : /^(claude|\d+\.\d+\.\d+)$/.test(command) ? "claude" : "");
const options = ["@agent_lead", "@team_name", "@team_lead", "@pane_name", "@agent_role", "@team_id", "@leader_id", "@agent_type", "@agent_name", "@agent_conversation", "@agent_access", "@agent_expert", "@team_architect", "@team_worktree", "@agent_model", "@agent_effort"];

// All panes with what the teams need to know: pane, pid, dir, type, session, and the options.
export async function panes() {
  const format = ["#{pane_id}", "#{pane_pid}", "#{pane_current_command}", "#{pane_current_path}", "#{session_name}", ...options.map((name) => `#{${name}}`)].join("\t");
  return (await run("tmux", ["list-panes", "-a", "-F", format]))
    .split("\n")
    .filter(Boolean)
    .map((text) => {
      const [pane, pid, command, dir, session, ...values] = text.split("\t");
      const option = Object.fromEntries(options.map((name, index) => [name.slice(1), values[index]]));
      return { pane, pid, dir, session, type: option.agent_type || typeOf(command), ...option };
    });
}

export const firstLine = (team, lead, name) => `你是「${team}」团队的${lead ? "组长" : "组员"}「${name}」`;

// Save the teams that are open in this tmux. A team that is gone stays in the archive.
export const saveTeams = (server, goals = {}) => withArchiveLock(() => saveTeamsLocked(server, goals));
// The same, for a caller that holds the lock already; it reads the archive in there.
export async function saveTeamsLocked(server, goals = {}) {
  const all = await panes();
  const members = all.filter(({ agent_lead, team_name }) => agent_lead && team_name);
  const old = loadArchive();
  const teams = new Map(old.filter(({ saved }) => Date.now() - saved < KEEP_MS).map((team) => [team.id, team]));
  if (members.length) {
    const processes = new Map();
    for (const text of (await run("ps", ["-axo", "ppid=,pid="])).split("\n")) {
      const [parent, child] = text.trim().split(/\s+/);
      processes.set(parent, [...(processes.get(parent) ?? []), child]);
    }
    const mark = (pane, name, value) => run("tmux", ["set-option", "-p", "-t", pane, name, value]);
    for (const key of new Set(members.map(({ agent_lead, team_name }) => `${agent_lead} ${team_name}`))) {
      const group = members.filter(({ agent_lead, team_name }) => `${agent_lead} ${team_name}` === key);
      const id = group.find(({ team_id }) => team_id)?.team_id || randomUUID();
      for (const { pane, team_id } of group) if (team_id !== id) await mark(pane, "@team_id", id);
      const before = teams.get(id);
      const [{ agent_lead, team_name: team }] = group;
      const describe = (pane, known, briefing) => {
        const same = known?.server === server && known.pane === pane.pane;
        // The search is slow, so a conversation that was found stays with its pane.
        const { conversation, dir } = same && known.conversation && pane.type !== "claude" ? known : pane.agent_conversation && pane.type !== "claude" ? { conversation: pane.agent_conversation } : findConversation(pane, processes, briefing);
        // Claude needs a moment after it was resumed until it tells the conversation itself.
        // The model and effort it was started with, see openAgent: "Default" for the agent's own;
        // nothing for a pane of an older version, which then gets the current settings.
        const started = (value) => (value === "Default" ? "" : value || undefined);
        return { model: started(pane.agent_model), effort: pane.agent_model ? started(pane.agent_effort) ?? "" : undefined, access: pane.agent_access || "ask", expert: pane.agent_expert || undefined, name: pane.pane_name, type: pane.type || (same && known.type) || "claude", role: pane.agent_role, worktree: pane.team_worktree || undefined, dir: dir || pane.dir, conversation: conversation ?? ((same && known.conversation) || pane.agent_conversation || undefined), pane: pane.pane, server };
      };
      const head = all.find(({ pane }) => pane === agent_lead);
      let leader = before?.leader;
      if (head) {
        const leaderId = head.leader_id || randomUUID();
        if (!head.leader_id) await mark(head.pane, "@leader_id", leaderId);
        leader = { ...describe(head, leader), id: leaderId, session: head.session };
      }
      teams.set(id, {
        id,
        team,
        goal: goals[team] ?? before?.goal ?? "",
        saved: Date.now(),
        leader,
        members: group.map((pane) => {
          const known = before?.members.find((member) => member.pane === pane.pane && member.server === server);
          const lead = pane.team_lead === "1";
          return { ...describe(pane, known, firstLine(team, lead, pane.pane_name)), lead, architect: pane.team_architect === "1" };
        }),
      });
    }
  }
  if (teams.size || old.length) writeArchive([...teams.values()]);
}
