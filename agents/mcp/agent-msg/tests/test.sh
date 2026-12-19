#!/usr/bin/env bash
# Tests agent-msg with simulated agents in a private tmux server.
set -euo pipefail

PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/agent-msg.XXXXXX)" # short, because socket paths are limited
export CLAUDE_CONFIG_DIR="$TEST_DIR/claude-config"
unset TMUX TMUX_PANE
export TMUX_TMPDIR="$TEST_DIR" AGENT_MSG_STATE_DIR="${TEST_DIR}/state" AGENT_MSG_EXPIRE=120 AGENT_MSG_REMIND=3 AGENT_MSG_CHECK=2 AGENT_MSG_SELF_CHECK=0
export XDG_CONFIG_HOME="${TEST_DIR}/config" # not the machines that the user allowed
cleanup() {
  tmux kill-server 2>/dev/null || true
  "${PROGRAM_DIR}/agent-msg.sh" stop >/dev/null 2>&1 || true
  if [[ -d "${TEST_DIR}/far" ]]; then
    TMUX_TMPDIR="${TEST_DIR}/far" tmux kill-server 2>/dev/null || true
    AGENT_MSG_STATE_DIR="${TEST_DIR}/far/state" "${PROGRAM_DIR}/agent-msg.sh" stop >/dev/null 2>&1 || true
  fi
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT

# The hot reload test touches markdown.mjs. Restart only our sidebar, even when
# another suite or a live agent is using this checkout at the same time.
export TMUX_CONFIG="${TMUX_CONFIG:-$(cd "${PROGRAM_DIR}/../../.." && pwd)/tmux/.tmux.conf}"
# Keep the relative path used by experts.mjs to discover the bundled experts.
mkdir -p "$TEST_DIR/agents/mcp"
cp -R "$PROGRAM_DIR/../../experts" "$TEST_DIR/agents/experts"
cp -R "$PROGRAM_DIR" "$TEST_DIR/agents/mcp/agent-msg"
PROGRAM_DIR="$TEST_DIR/agents/mcp/agent-msg"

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
  fail "'$2' did not appear on $1: $(screen "$1" | head -n 14)"
}

