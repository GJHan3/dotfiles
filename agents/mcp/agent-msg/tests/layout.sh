#!/usr/bin/env bash
# Open teams through the sidebar command, then change the real client size.
set -euo pipefail
source "$(dirname "$0")/team-fixture.bash"
client() { tmux -u -S "$TEST_DIR/client" "$@"; }
# The daemon arranges the windows every 3 seconds (FOLLOW_MS in size.mjs), and slower on a slow
# machine: wait up to 10 seconds for it.
wait_grid() {
  local i
  for ((i=0; i<100; i++)); do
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
# Opened without a terminal, a team window has the size tmux gives it (default-size), is not
# enlarged for its members nor fixed, and its members share it in an even grid.
open_team three 3
check_grid work:three 3 "$(default_size work:three)" detached
open_team four 4
check_grid work:four 4 "$(default_size work:four)" detached

# Once a terminal is attached, each window gets its size when the terminal shows it (window-size
# latest), and the members are arranged again in it.
t select-window -t work:0
client -f /dev/null new-session -d -x 200 -y 50 "unset TMUX; exec tmux -u -S '$TEST_DIR/socket' attach -t work"
t select-window -t work:three
wait_grid work:three 3 200x50 attached
t select-window -t work:four
wait_grid work:four 4 200x50 attached
client kill-server
for _ in $(seq 40); do [[ "$(t display-message -pt %0 '#{session_attached}')" == 0 ]] && break; sleep 0.1; done
# Nothing remembers the size of the last terminal: a new window without one gets the size tmux gives
# it, also with a window-size.json from an older version, which is no longer read.
sleep 4 # longer than FOLLOW_MS of size.mjs, so that the daemon has looked at the windows
[[ ! -e "$AGENT_MSG_STATE_DIR/window-size.json" ]] || fail "a window size was saved: $(cat "$AGENT_MSG_STATE_DIR/window-size.json")"
printf '{"width":300,"height":90}\n' >"$AGENT_MSG_STATE_DIR/window-size.json"
open_team remembered 3
check_grid work:remembered 3 "$(default_size work:remembered)" detached
[[ "$(default_size work:remembered)" != 300x90 ]] || fail "the test needs a default size other than the saved one"

t select-window -t work:remembered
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
# The narrow window is arranged before it grows again.
for _ in $(seq 80); do
  [[ "$(t display-message -pt "$side" '#{@agent_msg_arranged}')" == 18x50* ]] && break
  sleep 0.1
done
[[ "$(t display-message -pt "$side" '#{@agent_msg_arranged}')" == 18x50* ]] ||
  fail "the narrow window was not arranged: $(t display-message -pt "$side" '#{@agent_msg_arranged}')"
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
check_grid work:small 4 204x50 attached 10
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
