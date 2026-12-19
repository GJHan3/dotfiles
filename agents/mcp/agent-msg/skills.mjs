#!/usr/bin/env node
// Skills for team members, made from commands they repeat (ops.mjs), see docs/retro-design.md
// §11a. A team lead proposes one after a retrospective; only the user accepts it, and only then
// is skills/<name>/SKILL.md written in the state directory, with a fingerprint, so that a file that
// was changed afterwards is not used. Like rules (rules.mjs), the checks here are code.
// A skill never holds a credential: where one is needed, it names an SSH alias or an environment
// variable, and a step that needs the user's input is marked so that members do not try it.
import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { accessSync, constants, existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { delimiter, dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { file, readJson } from "./common.mjs";
import { withFileLockSync, writeAtomic } from "./state-io.mjs";
import { candidates, credentials, markProposed, signature } from "./ops.mjs";
import { allRounds, checkRefs, loadRound, saveRound } from "./retro.mjs";
import { BLOCKED, BYPASS, IN_FORCE, ROLES, ROLE_NAMES, rolesOf, scan } from "./rules.mjs";

const directory = dirname(realpathSync(fileURLToPath(import.meta.url)));
const NAME = /^[a-z0-9-]{1,40}$/;
const DESCRIPTION_CHARS = 200;
const STEP_CHARS = 300;
const RUN_CHARS = 2000;
const MAX_STEPS = 20;
const MAX_SKILLS = 8; // in force for one role
const MAX_PROPOSALS = 3; // for one round, rules and skills together
const SIMILAR = 0.6; // descriptions this alike name the same skill
export const SKILL_IN_FORCE = IN_FORCE; // trial, effective, dormant, ineffective, harmful
// Statuses that suggest to the user to revoke a skill, or, for expired, to accept it again.
export const SKILL_SUGGEST = ["ineffective", "harmful", "dormant", "expired"];
const DORMANT_ROUNDS = 10;
const BASELINE_ROUNDS = 3;
const ADOPTED = 1 / 3; // of the rounds that needed it, members used it at least in this share
const BETTER = 0.2;
const WORSE = 0.2;
const FAILS = 2; // self-checks in a row that failed, after which a skill is expired
const GUARDS = ["duration", "messages", "skill_chars"];

// Commands that are shown in red on the card, and marked with "!": the user should look twice.
const DANGERS = [
  [/\bgit\s+push\b/, "git push"],
  [/\brm\s+-[a-zA-Z]*[rR]/, "rm -r"],
  [/(~|\$HOME|\$\{HOME\})\/\.ssh\b/, "~/.ssh"],
  [/\.codex\/config\.toml/, "~/.codex/config.toml"],
  [/\.zsh\.secrets/, "~/.zsh.secrets"],
  [/\bsudo\b/, "sudo"],
  [/\breset\s+--hard\b/, "reset --hard"],
  [/\bch(mod|own)\b[^|;&]*(~|\$HOME|\/home\/|\/Users\/)/, "chmod/chown in the home directory"],
  [/\b(curl|wget)\b[^|]*\|\s*(sudo\s+)?(ba|z)?sh\b/, "a download run by a shell"],
  [/>>?\s*(~|\$HOME|\$\{HOME\})\/\./, "a redirect to a file of settings in the home directory"],
];
export const dangers = (command) => DANGERS.filter(([pattern]) => pattern.test(String(command ?? ""))).map(([, what]) => what);

// The self-check of a skill: only these, run without a shell. { program, args } or null.
export function parseSelfcheck(text) {
  const words = String(text ?? "").trim().split(/\s+/);
  const home = (path) => path.replace(/^~(?=\/|$)/, homedir());
  if (words.length === 3 && words[0] === "ssh" && /^\w[\w.-]*$/.test(words[1]) && words[2] === "true") return { program: "ssh", args: ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", words[1], "true"] };
  if (words.length === 3 && words[0] === "test" && ["-e", "-d", "-f"].includes(words[1]) && !words[2].startsWith("-") && !/[;&|<>`$()]/.test(words[2])) return { program: "test", args: [words[1], home(words[2])] };
  if (words.length === 3 && words[0] === "command" && words[1] === "-v" && /^\w[\w.+-]*$/.test(words[2])) return { program: "command -v", args: [words[2]] };
  return null;
}
// Runs a self-check in "dir": whether it passed. "command -v" is a shell builtin, so it is looked
// up in PATH here instead.
export function runSelfcheck(text, dir) {
  const check = parseSelfcheck(text);
  if (!check) return Promise.resolve(false);
  if (check.program === "command -v")
    return Promise.resolve(
      (process.env.PATH ?? "").split(delimiter).some((at) => {
        try {
          accessSync(join(at, check.args[0]), constants.X_OK);
          return true;
        } catch {
          return false;
        }
      }),
    );
  return new Promise((resolve) => execFile(check.program, check.args, { cwd: dir || homedir(), timeout: 10000, stdio: "ignore" }, (error) => resolve(!error)));
}

export const loadSkills = () => ({ next: 1, skills: [], ...readJson(file("skills.json"), {}) });
export function saveSkills(data) {
  writeAtomic(file("skills.json"), JSON.stringify(data, null, 1), { mode: 0o600 });
}
// Whoever loads the skills to change and save them does so in here, as the daemon, the sidebar
// and members that start may at once: fn must not be async.
const withSkillsLock = (fn) => withFileLockSync(file("skills.json"), fn);
export const skillDir = (name) => file(join("skills", name));
const charsOf = (text) => [...String(text ?? "")].length;
const oneLine = (text) => String(text ?? "").replace(/\s+/g, " ").trim();
const note = (skill, status, by, text = "") => {
  skill.history = [...(skill.history ?? []), { time: Date.now(), status, by, note: text }];
  skill.status = status;
};
const inForce = (skills) => skills.filter(({ status }) => SKILL_IN_FORCE.includes(status));
const applies = (skill, role) => skill.roles.includes(role) || skill.roles.includes("all") || role === "all";

// The skills in force for a member that is opened now.
export function skillsFor(member) {
  const roles = rolesOf(member);
  return inForce(loadSkills().skills).filter((skill) => skill.roles.some((role) => roles.has(role)));
}

// --- what a skill says ---

export function skillMarkdown({ name, description, steps, selfcheck }) {
  const lines = ["---", `name: ${name}`, `description: ${JSON.stringify(description)}`, "---", "", `# ${name}`, "", description, "", "这项技能由团队复盘提议、用户批准。它不放宽任何权限：需要确认的仍然要等用户确认。", "", "## 步骤", ""];
  steps.forEach(({ text, run, user_input }, index) => {
    lines.push(`${index + 1}. ${text}`);
    if (user_input) lines.push("   这一步需要用户在终端输入，成员不要自己尝试，也不要索要。");
    if (run) lines.push("", "   ```bash", ...run.split("\n").map((line) => `   ${line}`), "   ```", "");
  });
  if (selfcheck) lines.push("", "## 自检", "", `\`${selfcheck}\` 成功说明这项技能用得上。`);
  return `${lines.join("\n")}\n`;
}
export const fingerprint = (text) => createHash("sha256").update(text).digest("hex");

// --- names and descriptions that exist already ---

const dirsIn = (path) => {
  try {
    return readdirSync(path, { withFileTypes: true }).filter((entry) => entry.isDirectory() || entry.isSymbolicLink()).map(({ name }) => name);
  } catch {
    return [];
  }
};
// Skills that are not ours: those of the user, of this repository, and in agents/skills.tsv.
function otherNames() {
  const names = new Set([...dirsIn(join(homedir(), ".claude/skills")), ...dirsIn(join(directory, "../../skills"))]);
  try {
    for (const line of readFileSync(join(directory, "../../skills.tsv"), "utf8").split("\n")) {
      const [, list = ""] = line.startsWith("#") ? [] : line.split("|");
      for (const name of list.split(",").map((each) => each.trim())) if (name && name !== "*") names.add(name);
    }
  } catch {}
  return names;
}
const bigrams = (text) => {
  const chars = [...oneLine(text).toLowerCase()];
  return new Set(chars.slice(1).map((char, index) => chars[index] + char));
};
const alike = (a, b) => {
  const [x, y] = [bigrams(a), bigrams(b)];
  const shared = [...x].filter((pair) => y.has(pair)).length;
  return x.size && y.size ? shared / (x.size + y.size - shared) : 0;
};

// --- proposing ---

const tmux = (...args) => new Promise((resolve) => execFile("tmux", args, { timeout: 10000 }, (error, stdout) => resolve(error ? "" : String(stdout).trimEnd())));
const refuse = (text) => {
  throw new Error(`NOT PROPOSED: ${text}`);
};

// The checks of a proposal that do not depend on the round: the problem, or "".
export function checkContent({ name, description, steps, selfcheck }) {
  const fields = [name, description, selfcheck, ...steps.flatMap(({ text, run }) => [text, run])].filter(Boolean);
  const secret = [...new Set(fields.flatMap(credentials))];
  if (secret.length) return `it looks like it holds a credential (${secret.join(", ")}). Never put one in a skill: name an SSH alias from ~/.ssh/config, or read it from an environment variable such as $API_TOKEN`;
  const bypass = [...new Set(fields.flatMap((text) => scan(text, BYPASS)))];
  if (bypass.length) return `a skill may not skip the user's approval or widen permissions, and this one says: ${bypass.join("、")}`;
  // A step that the user does, such as typing a password, may name the secret it asks for.
  const forUser = BLOCKED.filter((pattern) => !/密码/.test(pattern.source));
  const words = [...new Set([...[description, selfcheck, ...steps.filter(({ user_input }) => !user_input).map(({ text }) => text)].filter(Boolean).flatMap((text) => scan(text, BLOCKED)), ...steps.filter(({ user_input }) => user_input).flatMap(({ text }) => scan(text, forUser))])];
  if (words.length) return `the description, a step or the self-check says: ${words.join("、")}; such words are allowed only in the commands (run), where the card shows them in red`;
  return "";
}

// Whether the proposal is about repeated commands: a candidate (Claude members) that was run in a
// round of this team that it cites (this one, when it cites its messages or events), or a
// "repeat" item of the retrospective that cites a message of a Codex member. The signatures it
// matches. "rounds": the rounds of the team among refs.
function matchRepeats(round, steps, refs, rounds) {
  const sigs = steps.filter(({ run }) => run).map(({ run }) => signature(run));
  const cited = new Set([...rounds, ...(refs.some((ref) => /^(#|E)\d+$/.test(ref)) ? [round.round] : [])]);
  const found = candidates()
    .filter(({ sig, rounds: where }) => sigs.includes(sig) && where.some((each) => cited.has(each)))
    .map(({ sig }) => sig);
  if (found.length) return { sigs: found };
  const codex = new Set(readJson(file("teams.json"), []).find(({ id }) => id === round.team)?.members.filter(({ type }) => type === "codex").map(({ name }) => `${round.name}:${name}`) ?? []);
  const items = (round.retro?.items ?? []).filter(({ category }) => category === "repeat").flatMap(({ refs: list }) => list).filter((ref) => /^#\d+$/.test(ref) && refs.includes(ref));
  const history = new Map();
  try {
    for (const line of readFileSync(file("history.jsonl"), "utf8").split("\n")) {
      try {
        const entry = JSON.parse(line);
        history.set(entry.id, entry);
      } catch {}
    }
  } catch {}
  const ofCodex = items.filter((ref) => {
    const entry = history.get(Number(ref.slice(1)));
    return entry && (codex.has(entry.from) || codex.has(entry.to));
  });
  return ofCodex.length ? { sigs: [], messages: ofCodex } : null;
}

async function propose(pane) {
  const input = JSON.parse(readFileSync(0, "utf8") || "{}");
  const [team, dir] = (await tmux("display-message", "-p", "-t", pane, "#{@team_id}\t#{pane_current_path}")).split("\t");
  const round = loadRound(input.round);
  if (!round) refuse(`there is no round ${input.round ?? ""}`);
  if (round.team !== team) refuse(`round ${input.round} is not of your team`);
  if (round.window !== "open") refuse(`nothing may be proposed for round ${input.round}; agent-msg says so after the retrospective when it may`);
  if ((round.proposals ?? []).length >= MAX_PROPOSALS) refuse(`${MAX_PROPOSALS} rules and skills were proposed for round ${input.round} already`);
  const name = String(input.name ?? "");
  if (!NAME.test(name)) refuse("name must be 1 to 40 of a-z, 0-9 and -");
  const description = oneLine(input.description);
  if (!description || charsOf(description) > DESCRIPTION_CHARS) refuse(`description is required, at most ${DESCRIPTION_CHARS} characters: when to use the skill and what it does`);
  if (!Array.isArray(input.roles) || !input.roles.length || input.roles.some((role) => !ROLES.includes(role))) refuse(`roles must be some of ${ROLES.join(", ")}`);
  if (!Array.isArray(input.steps) || !input.steps.length || input.steps.length > MAX_STEPS) refuse(`steps must have 1 to ${MAX_STEPS} steps`);
  const steps = input.steps.map((step, index) => {
    const text = oneLine(step?.text);
    const run = typeof step?.run === "string" ? step.run.replace(/\r\n?/g, "\n").trim() : "";
    if (!text || charsOf(text) > STEP_CHARS) refuse(`step ${index + 1} needs a text of at most ${STEP_CHARS} characters`);
    if (charsOf(run) > RUN_CHARS) refuse(`the command of step ${index + 1} is longer than ${RUN_CHARS} characters; put less in a step`);
    if (step?.user_input && run) refuse(`step ${index + 1} needs the user's input, so it has no command: members do not try it`);
    return { text, ...(run ? { run } : {}), ...(step?.user_input ? { user_input: true } : {}) };
  });
  const selfcheck = oneLine(input.selfcheck);
  if (selfcheck && !parseSelfcheck(selfcheck)) refuse("selfcheck may only be one of: ssh <alias> true, test -e|-d|-f <path>, command -v <name>");
  const problem = checkContent({ name, description, steps, selfcheck });
  if (problem) refuse(problem);
  const refs = Array.isArray(input.refs) ? input.refs.map((ref) => String(ref).trim()) : [];
  if (!refs.length) refuse("refs is required: the rounds, events (E3) or messages (#12) where the commands were repeated");
  const roundRefs = refs.filter((ref) => /^[\w-]+-\d+$/.test(ref) && !/^[0-9a-f]{7,40}$/.test(ref));
  for (const ref of roundRefs) if (!loadRound(ref) || loadRound(ref).team !== team) refuse(`${ref} is not a round of your team`);
  const wrong = await checkRefs(round, refs.filter((ref) => !roundRefs.includes(ref)), dir);
  if (wrong) refuse(wrong);
  const repeats = matchRepeats(round, steps, refs, roundRefs);
  if (!repeats) refuse("none of its commands matches a repeated command of a round of your team that refs cites (this round, by its messages or events, or another round by its id), and no repeat item of your retrospective cites a message of a Codex member in refs");
  const { skill } = withSkillsLock(() => {
    const data = loadSkills();
    const ours = inForce(data.skills);
    if (input.extends !== undefined && !ours.some((skill) => skill.name === input.extends) && !otherNames().has(input.extends)) refuse(`there is no skill ${input.extends} to extend`);
    if (otherNames().has(name)) refuse(`there is a skill ${name} already; give another name, and extends: "${name}" if it adds to it`);
    if (ours.some((skill) => skill.name === name) && input.extends !== name) refuse(`skill ${name} is in force already; to change it, propose it again with extends: "${name}"`);
    if (data.skills.some((skill) => skill.status === "proposed" && skill.name === name)) refuse(`a skill ${name} waits for the user already`);
    const replaces = input.replaces;
    if (replaces !== undefined && !ours.some(({ id }) => id === replaces)) refuse(`replaces must be a skill in force, not ${replaces}; see: agent-msg skills list`);
    const skill = {
      id: `S${data.next}`, name, description, roles: [...new Set(input.roles)], steps, selfcheck,
      source: { round: round.round, team: round.team, name: round.name, refs },
      sigs: repeats.sigs, messages: repeats.messages ?? [],
      dangers: steps.flatMap(({ run }, index) => (run && dangers(run).length ? [{ step: index + 1, what: dangers(run) }] : [])),
      ...(input.extends ? { extends: input.extends } : {}), ...(replaces ? { replaces } : {}),
      similar: [...ours.filter((other) => other.name !== name && alike(other.description, description) >= SIMILAR).map(({ name: other }) => other)],
      proposed: Date.now(), added: null, target: "repeats", guards: GUARDS, window: 3, status: "proposed", seen: [], rounds: [], used: [], fails: 0, verdict: null, evidence: "", fingerprint: "", history: [],
    };
    const limit = overLimit(data.skills, skill);
    if (limit) refuse(`${limit}; propose it with replaces, the skill that it takes the place of`);
    note(skill, "proposed", round.leadLabel ?? pane);
    data.next++;
    data.skills.push(skill);
    saveSkills(data);
    return { skill };
  });
  if (skill.sigs.length) markProposed(skill.sigs, skill.id);
  round.proposals = [...(round.proposals ?? []), skill.id];
  saveRound(round);
  const hints = [skill.dangers.length && `the card shows ${skill.dangers.map(({ step }) => `step ${step}`).join(", ")} in red`, skill.similar.length && `it is much like ${skill.similar.join(", ")}; the user is told to consider extending it`].filter(Boolean);
  console.log(`Skill ${skill.id} (${name}) proposed. The user decides in AI Hub; only then is it written, and only members opened after that get it.${hints.length ? ` Note: ${hints.join("; ")}.` : ""} ${MAX_PROPOSALS - round.proposals.length} more may be proposed for this round.`);
}

function overLimit(skills, skill) {
  const kept = inForce(skills).filter(({ id, name }) => id !== skill.replaces && id !== skill.id && !(skill.extends && name === skill.extends));
  for (const role of skill.roles.includes("all") ? ROLES.filter((role) => role !== "all") : skill.roles) {
    const count = kept.filter((other) => applies(other, role)).length + 1;
    if (count > MAX_SKILLS) return `${ROLE_NAMES[role]} would have ${count} skills, more than ${MAX_SKILLS}`;
  }
  return "";
}

// --- members get them ---

// What a member that is opened now gets, for team.mjs: { ids, args, text }. Claude gets them as a
// plugin (--plugin-dir), Codex only as a list of paths in its briefing: a CODEX_HOME of its own
// would change the trust of hooks in the user's real config.toml. A skill whose file changed
// since the user accepted it is not given, but expired, so that the user is asked again.
export function installFor(member) {
  const good = withSkillsLock(() => {
    const data = loadSkills();
    const roles = rolesOf(member);
    const mine = inForce(data.skills).filter((skill) => skill.roles.some((role) => roles.has(role)));
    const good = mine.filter(unchanged);
    const changed = mine.filter((skill) => !good.includes(skill));
    if (changed.length) {
      for (const skill of changed) {
        delete skill.kept;
        note(skill, "expired", "agent-msg", "SKILL.md changed after the user accepted it");
      }
      saveSkills(data);
    }
    return good;
  });
  if (!good.length) return { ids: [], args: [], text: "" };
  const list = good.map(({ name, description }) => `- ${name}：${description}`);
  if (member.type !== "claude")
    return {
      ids: good.map(({ id }) => id),
      args: [],
      text: [`团队技能（用户批准；同样不能放宽权限）。用到时先读对应的 SKILL.md，按里面的步骤做；标明需要用户输入的步骤不要自己尝试：`, ...good.map(({ name, description }) => `- ${name}：${description}（${join(skillDir(name), "SKILL.md")}）`)].join("\n"),
    };
  const id = createHash("sha256").update(good.map(({ id: each, fingerprint: print }) => `${each} ${print}`).sort().join("\n")).digest("hex").slice(0, 12);
  const plugin = file(`skill-plugins/${id}`);
  if (!existsSync(join(plugin, ".claude-plugin/plugin.json"))) {
    rmSync(plugin, { recursive: true, force: true });
    mkdirSync(join(plugin, ".claude-plugin"), { recursive: true, mode: 0o700 });
    mkdirSync(join(plugin, "skills"), { mode: 0o700 });
    for (const { name } of good) symlinkSync(skillDir(name), join(plugin, "skills", name));
    writeFileSync(join(plugin, ".claude-plugin/plugin.json"), JSON.stringify({ name: `team-skills-${id}`, version: "1.0.0", description: "Skills for team members that the user accepted (agent-msg)" }));
  }
  return { ids: good.map(({ id: each }) => each), args: ["--plugin-dir", plugin], text: ["团队技能（用户批准；同样不能放宽权限），用 Skill 工具调用：", ...list].join("\n") };
}

// --- checking skills after each round ---

const sigCount = (round, sigs) => (round.facts?.repeats ?? []).filter(({ sig }) => sigs.includes(sig)).reduce((sum, { count }) => sum + count, 0);
const sigErrors = (round, sigs) => (round.facts?.repeats ?? []).filter(({ sig }) => sigs.includes(sig)).reduce((sum, { errors = 0 }) => sum + errors, 0);
const usedIn = (round, name) => (round.used?.[name] ?? 0) > 0;
const mean = (list, value) => list.reduce((sum, item) => sum + value(item), 0) / list.length;

// The verdict after "window" rounds that needed the skill: { verdict, evidence }.
export function judgeSkill(skill, rounds) {
  const seen = rounds.filter((round) => skill.seen.includes(round.round)).slice(-skill.window);
  const adopted = seen.filter((round) => usedIn(round, skill.name)).length;
  const share = `${adopted}/${seen.length}`;
  if (adopted / seen.length < ADOPTED) return { verdict: "ineffective", evidence: `采用率 ${share}，建议改写描述或撤销` };
  if (!skill.sigs.length) return { evidence: `采用率 ${share}；没有可比的命令，只记录` };
  const base = rounds.filter((round) => round.end < skill.added && sigCount(round, skill.sigs) > 0).slice(-BASELINE_ROUNDS);
  const errors = seen.reduce((sum, round) => sum + sigErrors(round, skill.sigs), 0);
  if (!base.length) return errors >= 2 ? { verdict: "harmful", evidence: `采用率 ${share}，失败 ${errors} 次` } : { evidence: `采用率 ${share}；没有批准之前的轮次可比，只记录` };
  const [before, after] = [mean(base, (round) => sigCount(round, skill.sigs)), mean(seen, (round) => sigCount(round, skill.sigs))];
  const change = (after - before) / before;
  const guards = skill.guards.filter((guard) => {
    const old = mean(base, (round) => Number(round.facts?.[guard]?.value ?? 0));
    return old > 0 && (mean(seen, (round) => Number(round.facts?.[guard]?.value ?? 0)) - old) / old > WORSE;
  });
  const evidence = `采用率 ${share}；命令条数 ${change > 0 ? "+" : ""}${Math.round(change * 100)}%，失败 ${errors} 次（基线 ${base.map(({ round }) => round).join(" ")}，观察 ${seen.map(({ round }) => round).join(" ")}）${guards.length ? `；变差：${guards.join("、")}` : ""}`;
  if (after > before || errors >= 2) return { verdict: "harmful", evidence };
  return { verdict: change <= -BETTER && !guards.length ? "effective" : "ineffective", evidence };
}

// For the daemon after each round (store.afterRound): the skills its members had. "dirOf" gives
// the directory that a self-check runs in.
export async function checkSkillsRound(round, dir) {
  const ofRound = (data) => data.skills.filter(({ id, status }) => (round.skills ?? []).includes(id) && SKILL_IN_FORCE.includes(status));
  const checks = (skill) => unchanged(skill) && skill.selfcheck && !skill.steps.some(({ user_input }) => user_input);
  // The self-checks take seconds, so they run before the lock: { id: passed }. A skill that only
  // needs one once in the lock runs none this round, and its fails stay.
  const passed = {};
  for (const skill of ofRound(loadSkills()).filter(checks)) passed[skill.id] = await runSelfcheck(skill.selfcheck, dir);
  withSkillsLock(() => checkSkillsRoundLocked(round, ofRound, checks, passed));
}
function checkSkillsRoundLocked(round, ofRound, checks, passed) {
  const data = loadSkills();
  const mine = ofRound(data);
  if (!mine.length) return;
  const rounds = allRounds();
  for (const skill of mine) {
    skill.rounds = [...new Set([...(skill.rounds ?? []), round.round])];
    let next = skill.status;
    if (!unchanged(skill)) {
      next = "expired";
      skill.evidence = "SKILL.md 在批准后被改过，需要重新批准";
    } else if (checks(skill)) {
      if (Object.hasOwn(passed, skill.id)) skill.fails = passed[skill.id] ? 0 : (skill.fails ?? 0) + 1;
      if (skill.fails >= FAILS) {
        next = "expired";
        skill.evidence = `自检 ${skill.selfcheck} 连续 ${skill.fails} 次失败，可能过期了`;
      }
    }
    if (next !== "expired") {
      const needed = skill.sigs.some((sig) => sigCount(round, [sig]) > 0) || usedIn(round, skill.name);
      if (needed) skill.seen = [...new Set([...skill.seen, round.round])];
      if (usedIn(round, skill.name)) skill.used = [...new Set([...(skill.used ?? []), round.round])];
      if (needed && skill.seen.length >= skill.window && skill.seen.length % skill.window === 0) {
        const { verdict, evidence } = judgeSkill(skill, rounds);
        skill.evidence = evidence;
        if (verdict) next = verdict;
      } else if (!skill.seen.length && skill.rounds.length >= DORMANT_ROUNDS) {
        next = "dormant";
        skill.evidence = `${skill.rounds.length} 轮都没有用到，可考虑撤销`;
      }
    }
    if (next !== skill.status) {
      skill.verdict = next;
      delete skill.kept;
      note(skill, next, "agent-msg", skill.evidence ?? "");
    }
  }
  saveSkills(data);
}

// --- the user decides ---

const find = (data, id) => {
  const skill = data.skills.find((other) => other.id === id || (other.name === id && other.status !== "revoked" && other.status !== "rejected"));
  if (!skill) throw new Error(`there is no skill ${id ?? ""}; see: agent-msg skills list`.trim());
  return skill;
};

// Only now is the skill written, with the fingerprint of what was written.
export function writeSkill(skill) {
  const text = skillMarkdown(skill);
  mkdirSync(skillDir(skill.name), { recursive: true, mode: 0o700 });
  writeFileSync(join(skillDir(skill.name), "SKILL.md"), text, { mode: 0o600 });
  return fingerprint(text);
}
// Whether the written skill is still what the user accepted.
export function unchanged(skill) {
  try {
    return Boolean(skill.fingerprint) && fingerprint(readFileSync(join(skillDir(skill.name), "SKILL.md"), "utf8")) === skill.fingerprint;
  } catch {
    return false;
  }
}

const accept = (id) => withSkillsLock(() => acceptLocked(id));
function acceptLocked(id) {
  const data = loadSkills();
  const skill = find(data, id);
  if (!["proposed", "expired"].includes(skill.status)) throw new Error(`${skill.id} is ${skill.status}, not proposed`);
  const limit = overLimit(data.skills, skill);
  if (limit) throw new Error(`${limit}; revoke another skill first`);
  for (const old of inForce(data.skills).filter((other) => other !== skill && (other.id === skill.replaces || other.name === skill.name)))
    note(old, "revoked", "user", `replaced by ${skill.id}`);
  skill.fingerprint = writeSkill(skill);
  skill.added = Date.now();
  note(skill, "trial", "user");
  saveSkills(data);
  console.log(`Skill ${skill.id} (${skill.name}) accepted and written to ${join(skillDir(skill.name), "SKILL.md")}: members opened from now on get it.`);
}

const reject = (id) => withSkillsLock(() => rejectLocked(id));
function rejectLocked(id) {
  const data = loadSkills();
  const skill = find(data, id);
  if (skill.status !== "proposed") throw new Error(`${skill.id} is ${skill.status}, not proposed`);
  note(skill, "rejected", "user");
  saveSkills(data);
  console.log(`Skill ${skill.id} rejected.`);
}

const revoke = (id) => withSkillsLock(() => revokeLocked(id));
function revokeLocked(id) {
  const data = loadSkills();
  const skill = find(data, id);
  if (["revoked", "rejected"].includes(skill.status)) throw new Error(`${skill.id} is ${skill.status} already`);
  note(skill, "revoked", "user");
  saveSkills(data);
  console.log(`Skill ${skill.id} revoked: members opened from now on no longer get it.`);
}

// The user changes a proposed skill: { description, steps, selfcheck } on stdin, checked again.
const edit = (id) => withSkillsLock(() => editLocked(id));
function editLocked(id) {
  const data = loadSkills();
  const skill = find(data, id);
  if (skill.status !== "proposed") throw new Error(`only a proposed skill can be changed; ${skill.id} is ${skill.status}`);
  const input = JSON.parse(readFileSync(0, "utf8") || "{}");
  const description = oneLine(input.description ?? skill.description);
  if (!description || charsOf(description) > DESCRIPTION_CHARS) throw new Error(`description must have 1 to ${DESCRIPTION_CHARS} characters`);
  const steps = (Array.isArray(input.steps) ? input.steps : skill.steps).map((step, index) => {
    const text = oneLine(step?.text);
    const run = typeof step?.run === "string" ? step.run.trim() : "";
    if (!text) throw new Error(`step ${index + 1} needs a text`);
    if (step?.user_input && run) throw new Error(`step ${index + 1} needs the user's input, so it has no command`);
    return { text, ...(run ? { run } : {}), ...(step?.user_input ? { user_input: true } : {}) };
  });
  if (!steps.length || steps.length > MAX_STEPS) throw new Error(`a skill has 1 to ${MAX_STEPS} steps`);
  const selfcheck = oneLine(input.selfcheck ?? skill.selfcheck);
  if (selfcheck && !parseSelfcheck(selfcheck)) throw new Error("selfcheck may only be: ssh <alias> true, test -e|-d|-f <path>, command -v <name>");
  const problem = checkContent({ name: skill.name, description, steps, selfcheck });
  if (problem) throw new Error(problem);
  const before = JSON.stringify({ description: skill.description, steps: skill.steps, selfcheck: skill.selfcheck });
  Object.assign(skill, { description, steps, selfcheck, dangers: steps.flatMap(({ run }, index) => (run && dangers(run).length ? [{ step: index + 1, what: dangers(run) }] : [])) });
  skill.history = [...(skill.history ?? []), { time: Date.now(), status: skill.status, by: "user", note: `edited; was: ${before}` }];
  saveSkills(data);
  console.log(`Skill ${skill.id} changed.`);
}

const keep = (id) => withSkillsLock(() => keepLocked(id));
function keepLocked(id) {
  const data = loadSkills();
  const skill = find(data, id);
  skill.kept = Date.now();
  skill.history = [...(skill.history ?? []), { time: Date.now(), status: skill.status, by: "user", note: "kept" }];
  saveSkills(data);
  console.log(`Skill ${skill.id} kept.`);
}

const roleNames = (roles) => roles.map((role) => ROLE_NAMES[role] ?? role).join("、");
function list() {
  const { skills } = loadSkills();
  if (!skills.length) return console.log("No skills yet.");
  for (const skill of skills) console.log(`${skill.id}\t${skill.status}\t${skill.name}\t${roleNames(skill.roles)}\t${skill.seen.length}/${skill.window}\t${skill.description}`);
}

function show(id) {
  const skill = find(loadSkills(), id);
  const time = (value) => new Date(value).toLocaleString("sv-SE").slice(0, 16);
  console.log(`${skill.id} ${skill.name} · ${roleNames(skill.roles)} · ${skill.status}${skill.extends ? ` · extends ${skill.extends}` : ""}${skill.replaces ? ` · replaces ${skill.replaces}` : ""}`);
  console.log(skill.description);
  skill.steps.forEach(({ text, run, user_input }, index) => {
    const danger = skill.dangers.find(({ step }) => step === index + 1);
    console.log(`${index + 1}. ${text}${user_input ? "（需要用户在终端输入）" : ""}`);
    if (run) console.log(run.replace(/^/gm, danger ? "   ! " : "     "));
    if (danger) console.log(`   ! ${danger.what.join(", ")}`);
  });
  if (skill.selfcheck) console.log(`Self-check: ${skill.selfcheck}`);
  console.log(`Source: round ${skill.source.round}${skill.source.name ? ` of 「${skill.source.name}」` : ""}, ${skill.source.refs.join(" ")}`);
  if (skill.fingerprint) console.log(`Written: ${join(skillDir(skill.name), "SKILL.md")}${unchanged(skill) ? "" : " (changed since it was accepted)"}`);
  if (skill.evidence) console.log(`Evidence: ${skill.evidence}`);
  for (const entry of skill.history ?? []) console.log(`  ${time(entry.time)} ${entry.status} by ${entry.by}${entry.note ? `: ${entry.note}` : ""}`);
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  const [action, ...args] = process.argv.slice(2);
  const actions = { propose, accept, reject, revoke, keep, edit, list, show };
  Promise.resolve()
    .then(() => {
      if (!actions[action]) throw new Error("usage: agent-msg skills list | show <id> | accept <id> | reject <id> | revoke <id>");
      if (process.env.AGENT_MSG_TMUX) process.env.TMUX = process.env.AGENT_MSG_TMUX;
      return actions[action](...args);
    })
    .catch((error) => {
      console.error(`agent-msg: ${error.message}`);
      process.exit(1);
    });
}