# Screens of real agents: <agent>-<case>.<state>.txt, the first line as SCREEN_FORMAT in
# agent-msg.sh gives it. When an agent changes how it looks and is judged wrongly, add its screen
# here; capture it with: tmux display -p -t <pane> '<SCREEN_FORMAT>'; tmux capture-pane -p -t <pane>
for sample in "${PROGRAM_DIR}"/tests/screens/*.txt; do
  name=${sample##*/}
  want=${name%.txt}
  want=${want##*.}
  [[ "$("${PROGRAM_DIR}/agent-msg.sh" judge <"$sample")" == "$want" ]] || fail "screen ${name}: not judged ${want}"
done

# A new version of an agent is checked once: an empty box is ready, also in a low pane, and
# typed text is busy. This Codex shows nothing that is typed, so its screen is kept.
mkdir -p "${TEST_DIR}/check-bin"
for agent in claude codex; do
  deaf=''
  [[ "$agent" == claude ]] || deaf='FAKE_DEAF=1 '
  printf '#!/bin/sh
[ "$1" = --version ] && { echo "1.0 (fake)"; exit; }
exec env %sDYLD_LIBRARY_PATH=%s node %s/tests/fake-agent.mjs
' "$deaf" "$(dirname "$(dirname "$(node -p process.execPath)")")/lib" "$PROGRAM_DIR" >"${TEST_DIR}/check-bin/${agent}"
  chmod +x "${TEST_DIR}/check-bin/${agent}"
done
PATH="${TEST_DIR}/check-bin:${PATH}" AGENT_MSG_STATE_DIR="${TEST_DIR}/check" "${PROGRAM_DIR}/agent-msg.sh" self-check --wait
expect "versions are checked once" "$(cat "${TEST_DIR}/check/checked")" $'claude 1.0 (fake)\ncodex 1.0 (fake)'
expect "a wrong judgment keeps the screen" "$(ls "${TEST_DIR}/check/screens")" 'codex-1.0__fake_-typed.busy.txt'
[[ "$(ls "${TEST_DIR}/check/screens")" != *claude* ]] || fail "a screen judged right was kept"

# One that asks the user something first is not judged, and is tried again later.
sed -i.bak 's/FAKE_DEAF=1/FAKE_ASKS=1/' "${TEST_DIR}/check-bin/codex"
asks() { PATH="${TEST_DIR}/check-bin:${PATH}" AGENT_MSG_STATE_DIR="${TEST_DIR}/asks" "${PROGRAM_DIR}/agent-msg.sh" self-check --wait; }
asks
[[ "$(cat "${TEST_DIR}/asks/checked")" == 'claude 1.0 (fake)' ]] || fail "an agent that asks something was taken for checked"
[[ -z "$(ls "${TEST_DIR}/asks/screens")" ]] || fail "a question of an agent was taken for a wrong judgment"
expect "an agent that asks is remembered" "$(cat "${TEST_DIR}/asks/waiting-codex")" '1.0 (fake)'
sed -i.bak 's/FAKE_ASKS=1//' "${TEST_DIR}/check-bin/codex"
asks
expect "checked after the user answered" "$(cat "${TEST_DIR}/asks/checked")" 'codex 1.0 (fake)'
[[ ! -e "${TEST_DIR}/asks/waiting-codex" ]] || fail "an answered question is still remembered"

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

expect "ask" "$(msg ask --from %1 codex $'第一行 "引号" $HOME\n**第二行**')" 'Question #1 sent to one:codex'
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
expect "unknown session" "$(msg send --from %1 tw:codex x)" 'no tmux session or team'
expect "cross session" "$(msg send --from %1 'two:审查 50% #S' hi)" 'Question #4 sent to two:审查 50% #S'
wait_for %2 'claude（one:%1）→ 审查 50% #S（two:%2）'
expect "send answers an open question" "$(msg send --from %2 one:claude ok)" 'Reply #5 sent'

# The Markdown display also works on its own, and knows how wide emoji are.
shown="$(printf '# 标题\n- **粗体** ✅\n![图](a.png)\n' | node "${PROGRAM_DIR}/markdown.mjs" | sed $'s/\e\\[[0-9;]*m//g')"
expect "Markdown" "$shown" '• 粗体 ✅'
expect "Markdown image" "$shown" '[image] 图 (a.png)'
# The icons of the sidebar, wrapText and NO_COLOR, which need no tmux.
node "${PROGRAM_DIR}/tests/markdown.mjs" || fail "the tests of markdown.mjs and the icons"
for text in '✅' '⚠️' '👨‍👩‍👧' '中'; do
  expect "width of $text" "$(MODULE="${PROGRAM_DIR}/markdown.mjs" CHAR="$text" node --input-type=module -e 'const { widthOf } = await import(process.env.MODULE); console.log(widthOf([["text", process.env.CHAR]]))')" 2
done

# Names are unique in a session: the second codex gets a number and keeps it, and a name
# that the user gives twice gets one, too.
third="$(tmux new-window -d -t one: -P -F '#{pane_id}' "$(run_agent codex)")"
fourth="$(tmux new-window -d -t one: -P -F '#{pane_id}' "$(run_agent codex)")"
wait_for "$fourth" '›'
names() { msg list --all --from %0 | awk '/^  %/ { printf "%s=%s ", $1, $4 }'; }
expect "second name" "$(names)" "${third}=codex-2 "
expect "third name" "$(names)" "${fourth}=codex-3 "
expect "ask by unique name" "$(msg tell --from %1 codex-3 编号)" 'sent to one:codex-3'
tmux kill-pane -t "$third"
expect "names stay" "$(names)" "${fourth}=codex-3"
tmux set-option -p -t "$fourth" @pane_name claude
expect "a chosen name comes first" "$(names)" "%1=claude-2 "
expect "a chosen name" "$(names)" "${fourth}=claude "
# Different Chinese names are different; awk on macOS sees them as equal in a UTF-8 locale.
fifth="$(tmux new-window -d -t one: -P -F '#{pane_id}' "$(run_agent codex)")"
wait_for "$fifth" '›'
tmux set-option -p -t "$fourth" @pane_name 前端 \; set-option -p -t "$fifth" @pane_name 后端
expect "Chinese names" "$(names)" "${fourth}=前端 "
expect "Chinese names" "$(names)" "${fifth}=后端 "
expect "ask by Chinese name" "$(msg tell --from %1 后端 中文名)" "sent to one:后端 (${fifth})"
expect "unknown Chinese name" "$(msg tell --from %1 前端机 x)" "no agent called '前端机'"
tmux set-option -p -t "$fifth" @pane_name 前端
expect "the same Chinese name twice" "$(names)" "${fifth}=前端-2 "
tmux kill-pane -t "$fifth" \; set-option -p -t "$fourth" @pane_name claude
names >/dev/null
tmux kill-pane -t "$fourth"
expect "a number that is not needed stays" "$(names)" "%1=claude-2 "
tmux set-option -pu -t %1 @agent_name
# Agents are grouped by window, too.
tmux rename-window -t one: 主窗口
extra="$(tmux new-window -d -t two: -n 副窗口 -P -F '#{pane_id}' "$(run_agent agy)")"
wait_for "$extra" '›'
expect "list by window" "$(msg list --all --from %0)" ' Window 1: 副窗口'

# The sidebar opens without taking the focus, and closing it restores the layout.
layout="$(tmux display-message -p -t one: '#{pane_id} #{window_layout}')"
open_sidebar() {
  msg sidebar one:
  sidebar="$(tmux list-panes -t one: -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1 == 1 { print $2 }')"
  [[ -n "$sidebar" ]] || fail "the sidebar did not open"
}
# The mouse: buttons 0 (click), 64 (wheel up) and 65 (wheel down).
mouse() { # mouse <button> [row] [column]: press and release
  local at="$1;${3:-5};${2:-9}"
  tmux send-keys -t "$sidebar" -l $'\e[<'"${at}M"
  [[ "$1" != 0 ]] || tmux send-keys -t "$sidebar" -l $'\e[<'"${at}m"
}
click() { # click <text> [column]: on the row that shows it; "at" is where the text starts
  local row column="${2:-5}"
  row="$(tmux capture-pane -p -t "$sidebar" | grep -nF -- "$1" | head -1 | cut -d: -f1 || true)"
  [[ -n "$row" ]] || fail "no '$1' in the sidebar: $(tmux capture-pane -p -t "$sidebar")"
  [[ "$column" != at ]] || column="$(tmux capture-pane -p -t "$sidebar" | sed -n "${row}p" | TEXT="$1" node -e '
    const line = require("fs").readFileSync(0, "utf8");
    const before = line.slice(0, line.indexOf(process.env.TEXT));
    console.log([...before].reduce((sum, char) => sum + (/[\u2e80-\uffef]|\p{Emoji_Presentation}/u.test(char) ? 2 : 1), 0) + 2);')"
  mouse 0 "$row" "$column"
}
# Every row fits the sidebar, the edges of cards are in one column, and so is what stands at the
# right side of rows.
aligned() { # aligned <what>
  local problems
  sleep 1 # it draws again after a change of its size
  problems="$(tmux capture-pane -p -t "$sidebar" | node "${PROGRAM_DIR}/tests/screen.mjs" "$(tmux display-message -p -t "$sidebar" '#{pane_width}')" "$1")" ||
    fail "$1 is misaligned: ${problems}"$'\n'"$(tmux capture-pane -p -t "$sidebar")"
}
row_with() { tmux capture-pane -p -t "$sidebar" | grep -F -- "$1" | head -n 1; }
# What the sidebar shows once two captures in a row are the same: a click on a screen that is
# still being drawn can land on another row.
steady() {
  local before now i
  now="$(tmux capture-pane -p -t "$sidebar")"
  for ((i = 0; i < 50; i++)); do
    before="$now"
    sleep 0.3
    now="$(tmux capture-pane -p -t "$sidebar")"
    [[ "$now" != "$before" ]] || break
  done
  printf '%s\n' "$now"
}
# The agent tree, messages, waiting, teams to resume and 🌱 Evolve are tabs: 👥, 📜, ❓, 🔁 and 🌱 in
# one row above them, the current one after ▌ (or [ without colors); see docs/sidebar-design.md §12.
# The row moves with the cards above it, so it is found anew each time.
active_tab() { steady | node "${PROGRAM_DIR}/tests/tabs.mjs" active || true; }
open_tab() { # <👥|📜|❓|🔁|🌱>: a click on it, unless it is the current tab already
  local place i j end
  for ((i = 0; i < 5; i++)); do
    # A sidebar that has just opened may still be blank, and steady: wait for the tab bar.
    end=$((SECONDS + 15))
    until steady | node "${PROGRAM_DIR}/tests/tabs.mjs" bar >/dev/null || ((SECONDS >= end)); do sleep 0.2; done
    [[ "$(active_tab)" != "$1" ]] || return 0
    place="$(steady | node "${PROGRAM_DIR}/tests/tabs.mjs" place "$1")" || fail "no tabs: $(tmux capture-pane -p -t "$sidebar")"
    mouse 0 "${place#*;}" "${place%;*}"
    for ((j = 0; j < 25; j++)); do [[ "$(active_tab)" != "$1" ]] || return 0; sleep 0.2; done
  done
  fail "the tab $1 did not open: $(tmux capture-pane -p -t "$sidebar")"
}
key_tab() { # <keys> <👥|📜|❓|🔁|🌱>: keys that choose a tab
  local i
  tmux send-keys -t "$sidebar" -l "$1"
  for ((i = 0; i < 25; i++)); do [[ "$(active_tab)" != "$2" ]] || return 0; sleep 0.2; done
  fail "the keys $(printf '%q' "$1") did not open the tab $2: $(tmux capture-pane -p -t "$sidebar")"
}
bar() { steady | sed -n "$(steady | node "${PROGRAM_DIR}/tests/tabs.mjs" bar)p"; }
open_sidebar
wait_for "$sidebar" '🟢 codex'
wait_for "$sidebar" '💼 two'
wait_for "$sidebar" '└ 📍 0:主窗口'
wait_for "$sidebar" '└ 🪟 1:副窗口'
tmux kill-pane -t "$extra"
wait_for "$sidebar" '└ 🟢 审查 50% #S'
aligned "the tree at 36 columns"
[[ "$(row_with '📍 0:主窗口')" == *here* ]] || fail "the window here does not say so: $(row_with '📍 0:主窗口')"
[[ "$(row_with '🟢 codex')" == *idle* ]] || fail "an idle agent does not say so: $(row_with '🟢 codex')"
# A wide sidebar fills the rows of windows and agents with dots.
tmux resize-pane -t "$sidebar" -x 60
wait_for "$sidebar" '·'
aligned "the tree at 60 columns"
[[ "$(row_with '🟢 codex')" == *'·'*idle ]] || fail "no dots in a wide row: $(row_with '🟢 codex')"
[[ "$(row_with '📍 0:主窗口')" == *'·'*here ]] || fail "no dots in a wide row: $(row_with '📍 0:主窗口')"
tmux resize-pane -t "$sidebar" -x 36
aligned "the tree at 36 columns again"
[[ "$(tmux capture-pane -p -t "$sidebar")" != *'·'*idle* ]] || fail "dots in a narrow sidebar"
# The first time, the tab of the agents is open, and the tree is below the tab bar. The other
# tabs hide the tree, and all but 📜 the messages; the keys choose tabs too.
[[ "$(active_tab)" == 👥 ]] || fail "the first tab is not the agents: $(tmux capture-pane -p -t "$sidebar")"
(( $(steady | node "${PROGRAM_DIR}/tests/tabs.mjs" bar) < $(steady | grep -nF '▌Agent' | head -n 1 | cut -d: -f1) )) || fail "the tab bar is not above the tree: $(tmux capture-pane -p -t "$sidebar")"
[[ "$(steady)" != *'#7 📢 notice'* ]] || fail "messages in 👥: $(tmux capture-pane -p -t "$sidebar")"
open_tab 📜
wait_for "$sidebar" '✅ #7 📢 notice'
[[ "$(steady)" != *'📍 0:主窗口'* ]] || fail "the tree in 📜: $(tmux capture-pane -p -t "$sidebar")"
open_tab ❓
[[ "$(steady)" != *'#7 📢 notice'* ]] || fail "messages in another tab: $(tmux capture-pane -p -t "$sidebar")"
open_tab 🔁
wait_for "$sidebar" 'no paused teams'
for width in 26 60 36; do
  tmux resize-pane -t "$sidebar" -x "$width"
  aligned "the tabs at $width columns"
done
key_tab 3 📜
wait_for "$sidebar" '✅ #7 📢 notice'
key_tab 4 ❓
key_tab $'\t' 🔁
key_tab $'\t' 👥
key_tab $'\t' 🌱
key_tab $'\t' 📜
key_tab $'\e[Z' 🌱
key_tab $'\e[Z' 👥
key_tab 1 👥
key_tab 2 🌱
key_tab 5 🔁
key_tab 3 📜
key_tab 4 ❓
# An update of the program restarts the sidebar in its pane, on the tab it had.
old_pid="$(tmux display-message -p -t "$sidebar" '#{pane_pid}')"
touch "${PROGRAM_DIR}/markdown.mjs"
for _ in $(seq 50); do [[ "$(tmux display-message -p -t "$sidebar" '#{pane_pid}')" == "$old_pid" ]] || break; sleep 0.2; done
[[ "$(tmux display-message -p -t "$sidebar" '#{pane_pid} #{@agent_msg_sidebar}')" != "$old_pid "* ]] || fail "the sidebar did not reload"
wait_for "$sidebar" '📜'
[[ "$(active_tab)" == ❓ ]] || fail "the tab was not kept after a restart: $(tmux capture-pane -p -t "$sidebar")"
# The wheel pages the current tab only; on the messages, it shows older ones, and a click shows one in full.
tmux resize-window -t one: -y 24 # room for a few messages only
for _ in 1 2 3 4 5 6 7; do mouse 65; done
open_tab 📜
wait_for "$sidebar" '✅ #7 📢 notice'
! steady | grep -qE '\^ [0-9]+ above' || fail "the wheel paged the messages in another tab"
[[ "$(steady)" != *'#1 ❓ question'* ]] || fail "the list is not longer than the pane"
wait_for "$sidebar" ' more'
for _ in 1 2 3 4 5 6 7; do mouse 65; done
wait_for "$sidebar" '#1 ❓ question'
wait_for "$sidebar" ' above'
newer="$(steady | grep -oE '\^ [0-9]+ above' | head -n 1)"
[[ -n "$newer" ]] || fail "no count of the messages above: $(tmux capture-pane -p -t "$sidebar")"
click '#1 ❓ question'
wait_for "$sidebar" '🔙 Back'
# The keys of the tabs do nothing outside the main page.
tmux send-keys -t "$sidebar" -l 2
sleep 1
[[ "$(steady)" == *'🔙 Back'* ]] || fail "a key of the tabs left the message: $(tmux capture-pane -p -t "$sidebar")"
wait_for "$sidebar" '✅ sent'
wait_for "$sidebar" '第二行'
[[ "$(tmux capture-pane -p -t "$sidebar")" != *'**'* ]] || fail "Markdown is shown as it is"
click '📎 Copy' at
wait_for "$sidebar" '✅ Copied'
expect "copy" "$(tmux show-buffer)" $'第一行 "引号" $HOME\n**第二行**'
mouse 0
wait_for "$sidebar" "$newer"
[[ "$(active_tab)" == 📜 ]] || fail "the tab changed while a message was open: $(tmux capture-pane -p -t "$sidebar")"
click "$newer" at
wait_for "$sidebar" '✅ #7 📢 notice'
tmux resize-window -t one: -A
expect "sidebar focus" "$layout" "$(tmux display-message -p -t one: '#{pane_id}') "
msg sidebar one:
expect "sidebar layout" "$(tmux display-message -p -t one: '#{pane_id} #{window_layout}')" "$layout"

# A working agent is shown as such, and still takes messages.
tmux send-keys -t %0 work Enter
wait_for %0 'esc to interrupt'
expect "working" "$(msg list --from %1)" '%0    codex   working codex'
open_sidebar
open_tab 👥 # the sidebar opens on the tab it had, 📜; the tree is in 👥
wait_for "$sidebar" '⏳ codex'
expect "message to a working agent" "$(msg tell --from %1 codex 工作中)" 'No reply is expected'
wait_for %0 '<<GOT [agent-msg 通知'
expect "working is over" "$(msg list --from %1)" '%0    codex   ready   codex'
msg sidebar one:

tmux send-keys -t %0 dialog Enter
wait_for %0 'Run this?'
expect "queue" "$(msg send --from %1 codex 排队中)" 'queued: one:codex'
open_sidebar
open_tab 👥
wait_for "$sidebar" '🔔 codex'
[[ "$(row_with '🔔 codex')" == *wait ]] || fail "an agent that waits for the user does not say so: $(row_with '🔔 codex')"
aligned "the tree with an agent that waits"
# A queued message is in the tab of waiting messages, and counted on it.
[[ "$(bar)" =~ ❓(\ Wait\ )?[1-9] ]] || fail "the queued message is not counted on its tab: $(bar)"
open_tab ❓
wait_for "$sidebar" ' Waiting'
wait_for "$sidebar" '排队中' # its card shows the start of the message
aligned "the tab of waiting messages"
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

# Only here messages expire soon; a slow machine would lose the others. The sender is told
# "queued" after 5 seconds, so it has to be longer than that.
for _ in $(seq 75); do
  [[ "$(msg status)" != *' 0 message(s) queued'* ]] || break # stopping now would interrupt the typing
  sleep 0.2
done
msg stop >/dev/null
export AGENT_MSG_EXPIRE=8
tmux send-keys -t %2 dialog Enter
expect "expiry" "$(msg send --from %1 two:codex 过期)" 'queued: two:'
for _ in $(seq 75); do
  [[ "$(msg log)" != *expired* ]] || break
  sleep 0.2
done
expect "expiry" "$(msg log)" 'expired'

expect "unanswered question" "$(msg status)" '3 question(s) waiting'
grep -q '"reminded"' "${AGENT_MSG_STATE_DIR}/queue.json" || fail "the user was not told about an unanswered question"
msg stop >/dev/null
export AGENT_MSG_EXPIRE=120
# A message that did not arrive is counted on the tab of the messages, whichever tab is open.
open_sidebar
wait_for "$sidebar" '📜'
[[ "$(bar)" == *'📜'*'❌'*'❓'* ]] || fail "no ❌ for an expired message: $(tmux capture-pane -p -t "$sidebar")"
msg sidebar one:

expect "agents cannot reset" "$(TMUX="$(tmux display-message -p '#{socket_path},#{pid},0')" TMUX_PANE=%0 msg reset)" 'only the user'
for _ in $(seq 30); do last="$(msg send --from %0 claude x)"; done
expect "limit" "$last" 'limit of 30 messages'

# The status bar starts it again after a crash, but not after "stop".
daemon_is() {
  local i
  for ((i = 0; i < 50; i++)); do
    [[ "$(msg status)" != *"$1"* ]] || return 0
    sleep 0.2
  done
  fail "the daemon is not '$1'"
}
watch() { # one check, without the pause after it
  "${PROGRAM_DIR}/agent-msg.sh" watch >/dev/null &
  sleep 2
  kill "$!"
  wait "$!" 2>/dev/null || true
}
kill -9 "$(cat "${AGENT_MSG_STATE_DIR}/daemon.pid")"
daemon_is 'not running'
watch
daemon_is 'Daemon running'
msg stop >/dev/null
daemon_is 'not running'
watch
expect "stopped on purpose" "$(msg status)" 'not running'

# Each part of the program is copied to other machines, and the daemon restarts after its update.
for part in "${PROGRAM_DIR}"/*.mjs; do
  grep "^PROGRAM_FILES=" "${PROGRAM_DIR}/agent-msg.sh" | grep -qwF "${part##*/}" || fail "${part##*/} is not in PROGRAM_FILES"
done
for part in $(sed -n 's|^import .* from "\./\(.*\)";|\1|p' "${PROGRAM_DIR}"/{daemon,common,store,ssh,remote}.mjs | sort -u); do
  grep "^const PROGRAM = " "${PROGRAM_DIR}/common.mjs" | grep -qF "\"${part}\"" || fail "the daemon does not watch ${part}"
done

# Another machine: a fake ssh that runs the command with its own home, tmux, and state.
remote="${TEST_DIR}/far"
mkdir -p "${TEST_DIR}/bin" "${remote}/.local/bin" "${TEST_DIR}/config/agent-msg"
cat >"${TEST_DIR}/bin/ssh" <<EOF
#!/usr/bin/env bash
if [[ -e "${TEST_DIR}/down" ]]; then echo "ssh: connection refused" >&2; exit 255; fi
echo "a line from a shell startup file"
exec env HOME="$remote" TMUX_TMPDIR="$remote" AGENT_MSG_STATE_DIR="${remote}/state" sh -c "\${!#}"
EOF
chmod +x "${TEST_DIR}/bin/ssh"
far() { env HOME="$remote" TMUX_TMPDIR="$remote" AGENT_MSG_STATE_DIR="${remote}/state" "$@"; }
expect "unknown host" "$(msg ask --from %2 gpu/claude x)" 'no agent called'
export PATH="${TEST_DIR}/bin:${PATH}" XDG_CONFIG_HOME="${TEST_DIR}/config"
for name in PATH XDG_CONFIG_HOME; do tmux set-environment -g "$name" "${!name}"; done # for the sidebar
tmux set-environment -g HOME "${TEST_DIR}/home"
# The user chooses machines from the SSH config; allowing one installs agent-msg there.
mkdir -p "${TEST_DIR}/home/.ssh/more"
printf 'Include more/*\nHost *\n  User x\n' >"${TEST_DIR}/home/.ssh/config"
printf 'Host gpu other-*\n  HostName example.invalid\nhost nas\n' >"${TEST_DIR}/home/.ssh/more/a"
printf 'old-one' >"${XDG_CONFIG_HOME}/agent-msg/hosts" # no newline at the end
choices() { HOME="${TEST_DIR}/home" "${PROGRAM_DIR}/agent-msg.sh" hosts | tr -s ' \n' ' '; }
expect "machines" "$(choices)" 'on old-one off gpu off nas '
touch "${TEST_DIR}/down"
expect "machine that is down" "$(msg hosts on gpu)" 'connection refused'
rm "${TEST_DIR}/down"
expect "still off" "$(choices)" 'off gpu'
expect "agents cannot choose" "$(TMUX="$(tmux display-message -p '#{socket_path},#{pid},0')" TMUX_PANE=%0 msg hosts on gpu)" 'only the user'
# A copy from a dotfiles checkout is left alone.
mkdir "${remote}/repo"
echo 'const PROTOCOL = 1;' >"${remote}/repo/daemon.mjs"
touch "${remote}/repo/agent-msg.sh"
ln -s "${remote}/repo/agent-msg.sh" "${remote}/.local/bin/agent-msg"
expect "managed copy" "$(msg hosts on gpu)" 'update them there'
cp "${PROGRAM_DIR}/daemon.mjs" "${remote}/repo/"
expect "same version from a checkout" "$(msg hosts on gpu)" 'gpu is allowed now'
[[ ! -s "${remote}/repo/agent-msg.sh" ]] || fail "a managed copy was changed"
rm "${remote}/.local/bin/agent-msg"
msg hosts off gpu >/dev/null
expect "off again" "$(choices)" 'on old-one off gpu'
msg hosts on gpu >/dev/null
msg hosts off old-one >/dev/null
expect "chosen" "$(choices)" 'on gpu off nas '
cmp "${PROGRAM_DIR}/daemon.mjs" "${remote}/.local/share/agent-msg/daemon.mjs" || fail "agent-msg was not installed"
echo '// outdated' >>"${remote}/.local/share/agent-msg/mcp.mjs"
msg stop >/dev/null # the next one has the fake ssh in its PATH
far tmux -f /dev/null new-session -d -s blog -x 180 -y 50 "$(run_agent claude)"
far tmux split-window -t blog: "$(run_agent codex)"
far tmux set-option -p -t %1 @pane_name reviewer
far_wait() {
  local i
  for ((i = 0; i < 100; i++)); do
    [[ "$(far tmux capture-pane -p -J -S - -t "$1")" != *"$2"* ]] || return 0
    sleep 0.2
  done
  fail "'$2' did not appear on the other machine: $(far "${remote}/.local/bin/agent-msg" log)"
}
far_wait %0 '›'
far_wait %1 '›'
tmux send-keys -t %2 2 # close the dialog from above
expect "list --hosts" "$(msg list --hosts)" 'reviewer'
open_sidebar
open_tab 👥 # machines are in the tree, in 👥
wait_for "$sidebar" '💻 gpu'
sleep 4
msg sidebar one: # nobody looks at this window, so only opening it refreshes the list
open_sidebar
open_tab 👥
wait_for "$sidebar" '💼 blog'
wait_for "$sidebar" '🟢 reviewer'
# Agents opened through ssh in a pane here: one without tmux is listed with the local agents,
# and a tmux session there leads to the pane.
mkdir "${TEST_DIR}/pane"
cp "$(node -p process.execPath)" "${TEST_DIR}/pane/ssh"
ssh_pane="$(tmux split-window -d -t one: -P -F '#{pane_id}' "$(run_agent pane/ssh)")"
tmux set-option -p -t "$ssh_pane" @pane_name 'ssh 44'
place="$(tmux display-message -p '#{pid}'):${ssh_pane}"
far tmux new-window -d -t blog: "unset TMUX; export LC_AGENT_MSG_PANE=${place}; $(run_agent claude)"
tmux new-window -d -t two: "unset TMUX; HOME=${remote} TMUX_TMPDIR=${remote} LC_AGENT_MSG_PANE=${place} tmux attach -t blog"
for _ in $(seq 50); do
  visitors="$(far "${PROGRAM_DIR}/agent-msg.sh" visitors)"
  [[ "$visitors" != *agent* || "$visitors" != *session* ]] || break
  sleep 0.2
done
expect "agent through ssh" "$visitors" "agent ${place} claude"
expect "session through ssh" "$visitors" "session ${place} blog"
wait_for "$ssh_pane" '›'
expect "ssh panes" "$(msg ssh-panes "$ssh_pane" %0)" "${ssh_pane} 0 "
[[ "$(msg list --from %0)" != *'ssh 44'* ]] || fail "an ssh pane without a known machine is listed"
tmux set-option -p -t "$ssh_pane" @ssh_host gpu
expect "list with ssh" "$(msg list --from %0)" 'ssh 44  (on gpu through ssh)'
[[ "$(AGENT_MSG_LOCAL=1 msg list --from %0)" != *'ssh 44'* ]] || fail "other machines see agents that are reached through ssh"
# Such an agent gets a question in its pane, and only it can answer.
expect "ask through ssh" "$(msg ask --from %0 'ssh 44' '隔空问题' 2>&1)" "(${ssh_pane})"
wait_for "$ssh_pane" '隔空问题'
wait_for "$ssh_pane" '<<GOT'
number="$(tmux capture-pane -p -J -S - -t "$ssh_pane" | grep -o '提问 #[0-9]*' | head -1 | grep -o '[0-9]*')"
ssh_reply() { far env -u TMUX -u TMUX_PANE LC_AGENT_MSG_PANE="$1" "${remote}/.local/bin/agent-msg" reply "$number" "$2" 2>&1; }
expect "answer of another agent" "$(ssh_reply "1:%1" x)" 'was sent to another agent'
expect "answer through ssh" "$(ssh_reply "$place" '隔空答案')" 'which collects it over SSH'
wait_for %0 '隔空答案'
expect "second answer through ssh" "$(ssh_reply "$place" x)" 'already been answered'
# A shell with the prompt of an agent must not get a message.
shell_pane="$(tmux split-window -d -t two: -P -F '#{pane_id}' "DYLD_LIBRARY_PATH=$NODE_LIB exec ${TEST_DIR}/pane/ssh -e 'process.stdout.write(\"❯ \");setInterval(()=>{},1e3)'")"
tmux set-option -p -t "$shell_pane" @ssh_host gpu \; set-option -p -t "$shell_pane" @ssh_agent 'claude gpu'
wait_for "$shell_pane" '❯'
status=0
TMUX="$(tmux display-message -p '#{socket_path},#{pid},0')" "${PROGRAM_DIR}/agent-msg.sh" ready "$shell_pane" || status=$?
[[ "$status" == 75 ]] || fail "a message would be typed into a shell"
tmux kill-pane -t "$shell_pane"
sleep 2
msg sidebar one:
open_sidebar
sleep 2 # opening it only asks for the list
msg sidebar one:
open_sidebar
open_tab 👥
wait_for "$sidebar" '🟢 ssh 44 · gpu'
wait_for "$sidebar" '-> 0.'
tmux kill-pane -t "$ssh_pane"
# The program there is updated while the connection is open: the next call uses the new one.
bridges() { pgrep -f "${remote}/.local/share/agent-msg/daemon.mjs bridge" || true; }
old_bridge="$(bridges)"
[[ -n "$old_bridge" ]] || fail "there is no connection"
touch "${remote}/.local/share/agent-msg/daemon.mjs"
for _ in $(seq 60); do
  node "${PROGRAM_DIR}/daemon.mjs" hosts gpu >/dev/null
  [[ "$(bridges)" == "$old_bridge" || -z "$(bridges)" ]] || break
  sleep 0.2
done
[[ -n "$(bridges)" && "$(bridges)" != "$old_bridge" ]] || fail "the connection still runs the old program"
# What the card of a machine says.
wait_card() {
  local i
  for ((i = 0; i < 75; i++)); do
    ! tmux capture-pane -p -t "$sidebar" | grep -F -- " $1 " | grep -qF -- "$2" || return 0
    sleep 0.2
  done
  fail "the card of $1 does not say $2: $(tmux capture-pane -p -t "$sidebar")"
}
# Choosing another machine by mouse asks first, and shows why it failed.
# Without colors, buttons and switches are in brackets, and work the same.
msg sidebar one:
tmux set-environment -g NO_COLOR 1
open_sidebar
open_tab 👥
wait_for "$sidebar" '➕ Machine'
click '➕ Machine'
wait_card gpu '🟢 on'
wait_card gpu '[🟢 on]'
wait_card nas '[⚪ off]'
[[ "$(tmux capture-pane -e -p -t "$sidebar")" != *[34]8\;[25]\;* ]] || fail "colors with NO_COLOR: $(tmux capture-pane -e -p -t "$sidebar" | head -n 5 | cat -v)"
aligned "the machines at 36 columns"
click ' nas '
wait_for "$sidebar" 'Connect'
[[ "$(choices)" == *'off nas'* ]] || fail "a machine was chosen without a confirmation"
wait_for "$sidebar" '[Connect]'
aligned "a machine to connect"
touch "${TEST_DIR}/down"
click '[Connect]' at # the title above says Connect, too
wait_for "$sidebar" 'connection refused'
rm "${TEST_DIR}/down"
click ' nas '
wait_for "$sidebar" '[Connect]'
click '[Connect]' at # the title above says Connect, too
wait_card nas '🟢 on'
click ' nas '
wait_card nas '⚪ off'
click '🔙 Back'
wait_for "$sidebar" '📜'
msg sidebar one:
tmux set-environment -gu NO_COLOR
cmp "${PROGRAM_DIR}/mcp.mjs" "${remote}/.local/share/agent-msg/mcp.mjs" || fail "an outdated copy was not updated"
expect "ask another machine" "$(msg ask --from %2 gpu/blog:reviewer '远程问题')" 'sent to gpu/blog:reviewer'
far_wait %1 '远程问题'
far_wait %1 'agent，不是用户，看不到你在这里输出的文字'
number="$(far tmux capture-pane -p -J -S - -t %1 | grep -o '提问 #[0-9]*' | head -1 | grep -o '[0-9]*')"
expect "answer from another machine" "$(far "${remote}/.local/bin/agent-msg" reply --from %1 "$number" $'远程答案\e[201~' 2>&1)" 'which collects it over SSH'
wait_for %2 '远程答案'
wait_for %2 'agent-msg 回复'
wait_for %2 '另一台机器（gpu）上的'
[[ "$(far "${remote}/.local/bin/agent-msg" reply --from %0 "$number" x 2>&1)" == *'not to %0'* ]] || fail "another pane answered"
expect "second answer" "$(far "${remote}/.local/bin/agent-msg" reply --from %1 "$number" x 2>&1)" 'already been answered'
expect "unknown agent there" "$(msg ask --from %2 gpu/nobody x)" "no agent called 'nobody' there"
expect "notice to another machine" "$(msg tell --from %2 gpu/claude x)" 'only questions'
# A machine that cannot be reached gets the question later, exactly once.
touch "${TEST_DIR}/down"
msg stop >/dev/null # closes the connection
sleep 1
(msg ask --from %2 gpu/claude '断线问题' >"${TEST_DIR}/ask") &
sleep 6
rm "${TEST_DIR}/down"
far_wait %0 '断线问题'
wait
expect "reconnect" "$(cat "${TEST_DIR}/ask")" 'sent to gpu/claude'
sleep 3
[[ "$(far tmux capture-pane -p -J -S - -t %0 | grep -c '<<GOT')" == 1 ]] || fail "the question arrived twice"

# The program compares what the user called an agent with the one that is about to get a message.
said() { AGENT_MSG_USER_SAID="$1" msg ask --from %2 "$2" x; }
expect "similar name" "$(said 审查 one:%0)" "NOT SENT: the user said '审查'"
expect "similar name on another machine" "$(said reviewer2 gpu/blog:reviewer)" "NOT SENT: the user said 'reviewer2'"
expect "another machine than the user said" "$(said reviewer gpu/blog:reviewer)" 'NOT SENT'
expect "remote name without session" "$(said GPU/reviewer gpu/blog:reviewer)" 'sent to gpu/blog:reviewer'
expect "name without session" "$(AGENT_MSG_USER_SAID='审查 50% #S' msg ask --from %1 'two:审查 50% #S' x)" 'sent to two:'
# Another session can have the same name. Without a session, it means the one in your own.
other="$(tmux split-window -d -t two: -P -F '#{pane_id}' "$(run_agent claude)")"
wait_for "$other" '›'
expect "same name in two sessions" "$(names)" "%1=claude "
expect "same name in two sessions" "$(names)" "${other}=claude "
expect "own session first" "$(msg tell --from %2 claude 同名)" "sent to two:claude (${other})"
expect "the other session" "$(msg tell --from %2 one:claude 同名)" 'sent to one:claude (%1)'
expect "name in two other places" "$(AGENT_MSG_USER_SAID=claude msg ask --from %0 two:claude x)" 'NOT SENT'
tmux kill-pane -t "$other"

mcp="$(printf '%s\n' '{"id":1,"method":"initialize"}' '{"id":2,"method":"tools/call","params":{"name":"list_agents","arguments":{"from":"%0"}}}' \
  '{"id":3,"method":"tools/call","params":{"name":"send_message","arguments":{"type":"notice","to":"codex","user_said":"Codex","from":"%2","message":"x"}}}' \
  '{"id":5,"method":"tools/call","params":{"name":"send_message","arguments":{"type":"question","to":"one:%0","from":"%2","message":"x"}}}' \
  '{"id":6,"method":"tools/call","params":{"name":"send_message","arguments":{"type":"question","to":"one:%0","user_said":"codex9","from":"%2","message":"x"}}}' \
  '{"id":4,"method":"tools/call","params":{"name":"send_message","arguments":{"type":"reply","message":"x"}}}' |
  { cat; sleep 3; } | "${PROGRAM_DIR}/agent-msg.sh" mcp)"
