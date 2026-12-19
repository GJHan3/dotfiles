#!/usr/bin/env bash
# Fail real local init and sync operations and check both the sidebar and the leader.
set -euo pipefail
unset NO_COLOR
source "$(dirname "${BASH_SOURCE[0]}")/repo-fixture.bash"

base="$AGENT_MSG_STATE_DIR/workspaces/leader-$(node -p 'require("crypto").createHash("sha1").update(process.argv[1]).digest("hex").slice(0,8)' "$leader")"
active=%0
errors=0
problem() { echo "$team: $*" >&2; errors=$((errors + 1)); }
cleanup_permissions() {
  chmod u+w "$base" "$base/只读" 2>/dev/null || true
  cleanup
}
trap cleanup_permissions EXIT
start_case() {
  team="$1"
  echo "testing $team"
  proposal "$team" "$active"
  if [[ "$(view | grep '🪞')" == *Clear* ]]; then click '🪞' right; fi
  wait_for '🪞 none'
}
approve() { click '🚀 Open 2' right; }
no_members() {
  [[ -z "$(named "$team:架构")$(named "$team:开发")" ]] || fail "$team opened"
}
check_failed() {
  local log reason color rows i asked
  wait_for ' failed'
  wait_for 'Close'
  job="$(find "$AGENT_MSG_STATE_DIR/sync" -name '*.json')"
  [[ -f "$job" && "$(job_field status)" == failed && "$(job_field team)" == "$team" ]] || fail "bad task $job"
  [[ "$(job_field step)" == "$1" ]] || fail "$team failed at $(job_field step), expected $1"
  log="$(job_field log)"
  [[ -s "$log" && -n "$(job_field error)" ]] || problem "$team missing log or reason: $log"
  expect "failure log" "$(view)" "${log##*/}"
  color="$(t capture-pane -ep -t "$sidebar" | grep '╭' | head -1)"
  expect "failure border" "$color" '255;117;127'
  reason="$(view | awk '/❌ / {show=1} /📂 / {show=0} show {print}')"
  rows="$(printf '%s\n' "$reason" | wc -l)"
  [[ -n "$reason" && "$rows" -le 3 ]] || fail "missing or long error: $reason"
  [[ "$reason" != *://* && "$reason" != *'fatal:'* && "$reason" != *'error:'* ]] || problem "unfiltered reason: $reason"
  if [[ "$team" == 清单失联 ]]; then
    t resize-pane -t "$sidebar" -x 26
    sleep 1
    reason="$(view | awk '/❌ / {show=1} /📂 / {show=0} show {print}')"
    tail -n 1 <<<"$reason" | grep -Eq '… *│$' || problem "truncation not marked at end: $reason"
    t resize-pane -t "$sidebar" -x 112
  fi
  asked="$(node -p 'require(process.argv[1]).open.proposal.id' "$job")"
  for ((i=0; i<150; i++)); do
    [[ "$(t capture-pane -p -J -S - -t "$active")" != *"「${team}」的组队申请（#${asked}）已批准，但 repo 工作区同步失败"*"$log"* ]] || break
    sleep 0.2
  done
  ((i < 150)) || fail "$team leader missing failure or log: $(t capture-pane -p -J -S - -t "$active")"
  no_members
  close_job ' failed'
}
# The application stays open on a validation error. Repairing the same proposal works.
retry_open() {
  local color
  wait_for "$1"
  color="$(t capture-pane -ep -t "$sidebar" | grep -F "$1")"
  expect "approval error" "$color" '255;117;127'
  [[ ! -e "$base/$team" && -z "$(find "$AGENT_MSG_STATE_DIR/sync" -name '*.json')" ]] || fail "state leaked for $team"
  [[ "$(cards)" != *' failed'* && "$(t capture-pane -p -J -S - -t "$active")" != *"「${team}」"* ]] || fail "settled $team"
  no_members
  wait_for '🚀 Open 2'
  approve
  wait_team "$team"
  check_dir "$team:开发" "$base/$team/kernel/src"
  msg team --from "$sidebar" pause "$(named "$team:开发")"
}

start_case 清单失联
mv "$remotes/manifest.git" "$remotes/hidden.git"
approve
check_failed init
mv "$remotes/hidden.git" "$remotes/manifest.git"

start_case 项目失联
mv "$remotes/extra.git" "$remotes/hidden.git"
approve
check_failed sync
mv "$remotes/hidden.git" "$remotes/extra.git"

start_case 清单分支
git --git-dir="$remotes/manifest.git" update-ref refs/heads/other HEAD
git --git-dir="$remotes/manifest.git" symbolic-ref HEAD refs/heads/other
git --git-dir="$remotes/manifest.git" update-ref -d refs/heads/main
approve
check_failed init
git --git-dir="$remotes/manifest.git" update-ref refs/heads/main HEAD
git --git-dir="$remotes/manifest.git" symbolic-ref HEAD refs/heads/main

local_xml="$leader/.repo/local_manifests/extra.xml"
cp "$local_xml" "$TEST_DIR/original.xml"
echo '<manifest><project name="extra" revision="missing" /></manifest>' >"$local_xml"
start_case 项目分支
approve
check_failed sync
echo '<manifest><broken>' >"$local_xml"
start_case 解析
approve
check_failed sync
cp "$TEST_DIR/original.xml" "$local_xml"

start_case 只读
hold_sync "$team"
chmod a-w "$base/$team"
rm "$TEST_DIR/hold"
check_failed sync
chmod u+w "$base/$team"

start_case 建目录
chmod a-w "$base"
approve
chmod u+w "$base"
retry_open '建不了团队的 repo 工作区'

# The picker validated the original mirror. Change it immediately before approval
# to exercise the second validation by team open, independently of the UI cache.
for team in 移走 损坏; do
  start_case "$team"
  select_mirror mirror
  wait_for 'Clear'
  origin="$mirror"
  if [[ "$team" == 损坏 ]]; then origin="$mirror/.repo/manifests.git/config"; fi
  # Each redraw checks the mirror again and greys out Open 2: pause the sidebar, so that the click
  # lands on the screen drawn before the mirror broke and team open has to refuse it (§22).
  wait_for '🚀 Open 2'
  pid="$(t display-message -p -t "$sidebar" '#{pane_pid}')"
  [[ "$(ps -o args= -p "$pid")" == *sidebar.mjs* ]] || fail "the pane does not run the sidebar: $(ps -o args= -p "$pid")"
  kill -STOP "$pid"
  mv "$origin" "$TEST_DIR/away"
  (approve) || { kill -CONT "$pid"; exit 1; }
  kill -CONT "$pid"
  wait_for '不能用'
  mv "$TEST_DIR/away" "$origin"
  retry_open '不能用'
done

# Isolate the missing launcher in a separate workspace. The private server has no
# system repo on its PATH, even when another repo is installed on the host.
leader="$TEST_DIR/other"
mkdir "$leader"
init_workspace "$leader"
mv "$TEST_DIR/bin/repo" "$TEST_DIR/away"
mv "$leader/.repo/repo/repo" "$TEST_DIR/unavailable"
mkdir "$TEST_DIR/commands"
for command in bash node tmux git ps awk sed grep tr dirname basename cut sort head tail cat wc mkdir sleep uname date pgrep id readlink env zsh; do
  ln -s "$(type -P "$command")" "$TEST_DIR/commands/$command"
done
t set-environment -g PATH "$TEST_DIR/bin:$TEST_DIR/commands"
active="$(t new-window -P -F '#{pane_id}' -t work: -c "$leader" 'exec /bin/bash -ic claude')"
sleep 1
start_case 无命令
approve
check_failed init
((errors == 0)) || fail "$errors failure checks failed"
echo "agent-msg repo-fail tests passed"
