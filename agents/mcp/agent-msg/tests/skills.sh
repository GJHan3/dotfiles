#!/usr/bin/env bash
# Use only synthetic tool calls and the private HOME from team-fixture.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/test-lock.bash"
test_lock
source "$(dirname "$0")/team-fixture.bash"
start_sidebar_team 技能
lead="$(member 架构)"
tester="$(member 测试)"
dev="$(member 开发)"
id="$(t display-message -pt "$lead" '#{@team_id}')"
skills() {
  TMUX="$(t display-message -p '#{socket_path},#{pid},0')" \
    node "$PROGRAM_DIR/tests/skills-test.mjs" "$id" "$lead" "$1" "$tester" "$dev" "$button" "${@:2}"
}
skills operations
skills propose
skills codex
skills limit
skills verdicts
arguments_of() {
  local child
  child="$(pgrep -P "$(t display-message -pt "$1" '#{pane_pid}')" | head -n 1)"
  ps -ww -o args= -p "$child"
}
team_name=技能安装
open_team "$team_name" 3
plugin_root="$AGENT_MSG_STATE_DIR/skill-plugins/"
doc="$AGENT_MSG_STATE_DIR/skills/check-delivery/SKILL.md"
expect "Claude installed" "$(arguments_of "$(member 测试)")" "--plugin-dir $plugin_root"
codex_args="$(arguments_of "$(member 开发)")"
expect "Codex skill" "$codex_args" "$doc"
expect "Codex description" "$codex_args" '核对消息投递记录'
[[ "$(arguments_of "$tester")" != *"$plugin_root"* ]] || fail "changed a running member"
for pane in "$(member 测试)" "$(member 开发)"; do
  expect "skill marker" "$(t display-message -pt "$pane" '#{@agent_skills}')" S1
done
skills installed "$(member 测试)" "$(member 架构)" "$plugin_root"*
printf '\nmodified\n' >>"$doc"
team_name=指纹检查
open_team "$team_name" 3
[[ "$(arguments_of "$(member 测试)")" != *"$plugin_root"* ]] || fail "installed changed plugin"
[[ "$(arguments_of "$(member 开发)")" != *"$doc"* ]] || fail "advertised changed skill"
skills expired

skills cards
t select-window -t work:0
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
    [[ "$(t display-message -pt "$button" '#{pane_width}')" == "$width" ]] || fail "expected $width columns"
    wait_sidebar '技能提议'
    # Wait for the redraw following a pane resize to settle.
    for attempt in 1 2 3 4; do
      view="$(t capture-pane -pt "$button")"
      if skills screen "$width" <<<"$view" 2>"$TEST_DIR/screen-error"; then break; fi
      if [[ $attempt == 4 ]]; then cat "$TEST_DIR/screen-error"; fail "$mode/$width"; fi
      sleep 0.5
    done
    node "$PROGRAM_DIR/tests/screen.mjs" "$width" "$mode skills" 0 edges <<<"$view" || fail "$view"
    styled="$(t capture-pane -ept "$button")"
    if [[ $mode == color ]]; then
      expect "danger in red" "$(grep -F '! git push' <<<"$styled")" '38;2;255;117;127'
    else
      [[ "$styled" != *[34]8\;[25]\;* ]] || fail "colors with NO_COLOR"
      expect "short edit button" "$view" '[✎'
    fi
    place="$(node "$PROGRAM_DIR/tests/retro-test.mjs" "$id" "$lead" click '🔧' <<<"$view")"
    t send-keys -t "$button" -l $'\e[<0;'"$place"M$'\e[<0;'"$place"m
    wait_sidebar '规则和技能'
    view="$(t capture-pane -pt "$button")"
    expect "skill in settings" "$view" 'check'
    expect "skill state" "$view" 'expired'
    node "$PROGRAM_DIR/tests/screen.mjs" "$width" "$mode skills settings" 0 edges <<<"$view" || fail "$view"
    t send-keys -t "$button" -l $'\e[<0;2;1M\e[<0;2;1m'
    wait_sidebar '技能提议'
  done
done
echo "agent-msg skill tests passed"
