#!/usr/bin/env bash
# Before bootstrap --link, the automatic hooks must leave every pane usable.
set -euo pipefail
CONFIG="${TMUX_CONFIG:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/tmux/.tmux.conf}"
TEST_DIR="$(mktemp -d /tmp/agent-missing.XXXXXX)"
unset TMUX TMUX_PANE CLAUDE_CONFIG_DIR
[[ "$(uname)" == Darwin ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8
export HOME="$TEST_DIR/home" XDG_CONFIG_HOME="$TEST_DIR/config" AGENT_MSG_STATE_DIR="$TEST_DIR/state"
mkdir -p "$HOME"
t() { tmux -u -S "$TEST_DIR/socket" "$@"; }
screen() { tmux -u -S "$TEST_DIR/screen" -f /dev/null "$@"; }
cleanup() {
  screen kill-server 2>/dev/null || true
  t kill-server 2>/dev/null || true
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT
fail() {
  echo "tmux-missing test failed: $*" >&2
  screen capture-pane -p -t screen >&2 || true
  exit 1
}
check_panes() {
  local pane mode text
  sleep 0.5 # run-shell -b finishes after the hook
  while read -r pane mode; do
    text="$(t capture-pane -p -J -t "$pane")"
    [[ "$mode" == 0 && "$text" != *'returned 127'* ]] ||
      fail "$1: $pane pane_in_mode=$mode: $text"
  done <<<"$(t list-panes -a -F '#{pane_id} #{pane_in_mode}')"
  [[ "$(screen capture-pane -p -J -t screen)" != *"returned 127"* ]] || fail "$1: command not found"
}
check_hook() {
  local i
  for ((i=0; i<100; i++)); do
    if [[ "$(t show-options -gqv "@seen-$1")" == 1 ]]; then
      check_panes "$1"
      return
    fi
    sleep 0.1
  done
  fail "$1 did not run"
}
t -f "$CONFIG" new-session -d -s one -x 160 -y 30 'exec sleep 100000'
t new-session -d -s two 'exec sleep 100000'
t set-option -g display-time 5000
t set-option -g @agent_msg_sidebar_on 1
# Append markers so a hook that never fires cannot make the test pass.
for hook in client-attached after-new-window session-window-changed client-session-changed; do
  [[ "$(t show-hooks -g "$hook")" == *sidebar-follow* ]] || fail "missing $hook"
  t set-hook -ag "$hook" "set-option -g @seen-$hook 1"
done

# A real client inside a second tmux makes both the prefix and status message observable.
screen new-session -d -s screen -x 160 -y 30 "unset TMUX; exec tmux -u -S '$TEST_DIR/socket' attach -t one"
check_hook client-attached
window="$(t new-window -d -t one: -P -F '#{window_id}' 'exec sleep 100000')"
check_hook after-new-window
t set-option -gu @seen-session-window-changed
t select-window -t "$window"
check_hook session-window-changed
t set-option -gu @seen-client-session-changed
t switch-client -c "$(t list-clients -F '#{client_name}')" -t two
check_hook client-session-changed

screen send-keys -t screen "$(t show-options -gv prefix)" a
for ((i=0; i<100; i++)); do
  [[ "$(screen capture-pane -p -t screen)" != *'没有 agent-msg：在 dotfiles 里运行 ./bootstrap.sh --link'* ]] || break
  sleep 0.1
done
((i < 100)) || fail "prefix a did not explain how to install the link"
check_panes "prefix a"
echo "agent-msg tmux-missing tests passed"
