#!/usr/bin/env bash
# Exercise the daemon, MCP and sidebar against a private team and state directory.
set -euo pipefail
source "$(dirname "$0")/team-fixture.bash"
# The real Edit popup in this private server uses a deterministic editor.
export EDITOR="$TEST_DIR/bin/edit-rule" VISUAL="$TEST_DIR/bin/edit-rule"
cat >"$EDITOR" <<'EDITOR'
#!/bin/sh
printf '%s\n' '核对投递时间' >"$1"
EDITOR
chmod +x "$EDITOR"
start_sidebar_team 复盘
lead="$(member 架构)"
id="$(t display-message -pt "$lead" '#{@team_id}')"
run_retro() {
  TMUX="$(t display-message -p '#{socket_path},#{pid},0')" \
    node "$PROGRAM_DIR/tests/retro-test.mjs" "$id" "$lead" "$@"
}
run_retro rounds
run_retro propose
briefing() {
  local child
  child="$(pgrep -P "$(t display-message -pt "$1" '#{pane_pid}')" | head -n 1)"
  command_line "$child"
}
team_name=批准前
open_team "$team_name" 3
old="$(member 测试)"
text=每次开始前先核对测试范围
[[ "$(briefing "$old")" != *"$text"* ]] || fail "pending rule in briefing"
run_retro accept "$button"
daemon_pid() { msg status | sed -n 's/^Daemon running: pid \([0-9]*\),.*/\1/p'; }
old_pid="$(daemon_pid)"
expect "private daemon" "$(node "$PROGRAM_DIR/daemon.mjs" stop)" "Daemon stopped"
sleep 1
team_name=批准后
open_team "$team_name" 3
expect "delivery after restart" "$(msg tell --from %0 "$(member 架构)" 检查规则)" "sent to"
new_pid="$(daemon_pid)"
[[ -n "$old_pid" && -n "$new_pid" && "$old_pid" != "$new_pid" ]] || fail "daemon restart $old_pid -> $new_pid"
tester="$(member 测试)"
expect "tester briefing" "$(briefing "$tester")" "$text"
expect "tester rules" "$(t display-message -pt "$tester" '#{@agent_rules}')" R1
for pane in "$old" "$(member 开发)"; do
  [[ "$(briefing "$pane")" != *"$text"* && -z "$(t display-message -pt "$pane" '#{@agent_rules}')" ]] ||
    fail "unexpected rule for $pane"
done
run_retro limit "$button"
run_retro verdicts
# Click in pane coordinates. Count terminal cells, not bytes or JS string length.
click() {
  local place
  wait_sidebar "$1"
  place="$(t capture-pane -pt "$button" | run_retro click "$1")" || fail "cannot locate $1"
  t send-keys -t "$button" -l $'\e[<0;'"$place"M$'\e[<0;'"$place"m
}
check_view() {
  local view text
  wait_sidebar "$1"
  view="$(t capture-pane -pt "$button")"
  for text in "$@"; do expect "$mode/$width" "$view" "$text"; done
  node "$PROGRAM_DIR/tests/screen.mjs" "$width" "$mode/$1" 0 edges <<<"$view" || fail "$view"
  if [[ $mode == NO_COLOR && "$(t capture-pane -ept "$button")" == *[34]8\;[25]\;* ]]; then
    fail "colors with NO_COLOR at $width columns"
  fi
}
t select-window -t work:0
for mode in color NO_COLOR; do
  if [[ $mode == NO_COLOR ]]; then
    msg sidebar work:0
    t set-environment -g NO_COLOR 1
    msg sidebar work:0
    button="$(sidebar)"
  fi
  for width in 26 36 60; do
    run_retro cards
    t resize-pane -t "$button" -x "$width"
    sleep 1
    [[ "$(t display-message -pt "$button" '#{pane_width}')" == "$width" ]] || fail "expected $width columns"
    # The main page has one row for what waits; it opens the cards in 🌱 Pending.
    click '🌱 2 pending'
    check_view 'New rule' 'refs' 'target' 'same target' '✓' '📝' '✗' 'Revoke?' '耗时增加' 'Revoke' 'Keep'
    if [[ $mode == NO_COLOR ]]; then check_view '[✓' '[📝' '[✗'; fi
    if [[ $width != 26 ]]; then check_view 'Accept' 'Edit' 'Reject' 'Revoke' 'Keep'; fi
    # The settings have one row for the rules, which opens 🌱 Active. 🔧 Settings is on the first
    # row of the tree, in 👥 (key 1).
    t send-keys -t "$button" -l 1
    click '🔧'
    check_view '🌱 Rules' 'Msg limit'
    # Open on the row of the rules: the repo section above has buttons of its own.
    place="$(t capture-pane -pt "$button" | node "$PROGRAM_DIR/tests/evolve-test.mjs" click Open '🌱 Rules')" || fail "no Open for the rules"
    t send-keys -t "$button" -l $'\e[<0;'"$place"M$'\e[<0;'"$place"m
    check_view 'R3' 'trial'
    click 'R3'
    check_view 'from' '核对测试范围' '! Revoke' # from shows only once R3 is open
    click '! Revoke'
    check_view '! Revoke?'
    run_retro check R3 trial
    click '! Revoke?'
    run_retro check R3 revoked
    t send-keys -t "$button" -l 1
    click '🌱 2 pending'
    wait_sidebar 'New rule'
    if [[ $width == 36 ]]; then
      click '📝'
      wait_sidebar '核对投递时间'
    fi
    if [[ $mode == color ]]; then
      click '✓'
      run_retro check R1 trial
      click 'Keep'
      run_retro check R2 kept
    else
      click '✗'
      run_retro check R1 rejected
      click '! Revoke'
      click '! Revoke?'
      run_retro check R2 revoked
    fi
    t send-keys -t "$button" -l 1
  done
done
echo "agent-msg retrospective tests passed"
