#!/usr/bin/env bash
# Exercise the daemon, MCP and sidebar against a private team and state directory.
set -euo pipefail
source "$(dirname "$0")/team-fixture.bash"
start_sidebar_team 复盘
lead="$(member 架构)"
id="$(t display-message -pt "$lead" '#{@team_id}')"
run_retro() {
  TMUX="$(t display-message -p '#{socket_path},#{pid},0')" \
    node "$PROGRAM_DIR/tests/retro-test.mjs" "$id" "$lead" "$@"
}
run_retro rounds
echo "agent-msg retrospective tests passed"
