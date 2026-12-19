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
export CLAUDE_CONFIG_DIR="$TEST_DIR/claude-config"
unset TMUX TMUX_PANE
[[ "$(uname)" == Darwin ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8
export AGENT_MSG_STATE_DIR="${TEST_DIR}/state" XDG_CONFIG_HOME="${TEST_DIR}/config" CODEX_HOME="${TEST_DIR}/codex" AGENT_MSG_SELF_CHECK=0
mkdir -p "${CODEX_HOME}/sessions" && touch "${CODEX_HOME}/state.sqlite" # what a real one has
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
for agent in claude codex agy; do
  cp "$NODE" "${TEST_DIR}/bin/${agent}"
  printf '%s() { DYLD_LIBRARY_PATH=%q %q %q "$@"; }\n' "$agent" "$NODE_LIB" "${TEST_DIR}/bin/${agent}" "${PROGRAM_DIR}/tests/fake-agent.mjs" >>"${TEST_DIR}/home/.bashrc"
done
# What agent-msg asks claude and codex about models (--version, --help, debug models) is answered
# the same everywhere, see fake-model-cli.sh; the functions above still start the members.
"${PROGRAM_DIR}/tests/fake-model-cli.sh" "${TEST_DIR}/cli"
export PATH="${TEST_DIR}/cli:${PATH}"
t -f "${REPO_DIR}/tmux/.tmux.conf" new-session -d -s work -x 200 -y 90 -c "${TEST_DIR}/项目 1" \
  "DYLD_LIBRARY_PATH='${NODE_LIB}' exec '${TEST_DIR}/bin/claude' '${PROGRAM_DIR}/tests/fake-agent.mjs'"
t set-environment -g HOME "${TEST_DIR}/home"
t set-option -g default-shell /bin/bash
for name in AGENT_MSG_STATE_DIR XDG_CONFIG_HOME CODEX_HOME; do t set-environment -g "$name" "${!name}"; done
screen -f /dev/null new-session -d -s screen -x 200 -y 90 "unset TMUX; exec tmux -u -S '${TEST_DIR}/socket' attach -t work"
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
last_click=none # what click_in_row clicked last, for the message of a failure
wait_for() {
  local i
  for ((i = 0; i < 100; i++)); do
    [[ "$(view)" != *"$1"* ]] || return 0
    sleep 0.2
  done
  fail "'$1' did not appear: $(view) (last click: $last_click)"
}
# What the sidebar shows once two captures in a row are the same. A click on a screen that is
# still being drawn can land on another row: after a pause, the rows of the team leave the tree a
# moment after the list says so, and everything below moves up.
steady() { # <pane>
  local before now i
  now="$(t capture-pane -p -t "$1")"
  for ((i = 0; i < 50; i++)); do
    before="$now"
    sleep 0.3
    now="$(t capture-pane -p -t "$1")"
    [[ "$now" != "$before" ]] || break
  done
  printf '%s\n' "$now"
}
# Where a text is, on the screen, in the first row of the sidebar that has another text, too.
locate() { # <text of the row> <text> <pane>, with the screen of the sidebar as the input
  MODULE="${PROGRAM_DIR}/markdown.mjs" ROW="$1" TEXT="$2" AT="$(t display-message -p -t "$3" '#{pane_left} #{pane_top}')" node --input-type=module -e '
    const { readFileSync } = await import("node:fs");
    const { widthOf } = await import(process.env.MODULE);
    const { ROW, TEXT, AT } = process.env;
    const [left, top] = AT.split(" ").map(Number);
    const lines = readFileSync(0, "utf8").split("\n");
    const y = lines.findIndex((line) => line.includes(ROW) && line.includes(TEXT));
    if (y < 0) process.exit(1);
    console.log(`${left + widthOf([["text", lines[y].slice(0, lines[y].indexOf(TEXT))]]) + 1};${top + y + 1}`);'
}
# Click on a text in the sidebar of the window on the screen, once it is there and the screen
# stays the same. The panes beside it can show the same text, so only the sidebar is searched.
click() { click_in_row "$1" "$1"; }
# Click on a text in the first line with it after a line with another text.
choose_after() {
  local place
  place="$(view | AFTER="$1" TEXT="$2" node -e '
    const lines = require("fs").readFileSync(0, "utf8").split("\n");
    const start = lines.findIndex((line) => line.includes(process.env.AFTER));
    const y = lines.findIndex((line, at) => at > start && line.includes(process.env.TEXT));
    const before = lines[y].slice(0, lines[y].indexOf(process.env.TEXT));
    console.log([...before].reduce((sum, char) => sum + (/[\u2e80-\uffef]|\p{Emoji_Presentation}/u.test(char) && !/[\ue000-\uf8ff]/.test(char) ? 2 : 1), 2) + ";" + (y + 1));')"
  screen send-keys -t screen -l $'\e[<0;'"${place}M"
  screen send-keys -t screen -l $'\e[<0;'"${place}m"
  sleep 0.5
}
# Click on a text in a row of the screen.
click_row() { # <row> <text>
  local column
  column="$(view | sed -n "${1}p" | MODULE="${PROGRAM_DIR}/markdown.mjs" TEXT="$2" node --input-type=module -e '
    const { readFileSync } = await import("node:fs");
    const { widthOf } = await import(process.env.MODULE);
    const line = readFileSync(0, "utf8");
    if (line.includes(process.env.TEXT)) console.log(widthOf([["text", line.slice(0, line.indexOf(process.env.TEXT))]]) + 1);')"
  [[ -n "$column" ]] || fail "no '$2' in row $1: $(view)"
  screen send-keys -t screen -l $'\e[<0;'"${column};${1}M"
  screen send-keys -t screen -l $'\e[<0;'"${column};${1}m"
  sleep 0.5
}
# The sidebar in the window on the screen, and what it shows.
sidebar_pane() { t list-panes -s -t work -F '#{window_active}#{@agent_msg_sidebar} #{pane_id}' | awk '$1 == "11" { print $2; exit }'; }
shown() { t capture-pane -p -t "$(sidebar_pane)"; }
row_of() { shown | grep -nF -- "$1" | head -n 1 | cut -d: -f1 || true; } # the first row with a text
# Every row fits, the edges of cards are in one column, and so is what stands at the right side.
aligned() { # aligned <what> [edges]: with "edges", what is at the right side of rows is not checked
  local pane problems
  sleep 1 # it draws again after a change
  pane="$(sidebar_pane)"
  problems="$(t capture-pane -p -t "$pane" | node "${PROGRAM_DIR}/tests/screen.mjs" "$(t display-message -p -t "$pane" '#{pane_width}')" "$1" 0 "${2:-}")" ||
    fail "$1 is misaligned: ${problems}"$'\n'"$(t capture-pane -p -t "$pane")"
}
# Click on a text in the first row of the sidebar that has another one, too.
# The agent tree, messages, waiting, teams to resume and 🌱 Evolve are tabs: 👥, 📜, ❓, 🔁 and 🌱 in
# one row, the current one after ▌ (or [ without colors); see docs/sidebar-design.md §12.
active_tab() { steady "$(sidebar_pane)" | node "${PROGRAM_DIR}/tests/tabs.mjs" active || true; }
open_tab() { # <👥|📜|❓|🔁|🌱>: a click on it, unless it is the current tab already
  local pane place at i j end
  for ((i = 0; i < 5; i++)); do
    # A sidebar that has just opened may still be blank, and steady: wait for the tab bar.
    end=$((SECONDS + 15))
    until steady "$(sidebar_pane)" | node "${PROGRAM_DIR}/tests/tabs.mjs" bar >/dev/null || ((SECONDS >= end)); do sleep 0.2; done
    [[ "$(active_tab)" != "$1" ]] || return 0
    pane="$(sidebar_pane)"
    place="$(steady "$pane" | node "${PROGRAM_DIR}/tests/tabs.mjs" place "$1")" || fail "no tabs: $(view)"
    at="$(t display-message -p -t "$pane" '#{pane_left} #{pane_top}')"
    place="$((${at% *} + ${place%;*}));$((${at#* } + ${place#*;}))"
    screen send-keys -t screen -l $'\e[<0;'"${place}M"
    screen send-keys -t screen -l $'\e[<0;'"${place}m"
    for ((j = 0; j < 25; j++)); do [[ "$(active_tab)" != "$1" ]] || return 0; sleep 0.2; done
  done
  fail "the tab $1 did not open: $(view)"
}
click_in_row() { # <text of the row> <text to click>
  local pane="" place="" i
  wait_for "$2"
  for ((i = 0; i < 50; i++)); do
    pane="$(sidebar_pane)"
    [[ -z "$pane" ]] || ! place="$(steady "$pane" | locate "$1" "$2" "$pane")" || break
    sleep 0.2
  done
  [[ -n "$place" ]] || fail "no row with '$1' and '$2': $(view)"
  last_click="'$2' at $place"
  [[ "$1" == "$2" ]] || last_click+=" in the row of '$1'"
  screen send-keys -t screen -l $'\e[<0;'"${place}M"
  screen send-keys -t screen -l $'\e[<0;'"${place}m"
  sleep 0.5
}
# Wait until the box for a text is open and shows it, so that it reads the keys.
wait_box() {
  local i pane
  for ((i = 0; i < 100; i++)); do
    pane="$(t list-panes -a -F '#{pane_id} #{pane_current_command}' | awk '$2 == "zsh" { print $1; exit }')"
    [[ -z "$pane" || "$(t capture-pane -p -t "$pane")" != *"$1"* ]] || { sleep 0.3; return 0; }
    sleep 0.1
  done
  fail "no box with '$1': $(view)"
}
propose() { printf '%s' "$2" | msg propose --from "$1"; }
member() { printf '{"name":"%s","type":"%s","role":"%s"}' "$@"; }
# team <name> <member>...: agent-msg adds the architect to a new team; more: for one that is open.
more() { local name=$1 IFS=,; shift; printf '{"team":"%s","goal":"加上登录功能","members":[%s]}' "$name" "$*"; }
team() { more "$@"; }

# What an agent must not do.
one="$(member 开发 claude 写代码)"
expect "too many" "$(propose %0 "$(team 登录 "$one" "$one" "$one" "$one" "$one")")" 'at most 4 members'
expect "unknown type" "$(propose %0 "$(team 登录 "$(member x 'rm -rf' y)")")" 'type must be one of'
expect "Gemini as a member" "$(propose %0 "$(team 登录 "$(member x agy y)")")" 'cannot be a member'
expect "Gemini by its name" "$(propose %0 "$(team 登录 "$(member x gemini y)")")" 'cannot be a member'
expect "no role" "$(propose %0 "$(team 登录 "$(member x claude '')")")" 'needs a name and a role'
expect "no directory" "$(propose %0 '{"goal":"x","members":[{"name":"x","type":"claude","role":"y","dir":"没有"}]}')" 'no such directory'
expect "an architect from the leader" "$(propose %0 "$(team 登录 '{"expert":"架构"}')")" 'adds the 架构 to a new team itself'
expect "a team lead from the leader" "$(propose %0 "$(team 登录 "$(member 组长 claude 协调)")")" 'adds the 架构 to a new team itself'
expect "no team name" "$(propose %0 "$(team '' "$one")")" 'team is required'
expect "approving as an agent" "$(printf '[%s]' "$one" | msg team --from %0 open 1)" 'only the user can do this'
[[ "$(t list-panes -a -F x | grep -c x)" == 1 ]] || fail "something was opened without the user"

# The sidebar opens by itself. The name would run a command if tmux expanded it.
expect "propose" "$(propose %0 "$(team 登录 "$(member "开发#(touch ${TEST_DIR}/ran)" claude 写登录接口)" "$(printf '{"name":"审查","type":"codex","role":"检查改动，不修改文件","access":"full"}')")")" 'Nothing is open yet'
click 'Review'
wait_for 'New team'
wait_for '3 / 3'
# The architect comes first and leads; it cannot be left out.
wait_for '架构 ⭐📐'
wait_for '团队自带，不能删除'
aligned "the proposal at 36 columns"
t resize-pane -t "$(sidebar_pane)" -x 26
aligned "the proposal at 26 columns"
t resize-pane -t "$(sidebar_pane)" -x 36
wait_for '🔓 full'
# A card of a member has 7 rows at most.
(( $(shown | awk '/^╭/ { inside = 1; rows = 0; next } /^╰/ { if (rows > most) most = rows; inside = 0 } inside { rows++ } END { print most + 0 }') <= 7 )) || fail "a card of a member has more than 7 rows: $(shown)"
click '✅ 架构'
sleep 0.5
expect "the architect stays" "$(view)" '3 / 3'
click '✅ 审查'
wait_for '2 / 3'
click '⬜ 审查'
wait_for '3 / 3'
# A role is changed in a box that closes with a click elsewhere.
click '写登录接口'
wait_box "写登录接口"
screen send-keys -t screen -l '和页面'
# The keys go to the box and the click below to the sidebar, in two terminals that do not wait for
# each other: close the box only once it shows the new text.
wait_box '写登录接口和页面'
screen send-keys -t screen -l $'\e[<0;20;40M'
screen send-keys -t screen -l $'\e[<0;20;40m'
wait_for '写登录接口和页面'
# A member can be removed; the last card has the lowest button.
click '➕ Member'
wait_for '4 / 4'
wait_for '还没有职责'
place="$(view | awk '/➖ ╮/ { line = NR } END { print line }')"
click_row "$place" '➖'
wait_for '3 / 3'
# A team lead that only coordinates can be added; it leads then, and the architect leads again
# when it is removed.
click '➕ Lead'
wait_for '4 / 4'
wait_for '组长 ⭐'
[[ "$(view)" != *'架构 ⭐'* ]] || fail "two leads"
place="$(view | awk '/➖ ╮/ { line = NR } /组长 ⭐/ { print line; exit }')"
click_row "$place" '➖'
wait_for '3 / 3'
wait_for '架构 ⭐📐'
# The directory is picked in a list, or typed. This one would run a command if tmux expanded it.
click '│ 📂'
wait_for '📂 Folder ·'
click '🔼 ..'
click 'Leader dir'
click '📝 Type path'
wait_box "/"
screen send-keys -t screen C-u
screen send-keys -t screen -l 没有这里
screen send-keys -t screen Enter
wait_for '没有这个目录'
click '📁 接口#(touch ran)'
wait_for 'no subfolders'
click 'Use this'
wait_for '📝 Rename'
# A long directory takes one row, shortened in the middle.
[[ "$(shown | grep -F '│ 📂' | grep -F '接口')" == *'…'* ]] || fail "a long directory is not shortened: $(shown)"
[[ "$(shown | grep -F '│ 📂' | grep -cF '接口')" == 1 ]] || fail "a directory takes more than one row: $(shown)"
aligned "the cards with a long directory"
# Members decide themselves when to ask, unless the user chooses otherwise; a lead cannot
# give them more in its proposal.
wait_for '有风险时才问'
[[ "$(view)" != *'什么都不问'* ]] || fail "a lead gave a member full access"
choose_after 'codex >' '🔓 full'
wait_for '什么都不问'
# The architect may run as Codex, and the team gets another name.
click 'claude >'
wait_for '架构 ⭐📐'
click '📝 Rename'
wait_box "登录"
screen send-keys -t screen -l 组
screen send-keys -t screen Enter
wait_for '👥 登录组'
click '🚀 Open 3'
for _ in $(seq 100); do
  list="$(msg list --all)"
  [[ "$(grep -c 'role: ' <<<"$list")" != 3 ]] || break
  sleep 0.2
done
expect "role" "$list" 'role: 写登录接口和页面'
expect "role" "$list" 'role: 检查改动，不修改文件'
expect "team lead" "$list" 'team: 登录组 (lead)'
expect "architect" "$list" 'architect of the team'
expect "leader" "$list" 'leader of: 登录组'
wait_for '👥 1:登录组'
wait_for '架构 ⭐📐'
wait_for '💤 idle, needs a task' # the simulated agents are all idle, and there is no plan
[[ "$(shown)" != *'plan open'* ]] || fail "an unfinished plan without a plan: $(shown)"
aligned "the tree with a team at 36 columns"
[[ "$(shown)" != *'⭐lead'* ]] || fail "titles in words in a narrow sidebar: $(shown)"
(( $(row_of 'idle, needs a task') < $(row_of '开发-') )) || fail "the idle hint is not above the members: $(shown)"
# A wide sidebar has the titles in words, the role beside the name, and dots up to the state.
t resize-pane -t "$(sidebar_pane)" -x 60
wait_for '⭐lead'
wait_for '📐arch'
aligned "the tree with a team at 60 columns"
[[ "$(shown | grep -F '开发-')" == *写登录接口*'·'*idle ]] || fail "a wide row of a member: $(shown | grep -F '开发-')"
t resize-pane -t "$(sidebar_pane)" -x 36
sleep 1
[[ "$(shown)" != *'⭐lead'* ]] || fail "titles in words after the sidebar is narrow again"
[[ ! -e "${TEST_DIR}/ran" ]] || fail "a name ran a command"
named() { t list-panes -a -F '#{pane_id} #{@team_name}:#{@pane_name}' | sed -n "s/ $1\$//p"; }
# first: a member, second: the lead (the architect, as Codex), reviewer: a Codex member
first="$(t list-panes -t 登录组 -F '#{pane_id} #{@pane_name}' | awk '$2 ~ /^开发/ { print $1 }')"
second="$(named 登录组:架构)"
reviewer="$(named 登录组:审查)"
# The client is already attached. Members follow its usable dimensions immediately.
dimensions='#{window_width}x#{window_height}:#{@agent_msg_fixed_size}'
[[ "$(t display-message -pt "$reviewer" "$dimensions")" == "$(t display-message -pt %0 "$dimensions")" &&
   -z "$(t display-message -pt "$reviewer" '#{@agent_msg_fixed_size}')" ]] || fail "team did not follow the attached client"
expect "changed directory" "$(t display-message -p -t "$second" '#{pane_current_path}')" '项目 1/接口#(touch ran)'
expect "directory" "$(t display-message -p -t "$first" '#{pane_current_path}')|" '项目 1|'
[[ -z "$(find "$TEST_DIR" "$HOME/ran" -name ran 2>/dev/null)" ]] || fail "a directory ran a command"
expect "the lead gets the list" "$(t capture-pane -p -J -S - -t %0)" '写登录接口和页面'
expect "briefing" "$(t display-message -p -t "$reviewer" '#{@pane_name} #{@agent_lead}')" '审查 %0'
# The command line of a process. Linux reads it from /proc, because ps of procps 3.3.16 (Ubuntu
# 20.04) shows some UTF-8 characters, such as 团 and 目, as "?".
command_line() {
  if [[ -r "/proc/$1/cmdline" ]]; then
    tr '\0' ' ' <"/proc/$1/cmdline" | sed 's/ $//'
  else
    ps -ww -o args= -p "$1"
  fi
}
arguments_of() { command_line "$(pgrep -P "$(t display-message -p -t "$1" '#{pane_pid}')" | head -n 1)"; }
source "$PROGRAM_DIR/tests/codex-sandbox.bash"
sandbox="$(expected_codex_sandbox "$TEST_DIR/home")"
expect_no_codex_sandbox "full Codex" "$(arguments_of "$reviewer")"
expect_no_codex_sandbox "auto Claude" "$(arguments_of "$first")"
expect "Codex with full access" "$(arguments_of "$reviewer")" '--dangerously-bypass-approvals-and-sandbox -c check_for_update_on_startup=false'
[[ "$(arguments_of "$first")" != *dangerously* ]] || fail "Claude got an option it does not need"
expect "the choice is kept" "$(t display-message -p -t "$reviewer" '#{@agent_access}')" full
expect "Claude decides itself" "$(arguments_of "$first")" 'fake-agent.mjs --permission-mode auto 你是'
[[ "$(arguments_of "$reviewer")" != *approve-for-me* ]] || fail "Codex got two levels"
expect "the architect as auto Codex" "$(arguments_of "$second")" "--approve-for-me -c check_for_update_on_startup=false --profile agent-msg-expert $sandbox 你是"
expect "the architect knows its job" "$(arguments_of "$second")" '你是团队的架构'
expect "the members know the architect" "$(arguments_of "$first")" '架构是架构'

# The team lead keeps the plan of its team, which the user and the leader see.
wait_for 'no plan yet'
plan() { printf '%s' "$2" | msg plan --from "$1"; }
steps='{"now":"开发在写接口","steps":[{"step":"看现有的用户模块","owner":"开发","status":"done"},{"step":"写登录接口","owner":"开发","status":"doing"},{"step":"审查全部改动","owner":"审查","status":"todo"}]}'
expect "plan of a member" "$(plan "$first" "$steps")" 'only a team lead'
expect "plan of the leader" "$(plan %0 "$steps")" 'only a team lead'
expect "blocked without a reason" "$(plan "$second" '{"now":"x","steps":[{"step":"a","status":"blocked"}]}')" 'needs why'
expect "a lead without a plan is reminded" "$(msg tell --from "$second" "$first" 开始写)" 'Reminder: you lead a team'
expect "a plan" "$(plan "$second" "$steps")" 'saved: 1/3 steps done'
[[ -z "$(t display-message -p -t "$second" '#{@plan_due}')" ]] || fail "saving the plan did not clear the mark"
[[ "$(msg tell --from "$second" "$first" 继续)" != *Reminder* ]] || fail "a lead was reminded right after saving"
# A report to the lead marks the plan as due. Codex has no hook here, so the message says it.
msg tell --from "$first" "$second" 接口写好了 >/dev/null
for _ in $(seq 50); do [[ "$(t capture-pane -p -J -S - -t "$second")" != *提醒组长* ]] || break; sleep 0.2; done
expect "the lead is reminded" "$(t capture-pane -p -J -S - -t "$second")" '提醒组长'
check() { printf '%s' "$2" | TMUX="$(t display-message -p '#{socket_path},#{pid},0')" TMUX_PANE="$1" "${PROGRAM_DIR}/agent-msg.sh" plan-check; }
expect "the hook stops the lead" "$(check "$second" '{"hook_event_name":"Stop","stop_hook_active":false}')" '"decision":"block"'
[[ -z "$(check "$second" '{"stop_hook_active": true}')" ]] || fail "the hook stopped the lead twice in a row"
[[ -z "$(check "$first" '{}')" ]] || fail "the hook stopped a member"
plan "$second" "$steps" >/dev/null
[[ -z "$(check "$second" '{}')" ]] || fail "the hook stopped the lead after it saved the plan"
list="$(msg list --all)"
expect "the leader sees it" "$(grep -A2 'leader of: 登录组' <<<"$list")" 'plan: 1/3 steps done'
expect "what happens now" "$list" 'now: 开发在写接口'
wait_for '⏳ 写登录接口'
click '1/3'
wait_for '看现有的用户模块'
expect "the goal" "$(view)" 'goal 加上登录功能'
click '🔙 Back'
wait_for '👥 1:登录组'
# All members wait at their prompt: with steps of the plan left, they wait for something, so the
# hint says that; with the plan done, the team waits for the user. With a member at work, neither.
hint_is() { # <the hint, or nothing>: the one row under the team, between the plan and the members
  local shown_now i
  for ((i = 0; i < 75; i++)); do
    shown_now="$(steady "$(sidebar_pane)" | sed -n '/👥 1:登录组/,/├ /p')"
    case "$1" in
      '') [[ "$shown_now" == *'plan open'* || "$shown_now" == *'idle, needs a task'* ]] || return 0 ;;
      *) [[ "$shown_now" != *"$1"* ]] || return 0 ;;
    esac
    sleep 0.2
  done
  fail "the hint of the team is not '$1': $(shown)"
}
hint_is '⏳ idle, plan open'
[[ "$(shown | sed -n '/👥 1:登录组/,/├ /p')" != *'idle, needs a task'* ]] || fail "two hints: $(shown)"
(( $(row_of 'plan open') > $(row_of '⏳ 写登录接口') && $(row_of 'plan open') < $(row_of '架构 ⭐') )) ||
  fail "the hint is not between the plan and the members: $(shown)"
for width in 26 60 36; do
  t resize-pane -t "$(sidebar_pane)" -x "$width"
  aligned "an unfinished plan at $width columns"
  hint_is '⏳ idle, plan open' # short enough for 26 columns too
done
# The same without colors.
t set-environment -g NO_COLOR 1
msg sidebar work: >/dev/null
msg sidebar work: >/dev/null
wait_for '[🔧 Settings]' # opened again without colors
hint_is '⏳ idle, plan open'
[[ "$(t capture-pane -e -p -t "$(sidebar_pane)")" != *[34]8\;[25]\;* ]] || fail "colors with NO_COLOR: $(t capture-pane -e -p -t "$(sidebar_pane)" | head -n 5 | cat -v)"
aligned "an unfinished plan without colors"
t set-environment -gu NO_COLOR
msg sidebar work: >/dev/null
msg sidebar work: >/dev/null
wait_for ' 🔧 Settings'
[[ "$(shown)" != *'[🔧 Settings]'* ]] || fail "still without colors: $(shown)"
hint_is '⏳ idle, plan open'
# A member at work: no hint. The next line typed ends its work.
t send-keys -t "$first" work Enter
hint_is ''
t send-keys -t "$first" 好了 Enter
hint_is '⏳ idle, plan open'
# The plan done: the team waits for the user again.
plan "$second" '{"now":"都做完了","steps":[{"step":"看现有的用户模块","owner":"开发","status":"done"},{"step":"写登录接口","owner":"开发","status":"done"}]}' >/dev/null
hint_is '💤 idle, needs a task'
[[ "$(shown | sed -n '/👥 1:登录组/,/├ /p')" != *'plan open'* ]] || fail "two hints: $(shown)"
t resize-pane -t "$(sidebar_pane)" -x 26
aligned "a finished plan at 26 columns"
t resize-pane -t "$(sidebar_pane)" -x 36
plan "$second" "$steps" >/dev/null # as it was
hint_is '⏳ idle, plan open'

# Members take tasks, but cannot ask for more of them, and the size of a team is limited.
expect "task for the team" "$(msg ask --from %0 登录组 看一下改动)" "sent to 登录组:架构 (${second})"
expect "words of the user" "$(AGENT_MSG_USER_SAID='登录组的审查' msg ask --from %0 登录组:审查 看一下)" 'sent to 登录组:审查'
expect "another agent than the user said" "$(AGENT_MSG_USER_SAID='登录组的开发' msg ask --from %0 登录组:审查 看一下)" 'NOT SENT'
expect "proposal of a member" "$(propose "$reviewer" "$(team 登录 "$one")")" 'only the leader that opened it'
expect "size of the team" "$(propose %0 "$(more 登录组 "$one" "$one" "$one")")" 'has 3 already'
# In a variable: bash 3.2 brace-expands {a,b} in a string quoted inside "$( )" (see roles.sh).
lead_for_open="{\"team\":\"登录组\",\"goal\":\"x\",\"lead\":true,\"members\":[${one}]}"
expect "a team lead for an open team" "$(propose %0 "$lead_for_open")" 'can only come with a new team'

# Match the ID in the body, not the delivery number in the notification header.
proposal_number() {
  [[ "$1" =~ Proposal\ #([0-9]+) ]] || fail "not a proposal: $1"
  echo "${BASH_REMATCH[1]}"
}
decision() { # <leader pane> <team> <proposal number> <outcome>
  local i line
  for ((i=0; i<75; i++)); do
    line="$(t capture-pane -p -J -S - -t "$1" | grep -F "「$2」的组队申请（#$3）" || true)"
    [[ "$line" == *"$4"* ]] && return 0
    sleep 0.2
  done
  fail "no '$4' for 「$2」 (#$3): $(t capture-pane -p -J -S - -t "$1")"
}
# Refusing opens nothing, and the lead is told.
refused="$(proposal_number "$(propose %0 "$(team 支付 "$one")")")"
wait_for 'New team 支付'
click 'Review'
click '🚫 Refuse'
decision %0 支付 "$refused" '没有打开任何成员'
[[ -z "$(named 支付:架构)$(named 支付:开发)" ]] || fail "a refused team was opened"
[[ "$(t list-panes -t 登录组 -F x | grep -c x)" == 3 ]] || fail "a refused member was opened"

# The role of an open member can be changed, too.
click '检查改动，不'
wait_box "检查改动，不"
screen send-keys -t screen C-u
screen send-keys -t screen -l 只看安全问题
screen send-keys -t screen Enter
for _ in $(seq 50); do [[ "$(msg list --all)" != *'role: 只看安全问题'* ]] || break; sleep 0.2; done
expect "changed role" "$(msg list --all)" 'role: 只看安全问题'
for _ in $(seq 50); do [[ "$(t capture-pane -p -J -S - -t "$reviewer")" != *用户修改了你的职责* ]] || break; sleep 0.2; done
expect "the member is told" "$(t capture-pane -p -J -S - -t "$reviewer")" '用户修改了你的职责'

# New members join the window of their team, and get a number when it has the name already.
propose %0 "$(more 登录组 "$(member 审查 claude 写二)")" >/dev/null
click 'Review'
wait_for 'Add members'
click '🚀 Open 1'
for _ in $(seq 100); do [[ "$(t list-panes -t 登录组 -F x | grep -c x)" != 4 ]] || break; sleep 0.2; done
sleep 1
expect "names of new members" "$(t list-panes -t 登录组 -F '<#{@pane_name}>')" '<审查-2>'
expect "a full team" "$(propose %0 "$(more 登录组 "$one")")" 'has 4 already'
for _ in $(seq 50); do [[ "$(t capture-pane -p -J -S - -t "$second")" != *来了新组员* ]] || break; sleep 0.2; done
expect "the team lead is told" "$(t capture-pane -p -J -S - -t "$second")" '来了新组员'

# A second team of the same leader can have the same names.
propose %0 "$(team 支付 "$(printf '{"name":"审查","expert":"代码审查"}')" "$(member 甲 codex 写四)")" >/dev/null
click 'Review'
# The default changes from automatic to full access, and applies to this proposal, too.
wait_for '🤖 auto' # the row of access; its word Default is left out at 36 columns
choose_after 'New team' '🔓 full'
for _ in $(seq 50); do ! grep -q '"full"' "${XDG_CONFIG_HOME}/agent-msg/team.json" 2>/dev/null || break; sleep 0.1; done
click '🚀 Open 3'
for _ in $(seq 100); do [[ "$(msg list --all)" != *'team: 支付 (lead)'* ]] || break; sleep 0.2; done
sleep 1
other="$(t list-panes -t 支付 -F '#{pane_id} #{@agent_name}' | sed -n 's/ 审查$//p')"
expect "same name in two teams" "$(msg ask --from %0 支付:审查 问一下)" "sent to 支付:审查 (${other})"
expect "name of two agents" "$(msg ask --from %0 审查 问一下)" 'matches several panes'
member_of_team="$(t list-panes -t 支付 -F '#{pane_id} #{@agent_name}' | sed -n 's/ 甲$//p')"
# The reviewer is a Codex expert, the architect a Claude one.
expect "Codex with full access" "$(arguments_of "$other")" '--dangerously-bypass-approvals-and-sandbox'
expect "a Codex expert" "$(arguments_of "$other")" '--profile agent-msg-expert'
expect_no_codex_sandbox "full Claude" "$(arguments_of "$(named 支付:架构)")"
expect "Claude with full access" "$(arguments_of "$(named 支付:架构)")" '--dangerously-skip-permissions'
expect "a Claude expert" "$(arguments_of "$(named 支付:架构)")" '--plugin-dir'
expect "a Claude lead has the hook" "$(arguments_of "$(named 支付:架构)")" "plan-check"
[[ "$(arguments_of "$other")" != *plan-check* ]] || fail "a member that does not lead got the hook"
[[ "$(arguments_of "$first")" != *plan-check* ]] || fail "a member got the hook of the lead"
expect "its instructions" "$(arguments_of "$(named 支付:架构)")" '架构/instructions.md'
expect "its role" "$(msg list --all)" 'role: 审查其他成员的改动'
expect "no such expert" "$(propose %0 '{"team":"x","goal":"g","members":[{"expert":"没有这个","lead":true}]}')" 'no expert called'
expect "the experts" "$(msg experts)" "代码审查$(printf '\t')codex"

# Experts for Codex and agy, only on this machine.
experts="${XDG_CONFIG_HOME}/agent-msg/experts"
mkdir -p "${experts}/库专家/skills/查询" "${experts}/写手"
printf '{"type":"codex","description":"数据库","role":"查数据"}' >"${experts}/库专家/expert.json"
printf '只用只读查询。' >"${experts}/库专家/instructions.md"
printf -- '---\nname: 查询\ndescription: x\n---\n' >"${experts}/库专家/skills/查询/SKILL.md"
printf '{"mcpServers":{"db":{"command":"dbtool","env":{"DB_TOKEN":"${DB_TOKEN}"}}}}' >"${experts}/库专家/mcp.json"
printf '{"type":"agy","description":"写作"}' >"${experts}/写手/expert.json" # not for agy
[[ "$(msg experts)" != *写手* ]] || fail "an expert for agy is offered"
propose %0 '{"team":"资料","goal":"g","members":[{"expert":"库专家"}]}' >/dev/null
click 'Review'
wait_for '库专家'
choose_after '库专家' '🔒 ask'
wait_for '照常询问'
choose_after 'claude >' '🔒 ask'
click '🚀 Open 2'
for _ in $(seq 100); do [[ "$(msg list --all)" != *'team: 资料 (lead)'* ]] || break; sleep 0.2; done
sleep 1
database="$(t list-panes -a -F '#{pane_id} #{@team_name}:#{@pane_name}' | sed -n 's/ 资料:库专家$//p')"
for pane in "$database" "$(named 资料:架构)"; do
  expect "ask access" "$(t display-message -pt "$pane" '#{@agent_access}')" ask
  expect_no_codex_sandbox "ask member $pane" "$(arguments_of "$pane")"
done
expect "a Codex expert" "$(arguments_of "$database")" '--profile agent-msg-expert'
# It has a Codex directory of its own: links to the real one, and the skills of the expert.
home="$(dirname "$(grep -l 只用只读查询 "${AGENT_MSG_STATE_DIR}"/codex/*/agent-msg-expert.config.toml)")"
expect "its directory" "$(command_line "$(t display-message -p -t "$database" '#{pane_pid}')")" 'CODEX_HOME="$3"'
profile="$(cat "${home}/agent-msg-expert.config.toml")"
expect "its instructions" "$profile" '只用只读查询'
expect "its MCP" "$profile" 'env_vars = ["DB_TOKEN"]'
[[ "$profile" != *'${DB_TOKEN}'* ]] || fail "a secret would be in the profile"
[[ -L "${home}/skills/查询" && -L "${home}/sessions" && -L "${home}/state.sqlite-wal" ]] || fail "the Codex directory is not made of links: $(ls -la "$home")"
expect "the real directory" "$(readlink "${home}/sessions")" "${CODEX_HOME}/sessions"

expect "Codex with full access" "$(arguments_of "$member_of_team")" '--dangerously-bypass-approvals-and-sandbox'
expect "the default is kept" "$(cat "${XDG_CONFIG_HOME}/agent-msg/team.json")" '"access":"full"'
expect "the own team comes first" "$(msg ask --from "$member_of_team" 审查 问一下)" "(${other})"
# Within a team, which includes its leader, messages are not limited by default.
for _ in $(seq 12); do last="$(msg tell --from %0 支付:审查 x)"; done
expect "no limit in a team" "$last" 'sent to'
# Between other agents they are; the user changes the limit and clears the counts in the sidebar.
click '🔧 Settings'
wait_for 'Others'
[[ "$(shown | grep -F 'Others')" == *' 30 '* ]] || fail "the limit between other agents: $(shown)"
aligned "the settings at 36 columns"
# Narrow, the buttons keep only their icons, and the rows still fit.
t resize-pane -t "$(sidebar_pane)" -x 26
aligned "the settings at 26 columns"
[[ "$(shown)" != *Edit* ]] || fail "words on buttons in a narrow sidebar: $(shown)"
t resize-pane -t "$(sidebar_pane)" -x 36
wait_for '📝 Edit'
click 'Others'
wait_box '30'
screen send-keys -t screen C-u
screen send-keys -t screen -l 2
screen send-keys -t screen Enter
for _ in $(seq 50); do ! grep -q '"messages":2' "${XDG_CONFIG_HOME}/agent-msg/team.json" 2>/dev/null || break; sleep 0.1; done
expect "the new limit" "$(cat "${XDG_CONFIG_HOME}/agent-msg/team.json")" '"messages":2'
for _ in 1 2 3; do last="$(msg tell --from "$member_of_team" 资料 x)"; done
expect "limit between teams" "$last" 'limit of 2 messages in 30 minutes'
wait_for 'hit msg' # "limit" may wrap to the next row
click '🔄 Reset'
expect "cleared" "$(msg tell --from "$member_of_team" 资料 x)" 'sent to'

# #1079: models by role. Without a setting only the tester gets a cheaper model; all else is
# Default, which adds no arguments.
settings_file="${XDG_CONFIG_HOME}/agent-msg/team.json"
model_row() { shown | grep -E "(^|[[:space:]])$1[[:space:]]" | head -n 1 || true; }
wait_for '🤖 Models'
[[ "$(model_row Test)" == *'6.2-sol·low'*Change* ]] || fail "the tester's model in Settings: $(shown)"
for role in Review Design Lead Other; do
  [[ "$(model_row "$role")" == *Default*Change* ]] || fail "$role is not Default in Settings: $(shown)"
done
aligned "the models at 36 columns"
t resize-pane -t "$(sidebar_pane)" -x 26
sleep 1
[[ "$(model_row Test)" == *'6.2-sol·lo'*'›'* && "$(model_row Test)" != *Change* ]] || fail "the tester's model at 26 columns: $(shown)"
aligned "the models at 26 columns"
t resize-pane -t "$(sidebar_pane)" -x 36
wait_for 'Change'
# Change opens the choices: Default first, then by tier, each with its tier.
click_in_row 'Test' 'Change'
wait_for 'gpt-6-luna'
[[ "$(shown)" == *Default* ]] || fail "no Default among the choices: $(shown)"
[[ "$(shown | grep -F 'gpt-6.3-astra')" == *'$$$$'* ]] || fail "the tier of gpt-6.3-astra: $(shown)"
[[ "$(shown | grep -F 'gpt-6-luna')" == *'$'* && "$(shown | grep -F 'gpt-6-luna')" != *'$$'* ]] || fail "the tier of gpt-6-luna: $(shown)"
aligned "the choices of a model"
click 'gpt-6-luna'
[[ "$(shown)" != *Done* ]] || click 'Done'
for _ in $(seq 50); do ! grep -q 'gpt-6-luna' "$settings_file" 2>/dev/null || break; sleep 0.1; done
# The default of the other type stays when the first change is saved.
expect "the tester's models saved" "$(node -p 'const { models } = require(process.argv[1]); [models.tester.codex.model, models.tester.claude.model].join(" ")' "$settings_file" 2>&1)" 'gpt-6-luna sonnet'

# A new member gets the model of its role, as Settings says; the leader cannot choose one. The
# user can change it in the proposal, this time only.
settings_snapshot="$(cat "$settings_file")"
# models <team>: "name=model/effort" of the members of a proposal of %0, from the queue.
proposed_models() {
  TEAM="$1" node -e '
    const { proposals = [] } = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
    const proposal = proposals.find(({ team }) => team === process.env.TEAM);
    if (proposal) console.log(proposal.members.map(({ name, model, effort }) => `${name}=${model ?? "?"}/${effort ?? "?"}`).join(" "));' "${AGENT_MSG_STATE_DIR}/queue.json"
}
# The Models section has a row "Review" too: the proposal's button is clicked outside Settings.
review() {
  [[ "$(shown)" != *'🤖 Models'* ]] || click 'Back'
  for _ in $(seq 25); do [[ "$(shown)" == *'🤖 Models'* ]] || break; sleep 0.2; done
  click 'Review'
}
default_model() { [[ "$1" == Default ]]; } # an option of a pane: "Default", never empty (see restore.sh)
args_in() { arguments_of "$(named "$1")"; } # <team>:<name>
# The leader asks for a model and an effort; neither counts.
asked_model='{"name":"研发","type":"claude","role":"写代码","model":"fable","effort":"max"}'
first_models="$(propose %0 "$(team 模型组 "$(member 测试 codex 检查改动)" "$asked_model" "$(member 审查 codex 看改动)")")"
expect "a proposal with models" "$first_models" 'Nothing is open yet'
models_id="$(proposal_number "$first_models")"
shown_models=" $(proposed_models 模型组) "
expect "the tester by Settings" "$shown_models" ' 测试=gpt-6-luna/'
expect "the leader cannot choose a model" "$shown_models" ' 研发=/'
expect "changing a model as an agent" "$(msg team --from %0 model "$models_id" 审查 gpt-6.2-astra high)" 'only the user can do this'
# Kept apart from the proposal until it opens; the members' arguments below show it was used.
# (The page shows what was chosen on it, so "只这一次" appears only after a click there.)
expect "this time only" "$(msg team --from "$(sidebar_pane)" model "$models_id" 审查 gpt-6.2-astra high)" 'gpt-6.2-astra·high'
review
click '🚀 Open 4'
for _ in $(seq 100); do [[ "$(msg list --all)" != *'team: 模型组 (lead)'* ]] || break; sleep 0.2; done
sleep 1
expect "the tester's model" "$(args_in 模型组:测试)" '-m gpt-6-luna'
[[ "$(args_in 模型组:研发)" != *--model* && "$(args_in 模型组:研发)" != *--effort* ]] || fail "Default added arguments: $(args_in 模型组:研发)"
[[ "$(args_in 模型组:架构)" != *--model* ]] || fail "the architect is Default: $(args_in 模型组:架构)"
expect "this time only, the model" "$(args_in 模型组:审查)" '-m gpt-6.2-astra'
[[ "$(args_in 模型组:审查)" =~ model_reasoning_effort=\"?high ]] || fail "this time only, the effort: $(args_in 模型组:审查)"
expect "its pane keeps the model" "$(t display-message -p -t "$(named 模型组:测试)" '#{@agent_model}')" gpt-6-luna
default_model "$(t display-message -p -t "$(named 模型组:研发)" '#{@agent_model}')" || fail "a Default member's model option"
expect "the leader sees the models" "$(t capture-pane -p -J -S - -t %0)" 'gpt-6.2-astra'
expect "the leader sees Default" "$(t capture-pane -p -J -S - -t %0)" 'Default'
[[ "$(cat "$settings_file")" == "$settings_snapshot" ]] || fail "a change for this time only changed Settings: $(cat "$settings_file")"

# Settings of a role, and an expert's own model before them.
SETTINGS="$settings_file" node -e '
  const fs = require("fs"), file = process.env.SETTINGS, settings = JSON.parse(fs.readFileSync(file, "utf8"));
  settings.models = { developer: { claude: { model: "opus", effort: "high" } }, tester: { claude: { model: "sonnet", effort: "medium" } } };
  fs.writeFileSync(file, JSON.stringify(settings));'
mkdir -p "${experts}/模型专家"
printf '{"type":"claude","description":"测模型","role":"写代码","model":"sonnet","effort":"max"}' >"${experts}/模型专家/expert.json"
printf '写代码。' >"${experts}/模型专家/instructions.md"
model_expert='{"expert":"模型专家"}'
propose %0 "$(team 设置组 "$(member 测试 claude 写测试)" "$(member 研发 claude 写代码)" "$model_expert")" >/dev/null
review
click '🚀 Open 4'
for _ in $(seq 100); do [[ "$(msg list --all)" != *'team: 设置组 (lead)'* ]] || break; sleep 0.2; done
sleep 1
expect "a tester as Claude, by Settings" "$(args_in 设置组:测试)" '--model sonnet --effort medium'
expect "a developer, by Settings" "$(args_in 设置组:研发)" '--model opus --effort high'
expect "the expert's own model" "$(args_in 设置组:模型专家)" '--model sonnet'
expect "the expert's own effort" "$(args_in 设置组:模型专家)" '--effort max'
[[ "$(args_in 设置组:模型专家)" != *'--model opus'* ]] || fail "the settings came before the expert: $(args_in 设置组:模型专家)"

# Without a models setting, the tester's default. A model that the agent does not have: the
# agent prints an error and quits, and the leader is told who, which model, and what it said.
SETTINGS="$settings_file" node -e '
  const fs = require("fs"), file = process.env.SETTINGS, { models, ...settings } = JSON.parse(fs.readFileSync(file, "utf8"));
  fs.writeFileSync(file, JSON.stringify(settings));'
broken="$(propose %0 "$(team 坏模型组 "$(member 测试 codex 检查改动)" "$(member 写手 claude 写文档)")")"
msg team --from "$(sidebar_pane)" model "$(proposal_number "$broken")" 写手 claude-missing-model low >/dev/null
review
click '🚀 Open 3'
for _ in $(seq 100); do [[ "$(msg list --all)" != *'team: 坏模型组 (lead)'* ]] || break; sleep 0.2; done
sleep 1
expect "a tester by default" "$(args_in 坏模型组:测试)" '-m gpt-6.2-sol'
[[ "$(args_in 坏模型组:测试)" =~ model_reasoning_effort=\"?low ]] || fail "a tester's default effort: $(args_in 坏模型组:测试)"
for _ in $(seq 180); do [[ "$(t capture-pane -p -J -S - -t %0)" != *'model "claude-missing-model" not found'* ]] || break; sleep 0.5; done
told="$(t capture-pane -p -J -S - -t %0)"
expect "the leader is told what the member said" "$told" 'model "claude-missing-model" not found'
expect "the leader is told who" "$(grep -B 8 -F 'not found' <<<"$told" | tr -d '\n')" '写手'
expect "a log of the launch" "$(cat "${AGENT_MSG_STATE_DIR}/model-launches.jsonl" 2>&1)" 'claude-missing-model'
# The model teams go again, so that the tree below fits on the screen as before.
model_teams=()
for name in 模型组 设置组 坏模型组; do model_teams+=("$(t display-message -p -t "$(named "${name}:架构")" '#{@team_id}')"); done
for name in 模型组 设置组 坏模型组; do t kill-window -t "$(t display-message -p -t "$(named "${name}:架构")" '#{window_id}')"; done
sleep 3 # the daemon saves meanwhile
for team_id in "${model_teams[@]}"; do msg team --from "$(sidebar_pane)" forget "$team_id" >/dev/null; done
for team_id in "${model_teams[@]}"; do
  [[ "$(cat "${AGENT_MSG_STATE_DIR}/teams.json")" != *"$team_id"* ]] || fail "a model team is still in the archive"
done
# In a git repository the user can give a team a work tree and a branch of its own, with one click.
repo="${TEST_DIR}/仓库"
git init -q "$repo"
echo a >"${repo}/a"
git -C "$repo" add -A
git -C "$repo" -c user.email=t@t -c user.name=t commit -q -m first
leader2="$(t new-window -P -F '#{pane_id}' -t work: -c "$repo" "DYLD_LIBRARY_PATH='${NODE_LIB}' exec '${TEST_DIR}/bin/claude' '${PROGRAM_DIR}/tests/fake-agent.mjs'")"
sleep 1
propose "$leader2" "$(team 隔离组 "$(member 开发 claude 写代码)")" >/dev/null
click 'Review'
wait_for 'git worktree'
expect "isolation in an unshared git repository" "$(view | grep -F 'git worktree')" '⚪ off'
click 'git worktree'
wait_for '🟢 on'
click '🚀 Open 2'
for _ in $(seq 100); do [[ "$(msg list --all)" != *'team: 隔离组 (lead)'* ]] || break; sleep 0.2; done
sleep 1
expect "the work tree of the team" "$(t display-message -p -t "$(named 隔离组:开发)" '#{pane_current_path}')" '/隔离组'
expect "its branch" "$(git -C "$repo" branch --list 'team/*')" 'team/隔离组'
[[ "$(t display-message -p -t "$leader2" '#{pane_current_path}')" == *仓库 ]] || fail "the leader was moved"
# Dismiss the companion card before comparing the buttons in the pause dialog.
wait_for 'New team 集成验证'
click 'Review'
click '🚫 Refuse'
wait_for '🔧 Settings'
for _ in $(seq 50); do [[ "$(shown)" == *'New team 集成验证'* ]] || break; sleep 0.2; done
[[ "$(shown)" != *'New team 集成验证'* ]] || fail "the refused companion is still visible: $(shown)"
# A team in a work tree of its own does not get in the way, so the next one starts in the directory of
# the leader. Once a team works there, isolating is suggested to the next.
propose "$leader2" "$(team 第二组 "$(member 写手 claude 写文档)")" >/dev/null
wait_for 'New team 第二组'
click 'Review'
wait_for 'git worktree'
[[ "$(view)" != *'🟢 on'* ]] || fail "isolated although the other team is in a work tree of its own"
click '🚀 Open 2'
for _ in $(seq 100); do [[ "$(msg list --all)" != *'team: 第二组 (lead)'* ]] || break; sleep 0.2; done
sleep 1
expect "the directory of the leader" "$(t display-message -p -t "$(named 第二组:写手)" '#{pane_current_path}')" '仓库'
[[ "$(t display-message -p -t "$(named 第二组:写手)" '#{pane_current_path}')" != *worktrees* ]] || fail "not asked to isolate, but in a work tree"
# Without colors, buttons and switches are in brackets, cards have no shadows, and clicks work the same.
t set-environment -g NO_COLOR 1
for pane in $(t list-panes -a -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1 == 1 { print $2 }'); do t kill-pane -t "$pane"; done
propose "$leader2" "$(team 第三组 "$(member 甲 claude 写文档)")" >/dev/null
wait_for 'New team 第三组'
click '[Review]'
wait_for 'git worktree'
wait_for '[🟢 on]'
wait_for '[🚀 Open 2]'
[[ "$(t capture-pane -e -p -t "$(sidebar_pane)")" != *[34]8\;[25]\;* ]] || fail "colors with NO_COLOR: $(t capture-pane -e -p -t "$(sidebar_pane)" | head -n 5 | cat -v)"
[[ "$(shown)" != *'▀'* ]] || fail "shadows with NO_COLOR: $(shown)"
aligned "the proposal without colors"
click '[🚀 Open 2]'
for _ in $(seq 100); do [[ "$(msg list --all)" != *'team: 第三组 (lead)'* ]] || break; sleep 0.2; done
expect "opened without colors" "$(msg list --all)" 'team: 第三组 (lead)'
t set-environment -gu NO_COLOR
sleep 2 # opening a team switches to its leader
t select-window -t work:0
msg sidebar work:0 >/dev/null # with colors again
# A team is paused after a confirmation, resumed, and deleted with a second click.
paused_to_resume() { # 资料 is closed, and only among the teams to resume
  for _ in $(seq 100); do [[ "$(msg list --all)" == *'team: 资料 (lead)'* ]] || break; sleep 0.2; done
  [[ "$(msg list --all)" != *'team: 资料 (lead)'* ]] || fail "the team was not paused"
  for _ in $(seq 75); do [[ "$(shown)" == *':资料'* ]] || break; sleep 0.2; done
  [[ "$(shown)" != *':资料'* ]] || fail "a paused team stays in the tree: $(shown)"
  open_tab 🔁
  wait_for '👥 资料'
}
wait_for ':资料'
click_in_row '资料' 'Pause'
wait_for '! Pause'
aligned "the confirmation to pause"
click 'Cancel'
for _ in $(seq 50); do [[ "$(shown)" == *'! Pause'* ]] || break; sleep 0.2; done
[[ "$(shown)" != *'! Pause'* ]] || fail "the confirmation stays after Cancel"
expect "not paused by Cancel" "$(msg list --all)" 'team: 资料 (lead)'
click_in_row '资料' 'Pause'
click '! Pause'
paused_to_resume
[[ "$(shown | grep -F '👥 资料')" == *'👑+2'*Resume* ]] || fail "the paused team: $(shown)"
aligned "a team to resume"
# Resume on the folded row unfolds it; the one in the card opens the team.
click_in_row '👥 资料' 'Resume'
wait_for '! Delete'
# Its words at the right end one column further right than its buttons, as in the design.
aligned "an unfolded team to resume" edges
click_in_row '! Delete' 'Resume'
for _ in $(seq 100); do [[ "$(msg list --all)" != *'team: 资料 (lead)'* ]] || break; sleep 0.2; done
expect "resumed by a click" "$(msg list --all)" 'team: 资料 (lead)'
sleep 1
open_tab 👥 # the tree is in 👥, and the sidebar is still on 🔁
click_in_row '资料' 'Pause'
click '! Pause'
paused_to_resume
# Its card may be open still: a click on the row would close it.
[[ "$(steady "$(sidebar_pane)")" == *'! Delete'* ]] || click_in_row '👑+' '资料'
wait_for '! Delete'
click '! Delete'
wait_for '! Delete?'
expect "kept after one click" "$(cat "${AGENT_MSG_STATE_DIR}/teams.json")" '资料'
click '! Delete?'
for _ in $(seq 50); do [[ "$(cat "${AGENT_MSG_STATE_DIR}/teams.json")" == *'"资料"'* ]] || break; sleep 0.2; done
[[ "$(cat "${AGENT_MSG_STATE_DIR}/teams.json")" != *'"资料"'* ]] || fail "the team was not deleted"
wait_for 'no paused teams'
aligned "an empty tab of teams to resume"
# Gemini can lead a team.
gemini="$(t split-window -d -P -F '#{pane_id}' -t work:0 "DYLD_LIBRARY_PATH='${NODE_LIB}' exec '${TEST_DIR}/bin/agy' '${PROGRAM_DIR}/tests/fake-agent.mjs'")"
sleep 1
expect "Gemini as the leader" "$(propose "$gemini" "$(team 文档 "$(member 写手 claude 写文档)")")" 'Nothing is open yet'
# A leader has at most 10 teams. AGENT_MSG_MAX_TEAMS lowers that for a test, but cannot raise it.
# leader2 has three teams; panes with the options of a member stand for more of them.
expect "limit of teams" "$(AGENT_MSG_MAX_TEAMS=1 propose "$leader2" "$(team 另一组 "$(member 甲 claude 写文档)")")" 'at most 1 teams'
fake_team() { # <name>
  local pane
  pane="$(t new-window -d -P -F '#{pane_id}' -t work: "exec sleep 100000")"
  t set-option -p -t "$pane" @agent_lead "$leader2" \; set-option -p -t "$pane" @team_name "$1" \; set-option -p -t "$pane" @pane_name 甲
}
for i in 4 5 6 7 8 9; do fake_team "假的${i}"; done
expect "a tenth team" "$(AGENT_MSG_MAX_TEAMS=50 propose "$leader2" "$(team 第十组 "$(member 甲 claude 写文档)")")" 'Nothing is open yet'
fake_team 假的10
expect "no more than 10 teams" "$(AGENT_MSG_MAX_TEAMS=50 propose "$leader2" "$(team 第十一组 "$(member 甲 claude 写文档)")")" 'at most 10 teams'

# A member without a type gets one by its role: developers and the architect Claude, the others
# Codex. Without Codex in PATH, Claude. A type that was given is kept.
leader3="$(t new-window -P -F '#{pane_id}' -t work: "DYLD_LIBRARY_PATH='${NODE_LIB}' exec '${TEST_DIR}/bin/claude' '${PROGRAM_DIR}/tests/fake-agent.mjs'")"
sleep 1
untyped() { printf '{"name":"%s","role":"%s"}' "$@"; }
# A PATH with only the given agents, as stubs, and what agent-msg needs. The programs of the
# system come from a folder of links without the agents, which may be installed there.
system="${TEST_DIR}/system"
mkdir -p "$system"
for program in /usr/bin/* /bin/*; do
  [[ -f "$program" && -x "$program" ]] || continue
  case "${program##*/}" in claude | codex | agy) ;; *) ln -sfn "$program" "${system}/${program##*/}" ;; esac
done
only() { # <agent>...: prints the PATH
  local dir="${TEST_DIR}/only-$(IFS=-; echo "$*")" agent
  mkdir -p "$dir"
  for agent in "$@"; do ln -sf "${TEST_DIR}/bin/${agent}" "${dir}/${agent}"; done
  ln -sf "$NODE" "${dir}/node"
  ln -sf "$(command -v tmux)" "${dir}/tmux"
  echo "${dir}:${system}"
}
# types <team>: "name=type ..." of the proposal of leader3 for that team, once the daemon saved it.
types() {
  local i shown
  for ((i = 0; i < 50; i++)); do
    shown="$(TEAM="$1" LEAD="$leader3" node -e '
      const { proposals = [] } = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
      const proposal = proposals.find(({ lead, team }) => lead === process.env.LEAD && team === process.env.TEAM);
      if (proposal) console.log(proposal.members.map(({ name, type }) => `${name}=${type}`).join(" "));' "${AGENT_MSG_STATE_DIR}/queue.json" 2>/dev/null)"
    [[ -z "$shown" ]] || break
    sleep 0.1
  done
  echo "$shown"
}
with_both="$(only claude codex)" with_claude="$(only claude)"
! env PATH="$with_claude" /bin/sh -c "command -v codex" >/dev/null || fail "codex is still in: $with_claude"
original="$(PATH="$with_both" propose "$leader3" "$(team 类型组 "$(untyped 测试 检查研发的改动)" "$(untyped 研发 写代码)" "$(member 审查 claude 看改动)")")"
expect "types by role" "$original" 'Nothing is open yet'
[[ "$original" != *替换* ]] || fail "the first proposal replaced another leader's: $original"
previous="$(proposal_number "$original")"
shown="$(types 类型组)"
for want in 架构=claude 测试=codex 研发=claude 审查=claude; do expect "type by role" " $shown " " $want "; done
replacement="$(PATH="$with_both" propose "$leader3" "{\"team\":\"组长组\",\"goal\":\"x\",\"lead\":true,\"members\":[$(untyped 研发 写代码)]}")"
expect "a team lead" "$replacement" 'Nothing is open yet'
expect "replacement" "$replacement" '替换'
expect "replaced proposal" "$replacement" "「类型组」申请（#${previous}）"
shown="$(types 组长组)"
for want in 架构=claude 组长=codex 研发=claude; do expect "types with a team lead" " $shown " " $want "; done
# agent-msg.sh adds these folders to PATH, so Codex cannot be hidden when it is installed there;
# tests/roles.sh covers that case without them.
if [[ -x /usr/local/bin/codex || -x /opt/homebrew/bin/codex ]]; then
  echo "codex is installed in /usr/local/bin or /opt/homebrew/bin, so a team without it is not tested here"
else
  expect "no Codex" "$(HOME="${TEST_DIR}/home" PATH="$with_claude" propose "$leader3" "$(team 无codex组 "$(untyped 测试 检查改动)" "$(member 审查 codex 看改动)")")" 'Nothing is open yet'
  shown="$(types 无codex组)"
  for want in 测试=claude 审查=codex; do expect "types without Codex" " $shown " " $want "; done
fi
# Fail just the second member's split, after the architect has opened. Only the
# approval command uses this wrapper; the server and daemon still use real tmux.
partial="$(proposal_number "$(propose "$leader3" "$(team 部分打开 "$one")")")"
mkdir "$TEST_DIR/broken-split"
cat >"$TEST_DIR/broken-split/tmux" <<'TMUX'
#!/usr/bin/env bash
if [[ "$1" == split-window ]]; then
  echo "test split failed" >&2
  exit 1
fi
exec "$REAL_TMUX" "$@"
TMUX
chmod +x "$TEST_DIR/broken-split/tmux"
button="$(sidebar_pane)"
real_tmux="$(command -v tmux)"
result="$(printf '{"team":"部分打开","members":[{"name":"架构","expert":"架构","type":"claude","role":"设计","lead":true},%s]}' "$one" |
  REAL_TMUX="$real_tmux" PATH="$TEST_DIR/broken-split:$PATH" msg team --from "$button" open "$partial")"
expect "split failure" "$result" 'test split failed'
decision "$leader3" 部分打开 "$partial" '没有全部打开'
[[ -n "$(named 部分打开:架构)" && -z "$(named 部分打开:开发)" ]] || fail "expected only the architect"
expect "partial list" "$(t capture-pane -p -J -S - -t "$leader3")" '已打开：架构'
echo "agent-msg team tests passed"
