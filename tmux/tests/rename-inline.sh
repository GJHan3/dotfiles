#!/usr/bin/env bash
# Tests rename-inline.sh in a private tmux: typing Chinese in a pane as wide as the box, and
# then the box itself, opened and closed with the mouse.
set -euo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/rename-inline.sh"
TEST_DIR="$(mktemp -d /tmp/rename-inline.XXXXXX)"
# Without a locale, as in a tmux server that was started by a service.
unset TMUX TMUX_PANE LANG LC_ALL LC_CTYPE
export HOME="$TEST_DIR"
t() { tmux -u -S "${TEST_DIR}/socket" "$@"; }
screen() { tmux -u -S "${TEST_DIR}/screen" "$@"; } # a terminal for the tmux under test
cleanup() {
  t kill-server 2>/dev/null || true
  screen kill-server 2>/dev/null || true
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
# Edits the name of the pane that it runs in.
edit() { t respawn-pane -k -t one "$SCRIPT pane client $(t display-message -p -t one '#{pane_id}')"; }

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

t kill-server
if [[ "$(tmux list-commands new-pane 2>/dev/null)" != *'-X x-position'* ]]; then
  echo "rename-inline tests passed; this tmux has no modal panes, so clicks were not tested"
  exit 0
fi
mkdir -p "${HOME}/.config"
ln -s "$(dirname "$SCRIPT")" "${HOME}/.config/tmux"
export LC_ALL=$utf8
t -f "${HOME}/.config/tmux/.tmux.conf" new-session -d -s one -x 160 -y 14 "exec cat"
t split-window -h -t one "exec cat"
screen -f /dev/null new-session -d -s screen -x 160 -y 14 "unset TMUX; exec tmux -u -S '${TEST_DIR}/socket' attach -t one"
sleep 2
click() {
  screen send-keys -t screen -l $'\e[<0;'"$1;$2M"
  screen send-keys -t screen -l $'\e[<0;'"$1;$2m"
}
# double_click <column> <line>: opens the box.
double_click() {
  local i
  click "$1" "$2"
  sleep 0.05
  click "$1" "$2"
  for ((i = 0; i < 50; i++)); do
    # zsh has to be ready for the keys, not only the pane.
    [[ "$(t list-panes -t one -F '#{pane_current_command}')" != *zsh* ]] || { sleep 0.5; return 0; }
    sleep 0.1
  done
  echo "rename-inline test failed: no box after a double click at $1,$2" >&2
  exit 1
}
enter_text() { screen send-keys -t screen C-u; screen send-keys -t screen -l "$1"; sleep 0.3; }
wait_value() {
  local i now=''
  for ((i = 0; i < 50; i++)); do
    now="$(t display-message -p -t %0 "$2")"
    [[ "$now" != "$3" ]] || { sleep 0.5; return 0; }
    sleep 0.1
  done
  echo "rename-inline test failed: $1: expected '$3', got '$now'" >&2
  exit 1
}

# The box is as wide as the name, and what follows on the label moves with it.
on_label() {
  local i now=''
  for ((i = 0; i < 50; i++)); do
    now="$(screen capture-pane -p -t screen | head -n 1)"
    [[ "$now" != *"◇ 1 $1 ▸ "* ]] || return 0
    sleep 0.1
  done
  echo "rename-inline test failed: the label does not show '$1': $now" >&2
  exit 1
}
double_click 94 1
on_label cat
screen send-keys -t screen -l 一二三
on_label cat一二三
screen send-keys -t screen C-u
on_label ' ' # room for the cursor
enter_text 前端面板
on_label 前端面板
click 20 8
wait_value "a click outside saves the pane name" '#{P:#{@pane_name}} #{window_panes}' '前端面板 2'
# The same label again, where tmux sees a triple click.
double_click 94 1
enter_text 不要
screen send-keys -t screen Escape
wait_value "Esc cancels" '#{P:#{@pane_name}}#{P:#{@rename_space}} #{window_panes}' '前端面板 2'
double_click 5 14
enter_text 工程
click 20 8
wait_value "a click outside saves the session name" '#{session_name} #{window_panes}' '工程 2'

# An older tmux has no modal panes and gets a popup, where Enter saves.
mkdir "${TEST_DIR}/bin"
printf '#!/bin/sh\n[ "$1" != list-commands ] || exit 1\nexec %s "$@"\n' "$(command -v tmux)" >"${TEST_DIR}/bin/tmux"
chmod +x "${TEST_DIR}/bin/tmux"
t set-environment -g PATH "${TEST_DIR}/bin:${PATH}"
popup_is_open() { ps -axww -o args= | grep -qF "${HOME}/.config/tmux/rename-inline.sh pane"; }
for _ in 1 2 3; do # on a busy machine the two clicks can be too far apart
  click 10 1
  sleep 0.05
  click 10 1
  for _ in $(seq 30); do
    ! popup_is_open || break 2
    sleep 0.1
  done
done
sleep 1 # until it reads keys
enter_text 旧版
screen send-keys -t screen Enter
wait_value "the popup of an older tmux" '#{@pane_name} #{window_panes}' '旧版 2'
echo "rename-inline tests passed"
