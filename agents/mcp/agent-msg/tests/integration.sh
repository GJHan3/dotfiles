#!/usr/bin/env bash
# Real proposals, worktrees and replies, with a private tmux and simulated agents.
set -euo pipefail
PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
unset TMUX TMUX_PANE AGENT_MSG_TMUX AGENT_MSG_USER_SAID
if [[ "$(tmux list-commands new-pane 2>/dev/null)" != *'-X x-position'* ]]; then
  echo "this tmux has no modal panes; the integration test is skipped"
  exit 0
fi
[[ "$(uname)" == Darwin ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8
TEST_DIR="$(mktemp -d /tmp/agent-integration.XXXXXX)"
unset CLAUDE_CONFIG_DIR
export HOME="$TEST_DIR/home" AGENT_MSG_STATE_DIR="$TEST_DIR/state" AGENT_MSG_SELF_CHECK=0
export XDG_CONFIG_HOME="$TEST_DIR/config" CODEX_HOME="$TEST_DIR/codex"
t() { tmux -u -S "$TEST_DIR/socket" "$@"; }
cleanup() {
  t kill-server 2>/dev/null || true
  node "$PROGRAM_DIR/daemon.mjs" stop >/dev/null 2>&1 || true
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT
fail() { echo "integration test failed: $*" >&2; exit 1; }
expect() { [[ "$1" == *"$2"* ]] || fail "expected '$2' in: $1"; }

mkdir -p "$HOME" "$TEST_DIR/bin" "$AGENT_MSG_STATE_DIR" "$XDG_CONFIG_HOME" "$CODEX_HOME/sessions" "$TEST_DIR/项目 1"
root="$(cd "$TEST_DIR/项目 1" && pwd -P)"
git -C "$root" init -q
git -C "$root" symbolic-ref HEAD refs/heads/main
git -C "$root" config user.name Test
git -C "$root" config user.email test@example.invalid
commit() { git -C "$1" commit -q --allow-empty -m "$2"; }
commit "$root" base
base="$(git -C "$root" rev-parse HEAD)"

# Capture the instructions passed to each fake agent, including the actual Codex profile.
NODE="$(node -p process.execPath)"
NODE_LIB="$(dirname "$(dirname "$NODE")")/lib"
for agent in claude codex; do
  cp "$NODE" "$TEST_DIR/bin/$agent"
  printf '%s() { echo "$CODEX_HOME" >"$HOME/$TMUX_PANE.home"; printf "%%s\\n" "$@" >"$HOME/$TMUX_PANE.args"; DYLD_LIBRARY_PATH=%q %q %q "$@"; }\n' \
    "$agent" "$NODE_LIB" "$TEST_DIR/bin/$agent" "$PROGRAM_DIR/tests/fake-agent.mjs" >>"$HOME/.bashrc"
done
t -f /dev/null new-session -d -s work -x 200 -y 60 -c "$root" 'exec /bin/bash -ic claude'
t set-option -g default-shell /bin/bash
# A pane plays the part of the user deciding in the sidebar.
button="$(t split-window -d -P -F '#{pane_id}' -t %0 'exec cat')"
t set-option -p -t "$button" @agent_msg_sidebar 1
server="$(t display-message -p '#{socket_path},#{pid},0')"
[[ -n "$server" ]] || fail "no private tmux"
msg() { TMUX="$server" "$PROGRAM_DIR/agent-msg.sh" "$@"; }
decide() { msg team --from "$button" "$@"; }
pane() {
  local found
  found="$(t list-panes -a -F '#{pane_id} #{@team_name}:#{@pane_name}' | LC_ALL=C awk -v name="$1" '$2 == name {print $1}')"
  [[ "$found" =~ ^%[0-9]+$ ]] || fail "missing or ambiguous pane $1"
  echo "$found"
}
option() { t display-message -p -t "$1" "#{@$2}"; }
propose() {
  printf '{"team":"%s","goal":"验证","members":[%s]}' "$1" "$2" | msg propose --from %0
}
worker='{"name":"开发","type":"claude","role":"实现"}'
queue() { node -p "const q = require(process.env.AGENT_MSG_STATE_DIR + '/queue.json'); $1"; }
approve() {
  local proposal id
  proposal="$(queue "JSON.stringify(q.proposals.find(p => p.team === '$1'))")"
  id="$(node -p 'JSON.parse(process.argv[1]).id' "$proposal")"
  node -p "JSON.stringify({...JSON.parse(process.argv[1]), isolate: $2})" "$proposal" | decide open "$id"
}
no_offer() { [[ "$(queue 'q.proposals.length')" == 0 ]] || fail "unexpected proposals: $(queue 'q.proposals')"; }
check_integration() {
  node - "$1" <<'JS'
const assert = require("node:assert/strict");
const { proposals } = require(process.env.AGENT_MSG_STATE_DIR + "/queue.json");
const [p] = proposals.filter(p => p.team === "集成验证");
assert.ok(p);
assert.equal(Boolean(p.companion), process.argv[2] === "auto");
assert.equal(p.lead, "%0");
if (p.companion) {
  assert.equal(p.repo, "");
  assert.ok(!p.workspace);
}
assert.deepEqual(p.members.map(m => [m.expert, m.type, m.architect, m.lead]), [
  ["集成负责人", "claude", true, true], ["验证员", "codex", false, false]
]);
console.log(p.id);
JS
}

sleep 1
experts="$(msg experts)"
expect "$experts" $'集成负责人\tclaude'
expect "$experts" $'验证员\tcodex'
propose 普通 "$worker"
approve 普通 false
no_offer
propose A "$worker"
approve A true
offer="$(check_integration auto)"
propose B "$worker"
[[ "$(check_integration auto)" == "$offer" ]] || fail "ordinary proposal replaced companion"
decide refuse "$offer"
approve B true
no_offer
propose 集成验证 '{"expert":"验证员"}'
check_integration manual
approve 集成验证 false
no_offer
sleep 1
lead="$(pane 集成验证:集成负责人)"
checker="$(pane 集成验证:验证员)"
[[ "$(option "$lead" team_lead)$(option "$lead" team_architect)" == 11 ]] || fail "wrong integration lead"
expect "$(cat "$HOME/$lead.args")" '集成负责人/instructions.md'
expect "$(cat "$HOME/$checker.args")" 'agent-msg-expert'
node - "$(cat "$HOME/$checker.home")" "$PROGRAM_DIR/../../experts/验证员/instructions.md" <<'JS'
const read = path => require("fs").readFileSync(path, "utf8").trim();
const instructions = read(process.argv[3]);
if (!instructions || !read(process.argv[2] + "/agent-msg-expert.config.toml").includes(JSON.stringify(instructions)))
  throw Error("missing checker instructions");
JS

# Simulate a leader who opened integration manually before any automatic offer.
# Exercise the open and paused guards independently of the offered flag.
clear_offered() {
  node -e 'const path = process.env.AGENT_MSG_STATE_DIR + "/integration.json";
    const state = require(path);
    require("fs").writeFileSync(path, JSON.stringify({...state, offered: {}}));'
}
clear_offered
propose C "$worker"
approve C true
no_offer

a="$(pane A:架构)"
b="$(pane B:架构)"
tree_a="$(t display-message -p -t "$a" '#{pane_current_path}')"
tree_b="$(t display-message -p -t "$b" '#{pane_current_path}')"
[[ "$(git -C "$tree_a" symbolic-ref HEAD)" == refs/heads/team/A ]] || fail "wrong A branch"
[[ "$(git -C "$tree_b" symbolic-ref HEAD)" == refs/heads/team/B ]] || fail "wrong B branch"

# Ask afresh for each reply, even for the same commit. Check that the reply itself succeeded.
report() {
  local question reply
  question="$(msg ask --from "$1" "$2" 进度)"
  [[ "$question" =~ Question\ #([0-9]+) ]] || fail "$question"
  reply="$(msg reply --from "$2" "${BASH_REMATCH[1]}" 验收通过)"
  expect "$reply" 'Reply #'
}
handled() {
  local key
  key="$(option "$1" team_id)@$(git -C "$2" rev-parse HEAD)"
  node -e 'const state = require(process.env.AGENT_MSG_STATE_DIR + "/integration.json");
    const assert = require("node:assert/strict");
    const [key, expected] = process.argv.slice(1);
    if (expected === "absent") assert.ok(!(key in state.handled), key);
    else assert.equal(state.handled[key]?.result, expected, key);' "$key" "$3"
}
checkpoint() { first="$(queue 'q.next')"; }
# A queued message may later be recorded again as delivered. Count unique notice IDs.
notices() {
  node - "$first" "$@" <<'JS'
const assert = require("node:assert/strict");
const [start, count, ...expected] = process.argv.slice(2);
const lines = require("fs").readFileSync(process.env.AGENT_MSG_STATE_DIR + "/history.jsonl", "utf8");
const messages = new Map();
for (const line of lines.trim().split("\n")) {
  const m = JSON.parse(line);
  // A reply to the team owner also requests a retrospective, independently of registration.
  if (m.from === "agent-msg" && m.body?.includes("请用 write_retro")) continue;
  if (m.id >= +start && m.type === "notice") messages.set(m.id, m);
}
const all = [...messages.values()];
assert.equal(all.length, +count, JSON.stringify(all));
if (expected[0] === "failed") {
  expected.shift();
  assert.equal(all[0].status, "failed", JSON.stringify(all));
} else {
  for (const m of all) assert.notEqual(m.status, "failed", JSON.stringify(m));
}
for (const item of expected) {
  const [recipient, ...parts] = item.split("|");
  assert.ok(all.some(m => (m.to === recipient || m.to === recipient.split(":").pop()) && parts.every(s => m.body.includes(s))), item + JSON.stringify(all));
}
JS
}
leader="work:$(option %0 agent_name)"
checkpoint
commit "$tree_a" first
report %0 "$a"
handled "$a" "$tree_a" single
notices 0

commit "$tree_b" second
commit "$tree_a" updated
report %0 "$(pane A:开发)"
report "$b" "$a"
report %0 "$(pane 普通:架构)"
notices 0
report %0 "$a"
handled "$a" "$tree_a" registered
sha="$(git -C "$tree_a" rev-parse HEAD)"
other="$(git -C "$tree_b" rev-parse HEAD)"
registration="集成验证:集成负责人|[集成登记]|team/A|team/B|$sha|${other:0:12}|main|验收通过"
confirmation="$leader|team/A|已登记"
notices 2 "$registration" "$confirmation"
report %0 "$a"
notices 2 "$registration" "$confirmation"

# Keep the pane and its team options, but make delivery fail immediately in check_ready.
restart_lead() {
  local i
  t respawn-pane -k -t "$lead" -c "$root" "$1"
  for ((i = 0; i < 100; i++)); do
    if [[ "$(t display-message -p -t "$lead" '#{pane_current_command}')" == "$2" ]]; then return 0; fi
    sleep 0.1
  done
  fail "integration lead did not start $2"
}
commit "$tree_a" retry
sha="$(git -C "$tree_a" rev-parse HEAD)"
restart_lead 'exec cat' cat
checkpoint
report %0 "$a"
notices 1 failed "集成验证:集成负责人|[集成登记]|$sha"
handled "$a" "$tree_a" absent
restart_lead 'exec /bin/bash -ic claude' claude
checkpoint
report %0 "$a"
notices 2 "集成验证:集成负责人|[集成登记]|$sha" "$confirmation"
handled "$a" "$tree_a" registered

# Another leader may already own the default name. The expert still identifies the team.
t set-option -p -t "$lead" @team_name 集成验证-2 \; set-option -p -t "$checker" @team_name 集成验证-2
[[ "$(option "$lead" agent_expert)" == 集成负责人 ]] || fail "lost integration expert"
commit "$tree_a" renamed
sha="$(git -C "$tree_a" rev-parse HEAD)"
checkpoint
report %0 "$a"
notices 2 "集成验证-2:集成负责人|[集成登记]|$sha|未提交改动：无" "$confirmation"
handled "$a" "$tree_a" registered

# Make the recorded directory disappear without invalidating the fake agents' working directory.
commit "$tree_a" missing
sha="$(git -C "$tree_a" rev-parse HEAD)"
mv "$tree_a" "$TEST_DIR/missing"
checkpoint
report %0 "$a"
notices 2 "集成验证-2:集成负责人|[集成登记]|$sha|未提交改动：未知" "$confirmation"
mv "$TEST_DIR/missing" "$tree_a"
handled "$a" "$tree_a" registered

id="$(option "$lead" team_id)"
decide pause "$lead"
clear_offered
propose D "$worker"
approve D true
no_offer
checkpoint
report %0 "$b"
handled "$b" "$tree_b" paused
notices 1 "$leader|集成验证|恢复"
decide forget "$id"
commit "$tree_b" revised
checkpoint
report %0 "$b"
handled "$b" "$tree_b" reminded
reminder="$leader|propose_team|集成验证|team/A|team/B"
notices 1 "$reminder"
report %0 "$b"
notices 1 "$reminder"
[[ "$(git -C "$root" rev-parse main)" == "$base" ]] || fail "main changed"
# #886: the full suite runs once, after the branches are merged; no longer for each branch alone.
node --input-type=module - "$PROGRAM_DIR/integration.mjs" "$PROGRAM_DIR/../../experts/集成负责人/instructions.md" <<'JS' || fail "integration test rule"
const { INTEGRATION_GOAL } = await import(process.argv[2]);
const lead = (await import("fs")).readFileSync(process.argv[3], "utf8");
for (const [name, text] of [["INTEGRATION_GOAL", INTEGRATION_GOAL], ["集成负责人 instructions", lead]]) {
  if (!text.includes("全套测试只在集成合并后跑一次")) throw Error(`${name} lacks the full-suite rule`);
  if (text.includes("单独跑全套")) throw Error(`${name} still runs the full suite for each branch`);
}
if (!INTEGRATION_GOAL.includes("推送后 GitHub CI 照常自动跑")) throw Error("INTEGRATION_GOAL lacks the CI rule");
JS
echo "integration test passed"
