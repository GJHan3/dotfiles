#!/usr/bin/env bash
# A model reviewing a command can leave a perfectly empty input box on screen.
set -euo pipefail
source "$(dirname "$0")/team-fixture.bash"
# Move the start of the review back (age) instead of overriding the user's notification setting.
# The time on the status line is that of the whole turn, so it must not count (#1577).
unset AGENT_MSG_REVIEW_NOTIFY
export AGENT_MSG_REVIEW_TICK=0.5
printf 'codex() { FAKE_KEYLOG=%q FAKE_REVIEW=%q FAKE_EVENTS=%q DYLD_LIBRARY_PATH=%q %q %q "$@"; }\n' \
  "$TEST_DIR/keys" "$TEST_DIR/scene" "$TEST_DIR/received" "$NODE_LIB" "$TEST_DIR/bin/codex" "$PROGRAM_DIR/tests/fake-agent.mjs" >>"$HOME/.bashrc"
printf 'claude() { FAKE_EVENTS=%q/"$TMUX_PANE" DYLD_LIBRARY_PATH=%q %q %q "$@"; }\n' \
  "$TEST_DIR" "$NODE_LIB" "$TEST_DIR/bin/claude" "$PROGRAM_DIR/tests/fake-agent.mjs" >>"$HOME/.bashrc"
start_sidebar_team 审核
target="$(member 开发)"
sender="$(member 测试)"
leader="$(t display-message -pt "$target" '#{@agent_lead}')"
scene() {
  local i state
  echo "$1" >"$TEST_DIR/scene"
  for ((i=0; i<25; i++)); do
    state="$(msg list --all | LC_ALL=C awk -v pane="$target" '$1 == pane { print $3 }')"
    [[ "$state" != "$2" ]] || return 0
    sleep 0.2
  done
  fail "expected $2, got $state: $(t capture-pane -pt "$target")"
}
no_input() { [[ ! -s "$TEST_DIR/keys" ]] || fail "unexpected input: $(od -An -tx1 "$TEST_DIR/keys")"; }
record() {
  node - "$target" <<'JS'
const fs = require("node:fs");
const file = process.env.AGENT_MSG_STATE_DIR + "/reviewing.json";
const row = fs.existsSync(file) && JSON.parse(fs.readFileSync(file)).find(r => r.pane === process.argv[2]);
console.log(row ? row.since + "/" + row.notified : "none");
JS
}
seen() {
  local i
  for ((i=0; i<40; i++)); do
    [[ "$(record)" == none ]] || return 0
    sleep 0.2
  done
  fail "no record for $target"
}
# Pretends that the review began $1 seconds ago: the daemon writes the file only when it changes.
age() {
  node - "$target" "$1" <<'JS'
const fs = require("node:fs");
const file = process.env.AGENT_MSG_STATE_DIR + "/reviewing.json";
const list = JSON.parse(fs.readFileSync(file));
list.find(r => r.pane === process.argv[2]).since = Date.now() - Number(process.argv[3]) * 1000;
fs.writeFileSync(file + ".test", JSON.stringify(list));
fs.renameSync(file + ".test", file);
JS
}
wait_record() {
  local i
  for ((i=0; i<40; i++)); do
    [[ "$(record)" != "$1" ]] || return 0
    sleep 0.2
  done
  fail "expected record $1, got $(record)"
}
notices() {
  local pane rows
  for pane in "$sender" "$leader" %0; do
    rows="$(grep -F 'Reviewing approval request' "$TEST_DIR/$pane" || true)"
    [[ "$(grep -c '^got ' <<<"$rows" || true)" == 1 ]] || fail "expected one review alert for $pane: $rows"
    for word in '「审核」' '「开发」' '5 分钟' 'touch review-demo.txt' '按 Esc' '拆小'; do
      expect "alert for $pane" "$rows" "$word"
    done
  done
}
click() {
  local where
  wait_sidebar "$1"
  where="$(t capture-pane -pt "$button" | node "$PROGRAM_DIR/tests/retro-test.mjs" - - click "$1")"
  t send-keys -t "$button" -l $'\e[<0;'"$where"M$'\e[<0;'"$where"m
}

