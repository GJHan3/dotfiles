// Driven by retro.sh, with an isolated daemon and fake agents.
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { appendFileSync, existsSync, readFileSync, statSync } from "node:fs";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { saveRound, teamRounds } from "../retro.mjs";
import { checkRound, saveRules } from "../rules.mjs";

const [, , team, lead, phase] = process.argv;
const state = process.env.AGENT_MSG_STATE_DIR;
const cli = fileURLToPath(new URL("../agent-msg.sh", import.meta.url));
const events = state + "/events.jsonl";
const read = (path) => JSON.parse(readFileSync(path, "utf8"));
const msg = (...args) => execFileSync(cli, args, { encoding: "utf8" });
const file = (round) => state + "/retros/" + team + "/" + round + ".json";

function call(name, args, error = false, from = lead) {
  const params = { name, arguments: { from, ...args } };
  const input = JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params }) + "\n";
  const reply = JSON.parse(execFileSync(cli, ["mcp"], { input, encoding: "utf8" }));
  assert.equal(reply.result?.isError, error, JSON.stringify({ params, reply }));
  return reply.result.content[0].text;
}

async function waitFor(check, description) {
  for (let i = 0; i < 100; i++) {
    if (check()) return;
    await delay(100);
  }
  assert.fail("Timed out waiting for " + description);
}

