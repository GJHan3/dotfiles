#!/usr/bin/env bash
# Reading a full UTF-8 pane must stay fast even when the input box is not empty.
set -euo pipefail
PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/agent-box.XXXXXX)"
unset TMUX TMUX_PANE
[[ "$(uname)" == Darwin ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8
export HOME="$TEST_DIR/home" XDG_CONFIG_HOME="$TEST_DIR/config" XDG_CACHE_HOME="$TEST_DIR/cache"
export AGENT_MSG_STATE_DIR="$TEST_DIR/state" AGENT_MSG_SELF_CHECK=0
t() { tmux -u -L "${TEST_DIR##*/}" -f /dev/null "$@"; }
cleanup() {
  t kill-server 2>/dev/null || true
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$AGENT_MSG_STATE_DIR"

# Keep the cursor on the final line. A mismatched suffix makes submit-left read
# the input box via holds without sending Enter or waiting for an agent.
node -e 'process.stdout.write(("中文".repeat(74) + "\n").repeat(119) + "› draft")' >"$HOME/screen"
pane="$(t new-session -d -P -F '#{pane_id}' -x 300 -y 120 'cat "$HOME/screen"; exec sleep 300')"
TMUX="$(t display-message -p '#{socket_path},#{pid},0')"
export TMUX
for ((i=0; i<100; i++)); do
  [[ "$(t display-message -p -t "$pane" '#{cursor_y}:#{cursor_x}')" == 119:7 ]] && break
  sleep 0.05
done
if ((i == 100)) || [[ "$(t capture-pane -p -t "$pane")" != "$(cat "$HOME/screen")" ]]; then
  echo "box-speed: expected 119 rows of Chinese text and a nonempty prompt" >&2
  exit 1
fi

milliseconds() { node -p 'Number(process.hrtime.bigint() / 1000000n)'; }
start="$(milliseconds)"
for ((i=0; i<10; i++)); do
  "$PROGRAM_DIR/agent-msg.sh" submit-left "$pane" <<<"different message"
done
elapsed=$(( $(milliseconds) - start ))
echo "box-speed: 10 submit-left calls took ${elapsed} ms (must be under 2000 ms)"
((elapsed < 2000))
echo "agent-msg box-speed tests passed"
