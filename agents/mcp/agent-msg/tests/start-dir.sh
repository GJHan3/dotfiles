#!/usr/bin/env bash
# Members start in their own directory even when the tmux server's directory was deleted: tmux then
# ignores "-c" of split-window and new-window, and the new pane is in the deleted one (#1606).
set -euo pipefail
source "$(dirname "$0")/team-fixture.bash"

# The server starts in a directory that is deleted afterwards.
gone="${TEST_DIR}/gone"
mkdir "$gone"
cd "$gone"
start_tmux work
cd "$TEST_DIR"
# The sidebar, which approves the team, opens before: only the members are tested here.
tmux -u -S "$TEST_DIR/client" -f /dev/null new-session -d -x 180 -y 65 "unset TMUX; exec tmux -u -S '$TEST_DIR/socket' attach -t work"
msg sidebar work:0
button="$(sidebar)"
[[ -n "$button" ]] || fail "no sidebar"
rmdir "$gone"
[[ ! -d "$gone" ]] || fail "the server's directory is still there"
# As open_team, but says where the members are when the team does not come up.
# Each member in the project, named in full: a member without "dir" gets the home directory.
# A space and a quote check how the start command quotes it.
project="${TEST_DIR}/成员 it's"
mkdir "$project"
members="$(printf '{"name":"开发","type":"codex","role":"实现","dir":"%s"},{"name":"测试","type":"claude","role":"验证","dir":"%s"}' "$project" "$project")"
proposal="$(printf '{"team":"起点","goal":"检查目录","members":[%s]}' "$members" | msg propose --from %0)"
[[ $proposal =~ Proposal\ #([0-9]+) ]] || fail "$proposal"
opened="$(printf '{"team":"起点","members":[{"name":"架构","expert":"架构","type":"claude","role":"设计","dir":"%s"},%s]}' "$project" "$members" | msg team --from "$button" open "${BASH_REMATCH[1]}")"
for ((i = 0; i < 100; i++)); do
  [[ "$(msg list --all)" != *"team: 起点 (lead)"* ]] || break
  sleep 0.2
done
[[ "$(msg list --all)" == *"team: 起点 (lead)"* ]] ||
  fail "the team did not come up: $opened; panes: $(t list-panes -a -F '#{pane_id} #{@pane_name} exit=#{@agent_exit} dead=#{pane_dead} cwd=#{pane_current_path}')"

# The working directory of a process: /proc on Linux, lsof on macOS.
cwd_of() {
  if [[ -e "/proc/$1/cwd" ]]; then
    readlink "/proc/$1/cwd"
  else
    lsof -a -p "$1" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p'
  fi
}
# The agent: the child of the pane's shell, which runs it.
agent_of() {
  local i child
  for ((i = 0; i < 50; i++)); do
    child="$(pgrep -P "$1" | head -1 || true)"
    [[ -z "$child" ]] || { echo "$child"; return 0; }
    sleep 0.2
  done
}

want="$(cd "$project" && pwd -P)"
members="$(t list-panes -t work:起点 -F '#{pane_id} #{pane_pid} #{@pane_name}')"
[[ "$(wc -l <<<"$members")" -eq 3 ]] || fail "expected 3 members: $members"
sleep 2 # the check after the start, see AGENT_MSG_CHECK
while read -r pane pid name; do
  exited="$(t display-message -pt "$pane" '#{@agent_exit}')"
  [[ -z "$exited" ]] || fail "$name ($pane) quit with $exited: $(t capture-pane -pt "$pane" | grep -v '^$' | tail -3)"
  agent="$(agent_of "$pid")"
  [[ -n "$agent" ]] || fail "$name ($pane): no agent under the shell $pid"
  dir="$(cwd_of "$agent")"
  [[ "$dir" == "$want" ]] || fail "$name ($pane): agent $agent runs in '$dir', not '$want'"
done <<<"$members"
echo "agent-msg start-dir tests passed"
