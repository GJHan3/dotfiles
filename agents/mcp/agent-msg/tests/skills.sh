#!/usr/bin/env bash
# Use only synthetic tool calls and the private HOME from team-fixture.
set -euo pipefail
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
  command_line "$child"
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
    # The cards are in 🌱 Pending; the proposal is below the expired skill, a card at a time.
    # An expired skill colors the number on the tab 🌱 red.
    t send-keys -t "$button" -l 1
    wait_badge 2
    [[ $mode == NO_COLOR ]] || wait_badge_color '38;2;255;117;127' "an expired skill at $width columns"
    [[ "$(t capture-pane -pt "$button")" != *pending* ]] || fail "a row of what is pending above the bar: $(t capture-pane -pt "$button")"
    open_pending 2
    wait_sidebar 'Skill exp' # cut at 26 columns
    # A card taller than the tab is shown by its rows: ↓ goes down one, until its buttons are on
    # the screen. What was seen of it on the way, screen after screen, has all of it.
    for attempt in 1 2 3 4; do
      seen=""
      for ((i = 0; i < 40; i++)); do
        sleep 0.5 # the redraw following a pane resize or a move
        view="$(t capture-pane -pt "$button")"
        [[ -z "$seen" && "$view" != *'New skill'* ]] || seen+="$view"$'\n'
        [[ "$view" == *'New skill'*'Accept'* ]] && break
        [[ -n "$seen" && "$view" != *'New skill'* && "$view" == *Accept* ]] && break
        t send-keys -t "$button" -l $'\e[B'
      done
      if skills screen "$width" <<<"$seen" 2>"$TEST_DIR/screen-error"; then break; fi
      if [[ $attempt == 4 ]]; then cat "$TEST_DIR/screen-error"; fail "$mode/$width"; fi
    done
    node "$PROGRAM_DIR/tests/screen.mjs" "$width" "$mode skills" 0 edges <<<"$view" || fail "$view"
    styled="$(t capture-pane -ept "$button")"
    if [[ $mode == color ]]; then
      expect "danger in red" "$(grep -F 'git push' <<<"$styled" | head -n 1)" '38;2;255;117;127'
    else
      [[ "$styled" != *[34]8\;[25]\;* ]] || fail "colors with NO_COLOR"
      expect "short edit button" "$view" '[📝'
    fi
    # The settings have one row for the rules and skills, which opens 🌱 Active. 🔧 Settings is
    # on the first row of the tree, in 👥 (key 1).
    t send-keys -t "$button" -l 1
    wait_sidebar '🔧'
    place="$(node "$PROGRAM_DIR/tests/retro-test.mjs" "$id" "$lead" click '🔧' <<<"$(t capture-pane -pt "$button")")"
    t send-keys -t "$button" -l $'\e[<0;'"$place"M$'\e[<0;'"$place"m
    wait_sidebar '🌱 Rules'
    # Open on the row of the rules: the repo section above has buttons of its own.
    place="$(node "$PROGRAM_DIR/tests/evolve-test.mjs" click Open '🌱 Rules' <<<"$(t capture-pane -pt "$button")")" || fail "no Open for the rules"
    t send-keys -t "$button" -l $'\e[<0;'"$place"M$'\e[<0;'"$place"m
    wait_sidebar 'S1'
    view="$(t capture-pane -pt "$button")"
    expect "skill in Active" "$(grep -F 'S1' <<<"$view")" 'expired'
    node "$PROGRAM_DIR/tests/screen.mjs" "$width" "$mode skills active" 0 edges <<<"$view" || fail "$view"
  done
done
echo "agent-msg skill tests passed"
