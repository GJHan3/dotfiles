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
echo "agent-msg skill tests passed"
