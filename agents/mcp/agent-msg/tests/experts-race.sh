#!/usr/bin/env bash
# Concurrent team launches can prepare the same expert in separate processes: the plugin of a
# Claude expert, and the profile of a Codex one.
set -euo pipefail
PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/agent-experts.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
export HOME="$TEST_DIR/home" XDG_CONFIG_HOME="$TEST_DIR/config" AGENT_MSG_STATE_DIR="$TEST_DIR/state"
export CLAUDE_CONFIG_DIR="$HOME" CODEX_HOME="$HOME/.codex" XDG_CACHE_HOME="$TEST_DIR/cache"
expert="$XDG_CONFIG_HOME/agent-msg/experts/并发"
mkdir -p "$HOME" "$AGENT_MSG_STATE_DIR" "$TEST_DIR/ready" "$expert/skills/check"
echo '{"type":"claude","description":"并发测试"}' >"$expert/expert.json"
echo '检查并发启动。' >"$expert/instructions.md"
cat >"$expert/skills/check/SKILL.md" <<'SKILL'
---
name: check
description: Check a team launch
---
Verify the plugin contents.
SKILL
codex="$XDG_CONFIG_HOME/agent-msg/experts/并发C"
mkdir -p "$codex" "$CODEX_HOME"
echo '{"type":"codex","description":"并发测试","model":"gpt-6.2-sol"}' >"$codex/expert.json"
echo '检查 Codex 的并发启动。' >"$codex/instructions.md"

cat >"$TEST_DIR/worker.mjs" <<'JS'
import { readdirSync, writeFileSync } from "node:fs";
import { setTimeout as sleep } from "node:timers/promises";
const [program, name, type, ready] = process.argv.slice(2);
const { expertOptions } = await import(program);
// Wait for every import to finish before any worker starts writing.
writeFileSync(ready + "/" + process.pid, "");
for (let i = 0; readdirSync(ready).length < 8; i++) {
  if (i === 1000) throw Error("timed out waiting for workers");
  await sleep(10);
}
for (let i = 0; i < 30; i++) expertOptions(name, type);
JS
cd "$TEST_DIR"
race() { # <expert> <type>: 8 processes prepare it 30 times each
  local pids=() failed=0 pid i ready
  ready="$TEST_DIR/ready-$2"
  mkdir -p "$ready"
  for ((i=0; i<8; i++)); do
    node worker.mjs "$PROGRAM_DIR/experts.mjs" "$1" "$2" "$ready" &
    pids+=("$!")
  done
  for pid in "${pids[@]}"; do
    wait "$pid" || failed=1
  done
  ((failed == 0)) || exit 1
}
race 并发 claude
race 并发C codex

node --input-type=module - "$expert" <<'JS'
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync, readdirSync } from "node:fs";
const expert = process.argv[2];
const id = createHash("sha256").update(expert).digest("hex").slice(0, 12);
const root = process.env.AGENT_MSG_STATE_DIR + "/experts";
assert.deepEqual(readdirSync(root), [id], "expected one plugin and no temporary or old directories");
const plugin = root + "/" + id;
const manifest = JSON.parse(readFileSync(plugin + "/.claude-plugin/plugin.json", "utf8"));
assert.equal(manifest.name, "expert-" + id);
const skill = "/skills/check/SKILL.md";
assert.deepEqual(readFileSync(plugin + skill), readFileSync(expert + skill));
JS
# The profile of the Codex expert is one whole write, and no temporary file is left.
node --input-type=module - "$codex" <<'JS'
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync, readdirSync } from "node:fs";
const expert = process.argv[2];
const home = process.env.AGENT_MSG_STATE_DIR + "/codex/" + createHash("sha256").update(expert).digest("hex").slice(0, 12);
assert.deepEqual(readdirSync(home).filter((name) => name.includes(".tmp")), [], "a temporary profile is left");
const profile = readFileSync(home + "/agent-msg-expert.config.toml", "utf8");
assert.match(profile, /^developer_instructions = ".*检查 Codex 的并发启动。.*"\nmodel = "gpt-6\.2-sol"\n/s, profile);
JS
echo "agent-msg experts-race tests passed"
