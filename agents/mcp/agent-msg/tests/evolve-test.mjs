// Data and screens for evolve.sh: rules, skills and retrospectives made up in its private state
// directory, the place of a text to click, and checks of what the sidebar shows.
//   node evolve-test.mjs seed <team id> <team name>   R1 and S1 proposed, R2 harmful, R3 R4 S2 active, two retros
//   node evolve-test.mjs propose <team id> <team name> <id>   one more proposed rule
//   node evolve-test.mjs many <team id> <team name>   more than a screen in each sub-tab: R10–R21 proposed, R30–R54 trial, retros #100–#124
//   node evolve-test.mjs status <id> <status>         set the status of a rule
//   node evolve-test.mjs check <id> <status>          wait until the rule or skill has the status
//   node evolve-test.mjs click <text> [after] < screen   "column;row" of the text, below the row with "after"
//   node evolve-test.mjs command < screen             the dangerous command of S1 is shown whole
//   node evolve-test.mjs manual                       AI Hub and AI中心 both count as the user's choices
import assert from "node:assert/strict";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { setTimeout as delay } from "node:timers/promises";

export const COMMAND = "git push example refs/heads/verify-entire-command-in-narrow-sidebar:refs/heads/verify-rendered-suffix";
const [, , phase, ...args] = process.argv;
const state = process.env.AGENT_MSG_STATE_DIR;
const read = (name) => JSON.parse(readFileSync(`${state}/${name}`, "utf8"));
const now = Date.now();

function rule(id, status, text, source, extra = {}) {
  return {
    id, status, text, roles: ["tester"], source, target: "stuck", guards: ["duration", "messages", "rule_chars"],
    window: 3, history: [], seen: [], rounds: [], proposed: now - 3600000, added: status === "proposed" ? null : now - 3600000, ...extra,
  };
}

if (phase === "seed") {
  const [team, name] = args;
  const { saveRules } = await import("../rules.mjs");
  const { saveSkills, dangers } = await import("../skills.mjs");
  const { saveRound } = await import("../retro.mjs");
  const source = { round: `${team}-42`, team, name, refs: ["#42", "E12"] };
  saveRules({ next: 5, rules: [
    rule("R1", "proposed", "派活给 Codex 成员前先确认它的面板高至少 20 行，否则先调整布局再派", source),
    rule("R2", "harmful", "每次提交前都跑完整的 test.sh", source, { verdict: "harmful", evidence: "3 轮里耗时从 12.1 分升到 31.4 分" }),
    rule("R3", "trial", "接到追加需求时先回复预计影响再动手", source, { seen: ["one"] }),
    rule("R4", "effective", "回复里引用提交号", source, { roles: ["all"] }),
  ] });
  const skill = {
    roles: ["tester"], source, description: "核对消息投递记录", selfcheck: "test -d /tmp", window: 3, history: [], seen: [], rounds: [],
    sigs: [], used: [], guards: [], proposed: now, added: now,
  };
  const steps = [{ text: "提交分支", run: COMMAND }, { text: "检查文件", run: "test -e /tmp/check-123" }];
  saveSkills({ next: 3, skills: [
    { ...skill, id: "S1", name: "verify", status: "proposed", added: null, steps, dangers: [{ step: 1, what: dangers(COMMAND) }], similar: [] },
    { ...skill, id: "S2", name: "check-panes", status: "trial", steps: steps.slice(1), dangers: [], similar: [] },
  ] });
  const facts = (values) => Object.fromEntries(Object.entries(values).map(([key, value]) => [key, { value, refs: [] }]));
  saveRound({
    team, round: `${team}-42`, question: 42, name, start: now - 1500000, end: now - 60000, rules: ["R3", "R4"], proposals: ["R1"],
    facts: facts({ duration: 24, messages: 5, stuck: 1, stuck_max: 0, failed: 0, prompts: 0, prompt_max: 0, reminded: 1, manual: 0, blocked: 0, rule_chars: 30, skill_chars: 0 }),
    retro: { text: "", time: now - 30000, items: [
      { category: "stuck", text: "查根因时我自己多绕了一圈，没先看 daemon 日志", refs: ["#42", "E12"] },
      { category: "other", text: "26 列截图一次通过", refs: ["#42"] },
    ] },
  });
  saveRound({
    team, round: `${team}-40`, question: 40, name, start: now - 90000000, end: now - 86400000, rules: [], proposals: [],
    facts: facts({ duration: 10, messages: 2 }), retro: null,
  });
}

