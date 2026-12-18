// What the sidebar shows of the rules and skills for teams (rules.mjs, skills.mjs): cards for
// proposed ones, and for those that agent-msg suggests to revoke, on the main page; and the
// section 规则和技能 of the settings. Only the user decides, through "agent-msg rules" and
// "agent-msg skills", which refuse agents.
// The drawing helpers come from sidebar.mjs, which shows these rows; see docs/retro-design.md §7.
import { execFile } from "node:child_process";
import { readFileSync, unlinkSync, writeFileSync } from "node:fs";
import { file } from "./common.mjs";
import { clean, plain, wrap, wrapText } from "./markdown.mjs";
import { ICONS, button, cut, draw, frame, giving, noteWidth, own, withInput } from "./sidebar.mjs";
import { ROLE_NAMES, SUGGEST, loadRules, sameTarget } from "./rules.mjs";
import { SKILL_IN_FORCE, SKILL_SUGGEST, loadSkills } from "./skills.mjs";

// Marks of the buttons of a card: text, one column wide, so that they read without colors.
const MARKS = { accept: "✓", edit: "✎", reject: "✗" };
const LABEL = 5; // wrapped lines start below the text after a label such as "证据 "
const GUARD_NAMES = { duration: "耗时", messages: "消息数", rule_chars: "规则字数", skill_chars: "技能字数" };
const STATUS_STYLE = { harmful: "bad", expired: "bad", ineffective: "wait", dormant: "dim", effective: "good", trial: "question" };

let status = { id: "", text: "", ok: true }; // what happened to the last choice, or why it failed
const STATUS_MS = 8000;
let busy = ""; // the rule whose choice runs now
let openRule = ""; // the rule that is open in the settings

const roleNames = (roles) => roles.map((role) => ROLE_NAMES[role] ?? role).join("、");
const rulesNow = () => {
  try {
    return loadRules().rules;
  } catch {
    return [];
  }
};
const skillsNow = () => {
  try {
    return loadSkills().skills;
  } catch {
    return [];
  }
};
const commandOf = (item) => (/^S\d+$/.test(item.id) ? "skills" : "rules");

async function decide(rule, action) {
  busy = rule.id;
  tell(rule, "");
  draw();
  const problem = await withInput([commandOf(rule), action, rule.id], "");
  const done = { accept: "已批准，之后新开的成员会看到它", reject: "已拒绝", revoke: "已撤销", keep: "已保留" }[action];
  busy = "";
  tell(rule, problem || done, !problem);
  draw();
}
function tell(rule, text, ok = true) {
  status = { id: rule.id, text: text && `${rule.id} ${text}`, ok, time: Date.now() };
}

const tmux = (args) => new Promise((resolve) => execFile("tmux", args, { timeout: 0 }, (error, stdout) => resolve(error ? null : String(stdout))));

// The text of a proposed rule in the user's editor, in a popup; it is checked again when saved.
// For a skill, its description, steps and self-check, as JSON.
async function editRule(rule) {
  const skill = commandOf(rule) === "skills";
  const path = file(`edit-${rule.id}.${skill ? "json" : "txt"}`);
  const { description, steps, selfcheck } = rule;
  writeFileSync(path, skill ? `${JSON.stringify({ description, steps, selfcheck }, null, 2)}\n` : `${rule.text}\n`, { mode: 0o600 });
  const editor = process.env.VISUAL || process.env.EDITOR || "vi";
  const client = (await tmux(["display-message", "-p", "-t", own, "#{client_name}"]))?.trim();
  await tmux(["display-popup", ...(client ? ["-c", client] : []), "-E", "-w", "80%", "-h", skill ? "80%" : "10", "-T", ` ${rule.id} `, `${editor} '${path.replaceAll("'", "'\\''")}'`]);
  let text = "";
  try {
    text = readFileSync(path, "utf8");
    unlinkSync(path);
  } catch {}
  if (!skill) text = text.replace(/\s+/g, " ").trim();
  if (!text.trim() || text === rule.text || (skill && text.trim() === JSON.stringify({ description, steps, selfcheck }, null, 2))) return;
  const problem = await withInput([commandOf(rule), "edit", rule.id], text);
  tell(rule, problem || "已修改", !problem);
  draw();
}

