#!/usr/bin/env bash
# The buttons at the right side of rows on the review page of a 📨 New team proposal, in a
# private tmux and state directory: Model opens the choice of a model for the built-in architect
# and for a member with a row of experts, not the 🎓 Expert page; Pick on that row still does.
# On the 🔁 Resume page, Model of a member of a paused team opens the choice too, and does not fold
# the card. A click on a button in "right" must reach that button, not the row's rightAct or act
# (#1456).
set -euo pipefail
source "$(dirname "$0")/team-fixture.bash"
# From a copy, so that a change to the program in this checkout restarts no sidebar of this test.
# The experts stay next to it, where experts.mjs looks for them.
mkdir -p "$TEST_DIR/agents/mcp"
cp -R "$PROGRAM_DIR/../../experts" "$TEST_DIR/agents/experts"
cp -R "$PROGRAM_DIR" "$TEST_DIR/agents/mcp/agent-msg"
PROGRAM_DIR="$TEST_DIR/agents/mcp/agent-msg"
start_sidebar_team 模型
# shellcheck disable=SC2154 # button is set by start_sidebar_team in team-fixture.bash
view() { t capture-pane -pt "$button"; }
# The sidebar once two captures in a row are the same: a click on a screen that is still being
# drawn can land on another row.
steady() {
  local before now i
  now="$(view)"
  for ((i = 0; i < 50; i++)); do
    before="$now"
    sleep 0.3
    now="$(view)"
    [[ "$now" != "$before" ]] || break
  done
  printf '%s\n' "$now"
}
mouse() { t send-keys -t "$button" -l $'\e[<0;'"$1"M$'\e[<0;'"$1"m; }
click() { # <text> [the text of a row above it]
  local place
  wait_sidebar "$1"
  place="$(steady | node "$PROGRAM_DIR/tests/evolve-test.mjs" click "$@")" || fail "cannot locate $1${2:+ below $2}: $(view)"
  mouse "$place"
}
gone() { # <text>: within 10 seconds
  local i
  for ((i = 0; i < 50; i++)); do
    [[ "$(view)" == *"$1"* ]] || return 0
    sleep 0.2
  done
  fail "$1 stays: $(view)"
}
# The row of a text and the rows below it, up to the next row of the card's frame.
card_of() { steady | awk -v text="$1" 'index($0, text) { on = 1 } on { print } on && /╰/ { exit }'; }

# Wide enough that the buttons keep their words: "Model", not "›".
t resize-pane -t "$button" -x 60
printf '{"team":"选模型","goal":"测试按钮","members":[{"name":"开发","type":"claude","role":"实现"}]}' | msg propose --from %0 >/dev/null
wait_sidebar '📨 New team 选模型'
click 'Review' '📨 New team 选模型'
wait_sidebar '🚀 Open'
page="$(steady)"
[[ "$(card_of '架构')" == *Model* ]] || fail "no Model for the architect: $page"
[[ "$(card_of '开发')" == *'🎓'*Model*Pick* ]] || fail "no row of experts with Model and Pick: $page"

# 1. Model of the built-in architect: on the row "团队自带，不能删除", which has nothing else to do.
click Model '架构'
wait_sidebar '架构 · Claude'
wait_sidebar 'Done'
click Done '架构 · Claude'
gone '架构 · Claude'

# 2. Model on the row of experts of 开发: the choice of a model, not the page of experts.
click Model '开发'
sleep 1
[[ "$(view)" != *'🎓 Expert'* ]] || fail "Model opened the experts: $(view)"
wait_sidebar '开发 · Claude'
click Done '开发 · Claude'
gone '开发 · Claude'

# 3. Pick on the same row still opens the experts, and Back comes back.
click Pick '开发'
wait_sidebar '🎓 Expert · 开发'
[[ "$(view)" != *'开发 · Claude'* ]] || fail "Pick opened the models: $(view)"
click '🔙 Back'
wait_sidebar '🚀 Open'
click '🚫 Refuse'
gone '📨 New team 选模型'

# 4. Model of a member of a paused team, in its card on the 🔁 Resume page.
click Pause ':模型'
click '! Pause'
for _ in $(seq 100); do [[ "$(msg list --all)" == *'team: 模型 (lead)'* ]] || break; sleep 0.2; done
t send-keys -t "$button" -l 5 # 🔁 Resume
wait_sidebar '👥 模型'
click Resume '👥 模型'
wait_sidebar '! Delete'
[[ "$(card_of '👥 模型')" == *'架构'*Model* ]] || fail "no Model in the card of a paused team: $(view)"
click Model '👥 模型'
wait_sidebar '架构 · Claude'
[[ "$(view)" == *'! Delete'* ]] || fail "Model folded the card: $(view)"
click Done '架构 · Claude'
gone '架构 · Claude'
echo "agent-msg model-button tests passed"
