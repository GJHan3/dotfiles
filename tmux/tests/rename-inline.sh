#!/usr/bin/env bash
# Tests typing Chinese into rename-inline.sh, in a private tmux with a pane as wide as the popup.
set -euo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/rename-inline.sh"
TEST_DIR="$(mktemp -d /tmp/rename-inline.XXXXXX)"
# Without a locale, as in a tmux server that was started by a service.
unset TMUX TMUX_PANE LANG LC_ALL LC_CTYPE
export HOME="$TEST_DIR"
t() { tmux -u -S "${TEST_DIR}/socket" "$@"; }
cleanup() {
  t kill-server 2>/dev/null || true
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT
[[ "$(uname)" == Darwin ]] && utf8=en_US.UTF-8 || utf8=C.UTF-8

# expect <text> <cursor column>: wait until the line looks like this.
expect() {
  local i now=''
  for ((i = 0; i < 50; i++)); do
    now="$(LC_ALL=$utf8 t capture-pane -p -t one | head -n 1)|$(t display-message -p -t one '#{cursor_x}')"
    [[ "$now" != "$1|$2" ]] || return 0
    sleep 0.1
  done
  echo "rename-inline test failed: expected '$1|$2', got '$now'" >&2
  exit 1
}
key() { t send-keys -t one "$@"; }
type_text() { LC_ALL=$utf8 t send-keys -t one -l "$1"; }
name_is() {
  local i now=''
  for ((i = 0; i < 50; i++)); do
    now="$(LC_ALL=$utf8 t show-options -pqv -t one @pane_name)"
    [[ "$now" != "$1" ]] || return 0
    sleep 0.1
  done
  echo "rename-inline test failed: expected the name '$1', got '$now'" >&2
  exit 1
}

t -f /dev/null new-session -d -s one -x 30 -y 5 "exec cat"
t set-option -g remain-on-exit on
edit() { t respawn-pane -k -t one "$SCRIPT pane"; }

LC_ALL=$utf8 t set-option -p -t one @pane_name 前端审查
t set-option -g @pane_label '#{@pane_name}'
edit
expect 前端审查 8
key Left Left
expect 前端审查 4
type_text 中a文
expect 前端中a文审查 9
key BSpace
expect 前端中a审查 7
key Home Delete End
expect 端中a审查 9
key Enter
name_is 端中a审查

edit
expect 端中a审查 9
type_text 改
key Escape
sleep 0.5
name_is 端中a审查

# Longer than the line: it scrolls by whole characters.
edit
expect 端中a审查 9
key C-u
type_text 一二三四五六七八九十甲乙丙丁戊己
expect '<三四五六七八九十甲乙丙丁戊己' 29
key Home
expect 一二三四五六七八九十甲乙丙丁 0
key Enter
name_is 一二三四五六七八九十甲乙丙丁戊己
echo "rename-inline tests passed"
