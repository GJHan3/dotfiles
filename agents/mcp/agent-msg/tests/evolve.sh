#!/usr/bin/env bash
# The tab 🌱 Evolve of the sidebar, in a private tmux and state directory with made-up rules,
# skills and retrospectives: the hint on the main page, the sub-tabs Pending, Active and Retros
# and which one opens, the keys, the choices that take two clicks, the entry in the settings,
# and the layout at 26, 36 and 60 columns, with and without colors. See docs/evolve-tab-design.md.
set -euo pipefail
source "$(dirname "$0")/team-fixture.bash"
# The restart test below touches markdown.mjs: in a copy, so that only this sidebar restarts and
# not those of other suites or agents that use this checkout. The experts stay next to it, where
# experts.mjs looks for them. The cleanup removes TEST_DIR with the copy.
mkdir -p "$TEST_DIR/agents/mcp"
cp -R "$PROGRAM_DIR/../../experts" "$TEST_DIR/agents/experts"
cp -R "$PROGRAM_DIR" "$TEST_DIR/agents/mcp/agent-msg"
PROGRAM_DIR="$TEST_DIR/agents/mcp/agent-msg"
start_sidebar_team 进化
team="$(t display-message -pt "$(member 架构)" '#{@team_id}')"
ev() { node "$PROGRAM_DIR/tests/evolve-test.mjs" "$@"; }
tabs() { node "$PROGRAM_DIR/tests/tabs.mjs" "$@"; }
view() { t capture-pane -pt "$button"; }
# The sidebar once two captures in a row are the same: a click on a screen that is still being
# drawn can land on another row.
steady() {
  local before now i
  now="$(view)"
  for ((i = 0; i < 50; i++)); do
    before="$now"
    sleep 0.3
    now="$(view)"
    [[ "$now" != "$before" ]] || break
  done
  printf '%s\n' "$now"
}
gone() { # <text>: within 15 seconds
  local i
  for ((i = 0; i < 75; i++)); do
    [[ "$(view)" == *"$1"* ]] || return 0
    sleep 0.2
  done
  fail "$1 stays: $(view)"
}
mouse() { t send-keys -t "$button" -l $'\e[<0;'"$1"M$'\e[<0;'"$1"m; }
click() { # <text> [the text of a row above it]
  local place
  wait_sidebar "$1"
  place="$(steady | ev click "$@")" || fail "cannot locate $1${2:+ below $2}: $(view)"
  mouse "$place"
}
key() { t send-keys -t "$button" -l "$1"; sleep 0.5; }
active_tab() { steady | tabs active || true; }
sub_tab() { steady | tabs sub || true; }
is_tab() { # <icon> <what>: the current tab, within 5 seconds
  local i
  for ((i = 0; i < 25; i++)); do [[ "$(active_tab)" != "$1" ]] || return 0; sleep 0.2; done
  fail "$2: the tab is $(active_tab), not $1: $(view)"
}
is_sub() { # <icon> <what>: the current sub-tab of 🌱, by the ━ under it
  local i
  for ((i = 0; i < 25; i++)); do [[ "$(sub_tab)" != "$1" ]] || return 0; sleep 0.2; done
  fail "$2: the sub-tab is $(sub_tab), not $1: $(view)"
}
open_evolve() {
  local place
  place="$(steady | tabs place 🌱)" || fail "no tab 🌱: $(view)"
  mouse "$place"
}
bar() { steady | sed -n "$(steady | tabs bar)p"; }
# Cards of 🌱 are checked for their edges only: words such as harmful at the right of a title end
# one column further right than the buttons, as in the design, and "·" separates words in them.
aligned() { # <what> [edges]
  local problems
  problems="$(steady | node "$PROGRAM_DIR/tests/screen.mjs" "$(t display-message -pt "$button" '#{pane_width}')" "$1" ${2:+0 "$2"})" ||
    fail "$1 is misaligned: $problems"$'\n'"$(view)"
}
# Down until a text shows, a card at a time.
down_to() { # <text>
  local i
  for ((i = 0; i < 8; i++)); do
    [[ "$(steady)" != *"$1"* ]] || return 0
    key $'\e[B'
  done
  fail "$1 is not below: $(view)"
}
up_top() { local i; for ((i = 0; i < 8; i++)); do key $'\e[A'; done; }

