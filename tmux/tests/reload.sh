#!/usr/bin/env bash
# Tests that a running tmux loads its config again after a change, in a private tmux.
set -euo pipefail

TMUX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/tmux-reload.XXXXXX)"
unset TMUX TMUX_PANE
export HOME="$TEST_DIR"
t() { tmux -S "${TEST_DIR}/socket" "$@"; }
screen() { tmux -S "${TEST_DIR}/screen" "$@"; } # the status line is only drawn for a terminal
cleanup() {
  t kill-server 2>/dev/null || true
  screen kill-server 2>/dev/null || true
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT
fail() { echo "reload test failed: $*" >&2; exit 1; }

# The config is a link to another file, as in this repository.
mkdir -p "${HOME}/.config" "${TEST_DIR}/repo"
ln -s "$TMUX_DIR" "${HOME}/.config/tmux"
cp "${TMUX_DIR}/.tmux.conf" "${TEST_DIR}/repo/.tmux.conf"
touch -t 202601010000 "${TEST_DIR}/repo/.tmux.conf"
ln -s "${TEST_DIR}/repo/.tmux.conf" "${HOME}/.tmux.conf"
t -f "${HOME}/.tmux.conf" new-session -d -s one -x 180 -y 20 'exec cat'
settings() { t show-options -s | sort; t show-options -g | grep -v '^@config_' | sort; t list-keys; }
before="$(settings)"
screen -f /dev/null new-session -d -s screen -x 180 -y 20 "unset TMUX; exec tmux -S '${TEST_DIR}/socket' attach -t one"
wait_option() { # <option> <value>
  local i
  for ((i = 0; i < 200; i++)); do
    [[ "$(t show-options -gqv "$1")" != "$2" ]] || return 0
    sleep 0.1
  done
  fail "$1 is '$(t show-options -gqv "$1")' instead of '$2': $(screen capture-pane -p -t screen | tail -n 2)"
}
wait_option @config_loaded "$(date -r "${HOME}/.tmux.conf" +%s)"

# Loading the same file again changes nothing.
t source-file "${HOME}/.tmux.conf"
[[ "$(settings)" == "$before" ]] || fail "a reload is different from a fresh start: $(diff <(echo "$before") <(settings))"

echo 'set -g @added works' >>"${TEST_DIR}/repo/.tmux.conf"
wait_option @added works
# An error is shown, and the next correct version is loaded.
echo 'no-such-command' >>"${TEST_DIR}/repo/.tmux.conf"
touch -t 202602010000 "${TEST_DIR}/repo/.tmux.conf"
wait_option @config_loaded "$(date -r "${HOME}/.tmux.conf" +%s)"
for ((i = 0; i < 30; i++)); do [[ "$(screen capture-pane -p -t screen)" != *'has an error'* ]] || break; sleep 0.1; done
[[ "$(screen capture-pane -p -t screen)" == *'has an error'* ]] || fail "the error is not shown: $(screen capture-pane -p -t screen | tail -n 2)"
sed -i.bak -e '/no-such-command/d' -e 's/@added works/@added again/' "${TEST_DIR}/repo/.tmux.conf"
wait_option @added again
[[ "$(screen capture-pane -p -t screen)" != *'not ready'* ]] || fail "the status line shows the command"

# A change before the first terminal connects is loaded, too.
t kill-server
screen kill-server 2>/dev/null || true # it ends with its only program
sleep 1
touch -t 202601010000 "${TEST_DIR}/repo/.tmux.conf"
t -f "${HOME}/.tmux.conf" new-session -d -s one -x 180 -y 20 'exec cat'
sleep 1.1 # the times have whole seconds
echo 'set -g @added early' >>"${TEST_DIR}/repo/.tmux.conf"
screen -f /dev/null new-session -d -s screen -x 180 -y 20 "unset TMUX; exec tmux -S '${TEST_DIR}/socket' attach -t one"
wait_option @added early
echo "tmux reload tests passed"
