#!/usr/bin/env bash
# Only a delivered question from the owner to the team lead supersedes the plan.
set -euo pipefail
source "$(dirname "$0")/team-fixture.bash"
unset NO_COLOR
start_tmux work
# The sidebar refreshes only in a visible window of an attached session.
tmux -u -S "$TEST_DIR/client" -f /dev/null new-session -d -x 180 -y 65 "unset TMUX; exec tmux -u -S '$TEST_DIR/socket' attach -t work"
sidebar() { t list-panes -t work:0 -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1 == 1 { print $2 }'; }
msg sidebar work:0
button="$(sidebar)"
open_team 计划 3
t select-window -t work:0
member() { t list-panes -t work:计划 -F '#{pane_id} #{@pane_name}' | awk -v name="$1" '$2 == name { print $1 }'; }
lead="$(member 架构)"
dev="$(member 开发)"
tester="$(member 测试)"
id="$(t display-message -pt "$lead" '#{@team_id}')"
plans="$AGENT_MSG_STATE_DIR/plans.json"
assert_plan() { # question number (or none), expected step count
  node -e '
    const [path, id, question, count] = process.argv.slice(1);
    const plan = require(path)[id];
    if (plan?.team !== "计划" || plan.steps.length !== Number(count) ||
        (count === "0" ? plan.now !== "" : plan.steps[0].step !== "旧步骤") ||
        (question === "none" ? "stale" in plan :
          !(plan.stale?.since > 0 && plan.stale.question === Number(question)))) process.exit(1);
  ' "$plans" "$id" "$1" "$2" || fail "expected plan $*: $(cat "$plans")"
}
save_plan() {
  expect "update_team_plan" "$(printf '%s' '{"now":"完成","steps":[{"step":"旧步骤","status":"done"}]}' |
    msg plan --from "$lead")" 'saved: 1/1 steps done'
  assert_plan none 1
}
wait_sidebar() {
  local i
  for ((i=0; i<60; i++)); do
    [[ "$(t capture-pane -pt "$button")" != *"$1"* ]] || return 0
    sleep 0.2
  done
  fail "missing $1: $(t capture-pane -pt "$button")"
}

# Both possible idle hints are misleading while the lead is planning.
check_planning() {
  wait_sidebar '📥 planning'
  local view
  view="$(t capture-pane -pt "$button")"
  [[ "$view" != *全部完成* && "$view" != *全队待命* && "$view" != *计划未完成* && "$view" != *1/1* && "$view" != *0/1* ]] ||
    fail "old plan shown: $view"
  node "$PROGRAM_DIR/tests/screen.mjs" "$1" "planning $2" <<<"$view" || fail "misaligned: $view"
}

# An unsubmitted task must not change the plan, even if already in the queue.
t send-keys -t "$lead" dialog Enter
wait_list 'busy'
question="$(msg ask --from %0 计划 首次任务)"
expect "not delivered yet" "$question" 'queued'
number="$(question_number "$question")"
[[ ! -f "$plans" || "$(cat "$plans")" != *"$id"* ]] || fail "marked before delivery"
t send-keys -t "$lead" 2
wait_list "plan: planning a new task (#$number)"
assert_plan "$number" 0
save_plan

# Messages in both directions, including an answer by the owner, are not new tasks.
expect "notice" "$(msg tell --from %0 "$lead" 注意事项)" 'sent to'
request="$(msg ask --from "$lead" %0 需要答复)"
expect "reply" "$(msg reply --from %0 "$(question_number "$request")" 同意)" 'sent to'
expect "peer" "$(msg ask --from "$dev" "$tester" 检查)" 'sent to'
expect "lead to member" "$(msg ask --from "$lead" "$dev" 继续)" 'sent to'
expect "member to lead" "$(msg ask --from "$tester" "$lead" 请复核)" 'sent to'
expect "owner to member" "$(msg ask --from %0 "$tester" 看一下)" 'sent to'
printf '更新职责' | msg team --from "$button" role "$lead"
expect "system notice" "$(t capture-pane -pJS - -t "$lead")" '用户修改了你的职责'
wait_sidebar '全部完成'
sleep 1 # task-arrived runs asynchronously
assert_plan none 1

number="$(question_number "$(msg ask --from %0 计划 下一项任务)")"
wait_list "plan: planning a new task (#$number)"
assert_plan "$number" 1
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
    [[ "$(t display-message -pt "$button" '#{pane_width}')" == "$width" ]] || fail "expected $width columns"
    if [[ $mode == NO_COLOR && "$(t capture-pane -ept "$button")" == *[34]8\;[25]\;* ]]; then
      fail "colors with NO_COLOR at $width columns"
    fi
    check_planning "$width" "$mode"
    if [[ $width == 36 ]]; then
      # On its own row the plan opens the previous steps for reference.
      row="$(t capture-pane -pt "$button" | awk '/📥 planning/ { print NR; exit }')"
      t send-keys -t "$button" -l $'\e[<0;8;'"$row"M$'\e[<0;8;'"$row"m
      wait_sidebar "new task #$number, planning"
      wait_sidebar '旧计划'
      wait_sidebar '旧步骤'
      t send-keys -t "$button" -l $'\e[<0;2;1M\e[<0;2;1m'
      wait_sidebar '📥 planning'
    fi
  done
done
# An unfinished plan would normally show the other idle hint.
printf '%s' '{"now":"等待","steps":[{"step":"旧步骤","status":"doing"}]}' | msg plan --from "$lead" >/dev/null
wait_sidebar '计划未完成，成员都在等'
number="$(question_number "$(msg ask --from %0 计划 替换未完成任务)")"
wait_list "plan: planning a new task (#$number)"
check_planning 60 NO_COLOR
save_plan
wait_sidebar '全部完成'
wait_sidebar '全队待命，等你派任务'
echo "agent-msg plan tests passed"