expect "mcp" "$mcp" '"serverInfo"'
expect "mcp" "$mcp" 'Session: one'
expect "mcp notice" "$mcp" 'your own pane'
expect "mcp reply" "$mcp" 'needs reply_to'
expect "mcp without the name" "$mcp" 'user_said is required'
expect "mcp similar name" "$mcp" "the user said 'codex9'"

# Exercise retries and queue recovery in a separate server with short retry intervals.
"${PROGRAM_DIR}/tests/delivery.sh" || fail "the delivery tests"
# Codex shows only the end of a long text in its box, with the cursor at the first line shown.
printf '%s' 'process.stdout.write("\x1b[2J\x1b[H› - 第二段的开头\r\n  第三段\r\n  最后一行\r\n────\r\n  ? for shortcuts\x1b[1;3H"); setInterval(() => {}, 1000);' >"${TEST_DIR}/full.mjs"
full="$(tmux split-window -d -P -F '#{pane_id}' -t one: "DYLD_LIBRARY_PATH=${NODE_LIB} exec ${TEST_DIR}/codex ${TEST_DIR}/full.mjs")"
sleep 1
expect "a full box is not empty" "$(msg list --from %0 | grep "^  ${full} ")" 'busy'
tmux kill-pane -t "$full"

pid="$(cat "${AGENT_MSG_STATE_DIR}/daemon.pid")"
tmux kill-server
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
! kill -0 "$pid" 2>/dev/null || fail "the daemon outlived tmux"

# Sizes, clients and the switch for all windows, in a tmux of its own with the hooks of tmux/.tmux.conf.
"${PROGRAM_DIR}/tests/sidebar.sh" || fail "the sidebar tests"
# Which type of agent a member gets, and the types of the experts.
"${PROGRAM_DIR}/tests/roles.sh" || fail "the roles tests"
"${PROGRAM_DIR}/tests/models.sh" || fail "the models tests"
# Confirmation boxes of members, and the trust of hooks for Codex experts.
"${PROGRAM_DIR}/tests/prompts.sh" || fail "the prompts tests"
# The list of questions waiting for an answer keeps no stale ones.
"${PROGRAM_DIR}/tests/waiting.sh" || fail "the waiting tests"
echo "agent-msg tests passed"
