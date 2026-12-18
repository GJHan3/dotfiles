#!/usr/bin/env bash
# Open teams through the sidebar command, then change the real client size.
set -euo pipefail
source "$(dirname "$0")/team-fixture.bash"
client() { tmux -u -S "$TEST_DIR/client" "$@"; }
open_team() { # name, total size including architect
  local proposal id members
  members='{"name":"开发","type":"codex","role":"实现"},{"name":"测试","type":"claude","role":"验证"}'
  if [[ $2 == 4 ]]; then members+=',{"name":"审查","type":"claude","role":"检查"}'; fi
  proposal="$(printf '{"team":"%s","goal":"检查排版","members":[%s]}' "$1" "$members" | msg propose --from %0)"
  [[ $proposal =~ Proposal\ #([0-9]+) ]] || fail "$proposal"
  id=${BASH_REMATCH[1]}
  printf '{"team":"%s","members":[{"name":"架构","expert":"架构","type":"claude","role":"设计"},%s]}' "$1" "$members" |
    msg team --from "$button" open "$id"
  wait_list "team: $1 (lead)"
}
wait_grid() {
  local i
  for ((i=0; i<30; i++)); do
    if grid_matches "$@"; then return; fi
    sleep 0.1
  done
  check_grid "$@"
}
start_tmux work
t set-option -t work status off
button="$(t new-window -dP -F '#{pane_id}' -t work: 'exec cat')"
t set-option -pt "$button" @agent_msg_sidebar 1
wait_for_leader() { t capture-pane -pt %0 | grep '›' >/dev/null; }
for _ in $(seq 50); do wait_for_leader && break; sleep 0.1; done
open_team three 3
check_grid work:three 3 194x43 detached
open_team four 4
check_grid work:four 4 194x43 detached

# The first attach must also release fixed windows in the background.
t select-window -t work:0
client -f /dev/null new-session -d -x 200 -y 50 "unset TMUX; exec tmux -u -S '$TEST_DIR/socket' attach -t work"
wait_grid work:three 3 200x50 attached
wait_grid work:four 4 200x50 attached
for _ in $(seq 60); do
  if node -e 'const {width,height}=require(process.argv[1]);process.exit(width===200 && height===50 ? 0 : 1)' "$AGENT_MSG_STATE_DIR/window-size.json" 2>/dev/null; then break; fi
  sleep 0.1
done
[[ -f "$AGENT_MSG_STATE_DIR/window-size.json" ]] || fail "missing saved window size"
client kill-server
for _ in $(seq 40); do [[ "$(t display-message -pt %0 '#{session_attached}')" == 0 ]] && break; sleep 0.1; done
open_team remembered 3
check_grid work:remembered 3 200x50 detached

# Even a saved size that cannot contain the grid must leave usable member panes.
printf '{"width":80,"height":24}\n' >"$AGENT_MSG_STATE_DIR/window-size.json"
open_team tiny 4
tiny="$(t display-message -pt work:tiny '#{window_width}x#{window_height}')"
check_grid work:tiny 4 "$tiny" detached

client -f /dev/null new-session -d -x 120 -y 40 "unset TMUX; exec tmux -u -S '$TEST_DIR/socket' attach -t work"
wait_grid work:remembered 3 120x40 attached
open_team small 4
check_grid work:small 4 120x40 attached
t select-window -t work:small
client resize-window -x 200 -y 50
wait_grid work:small 4 200x50 attached
side="$(t split-window -dhf -l 36 -t work:small -P -F '#{pane_id}' 'exec cat')"
t set-option -pt "$side" @agent_msg_sidebar 1
wait_grid work:small 4 200x50 attached 36
# Model restoreWidth after the daemon has recorded the wider window. tmux
# itself may expand the sidebar early, so keep it narrow until that first pass.
client resize-window -x 18 -y 50
for _ in $(seq 30); do
  [[ "$(t display-message -pt "$side" '#{pane_width}')" -lt 12 ]] && break
  sleep 0.1
done
[[ "$(t display-message -pt "$side" '#{pane_width}')" -lt 12 ]] || fail "sidebar did not shrink"
client resize-window -x 204 -y 50
for _ in $(seq 30); do
  [[ "$(t display-message -pt "$side" '#{window_width}')" == 204 ]] && break
  sleep 0.1
done
t resize-pane -t "$side" -x 10
wait_grid work:small 4 204x50 attached 10
for _ in $(seq 40); do
  [[ "$(t display-message -pt "$side" '#{@agent_msg_arranged}')" == *204x50* ]] && break
  sleep 0.1
done
t resize-pane -t "$side" -x 36
sleep 4
[[ -z "$(t display-message -pt "$side" '#{@agent_msg_user_layout}')" ]] ||
  fail "sidebar restoration marked as a manual resize: $(t list-panes -t "$side" -F '#{pane_width}x#{pane_height}')"
check_grid work:small 4 204x50 attached 36
client resize-window -x 164 -y 46
wait_grid work:small 4 164x46 attached 36

t select-window -t work:remembered
client resize-window -x 201 -y 51
wait_grid work:remembered 3 201x51 attached
# tmux can produce an even grid by itself before the daemon observes the resize.
for _ in $(seq 30); do
  [[ "$(t display-message -pt work:remembered '#{@agent_msg_arranged}')" == *201x51* ]] && break
  sleep 0.1
done
before="$(t display-message -pt work:remembered '#{window_layout}')"
t resize-pane -t work:remembered.0 -R 6
manual="$(t display-message -pt work:remembered '#{window_layout}')"
[[ "$manual" != "$before" ]] || fail "resize-pane did not move a border"
sleep 4
[[ "$(t display-message -pt work:remembered '#{window_layout}')" == "$manual" ]] || fail "manual resize was lost"
echo "agent-msg layout tests passed"
