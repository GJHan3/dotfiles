#!/usr/bin/env bash
# Tests agent-msg with simulated agents in a private tmux server.
set -euo pipefail

PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/agent-msg.XXXXXX)" # short, because socket paths are limited
unset TMUX TMUX_PANE
export TMUX_TMPDIR="$TEST_DIR" AGENT_MSG_STATE_DIR="${TEST_DIR}/state" AGENT_MSG_EXPIRE=8 AGENT_MSG_CHECK=2
cleanup() {
  tmux kill-server 2>/dev/null || true
  "${PROGRAM_DIR}/agent-msg.sh" stop >/dev/null 2>&1 || true
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT

msg() { "${PROGRAM_DIR}/agent-msg.sh" "$@" 2>&1 || true; }
fail() { echo "agent-msg test failed: $*" >&2; msg log 50 >&2; exit 1; }
expect() { [[ "$2" == *"$3"* ]] || fail "$1: expected '$3', got: $2"; }
screen() { tmux capture-pane -p -J -S - -t "$1" 2>/dev/null; }
# Wait up to 15 seconds for a text on a pane.
wait_for() {
  local i
  for ((i = 0; i < 75; i++)); do
    [[ "$(screen "$1")" != *"$2"* ]] || return 0
    sleep 0.2
  done
  fail "'$2' did not appear on $1"
}

# Copies, because macOS names a process after the target of a symlink.
for agent in claude codex agy; do cp "$(node -p process.execPath)" "${TEST_DIR}/${agent}"; done
NODE_LIB="$(dirname "$(dirname "$(node -p process.execPath)")")/lib" # Homebrew's node needs its library
run_agent() { printf 'DYLD_LIBRARY_PATH=%s exec %s/%s %s/tests/fake-agent.mjs' "$NODE_LIB" "$TEST_DIR" "$1" "$PROGRAM_DIR"; }
tmux -f /dev/null new-session -d -s one -x 180 -y 50 "$(run_agent codex)"
tmux split-window -t one: "$(run_agent claude)"
tmux new-session -d -s two -x 180 -y 50 "$(run_agent codex)"
tmux set-option -p -t %2 @pane_name '审查 50% #S'
for pane in %0 %1 %2; do wait_for "$pane" '›'; done

list="$(msg list --from %0)"
expect "list" "$list" '%1    claude  ready'
[[ "$list" != *%2* ]] || fail "list shows another session"
expect "list --all" "$(msg list --all --from %0)" 'Session: one'

expect "send" "$(msg send --from %1 codex $'第一行 "引号" $HOME\n第二行')" 'Sent to one:codex'
wait_for %0 '第一行 "引号" $HOME'
wait_for %0 '<<GOT [消息 1/10]'
expect "own pane" "$(msg send --from %1 %1 x)" 'your own pane'
expect "other session by default" "$(msg send --from %1 %2 x)" 'no agent called'
expect "unknown session" "$(msg send --from %1 tw:codex x)" 'no tmux session'
expect "cross session" "$(msg send --from %1 'two:审查 50% #S' hi)" 'Sent to two:审查 50% #S'
wait_for %2 'to=one:%1'

tmux send-keys -t %0 dialog Enter
wait_for %0 'Run this?'
expect "queue" "$(msg send --from %1 codex 排队中)" 'Queued as message'
expect "reply while the other is blocked" "$(msg send --from %0 claude 不受影响)" 'Sent to one:claude'
kill -9 "$(cat "${AGENT_MSG_STATE_DIR}/daemon.pid")"
expect "restart" "$(msg send --from %0 claude 重启)" 'Sent to one:claude'
tmux send-keys -t %0 2
wait_for %0 '排队中'
[[ "$(screen %0)" != *"BY MISTAKE"* ]] || fail "a dialog was approved"

tmux send-keys -t %2 dialog Enter
expect "expiry" "$(msg send --from %1 two:codex 过期)" 'Queued as message'
sleep 6
expect "expiry" "$(msg log)" 'expired'

expect "agents cannot reset" "$(TMUX="$(tmux display-message -p '#{socket_path},#{pid},0')" TMUX_PANE=%0 msg reset)" 'only the user'
for _ in 1 2 3 4 5 6 7 8 9 10; do last="$(msg send --from %0 claude x)"; done
expect "limit" "$last" 'limit of 10 messages'

mcp="$(printf '%s\n' '{"id":1,"method":"initialize"}' '{"id":2,"method":"tools/call","params":{"name":"list_agents","arguments":{"from":"%0"}}}' |
  { cat; sleep 3; } | "${PROGRAM_DIR}/agent-msg.sh" mcp)"
expect "mcp" "$mcp" '"serverInfo"'
expect "mcp" "$mcp" 'Session: one'

pid="$(cat "${AGENT_MSG_STATE_DIR}/daemon.pid")"
tmux kill-server
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
! kill -0 "$pid" 2>/dev/null || fail "the daemon outlived tmux"
echo "agent-msg tests passed"
