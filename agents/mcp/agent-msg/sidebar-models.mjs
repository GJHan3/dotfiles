// What the sidebar shows of the models of team members (models.mjs): the section 🤖 Models of the
// settings, where the user sets them by role, and the model of each member on a proposal and on the
// restore page, where a change counts for this time only. The drawing helpers come from
// sidebar.mjs, which shows these rows, as for retro-view.mjs. See docs/agent-models-design.md.
import { mkdirSync, renameSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
import { readSettings, settingsFile } from "./common.mjs";
import { expert } from "./experts.mjs";
import { clean, plain, wrapText } from "./markdown.mjs";
import { ROLE_KEYS, catalog, checkModel, modelFor, modelLabel, refreshCodexCatalog, roleKey, savedModels } from "./models.mjs";
import { ICONS, button, cut, draw, giving, noteWidth, withInput } from "./sidebar.mjs";

const ROLE_LABELS = { architect: ["Architect", "Arch"], developer: ["Dev", "Dev"], tester: ["Test", "Test"], reviewer: ["Review", "Review"], designer: ["Design", "Design"], lead: ["Lead", "Lead"], other: ["Other", "Other"] };
const TYPE_NAMES = { claude: "Claude", codex: "Codex" };
const TYPE_LETTERS = { claude: "C", codex: "X" };
// The type a role usually has, as roles.mjs gives it: the architect and developers run Claude.
const usualType = (key) => (key === "architect" || key === "developer" ? "claude" : "codex");
const SHORT_EFFORT = { none: "no", minimal: "mn", low: "lo", medium: "md", high: "hi", xhigh: "xh", max: "mx", ultra: "ul" };
const shortModel = (model) => model.replace(/^gpt-/, "");
const price = (tier) => (tier ? "$".repeat(tier) : "?");
// Text on the right of a row ends where the buttons of other rows end: before their padding, or
// on the "]" that stands for it without colors.
const edge = (text) => (plain ? ` ${text}` : ` ${text} `);

// A model and effort as a short label: wide "6.2-sol·low", narrow "6.2-sol·lo".
function label({ model = "", effort = "" } = {}, narrow) {
  if (!model && !effort) return "Default";
  const name = model ? shortModel(model) : "Default";
  return effort ? `${name}·${narrow ? SHORT_EFFORT[effort] ?? effort : effort === "medium" ? "med" : effort}` : name;
}

let open; // { key, type } of the role that is open in the settings
let picking; // { at, name } of the member whose model is being chosen, at: "<proposal id>" or "restore:<team id>"
let status = ""; // what the last change did, or why it failed
let statusBad = false; // the last change failed
// What the user chose for single members, by "<at> <name>": the restore page reads its members
// again each time, so they cannot keep it themselves.
const chosenHere = new Map();
const onceOf = (member, at) => chosenHere.get(`${at} ${member.name}`);
let refreshed = false; // the list of Codex is checked once per sidebar, see refreshCodexCatalog

function refresh() {
  if (refreshed) return;
  refreshed = true;
  refreshCodexCatalog().then(() => draw(), () => {});
}

// The models of the settings, as a whole, with one role and type changed.
function save(key, type, chosen) {
  const models = JSON.parse(JSON.stringify(savedModels()));
  const pair = { model: chosen.model ?? "", effort: chosen.effort ?? "" };
  models[key] = { ...(models[key] ?? {}) };
  if (pair.model || pair.effort) models[key][type] = pair;
  else delete models[key][type];
  if (!Object.keys(models[key]).length) delete models[key];
  try {
    mkdirSync(dirname(settingsFile), { recursive: true });
    writeFileSync(`${settingsFile}.tmp`, JSON.stringify({ ...readSettings(), models }));
    renameSync(`${settingsFile}.tmp`, settingsFile);
    status = `Saved: ${ROLE_LABELS[key][0]} · ${TYPE_NAMES[type]} ${modelLabel(pair)}, for new members`;
    statusBad = false;
  } catch (error) {
    status = `Save failed: ${clean(error.message)}`;
    statusBad = true;
  }
}

// The rows to choose a model and an effort from: Default first, then the dearest first. "chosen" is
// what is chosen now, "choose" what a click does with { model, effort }.
function pickerRows(type, chosen, choose, width, key) {
  const list = catalog(type);
  const narrow = width < 34;
  const inner = noteWidth(width) - 2;
  const mark = (on) => (on ? "●" : "○");
  const rows = [
    { parts: [["text", "  "], [!chosen.model ? "on" : "text", `${mark(!chosen.model)} Default`]], act: () => choose({ model: "", effort: chosen.effort }) },
    ...list.map(({ id, tier, recommend }) => {
      const on = chosen.model === id;
      const recommended = key && recommend.includes(key);
      return {
        parts: [["text", "  "], [on ? "on" : "text", `${mark(on)} ${narrow ? shortModel(id) : id}`], ...(recommended ? [giving(["good", " rec"], 3, " ★")] : [])],
        right: [["dim", edge(price(tier))]],
        act: () => choose({ model: id, effort: chosen.effort }),
      };
    }),
  ];
  // A model that the user typed or an old setting has, which the list does not.
  if (chosen.model && !list.some(({ id }) => id === chosen.model)) rows.push({ parts: [["text", "  "], ["on", `● ${chosen.model}`]], right: [["bad", edge("?")]] });
  if (list.stale) rows.push(...wrapText("Codex 的清单没读到，用的是内置清单，可能过时", inner - 2).map((text) => ({ parts: [["dim", `    ${text}`]] })));
  const efforts = list.find(({ id }) => id === chosen.model)?.efforts ?? catalog(type).flatMap(({ efforts: own }) => own).filter((level, index, all) => all.indexOf(level) === index);
  // The efforts on a row of their own, short when the pane is not wide: "default" is the model's.
  const brief = width < 40;
  const effortParts = ["", ...efforts].flatMap((level) => {
    const on = (chosen.effort ?? "") === level;
    const name = level ? (brief ? SHORT_EFFORT[level] ?? level : level === "medium" ? "med" : level) : brief ? "def" : "default";
    return [["text", " "], [on ? "on" : "dim", on ? `[${name}]` : name, () => choose({ model: chosen.model, effort: level })]];
  });
  rows.push({ parts: [["text", "  "], ["dim", "Effort"]] }, { parts: [["text", " "], ...effortParts] });
  const checked = checkModel(type, chosen);
  if (!checked.ok) rows.push(...wrapText(`? ${checked.note}`, inner - 2).map((text) => ({ parts: [["bad", `    ${text}`]] })));
  return rows;
}

// The section 🤖 Models of the settings.
export function modelsSection(width) {
  refresh();
  const models = savedModels();
  const narrow = width < 34;
  const rows = [{}, { parts: [["text", `  ${ICONS.auto} `], ["bold", "Models"]] }];
  for (const key of ROLE_KEYS) {
    const type = usualType(key);
    const chosen = models[key]?.[type] ?? {};
    const toggle = () => {
      open = open?.key === key ? undefined : { key, type };
      status = "";
    };
    const [long, short] = ROLE_LABELS[key];
    const change = button("secondary", "Change");
    giving(change, 7, plain ? "[›]" : " › ");
    rows.push({
      parts: [["text", " "], giving(["text", `${(narrow ? short : long).padEnd(narrow ? 7 : 10)}`], 3, `${short.padEnd(7)}`), giving(["dim", `${TYPE_LETTERS[type]} `], 4), [chosen.model || chosen.effort ? "text" : "dim", label(chosen, narrow)]],
      right: [["text", " "], narrow ? [change[0], change.short] : change],
      act: toggle,
      rightAct: toggle,
    });
    if (open?.key !== key) continue;
    const shown = open.type;
    const now = models[key]?.[shown] ?? {};
    const other = shown === "claude" ? "codex" : "claude";
    rows.push(
      { parts: [["text", "  "], ["bold", `${long} · ${TYPE_NAMES[shown]}`]] },
      ...pickerRows(shown, { model: now.model ?? "", effort: now.effort ?? "" }, (chosen) => save(key, shown, chosen), width, key),
      { parts: [["text", "  "], ["dim", `${TYPE_NAMES[other]}: `], ["text", label(models[key]?.[other] ?? {}, narrow)]], right: [["text", " "], narrow ? [change[0], change.short] : change], act: () => (open = { key, type: other }), rightAct: () => (open = { key, type: other }) },
      { parts: [["text", "  "], button("primary", "Done")], act: () => (open = undefined) },
    );
  }
  const note = narrow ? "只影响新开的成员" : "只影响之后新开的成员；测试用便宜档省额度。专家文件里写了模型的优先。";
  rows.push(...wrapText(note, noteWidth(width) - 2).map((text) => ({ parts: [["dim", `  ${text}`]] })));
  if (status) rows.push(...wrapText(status, noteWidth(width) - 2).map((text) => ({ parts: [[statusBad ? "bad" : "good", `  ${text}`]] })));
  return rows;
}

// The model and effort that a member on a proposal or the restore page gets now, as team.mjs works
// it out: what the user chose for it here, the one it had (restore), its expert's, or the settings.
export function memberModel(member, at) {
  const type = member.type;
  const once = onceOf(member, at);
  const key = roleKey(member);
  if (!once && at.startsWith("restore:") && member.model !== undefined) {
    const before = { model: member.model ?? "", effort: member.effort ?? "" };
    if (checkModel(type, before).ok) return { ...before, source: "saved", note: "" };
    const now = modelFor({ key, type });
    return { ...now, note: `原来的 ${modelLabel(before)} 不能用，改用当前设置` };
  }
  const known = member.expert ? expert(String(member.expert)) : undefined;
  const chosen = modelFor({ key, type, expert: known && { type: known.type, model: known.model, effort: known.effort }, once });
  const checked = checkModel(type, chosen);
  return { ...chosen, note: checked.ok ? "" : checked.note };
}

// The model of a member, for its row on a proposal or the restore page: { cell, rows }. cell: the
// parts that go after its type, the model and a Model button that changes it for this time only;
// rows: what goes below, only when there is something to say or the user chooses. "at":
// "<proposal id>" or "restore:<team id>".
export function memberModelCell(member, width, at) {
  if (!(member.type in TYPE_NAMES)) return { cell: [], rows: [] };
  const narrow = width < 34;
  const shown = memberModel(member, at);
  const once = Boolean(onceOf(member, at));
  const here = picking?.at === at && picking.name === member.name;
  const toggle = () => (picking = here ? undefined : { at, name: member.name });
  const change = button("secondary", "Model", { act: toggle });
  giving(change, 6, plain ? "[›]" : " › ");
  const text = `${label(shown, true)}${once ? "*" : ""}${shown.note ? "?" : ""}`;
  // Narrow, the button goes to "›" first, then the model is cut, and goes before the titles of
  // the member do; a click on "›" still shows it.
  const short = shown.model || shown.effort ? cut(text, 8) : `Def${once ? "*" : ""}${shown.note ? "?" : ""}`;
  const model = Object.assign(giving([shown.note ? "bad" : once ? "wait" : "dim", text, toggle], 5, short), { then: [7, undefined] });
  const cell = [["text", " "], model, ["text", " "], change];
  const rows = [];
  const inner = noteWidth(width) - 4;
  if (member.modelProblem) rows.push(...wrapText(member.modelProblem, inner).map((line) => ({ parts: [["bad", line]] })));
  if (once) rows.push(...wrapText("只这一次，Settings 里的默认不变", inner).map((line) => ({ parts: [["dim", line]] })));
  if (shown.note) rows.push(...wrapText(`? ${shown.note}`, inner).map((line) => ({ parts: [["bad", line]] })));
  if (here) {
    const choose = (chosen) => onModelsClick({ at, member, chosen });
    rows.push({ parts: [["bold", `${member.name} · ${TYPE_NAMES[member.type]}`]] }, ...pickerRows(member.type, { model: shown.model ?? "", effort: shown.effort ?? "" }, choose, width - 2, roleKey(member)), { parts: [button("primary", "Done")], act: () => (picking = undefined) });
  }
  return { cell, rows };
}

// A model chosen for one member: kept on the member for what the sidebar shows and sends, and
// told to team.mjs, which keeps it until the proposal is settled or the team restored.
export function onModelsClick({ at, member, chosen }) {
  const pair = { model: chosen.model ?? "", effort: chosen.effort ?? "" };
  chosenHere.set(`${at} ${member.name}`, pair);
  Object.assign(member, pair, { modelOnce: true });
  delete member.modelProblem;
  withInput(["team", "model", at, member.name, pair.model, pair.effort], "").then((problem) => {
    if (problem) member.modelProblem = problem;
    draw();
  });
}

// What the sidebar sends with a member when it opens a team: the model chosen for this time.
export const modelPayload = (member, at) => {
  const once = onceOf(member, at);
  return once ? { ...once, modelOnce: true } : {};
};
