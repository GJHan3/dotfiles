#!/usr/bin/env bash
# Twelve manifest projects and a thirteenth from local_manifests, with three different roots.
set -euo pipefail
REPO_PROJECTS="kernel buildroot boot tools apps docs sdk video audio net tests ui"
source "$(dirname "${BASH_SOURCE[0]}")/repo-fixture.bash"

# Use a real include and keep the leader's two local changes. Start the leader
# inside a project so the built-in architect also gets a subdirectory.
echo '<manifest><include name="boards/foo.xml" /></manifest>' >"$leader/.repo/manifest.xml"
(cd "$leader" && repo sync -q -j2 --no-clone-bundle </dev/null)
head="$(t new-window -P -F '#{pane_id}' -t work: -c "$leader/kernel/src" 'exec /bin/bash -ic claude')"
sleep 1
printf '{"team":"集成","goal":"集成验证","members":[{"name":"开发","type":"claude","role":"构建","dir":"%s/board/buildroot/src"},{"name":"测试","type":"claude","role":"回归","dir":"%s/extra/src"}]}' "$leader" "$leader" |
  msg propose --from "$head"
sidebar="$(t list-panes -t "$head" -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1==1 {print $2}')"
t resize-pane -t "$sidebar" -x 112
click 'Review' right
expect_repo_default
wait_for '🪞 none'
click '🪞'
click '🔼 ..'
click '📁 mirror'
click 'Use this' right
wait_for 'Clear'
touch "$TEST_DIR/hold"
click '🚀 Open 3' right
wait_for '📥 sync'
job="$(find "$AGENT_MSG_STATE_DIR/sync" -name '*.json')"
tree="$(job_field path)"
for ((i=0; i<50; i++)); do
  [[ "$(job_field progress)" != *'/13)'* ]] || break
  sleep 0.2
done
expect "count all projects" "$(job_field progress)" '(0/13)'
wait_for '(0/13)'
grep -Fq 'repo list -p' "$(job_field log)" || fail "project list not logged"
rm "$TEST_DIR/hold"
wait_team 集成
# The replacement in a variable: bash 3.2 keeps the backslash of "\/" in it inside double quotes.
to=board/buildroot
check_projects "$tree" 集成 mirror "${REPO_PROJECTS/buildroot/$to}"
grep -Fq 'boards/foo.xml' "$tree/.repo/manifest.xml" || fail "manifest changed"
check_dir 集成:架构 "$tree/kernel/src"
check_dir 集成:开发 "$tree/board/buildroot/src"
check_dir 集成:测试 "$tree/extra/src"
[[ "$(t list-panes -a -F '#{@team_name}' | grep -cx 集成)" == 3 ]] || fail "wrong member count"
for member in 架构 开发 测试; do
  args="$TEST_DIR/args-$(named "集成:$member")"
  for ((i=0; i<50; i++)); do [[ ! -s "$args" ]] || break; sleep 0.1; done
  for cache in dl ccache; do
    path="$AGENT_MSG_STATE_DIR/workspaces/buildroot/$cache"
    [[ -d "$path" ]] && grep -Fxq "$path" "$args" || fail "$member missing shared $cache"
  done
done
echo "agent-msg repo-large tests passed"
