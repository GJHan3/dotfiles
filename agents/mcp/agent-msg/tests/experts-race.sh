#!/usr/bin/env bash
# Concurrent team launches can prepare the same Claude expert in separate processes.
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

cat >"$TEST_DIR/worker.mjs" <<'JS'
import { readdirSync, writeFileSync } from "node:fs";
import { setTimeout as sleep } from "node:timers/promises";
const { expertOptions } = await import(process.argv[2]);
// Wait for every import to finish before any worker starts writing the plugin.
writeFileSync("ready/" + process.pid, "");
for (let i = 0; readdirSync("ready").length < 8; i++) {
  if (i === 1000) throw Error("timed out waiting for workers");
  await sleep(10);
}
for (let i = 0; i < 30; i++) expertOptions("并发", "claude");
JS
cd "$TEST_DIR"
pids=()
for ((i=0; i<8; i++)); do
  node worker.mjs "$PROGRAM_DIR/experts.mjs" &
  pids+=("$!")
done
failed=0
for pid in "${pids[@]}"; do
  wait "$pid" || failed=1
done
((failed == 0)) || exit 1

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
echo "agent-msg experts-race tests passed"
