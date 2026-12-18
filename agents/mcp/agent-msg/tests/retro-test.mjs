// Driven by retro.sh, with an isolated daemon and fake agents.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { appendFileSync, existsSync, readFileSync, statSync } from "node:fs";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";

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
