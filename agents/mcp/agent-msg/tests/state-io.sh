#!/usr/bin/env bash
# The shared writes of the state files (state-io.mjs), with processes at the same time: atomic
# writes, updates under a lock, old and held locks, and the files that several processes read,
# change and write: the settings, the rules and the plans. Node only, no tmux.
set -euo pipefail
PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/agent-state-io.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
export HOME="$TEST_DIR/home" XDG_CONFIG_HOME="$TEST_DIR/config" AGENT_MSG_STATE_DIR="$TEST_DIR/state"
mkdir -p "$HOME" "$AGENT_MSG_STATE_DIR" "$XDG_CONFIG_HOME/agent-msg"
fail() {
  echo "${0##*/} failed: $*" >&2
  exit 1
}

# worker.mjs <case> <program dir> <ready dir> <count>: waits until <count> workers are ready, so
# that they all write at the same time, then does its part of the case.
cat >"$TEST_DIR/worker.mjs" <<'JS'
import { mkdirSync, readdirSync, writeFileSync } from "node:fs";
import { setTimeout as sleep } from "node:timers/promises";
const [what, program, ready, count, arg] = process.argv.slice(2);
// The rules decide from their command line when they are the program that runs: load what they
// use first, so that only the decision is left after the wait.
if (what === "rule") await Promise.all(["common", "retro", "roles"].map((name) => import(`${program}/${name}.mjs`)));
const io = what === "rule" ? {} : await import(`${program}/state-io.mjs`);
const state = process.env.AGENT_MSG_STATE_DIR;
const settings = `${process.env.XDG_CONFIG_HOME}/agent-msg/team.json`;
const parts = {
  async write() {
    for (let i = 0; i < 50; i++) io.writeAtomic(`${state}/shared.json`, JSON.stringify({ pid: process.pid, i, text: "x".repeat(4000) }));
  },
  async count() {
    for (let i = 0; i < 50; i++) io.updateJson(`${state}/counter.json`, { n: 0 }, (data) => ({ ...data, n: data.n + 1 }));
  },
  async repo() {
    const { saveRepoSettings } = await import(`${program}/repo-settings.mjs`);
    for (let i = 0; i < 20; i++) saveRepoSettings({ last: `/repo/${process.pid}/${i}` });
  },
  async models() {
    for (let i = 0; i < 20; i++) io.updateJson(settings, {}, (all) => ({ ...all, models: { tester: { codex: { model: `m${process.pid}`, effort: "low" } } } }));
  },
  async rule() {
    process.argv = [process.argv[0], `${program}/rules.mjs`, ...arg.split(":")];
    await import(`${program}/rules.mjs`);
  },
  async plans() {
    for (let i = 0; i < 20; i++) io.updateJson(`${state}/plans.json`, {}, (all) => ({ ...all, [arg]: { now: `step ${i}`, steps: [], time: i } }));
  },
};
mkdirSync(ready, { recursive: true });
writeFileSync(`${ready}/${process.pid}`, "");
for (let i = 0; readdirSync(ready).length < Number(count); i++) {
  if (i === 1000) throw Error("timed out waiting for the other workers");
  await sleep(10);
}
await parts[what]();
JS
# workers <case> <count> [<argument>...]: <count> workers of one case, one argument each if given
workers() {
  local what=$1 count=$2 ready i pids=() failed=0
  shift 2
  ready="$(mktemp -d "$TEST_DIR/ready.XXXXXX")"
  rmdir "$ready"
  for ((i = 0; i < count; i++)); do
    node "$TEST_DIR/worker.mjs" "$what" "$PROGRAM_DIR" "$ready" "$count" "${1:-}" 2>>"$TEST_DIR/errors" &
    pids+=("$!")
    (($# == 0)) || shift
  done
  for i in "${pids[@]}"; do wait "$i" || failed=1; done
  ((failed == 0)) || fail "a worker of '$what' failed: $(cat "$TEST_DIR/errors")"
}
check() { node --input-type=module -e "$1" "$PROGRAM_DIR" || fail "$2"; }

# 1. Twenty processes write the same file 50 times each: no ENOENT, the file is one whole write,
# and no temporary file is left.
workers write 20
check '
  import assert from "node:assert/strict";
  import { readFileSync, readdirSync } from "node:fs";
  const state = process.env.AGENT_MSG_STATE_DIR;
  const data = JSON.parse(readFileSync(`${state}/shared.json`, "utf8"));
  assert.equal(data.text.length, 4000);
  assert.ok(Number.isInteger(data.pid) && data.i >= 0 && data.i < 50, JSON.stringify(data).slice(0, 80));
  assert.deepEqual(readdirSync(state).filter((name) => name.includes(".tmp")), []);' "writeAtomic"
[[ ! -s "$TEST_DIR/errors" ]] || fail "writeAtomic: $(cat "$TEST_DIR/errors")"

# 2. Twenty processes add 1 to the same counter 50 times each, under the lock: exactly 1000.
workers count 20
check '
  import assert from "node:assert/strict";
  import { existsSync, readFileSync, readdirSync } from "node:fs";
  const state = process.env.AGENT_MSG_STATE_DIR;
  assert.equal(JSON.parse(readFileSync(`${state}/counter.json`, "utf8")).n, 1000);
  assert.ok(!existsSync(`${state}/counter.json.lock`), "the lock is left");
  assert.deepEqual(readdirSync(state).filter((name) => name.includes(".tmp")), []);' "updateJson does not count every update"

# 3. A lock older than 30 seconds was left by a process that ended: it is taken. One that is held
# makes the next one wait about 10 seconds, then fail.
check '
  import assert from "node:assert/strict";
  import { existsSync, mkdirSync, readFileSync, utimesSync } from "node:fs";
  const io = await import(`${process.argv[1]}/state-io.mjs`);
  const path = `${process.env.AGENT_MSG_STATE_DIR}/old.json`;
  mkdirSync(`${path}.lock`);
  const old = new Date(Date.now() - 40000);
  utimesSync(`${path}.lock`, old, old);
  const started = Date.now();
  assert.deepEqual(io.updateJson(path, { n: 0 }, ({ n }) => ({ n: n + 1 })), { n: 1 });
  assert.ok(Date.now() - started < 5000, `an old lock took ${Date.now() - started} ms`);
  assert.equal(JSON.parse(readFileSync(path, "utf8")).n, 1);
  assert.ok(!existsSync(`${path}.lock`), "the lock is left");' "an old lock"
check '
  import assert from "node:assert/strict";
  import { existsSync, mkdirSync } from "node:fs";
  const io = await import(`${process.argv[1]}/state-io.mjs`);
  const path = `${process.env.AGENT_MSG_STATE_DIR}/held.json`;
  mkdirSync(`${path}.lock`);
  const started = Date.now();
  let ran = false;
  assert.throws(() => io.withFileLockSync(path, () => { ran = true; }), /locked by another process/);
  const waited = Date.now() - started;
  assert.ok(!ran, "it ran without the lock");
  assert.ok(waited >= 9000 && waited < 15000, `waited ${waited} ms, not about 10 s`);
  assert.ok(existsSync(`${path}.lock`), "the lock of another process was taken away");
  let ranAsync = false;
  const asyncStarted = Date.now();
  await assert.rejects(io.withFileLock(path, () => { ranAsync = true; }), /locked by another process/);
  const asyncWaited = Date.now() - asyncStarted;
  assert.ok(!ranAsync && asyncWaited >= 9000 && asyncWaited < 15000, `withFileLock waited ${asyncWaited} ms`);' "a held lock"

# 4. The settings: the repo settings and the models are saved at the same time, and both stay.
workers repo 4 &
repo=$!
workers models 4
wait "$repo" || fail "saving the repo settings"
check '
  import assert from "node:assert/strict";
  import { readFileSync } from "node:fs";
  const all = JSON.parse(readFileSync(`${process.env.XDG_CONFIG_HOME}/agent-msg/team.json`, "utf8"));
  assert.match(all.repo?.last ?? "", /^\/repo\/\d+\/19$/, JSON.stringify(all));
  assert.match(all.models?.tester?.codex?.model ?? "", /^m\d+$/, JSON.stringify(all));' "a setting was lost"

# 5. The rules: the user accepts one and rejects another at the same time; both count. Each is
# the command line of rules.mjs, started after the wait of the workers; several rounds.
for round in $(seq 20); do
  printf '%s' '{"next":3,"rules":[
    {"id":"R1","status":"proposed","roles":["developer"],"target":"duration","text":"改完先跑相关测试","history":[]},
    {"id":"R2","status":"proposed","roles":["tester"],"target":"messages","text":"只汇报结果","history":[]}]}' >"$AGENT_MSG_STATE_DIR/rules.json"
  workers rule 2 accept:R1 reject:R2 >/dev/null
  statuses="$(node -p 'require(process.env.AGENT_MSG_STATE_DIR + "/rules.json").rules.map(({ id, status }) => id + "=" + status).join(" ")')"
  [[ "$statuses" == "R1=trial R2=rejected" ]] || fail "in round $round, one decision was lost: $statuses"
done

# 6. The plans: teams write their plans at the same time, through the same function as writePlans.
workers plans 6 团队1 团队2 团队3 团队4 团队5 团队6
check '
  import assert from "node:assert/strict";
  import { readFileSync } from "node:fs";
  const plans = JSON.parse(readFileSync(`${process.env.AGENT_MSG_STATE_DIR}/plans.json`, "utf8"));
  assert.deepEqual(Object.keys(plans).sort(), ["团队1", "团队2", "团队3", "团队4", "团队5", "团队6"]);
  for (const plan of Object.values(plans)) assert.equal(plan.now, "step 19");' "a plan was lost"

echo "agent-msg state-io tests passed"
