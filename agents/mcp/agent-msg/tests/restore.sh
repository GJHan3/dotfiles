#!/usr/bin/env bash
# Tests saving the teams and opening them again after tmux was stopped, with simulated agents
# and conversations in a private home directory.
set -euo pipefail

# CI runs this script on both platforms, including tmux versions without modal panes.
"$(dirname "$0")/layout.sh"
"$(dirname "$0")/plans.sh"
"$(dirname "$0")/background.sh"
source "$(dirname "$0")/team-fixture.bash"
# What agent-msg asks claude and codex about models, see fake-model-cli.sh.
"${PROGRAM_DIR}/tests/fake-model-cli.sh" "${TEST_DIR}/cli"
export PATH="${TEST_DIR}/cli:${PATH}"

# The program behind a pane, and its arguments.
process_of() { pgrep -P "$(t display-message -p -t "$1" '#{pane_pid}')" | head -n 1; }
arguments_of() { command_line "$(process_of "$1")"; }
pane_named() { t list-panes -a -F '#{pane_id} #{@team_name}:#{@pane_name}' | sed -n "s/ $1\$//p"; }

# #1079: a Codex developer gets its model from Settings.
mkdir -p "${XDG_CONFIG_HOME}/agent-msg"
printf '{"models":{"developer":{"codex":{"model":"gpt-6.2-astra","effort":"high"}}}}' >"${XDG_CONFIG_HOME}/agent-msg/team.json"
start_tmux 工作
sleep 1
# The sidebar is only allowed to do this, so a pane stands in for it.
button="$(t new-window -d -P -F '#{pane_id}' -t 工作: 'exec cat')"
t set-option -p -t "$button" @agent_msg_sidebar 1
printf '{"team":"贪吃蛇","goal":"做游戏","members":[{"name":"开发","type":"codex","role":"写代码"},{"name":"测试","type":"claude","role":"写测试"}]}' |
  msg propose --from %0 >/dev/null
printf '{"team":"贪吃蛇","members":[{"name":"架构","expert":"架构","type":"claude","role":"设计","dir":"%s"},{"name":"开发","type":"codex","role":"写代码","dir":"%s","access":"auto"},{"name":"测试","expert":"代码审查","role":"写测试","dir":"%s"}]}' \
  "${TEST_DIR}/项目" "${TEST_DIR}/项目" "${TEST_DIR}/项目" | msg team --from "$button" open 1
wait_list 'team: 贪吃蛇 (lead)'
sleep 1

check_grid "$(pane_named 贪吃蛇:架构)" 3 194x43 detached

# Claude keeps the conversation of each process, and Codex a file that begins with the briefing.
mkdir -p "${HOME}/.claude/sessions" "${HOME}/.claude/projects/x" "${HOME}/.codex/sessions/2026/12/14"
leader=11111111-1111-4111-8111-111111111111
lead=22222222-2222-4222-8222-222222222222
codex=33333333-3333-4333-8333-333333333333
claude_conversation() { # <pane> <conversation>
  printf '{"sessionId":"%s","cwd":"%s"}' "$2" "${TEST_DIR}/项目" >"${HOME}/.claude/sessions/$(process_of "$1").json"
  echo '{}' >"${HOME}/.claude/projects/x/$2.jsonl"
}
# The leader was started with "exec", so its shell may have become the agent itself.
leader_pid="$(process_of %0 || true)"
[[ -n "$leader_pid" ]] || leader_pid="$(t display-message -p -t %0 '#{pane_pid}')"
printf '{"sessionId":"%s","cwd":"%s"}' "$leader" "${TEST_DIR}/项目" >"${HOME}/.claude/sessions/${leader_pid}.json"
echo '{}' >"${HOME}/.claude/projects/x/${leader}.jsonl"
claude_conversation "$(pane_named 贪吃蛇:架构)" "$lead"
printf '{"type":"session_meta"}\n{"text":"你是「贪吃蛇」团队的组员「开发」，由用户批准"}\n' >"${HOME}/.codex/sessions/2026/12/14/rollout-2026-12-14T10-00-00-${codex}.jsonl"
printf '{"type":"session_meta"}\n{"text":"你是「别的」团队的组员「开发」"}\n' >"${HOME}/.codex/sessions/2026/12/14/rollout-2026-12-14T11-00-00-44444444-4444-4444-8444-444444444444.jsonl"
# A changed role is saved as well, by the daemon.
t set-option -p -t "$(pane_named 贪吃蛇:开发)" @agent_role 只写核心代码
for _ in $(seq 50); do ! grep -q 只写核心代码 "${AGENT_MSG_STATE_DIR}/teams.json" 2>/dev/null || ! grep -q "$codex" "${AGENT_MSG_STATE_DIR}/teams.json" || break; sleep 0.2; done
archive="$(cat "${AGENT_MSG_STATE_DIR}/teams.json")"
for text in "$leader" "$lead" "$codex" 只写核心代码 做游戏; do expect "archive" "$archive" "$text"; done
source "$PROGRAM_DIR/tests/codex-sandbox.bash"
sandbox="$(expected_codex_sandbox "$HOME")"
expect "auto Codex before restore" "$(arguments_of "$(pane_named 贪吃蛇:开发)")" "$sandbox"
expect "the model by Settings" "$(arguments_of "$(pane_named 贪吃蛇:开发)")" '-m gpt-6.2-astra'
expect "the archive keeps the model" "$archive" 'gpt-6.2-astra'
# A member with the agent's own model says so: "Default", which an archive of an older version
# does not have.
for name in 架构 测试; do
  expect "$name is Default" "$(t display-message -p -t "$(pane_named "贪吃蛇:${name}")" '#{@agent_model} #{@agent_effort}')" 'Default Default'