// A text line of a card, indented, cut to the width inside the frame.
const textRow = (text, inner, style = "text") => ({ parts: [[style, cut(`  ${text}`, inner)]] });
const statusRows = (rule, inner) => (status.id === rule.id && status.text ? wrapText(status.text, inner - 2).map((text) => ({ parts: [[status.ok ? "good" : "bad", `  ${text}`]] })) : []);
// The status of a rule whose card is gone, such as after Accept, for a few seconds.
const leftOver = (shown, width) => (status.text && !shown.includes(status.id) && Date.now() - status.time < STATUS_MS ? wrapText(status.text, width - 2).map((text) => ({ parts: [[status.ok ? "good" : "bad", ` ${text}`]] })) : []);

// A proposed rule: who it is for, the text, its source and its metrics, and the choice.
function proposalCard(rule, rules, width) {
  const inner = width - 4; // inside the frame
  const { source } = rule;
  const messages = source.refs.filter((ref) => !/^E\d+$/.test(ref)).join(" ");
  const events = source.refs.filter((ref) => /^E\d+$/.test(ref)).join(" ");
  const wide = inner >= 50;
  const guards = rule.guards.map((guard) => GUARD_NAMES[guard] ?? guard).join(" ");
  const choice = (action) => () => (busy ? undefined : action === "edit" ? editRule(rule) : decide(rule, action));
  const shown = (mark, label, kind, act) => {
    const part = button(kind, label, { act });
    part[1] = plain ? `[${mark} ${label}]` : ` ${mark} ${label} `;
    // Narrow, only the mark, last of all; see sidebar-design §4.7.
    return giving(part, 7, plain ? `[${mark}]` : ` ${mark} `);
  };
  const same = sameTarget(rules, rule);
  const body = wrapText(clean(rule.text), inner - 2);
  const rows = [
    { parts: [["text", `${ICONS.retro} `], ["wait", "复盘提议"], giving(["dim", ` · ${clean(source.name ?? "")}${source.round ? ` #${source.round.split("-").at(-1)}` : ""}`], 8)] },
    { parts: [["bold", rule.id], ["text", ` · ${roleNames(rule.roles)}`], giving(["dim", ` · trial ${rule.window} 轮`], 1)], right: [] },
    ...(wide ? [textRow(clean(rule.text), inner)] : body.map((text) => ({ parts: [["text", `  ${text}`]] }))),
    ...(wide
      ? [{ parts: [["dim", cut(`  依据 ${source.refs.join(" ")}  目标 ${rule.target}  不变差 ${guards}`, inner)]] }]
      : [
          { parts: [["dim", "  依据"], ...(messages ? [["dim", ` ${messages}`]] : []), ...(events ? [giving(["dim", ` ${events}`], 2, messages ? undefined : " E…")] : [])] },
          textRow(`目标 ${rule.target}  不变差 ${guards}`, inner, "dim"),
        ]),
    ...(same.length ? [textRow(`与 ${same.map(({ id }) => id).join(" ")} 相同目标，考虑合并`, inner, "wait")] : []),
    ...(rule.replaces ? [textRow(`批准后顶替 ${rule.replaces}`, inner, "wait")] : []),
    ...statusRows(rule, inner),
    busy === rule.id
      ? textRow("正在处理…", inner, "dim")
      : { parts: [shown(MARKS.reject, "Reject", "secondary", choice("reject")), ["text", " "], shown(MARKS.edit, "Edit", "secondary", choice("edit"))], right: [shown(MARKS.accept, "Accept", "primary")], rightAct: choice("accept") },
  ];
  return frame(rows, "wait", "card");
}

// A rule that does not help, or that has not met its situation for long: revoke or keep it.
function suggestionCard(rule, width) {
  const inner = width - 4;
  const style = ["harmful", "expired"].includes(rule.status) ? "bad" : "wait";
  const word = { harmful: "有害", ineffective: "无效", dormant: "休眠", expired: "需要重新批准" }[rule.status];
  const act = (action) => () => (busy ? undefined : decide(rule, action));
  const rows = [
    { parts: [["text", `${ICONS.retro} `], [style, rule.status === "expired" ? "技能过期" : "建议撤销"], giving(["dim", ` · ${word}`], 8)], right: [[style, ` ${rule.status}`]] },
    { parts: [["bold", rule.id], ...(rule.name ? [["text", ` ${rule.name}`]] : []), ["text", ` · ${roleNames(rule.roles)}`]] },
    ...wrapText(clean(rule.text ?? rule.description), inner - 2).map((text) => ({ parts: [["text", `  ${text}`]] })),
    ...wrapText(`证据 ${rule.evidence ?? ""}`, inner - 2, LABEL).map((text) => ({ parts: [["dim", `  ${text}`]] })),
    ...statusRows(rule, inner),
    busy === rule.id
      ? textRow("正在处理…", inner, "dim")
      : rule.status === "expired"
        ? { parts: [button("danger", "! Revoke", { act: act("revoke") })], right: [button("primary", `${MARKS.accept} Accept`)], rightAct: act("accept") }
        : { parts: [button("secondary", "Keep", { act: act("keep") })], right: [button("danger", "! Revoke")], rightAct: act("revoke") },
  ];
  return frame(rows, style, rule.status === "harmful" ? "dangerCard" : "card");
}

// A proposed skill: every command in full, the dangerous ones in red and marked with "!", steps
// that need the user's input, the self-check, its source and what it is like; and the choice.
function skillCard(skill, width) {
  const inner = width - 4;
  const choice = (action) => () => (busy ? undefined : action === "edit" ? editRule(skill) : decide(skill, action));
  const shown = (mark, label, kind, act) => {
    const part = button(kind, label, { act });
    part[1] = plain ? `[${mark} ${label}]` : ` ${mark} ${label} `;
    return giving(part, 7, plain ? `[${mark}]` : ` ${mark} `);
  };
  const steps = skill.steps.flatMap(({ text, run, user_input }, index) => {
    const danger = skill.dangers?.find(({ step }) => step === index + 1);
    const head = wrapText(`${index + 1}. ${clean(text)}`, inner - 2, 3).map((line) => ({ parts: [["text", `  ${line}`]] }));
    const input = user_input ? wrapText(`${ICONS.user} 需要用户在终端输入，成员不会尝试`, inner - 5).map((line) => ({ parts: [["wait", `     ${line}`]] })) : [];
    // A command is never cut: it takes as many rows as it needs.
    const mark = danger ? "! " : "  ";
    const lines = run ? run.split("\n").flatMap((line) => wrap(line, inner - 5)) : [];
    const command = lines.map((line, at) => ({ parts: [[danger ? "bad" : "code", `   ${at === 0 ? mark : "  "}${line}`]] }));
    const why = danger ? wrapText(`! ${danger.what.join("、")}`, inner - 5).map((line) => ({ parts: [["bad", `     ${line}`]] })) : [];
    return [...head, ...input, ...command, ...why];
  });
  const hints = [
    skill.extends && `扩展 ${skill.extends}`,
    skill.similar?.length && `与 ${skill.similar.join(" ")} 很像，考虑扩展`,
    skill.replaces && `批准后顶替 ${skill.replaces}`,
  ].filter(Boolean);
  const rows = [
    { parts: [["text", `${ICONS.retro} `], ["wait", "技能提议"], giving(["dim", ` · ${clean(skill.source.name ?? "")} #${skill.source.round.split("-").at(-1)}`], 8)] },
    { parts: [["bold", skill.id], ["text", ` ${skill.name}`], giving(["text", ` · ${roleNames(skill.roles)}`], 3)] },
    ...wrapText(clean(skill.description), inner - 2).map((text) => ({ parts: [["text", `  ${text}`]] })),
    ...steps,
    ...(skill.selfcheck ? wrapText(`自检 ${skill.selfcheck}`, inner - 2, LABEL).map((text) => ({ parts: [["dim", `  ${text}`]] })) : []),
    ...wrapText(`依据 ${skill.source.refs.join(" ")}`, inner - 2, LABEL).map((text) => ({ parts: [["dim", `  ${text}`]] })),
    ...hints.flatMap((hint) => wrapText(hint, inner - 2).map((text) => ({ parts: [["wait", `  ${text}`]] }))),
    ...statusRows(skill, inner),
    busy === skill.id
      ? textRow("正在处理…", inner, "dim")
      : { parts: [shown(MARKS.reject, "Reject", "secondary", choice("reject")), ["text", " "], shown(MARKS.edit, "Edit", "secondary", choice("edit"))], right: [shown(MARKS.accept, "Accept", "primary")], rightAct: choice("accept") },
  ];
  return frame(rows, skill.dangers?.length ? "bad" : "wait", "card");
}

// For the main page, beside the proposals for teams.
export function retroCards(width) {
  const rules = rulesNow();
  const skills = skillsNow();
  const proposed = rules.filter(({ status: now }) => now === "proposed");
  const skillProposals = skills.filter(({ status: now }) => now === "proposed");
  const suggested = [...rules.filter(({ status: now, kept }) => SUGGEST.includes(now) && !kept), ...skills.filter(({ status: now, kept }) => SKILL_SUGGEST.includes(now) && (!kept || now === "expired"))];
  return [
    ...proposed.flatMap((rule) => proposalCard(rule, rules, width)),
    ...skillProposals.flatMap((skill) => skillCard(skill, width)),
    ...suggested.flatMap((item) => suggestionCard(item, width)),
    ...leftOver([...proposed, ...skillProposals, ...suggested].map(({ id }) => id), width),
  ];
}

// The section 规则 at the end of the settings: one row for each rule in force; a click opens it.
export function ruleRows(width) {
  const skills = skillsNow().filter(({ status }) => [...SKILL_IN_FORCE, "expired"].includes(status));
  const rules = [...rulesNow().filter(({ status }) => !["proposed", "rejected", "revoked"].includes(status)), ...skills];
  const rows = [{}, { parts: [["text", `  ${ICONS.retro} `], ["bold", "规则和技能"], ["dim", ` ${rules.length}`]] }];
  if (!rules.length) rows.push(...wrapText("还没有生效的团队规则和技能。组长复盘后提议，你批准后才生效", noteWidth(width) - 2).map((text) => ({ parts: [["dim", `  ${text}`]] })));
  for (const rule of rules) {
    const toggle = () => ((openRule = openRule === rule.id ? "" : rule.id), tell(rule, ""));
    rows.push({ parts: [["text", "  "], ["bold", rule.id], giving(["text", ` ${roleNames(rule.roles)}`], 3), ["text", " "], [STATUS_STYLE[rule.status] ?? "dim", rule.status], giving(["dim", ` ${rule.seen.length}/${rule.window}`], 1)], right: [["dim", ` ${rule.name ?? rule.target} `]], act: toggle });
    if (openRule !== rule.id) continue;
    const inner = noteWidth(width) - 4;
    rows.push(
      ...wrapText(clean(rule.text ?? rule.description), inner, 0).map((text) => ({ parts: [["text", `    ${text}`]], act: toggle })),
      ...wrapText(`依据 ${rule.source.round} ${rule.source.refs.join(" ")}`, inner, LABEL).map((text) => ({ parts: [["dim", `    ${text}`]] })),
      ...(rule.evidence ? wrapText(`证据 ${rule.evidence}`, inner, LABEL).map((text) => ({ parts: [["dim", `    ${text}`]] })) : []),
      ...statusRows(rule, width - 2),
      { parts: [["text", "    "]], right: [button("danger", "! Revoke")], rightAct: () => (busy ? undefined : decide(rule, "revoke").then(() => (openRule = ""))) },
    );
  }
  return [...rows, ...leftOver(openRule ? [openRule] : [], width)];
}
