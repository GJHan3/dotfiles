#!/usr/bin/env node
// Retrospectives of teams, see docs/retro-design.md. A round of a team starts when a task of its
// leader reaches its lead, and ends when the lead's answer to it reaches the leader. Then the
// daemon works out the facts of the round (createRounds) and asks the lead for a short
// retrospective, which cites them (write). Some retrospectives open a window, in which the lead
// may propose rules for the team (rules.mjs); only the user accepts them.
// Everything stays in the state directory, under retros/<team id>/<round>.json.
import { execFile } from "node:child_process";
import { mkdirSync, readdirSync, readFileSync, realpathSync, renameSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { file, readJson, SYSTEM_SENDERS } from "./common.mjs";
import { candidates, extractRound, repeatLines } from "./ops.mjs";

export const CATEGORIES = ["stuck", "prompt", "rerun", "rework", "manual", "slow", "repeat", "rule", "other"];
export const RETRO_CHARS = 300;
const SERIOUS_STUCK_MINUTES = 5;
const SUMMARY_ROUNDS = 5; // every so many rounds of a team, the window opens anyway
const EARLY_MS = 60000; // how long an answer is kept that came before its round was known
const OPEN_ROUNDS = 50;

// The metrics of a round, in the order they are listed. Lower is better for all of them.
export const METRICS = {
  duration: ["一轮耗时", "分钟"],
  messages: ["消息数", "条"],
  stuck: ["投递卡住", "次"],
  stuck_max: ["最长卡住", "分钟"],
  failed: ["投递失败或过期", "条"],
  prompts: ["确认框", "次"],
  prompt_max: ["确认框最长停留", "分钟"],
  reminded: ["问题超时未答提醒", "次"],
  manual: ["用户手动介入", "次"],
  blocked: ["计划受阻步骤", "步"],
  rule_chars: ["生效规则字数", "字"],
  skill_chars: ["生效技能描述字数", "字"],
};

const retroDir = (team) => file(join("retros", team));
const roundFile = (team, round) => join(retroDir(team), `${round}.json`);
export const teamOfRound = (round) => String(round).slice(0, String(round).lastIndexOf("-"));
export const loadRound = (round) => (/^[\w-]+-\d+$/.test(round ?? "") ? readJson(roundFile(teamOfRound(round), round), null) : null);
export function saveRound(data) {
  mkdirSync(retroDir(data.team), { recursive: true, mode: 0o700 });
  const path = roundFile(data.team, data.round);
  writeFileSync(`${path}.tmp`, JSON.stringify(data, null, 1), { mode: 0o600 });
  renameSync(`${path}.tmp`, path);
}
// The rounds of a team that have ended, oldest first.
export function teamRounds(team) {
  let names = [];
  try {
    names = readdirSync(retroDir(team)).filter((name) => name.endsWith(".json"));
  } catch {}
  return names.map((name) => readJson(join(retroDir(team), name), null)).filter((round) => round?.end).sort((a, b) => a.end - b.end);
}
// The rounds of all teams that have ended, oldest first.
export function allRounds() {
  let teams = [];
  try {
    teams = readdirSync(file("retros"));
  } catch {}
  return teams.flatMap(teamRounds).sort((a, b) => a.end - b.end);
}

const lines = (name) => {
  try {
    return readFileSync(file(name), "utf8").split("\n").flatMap((text) => {
      try {
        return text ? [JSON.parse(text)] : [];
      } catch {
        return [];
      }
    });
  } catch {
    return [];
  }
};

// Up to a tenth of a minute, so that anything over a limit in minutes stays over it.
const minutes = (ms) => Math.ceil(Math.max(ms, 0) / 6000) / 10;

// The facts of a round from its start until "end": { facts, messages, events }. The messages are
// those to or from a member of the team, the events those of the team.
export function workOut(round, end) {
  const within = (time) => {
    const at = Date.parse(time);
    return at >= round.start && at <= end;
  };
  const inTeam = (label) => String(label ?? "").startsWith(`${round.name}:`);
  const final = new Map(); // id -> the last entry of a message
  const ids = new Set();
  for (const entry of lines("history.jsonl")) {
    final.set(entry.id, entry);
    if (within(entry.time) && (inTeam(entry.from) || inTeam(entry.to))) ids.add(entry.id);
  }
  const messages = [...ids].sort((a, b) => a - b);
  const events = lines("events.jsonl").filter((entry) => entry.team === round.team && within(entry.time));
  const later = lines("events.jsonl").filter((entry) => entry.team === round.team && Date.parse(entry.time) >= round.start);
  const refs = (list) => list.map(({ id }) => id);
  const longest = (start, stop) => {
    const begun = events.filter(({ kind }) => kind === start);
    const times = begun.map((entry) => {
      const over = later.find((other) => other.kind === stop && other.ref === entry.ref && Date.parse(other.time) >= Date.parse(entry.time));
      return over ? Number(over.value) || 0 : end - Date.parse(entry.time);
    });
    return { begun, most: times.length ? minutes(Math.max(...times)) : 0 };
  };
  const stuck = longest("stuck", "unstuck");
  const prompts = longest("prompt", "prompt_gone");
  const failed = messages.filter((id) => ["failed", "expired"].includes(final.get(id)?.status));
  const reminded = events.filter(({ kind }) => kind === "reminded");
  // The user: choices in AI Hub that reach the team, messages typed by the user, and boxes the
  // user answered. A notice of AI Hub about a box is not one. AI Hub was called AI中心 before.
  const byUser = messages.filter((id) => {
    const { from, type, body = "" } = final.get(id) ?? {};
    return type === "user" || (SYSTEM_SENDERS.includes(from) && !/停在一个确认框上/.test(body));
  });
  const answered = events.filter(({ kind }) => kind === "answered");
  const plan = readJson(file("plans.json"), {})[round.team];
  const blocked = (plan?.steps ?? []).filter(({ status }) => status === "blocked").length;
  const rules = readJson(file("rules.json"), {}).rules ?? [];
  const shown = rules.filter(({ id }) => (round.rules ?? []).includes(id));
  const given = (readJson(file("skills.json"), {}).skills ?? []).filter(({ id }) => (round.skills ?? []).includes(id));
  const ends = [round.question, round.reply].filter(Boolean).map((id) => `#${id}`);
  const facts = {
    duration: { value: minutes(end - round.start), refs: ends },
    messages: { value: messages.length, refs: ends },
    stuck: { value: stuck.begun.length, refs: refs(stuck.begun) },
    stuck_max: { value: stuck.most, refs: refs(stuck.begun) },
    failed: { value: failed.length, refs: failed.map((id) => `#${id}`) },
    prompts: { value: prompts.begun.length, refs: refs(prompts.begun) },
    prompt_max: { value: prompts.most, refs: refs(prompts.begun) },
    reminded: { value: reminded.length, refs: refs(reminded) },
    manual: { value: byUser.length + answered.length, refs: [...byUser.map((id) => `#${id}`), ...refs(answered)] },
    blocked: { value: blocked, refs: [] },
    rule_chars: { value: shown.reduce((sum, { text }) => sum + [...text].length, 0), refs: shown.map(({ id }) => id) },
    skill_chars: { value: given.reduce((sum, { description }) => sum + [...description].length, 0), refs: given.map(({ id }) => id) },
  };
  return { facts, messages, events: refs(events) };
}

export function factLines(facts) {
  return Object.entries(METRICS).map(([id, [title, unit]]) => {
    const { value = 0, refs = [] } = facts[id] ?? {};
    const shown = refs.length > 8 ? [...refs.slice(0, 8), "…"] : refs;
    return `- ${title}（${id}）：${value} ${unit}${shown.length ? `（${shown.join(" ")}）` : ""}`;
  });
}

// --- the daemon: rounds start and end ---

const tmuxOn = (server, ...args) =>
  new Promise((resolve) => {
    const env = { ...process.env, TMUX: server };
    delete env.TMUX_PANE;
    execFile("tmux", args, { env, timeout: 10000 }, (error, stdout) => resolve(error ? "" : String(stdout)));
  });

// The rules or skills ("@agent_rules", "@agent_skills") that the members of a team got when they
// were opened, see team.mjs.
async function marksOfTeam(server, team, option) {
  const list = await tmuxOn(server, "list-panes", "-a", "-F", `#{@team_id}\t#{${option}}`);
  const ids = list.split("\n").flatMap((line) => {
    const [id, marks = ""] = line.split("\t");
    return id === team ? marks.split(/[\s,]+/).filter(Boolean) : [];
  });
  return [...new Set(ids)];
}

// For the daemon. "submit" queues a message like those of agents.
export function createRounds(store, submit) {
  const { state, save, event } = store;
  const early = new Map(); // question -> its answer, which came before the round was known
  const end = async (round, reply) => {
    state.rounds = (state.rounds ?? []).filter((other) => other.round !== round.round);
    save();
    const now = Date.now();
    event({ team: round.team, kind: "round_end", pane: round.lead, ref: `#${reply.id}` });
    const data = { ...(loadRound(round.round) ?? {}), ...round, reply: reply.id, end: now };
    data.rules = await marksOfTeam(round.tmux, round.team, "@agent_rules");
    data.skills = await marksOfTeam(round.tmux, round.team, "@agent_skills");
    Object.assign(data, workOut(data, now));
    // The commands that Claude members repeated, as signatures only, see ops.mjs.
    try {
      const { repeats, used, redacted } = extractRound(data);
      Object.assign(data.facts, { repeats, redacted: { value: redacted, refs: [] } });
      data.used = used;
    } catch {}
    data.retro ??= null;
    data.proposals ??= [];
    saveRound(data);
    await store.afterRound?.(data); // checks the rules of the round, see rules.mjs
    const body = [
      `「${round.name}」这一轮（${data.round}，任务 #${round.question}）结束了。事实清单：`,
      ...factLines(data.facts),
      ...repeatLines(data),
      `请用 write_retro 写这一轮的复盘：round="${data.round}"，items 每条是 { category, text, refs }，全部 text 合计不超过 ${RETRO_CHARS} 字。每条至少引用一个这一轮的编号：消息 #n、事件 En、提交号，或规则 Rn。category 取 ${CATEGORIES.join("、")}（rule 表示某条规则不好使，refs 里要有它的 R 号；repeat 表示成员一再重复同样的操作，Codex 成员的重复操作只能这样写出，并引用相关消息号）。测试重跑、被退回这类没有统计的情况，引用相关的消息号。没什么可说的也写一条。`,
    ].join("\n");
    submit({ action: "submit", type: "notice", system: "这是 agent-msg 程序自动发出的通知。", sender: "", target: round.lead, from: "agent-msg", to: round.leadLabel, route: `agent-msg → ${round.leadLabel}`, body, tmux: round.tmux });
  };
  return {
    // "job" is the task, delivered to the lead of team "team" at the time "at".
    started(job, team, at = Date.now()) {
      const round = { round: `${team}-${job.id}`, team, name: String(job.to).split(":")[0], question: job.id, lead: job.target, leader: job.sender, leadLabel: job.to, leaderLabel: job.from, tmux: job.tmux, start: at };
      if (loadRound(round.round)) return;
      event({ team, kind: "round_start", pane: job.target, ref: `#${job.id}` });
      saveRound({ ...round, end: null, retro: null, proposals: [] });
      state.rounds = [...(state.rounds ?? []), round].slice(-OPEN_ROUNDS);
      save();
      const reply = early.get(job.id);
      early.delete(job.id);
      if (reply) end(round, reply).catch(() => {});
    },
    // "job" is any answer that was delivered.
    ended(job) {
      const round = (state.rounds ?? []).find(({ question, lead, tmux }) => question === job.replyTo && lead === job.sender && tmux === job.tmux);
      if (round) return void end(round, job).catch(() => {});
      // Its question may still wait for "task-arrived" (store.mjs).
      const now = Date.now();
      for (const [id, { at }] of early) if (now - at > EARLY_MS) early.delete(id);
      early.set(job.replyTo, { ...job, at: now });
    },
  };
}

// --- the lead writes the retrospective ---

const run = (command, args) => new Promise((resolve) => execFile(command, args, { timeout: 10000 }, (error, stdout) => resolve(error ? null : String(stdout))));
const tmux = (...args) => run("tmux", args);
const charsOf = (text) => [...String(text ?? "")].length;

// What a reference may be: a message or event of the round, a rule, or a commit in "dir".
export async function checkRefs(round, refs, dir) {
  const rules = new Set((readJson(file("rules.json"), {}).rules ?? []).map(({ id }) => id));
  for (const ref of refs) {
    if (typeof ref !== "string" || !ref.trim()) return "a reference must be a text such as #12, E3, R2 or a commit";
    const text = ref.trim();
    if (/^#\d+$/.test(text)) {
      if (!(round.messages ?? []).includes(Number(text.slice(1)))) return `${text} is not a message of this round`;
    } else if (/^E\d+$/.test(text)) {
      if (!(round.events ?? []).includes(text)) return `${text} is not an event of this round`;
    } else if (/^R\d+$/.test(text)) {
      if (!rules.has(text)) return `there is no rule ${text}`;
    } else if (/^[0-9a-f]{7,40}$/.test(text)) {
      if (!dir || (await run("git", ["-C", dir, "cat-file", "-e", `${text}^{commit}`])) === null) return `${text} is not a commit in ${dir || "the team's directory"}`;
    } else return `${text} is not a message (#12), an event (E3), a rule (R2) or a commit`;
  }
  return "";
}

// Whether the lead may propose rules after the retrospective of "round": why, or "".
export function windowReason(round) {
  const rounds = teamRounds(round.team);
  const [before] = rounds.filter((other) => other.round !== round.round && other.end <= round.end).slice(-1);
  const categories = (other) => new Set((other?.retro?.items ?? []).map(({ category }) => category).filter((category) => category !== "other"));
  const again = [...categories(round)].filter((category) => categories(before).has(category));
  if (again.length) return `${again.join("、")} 在最近两轮的复盘里都出现了`;
  if ((round.facts?.stuck_max?.value ?? 0) > SERIOUS_STUCK_MINUTES) return `投递卡住超过 ${SERIOUS_STUCK_MINUTES} 分钟`;
  if ((round.facts?.manual?.value ?? 0) >= 1) return "用户手动介入了";
  const here = new Set((round.facts?.repeats ?? []).map(({ sig }) => sig));
  if (candidates().some(({ sig }) => here.has(sig))) return "有还没提议过的重复操作";
  if ((round.retro?.items ?? []).some(({ category }) => category === "repeat")) return "复盘里写了重复操作";
  if (rounds.length && rounds.length % SUMMARY_ROUNDS === 0) return `这是团队的第 ${rounds.length} 轮，汇总一次`;
  return "";
}

async function write(pane) {
  const input = JSON.parse(readFileSync(0, "utf8") || "{}");
  const [team, dir] = (await tmux("display-message", "-p", "-t", pane, "#{@team_id}\t#{pane_current_path}"))?.trimEnd().split("\t") ?? [];
  const round = loadRound(input.round);
  if (!round) throw new Error(`there is no round ${input.round}; the notice at the end of a round names it`);
  if (round.team !== team) throw new Error(`round ${input.round} is not of your team`);
  if (!round.end) throw new Error(`round ${input.round} has not ended yet`);
  if (round.retro) throw new Error(`the retrospective of round ${input.round} is written already`);
  const items = input.items;
  if (!Array.isArray(items) || !items.length) throw new Error("items is required: at least one { category, text, refs }");
  if (items.length > 10) throw new Error("at most 10 items");
  const total = items.reduce((sum, item) => sum + charsOf(item?.text), 0);
  if (total > RETRO_CHARS) throw new Error(`NOT SAVED: the texts have ${total} characters together, more than ${RETRO_CHARS}; shorten them`);
  const checked = [];
  for (const [index, item] of items.entries()) {
    const { category, text, refs } = item ?? {};
    const which = `item ${index + 1}`;
    if (!CATEGORIES.includes(category)) throw new Error(`NOT SAVED: ${which}: category must be one of ${CATEGORIES.join(", ")}`);
    if (!String(text ?? "").trim()) throw new Error(`NOT SAVED: ${which} has no text`);
    if (!Array.isArray(refs) || !refs.length) throw new Error(`NOT SAVED: ${which} cites nothing; give refs, such as ["#12", "E3"]`);
    if (category === "rule" && !refs.some((ref) => /^R\d+$/.test(String(ref).trim()))) throw new Error(`NOT SAVED: ${which} is about a rule, so refs must name it, such as R2`);
    const problem = await checkRefs(round, refs, dir);
    if (problem) throw new Error(`NOT SAVED: ${which}: ${problem}`);
    checked.push({ category, text: String(text).replace(/\s+/g, " ").trim(), refs: refs.map((ref) => ref.trim()) });
  }
  round.retro = { text: checked.map(({ text }) => text).join("\n"), items: checked, time: Date.now() };
  const reason = windowReason(round);
  if (reason) round.window = "open";
  saveRound(round);
  console.log(
    reason
      ? `Retrospective of round ${round.round} saved. You may now propose up to 3 rules and skills together for this round (${reason}): propose_rule for a rule, propose_skill to turn repeated commands into a skill. Each needs the user's approval. Propose only what would have helped here.`
      : `Retrospective of round ${round.round} saved. No rules are to be proposed for this round.`,
  );
}

// For "agent-msg retro <round>": the facts, and the retrospective if there is one.
function show(name) {
  const round = loadRound(name);
  if (!round) throw new Error(`there is no round ${name ?? ""}`.trim());
  const end = round.end ?? Date.now();
  const facts = round.facts ?? workOut(round, end).facts;
  console.log(`Round ${round.round} of 「${round.name}」: task #${round.question}${round.reply ? `, answered by #${round.reply}` : ", not answered yet"}`);
  console.log(factLines(facts).join("\n"));
  if (round.retro) console.log(`Retrospective:\n${round.retro.items.map(({ category, text, refs }) => `- [${category}] ${text}（${refs.join(" ")}）`).join("\n")}`);
  if (round.window === "open") console.log(`Rules may be proposed for this round: ${(round.proposals ?? []).length} of 3.`);
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  const [action, ...args] = process.argv.slice(2);
  const actions = { write, show };
  Promise.resolve()
    .then(() => {
      if (!actions[action]) throw new Error("usage: retro.mjs show <round> | write <pane>");
      if (process.env.AGENT_MSG_TMUX) process.env.TMUX = process.env.AGENT_MSG_TMUX;
      return actions[action](...args);
    })
    .catch((error) => {
      console.error(`agent-msg: ${error.message}`);
      process.exit(1);
    });
}
