#!/usr/bin/env bash
# A shell left running after a turn changes the label, not the ability to deliver.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/test-lock.bash"
test_lock
source "$(dirname "$0")/team-fixture.bash"
start_sidebar_team 后台
claude="$(member 测试)"
codex="$(member 开发)"
state() { msg list --all | awk -v pane="$1" '$1 == pane { print $3 }'; }
show() { # pane, scene, expected state
  local i
  t send-keys -t "$1" "show-bg $2" Enter
  for ((i=0; i<25; i++)); do
    [[ "$(state "$1")" != "$3" ]] || return 0
    sleep 0.2
  done
  fail "$2 expected $3, got $(state "$1"): $(t capture-pane -pt "$1")"
}
deliver() {
  expect "delivery to $1" "$(msg tell --from %0 "$1" "delivery-$2")" 'sent to'
  expect "submitted to $1" "$(t capture-pane -pJS - -t "$1")" '<<GOT [agent-msg'
  expect "body on $1" "$(t capture-pane -pJS - -t "$1")" "delivery-$2"
}
wait_sidebar '全队待命'
show "$claude" both bg:1
deliver "$claude" claude
show "$claude" status bg:1 # the live count wins over the old count above the box
show "$claude" folded bg:2
show "$claude" ended bg:1
show "$claude" narrow bg:1
show "$claude" body ready
show "$codex" working working
show "$codex" codex bg:1
deliver "$codex" codex
show "$codex" codex-short bg:2
show "$codex" finished ready
show "$claude" plural bg:2

for mode in color NO_COLOR; do
  if [[ $mode == NO_COLOR ]]; then
    msg sidebar work:0
    t set-environment -g NO_COLOR 1
    msg sidebar work:0
    button="$(sidebar)"
  fi
  for width in 26 36 60; do
    t resize-pane -t "$button" -x "$width"
    sleep 1
    wait_sidebar 'bg'
    view="$(t capture-pane -pt "$button")"
    [[ "$(t display-message -pt "$button" '#{pane_width}')" == "$width" ]] || fail "expected $width columns"
    if [[ $mode == NO_COLOR && "$(t capture-pane -ept "$button")" == *[34]8\;[25]\;* ]]; then
      fail "colors with NO_COLOR at $width columns"
    fi
    row="$(grep '测试' <<<"$view" || true)"
    [[ "$row" == *🌀*bg* && "$view" != *全队待命* ]] || fail "wrong bg state: $view"
    [[ "$width" == 26 || "$row" == *"bg 2"* ]] || fail "missing background count: $row"
    node "$PROGRAM_DIR/tests/screen.mjs" "$width" "background $mode" <<<"$view" || fail "misaligned: $view"
  done
done
show "$claude" finished ready
wait_sidebar '全队待命'
view="$(t capture-pane -pt "$button")"
[[ "$view" != *bg* && "$(grep '测试' <<<"$view")" == *idle* ]] || fail "not idle after completion: $view"
echo "agent-msg background tests passed"
