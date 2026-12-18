// What the sidebar shows of the rules for teams (rules.mjs): cards for proposed rules, and for
// rules that agent-msg suggests to revoke, on the main page; and the section 规则 of the
// settings. Only the user decides, through "agent-msg rules", which refuses agents.
// The drawing helpers come from sidebar.mjs, which shows these rows; see docs/retro-design.md §7.
import { execFile } from "node:child_process";
import { readFileSync, unlinkSync, writeFileSync } from "node:fs";
import { file } from "./common.mjs";
import { clean, plain, wrapText } from "./markdown.mjs";
import { ICONS, button, cut, draw, frame, giving, noteWidth, own, withInput } from "./sidebar.mjs";
import { ROLE_NAMES, SUGGEST, loadRules, sameTarget } from "./rules.mjs";

// Marks of the buttons of a card: text, one column wide, so that they read without colors.
const MARKS = { accept: "✓", edit: "✎", reject: "✗" };
const LABEL = 5; // wrapped lines start below the text after a label such as "证据 "
const GUARD_NAMES = { duration: "耗时", messages: "消息数", rule_chars: "规则字数" };
const STATUS_STYLE = { harmful: "bad", ineffective: "wait", dormant: "dim", effective: "good", trial: "question" };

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

async function decide(rule, action) {
  busy = rule.id;
  tell(rule, "");
  draw();
  const problem = await withInput(["rules", action, rule.id], "");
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
async function editRule(rule) {
  const path = file(`rule-${rule.id}.txt`);
  writeFileSync(path, `${rule.text}\n`, { mode: 0o600 });
  const editor = process.env.VISUAL || process.env.EDITOR || "vi";
  const client = (await tmux(["display-message", "-p", "-t", own, "#{client_name}"]))?.trim();
  await tmux(["display-popup", ...(client ? ["-c", client] : []), "-E", "-w", "80%", "-h", "10", "-T", ` ${rule.id} `, `${editor} '${path.replaceAll("'", "'\\''")}'`]);
  let text = "";
  try {
    text = readFileSync(path, "utf8").replace(/\s+/g, " ").trim();
    unlinkSync(path);
  } catch {}
  if (!text || text === rule.text) return;
  const problem = await withInput(["rules", "edit", rule.id], text);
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
  const style = rule.status === "harmful" ? "bad" : "wait";
  const word = { harmful: "有害", ineffective: "无效", dormant: "休眠" }[rule.status];
  const act = (action) => () => (busy ? undefined : decide(rule, action));
  const rows = [
    { parts: [["text", `${ICONS.retro} `], [style, "建议撤销"], giving(["dim", ` · ${word}`], 8)], right: [[style, ` ${rule.status}`]] },
    { parts: [["bold", rule.id], ["text", ` · ${roleNames(rule.roles)}`]] },
    ...wrapText(clean(rule.text), inner - 2).map((text) => ({ parts: [["text", `  ${text}`]] })),
    ...wrapText(`证据 ${rule.evidence ?? ""}`, inner - 2, LABEL).map((text) => ({ parts: [["dim", `  ${text}`]] })),
    ...statusRows(rule, inner),
    busy === rule.id ? textRow("正在处理…", inner, "dim") : { parts: [button("secondary", "Keep", { act: act("keep") })], right: [button("danger", "! Revoke")], rightAct: act("revoke") },
  ];
  return frame(rows, style, rule.status === "harmful" ? "dangerCard" : "card");
}

// For the main page, beside the proposals for teams.
export function retroCards(width) {
  const rules = rulesNow();
  const proposed = rules.filter(({ status: now }) => now === "proposed");
  const suggested = rules.filter(({ status: now, kept }) => SUGGEST.includes(now) && !kept);
  return [...proposed.flatMap((rule) => proposalCard(rule, rules, width)), ...suggested.flatMap((rule) => suggestionCard(rule, width)), ...leftOver([...proposed, ...suggested].map(({ id }) => id), width)];
}

// The section 规则 at the end of the settings: one row for each rule in force; a click opens it.
export function ruleRows(width) {
  const rules = rulesNow().filter(({ status }) => !["proposed", "rejected", "revoked"].includes(status));
  const rows = [{}, { parts: [["text", `  ${ICONS.retro} `], ["bold", "规则"], ["dim", ` ${rules.length}`]] }];
  if (!rules.length) rows.push(...wrapText("还没有生效的团队规则。组长复盘后提议，你批准后才生效", noteWidth(width) - 2).map((text) => ({ parts: [["dim", `  ${text}`]] })));
  for (const rule of rules) {
    const toggle = () => ((openRule = openRule === rule.id ? "" : rule.id), tell(rule, ""));
    rows.push({ parts: [["text", "  "], ["bold", rule.id], giving(["text", ` ${roleNames(rule.roles)}`], 3), ["text", " "], [STATUS_STYLE[rule.status] ?? "dim", rule.status], giving(["dim", ` ${rule.seen.length}/${rule.window}`], 1)], right: [["dim", ` ${rule.target} `]], act: toggle });
    if (openRule !== rule.id) continue;
    const inner = noteWidth(width) - 4;
    rows.push(
      ...wrapText(clean(rule.text), inner, 0).map((text) => ({ parts: [["text", `    ${text}`]], act: toggle })),
      ...wrapText(`依据 ${rule.source.round} ${rule.source.refs.join(" ")}`, inner, LABEL).map((text) => ({ parts: [["dim", `    ${text}`]] })),
      ...(rule.evidence ? wrapText(`证据 ${rule.evidence}`, inner, LABEL).map((text) => ({ parts: [["dim", `    ${text}`]] })) : []),
      ...statusRows(rule, width - 2),
      { parts: [["text", "    "]], right: [button("danger", "! Revoke")], rightAct: () => (busy ? undefined : decide(rule, "revoke").then(() => (openRule = ""))) },
    );
  }
  return [...rows, ...leftOver(openRule ? [openRule] : [], width)];
}
