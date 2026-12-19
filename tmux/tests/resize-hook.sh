#!/usr/bin/env bash
# Tests the window-resized hook of tmux.conf in a private tmux: it runs "size.mjs arrange" for a
# team window (@agent_msg_team_window), and starts no process for any other window. The
# agent-msg link in the test's own HOME points to a stand-in whose size.mjs only writes down how
# it was called.
set -euo pipefail
TMUX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/resize-hook.XXXXXX)"
unset TMUX TMUX_PANE
export HOME="$TEST_DIR"
[[ "$(uname)" == Darwin ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8
t() { tmux -u -S "${TEST_DIR}/socket" "$@"; }
cleanup() {
  t kill-server 2>/dev/null || true
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT
fail() {
  echo "resize-hook test failed: $*" >&2
  exit 1
}
log="${TEST_DIR}/calls"
mkdir -p "${TEST_DIR}/stand-in" "${HOME}/.local/bin"
printf '#!/bin/sh\nexit 0\n' >"${TEST_DIR}/stand-in/agent-msg.sh"
chmod +x "${TEST_DIR}/stand-in/agent-msg.sh"
printf 'import { appendFileSync } from "node:fs";\nappendFileSync(%s, process.argv.slice(2).join(" ") + "\\n");\n' "\"${log}\"" >"${TEST_DIR}/stand-in/size.mjs"
ln -s "${TEST_DIR}/stand-in/agent-msg.sh" "${HOME}/.local/bin/agent-msg"
cp "${TMUX_DIR}/.tmux.conf" "${HOME}/.tmux.conf"
t -f "${HOME}/.tmux.conf" new-session -d -s one -x 120 -y 30 -n plain 'exec cat'
t new-window -d -t one: -n team 'exec cat'
t set-option -w -t one:team @agent_msg_team_window 1
plain="$(t display-message -p -t one:plain '#{window_id}')"
team="$(t display-message -p -t one:team '#{window_id}')"
calls() { cat "$log" 2>/dev/null || true; }

# Another window: resized, and no process of the hook.
t resize-window -t one:plain -x 100 -y 25
t resize-window -t one:plain -x 90 -y 20
sleep 2
[[ -z "$(calls)" ]] || fail "the hook ran for a window that is not a team's: $(calls)"
# A team window: size.mjs arrange with the server and the window.
t resize-window -t one:team -x 100 -y 25
for _ in $(seq 50); do [[ -n "$(calls)" ]] && break; sleep 0.1; done
[[ "$(calls)" == *"arrange "*",0 ${team}"* ]] || fail "no arrange for the team window: '$(calls)'"
[[ "$(calls)" != *"${plain}"* ]] || fail "arrange for the other window: $(calls)"
echo "tmux resize-hook tests passed"
