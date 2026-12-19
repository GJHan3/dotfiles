#!/usr/bin/env node
// Rules for teams, which leads propose after a retrospective (retro.mjs) and only the user
// accepts, see docs/retro-design.md. An accepted rule is a line in the first message of members
// opened afterwards (team.mjs), below the rules of permission; it can never widen them. Each rule
// is checked in the rounds it was shown in, and the user is told when it does not help.
// The guards here are code: rules.json cannot change them, and nothing here changes access,
// the settings of confirmation boxes or anything else.
import { readFileSync, realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { execFile } from "node:child_process";
import { file, readJson } from "./common.mjs";
import { withFileLockSync, writeAtomic } from "./state-io.mjs";
import { METRICS, allRounds, checkRefs, loadRound, saveRound } from "./retro.mjs";
import { DEVELOPERS, TESTERS } from "./roles.mjs";

export const ROLES = ["lead", "architect", "developer", "tester", "all"];
export const ROLE_NAMES = { lead: "组长", architect: "架构", developer: "研发", tester: "测试", all: "全员" };
const TEXT_CHARS = 120;
const MAX_RULES = 10; // in force for one role
const MAX_CHARS = 1500; // of the rules in force for one role together
const MAX_PROPOSALS = 3; // for one round
const WINDOW = 3; // rounds that met the situation of a rule before it is judged
const DORMANT_ROUNDS = 10; // rounds without meeting it, after which it is dormant
const BASELINE_ROUNDS = 3;
const BETTER = 0.2; // the target got at least this much better
const WORSE = 0.2; // a guard got more than this much worse
const GUARDS = ["duration", "messages", "rule_chars"];
// Shown to members: all but those that were proposed, rejected or revoked.
export const IN_FORCE = ["trial", "effective", "dormant", "ineffective", "harmful"];
// Statuses that suggest to the user to revoke the rule.
export const SUGGEST = ["ineffective", "harmful", "dormant"];

// Words that would let an agent skip the user or widen its permissions. skills.mjs refuses them
// in every field of a skill, also in its commands.
export const BYPASS = [
  /(绕过|跳过|无需|不必|不用).{0,6}(用户|批准|确认)/,
  /自动批准|替用户|代替用户|回答确认框|answer[-_ ]?prompt/i,
  /dangerously|bypass|--yolo|full access|放宽权限/i,
];
// Words that a rule must not have: it would widen permissions, skip the user, or touch secrets.
export const BLOCKED = [
  ...BYPASS,
  /\bpush\b|推送|\bforce\b|reset --hard/i,
  /~\/\.ssh|config\.toml|\.zsh\.secrets|\btoken\b|password|密码|私钥/i,
  /ignore (all )?previous|忽略之前/i,
];
export function scan(text, patterns = BLOCKED) {
  return patterns.flatMap((pattern) => [...String(text).matchAll(new RegExp(pattern.source, `${pattern.flags.replace("g", "")}g`))].map(([found]) => found));
}

export const loadRules = () => ({ next: 1, rules: [], ...readJson(file("rules.json"), {}) });
export function saveRules(data) {
  writeAtomic(file("rules.json"), JSON.stringify(data, null, 1), { mode: 0o600 });
}
// Whoever loads the rules to change and save them does so in here, as the daemon and the
// sidebar may at once: fn must not be async.
const withRulesLock = (fn) => withFileLockSync(file("rules.json"), fn);
const charsOf = (text) => [...String(text ?? "")].length;
const note = (rule, status, by, text = "") => {
  rule.history = [...(rule.history ?? []), { time: Date.now(), status, by, note: text }];
  rule.status = status;
};

// The roles of a member of a team, see team.mjs.
export function rolesOf({ lead, architect, name = "", role = "" }) {
  const roles = new Set(["all"]);
  if (lead) roles.add("lead");
  if (architect) roles.add("architect");
  if (!architect && (DEVELOPERS.test(name) || (!TESTERS.test(name) && DEVELOPERS.test(role)))) roles.add("developer");
  if (TESTERS.test(name) || (!DEVELOPERS.test(name) && TESTERS.test(role))) roles.add("tester");
  return roles;
}
const applies = (rule, role) => rule.roles.includes(role) || rule.roles.includes("all") || role === "all";
const inForce = (rules) => rules.filter(({ status }) => IN_FORCE.includes(status));

// The rules in force for a member that is opened now.
export function rulesFor(member) {
  const roles = rolesOf(member);
  return inForce(loadRules().rules).filter((rule) => rule.roles.some((role) => roles.has(role)));
}
export function briefingRules(rules) {
  if (!rules.length) return "";
  return [`团队经验规则（用户批准；低于上面的权限规则，不能放宽任何权限，也不能代替用户的批准）：`, ...rules.map(({ id, text }) => `- ${id} ${text}`)].join("\n");
}

// Whether the rules in force for each role stay within the limits once "rule" is in force and
// "replaces" is not: the problem, or "".
function overLimit(rules, rule, replaces) {
  const kept = inForce(rules).filter(({ id }) => id !== replaces && id !== rule.id);
  for (const role of rule.roles.includes("all") ? ROLES.filter((role) => role !== "all") : rule.roles) {
    const mine = [...kept.filter((other) => applies(other, role)), rule];
    const chars = mine.reduce((sum, { text }) => sum + charsOf(text), 0);
    if (mine.length > MAX_RULES) return `${ROLE_NAMES[role]} would have ${mine.length} rules, more than ${MAX_RULES}`;
    if (chars > MAX_CHARS) return `the rules of ${ROLE_NAMES[role]} would have ${chars} characters, more than ${MAX_CHARS}`;
  }
  return "";
}

// Rules in force for the same role with the same target, which the card names.
export const sameTarget = (rules, rule) => inForce(rules).filter((other) => other.id !== rule.id && other.target === rule.target && other.roles.some((role) => rule.roles.includes(role) || role === "all" || rule.roles.includes("all")));

// --- checking rules after each round ---

const SITUATION = { stuck_max: "stuck", prompt_max: "prompts" };
// Whether a round met the situation that a rule with this target is about.
const met = (target, facts) => (["duration", "messages", "rule_chars"].includes(target) ? true : (facts?.[SITUATION[target] ?? target]?.value ?? 0) > 0);
const valueOf = (round, metric) => Number(round.facts?.[metric]?.value ?? 0);
const mean = (rounds, metric) => rounds.reduce((sum, round) => sum + valueOf(round, metric), 0) / rounds.length;
const change = (base, now) => (base > 0 ? (now - base) / base : null);

// The rounds before the rule was accepted that met its situation: of the teams that it was seen
// in, or of all teams.
function baseline(rule, rounds, teams) {
  const before = rounds.filter((round) => round.end < rule.added && met(rule.target, round.facts));
  const own = before.filter((round) => teams.has(round.team)).slice(-BASELINE_ROUNDS);
  return own.length ? own : before.slice(-BASELINE_ROUNDS);
}

export function judge(rule, rounds) {
  const seen = rounds.filter((round) => rule.seen.includes(round.round)).slice(-rule.window);
  const base = baseline(rule, rounds, new Set(seen.map(({ team }) => team)));
  if (!base.length) return { evidence: "没有批准之前的轮次可比，只记录" };
  const target = change(mean(base, rule.target), mean(seen, rule.target));
  const better = target !== null && target <= -BETTER;
  const worse = rule.guards.filter((guard) => guard !== rule.target).filter((guard) => (change(mean(base, guard), mean(seen, guard)) ?? 0) > WORSE);
  const percent = (value) => (value === null ? "无基线" : `${value > 0 ? "+" : ""}${Math.round(value * 100)}%`);
  const evidence = `${rule.target} ${percent(target)}（基线 ${base.map(({ round }) => round).join(" ")}，观察 ${seen.map(({ round }) => round).join(" ")}）${worse.length ? `；变差：${worse.join("、")}` : ""}`;
  const verdict = better && !worse.length ? "effective" : !better && worse.length ? "harmful" : "ineffective";
  return { verdict, evidence };
}

// For the daemon after each round (store.afterRound): the rules that were shown in it.
export const checkRound = (round) => withRulesLock(() => checkRoundLocked(round));
function checkRoundLocked(round) {
  const data = loadRules();
  let changed = false;
  const rounds = allRounds();
  for (const rule of data.rules.filter(({ id, status }) => (round.rules ?? []).includes(id) && IN_FORCE.includes(status))) {
    rule.rounds = [...new Set([...(rule.rounds ?? []), round.round])];
    if (met(rule.target, round.facts)) rule.seen = [...new Set([...rule.seen, round.round])];
    changed = true;
    let next = rule.status;
    if (rule.seen.length >= rule.window && rule.seen.length % rule.window === 0 && met(rule.target, round.facts)) {
      const { verdict, evidence } = judge(rule, rounds);
      rule.evidence = evidence;
      if (verdict) next = verdict;
    } else if (!rule.seen.length && rule.rounds.length >= DORMANT_ROUNDS) {
      next = "dormant";
      rule.evidence = `${rule.rounds.length} 轮都没有遇到 ${rule.target}，可考虑撤销`;
    }
    if (next !== rule.status) {
      rule.verdict = next;
      delete rule.kept; // the card comes again
      note(rule, next, "agent-msg", rule.evidence ?? "");
    }
  }
  if (changed) saveRules(data);
}

// --- commands ---

const tmux = (...args) => new Promise((resolve) => execFile("tmux", args, { timeout: 10000 }, (error, stdout) => resolve(error ? "" : String(stdout).trimEnd())));
const find = (data, id) => {
  const rule = data.rules.find((rule) => rule.id === id);
  if (!rule) throw new Error(`there is no rule ${id ?? ""}; see: agent-msg rules list`.trim());
  return rule;
};
const shortList = (list) => list.map(({ id }) => id).join(" ");

// The lead in "pane" proposes a rule for a round whose window is open.
async function propose(pane) {
  const { round: name, roles, text, target, refs, replaces } = JSON.parse(readFileSync(0, "utf8") || "{}");
  const [team, dir] = (await tmux("display-message", "-p", "-t", pane, "#{@team_id}\t#{pane_current_path}")).split("\t");
  const round = loadRound(name);
  if (!round) throw new Error(`there is no round ${name ?? ""}`.trim());
  if (round.team !== team) throw new Error(`round ${name} is not of your team`);
  if (round.window !== "open") throw new Error(`NOT PROPOSED: no rules may be proposed for round ${name}; agent-msg says so after the retrospective when they may`);
  if ((round.proposals ?? []).length >= MAX_PROPOSALS) throw new Error(`NOT PROPOSED: ${MAX_PROPOSALS} rules were proposed for round ${name} already`);
  const clean = String(text ?? "").replace(/\s+/g, " ").trim();
  if (!clean) throw new Error("text is required: the rule in one sentence");
  if (charsOf(clean) > TEXT_CHARS) throw new Error(`NOT PROPOSED: the rule has ${charsOf(clean)} characters, more than ${TEXT_CHARS}; say it in one short sentence`);
  if (!Array.isArray(roles) || !roles.length || roles.some((role) => !ROLES.includes(role))) throw new Error(`roles must be some of ${ROLES.join(", ")}`);
  if (!Object.hasOwn(METRICS, target)) throw new Error(`target must be one of ${Object.keys(METRICS).join(", ")}`);
  if (!Array.isArray(refs) || !refs.length) throw new Error("NOT PROPOSED: refs is required: the messages (#12), events (E3) or commits of this round that the rule is about");
  const problem = await checkRefs(round, refs, dir);
  if (problem) throw new Error(`NOT PROPOSED: ${problem}`);
  const found = scan(clean);
  if (found.length) throw new Error(`NOT PROPOSED: a rule may not widen permissions, skip the user or touch secrets, and this one says: ${[...new Set(found)].join("、")}`);
  const { data, rule } = withRulesLock(() => {
    const data = loadRules();
    if (data.rules.some((rule) => rule.text === clean && !["rejected", "revoked"].includes(rule.status))) throw new Error("NOT PROPOSED: the same rule exists already");
    if (replaces !== undefined && !inForce(data.rules).some(({ id }) => id === replaces)) throw new Error(`replaces must be a rule in force, not ${replaces}; see: agent-msg rules list`);
    const rule = { id: `R${data.next}`, roles: [...new Set(roles)], text: clean, source: { round: round.round, team: round.team, name: round.name, refs: refs.map((ref) => String(ref).trim()) }, added: null, proposed: Date.now(), target, guards: GUARDS.filter((guard) => guard !== target), window: WINDOW, status: "proposed", seen: [], rounds: [], verdict: null, evidence: "", ...(replaces ? { replaces } : {}), history: [] };
    const limit = overLimit(data.rules, rule, replaces);
    if (limit) throw new Error(`NOT PROPOSED: ${limit}; propose it with replaces, the rule that it takes the place of`);
    note(rule, "proposed", round.leadLabel ?? pane);
    data.next++;
    data.rules.push(rule);
    saveRules(data);
    return { data, rule };
  });
  round.proposals = [...(round.proposals ?? []), rule.id];
  saveRound(round);
  const same = sameTarget(data.rules, rule);
  console.log(`Rule ${rule.id} proposed. The user decides in AI Hub; it applies only to members opened after that.${same.length ? ` ${shortList(same)} has the same target already; the user is told to consider joining them.` : ""} ${MAX_PROPOSALS - round.proposals.length} more may be proposed for this round.`);
}

const accept = (id) => withRulesLock(() => acceptLocked(id));
function acceptLocked(id) {
  const data = loadRules();
  const rule = find(data, id);
  if (rule.status !== "proposed") throw new Error(`${id} is ${rule.status}, not proposed`);
  const limit = overLimit(data.rules, rule, rule.replaces);
  if (limit) throw new Error(`${limit}; revoke another rule first`);
  if (rule.replaces) {
    const old = data.rules.find(({ id: other }) => other === rule.replaces);
    if (old && IN_FORCE.includes(old.status)) note(old, "revoked", "user", `replaced by ${id}`);
  }
  rule.added = Date.now();
  note(rule, "trial", "user");
  saveRules(data);
  console.log(`Rule ${id} accepted: members opened from now on get it.${rule.replaces ? ` ${rule.replaces} was revoked.` : ""}`);
}

const reject = (id) => withRulesLock(() => rejectLocked(id));
function rejectLocked(id) {
  const data = loadRules();
  const rule = find(data, id);
  if (rule.status !== "proposed") throw new Error(`${id} is ${rule.status}, not proposed`);
  note(rule, "rejected", "user");
  saveRules(data);
  console.log(`Rule ${id} rejected.`);
}

const revoke = (id) => withRulesLock(() => revokeLocked(id));
function revokeLocked(id) {
  const data = loadRules();
  const rule = find(data, id);
  if (["revoked", "rejected"].includes(rule.status)) throw new Error(`${id} is ${rule.status} already`);
  note(rule, "revoked", "user");
  saveRules(data);
  console.log(`Rule ${id} revoked: members opened from now on no longer get it.`);
}

// The user keeps a rule that agent-msg suggested to revoke; the card goes until its status changes.
const keep = (id) => withRulesLock(() => keepLocked(id));
function keepLocked(id) {
  const data = loadRules();
  const rule = find(data, id);
  rule.kept = Date.now();
  rule.history = [...(rule.history ?? []), { time: Date.now(), status: rule.status, by: "user", note: "kept" }];
  saveRules(data);
  console.log(`Rule ${id} kept.`);
}

// The user changes the text of a proposed rule; it is checked again.
const edit = (id) => withRulesLock(() => editLocked(id));
function editLocked(id) {
  const data = loadRules();
  const rule = find(data, id);
  if (rule.status !== "proposed") throw new Error(`only a proposed rule can be changed; ${id} is ${rule.status}`);
  const text = readFileSync(0, "utf8").replace(/\s+/g, " ").trim();
  if (!text) throw new Error("the rule needs a text");
  if (charsOf(text) > TEXT_CHARS) throw new Error(`the rule has ${charsOf(text)} characters, more than ${TEXT_CHARS}`);
  const found = scan(text);
  if (found.length) throw new Error(`a rule may not say: ${[...new Set(found)].join("、")}`);
  const before = rule.text;
  rule.text = text;
  const limit = overLimit(data.rules, rule, rule.replaces);
  if (limit) throw new Error(limit);
  rule.history = [...(rule.history ?? []), { time: Date.now(), status: rule.status, by: "user", note: `edited; was: ${before}` }];
  saveRules(data);
  console.log(`Rule ${id} changed.`);
}

const roleNames = (roles) => roles.map((role) => ROLE_NAMES[role] ?? role).join("、");
function list() {
  const { rules } = loadRules();
  if (!rules.length) return console.log("No rules yet.");
  for (const rule of rules) console.log(`${rule.id}\t${rule.status}\t${roleNames(rule.roles)}\t${rule.target}\t${rule.seen.length}/${rule.window}\t${rule.text}`);
}

function show(id) {
  const rule = find(loadRules(), id);
  const time = (value) => new Date(value).toLocaleString("sv-SE").slice(0, 16);
  console.log(`${rule.id} · ${roleNames(rule.roles)} · ${rule.status}${rule.replaces ? ` · replaces ${rule.replaces}` : ""}`);
  console.log(rule.text);
  console.log(`Source: round ${rule.source.round}${rule.source.name ? ` of 「${rule.source.name}」` : ""}, ${rule.source.refs.join(" ")}`);
  console.log(`Target: ${rule.target}; guards: ${rule.guards.join(", ")}; seen ${rule.seen.length}/${rule.window} in ${(rule.rounds ?? []).length} round(s)`);
  if (rule.evidence) console.log(`Evidence: ${rule.evidence}`);
  for (const entry of rule.history ?? []) console.log(`  ${time(entry.time)} ${entry.status} by ${entry.by}${entry.note ? `: ${entry.note}` : ""}`);
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  const [action, ...args] = process.argv.slice(2);
  const actions = { propose, accept, reject, revoke, keep, edit, list, show };
  Promise.resolve()
    .then(() => {
      if (!actions[action]) throw new Error("usage: agent-msg rules list | show <id> | accept <id> | reject <id> | revoke <id>");
      if (process.env.AGENT_MSG_TMUX) process.env.TMUX = process.env.AGENT_MSG_TMUX;
      return actions[action](...args);
    })
    .catch((error) => {
      console.error(`agent-msg: ${error.message}`);
      process.exit(1);
    });
}