ev seed "$team" 进化
t select-window -t work:0
# Nothing above the tab bar says what waits: only the number on the tab 🌱, in red while a rule
# is harmful (leader #1782). In no tab is there a row "N pending".
wait_badge 3
[[ "$(steady)" != *pending* ]] || fail "a row of what is pending above the bar: $(view)"
wait_badge_color '38;2;255;117;127' "with a harmful rule"
[[ "$(bar)" != *'!'* ]] || fail "a ! on the tab bar with colors: $(bar)"
[[ "$(badge_background)" != '48;2;59;66;97' ]] || fail "the red number has the background of a button: $(view)"
key 3
[[ "$(steady)" != *[0-9]' pending'* ]] || fail "a row of what is pending in 📜: $(view)"
wait_badge_color '38;2;255;117;127' "with a harmful rule, in 📜"
key 1
for text in 'New rule' 'New skill' 'Revoke?' '复盘提议' '技能提议'; do
  [[ "$(steady)" != *"$text"* ]] || fail "a card of $text on the main page: $(view)"
done
aligned "the main page with what waits"
# Five tabs in English, 👥 Agents first and current; 5 chooses 🌱, which counts what waits for
# the user (docs/sidebar-design.md §12). The current tab has its name where there is room: at 60
# columns; at 36 the bar narrows it to its icon.
t resize-pane -t "$button" -x 60
sleep 1
[[ "$(bar)" == *'👥 Agents'* ]] || fail "the tab of agents: $(bar)"
[[ "$(bar)" =~ 🌱(\ Evolve\ )?3 ]] || fail "the count of 🌱: $(bar)"
key 3
is_tab 📜 "key 3"
[[ "$(bar)" == *'📜 Msgs'* ]] || fail "the tab of messages: $(bar)"
key 4
is_tab ❓ "key 4"
[[ "$(bar)" == *'❓ Wait'* ]] || fail "the tab Wait: $(bar)"
key 5
is_tab 🔁 "key 5"
[[ "$(bar)" == *'🔁 Resume'* ]] || fail "the tab Resume: $(bar)"
key 2
is_tab 🌱 "key 2"
[[ "$(bar)" == *'🌱 Evolve 3'* ]] || fail "the tab Evolve: $(bar)"
key 1
is_tab 👥 "key 1"
t resize-pane -t "$button" -x 36
sleep 1
# A click on the tab 🌱 opens Pending, with what the user has not seen there, at the top.
open_evolve
is_tab 🌱 "a click on the tab"
is_sub 🔔 "a click on the tab"
wait_sidebar 'Revoke?'
wait_sidebar 'harmful'
wait_sidebar 'New rule'
aligned "Pending" edges
# In a low window the cards do not fit: ↓ and ↑ move Pending a card at a time.
t resize-window -t work: -y 36
wait_sidebar 'more'
top="$(steady)"
key $'\e[B'
[[ "$(steady)" != "$top" ]] || fail "↓ did not move Pending: $(view)"
aligned "Pending moved down" edges
key $'\e[A'
[[ "$(steady)" == "$top" ]] || fail "↑ did not go back: $(view)"
# Keys that come together are taken one by one: two ↓ at once go as far as two apart.
key $'\e[B'
key $'\e[B'
two="$(steady)"
[[ "$two" != "$top" ]] || fail "two ↓ did not move Pending: $(view)"
key $'\e[A'
key $'\e[A'
[[ "$(steady)" == "$top" ]] || fail "two ↑ did not go back: $(view)"
key $'\e[B\e[B'
[[ "$(steady)" == "$two" ]] || fail "two ↓ at once did not go as far as two apart: $(view)"
key $'\e[A\e[A'
[[ "$(steady)" == "$top" ]] || fail "two ↑ at once did not go back: $(view)"
t resize-window -t work: -A
# The proposed skill: its dangerous command whole and in red, and Accept takes two clicks.
down_to 'New skill'
down_to 'Accept'
steady | ev command || fail "the command of S1"
styled="$(t capture-pane -ept "$button")"
expect "the dangerous command in red" "$(grep -F 'git push' <<<"$styled" | head -n 1)" '38;2;255;117;127'
click '✓ Accept' 'S1'
wait_sidebar '✓ Accept?'
wait_sidebar '危险命令'
ev check S1 proposed
click '✓ Accept?'
ev check S1 trial
# ! Revoke takes two clicks; the first one goes back after 8 seconds.
up_top
click '! Revoke' 'R2'
wait_sidebar '! Revoke?'
wait_sidebar '再点一次撤掉'
ev check R2 harmful
sleep 9
gone '! Revoke?'
ev check R2 harmful
click '! Revoke' 'R2'
wait_sidebar '! Revoke?'
click '! Revoke?'
ev check R2 revoked
key 1
wait_badge 1
wait_badge_color '38;2;160;170;210' "with nothing harmful or expired"
key 2
# ← and → choose sub-tabs and stop at both ends; Pending is the first.
key $'\e[D'
is_sub 🔔 "← at Pending"
key $'\e[C'
is_sub 🟢 "→ from Pending"
key $'\e[C'
is_sub 🔍 "→ from Active"
key $'\e[C'
is_sub 🔍 "→ at Retros"
key $'\e[D'
is_sub 🟢 "← from Retros"
# Active: a row for each rule and skill in force; a click opens one, another click closes it.
wait_sidebar 'R3'
wait_sidebar 'S2'
[[ "$(steady | grep -F 'R3')" == *'trial 1/3'* ]] || fail "the state of R3: $(view)"
[[ "$(steady | grep -F 'R4')" == *effective* ]] || fail "the state of R4: $(view)"
# Besides the line "R2 revoked" for a few seconds, R2 is not listed.
[[ -z "$(steady | grep -F 'R2' | grep -vF 'R2 revoked')" ]] || fail "a revoked rule is active: $(view)"
aligned "Active"
click 'R3'
wait_sidebar 'target stuck'
wait_sidebar '! Revoke'
aligned "Active with R3 open" edges
click '接到追加需求'
gone 'target stuck'
# Retros: one row or two for each round, newest first; a click opens it.
key $'\e[C'
is_sub 🔍 "→ to Retros"
wait_sidebar '进化 #42'
wait_sidebar 'no retro yet'
(( $(steady | grep -nF '进化 #42' | cut -d: -f1) < $(steady | grep -nF '进化 #40' | cut -d: -f1) )) || fail "the newest retro is not first: $(view)"
aligned "Retros"
click '进化 #42'
wait_sidebar 'time 24m'
wait_sidebar '[stuck]'
aligned "Retros with one open" edges
# Which sub-tab opens: the one the user chose, unless something new waits; seen ones do not.
key 1
key 2
is_sub 🔍 "the sub-tab the user chose"
ev propose "$team" 进化 R5
key 1
wait_badge 2
key 2
is_sub 🔔 "a new proposal"
key $'\e[C'
is_sub 🟢 "→ from Pending again"
key 1
key 2
is_sub 🟢 "seen proposals"
# A click on the tab opens as the key does: with the choice, when nothing is new.
key 1
open_evolve
is_sub 🟢 "seen proposals, by a click on the tab"
# A restart keeps the tab and the sub-tab.
old_pid="$(t display-message -pt "$button" '#{pane_pid}')"
touch "$PROGRAM_DIR/markdown.mjs"
for ((i = 0; i < 50; i++)); do [[ "$(t display-message -pt "$button" '#{pane_pid}')" == "$old_pid" ]] || break; sleep 0.2; done
[[ "$(t display-message -pt "$button" '#{pane_pid}')" != "$old_pid" ]] || fail "the sidebar did not restart"
wait_sidebar '🌱'
is_tab 🌱 "after a restart"
is_sub 🟢 "after a restart"
# The settings have one row for the rules and skills, which opens Active.
key $'\e[C'
is_sub 🔍 "→ to Retros before the settings"
key 1 # 🔧 Settings is on the first row of the tree, in 👥
is_tab 👥 "key 1 for the settings"
click '🔧'
wait_sidebar '🌱 Rules & skills'
[[ "$(steady)" != *'规则和技能'* ]] || fail "the old section in the settings: $(view)"
click 'Open' '🌱 Rules & skills'
is_tab 🌱 "the entry in the settings"
is_sub 🟢 "the entry in the settings"
# 26, 36 and 60 columns, with and without colors: every sub-tab aligned, and the current one is
# the one above the ━, never in [ ].
for mode in color NO_COLOR; do
  if [[ $mode == NO_COLOR ]]; then
    msg sidebar work:0
    t set-environment -g NO_COLOR 1
    msg sidebar work:0
    button="$(sidebar)"
    wait_sidebar '🌱'
    key 2
  fi
  for width in 26 36 60; do
    t resize-pane -t "$button" -x "$width"
    sleep 1
    [[ "$(t display-message -pt "$button" '#{pane_width}')" == "$width" ]] || fail "expected $width columns"
    key $'\e[D'
    key $'\e[D'
    for sub in 🔔 🟢 🔍; do
      is_sub "$sub" "$mode at $width columns"
      aligned "$sub at $width columns, $mode" edges
      if [[ $mode == NO_COLOR ]]; then
        [[ "$(bar)" == *'[🌱'* ]] || fail "the current tab without colors: $(bar)"
        [[ "$(steady | grep -B1 -E '^ *[─━]+ *$' | head -n 1)" != *'['* ]] || fail "[ ] in the sub-tabs: $(view)"
        [[ "$(t capture-pane -ept "$button")" != *[34]8\;[25]\;* ]] || fail "colors with NO_COLOR at $width columns"
      fi
      key $'\e[C'
    done
  done
  key 1
  aligned "the main page at 60 columns, $mode"
  t resize-pane -t "$button" -x 36
