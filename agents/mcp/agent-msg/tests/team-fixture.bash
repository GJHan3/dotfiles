#!/usr/bin/env bash
# Shared private tmux, daemon and fake CLI setup for team integration tests.
PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/agent-team-test.XXXXXX)"
unset TMUX TMUX_PANE CODEX_HOME
[[ "$(uname)" == Darwin ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8
NODE="$(node -p process.execPath)"
NODE_LIB="$(dirname "$(dirname "$NODE")")/lib" # Homebrew's node needs its library
mkdir -p "${TEST_DIR}/home" "${TEST_DIR}/state" "${TEST_DIR}/config" "${TEST_DIR}/bin" "${TEST_DIR}/项目"
export HOME="${TEST_DIR}/home" AGENT_MSG_STATE_DIR="${TEST_DIR}/state" XDG_CONFIG_HOME="${TEST_DIR}/config" AGENT_MSG_CHECK=2 AGENT_MSG_SELF_CHECK=0
t() { tmux -u -S "${TEST_DIR}/socket" "$@"; }
cleanup() {
  tmux -S "$TEST_DIR/client" kill-server 2>/dev/null || true
  t kill-server 2>/dev/null || true
  node "${PROGRAM_DIR}/daemon.mjs" stop >/dev/null 2>&1 || true
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT
# When set -e ends a test, say at which line.
trap 'echo "${0##*/}: line $LINENO: exit $?" >&2' ERR
fail() {
  echo "${0##*/} failed: $*" >&2
  [[ -z "${GITHUB_ACTIONS:-}" ]] || printf '::error title=agent-msg team test::%s\n' "${*//$'\n'/%0A}"
  exit 1
}
expect() { [[ "$2" == *"$3"* ]] || fail "$1: expected '$3', got: $2"; }
# The command line of a process. Linux reads it from /proc, because ps of procps 3.3.16 (Ubuntu
# 20.04) shows some UTF-8 characters, such as 团 and 目, as "?".
command_line() {
  if [[ -r "/proc/$1/cmdline" ]]; then
    tr '\0' ' ' <"/proc/$1/cmdline" | sed 's/ $//'
  else
    ps -ww -o args= -p "$1"
  fi
}
msg() { TMUX="$(t display-message -p '#{socket_path},#{pid},0')" "${PROGRAM_DIR}/agent-msg.sh" "$@" 2>&1 || true; }
for agent in claude codex; do
  cp "$NODE" "${TEST_DIR}/bin/${agent}"
  printf '%s() { DYLD_LIBRARY_PATH=%q %q %q "$@"; }\n' "$agent" "$NODE_LIB" "${TEST_DIR}/bin/${agent}" "${PROGRAM_DIR}/tests/fake-agent.mjs" >>"${HOME}/.bashrc"
done
start_tmux() { # <session>: with a claude
  t -f /dev/null new-session -d -s "$1" -x 80 -y 24 -c "${TEST_DIR}/项目" "exec /bin/bash -ic claude"
  t set-option -g default-shell /bin/bash
  t set-option -gw pane-border-status top
}
wait_list() { # wait until the list has a text
  local i
  for ((i = 0; i < 100; i++)); do
    [[ "$(msg list --all)" != *"$1"* ]] || return 0
    sleep 0.2
  done
  fail "'$1' is not in: $(msg list --all)"
}
# A grid of equal content rectangles, ignoring a full-height sidebar on the right. A team window
# is never fixed nor "manual": attached, it has the size of the terminal in use; detached, the size
# tmux gives it, which agent-msg does not enlarge (size.mjs).
grid_matches() { # pane, member count, width x height, attached/detached, optional sidebar width
  local format='#{pane_left} #{pane_top} #{pane_width} #{pane_height} #{@agent_msg_sidebar}#{@team_name}'
  local size
  size="$(t display-message -pt "$1" '#{window_width}x#{window_height}:#{session_attached}:#{@agent_msg_fixed_size}')"
  if [[ "$4" == detached ]]; then
    [[ "$size" == "$3:0:" ]] || return 1
  else
    [[ "$size" == "$3:1:" ]] || return 1
  fi
  [[ "$(t show-options -wqv -t "$1" window-size)" != manual ]] || return 1
  t list-panes -t "$1" -F "$format" | awk -v n="$2" -v w="${3%x*}" -v h="${3#*x}" -v side="${5:-0}" -v mode="$4" '
    $5 == "1" {
      if ($1+$3 != w || $2 != 1 || $3 != side || $4 != h-1) bad=1
      bars++; next
    }
    {
      members++
      if (members == 1 || $3 < minw) minw=$3
      if ($3 > maxw) maxw=$3
      if (members == 1 || $4 < minh) minh=$4
      if ($4 > maxh) maxh=$4
      if (!xs[$1]++) cols++
      if (!ys[$2]++) rows++
    }
    END {
      if (members != n || bars != (side > 0) || cols != (n == 4 ? 2 : n) || cols*rows != n) bad=1
      exit (bad || maxw-minw > 1 || maxh-minh > 1)
    }'
}
default_size() { t display-message -p -t "$1" '#{default-size}'; } # <pane or window>: what tmux gives a window without a terminal
check_grid() {
  grid_matches "$@" || fail "expected grid $*: $(t list-panes -t "$1" -F '#{window_width}x#{window_height} #{pane_left},#{pane_top} #{pane_width}x#{pane_height} fixed=#{@agent_msg_fixed_size} size=#{window-size} sidebar=#{@agent_msg_sidebar}')"
}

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
question_number() {
  [[ "$1" =~ Question\ #([0-9]+) ]] || fail "expected a question: $1"
  echo "${BASH_REMATCH[1]}"
}

# The plans and background status tests need a visible team and a real sidebar.
sidebar() { t list-panes -t work:0 -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1 == 1 { print $2 }'; }
member() { t list-panes -t "work:$team_name" -F '#{pane_id} #{@pane_name}' | LC_ALL=C awk -v name="$1" '$2 == name { print $1 }'; }
start_sidebar_team() {
  team_name=$1
  unset NO_COLOR
  start_tmux work
  # The sidebar refreshes only in a visible window of an attached session.
  tmux -u -S "$TEST_DIR/client" -f /dev/null new-session -d -x 180 -y 65 "unset TMUX; exec tmux -u -S '$TEST_DIR/socket' attach -t work"
  msg sidebar work:0
  button="$(sidebar)"
  open_team "$1" 3
  t select-window -t work:0
}
wait_sidebar() {
  local i
  for ((i=0; i<60; i++)); do
    [[ "$(t capture-pane -pt "$button")" != *"$1"* ]] || return 0
    sleep 0.2
  done
  fail "missing $1: $(t capture-pane -pt "$button")"
}

# The number on the tab 🌱 is the only sign of what waits there (no row above the bar, leader
# #1782). These read the tab bar of the sidebar in $button.
evolve_row() { t capture-pane -pt "$button" | node "$PROGRAM_DIR/tests/tabs.mjs" bar; }
wait_badge() { # <count>: "🌱3", or "🌱 Evolve 3" where there is room; within 15 seconds
  local i row
  for ((i = 0; i < 75; i++)); do
    row="$(evolve_row)" && [[ "$(t capture-pane -pt "$button" | sed -n "${row}p")" =~ 🌱(\ Evolve)?\ ?$1([^0-9]|$) ]] && return 0
    sleep 0.2
  done
  fail "no 🌱$1 on the tab bar: $(t capture-pane -pt "$button")"
}
# The foreground color in which the tab 🌱 is drawn, as "38;2;r;g;b".
badge_color() {
  local row
  row="$(evolve_row)" || return 0
  t capture-pane -ept "$button" | sed -n "${row}p" | sed 's/🌱.*//' | grep -oE '38;2;[0-9]+;[0-9]+;[0-9]+' | tail -n 1
}
badge_background() { # the background in which the tab 🌱 is drawn, as "48;2;r;g;b"
  local row
  row="$(evolve_row)" || return 0
  t capture-pane -ept "$button" | sed -n "${row}p" | sed 's/🌱.*//' | grep -oE '48;2;[0-9]+;[0-9]+;[0-9]+' | tail -n 1
}
wait_badge_color() { # <38;2;r;g;b> <what>
  local i
  for ((i = 0; i < 50; i++)); do [[ "$(badge_color)" != "$1" ]] || return 0; sleep 0.2; done
  fail "$2: 🌱 is in $(badge_color), not $1: $(t capture-pane -pt "$button")"
}
# 🌱 Pending from its top, by a click on the tab 🌱 and then on its sub-tab 🔔.
open_pending() { # <count on the tab>
  local place i
  wait_badge "$1"
  place="$(t capture-pane -pt "$button" | node "$PROGRAM_DIR/tests/tabs.mjs" place 🌱)" || fail "no tab 🌱"
  t send-keys -t "$button" -l $'\e[<0;'"$place"M$'\e[<0;'"$place"m
  for ((i = 0; i < 25; i++)); do
    [[ "$(t capture-pane -pt "$button" | node "$PROGRAM_DIR/tests/tabs.mjs" sub)" != 🔔 ]] || break
    place="$(t capture-pane -pt "$button" | node "$PROGRAM_DIR/tests/tabs.mjs" subplace 🔔)" &&
      t send-keys -t "$button" -l $'\e[<0;'"$place"M$'\e[<0;'"$place"m
    sleep 0.2
  done
  [[ "$(t capture-pane -pt "$button" | node "$PROGRAM_DIR/tests/tabs.mjs" sub)" == 🔔 ]] || fail "Pending did not open: $(t capture-pane -pt "$button")"
  for ((i = 0; i < 40; i++)); do t send-keys -t "$button" -l $'\e[A'; done
  sleep 0.5
}
