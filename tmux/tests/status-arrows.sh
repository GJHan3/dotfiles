#!/usr/bin/env bash
# Tests the < and > of the status line in a private tmux with the repository's tmux.conf: with
# more windows than fit in 161 columns, tmux marks the hidden ones with < and >, which have no
# range of their own; a click on > goes to the next window, on < to the previous one.
set -euo pipefail
TMUX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_DIR="$(cd "${TMUX_DIR}/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/status-arrows.XXXXXX)"
unset TMUX TMUX_PANE
export HOME="$TEST_DIR"
[[ "$(uname)" == Darwin ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8
t() { tmux -u -S "${TEST_DIR}/socket" "$@"; }
screen() { tmux -u -S "${TEST_DIR}/screen" "$@"; } # a terminal for the tmux under test
cleanup() {
  t kill-server 2>/dev/null || true
  screen kill-server 2>/dev/null || true
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT
fail() {
  echo "status-arrows test failed: $*" >&2
  exit 1
}
cp "${TMUX_DIR}/.tmux.conf" "${HOME}/.tmux.conf"
t -f "${HOME}/.tmux.conf" new-session -d -s one -x 161 -y 20 -n window-00 'exec cat'
for i in $(seq -w 1 39); do t new-window -d -t one: -n "window-${i}" 'exec cat'; done
screen -f /dev/null new-session -d -s screen -x 161 -y 20 "unset TMUX; exec tmux -u -S '${TEST_DIR}/socket' attach -t one"
for _ in $(seq 50); do [[ "$(t list-clients | wc -l | tr -d ' ')" == 1 ]] && break; sleep 0.1; done
[[ "$(t list-clients | wc -l | tr -d ' ')" == 1 ]] || fail "the terminal did not attach"
t select-window -t one:20
index() { t display-message -p -t one '#{window_index}'; }
# The status line, the last row of the terminal (status-position bottom).
status() { screen capture-pane -p -t screen | tail -n 1; }
# Where a marker is on the status line, counted from 1 in columns.
column_of() { # <marker>: "<" is the first one, ">" the last one; the names have neither
  MARK="$1" WIDTH="${REPO_DIR}/agents/mcp/agent-msg/markdown.mjs" node --input-type=module -e '
    const { widthOf } = await import(process.env.WIDTH);
    const { readFileSync } = await import("node:fs");
    const row = readFileSync(0, "utf8").replace(/\n$/, "");
    const at = process.env.MARK === "<" ? row.indexOf("<") : row.lastIndexOf(">");
    if (at < 0) process.exit(1);
    console.log(widthOf([["text", row.slice(0, at)]]) + 1);' <<<"$(status)"
}
click_marker() { # <marker>: one click, apart from the one before, which would make a double click
  local x
  sleep 1
  for _ in $(seq 30); do [[ "$(status)" == *"$1"* ]] && break; sleep 0.1; done
  x="$(column_of "$1")" || fail "no $1 on the status line: $(status)"
  screen send-keys -t screen -l $'\e[<0;'"${x};20M"$'\e[<0;'"${x};20m"
}
moved_to() { # <index> <what>
  local i
  for ((i = 0; i < 30; i++)); do [[ "$(index)" == "$1" ]] && return 0; sleep 0.1; done
  fail "$2: the window is $(index), not $1: $(status)"
}
for _ in $(seq 30); do [[ "$(status)" == *'<'*'>'* ]] && break; sleep 0.1; done
[[ "$(status)" == *'<'*'>'* ]] || fail "no < and > with 40 windows at 161 columns: $(status)"
click_marker '>'
moved_to 21 "a click on >"
click_marker '>'
moved_to 22 "a second click on >"
click_marker '<'
moved_to 21 "a click on <"
echo "tmux status-arrows tests passed"