done
# Settings change while the team is closed, also for the roles that were Default; it goes on with
# the models it had.
printf '{"models":{"developer":{"codex":{"model":"gpt-6-luna","effort":"low"}},"architect":{"claude":{"model":"opus","effort":"high"}},"tester":{"codex":{"model":"gpt-6-luna","effort":"low"}}}}' >"${XDG_CONFIG_HOME}/agent-msg/team.json"

# Everything stops, and only an unrelated session is there afterwards.
t kill-server
for _ in $(seq 50); do ! t list-sessions >/dev/null 2>&1 || sleep 0.1; done
sleep 1
start_tmux 新的
sleep 1
button="$(t new-window -d -P -F '#{pane_id}' -t 新的: 'exec cat')"
t set-option -p -t "$button" @agent_msg_sidebar 1
id="$(node -p 'JSON.parse(require("fs").readFileSync(process.env.AGENT_MSG_STATE_DIR + "/teams.json"))[0].id')"
expect "restoring as an agent" "$(msg team --from %0 restore "$id" 200 50)" 'only the user can do this'
restored="$(msg team --from "$button" restore "$id" 200 50)"
[[ "$restored" =~ ^%[0-9]+$ ]] || fail "not restored: $restored"
wait_list 'team: 贪吃蛇 (lead)'
wait_list 'role: 只写核心代码'
wait_list 'leader of: 贪吃蛇'
expect "session" "$(t display-message -p -t "$restored" '#{session_name}')" '工作'
sleep 1
check_grid "$(pane_named 贪吃蛇:架构)" 3 194x43 detached
expect "the leader goes on" "$(arguments_of "$restored")" "--resume ${leader}"
expect "the lead goes on" "$(arguments_of "$(pane_named 贪吃蛇:架构)")" "--resume ${lead}"
expect "Codex goes on" "$(arguments_of "$(pane_named 贪吃蛇:开发)")" "resume ${codex}"
# Both the model and the sandbox must precede resume, see TYPES in team.mjs.
restored_args="$(arguments_of "$(pane_named 贪吃蛇:开发)")"
model_args='-m gpt-6.2-astra -c model_reasoning_effort="high"'
expect "restored auto Codex" "$restored_args" "--approve-for-me -c check_for_update_on_startup=false $model_args $sandbox resume $codex"
expect_no_codex_sandbox "restored Claude" "$(arguments_of "$(pane_named 贪吃蛇:架构)")"
[[ "$(arguments_of "$(pane_named 贪吃蛇:开发)")" != *gpt-6-luna* ]] || fail "restored with the new setting: $(arguments_of "$(pane_named 贪吃蛇:开发)")"
archived() { # <id>: "<paused> <members>" of that team in teams.json
  ID="$1" node -p 'const team = JSON.parse(require("fs").readFileSync(process.env.AGENT_MSG_STATE_DIR + "/teams.json")).find(({ id }) => id === process.env.ID); team ? team.paused + " " + team.members.length : "no team"' 2>&1
}
wait_paused() { # <id>: until the archive has it paused, at most 20 seconds
  for _ in $(seq 100); do [[ "$(archived "$1")" != "true "* ]] || return 0; sleep 0.2; done
}
still_default() { # <name>: no model and no effort, whatever Settings say now
  local args
  args="$(arguments_of "$(pane_named "贪吃蛇:$1")")"
  [[ "$args" != *--model* && "$args" != *--effort* && "$args" != *' -m '* && "$args" != *model_reasoning_effort* ]] || fail "$1 was Default, but restored with: $args"
}
still_default 架构
still_default 测试
new="$(arguments_of "$(pane_named 贪吃蛇:测试)")"
[[ "$new" != *--resume* ]] || fail "a conversation that does not exist was resumed: $new"
expect "a new conversation" "$new" '你是「贪吃蛇」团队的组员「测试」'
# The reviewer is a Codex expert: a profile with its instructions, in a Codex directory of its own.
expect "still the expert" "$new" '--profile agent-msg-expert'
expect "its instructions" "$(cat "${AGENT_MSG_STATE_DIR}"/codex/*/agent-msg-expert.config.toml 2>/dev/null)" '你是一名代码审查专家'
expect "directory" "$(t display-message -p -t "$(pane_named 贪吃蛇:开发)" '#{pane_current_path}')" '项目'
expect "twice" "$(msg team --from "$button" restore "$id" 200 50)" 'open already'

