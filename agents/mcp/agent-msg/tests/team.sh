#!/usr/bin/env bash
# Tests proposing, changing, and opening a team with the mouse, with simulated agents in a
# private tmux. It needs a tmux with modal panes (3.8 or newer).
set -euo pipefail

PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_DIR="$(cd "${PROGRAM_DIR}/../../.." && pwd)"
if [[ "$(tmux list-commands new-pane 2>/dev/null)" != *'-X x-position'* ]]; then
  echo "this tmux has no modal panes; the team test is skipped"
  exit 0
fi
TEST_DIR="$(mktemp -d /tmp/agent-team.XXXXXX)"
unset TMUX TMUX_PANE
[[ "$(uname)" == Darwin ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8
export AGENT_MSG_STATE_DIR="${TEST_DIR}/state" XDG_CONFIG_HOME="${TEST_DIR}/config"
t() { tmux -u -S "${TEST_DIR}/socket" "$@"; }
screen() { tmux -u -S "${TEST_DIR}/screen" "$@"; } # a terminal for the tmux under test
cleanup() {
  t kill-server 2>/dev/null || true
  screen kill-server 2>/dev/null || true
  node "${PROGRAM_DIR}/daemon.mjs" stop >/dev/null 2>&1 || true
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT
fail() {
  echo "team test failed: $*" >&2
  [[ -z "${GITHUB_ACTIONS:-}" ]] || printf '::error title=agent-msg team test::%s\n' "${*//$'\n'/%0A}"
  exit 1
}

# The agents are functions of the user's shell that start a copy of node under their name.
mkdir -p "${TEST_DIR}/项目 1/接口#(touch ran)" "${TEST_DIR}/bin" "${TEST_DIR}/home" "${TEST_DIR}/state" "${TEST_DIR}/config" "${TEST_DIR}/项目 1"
NODE="$(node -p process.execPath)"
NODE_LIB="$(dirname "$(dirname "$NODE")")/lib" # Homebrew's node needs its library
for agent in claude codex; do
  cp "$NODE" "${TEST_DIR}/bin/${agent}"
  printf '%s() { DYLD_LIBRARY_PATH=%q %q %q "$@"; }\n' "$agent" "$NODE_LIB" "${TEST_DIR}/bin/${agent}" "${PROGRAM_DIR}/tests/fake-agent.mjs" >>"${TEST_DIR}/home/.bashrc"
done
t -f "${REPO_DIR}/tmux/.tmux.conf" new-session -d -s work -x 200 -y 50 -c "${TEST_DIR}/项目 1" \
  "DYLD_LIBRARY_PATH='${NODE_LIB}' exec '${TEST_DIR}/bin/claude' '${PROGRAM_DIR}/tests/fake-agent.mjs'"
t set-environment -g HOME "${TEST_DIR}/home"
t set-option -g default-shell /bin/bash
for name in AGENT_MSG_STATE_DIR XDG_CONFIG_HOME; do t set-environment -g "$name" "${!name}"; done
screen -f /dev/null new-session -d -s screen -x 200 -y 50 "unset TMUX; exec tmux -u -S '${TEST_DIR}/socket' attach -t work"
sleep 1

# Without TMUX, the program would use the real tmux of the user.
msg() {
  local TMUX
  TMUX="$(t display-message -p '#{socket_path},#{pid},0')" && [[ -n "$TMUX" ]] || { echo "the tmux under test is gone"; return 0; }
  export TMUX
  "${PROGRAM_DIR}/agent-msg.sh" "$@" 2>&1 || true
}
expect() { [[ "$2" == *"$3"* ]] || fail "$1: expected '$3', got: $2"; }
view() { screen capture-pane -p -t screen; }
wait_for() {
  local i
  for ((i = 0; i < 100; i++)); do
    [[ "$(view)" != *"$1"* ]] || return 0
    sleep 0.2
  done
  fail "'$1' did not appear: $(view)"
}
# Click on a text after it has appeared; where it is furthest right, which is the sidebar.
click() {
  local place
  wait_for "$1"
  place="$(view | TEXT="$1" node -e '
    const text = require("fs").readFileSync(0, "utf8").split("\n");
    const y = text.reduce((best, line, at) => (line.lastIndexOf(process.env.TEXT) > (text[best]?.lastIndexOf(process.env.TEXT) ?? -1) ? at : best), -1);
    const before = text[y].slice(0, text[y].lastIndexOf(process.env.TEXT));
    console.log([...before].reduce((sum, char) => sum + (/[⺀-￯]|\p{Emoji_Presentation}/u.test(char) && !/[-]/.test(char) ? 2 : 1), 2) + ";" + (y + 1));')"
  screen send-keys -t screen -l $'\e[<0;'"${place}M"
  screen send-keys -t screen -l $'\e[<0;'"${place}m"
  sleep 0.5
}
propose() { printf '%s' "$2" | msg propose --from "$1"; }
member() { printf '{"name":"%s","type":"%s","role":"%s"}' "$@"; }
team() { local IFS=,; printf '{"goal":"加上登录功能","members":[%s]}' "$*"; }

# What an agent must not do.
one="$(member 开发 claude 写代码)"
expect "too many" "$(propose %0 "$(team "$one" "$one" "$one" "$one" "$one")")" 'at most 4 members'
expect "unknown type" "$(propose %0 "$(team "$(member x 'rm -rf' y)")")" 'type must be one of'
expect "no role" "$(propose %0 "$(team "$(member x claude '')")")" 'needs a name and a role'
expect "no directory" "$(propose %0 '{"goal":"x","members":[{"name":"x","type":"claude","role":"y","dir":"没有"}]}')" 'no such directory'
expect "approving as an agent" "$(printf '[%s]' "$one" | msg team --from %0 open 1)" 'only the user can do this'
[[ "$(t list-panes -a -F x | grep -c x)" == 1 ]] || fail "something was opened without the user"

# The sidebar opens by itself. The name would run a command if tmux expanded it.
expect "propose" "$(propose %0 "$(team "$(member "开发#(touch ${TEST_DIR}/ran)" claude 写登录接口)" "$(member 审查 codex 检查改动，不修改文件)" "$(member 测试 gemini 补测试)")")" 'Nothing is open yet'
click '查看并决定'
wait_for '组队申请'
wait_for '3 / 3 人'
wait_for 'gemini·agy'
click ' 测试 '
wait_for '2 / 3 人'
# A role is changed in a box that closes with a click elsewhere.
click '写登录接口'
for _ in $(seq 50); do [[ "$(t list-panes -t work -F '#{pane_current_command}')" != *zsh* ]] || break; sleep 0.1; done
sleep 0.7
screen send-keys -t screen -l '和页面'
sleep 0.3
screen send-keys -t screen -l $'\e[<0;20;40M'
screen send-keys -t screen -l $'\e[<0;20;40m'
wait_for '写登录接口和页面'
# The directory, too: first one that does not exist. This one would run a command if tmux expanded it.
change_directory() {
  click "$2"
  for _ in $(seq 50); do [[ "$(t list-panes -t work -F '#{pane_current_command}')" != *zsh* ]] || break; sleep 0.1; done
  sleep 0.7
  screen send-keys -t screen C-u
  screen send-keys -t screen -l "$1"
  screen send-keys -t screen Enter
  sleep 0.7
}
change_directory 没有这里 '📂 '
wait_for '点这里修改'
change_directory '接口#(touch ran)' '点这里修改' # a click on the hint
for _ in $(seq 50); do [[ "$(view)" == *点这里修改* ]] || break; sleep 0.1; done
click '打开 2 个'
for _ in $(seq 100); do
  list="$(msg list --all)"
  [[ "$(grep -c 'role: ' <<<"$list")" != 2 ]] || break
  sleep 0.2
done
expect "role" "$list" 'role: 写登录接口和页面'
expect "role" "$list" 'role: 检查改动，不修改文件'
[[ ! -e "${TEST_DIR}/ran" ]] || fail "a name ran a command"
IFS=' ' read -r first second <<<"$(t list-panes -t 团队 -F '#{pane_id}' | tr '\n' ' ')"
expect "changed directory" "$(t display-message -p -t "$first" '#{pane_current_path}')" '项目 1/接口#(touch ran)'
expect "directory" "$(t display-message -p -t "$second" '#{pane_current_path}')|" '项目 1|'
[[ -z "$(find "$TEST_DIR" "$HOME/ran" -name ran 2>/dev/null)" ]] || fail "a directory ran a command"
expect "the lead gets the list" "$(t capture-pane -p -J -S - -t %0)" '写登录接口和页面'
expect "briefing" "$(t display-message -p -t "$second" '#{@pane_name} #{@agent_lead}')" '审查 %0'

# Members take tasks, but cannot ask for more of them, and the size of a team is limited.
expect "task" "$(msg ask --from %0 审查 看一下改动)" 'sent to work:审查'
expect "proposal of a member" "$(propose "$second" "$(team "$one")")" 'only its lead can ask'
extra=()
for _ in 1 2 3 4 5; do extra+=("$(t new-window -d -P -F '#{pane_id}' -t work: 'sleep 600')"); done
for pane in "${extra[@]}"; do t set-option -p -t "$pane" @agent_lead %0; done
expect "members of a lead" "$(propose %0 "$(team "$one" "$one")")" 'you have 7 already'
for pane in "${extra[@]}"; do t kill-pane -t "$pane"; done

# Refusing opens nothing, and the lead is told.
propose %0 "$(team "$one")" >/dev/null
click '查看并决定'
click '拒绝'
for _ in $(seq 50); do [[ "$(t capture-pane -p -J -S - -t %0)" != *用户没有批准组队* ]] || break; sleep 0.2; done
expect "refusal" "$(t capture-pane -p -J -S - -t %0)" '用户没有批准组队'
[[ "$(t list-panes -t 团队 -F x | grep -c x)" == 2 ]] || fail "a refused member was opened"

# The role of an open member can be changed, too.
click '检查改动，不'
for _ in $(seq 50); do [[ "$(t list-panes -t work -F '#{pane_current_command}')" != *zsh* ]] || break; sleep 0.1; done
sleep 0.7
screen send-keys -t screen C-u
screen send-keys -t screen -l 只看安全问题
screen send-keys -t screen Enter
for _ in $(seq 50); do [[ "$(msg list --all)" != *'role: 只看安全问题'* ]] || break; sleep 0.2; done
expect "changed role" "$(msg list --all)" 'role: 只看安全问题'
for _ in $(seq 50); do [[ "$(t capture-pane -p -J -S - -t "$second")" != *用户修改了你的职责* ]] || break; sleep 0.2; done
expect "the member is told" "$(t capture-pane -p -J -S - -t "$second")" '用户修改了你的职责'

# A second team that does not fit beside the first gets its own window.
propose %0 "$(team "$(member 甲 claude 写一)" "$(member 乙 claude 写二)" "$(member 丙 claude 写三)")" >/dev/null
click '查看并决定'
click '打开 3 个'
for _ in $(seq 100); do [[ "$(t list-panes -a -F '#{@agent_lead}' | grep -c '^%0$')" != 5 ]] || break; sleep 0.2; done
counts="$(t list-panes -a -F '#{window_id} #{@agent_lead}' | grep ' %0$' | sort | uniq -c | awk '{ print $1 }' | sort -n | tr '\n' ' ')"
expect "windows of two teams" "$counts|" '2 3 |'
echo "agent-msg team tests passed"