done
t set-environment -gu NO_COLOR
msg sidebar work:0
msg sidebar work:0
button="$(sidebar)"
wait_sidebar '🌱'
# Without colors, "!" after the number on the tab 🌱 stands for the red of a harmful or expired
# rule (leader #1795). Here R1 and R5 wait; R2 is revoked, then harmful for a while.
bar_mark() { # <count> <! or nothing> <what>: the tab at 36 and 26 columns
  local width i row
  for width in 36 26; do
    t resize-pane -t "$button" -x "$width"
    for ((i = 0; i < 50; i++)); do
      [[ "$(t display-message -pt "$button" '#{pane_width}')" == "$width" ]] &&
        row="$(steady | sed -n "$(steady | tabs bar)p")" && [[ "$row" =~ 🌱(\ Evolve)?\ ?$1$2([^0-9!]|$) ]] && break
      sleep 0.2
    done
    ((i < 50)) || fail "$3 at $width columns: no 🌱$1$2 on the tab bar: $(view)"
  done
  t resize-pane -t "$button" -x 36
}
t set-environment -g NO_COLOR 1
msg sidebar work:0
msg sidebar work:0
button="$(sidebar)"
wait_sidebar '[👥'
bar_mark 2 '' "nothing harmful or expired"
ev status R2 harmful
bar_mark 3 '!' "a harmful rule without colors"
ev status R2 revoked
bar_mark 2 '' "the harmful rule gone"
t set-environment -gu NO_COLOR
msg sidebar work:0
msg sidebar work:0
button="$(sidebar)"
wait_sidebar '🌱'
# With nothing to decide, 🌱 counts 0 in dim, like an empty ❓.
msg rules --from "$button" reject R1 >/dev/null
msg rules --from "$button" reject R5 >/dev/null
ev check R1 rejected
ev check R5 rejected
wait_badge 0
gone 'pending'
styled="$(t capture-pane -ept "$button" | grep -F '🌱' || true)"
dim='38;2;130;139;184'
[[ "$styled" =~ $'\e'\[[0-9\;]*${dim}[0-9\;]*m[^$'\e']*🌱 ]] || fail "🌱 0 is not dim: $(printf '%q' "$styled")"
# Old messages of AI中心 count as choices of the user, like those of AI Hub.
AGENT_MSG_STATE_DIR="$TEST_DIR/manual" ev manual
# The notices of the program, such as the one about the team opened at the start, come from AI Hub.
for ((i = 0; i < 50; i++)); do grep -q '"from":"AI Hub"' "$AGENT_MSG_STATE_DIR/history.jsonl" 2>/dev/null && break; sleep 0.2; done
grep -q '"from":"AI Hub"' "$AGENT_MSG_STATE_DIR/history.jsonl" || fail "no notice from AI Hub: $(grep -o '"from":"[^"]*"' "$AGENT_MSG_STATE_DIR/history.jsonl" | sort | uniq -c)"
! grep -q '"from":"AI中心"' "$AGENT_MSG_STATE_DIR/history.jsonl" || fail "a new notice from AI中心"
echo "agent-msg evolve tests passed"
