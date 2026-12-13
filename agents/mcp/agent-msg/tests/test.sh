#!/usr/bin/env bash
# Tests agent-msg with simulated agents in a private tmux server.
set -euo pipefail

PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/agent-msg.XXXXXX)" # short, because socket paths are limited
unset TMUX TMUX_PANE
export TMUX_TMPDIR="$TEST_DIR" AGENT_MSG_STATE_DIR="${TEST_DIR}/state" AGENT_MSG_EXPIRE=8 AGENT_MSG_REMIND=3 AGENT_MSG_CHECK=2
cleanup() {
  tmux kill-server 2>/dev/null || true
  "${PROGRAM_DIR}/agent-msg.sh" stop >/dev/null 2>&1 || true
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT

msg() { "${PROGRAM_DIR}/agent-msg.sh" "$@" 2>&1 || true; }
fail() {
  echo "agent-msg test failed: $*" >&2
  [[ -z "${GITHUB_ACTIONS:-}" ]] || printf '::error title=agent-msg test::%s\n' "${*//$'\n'/%0A}"
  msg log 50 >&2
  exit 1
}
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

expect "ask" "$(msg ask --from %1 codex $'第一行 "引号" $HOME\n第二行')" 'Question #1 sent to one:codex'
wait_for %0 '第一行 "引号" $HOME'
wait_for %0 '<<GOT [agent-msg 提问 #1] claude（%1）→ codex（%0）　需要回复'
expect "open question" "$(msg status)" '1 question(s) waiting'
expect "reply by another agent" "$(msg reply --from %2 1 x)" 'not to %2'
expect "reply to nothing" "$(msg reply --from %0 99 x)" 'no question #99'
expect "reply without a pane" "$(msg reply 1 $'答案\e[201~\r')" 'Reply #2 sent to one:claude'
wait_for %1 '<<GOT [agent-msg 回复 #2，回答 #1] codex（%0）→ claude（%1）　不用回复'
expect "answered question" "$(msg status)" '0 question(s) waiting'
expect "tell" "$(msg tell --from %0 claude 通知)" 'No reply is expected'
wait_for %1 '[agent-msg 通知 #3]'
expect "own pane" "$(msg send --from %1 %1 x)" 'your own pane'
expect "other session by default" "$(msg send --from %1 %2 x)" 'no agent called'
expect "unknown session" "$(msg send --from %1 tw:codex x)" 'no tmux session'
expect "cross session" "$(msg send --from %1 'two:审查 50% #S' hi)" 'Question #4 sent to two:审查 50% #S'
wait_for %2 'claude（one:%1）→ 审查 50% #S（two:%2）'
expect "send answers an open question" "$(msg send --from %2 one:claude ok)" 'Reply #5 sent'

# The sidebar opens without taking the focus, and closing it restores the layout.
layout="$(tmux display-message -p -t one: '#{pane_id} #{window_layout}')"
open_sidebar() {
  msg sidebar one:
  sidebar="$(tmux list-panes -t one: -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1 == 1 { print $2 }')"
  [[ -n "$sidebar" ]] || fail "the sidebar did not open"
}
open_sidebar
wait_for "$sidebar" '● codex'
wait_for "$sidebar" '● two:审查 50% #S'
wait_for "$sidebar" '✓ #5 回复'
expect "sidebar focus" "$layout" "$(tmux display-message -p -t one: '#{pane_id}') "
msg sidebar one:
expect "sidebar layout" "$(tmux display-message -p -t one: '#{pane_id} #{window_layout}')" "$layout"

tmux send-keys -t %0 dialog Enter
wait_for %0 'Run this?'
expect "queue" "$(msg send --from %1 codex 排队中)" 'queued: one:codex'
open_sidebar
wait_for "$sidebar" '○ codex'
wait_for "$sidebar" '排队中 1'
msg sidebar one:
expect "reply while the other is blocked" "$(msg send --from %0 claude 不受影响)" 'sent to one:claude'
# Waiting is not typing: a crash now must not lose the message.
for _ in $(seq 300); do
  ! grep -q '"delivering":true' "${AGENT_MSG_STATE_DIR}/queue.json" || fail "a waiting message is marked as being typed"
done
kill -9 "$(cat "${AGENT_MSG_STATE_DIR}/daemon.pid")"
expect "restart" "$(msg send --from %0 claude 重启)" 'sent to one:claude'
tmux send-keys -t %0 2
wait_for %0 '排队中'
[[ "$(screen %0)" != *"BY MISTAKE"* ]] || fail "a dialog was approved"

tmux send-keys -t %2 dialog Enter
expect "expiry" "$(msg send --from %1 two:codex 过期)" 'queued: two:'
sleep 6
expect "expiry" "$(msg log)" 'expired'

expect "unanswered question" "$(msg status)" '3 question(s) waiting'
grep -q '"reminded"' "${AGENT_MSG_STATE_DIR}/queue.json" || fail "the user was not told about an unanswered question"

expect "agents cannot reset" "$(TMUX="$(tmux display-message -p '#{socket_path},#{pid},0')" TMUX_PANE=%0 msg reset)" 'only the user'
for _ in 1 2 3 4 5 6 7 8 9 10; do last="$(msg send --from %0 claude x)"; done
expect "limit" "$last" 'limit of 10 messages'

mcp="$(printf '%s\n' '{"id":1,"method":"initialize"}' '{"id":2,"method":"tools/call","params":{"name":"list_agents","arguments":{"from":"%0"}}}' \
  '{"id":3,"method":"tools/call","params":{"name":"send_message","arguments":{"type":"notice","to":"codex","from":"%2","message":"x"}}}' \
  '{"id":4,"method":"tools/call","params":{"name":"send_message","arguments":{"type":"reply","message":"x"}}}' |
  { cat; sleep 3; } | "${PROGRAM_DIR}/agent-msg.sh" mcp)"
expect "mcp" "$mcp" '"serverInfo"'
expect "mcp" "$mcp" 'Session: one'
expect "mcp notice" "$mcp" 'your own pane'
expect "mcp reply" "$mcp" 'needs reply_to'

pid="$(cat "${AGENT_MSG_STATE_DIR}/daemon.pid")"
tmux kill-server
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
! kill -0 "$pid" 2>/dev/null || fail "the daemon outlived tmux"
echo "agent-msg tests passed"