# Three distinct recipients: a question sender, the leader (also queued), and another sender.
question_number "$(msg ask --from "$sender" "$target" progress)" >/dev/null
# The screen says 12 minutes, but the review has only just begun: no alert, and no time in list.
started=$(($(date +%s) * 1000))
scene 720 reviewing
: >"$TEST_DIR/keys"
expect ready "$(msg ready "$target")" 'not-ready reviewing'
expect queue "$(msg tell --from %0 "$target" after-review)" queued
expect queue "$(msg tell --from "$leader" "$target" from-leader)" queued
expect scan "$(msg reviewing)" "$target"$'\t720\ttouch review-demo.txt'
seen
sleep 2
first="$(record)"
[[ "$first" == */0 ]] || fail "alert at once for the screen's time: $first"
(( ${first%/*} >= started - 2000 )) || fail "since taken from the screen: $first, began $started"
for pane in "$sender" "$leader" %0; do
  [[ ! -f "$TEST_DIR/$pane" ]] || ! grep -Fq 'Reviewing approval request' "$TEST_DIR/$pane" || fail "early alert for $pane"
done
list="$(msg list --all)"
expect command "$list" 'reviewing: touch review-demo.txt'
[[ "$list" != *reviewing:[0-9]* ]] || fail "time in list: $list"
mcp="$( { printf '%s\n' '{"id":1,"method":"initialize"}' '{"id":2,"method":"tools/call","params":{"name":"list_agents","arguments":{"from":"%0"}}}'; sleep 2; } | msg mcp)"
expect list_agents "$mcp" "$target"
expect list_agents "$mcp" 'reviewing: touch review-demo.txt'
[[ "$mcp" != *reviewing:[0-9]* ]] || fail "time in list_agents: $mcp"
# Under the threshold: still nothing. Over it: one alert.
age 240
sleep 2
[[ "$(record)" == */0 ]] || fail "alert before 5 minutes: $(record)"
age 301
for pane in "$sender" "$leader" %0; do
  for ((i=0; i<60; i++)); do
    if [[ -f "$TEST_DIR/$pane" ]] && grep -Fq 'Reviewing approval request' "$TEST_DIR/$pane"; then break; fi
    sleep 0.2
  done
done
notices
no_input
saved="$(record)"
[[ "$saved" == */* && "$saved" != */0 ]] || fail "not marked notified: $saved"
wait_sidebar 'reviewing'
# A render can show the alert before the daemon records it.
for ((i=0; i<50; i++)); do
  row="$(t capture-pane -ept "$button" | grep '开发.*reviewing' || true)"
  [[ "$row" != *'48;2;58;49;40'* || "$row" != *'38;2;255;117;127'* ]] || break
  sleep 0.2
done
expect highlight "$row" '48;2;58;49;40'
expect red "$row" '38;2;255;117;127'
scene narrow reviewing
expect 'no clock' "$(msg reviewing)" "$target"$'\t-\t'
sleep 2
[[ "$(record)" == "$saved" ]] || fail "record changed without a clock: $(record), was $saved"
# A smaller time on the screen is the same review: no new record, no second alert.
scene 30 reviewing
sleep 2
[[ "$(record)" == "$saved" ]] || fail "smaller time counted as another review: $(record), was $saved"
notices
no_input
scene ready ready
wait_record none
for ((i=0; i<60; i++)); do
  view="$(cat "$TEST_DIR/received")"
  [[ "$view" != *after-review* || "$view" != *from-leader* ]] || break
  sleep 0.2
done
expect delivery "$view" 'after-review'
expect delivery "$view" 'from-leader'
node -e 'if(require("fs").readFileSync(process.argv[1],"utf8").replace(/\x1b\[20[01]~/g,"").includes("\x1b"))process.exit(1)' "$TEST_DIR/keys" || fail "Escape during recovery"
: >"$TEST_DIR/keys"
scene working working
sleep 2
wait_record none
notices

click Settings
wait_sidebar 'Review alert'
click off
wait_sidebar "Only shows the state"
node -e 'if(require(process.env.XDG_CONFIG_HOME+"/agent-msg/team.json").reviewNotify!==0)process.exit(1)' || fail 'off not saved'
t send-keys -t "$button" -l $'\e[<0;2;1M\e[<0;2;1m'
scene 3723 reviewing
expect hour "$(msg reviewing)" "$target"$'\t3723\t'
seen
age 3600
sleep 2
for mode in color NO_COLOR; do
  if [[ $mode == NO_COLOR ]]; then
    msg sidebar work:0
    t set-environment -g NO_COLOR 1
    msg sidebar work:0
    button="$(sidebar)"
  fi
  for width in 26 36 60; do
    t resize-pane -t "$button" -x "$width"
    sleep 1
    wait_sidebar 'reviewing'
    [[ "$(t display-message -pt "$button" '#{pane_width}')" == "$width" ]] || fail "expected $width columns"
    view="$(t capture-pane -pt "$button")"
    row="$(grep 开发 <<<"$view" || true)"
    [[ "$row" == *🛂*reviewing* ]] || fail "status at $width: $view"
    node "$PROGRAM_DIR/tests/screen.mjs" "$width" "reviewing $mode" <<<"$view" || fail "misaligned: $view"
    [[ "$mode" != NO_COLOR || "$(t capture-pane -ept "$button")" != *[34]8\;[25]\;* ]] || fail "colors with NO_COLOR"
  done
done
[[ "$(record)" == */0 ]] || fail "notification disabled: $(record)"
notices
no_input
scene ready ready
wait_record none
echo "agent-msg reviewing tests passed"