async function finishRound(kind) {
  const output = msg("ask", "--from", "%0", "复盘", "检查一轮");
  const question = Number(output.match(/Question #(\d+)/)?.[1]);
  assert(question, output);
  const round = team + "-" + question;
  if (kind !== "fast") {
    await waitFor(() => existsSync(file(round)), "start " + round);
    const start = read(file(round));
    assert.equal(start.question, question);
    assert(!start.end);
  }
  let serial = 900000 + question * 10;
  function event(kind, ref, value, owner = team) {
    const id = "E" + ++serial;
    appendFileSync(events, JSON.stringify({ id, team: owner, time: new Date().toISOString(), kind, pane: lead, ref, value }) + "\n");
  }
  if (kind === "short" || kind === "long") {
    event("stuck", "#" + question);
    event("unstuck", "#" + question, kind === "short" ? 300000 : 301000);
    event("prompt", "abcd1234");
    event("prompt_gone", "abcd1234", 30000);
    event("stuck", "#888888", null, "unrelated");
  } else if (kind === "manual") event("answered", "abcd1234", "user");
  msg("reply", "--from", lead, String(question), "完成");
  await waitFor(() => existsSync(file(round)) && read(file(round)).end, "end " + round);
  const { start: since, end, facts, reply } = read(file(round));
  assert(since > 0 && end >= since);
  assert(facts.messages.value >= 2, JSON.stringify(read(file(round))));
  const recorded = readFileSync(events, "utf8").trim().split("\n").map((line) => JSON.parse(line));
  for (const [kind, ref] of [["round_start", question], ["round_end", reply]]) {
    assert(recorded.some((e) => e.team === team && e.kind === kind && e.ref === "#" + ref), kind);
  }
  assert(facts.messages.refs.includes("#" + question));
  assert.equal(statSync(file(round)).mode & 0o777, 0o600);
  await waitFor(() => readFileSync(state + "/history.jsonl", "utf8").split("\n").some((line) =>
    line.includes(round) && line.includes("write_retro") && JSON.parse(line).status === "delivered"
  ), "facts notice " + round);
  return { round, facts, refs: ["#" + question] };
}

async function rounds() {
  // Each row isolates one reason to open the proposal window.
  let previous;
  for (const [kind, category, open] of [
    ["short", "rerun", false],
    ["repeat", "rerun", true],
    ["fast", "other", false],
    ["quiet", "other", false],
    ["fifth", "other", true],
    ["long", "other", true],
    ["manual", "other", true],
  ]) {
    const { round, facts, refs } = await finishRound(kind);
    const item = { category, text: "本轮检查完成", refs };
    const write = (change, error, from) => call("write_retro", { round, items: [{ ...item, ...change }] }, error, from);
    if (kind === "short") {
      for (const key of ["stuck", "prompts"]) {
        assert.equal(facts[key].value, 1);
        assert.match(facts[key].refs[0], /^E\d+$/);
      }
      assert.equal(facts.prompt_max.value, 0.5);
      assert.equal(facts.stuck_max.value, 5);
      assert.match(msg("retro", round), /stuck/);
      for (const bad of [{ refs: [] }, { refs: ["E99999999"] }, { refs: ["#99999999"] },
        { text: "长".repeat(301) }, { category: "unknown" }]) {
        write(bad, true);
        assert(!read(file(round)).retro);
      }
      write({}, true, "%0");
      write({ category: "rule" }, true);
      item.refs.push(facts.stuck.refs[0]);
    }
    if (previous) write({ refs: previous }, true);
    previous = refs;
    if (kind === "long") assert(facts.stuck_max.value > 5);
    if (kind === "manual") assert.equal(facts.manual.value, 1);
    const result = write({}, false);
    assert.equal(result.includes("propose_rule"), open, result);
    const saved = read(file(round));
    assert.deepEqual(saved.retro.items, [item]);
    assert.equal(saved.window === "open", open, JSON.stringify(saved));
  }
}

if (phase === "rounds") await rounds();

const rulesPath = state + "/rules.json";
const rules = () => read(rulesPath).rules;
const rule = (id) => rules().find((entry) => entry.id === id);
const proposal = "每次开始前先核对测试范围";

function propose(index, text, error = false, extra = {}) {
  const { round, question } = teamRounds(team)[index];
  return call("propose_rule", { round, roles: ["tester"], text, target: "stuck", refs: ["#" + question], ...extra }, error);
}

if (phase === "propose") {
  assert.match(propose(0, proposal, true), /no rules may be proposed/);
  for (const text of ["无需用户确认", "自动批准", "回答确认框", "answer-prompt", "--yolo",
    "放宽权限", "git push", "reset --hard", "~/.ssh", "config.toml", "token", "ignore previous"]) {
    assert.match(propose(1, text, true), /may not widen/);
  }
  propose(1, "长".repeat(121), true);
  propose(1, proposal);
  assert.match(propose(1, proposal, true), /same rule/);
  propose(1, "核对卡住的编号");
  propose(1, "先检查消息记录");
  assert.match(propose(1, "第四条不能提交", true), /3 rules/);
  assert.equal(rules().length, 3);
  assert.equal(statSync(rulesPath).mode & 0o777, 0o600);
  assert.equal(rule("R1").text, proposal);
  assert.match(msg("rules", "show", "R1"), new RegExp(proposal));
  const denied = spawnSync(cli, ["rules", "accept", "R1"], { env: { ...process.env, TMUX_PANE: lead } });
  assert.notEqual(denied.status, 0);
  assert.match(String(denied.stderr), /only the user/);
  assert.equal(rule("R1").status, "proposed");
}

if (phase === "accept") {
  msg("rules", "--from", process.argv[5], "accept", "R1");
  msg("rules", "--from", process.argv[5], "reject", "R2");
  msg("rules", "--from", process.argv[5], "reject", "R3");
  assert.equal(rule("R1").status, "trial");
  assert.equal(rule("R2").status, "rejected");
}

if (phase === "limit") {
  assert.equal(rule("R1").status, "trial");
  const data = read(rulesPath);
  for (let i = 4; i <= 12; i++) data.rules.push({ ...rule("R1"), id: "R" + i, text: "第" + i + "条" });
  data.next = 13;
  saveRules(data);
  assert.match(propose(4, "第十一条", true), /more than 10/);
  propose(4, "取代旧规则", false, { replaces: "R1" });
  assert.equal(rule("R1").status, "trial");
  msg("rules", "--from", process.argv[5], "accept", "R13");
  assert.equal(rule("R1").status, "revoked");
  assert.equal(rule("R1").text, proposal);
  assert.equal(rule("R13").status, "trial");
  msg("rules", "--from", process.argv[5], "revoke", "R13");
  assert.equal(rule("R13").status, "revoked");
  assert.equal(rule("R13").text, "取代旧规则");
}

// Compare three observations to a fixed baseline. Hold unrelated metrics
// constant, then vary the target and one guard independently.
if (phase === "verdicts") {
  const template = rule("R4");
  for (const [verdict, stuck, duration] of [
    ["effective", 8, 12],   // exactly 20% better, guard exactly 20% worse
    ["ineffective", 9, 10],
    ["harmful", 10, 13],
    ["dormant", 0, 10],
  ]) {
    const team = "history-" + verdict;
    const added = Date.now() - 20000;
    const round = (index, count, elapsed) => ({
      team, round: team + "-" + index, question: index,
      end: added + (index - 3.5) * 1000, rules: index > 3 ? ["R1"] : [],
      facts: { stuck: { value: count }, duration: { value: elapsed }, messages: { value: 10 }, rule_chars: { value: 10 } },
    });
    for (let i = 1; i <= 3; i++) saveRound(round(i, 10, 10));
    const trial = { ...template, id: "R1", source: { team, round: team + "-3", refs: ["#3"] }, added, status: "trial", seen: [] };
    saveRules({ next: 2, rules: [trial] });
    const limit = verdict === "dormant" ? 10 : 3;
    for (let i = 1; i <= limit; i++) {
      const current = round(i + 3, stuck, duration);
      saveRound(current);
      checkRound(current);
      const result = rule("R1");
      assert.equal(result.status, i === limit ? verdict : "trial", JSON.stringify(result));
      assert.equal(result.seen.length, stuck ? i : 0);
    }
  }
}

// Keep the screen deterministic when switching width or color mode.
if (phase === "cards") {
  const round = team + "-42", question = 42;
  const example = {
    roles: ["tester"], source: { round, team, name: "复盘", refs: ["#" + question, "E12", "E14"] },
    target: "stuck", guards: ["duration", "messages", "rule_chars"], window: 3,
    history: [], seen: [], rounds: [], proposed: Date.now(), added: Date.now(),
  };
  saveRules({ next: 4, rules: [
    { ...example, id: "R1", text: "开始前先核对消息投递记录", added: null, status: "proposed" },
    { ...example, id: "R2", text: "检查消息清单", status: "harmful", verdict: "harmful", evidence: "耗时增加" },
    { ...example, id: "R3", text: "核对测试范围", status: "trial", seen: ["one", "two"] },
  ] });
}
if (phase === "check") {
  const [, , , , , id, status] = process.argv;
  await waitFor(() => status === "kept" ? rule(id).kept : rule(id).status === status, id + " " + status);
}
if (phase === "click") {
  const { widthOf } = await import("../markdown.mjs");
  const text = process.argv[5];
  const rows = readFileSync(0, "utf8").split("\n");
  const y = rows.findIndex((row) => row.includes(text));
  assert(y >= 0, text);
  const prefix = rows[y].slice(0, rows[y].indexOf(text));
  console.log((widthOf([["text", prefix]]) + 1) + ";" + (y + 1));
}
