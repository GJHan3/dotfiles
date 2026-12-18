#!/usr/bin/env bash
# Only a delivered question from the owner to the team lead supersedes the plan.
set -euo pipefail
source "$(dirname "$0")/team-fixture.bash"
start_tmux work
button="$(t new-window -dP -F '#{pane_id}' -t work: 'exec cat')"
t set-option -pt "$button" @agent_msg_sidebar 1
open_team 计划 3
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
sleep 1 # task-arrived runs asynchronously
assert_plan none 1

number="$(question_number "$(msg ask --from %0 计划 下一项任务)")"
wait_list "plan: planning a new task (#$number)"
assert_plan "$number" 1
save_plan
echo "agent-msg plan tests passed"