if (phase === "propose") {
  const [team, name, id] = args;
  const { loadRules, saveRules } = await import("../rules.mjs");
  const data = loadRules();
  data.rules.push(rule(id, "proposed", "开始前先核对消息投递记录", { round: `${team}-42`, team, name, refs: ["#42"] }));
  data.next = Number(id.slice(1)) + 1;
  saveRules(data);
}

if (phase === "many") {
  const [team, name] = args;
  const { saveRules } = await import("../rules.mjs");
  const { saveRound } = await import("../retro.mjs");
  const source = { round: `${team}-100`, team, name, refs: ["#100"] };
  const range = (from, to) => Array.from({ length: to - from + 1 }, (_, index) => from + index);
  saveRules({ next: 55, rules: [
    ...range(10, 21).map((n) => rule(`R${n}`, "proposed", `第 ${n} 条提议：派活前先核对成员的目录和分支`, source)),
    ...range(30, 54).map((n) => rule(`R${n}`, "trial", `第 ${n} 条规则：回复里引用提交号`, source)),
  ] });
  const facts = (values) => Object.fromEntries(Object.entries(values).map(([key, value]) => [key, { value, refs: [] }]));
  for (const n of range(100, 124)) {
    saveRound({
      team, round: `${team}-${n}`, question: n, name, start: now - (200 - n) * 3600000, end: now - (200 - n) * 3600000 + 600000, rules: [], proposals: [],
      facts: facts({ duration: 10, messages: 2 }), retro: null,
    });
  }
}

if (phase === "status") {
  const [id, status] = args;
  const { loadRules, saveRules } = await import("../rules.mjs");
  const data = loadRules();
  data.rules.find((item) => item.id === id).status = status;
  saveRules(data);
}

if (phase === "check") {
  const [id, status] = args;
  const find = () => [...(read("rules.json").rules ?? []), ...(read("skills.json").skills ?? [])].find((item) => item.id === id);
  for (let i = 0; i < 100 && find()?.status !== status; i++) await delay(100);
  assert.equal(find()?.status, status, `${id}: ${JSON.stringify(find())}`);
}

if (phase === "click") {
  const { widthOf } = await import("../markdown.mjs");
  const [text, after] = args;
  const rows = readFileSync(0, "utf8").split("\n");
  const from = after ? rows.findIndex((row) => row.includes(after)) : 0;
  const y = from < 0 ? -1 : rows.findIndex((row, index) => index >= from && row.includes(text));
  if (y < 0) process.exit(1);
  console.log(`${widthOf([["text", rows[y].slice(0, rows[y].indexOf(text))]]) + 1};${y + 1}`);
}

if (phase === "command") {
  // The command is ASCII without breaks inside its long words: joined without frames and
  // spaces, the screen has it whole, and the row it starts on is marked with "!".
  const view = readFileSync(0, "utf8");
  assert(view.replace(/[│\s]/gu, "").includes(COMMAND.replace(/\s/g, "")), `the command is cut:\n${view}`);
  assert(view.split("\n").some((row) => /!\s*git push/.test(row)), `no ! on the command:\n${view}`);
}

if (phase === "manual") {
  // A round of a team with three notices of the program: the old sender, the new one, and one
  // about a confirmation box, which is not the user's.
  const { workOut } = await import("../retro.mjs");
  mkdirSync(state, { recursive: true });
  const time = new Date(now - 1000).toISOString();
  const entry = (id, from, body) => JSON.stringify({ id, type: "notice", from, to: "演示:架构", time, status: "delivered", body });
  writeFileSync(`${state}/history.jsonl`, [
    entry(1, "AI中心", "用户批准了申请"),
    entry(2, "AI Hub", "用户暂停了团队"),
    entry(3, "AI Hub", "测试 停在一个确认框上"),
  ].join("\n") + "\n");
  const { facts } = workOut({ team: "demo", name: "演示", start: now - 60000 }, now);
  assert.equal(facts.manual.value, 2, `manual: ${JSON.stringify(facts.manual)}`);
}
