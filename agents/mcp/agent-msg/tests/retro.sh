#!/usr/bin/env bash
# Exercise the daemon, MCP and sidebar against a private team and state directory.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/test-lock.bash"
test_lock
source "$(dirname "$0")/team-fixture.bash"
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
  ps -ww -o args= -p "$child"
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
echo "agent-msg retrospective tests passed"
