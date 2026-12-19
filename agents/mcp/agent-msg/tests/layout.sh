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
# Opened in a session without a terminal, a team window has the session's default-size, which
# agent-msg sets first: that of the terminal used last on the server, 200x50 without one, or
# larger where each member needs 60x20 (sessionSize in size.mjs). It is not fixed, and its members
# share it in an even grid.
open_team three 3
check_grid work:three 3 200x50 detached
open_team four 4
check_grid work:four 4 200x50 detached
expect "the session's default-size" "$(default_size work:four)" 200x50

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
check_grid work:remembered 3 200x50 detached
# New members for a team whose window is too small, in a session without a terminal: the window
# grows to that size first, and is not left "manual".
open_team grow 3
t resize-window -t work:grow -x 100 -y 30
t set-option -wu -t work:grow window-size
[[ "$(t display-message -p -t work:grow '#{window_width}x#{window_height}')" == 100x30 ]] || fail "could not make the window small: $(t display-message -p -t work:grow '#{window_width}x#{window_height}')"
newcomer='{"name":"新人","type":"claude","role":"帮忙"}'
added="$(printf '{"team":"grow","goal":"加人","members":[%s]}' "$newcomer" | msg propose --from %0)"
[[ $added =~ Proposal\ #([0-9]+) ]] || fail "no proposal to add a member: $added"
printf '{"team":"grow","members":[%s]}' "$newcomer" | msg team --from "$button" open "${BASH_REMATCH[1]}" >/dev/null
for _ in $(seq 100); do [[ "$(t list-panes -t work:grow -F x | grep -c x)" == 4 ]] && break; sleep 0.2; done
[[ "$(t list-panes -t work:grow -F x | grep -c x)" == 4 ]] || fail "the member did not join: $(t list-panes -t work:grow -F '#{@pane_name}')"
wait_grid work:grow 4 200x50 detached
t kill-window -t work:grow
# A terminal attached to another session counts as the one used last: 120x40 is narrower than
# 3 members of 60 columns need (182), and higher than one row of them (21).
t new-session -d -s other -x 80 -y 24 'exec cat'
client -f /dev/null new-session -d -s elsewhere -x 120 -y 40 "unset TMUX; exec tmux -u -S '$TEST_DIR/socket' attach -t other"
for _ in $(seq 40); do [[ "$(t list-clients | wc -l | tr -d ' ')" == 1 ]] && break; sleep 0.1; done
open_team elsewhere 3
check_grid work:elsewhere 3 182x40 detached
client kill-server
for _ in $(seq 40); do [[ -z "$(t list-clients)" ]] && break; sleep 0.1; done
t kill-session -t other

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

# A team window opened by an older version has neither @agent_msg_team_window nor
# @agent_msg_arranged: the daemon marks every window with members of a team (@team_name panes)
# within a few seconds, and records the layout it has then, so that marking moves nothing, not even
# a layout that is not even. Only a new size arranges the members again.
open_team marked 3
t select-window -t work:marked
wait_grid work:marked 3 201x51 attached
members() { t list-panes -t work:marked -F '#{pane_id}'; }
sizes() { t list-panes -t work:marked -F '#{pane_id} #{pane_left},#{pane_top} #{pane_width}x#{pane_height}'; }
screens() { local pane; for pane in $(members); do t capture-pane -p -t "$pane"; echo "--- $pane"; done; }
t set-option -wu -t work:marked @agent_msg_team_window
t set-option -wu -t work:marked @agent_msg_arranged
t resize-pane -t "$(members | head -n 1)" -R 20
uneven="$(sizes)"
grid_matches work:marked 3 201x51 attached && fail "the layout is still even: $uneven"
ids="$(members)"
shown="$(screens)"
for _ in $(seq 100); do [[ "$(t show-options -wqv -t work:marked @agent_msg_team_window)" == 1 ]] && break; sleep 0.1; done
[[ "$(t show-options -wqv -t work:marked @agent_msg_team_window)" == 1 ]] || fail "the team window was not marked again"
for _ in $(seq 100); do [[ -n "$(t show-options -wqv -t work:marked @agent_msg_arranged)" ]] && break; sleep 0.1; done
[[ -n "$(t show-options -wqv -t work:marked @agent_msg_arranged)" ]] || fail "no layout recorded with the mark"
sleep 4 # longer than FOLLOW_MS of size.mjs: the daemon has looked at the window again
[[ "$(members)" == "$ids" ]] || fail "the members changed while marking: $ids -> $(members)"
[[ "$(sizes)" == "$uneven" ]] || fail "marking moved the panes:"$'\n'"$uneven"$'\n---\n'"$(sizes)"
[[ "$(screens)" == "$shown" ]] || fail "the screens of the members changed while marking:"$'\n'"$shown"$'\n---\n'"$(screens)"
# A new size: the members share it evenly again, as @agent_msg_arranged says.
client resize-window -x 150 -y 40
wait_grid work:marked 3 150x40 attached
for _ in $(seq 100); do [[ "$(t display-message -pt work:marked '#{@agent_msg_arranged}')" == 150x40* ]] && break; sleep 0.1; done
[[ "$(t display-message -pt work:marked '#{@agent_msg_arranged}')" == 150x40* ]] || fail "the marked window was not arranged at 150x40: $(t display-message -pt work:marked '#{@agent_msg_arranged}')"
echo "agent-msg layout tests passed"