# Pausing closes the members at once, keeps everything, and the leader stays.
printf '{"now":"写蛇","steps":[{"step":"画地图","owner":"开发","status":"done"},{"step":"写蛇","owner":"开发","status":"blocked","why":"等设计"}]}' | msg plan --from "$(pane_named 贪吃蛇:架构)" >/dev/null
question="$(msg ask --from "$restored" 贪吃蛇 没做完的事)"
expect "a task" "$question" 'sent to 贪吃蛇:架构'
wait_list "planning a new task (#$(question_number "$question"))"
expect "pausing as an agent" "$(msg team --from "$restored" pause "$(pane_named 贪吃蛇:架构)")" 'only the user can do this'
before="$(t list-panes -a -F x | grep -c x)"
msg team --from "$button" pause "$(pane_named 贪吃蛇:测试)"
[[ "$(t list-panes -a -F x | grep -c x)" == "$((before - 3))" ]] || fail "not exactly the three members were closed"
expect "the leader stays" "$(t display-message -p -t "$restored" '#{session_name}')" '工作'
[[ "$(node -p 'Boolean(require(process.argv[1])[process.argv[2]].stale)' "$AGENT_MSG_STATE_DIR/plans.json" "$id")" == false ]] ||
  fail "pause kept the task marker"
expect "no open question" "$(msg status)" '0 question(s) waiting'
wait_paused "$id"
expect "the archive is complete" "$(archived "$id")" 'true 3'
expect "the leader is told" "$(t capture-pane -p -J -S - -t "$restored")" '暂停了「贪吃蛇」团队'
# A model that is no longer there: the current setting instead, and the restore says so.
ID="$id" node -e '
  const fs = require("fs"), file = process.env.AGENT_MSG_STATE_DIR + "/teams.json", teams = JSON.parse(fs.readFileSync(file, "utf8"));
  const member = teams.find(({ id }) => id === process.env.ID).members.find(({ name }) => name === "开发");
  member.model = "gpt-unknown-x";
  fs.writeFileSync(file, JSON.stringify(teams));'
resumed="$(msg team --from "$button" restore "$id" 200 50)"
expect "resuming" "$resumed" "$restored"
wait_list 'team: 贪吃蛇 (lead)'
sleep 1
expect "an unknown model gives way to Settings" "$(arguments_of "$(pane_named 贪吃蛇:开发)")" '-m gpt-6-luna'
expect "and the restore says so" "${resumed} $(t capture-pane -p -J -S - -t "$restored")" 'gpt-unknown-x'
still_default 架构 # after a pause, too
expect "the lead goes on after a pause" "$(arguments_of "$(pane_named 贪吃蛇:架构)")" "resume ${lead}"
expect "the reason" "$(arguments_of "$(pane_named 贪吃蛇:架构)")" '团队之前被用户暂停了'
expect "the plan stays" "$(msg list --all)" 'plan: 1/2 steps done; blocked: 写蛇'
again="$(msg ask --from "$restored" 贪吃蛇 恢复后的任务)"
wait_list "planning a new task (#$(question_number "$again"))"
expect "the architect stays" "$(t display-message -p -t "$(pane_named 贪吃蛇:架构)" '#{@team_architect}')" 1

