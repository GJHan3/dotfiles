// What the sidebar shows of the rules and skills for teams (rules.mjs, skills.mjs) and of the
// retrospectives (retro.mjs), in its tab 🌱 Evolve: the sub-tabs Pending (what the user decides
// about), Active (rules and skills in force) and Retros (the last rounds). The main page has a
// one-row notice while something waits, and the settings a row that leads here. Only the user
// decides, through "agent-msg rules" and "agent-msg skills", which refuse agents.
// The drawing helpers come from sidebar.mjs, which shows these rows; see docs/evolve-tab-design.md.
import { execFile } from "node:child_process";
import { readdirSync, readFileSync, statSync, unlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { file } from "./common.mjs";
import { clean, plain, widthOf, wrapParts, wrapText } from "./markdown.mjs";
import { ICONS, button, compact, cut, draw, frame, giving, named, noteWidth, own, withInput } from "./sidebar.mjs";
import { IN_FORCE, SUGGEST, loadRules, sameTarget } from "./rules.mjs";
import { SKILL_IN_FORCE, SKILL_SUGGEST, loadSkills } from "./skills.mjs";
import { allRounds } from "./retro.mjs";

// Marks of the buttons of a card, so that they read without colors: ✓ and ✗ are one column
// wide everywhere. Edit has the icon of the other Edit buttons, 📝, which is two columns wide
// everywhere (Emoji_Presentation); ✎ was one column in some terminals and two in others.
const MARKS = { accept: "✓", reject: "✗" };
const ROLE_WORDS = { lead: "lead", architect: "architect", developer: "dev", tester: "tester", all: "all" };
// The metrics of a round (retro.mjs METRICS), as cards name them; also targets and guards of rules.
const METRIC_WORDS = { duration: "time", messages: "msgs", stuck: "stuck", stuck_max: "max stuck", failed: "failed", prompts: "prompts", prompt_max: "max prompt", reminded: "reminders", manual: "manual", blocked: "blocked", rule_chars: "rule chars", skill_chars: "skill chars" };
const MINUTES = ["duration", "stuck_max", "prompt_max"];
const STATUS_WORDS = { ineffective: "no effect" };
const STATUS_STYLE = { harmful: "bad", expired: "bad", ineffective: "wait", dormant: "dim", effective: "good", trial: "question" };
// Pending first shows what may hurt, then proposals, then what only does nothing.
const ACTIVE_ORDER = ["harmful", "expired", "ineffective", "dormant", "trial", "effective"];
// What a dangerous command of a skill can do (skills.mjs DANGERS), for the user to read before Accept.
const CONSEQUENCES = {
  "git push": "会推送到远程仓库",
  "~/.ssh": "会读写 ~/.ssh 里的密钥",
  "~/.codex/config.toml": "会改 Codex 的设置",
  "~/.zsh.secrets": "会读写私密环境变量",
  sudo: "会用管理员权限运行",
  "reset --hard": "会丢掉没提交的改动",
  "chmod/chown in the home directory": "会改家目录里文件的权限",
  "a download run by a shell": "会运行从网上下载的脚本",
  "a redirect to a file of settings in the home directory": "会改家目录里的设置文件",
};
const consequence = (what, command) => {
  if (what !== "rm -r") return CONSEQUENCES[what] ?? what;
  const target = String(command).match(/\brm\s+-[a-zA-Z]*[rR][a-zA-Z]*\s+(?:-\S+\s+)*([^\s;&|]+)/)?.[1];
  return target ? `会删除 ${target}` : "会递归删除文件";
};
const SUBS = ["pending", "active", "retros"];
// A function: ICONS comes from sidebar.mjs, which imports this module before it defines them.
const subTabs = () => ({ pending: [ICONS.wait, "Pending"], active: [ICONS.idle, "Active"], retros: [ICONS.retroList, "Retros"] });
const STATUS_MS = 8000; // how long the row after a choice stays, and a "?" button waits
const MAX_RETROS = 10;

let status = { id: "", text: "", ok: true, time: 0 }; // what happened to the last choice, or why it failed
let busy = ""; // the rule or skill whose choice runs now
let confirming = { key: "", time: 0 }; // "R3:revoke" or "S1:accept" after a first click
const opened = { active: "", retros: "" }; // the open row of each sub-tab; Pending cards are always open

const safely = (load, fallback) => {
  try {
    return load();
  } catch {
    return fallback;
  }
};
const rulesNow = () => safely(() => loadRules().rules, []);
const skillsNow = () => safely(() => loadSkills().skills, []);
const isSkill = (item) => /^S\d+$/.test(item.id);
const commandOf = (item) => (isSkill(item) ? "skills" : "rules");
const roleWords = (roles) => roles.map((role) => ROLE_WORDS[role] ?? role).join(", ");
const statusWord = (item) => (item.status === "trial" ? `trial ${item.seen?.length ?? 0}/${item.window}` : STATUS_WORDS[item.status] ?? item.status);
const day = (time) => new Date(time).toLocaleString("sv-SE").slice(5, 10);
const when = (time) => {
  const minutes = Math.floor((Date.now() - time) / 60000);
  return minutes < 1 ? "now" : minutes < 60 ? `${minutes}m ago` : minutes < 24 * 60 ? `${Math.floor(minutes / 60)}h ago` : day(time);
};
const roundName = ({ name, round, question } = {}) => `${clean(name ?? "")} #${question ?? String(round ?? "").split("-").at(-1)}`;

// The retrospectives are read again only when a directory under retros/ changes.
let roundsVersion;
let rounds = [];
function roundsNow() {
  const version = safely(() => {
    const dir = file("retros");
    return readdirSync(dir).map((name) => `${name} ${statSync(join(dir, name)).mtimeMs}`).join("\n");
  }, "");
  if (version !== roundsVersion) {
    roundsVersion = version;
    rounds = safely(() => allRounds().reverse().slice(0, MAX_RETROS), []);
  }
  return rounds;
}

// Everything the tab shows, in its order.
function itemsNow() {
  const rules = rulesNow();
  const skills = skillsNow();
  const suggested = [...rules.filter(({ status: now, kept }) => SUGGEST.includes(now) && !kept), ...skills.filter(({ status: now, kept }) => SKILL_SUGGEST.includes(now) && (!kept || now === "expired"))];
  const urgent = suggested.filter(({ status: now }) => now === "harmful" || now === "expired");
  const pending = [...urgent, ...rules.filter(({ status: now }) => now === "proposed"), ...skills.filter(({ status: now }) => now === "proposed"), ...suggested.filter((item) => !urgent.includes(item))];
  const rank = (item) => ACTIVE_ORDER.indexOf(item.status);
  const active = [...rules.filter(({ status: now }) => IN_FORCE.includes(now)), ...skills.filter(({ status: now }) => [...SKILL_IN_FORCE, "expired"].includes(now))].sort((a, b) => rank(a) - rank(b) || (b.added ?? 0) - (a.added ?? 0));
  return { rules, pending, urgent, active, retros: roundsNow() };
}

export function evolveCount() {
  const { pending, urgent, active, retros } = itemsNow();
  return { pending: pending.length, danger: urgent.length, active: active.length, retros: retros.length, ids: pending.map(({ id }) => id) };
}

// --- choices ---

function tell(item, text, ok = true) {
  status = { id: item.id, text: text && `${item.id} ${text}`, ok, time: Date.now() };
}
async function decide(item, action) {
  busy = item.id;
  confirming = { key: "", time: 0 };
  tell(item, "");
  draw();
  const problem = await withInput([commandOf(item), action, item.id], "");
  const done = { accept: "accepted · 之后新开的成员会看到它", reject: "rejected", revoke: "revoked", keep: "kept" }[action];
  busy = "";
  if (!problem && action === "revoke") opened.active = "";
  tell(item, problem || done, !problem);
  draw();
}
// A button that runs at once, or, with "twice", at the second click within STATUS_MS.
const confirmed = (key) => confirming.key === key && Date.now() - confirming.time < STATUS_MS;
function act(item, action, twice = false) {
  const run = () => {
    if (busy) return;
    const key = `${item.id}:${action}`;
    if (twice && !confirmed(key)) {
      confirming = { key, time: Date.now() };
      setTimeout(draw, STATUS_MS + 50);
      return;
    }
    if (action === "edit") editItem(item);
    else decide(item, action);
  };
  run.confirm = twice; // a click elsewhere leaves a "?" button alone only for its own clicks
  return run;
}
// A click on anything but a button that waits for its second click: the button turns back.
export function clearConfirm() {
  confirming = { key: "", time: 0 };
}

const tmux = (args) => new Promise((resolve) => execFile("tmux", args, { timeout: 0 }, (error, stdout) => resolve(error ? null : String(stdout))));

// The text of a proposed rule in the user's editor, in a popup; it is checked again when saved.
// For a skill, its description, steps and self-check, as JSON.
async function editItem(item) {
  const skill = isSkill(item);
  const path = file(`edit-${item.id}.${skill ? "json" : "txt"}`);
  const { description, steps, selfcheck } = item;
  writeFileSync(path, skill ? `${JSON.stringify({ description, steps, selfcheck }, null, 2)}\n` : `${item.text}\n`, { mode: 0o600 });
  const editor = process.env.VISUAL || process.env.EDITOR || "vi";
  const client = (await tmux(["display-message", "-p", "-t", own, "#{client_name}"]))?.trim();
  await tmux(["display-popup", ...(client ? ["-c", client] : []), "-E", "-w", "80%", "-h", skill ? "80%" : "10", "-T", ` ${item.id} `, `${editor} '${path.replaceAll("'", "'\\''")}'`]);
  let text = "";
  try {
    text = readFileSync(path, "utf8");
    unlinkSync(path);
  } catch {}
  if (!skill) text = text.replace(/\s+/g, " ").trim();
  if (!text.trim() || text === item.text || (skill && text.trim() === JSON.stringify({ description, steps, selfcheck }, null, 2))) return;
  const problem = await withInput([commandOf(item), "edit", item.id], text);
  tell(item, problem || "edited", !problem);
  draw();
}

// --- rows of cards ---

// Text in lines of a width, each line indented; style may be a list of parts, which keep their styles.
const lines = (text, width, style = "text", indent = 0, hang = 0) =>
  wrapParts(typeof text === "string" ? [[style, text]] : text, Math.max(width - indent, 1), hang).map((parts) => ({ parts: [["text", " ".repeat(indent)], ...parts] }));
// "label rest", the rest wrapped below the start of the rest.
const labeled = (label, text, width, style = "dim", indent = 0) => lines(`${label} ${text}`, width, style, indent, widthOf([["text", `${label} `]]));
// Phrases such as "rule chars" or "seen 2/3" in lines, each kept whole where it fits: lines break
// between them, after the label, and inside one only when it is longer than a line.
function phrases(label, list, width, style = "dim", indent = 0, sep = " · ") {
  const hang = label ? widthOf([["text", `${label} `]]) : 0;
  const room = Math.max(width - indent, 1);
  const size = (text) => widthOf([["text", text]]);
  const out = [];
  let line = label;
  for (const phrase of list.filter(Boolean)) {
    const next = line === label ? `${line}${label ? " " : ""}${phrase}` : `${line}${sep}${phrase}`;
    if (size(next) <= room) line = next;
    else if (line !== label && size(" ".repeat(hang) + phrase) <= room) {
      out.push(line);
      line = " ".repeat(hang) + phrase;
    } else {
      const broken = wrapText(next, room, hang);
      out.push(...broken.slice(0, -1));
      line = broken.at(-1);
    }
  }
  if (line.trim()) out.push(line);
  return out.map((text) => ({ parts: [["text", " ".repeat(indent)], [style, text]] }));
}
const metrics = (list) => list.map((key) => METRIC_WORDS[key] ?? key);
const statusRows = (item, inner) => (status.id === item.id && status.text ? lines(status.text, inner, status.ok ? "good" : "bad") : []);
// The status of an item whose card is gone, such as after Accept, for a few seconds.
export function evolveLeftOver(shown, width) {
  if (!status.text || shown.includes(status.id) || Date.now() - status.time >= STATUS_MS) return [];
  return lines(status.text, width - 2, status.ok ? "good" : "bad", 2);
}
const choiceButton = (mark, label, kind, run) => {
  const part = button(kind, label, { act: run });
  part[1] = plain ? `[${mark} ${label}]` : ` ${mark} ${label} `;
  // Narrow, only the mark, last of all; one that waits for its second click keeps its "?".
  const short = label.endsWith("?") ? `${mark}?` : mark;
  return giving(part, 7, plain ? `[${short}]` : ` ${short} `);
};
const working = (inner) => lines("working…", inner, "dim");
const refsOf = (source) => (source.refs ?? []).join(" ");

// Accept, Edit and Reject of a proposal; Accept asks again when a command of the skill is dangerous.
function proposalButtons(item, inner) {
  const dangerous = item.dangers?.length ?? 0;
  const asking = dangerous && confirmed(`${item.id}:accept`);
  return [
    ...acceptNote(item, inner),
    busy === item.id
      ? working(inner)[0]
      : {
          parts: [choiceButton(MARKS.reject, "Reject", "secondary", act(item, "reject")), ["text", " "], choiceButton(ICONS.edit, "Edit", "secondary", act(item, "edit"))],
          right: [Object.assign(choiceButton(MARKS.accept, asking ? "Accept?" : "Accept", "primary"), {})],
          rightAct: act(item, "accept", dangerous > 0),
        },
  ];
}
// The end of a card, from its first row: kept when a tall card is folded (see folded in sidebar.mjs).
const tailed = (rows) => rows.map((row, index) => (index ? row : { ...row, tail: true }));
// Above an Accept that waits for its second click: which steps have dangerous commands.
function acceptNote(item, inner) {
  if (!item.dangers?.length || !confirmed(`${item.id}:accept`)) return [];
  return lines(`第 ${item.dangers.map(({ step }) => step).join("、")} 步含危险命令（红色 ! 行），再点一次批准`, inner, "bad");
}
// ! Revoke, always after a second click; "left" puts it on the left, with Accept on the right.
function revokeButton(item) {
  const asking = confirmed(`${item.id}:revoke`);
  return button("danger", asking ? "! Revoke?" : "! Revoke", { act: act(item, "revoke", true) });
}
// A card whose button waits for its second click: the sidebar scrolls so that it shows whole.
const focused = (item, card) => {
  if (confirmed(`${item.id}:revoke`) || confirmed(`${item.id}:accept`)) card[1].focus = true;
  return card;
};
const revokeNote = (item, inner) => (confirmed(`${item.id}:revoke`) ? lines("再点一次撤掉，之后新开的成员不再看到它", inner, "bad") : []);

// A proposed rule: who it is for, the text, its source and its metrics, and the choice.
function ruleProposal(rule, rules, width) {
  const inner = width - 4; // inside the frame
  const { source } = rule;
  const same = sameTarget(rules, rule);
  const rows = [
    { parts: [["text", `${ICONS.retro} `], ["wait", "New rule"], giving(["dim", ` · ${roundName(source)}`], 8)] },
    { parts: [["bold", rule.id], ["text", ` · ${roleWords(rule.roles)}`], giving(["dim", ` · trial ${rule.window} rounds`], 1)] },
    ...lines(clean(rule.text), inner, "text", 2),
    ...(refsOf(source) ? labeled("refs", refsOf(source), inner, "dim", 2) : []),
    ...labeled("target", METRIC_WORDS[rule.target] ?? rule.target, inner, "dim", 2),
    ...(rule.guards?.length ? phrases("guard", metrics(rule.guards), inner, "dim", 2, " ") : []),
    ...(same.length ? lines(`same target as ${same.map(({ id }) => id).join(" ")} — merge?`, inner, "wait", 2) : []),
    ...(rule.replaces ? lines(`replaces ${rule.replaces}`, inner, "wait", 2) : []),
    ...statusRows(rule, inner),
    ...tailed(proposalButtons(rule, inner)),
  ];
  return focused(rule, frame(rows, "wait", "card"));
}

// The steps of a skill: every command in full, the dangerous ones in red and marked with "!",
// with what they can do; steps that need the user's input.
function skillSteps(skill, inner) {
  return skill.steps.flatMap(({ text, run, user_input }, index) => {
    const danger = skill.dangers?.find(({ step }) => step === index + 1);
    const head = lines(`${index + 1}. ${clean(text)}`, inner, "text", 2, 3);
    const input = user_input ? lines(`${ICONS.user} 需要用户在终端输入，成员不会尝试`, inner, "wait", 5) : [];
    // A command is never cut: it takes as many rows as it needs, broken at spaces where it can.
    const command = run ? String(run).split("\n").flatMap((line, at) => lines(`${at === 0 && danger ? "! " : "  "}${line}`, inner, danger ? "bad" : "code", 3, 2)) : [];
    const why = danger ? danger.what.flatMap((what) => lines(`! ${consequence(what, run)}`, inner, "bad", 5, 2)) : [];
    return [...head, ...input, ...command, ...why];
  });
}

// A proposed skill, and the choice.
function skillProposal(skill, width) {
  const inner = width - 4;
  const hints = [skill.extends && `extends ${skill.extends}`, skill.similar?.length && `like ${skill.similar.join(" ")} — extend?`, skill.replaces && `replaces ${skill.replaces}`].filter(Boolean);
  const rows = [
    { parts: [["text", `${ICONS.retro} `], ["wait", "New skill"], giving(["dim", ` · ${roundName(skill.source)}`], 8)] },
    { parts: [["bold", skill.id], ["text", ` ${clean(skill.name)}`], giving(["text", ` · ${roleWords(skill.roles)}`], 3)] },
    ...lines(clean(skill.description), inner, "text", 2),
    ...skillSteps(skill, inner),
    ...(skill.selfcheck ? labeled("check", clean(skill.selfcheck), inner, "dim", 2) : []),
    ...(refsOf(skill.source) ? labeled("refs", refsOf(skill.source), inner, "dim", 2) : []),
    ...hints.flatMap((hint) => lines(hint, inner, "wait", 2)),
    ...statusRows(skill, inner),
    ...tailed(proposalButtons(skill, inner)),
  ];
  return focused(skill, frame(rows, skill.dangers?.length ? "bad" : "wait", "card"));
}

// A rule or skill that does not help, that has not met its situation for long, or a skill whose
// file changed: revoke or keep it; an expired skill is accepted again or revoked.
function suggestionCard(item, width) {
  const inner = width - 4;
  const expired = item.status === "expired";
  const style = item.status === "harmful" || expired ? "bad" : "wait";
  const rows = [
    { parts: [["text", `${ICONS.retro} `], [style, expired ? "Skill expired" : "Revoke?"]], right: [[STATUS_STYLE[item.status] ?? "dim", ` ${statusWord(item)}`]] },
    { parts: [["bold", item.id], ...(item.name ? [["text", ` ${clean(item.name)}`]] : []), ["text", ` · ${roleWords(item.roles)}`], ...(expired ? [] : [giving(["dim", " · still active"], 8)])] },
    ...lines(clean(item.text ?? item.description), inner, "text", 2),
    ...(item.evidence ? labeled("evidence", clean(item.evidence), inner, "dim", 2) : []),
    ...statusRows(item, inner),
    ...tailed([
      ...revokeNote(item, inner),
      ...(expired ? acceptNote(item, inner) : []),
      ...(busy === item.id
        ? working(inner)
        : expired
          ? [{ parts: [revokeButton(item)], right: [choiceButton(MARKS.accept, confirmed(`${item.id}:accept`) ? "Accept?" : "Accept", "primary")], rightAct: act(item, "accept", (item.dangers?.length ?? 0) > 0) }]
          : [{ parts: [button("secondary", "Keep", { act: act(item, "keep") })], right: [revokeButton(item)] }]),
    ]),
  ];
  // The right button of the last row is a part with its own act, so it needs no rightAct.
  const last = rows.at(-1);
  if (!expired && last.right?.length) last.rightAct = last.right[0][2];
  return focused(item, frame(rows, style, item.status === "harmful" ? "dangerCard" : "card"));
}

// One row of Active; a click opens it as a card.
function activeRow(item, width) {
  const toggle = () => ((opened.active = opened.active === item.id ? "" : item.id), clearConfirm());
  const text = isSkill(item) ? `${clean(item.name)} ${clean(item.description)}` : clean(item.text);
  const right = [[STATUS_STYLE[item.status] ?? "dim", ` ${statusWord(item)}`], ...(width + 1 >= 50 && item.added ? [["dim", `  ${day(item.added)}`]] : []), ["text", " "]];
  return { act: toggle, parts: [["text", "  "], ["bold", item.id], named(["dim", ` ${text}`]), ["text", " "]], right };
}
function activeCard(item, width) {
  const inner = width - 4;
  const toggle = () => ((opened.active = ""), clearConfirm());
  const { source = {} } = item;
  // Narrow, the roles go to a row of their own instead of being left out.
  const head = { parts: [["bold", item.id], ...(isSkill(item) ? [named(["text", ` ${clean(item.name)}`])] : [])], right: [[STATUS_STYLE[item.status] ?? "dim", ` ${statusWord(item)}`]] };
  const roles = ["text", ` · ${roleWords(item.roles)}`];
  const together = widthOf([...head.parts, roles, ...head.right]) <= inner;
  const rows = [
    together ? { ...head, parts: [...head.parts, roles] } : head,
    ...(together ? [] : lines(roleWords(item.roles), inner)),
    ...lines(clean(item.text ?? item.description), inner),
    ...(isSkill(item) ? skillSteps(item, inner) : []),
    ...(item.target ? labeled("target", METRIC_WORDS[item.target] ?? item.target, inner) : []),
    ...(item.guards?.length ? phrases("guard", metrics(item.guards), inner, "dim", 0, " ") : []),
    ...(item.selfcheck ? labeled("check", clean(item.selfcheck), inner) : []),
    ...phrases("from", [roundName(source), refsOf(source)].filter((text) => text.trim() && text.trim() !== "#"), inner),
    ...phrases("", [item.added && `since ${day(item.added)}`, `seen ${item.seen?.length ?? 0}/${item.window}`], inner),
    ...(item.evidence ? labeled("evidence", clean(item.evidence), inner) : []),
    ...statusRows(item, inner),
    ...tailed([...revokeNote(item, inner), busy === item.id ? working(inner)[0] : { right: [revokeButton(item)] }]),
  ].filter((row) => row.parts?.length || row.right?.length);
  const last = rows.at(-1);
  if (last.right?.length) last.rightAct = last.right[0][2];
  return focused(item, frame(rows, "on", "card", toggle));
}

// A round: the team and its question, the time, and the first finding that is not "other".
const summaryOf = (round) => {
  const items = round.retro?.items ?? [];
  return items.find(({ category }) => category !== "other") ?? items[0];
};
function retroRows(round, width) {
  const toggle = () => (opened.retros = opened.retros === round.round ? "" : round.round);
  const item = summaryOf(round);
  const summary = item ? [["dim", `[${item.category}] `], [item.category === "rule" ? "wait" : "text", clean(item.text)]] : [["dim", "no retro yet"]];
  const time = [["dim", ` ${when(round.end)} `]];
  if (width + 1 >= 50) {
    const name = cut(roundName(round), 16);
    return [{ act: toggle, parts: [["text", "  "], ["text", name + " ".repeat(16 - widthOf([["text", name]]))], ["text", "  "], ...summary.map((part, index) => (index === summary.length - 1 ? named(part) : part)), ["text", " "]], right: time }];
  }
  return [
    { act: toggle, parts: [["text", "  "], named(["text", roundName(round)]), ["text", " "]], right: time },
    { act: toggle, parts: [["text", "    "], ...summary.map(([, text], index) => (index === summary.length - 1 ? named(["dim", text]) : ["dim", text])), ["text", " "]] },
  ];
}
function retroCard(round, width) {
  const inner = width - 4;
  const toggle = () => (opened.retros = "");
  const facts = Object.entries(round.facts ?? {})
    .filter(([key, fact]) => METRIC_WORDS[key] && fact?.value)
    .map(([key, { value }]) => `${METRIC_WORDS[key]} ${MINUTES.includes(key) ? `${Math.round(value)}m` : value}`);
  const items = (round.retro?.items ?? []).flatMap(({ category, text, refs = [] }) => {
    const rule = category === "rule";
    const parts = [[rule ? "wait" : "dim", `[${category}] `], [rule ? "wait" : "text", clean(text)], ...(refs.length ? [[rule ? "wait" : "dim", ` ${refs.join(" ")}`]] : [])];
    return lines(parts, inner, "text", 0, widthOf([["text", `[${category}] `]]));
  });
  const used = [round.rules?.length && `active ${round.rules.join(" ")}`, round.skills?.length && `skills ${round.skills.join(" ")}`, round.proposals?.length && `proposed ${round.proposals.join(" ")}`].filter(Boolean);
  const rows = [
    { parts: [named(["bold", roundName(round)])], right: [giving(["dim", ` ${new Date(round.end).toLocaleString("sv-SE").slice(5, 16)}`], 1)] },
    ...(facts.length ? phrases("", facts, inner) : []),
    ...(items.length ? items : lines("no retro yet", inner, "dim")),
    ...(used.length ? lines(used.join(" · "), inner, "dim") : []),
  ];
  return frame(rows, "on", "card", toggle);
}

// --- the sub-tabs ---

// The row of sub-tabs and the line below it, which marks the chosen one. Narrow, the others keep
// their icon and number, then the gaps shrink, then numbers above 9 become "9+".
export function evolveTabs(width, chosen, choose) {
  const counts = evolveCount();
  const parts = [["text", "  "]];
  SUBS.forEach((sub, index) => {
    const [icon, name] = subTabs()[sub];
    const count = counts[sub];
    const mine = sub === chosen;
    const pick = Object.assign(() => choose(sub), { sub });
    const style = mine ? "onCount" : count ? "text" : "dim";
    if (index) parts.push(giving(["text", "  "], 8, " "));
    parts.push(mine ? [style, `${icon} ${name} `, pick] : giving([style, `${icon} ${name} `, pick], 7, icon));
    parts.push(giving([sub === "pending" && count && !mine ? "wait" : style, String(count), pick], 9, count > 9 ? "9+" : String(count)));
  });
  const row = compact({ parts }, width);
  // The line below: the same columns, ━ under the chosen sub-tab, and as clickable.
  const under = row.parts.map(([style, text, pick]) => {
    const size = widthOf([[style, text]]);
    if (!pick) return ["rule", "─".repeat(size)];
    return pick.sub === chosen ? ["on", "━".repeat(size), pick] : ["rule", "─".repeat(size), pick];
  });
  under[0] = ["text", "  "];
  return [row, { parts: under, fill: "─", fillStyle: "rule" }];
}

const EMPTY = {
  pending: "Nothing to decide. Rule and skill proposals, and rules suggested for revoking, show up here.",
  active: "No active rules or skills. A proposal becomes active once you accept it in Pending.",
  retros: "No retros yet. The team lead writes one at the end of each round.",
  all: "No rules, skills or retros yet. Team leads write a retro after each round and may propose rules or skills; nothing applies until you accept it.",
};

// The cards of a sub-tab, each a list of rows, for the sidebar to scroll by; and the ids shown,
// for the row after a choice. With nothing to show, one card of text.
export function evolveCards(sub, width) {
  const { rules, pending, active, retros } = itemsNow();
  let cards = [];
  let shown = [];
  if (sub === "pending") {
    cards = pending.map((item) => (item.status === "proposed" ? (isSkill(item) ? skillProposal(item, width) : ruleProposal(item, rules, width)) : suggestionCard(item, width)));
    shown = pending.map(({ id }) => id);
  } else if (sub === "active") {
    if (!active.some(({ id }) => id === opened.active)) opened.active = "";
    cards = active.map((item) => (item.id === opened.active ? activeCard(item, width) : [activeRow(item, width)]));
    shown = active.map(({ id }) => id);
  } else {
    if (!retros.some(({ round }) => round === opened.retros)) opened.retros = "";
    cards = retros.map((round) => (round.round === opened.retros ? retroCard(round, width) : retroRows(round, width)));
  }
  if (!cards.length) {
    const text = pending.length + active.length + retros.length ? EMPTY[sub] : EMPTY.all;
    cards = [lines(text, noteWidth(width) - 2, "dim", 2)];
  }
  return { cards, shown };
}

// The row on the main page while something waits for the user; a click opens Pending.
export function evolveNotice(width, open) {
  const { pending, danger } = evolveCount();
  if (!pending) return [];
  const { urgent } = itemsNow();
  const harmful = urgent.filter(({ status: now }) => now === "harmful").length;
  const expired = urgent.length - harmful;
  const style = danger ? "bad" : "wait";
  const what = [harmful && `${harmful} harmful`, expired && `${expired} expired`].filter(Boolean).join(" · ");
  const row = {
    base: danger ? "dangerCard" : "alert",
    act: open,
    // Without colors, " !" stands for what is harmful once there is no room to say it.
    parts: [[style, ` ${ICONS.retro} ${pending} pending`], ...(what ? [giving([style, ` · ${what}`], 8, plain ? " !" : undefined)] : []), ["text", " "]],
    right: [button("primary", "Open")],
    rightAct: open,
  };
  return [row]; // the next section puts an empty row below it
}

// The row of the settings that leads to Active.
export function evolveLink(width, open) {
  const { active } = evolveCount();
  // Narrow, "Rules N": the number stays, and a column before the button.
  return [{}, { act: open, parts: [["text", `  ${ICONS.retro} `], giving(["bold", "Rules & skills"], 3, "Rules"), ["dim", ` ${active}`]], right: [["text", " "], button("secondary", "Open")], rightAct: open }];
}
