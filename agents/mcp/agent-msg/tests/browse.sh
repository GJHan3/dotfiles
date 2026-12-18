#!/usr/bin/env bash
# A read-only view can cover an apparently empty input box for hours.
set -euo pipefail
source "$(dirname "$0")/team-fixture.bash"
export AGENT_MSG_BLOCK_NOTIFY=1 AGENT_MSG_BROWSE_PRESS=6 AGENT_MSG_USER_IDLE=4 AGENT_MSG_EXPIRE=18
# Only the developer is a Codex pane. Record even keys that have no visible effect.
printf 'codex() { FAKE_KEYLOG=%q DYLD_LIBRARY_PATH=%q %q %q "$@"; }\n' \
  "$TEST_DIR/keys" "$NODE_LIB" "$TEST_DIR/bin/codex" "$PROGRAM_DIR/tests/fake-agent.mjs" >>"$HOME/.bashrc"
printf 'claude() { FAKE_EVENTS=%q/"$TMUX_PANE" DYLD_LIBRARY_PATH=%q %q %q "$@"; }\n' \
  "$TEST_DIR" "$NODE_LIB" "$TEST_DIR/bin/claude" "$PROGRAM_DIR/tests/fake-agent.mjs" >>"$HOME/.bashrc"
start_sidebar_team 浏览
target="$(member 开发)"
sender="$(member 测试)"
leader="$(t display-message -pt "$target" '#{@agent_lead}')"
state() { msg list --all | LC_ALL=C awk -v pane="$1" '$1 == pane { print $3 }'; }
wait_state() {
  local i
  for ((i = 0; i < 25; i++)); do
    [[ "$(state "$1")" != "$2" ]] || return 0
    sleep 0.2
  done
  fail "$1 expected $2, got $(state "$1"): $(t capture-pane -pt "$1")"
}
enter_view() {
  t send-keys -t "$1" "browse $2" Enter
  wait_state "$1" browsing
  : >"$TEST_DIR/keys"
}
enter_view "$target" activity
wait_text() {
  local i
  for ((i=0; i<110; i++)); do
    if [[ -f $1 ]] && grep -Fq "$2" "$1"; then return 0; fi
    sleep 0.2
  done
  fail "missing $2 in $1: $(tail -8 "$1")"
}
send_blocked() {
  local result
  result="$(msg tell --from "$sender" "$target" "$1")"
  [[ $result =~ Notice\ #([0-9]+).*queued ]] || fail "$result"
  number=${BASH_REMATCH[1]}
}
notified() {
  local pane
  for pane in "$sender" "$leader"; do
    wait_text "$TEST_DIR/$pane" "$1"
    [[ "$(grep -F "$1" "$TEST_DIR/$pane" | grep -Fc "$2")" == 1 ]] ||
      fail "expected one notice with $1 and $2 to $pane: $(tail -8 "$TEST_DIR/$pane")"
  done
}
no_key() { [[ ! -s "$TEST_DIR/keys" ]] || fail "unexpected keys: $(od -An -tx1 "$TEST_DIR/keys")"; }
marker() {
  local i
  for ((i=0; i<50; i++)); do
    if node - "$target" "$1" <<'JS'
const [pane, expected] = process.argv.slice(2);
const queue = require(process.env.AGENT_MSG_STATE_DIR + "/queue.json");
const entry = Object.values(queue.undeliverable ?? {}).find((x) => x.pane === pane);
if ((entry?.reason ?? "none") !== expected) process.exit(1);
JS
    then return; fi
    sleep 0.2
  done
  fail "expected marker $1 for $target"
}

# An attached client shows the window. F8 is bound in tmux, so the
# client is active but the agent receives no input.
send_blocked first-browse
first=$number
wait_sidebar 'blocked'
expect "blocked team count" "$(t capture-pane -pt "$button" | grep -F '浏览')" '⛔1'
marker browsing
t bind-key -n F8 display-message -d 1 active
t select-window -t "$target"
t select-pane -t "$target"
for ((i=0; i<14; i++)); do
  tmux -S "$TEST_DIR/client" send-keys F8
  sleep 0.5
done
no_key
notified "消息 #$first 和之后" '按 Esc'
wait_state "$target" ready
wait_text "$AGENT_MSG_STATE_DIR/history.jsonl" '自动按了一次 Esc'
wait_text "$AGENT_MSG_STATE_DIR/events.jsonl" '"kind":"left-browse"'
marker none
expect "resumed" "$(t capture-pane -pJt "$target")" 'first-browse'
node - "$TEST_DIR/keys" "$target" "$first" <<'JS'
const assert = require("node:assert/strict");
const [file, pane, id] = process.argv.slice(2);
const read = (path) => require("fs").readFileSync(path, "utf8");
const keys = read(file).split("\x1b[200~");
assert.equal(keys[0], "\x1b");
assert.equal(keys.length, 2);
const events = read(process.env.AGENT_MSG_STATE_DIR + "/events.jsonl").trim().split("\n").map(JSON.parse);
assert.deepEqual(events.filter((e) => e.kind === "left-browse").map((e) => [e.pane, e.ref, e.value]), [[pane, "#" + id, "Escape"]]);
JS
t select-window -t work:0
wait_sidebar 'idle, needs a task'
view="$(t capture-pane -pt "$button")"
[[ "$view" != *blocked* && "$view" != *⛔1* ]] || fail "stale warning after delivery"

# Wrong keys have different effects in these three views.
for mode in rewind transcript claude; do
  pane=$target
  [[ $mode != claude ]] || pane=$sender
  enter_view "$pane" "$mode"
  msg leave-browse "$pane"
  wait_state "$pane" ready
done
# Footer words in a normal conversation have no effect.
t send-keys -t "$target" '↑ previous · ↓ next · enter collapse · esc back' Enter
sleep 0.3
wait_state "$target" ready
: >"$TEST_DIR/keys"
msg leave-browse "$target"
no_key

# With automatic exit off, a warning and then a separate expiration notice.
click() {
  local where
  wait_sidebar "$1"
  where="$(t capture-pane -pt "$button" | node "$PROGRAM_DIR/tests/retro-test.mjs" - - click "$1")"
  t send-keys -t "$button" -l $'\e[<0;'"$where"M$'\e[<0;'"$where"m
}
click Settings
wait_sidebar 'Auto-leave browse'
click Off
wait_sidebar 只通知发送者和组长

enter_view "$target" activity
send_blocked manual-only
notified "消息 #$number 和之后" '按 Esc'
notified "消息 #$number 发给" '已过期没有送到'
notified "消息 #$number 发给" '记录浏览界面'
marker browsing
no_key
t send-keys -t "$target" Escape
wait_state "$target" ready
expect recovery "$(msg tell --from "$sender" "$target" recovered)" 'sent to'
marker none

# Even with automatic exit enabled, a confirmation must wait for the user.
click On
wait_sidebar '替你按'
t send-keys -t "$button" -l $'\e[<0;2;1M\e[<0;2;1m'
wait_sidebar Settings
t send-keys -t "$target" dialog Enter
wait_state "$target" busy
: >"$TEST_DIR/keys"
send_blocked confirmation
notified "消息 #$number 和之后" '需要用户在那个面板里选'
marker asks
sleep 6
no_key
t send-keys -t "$target" 2
marker none
expect "confirmation delivered" "$(t capture-pane -pJt "$target")" 'confirmation'
# The first exit failed. Queue another job late enough that it remains
# pending when the first expires. It must inherit both one-shot actions.
enter_view "$target" sticky
send_blocked blocked-first
first=$number
notified "消息 #$first 和之后" '按 Esc'
wait_text "$TEST_DIR/$sender" '不会再按'
send_blocked blocked-next
notified "消息 #$first 发给" '已过期没有送到'
sleep 3
marker browsing
[[ "$(cat "$TEST_DIR/keys")" == $'\e' ]] || fail "more than one exit key for the same view"
for pane in "$sender" "$leader"; do
  if grep -Fq "消息 #$number 和之后" "$TEST_DIR/$pane"; then fail "duplicate warning for #$number"; fi
done
t send-keys -t "$target" Escape
marker none
expect "second job delivered" "$(t capture-pane -pJt "$target")" 'blocked-next'
echo "agent-msg browse tests passed"