# The daemon saves the teams again and again meanwhile: none of these saves may undo the pause.
(for _ in $(seq 10); do msg save-teams >/dev/null; sleep 0.1; done) &
saving=$!
msg team --from "$button" pause "$(pane_named 贪吃蛇:测试)"
wait "$saving"
wait_paused "$id"
expect "paused while saving" "$(archived "$id")" 'true 3'
msg team --from "$button" forget "$id"
t kill-session -t 工作
sleep 1
[[ "$(cat "${AGENT_MSG_STATE_DIR}/teams.json")" != *"$id"* ]] || fail "the team is still in the archive"
[[ "$(cat "${AGENT_MSG_STATE_DIR}/plans.json")" != *"$id"* ]] || fail "the plan of a deleted team is kept"
# A team in a git repository can have a work tree and a branch of its own. The directory of the
# leader stays as it is, and the work tree comes back after it was cleaned away and the team opened again.
repo="${TEST_DIR}/仓库"
git init -q "$repo"
mkdir -p "${repo}/子目录" && echo a >"${repo}/子目录/a"
git -C "$repo" add -A
git -C "$repo" -c user.email=t@t -c user.name=t commit -q -m first
echo dirty >"${repo}/没提交"
before_repo="$(git -C "$repo" status --porcelain)"
proposal="$(printf '{"team":"隔离组","goal":"改仓库","members":[{"name":"开发","type":"claude","role":"写代码"}]}' | msg propose --from %0 | grep -o '#[0-9]*' | head -n 1 | tr -d '#')"
[[ -n "$proposal" ]] || fail "no proposal"
printf '{"team":"隔离组","isolate":true,"members":[{"name":"架构","expert":"架构","type":"claude","role":"设计","dir":"%s"},{"name":"开发","type":"claude","role":"写代码","dir":"%s/子目录"}]}' "$repo" "$repo" >"${TEST_DIR}/open.json"
opened="$(msg team --from "$button" open "$proposal" <"${TEST_DIR}/open.json")"
[[ -z "$opened" ]] || fail "the team did not open: $opened"
wait_list 'team: 隔离组 (lead)'
sleep 1
developer="$(pane_named 隔离组:开发)"
place="$(t display-message -p -t "$developer" '#{pane_current_path}')"
expect "a work tree of its own" "$place" "worktrees/"
expect "the folder inside the repository" "$place" "/隔离组/子目录"
[[ "$place" != "${repo}"* ]] || fail "the member works in the directory of the leader: $place"
expect "a branch of its own" "$(git -C "$repo" branch --list 'team/*')" 'team/隔离组'
expect "the work tree is listed" "$(git -C "$repo" worktree list)" '隔离组'
expect "the members are told" "$(arguments_of "$developer")" '独立的 git 工作区里工作，分支是 team/隔离组'
[[ "$(git -C "$repo" status --porcelain)" == "$before_repo" ]] || fail "the repository of the leader was changed"
[[ ! -e "$(dirname "$place")/没提交" && ! -e "${place}/没提交" ]] || fail "an uncommitted file came along"
tree="$(git -C "$repo" worktree list --porcelain | sed -n 's/^worktree //p' | grep 隔离组)"
expect "same work tree for the architect" "$(t display-message -p -t "$(pane_named 隔离组:架构)" '#{pane_current_path}')" "/隔离组"

sleep 3 # the daemon saves meanwhile
msg team --from "$button" pause "$developer"
rm -rf "$tree" # cleaned away while the team was closed
id="$(node -p 'JSON.parse(require("fs").readFileSync(process.env.AGENT_MSG_STATE_DIR + "/teams.json")).find((team) => team.team === "隔离组").id')"
msg team --from "$button" restore "$id" 200 50 >/dev/null
wait_list 'team: 隔离组 (lead)'
sleep 1
[[ -f "${tree}/子目录/a" ]] || fail "the work tree was not made again"
expect "the member is back in it" "$(t display-message -p -t "$(pane_named 隔离组:开发)" '#{pane_current_path}')" '/隔离组/子目录'

echo "agent-msg restore tests passed"
