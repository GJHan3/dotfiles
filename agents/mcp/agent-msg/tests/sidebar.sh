#!/usr/bin/env bash
# Tests the sidebar in a private tmux: it stays open when sizes and clients change or a tmux
# command fails once, closes when it should, and is one switch for all windows with the
# hooks of tmux/.tmux.conf. test.sh runs it; it also runs on its own.
set -euo pipefail

PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${TMUX_CONFIG:-$(cd "${PROGRAM_DIR}/../../.." && pwd)/tmux/.tmux.conf}"
TEST_DIR="$(mktemp -d /tmp/agent-sidebar.XXXXXX)" # short, because socket paths are limited
unset TMUX TMUX_PANE
[[ "$(uname)" == Darwin ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8
# The config runs $HOME/.local/bin/agent-msg, so HOME has this one there.
export HOME="${TEST_DIR}/home" TMUX_TMPDIR="$TEST_DIR" AGENT_MSG_STATE_DIR="${TEST_DIR}/state" XDG_CONFIG_HOME="${TEST_DIR}/config" AGENT_MSG_SELF_CHECK=0
mkdir -p "${HOME}/.local/bin" "${TEST_DIR}/bin"
ln -s "${PROGRAM_DIR}/agent-msg.sh" "${HOME}/.local/bin/agent-msg"
mkdir -p "${HOME}/.config"
ln -s "$(dirname "$CONFIG")" "${HOME}/.config/tmux" # close.sh, as bootstrap links it
cleanup() {
  exec 3>&- 4>&- 2>/dev/null || true
  tmux kill-server 2>/dev/null || true
  node "${PROGRAM_DIR}/daemon.mjs" stop >/dev/null 2>&1 || true
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT
fail() {
  echo "sidebar test failed: $*" >&2
  [[ -z "${GITHUB_ACTIONS:-}" ]] || printf '::error title=agent-msg sidebar test::%s\n' "${*//$'\n'/%0A}"
  exit 1
}
expect() { [[ "$2" == *"$3"* ]] || fail "$1: expected '$3', got: $2"; }
msg() { "${PROGRAM_DIR}/agent-msg.sh" "$@" >/dev/null 2>&1 || true; }
sidebars() { tmux list-panes -t "$1" -F '#{@agent_msg_sidebar} #{pane_id}' 2>/dev/null | awk '$1 == 1 { print $2 }'; }
count() { sidebars "$1" | wc -l | tr -d ' '; }
switch_on() { [[ "$(tmux show-options -gqv @agent_msg_sidebar_on)" == 1 ]]; }
# The sidebar process still runs: the same pid, not dead (each sidebar keeps its pane when it ends).
alive() { [[ "$(tmux display-message -p -t "$sidebar" '#{pane_dead} #{pane_pid}' 2>/dev/null)" == "0 $pid" ]]; }
why() { tmux display-message -p -t "$sidebar" 'dead=#{pane_dead} status=#{pane_dead_status} signal=#{pane_dead_signal} pid=#{pane_pid} (was '"$pid"')' 2>/dev/null || echo "its pane is gone"; }
expect_alive() { # <what>: after a few refreshes
  sleep "${2:-3}"
  alive || fail "the sidebar ended after $1: $(why); $(tmux capture-pane -p -t "$sidebar" 2>/dev/null | head -n 5)"
}
wait_gone() { # <what>: closed, or its process ended, within 15 seconds
  local i
  for ((i = 0; i < 75; i++)); do
    alive || return 0
    sleep 0.2
  done
  fail "the sidebar is still open after $1"
}
wait_count() { # <window> <count> <what>: within 10 seconds, and then still so
  local i
  for ((i = 0; i < 50; i++)); do
    [[ "$(count "$1")" != "$2" ]] || break
    sleep 0.2
  done
  sleep 1 # a second hook may still open another
  [[ "$(count "$1")" == "$2" ]] || fail "$3: $(count "$1") sidebar(s) in $1 instead of $2"
}
open_here() { # <window>: open with the switch, and keep the pane when its process ends
  msg sidebar "$1"
  sidebar=$(sidebars "$1" | head -n 1)
  [[ -n "$sidebar" ]] || fail "the sidebar did not open in $1"
  tmux set-option -p -t "$sidebar" remain-on-exit on
  pid=$(tmux display-message -p -t "$sidebar" '#{pane_pid}')
  local i
  for ((i = 0; i < 75; i++)); do
    [[ "$(tmux capture-pane -p -t "$sidebar")" != *Agent* ]] && sleep 0.2 || return 0
  done
  fail "the sidebar shows nothing: $(why)"
}
NAMED="🤖 AI Hub" ALONE="🤖 AI Hub · q hide"
wait_name() { # <name> <what>: the label of the sidebar, within 10 seconds
  local i
  for ((i = 0; i < 50; i++)); do
    [[ "$(tmux display-message -p -t "$sidebar" '#{@pane_name}')" != "$1" ]] && sleep 0.2 || return 0
  done
  fail "$2: the sidebar is called '$(tmux display-message -p -t "$sidebar" '#{@pane_name}')', not '$1'"
}
wait_ended() { # <what>: its process is gone within 15 seconds
  local i
  for ((i = 0; i < 75; i++)); do
    ps -p "$pid" >/dev/null || return 0
    sleep 0.2
  done
  fail "the sidebar process $pid is left after $1:"$'\n'"$(ps -o pid,ppid,stat,etime,args -p "$pid")"
}
open_alone() { # a new window with only a sidebar, without remain-on-exit, so that its pane goes
  window=$(tmux new-window -d -t one: -P -F '#{window_id}' 'exec sleep 100000')
  msg sidebar "$window"
  sidebar=$(sidebars "$window")
  [[ -n "$sidebar" ]] || fail "the sidebar did not open in $window"
  pid=$(tmux display-message -p -t "$sidebar" '#{pane_pid}')
  tmux kill-pane -t "${window}.0"
  wait_name "$ALONE" "alone in a new window"
}
# A client that tmux counts as attached, without a terminal: control mode, fed by a fifo.
attach() { # <session> <width>x<height> [descriptor, 3 by default, 4 for a second client]
  local fd=${3:-3}
  rm -f "${TEST_DIR}/client${fd}"
  mkfifo "${TEST_DIR}/client${fd}"
  tmux -C attach -t "$1" <"${TEST_DIR}/client${fd}" >/dev/null 2>&1 &
  eval "exec ${fd}>\"\${TEST_DIR}/client${fd}\""
  echo "refresh-client -C $2" >&"$fd"
  sleep 1
}
detach() { # [descriptor]
  eval "exec ${1:-3}>&-"
  sleep 1
}

tmux -f "$CONFIG" new-session -d -s one -x 120 -y 40 'exec sleep 100000'
# The switch in the status line has the English name, and so does the pane.
toggle="$(tmux show-options -gqv @sidebar_toggle)"
[[ "$toggle" == *'🤖 AI Hub'* && "$toggle" != *'AI中心'* ]] || fail "the switch in the status line: $toggle"
for hook in session-window-changed client-session-changed client-attached after-new-window; do
  [[ "$(tmux show-hooks -g "$hook")" == *agent-msg*sidebar-follow* ]] || fail "tmux/.tmux.conf has no $hook hook for the sidebar"
done

# 1. Sizes, clients, a failed tmux command and SIGHUP do not close it.
open_here one:
neighbour=$(tmux display-message -p -t one:0.0 '#{pane_id}')
for size in 100x30 30x30 20x30 10x30 1x30 120x40 120x3 120x1 1x1 60x2 35x10 37x10 120x40; do
  tmux resize-window -t one: -x "${size%x*}" -y "${size#*x}"
  sleep 0.3
done
expect_alive "resize-window down to 1x1 and back"
for i in $(seq 40); do tmux resize-window -t one: -x $((i * 37 % 150 + 1)) -y $((i * 13 % 45 + 1)); done
tmux resize-window -t one: -x 120 -y 40
expect_alive "40 quick resize-window"
for width in 1 2 5 60 118 36; do tmux resize-pane -t "$sidebar" -x "$width" && sleep 0.3; done
for width in 1 118 60; do tmux resize-pane -t "$neighbour" -x "$width" && sleep 0.3; done
expect_alive "dragging the borders"
# Narrower than the sidebar and back: it gets its width again.
tmux resize-pane -t "$sidebar" -x 36
tmux resize-window -t one: -x 30 -y 40
sleep 1.5
tmux resize-window -t one: -x 120 -y 40
for ((i = 0; i < 25; i++)); do
  [[ "$(tmux display-message -p -t "$sidebar" '#{pane_width}')" != 36 ]] && sleep 0.2 || break
done
expect "width after 30 columns" "$(tmux display-message -p -t "$sidebar" '#{pane_width}')" 36
# Clients of other sizes come and go, as when another device connects.
tmux set-option -w -t one: window-size latest
attach one 50x15
detach
attach one 200x60
tmux set-option -w -t one: window-size smallest
attach one 20x5 4 # a second one, smaller
tmux set-option -w -t one: window-size latest
detach 4
detach
expect_alive "clients attached and detached"
# One tmux query of the sidebar fails, as under load: the next round goes on.
real_tmux=$(command -v tmux)
cat >"${TEST_DIR}/bin/tmux" <<EOF
#!/bin/sh
# Fails display-message for the sidebar while the count file says so. It knows the sidebar by
# its arguments: the name of the node program differs (a full path in BSD ps, or the name of
# its main thread in newer Node.js on Linux).
echo "\$PPID \$(ps -o args= -p \$PPID)" >>"${TEST_DIR}/calls"
if [ "\$1" = display-message ] && [ -s "${TEST_DIR}/fail" ] && ps -o args= -p \$PPID | grep -q 'sidebar\.mjs'; then
  n=\$(cat "${TEST_DIR}/fail")
  if [ "\$n" -gt 0 ]; then echo \$((n - 1)) >"${TEST_DIR}/fail"; echo "no server running" >&2; exit 1; fi
fi
exec "$real_tmux" "\$@"
EOF
chmod +x "${TEST_DIR}/bin/tmux"
# New panes get the PATH of the tmux command that opens them, or else the global one: both have
# the fake tmux. It does nothing while the count file is not above 0, so it may stay.
msg sidebar one:
tmux set-environment -g PATH "${TEST_DIR}/bin:${PATH}"
PATH="${TEST_DIR}/bin:${PATH}" open_here one:
echo 2 >"${TEST_DIR}/fail" # one round: its two queries
for ((i = 0; i < 50; i++)); do [[ "$(cat "${TEST_DIR}/fail")" == 2 ]] && sleep 0.1 || break; done
if [[ "$(cat "${TEST_DIR}/fail")" == 2 ]]; then
  # What the fake tmux saw, and where the sidebar looks for tmux.
  path=$(tr '\0' '\n' <"/proc/${pid}/environ" 2>/dev/null | grep '^PATH=' ||
    ps -wwE -o command= -p "$pid" 2>/dev/null | grep -oE '(^| )PATH=[^ ]*' | head -n 1 | sed 's/^ //' || true)
  fail "the sidebar made no tmux query"$'\n'"sidebar ${pid}: $(ps -o args= -p "$pid" 2>/dev/null || echo gone)"$'\n'"calls: $(wc -l <"${TEST_DIR}/calls" 2>/dev/null | tr -d ' ' || echo 0)"$'\n'"$(tail -n 3 "${TEST_DIR}/calls" 2>/dev/null)"$'\n'"its ${path:-PATH unknown}"
fi
expect_alive "one failed tmux query"
echo 0 >"${TEST_DIR}/fail"
msg sidebar one: # a new one, so that each case counts on its own
open_here one:
kill -HUP "$pid" 2>/dev/null || true
expect_alive "SIGHUP" 2
kill -WINCH "$pid" 2>/dev/null || true
expect_alive "SIGWINCH" 1

# What should close it still does: q and agent-msg sidebar.
msg sidebar one:
open_here one:
tmux send-keys -t "$sidebar" q
wait_gone "q"
! switch_on || fail "q left the switch on"
[[ -z "$(sidebars one:)" ]] || fail "q left the pane"
open_here one:
msg sidebar one:
wait_gone "agent-msg sidebar"
[[ -z "$(sidebars one:)" ]] || fail "agent-msg sidebar left the pane"
# Left alone in its window, it stays and says how to put it away; with a pane beside it, it does not.
open_here one:
tmux kill-pane -t "$neighbour"
expect_alive "the panes next to it were closed" 5
wait_name "$ALONE" "alone in its window"
tmux split-window -d -h -b -t "$sidebar" 'exec sleep 100000'
wait_name "$NAMED" "a pane beside it again"
tmux kill-pane -t one:0.0
wait_name "$ALONE" "alone again"
# Alone in a wide window, it is laid out in 80 columns at most, and is clicked where it draws.
tmux resize-window -t one: -x 200 -y 40
for ((i = 0; i < 50; i++)); do [[ "$(tmux display-message -p -t "$sidebar" '#{pane_width}')" != 200 ]] && sleep 0.2 || break; done
sleep 1
widest=$(tmux capture-pane -p -t "$sidebar" | MODULE="${PROGRAM_DIR}/markdown.mjs" node --input-type=module -e '
  const { readFileSync } = await import("node:fs");
  const { widthOf } = await import(process.env.MODULE);
  console.log(Math.max(...readFileSync(0, "utf8").split("\n").map((row) => widthOf([["text", row.trimEnd()]]))));')
((widest <= 80)) || fail "a row is $widest columns wide in a wide window: $(tmux capture-pane -p -t "$sidebar")"
# Where Settings is drawn: SGR columns of the pane start at 1.
place=$(tmux capture-pane -p -t "$sidebar" | MODULE="${PROGRAM_DIR}/markdown.mjs" node --input-type=module -e '
  const { readFileSync } = await import("node:fs");
  const { widthOf } = await import(process.env.MODULE);
  const rows = readFileSync(0, "utf8").split("\n");
  const y = rows.findIndex((row) => row.includes("Settings"));
  if (y >= 0) console.log(`${widthOf([["text", rows[y].slice(0, rows[y].indexOf("Settings"))]]) + 1};${y + 1}`);')
[[ -n "$place" ]] || fail "no Settings in a wide window: $(tmux capture-pane -p -t "$sidebar")"
((${place%;*} <= 80)) || fail "Settings is at column ${place%;*} in a wide window"
tmux send-keys -t "$sidebar" -l $'\e[<0;'"${place}M"$'\e[<0;'"${place}m"
for ((i = 0; i < 50; i++)); do [[ "$(tmux capture-pane -p -t "$sidebar")" != *'Msg limit'* ]] && sleep 0.2 || break; done
[[ "$(tmux capture-pane -p -t "$sidebar")" == *'Msg limit'* ]] || fail "a click on Settings in a wide window: $(tmux capture-pane -p -t "$sidebar")"
tmux send-keys -t "$sidebar" -l $'\e[<0;3;1M\e[<0;3;1m' # Back
tmux resize-window -t one: -x 120 -y 40
expect_alive "a wide window" 1
# Closing a window that has only the sidebar leaves no process behind: kill-window (prefix + &),
# close.sh window (✕ on the status line), and q, which also puts the switch off.
tmux new-session -d -s keep 'exec sleep 100000' # so that the server stays
open_alone
tmux kill-window -t "$window"
wait_ended "kill-window"
open_alone
"${HOME}/.config/tmux/close.sh" window "$window"
wait_ended "close.sh window"
open_alone
tmux send-keys -t "$sidebar" q
wait_ended "q alone in its window"
for ((i = 0; i < 50; i++)); do tmux list-windows -a -F '#{window_id}' | grep -qx "$window" && sleep 0.2 || break; done
! tmux list-windows -a -F '#{window_id}' | grep -qx "$window" || fail "q left the window with no other pane"
! switch_on || fail "q alone in its window left the switch on"
# kill-session leaves no process behind either.
tmux new-session -d -s four -x 120 -y 40 'exec sleep 100000'
msg sidebar four:
sidebar=$(sidebars four:)
pid=$(tmux display-message -p -t "$sidebar" '#{pane_pid}')
tmux kill-session -t four
wait_ended "kill-session"
# close.sh pane on the last other pane of a session ends neither the session nor the sidebar,
# and its client is not moved to another session.
tmux new-session -d -s c -x 120 -y 40 'exec sleep 100000'
ordinary=$(tmux display-message -p -t c: '#{pane_id}')
msg sidebar c:
sidebar=$(sidebars c:)
[[ -n "$sidebar" ]] || fail "the sidebar did not open in c"
pid=$(tmux display-message -p -t "$sidebar" '#{pane_pid}')
attach c 120x40
"${HOME}/.config/tmux/close.sh" pane "$ordinary"
expect_alive "close.sh pane beside it"
tmux has-session -t c 2>/dev/null || fail "close.sh pane ended the session with the sidebar"
[[ "$(tmux list-clients -F '#{client_session}')" == c ]] || fail "close.sh pane moved the client to: $(tmux list-clients -F '#{client_session}')"
detach
tmux kill-session -t c
tmux kill-session -t one 2>/dev/null || true
tmux set-option -gu @agent_msg_sidebar_on # part 2 starts with the switch off

# 2. One switch for all windows: the hooks open it where the user looks, once per window.
tmux -f "$CONFIG" new-session -d -s two -x 120 -y 40 'exec sleep 100000' # the server ended with session one
attach two 120x40
open_here two:
switch_on || fail "the switch is not on"
second=$(tmux new-window -t two: -P -F '#{window_id}' 'exec sleep 100000')
wait_count "$second" 1 "new-window"
background=$(tmux new-window -d -t two: -P -F '#{window_id}' 'exec sleep 100000')
wait_count "$background" 0 "new-window -d"
tmux select-window -t "$background"
wait_count "$background" 1 "select-window"
for _ in 1 2 3 4 5; do tmux select-window -t "$second" \; select-window -t "$background" \; select-window -t two:0; done
for window in two:0 "$second" "$background"; do wait_count "$window" 1 "switching windows quickly"; done
tmux new-session -d -s three -x 120 -y 40 'exec sleep 100000'
client=$(tmux list-clients -F '#{client_name}' | head -n 1)
tmux switch-client -c "$client" -t three
wait_count three: 1 "switch-client"
tmux switch-client -c "$client" -t two
# Let the asynchronous client-session-changed hook finish before killing the sidebar.
wait_count two:0 1 "switch-client back to two"
# Loading the config again keeps the switch as it is, on and off.
tmux source-file "$CONFIG"
switch_on || fail "source-file turned the switch off"
# A sidebar closed by something else is opened again by the switch, which stays on. The hooks of
# switch-client run in the background, and one that came late would open it again: let them end.
sleep 2
tmux kill-pane -t "$(sidebars two:0)"
for ((i = 0; i < 50; i++)); do [[ "$(count two:0)" != 0 ]] && sleep 0.2 || break; done
[[ "$(count two:0)" == 0 ]] || fail "kill-pane: $(count two:0) sidebar(s) in two:0 instead of 0"
msg sidebar two:0
wait_count two:0 1 "agent-msg sidebar after kill-pane"
switch_on || fail "agent-msg sidebar after kill-pane turned the switch off"
tmux select-window -t "$second"
sidebar=$(sidebars "$second")
tmux set-option -p -t "$sidebar" remain-on-exit on
pid=$(tmux display-message -p -t "$sidebar" '#{pane_pid}')
# q in one sidebar closes them all.
for ((i = 0; i < 75; i++)); do [[ "$(tmux capture-pane -p -t "$sidebar")" != *Agent* ]] && sleep 0.2 || break; done
tmux send-keys -t "$sidebar" q
wait_gone "q with the switch on"
for window in two:0 "$second" "$background" three:; do wait_count "$window" 0 "q turns the switch off"; done
! switch_on || fail "q left the switch on"
tmux source-file "$CONFIG"
! switch_on || fail "source-file turned the switch on"
off=$(tmux new-window -t two: -P -F '#{window_id}' 'exec sleep 100000')
wait_count "$off" 0 "new-window while off"
tmux select-window -t two:0
wait_count two:0 0 "select-window while off"
# agent-msg sidebar turns it off, too, in every session.
open_here two:
tmux switch-client -c "$client" -t three
wait_count three: 1 "switch-client"
msg sidebar two:
for window in two:0 three:; do wait_count "$window" 0 "agent-msg sidebar turns the switch off"; done
! switch_on || fail "agent-msg sidebar left the switch on"
detach

echo "agent-msg sidebar tests passed"
