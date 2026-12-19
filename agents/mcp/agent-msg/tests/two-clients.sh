#!/usr/bin/env bash
# A team window follows the terminal that is in use (leader #1625): one session of a private tmux
# with two clients of different sizes, 161x35 and 254x49, used in turn. Each time the window
# gets the size of the client used last, is not "manual" nor larger than that client, and its
# members share it again in equal cells. The clients are tmux attach commands in panes of a second
# private tmux server, sized by those panes; a key through one of them makes it the one in use.
# The tmux server loads the repository's tmux.conf, whose window-resized hook arranges the
# members; "agent-msg" in the test's own HOME points to this checkout, as ./bootstrap.sh --link
# would make it.
set -euo pipefail
source "$(dirname "$0")/team-fixture.bash"
client() { tmux -u -S "$TEST_DIR/client" "$@"; } # the terminals; the fixture's cleanup ends it
start_tmux work
mkdir -p "$HOME/.local/bin"
ln -s "$PROGRAM_DIR/agent-msg.sh" "$HOME/.local/bin/agent-msg"
t source-file "$PROGRAM_DIR/../../../tmux/.tmux.conf"
t set-option -t work status off # so that a window is as high as its client
button="$(t new-window -dP -F '#{pane_id}' -t work: 'exec cat')"
t set-option -pt "$button" @agent_msg_sidebar 1
for _ in $(seq 50); do t capture-pane -pt %0 | grep -q '›' && break; sleep 0.1; done
open_team 两边 3
window="$(t display-message -p -t work:两边 '#{window_id}')" || fail "no team window: $(t list-windows -a)"
# Opened while no terminal is attached, it still gets no fixed size of its own.
[[ "$(t show-options -wqv -t "$window" window-size)" != manual ]] || fail "a new team window is manual: $(t display-message -p -t "$window" '#{window_width}x#{window_height}')"
[[ -z "$(t show-options -wqv -t "$window" @agent_msg_fixed_size)" ]] || fail "a new team window is fixed"
t select-window -t "$window"

# Two terminals on the same session.
client -f /dev/null new-session -d -s small -x 161 -y 35 "unset TMUX; exec tmux -u -S '$TEST_DIR/socket' attach -t work"
client new-session -d -s large -x 254 -y 49 "unset TMUX; exec tmux -u -S '$TEST_DIR/socket' attach -t work"
for _ in $(seq 50); do [[ "$(t display-message -p -t work: '#{session_attached}')" == 2 ]] && break; sleep 0.1; done
[[ "$(t display-message -p -t work: '#{session_attached}')" == 2 ]] || fail "two clients did not attach: $(t list-clients)"

size_of() { t display-message -p -t "$window" '#{window_width}x#{window_height}'; }
# The members share the window in equal cells: one row of 3 here, as wide as the window without the
# sidebar at the right, if there is one, and as high as it below the border with their names
# (pane-border-status top).
grid_is_even() { # <width>x<height>
  t list-panes -t "$window" -F '#{pane_left} #{pane_top} #{pane_width} #{pane_height} #{@agent_msg_sidebar}' |
    awk -v w="${1%x*}" -v h="${1#*x}" '
      $5 == "1" { side = $3 + 1; next }
      { n++; if (n == 1 || $3 < minw) minw = $3; if ($3 > maxw) maxw = $3; sum += $3; if ($4 != h - 1 || $2 != 1) bad = 1 }
      END { exit (bad || n != 3 || maxw - minw > 1 || sum + n - 1 + side != w) }'
}
use() { # <small|large>: a key through that terminal, one tmux binds to nothing
  client send-keys -t "$1" C-b F12
}
check_follows() { # <small|large> <width>x<height> <what>
  local i size
  use "$1"
  for ((i = 0; i < 100; i++)); do
    [[ "$(size_of)" == "$2" ]] && grid_is_even "$2" && break
    sleep 0.1
  done
  size="$(size_of)"
  [[ "$size" == "$2" ]] || fail "$3: the window is $size, not $2 of the $1 terminal: $(t list-clients -F '#{client_tty} #{client_width}x#{client_height} #{client_activity}')"
  [[ "$(t show-options -wqv -t "$window" window-size)" != manual ]] || fail "$3: the team window is manual"
  [[ -z "$(t show-options -wqv -t "$window" @agent_msg_fixed_size)" ]] || fail "$3: the team window is still fixed"
  ((${size%x*} <= ${2%x*} && ${size#*x} <= ${2#*x})) || fail "$3: the window $size is larger than the terminal $2"
  grid_is_even "$2" || fail "$3: the members do not share $2 evenly: $(t list-panes -t "$window" -F '#{pane_left},#{pane_top} #{pane_width}x#{pane_height} sidebar=#{@agent_msg_sidebar}')"
}
check_follows small 161x35 "the small terminal first"
check_follows large 254x49 "then the large one"
check_follows small 161x35 "the small one again"
check_follows large 254x49 "the large one again"
# Several keys in a row through one terminal keep its size.
use large
sleep 4 # longer than FOLLOW_MS of size.mjs, so that the daemon has looked at the windows
[[ "$(size_of)" == 254x49 ]] || fail "the window left the size of the terminal in use: $(size_of)"
echo "agent-msg two-clients tests passed"
