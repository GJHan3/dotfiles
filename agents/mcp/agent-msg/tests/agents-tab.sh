#!/usr/bin/env bash
# The tab 👥 Agents of the sidebar (docs/sidebar-design.md §12), in a private tmux and state
# directory: it is the first tab and opens by default; the tab bar stands above the agent tree;
# keys 1–5 and Tab choose Agents, Evolve, Msgs, Wait and Resume; another tab shows no tree, and its
# content fills the height below the bar; ↓ in 👥 scrolls by one row; the tab is kept on a restart;
# Settings opens from 👥; the bar fits at 26 columns. Teams and sessions fold with ▾ and ▸, also
# after a restart, and a folded team counts its members that wait; ^ N above and v N more scroll
# a screen when clicked (§12.1).
set -euo pipefail
source "$(dirname "$0")/team-fixture.bash"
# From a copy, so that a change to the program in this checkout restarts no sidebar of this test.
# The experts stay next to it, where experts.mjs looks for them.
mkdir -p "$TEST_DIR/agents/mcp"
cp -R "$PROGRAM_DIR/../../experts" "$TEST_DIR/agents/experts"
cp -R "$PROGRAM_DIR" "$TEST_DIR/agents/mcp/agent-msg"
PROGRAM_DIR="$TEST_DIR/agents/mcp/agent-msg"
start_sidebar_team 标签
# shellcheck disable=SC2154 # button is set by start_sidebar_team in team-fixture.bash
view() { t capture-pane -pt "$button"; }
# The sidebar once two captures in a row are the same.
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
tabs() { node "$PROGRAM_DIR/tests/tabs.mjs" "$@"; }
key() { t send-keys -t "$button" -l "$1"; sleep 0.5; }
mouse() { t send-keys -t "$button" -l $'\e[<0;'"$1"M$'\e[<0;'"$1"m; }
click() { # <text> [the text of a row above it]
  local place
  wait_sidebar "$1"
  place="$(steady | node "$PROGRAM_DIR/tests/evolve-test.mjs" click "$@")" || fail "cannot locate $1${2:+ below $2}: $(view)"
  mouse "$place"
}
active_tab() { steady | tabs active || true; }
is_tab() { # <icon> <what>: the current tab, within 5 seconds
  local i
  for ((i = 0; i < 25; i++)); do [[ "$(active_tab)" != "$1" ]] || return 0; sleep 0.2; done
  fail "$2: the tab is $(active_tab), not $1: $(view)"
}
bar_row() { steady | tabs bar || fail "no tab bar: $(view)"; }
row_of() { steady | grep -nF -- "$1" | head -n 1 | cut -d: -f1; } # the first row with a text
# The rows below the tab bar.
below_bar() { steady | sed -n "$(( $(bar_row) + 1 )),\$p"; }
# The rows of the tree below the bar, without "^ N above" and "v N more".
tree_rows() { below_bar | grep -vE '^ *(\^ [0-9]+ above|v [0-9]+ more) *$' || true; }
restart() { # the sidebar again, as after an update
  msg sidebar work:0 >/dev/null
  msg sidebar work:0 >/dev/null
  button="$(sidebar)"
  wait_sidebar '▌Agent'
}
row_with() { steady | grep -F -- "$1" | head -n 1; }
gone() { # <text>: within 10 seconds
  local i
  for ((i = 0; i < 50; i++)); do [[ "$(view)" == *"$1"* ]] || return 0; sleep 0.2; done
  fail "$1 stays: $(view)"
}
aligned() { # <what>
  local problems
  problems="$(steady | node "$PROGRAM_DIR/tests/screen.mjs" "$(t display-message -pt "$button" '#{pane_width}')" "$1")" ||
    fail "$1 is misaligned: $problems"$'\n'"$(view)"
}

# 1. With no tab saved, 👥 Agents opens, and the tab bar stands above the tree.
is_tab 👥 "the default tab"
wait_sidebar '▌Agent'
[[ "$(bar_row)" -lt "$(row_of '▌Agent')" ]] || fail "the tab bar is not above the tree: $(view)"
# Wide, the current tab has its name; at 36 columns only its icon, as the bar narrows (§12).
t resize-pane -t "$button" -x 60
for _ in $(seq 25); do [[ "$(steady | sed -n "$(bar_row)p")" == *'👥 Agents'* ]] && break; sleep 0.2; done
[[ "$(steady | sed -n "$(bar_row)p")" == *'👥 Agents'* ]] || fail "the current tab has no name at 60 columns: $(view)"
t resize-pane -t "$button" -x 36
[[ "$(below_bar)" == *'▌Machines'* ]] || fail "no machines in 👥: $(view)"
aligned "👥 Agents"

# 2. Keys 1–5 in this order, and Tab and Shift-Tab around all five.
key 2; is_tab 🌱 "key 2"
key 3; is_tab 📜 "key 3"
key 4; is_tab ❓ "key 4"
key 5; is_tab 🔁 "key 5"
key 1; is_tab 👥 "key 1"
key $'\t'; is_tab 🌱 "Tab from 👥"
key $'\t'; is_tab 📜 "Tab from 🌱"
key $'\t'; is_tab ❓ "Tab from 📜"
key $'\t'; is_tab 🔁 "Tab from ❓"
key $'\t'; is_tab 👥 "Tab from 🔁"
key $'\e[Z'; is_tab 🔁 "Shift-Tab from 👥"
key 1; is_tab 👥 "key 1 again"
# The tab is saved as agents.
for _ in $(seq 25); do grep -q '"tab":"agents"' "$AGENT_MSG_STATE_DIR/sidebar.json" 2>/dev/null && break; sleep 0.2; done
expect "the saved tab" "$(cat "$AGENT_MSG_STATE_DIR/sidebar.json" 2>&1)" '"tab":"agents"'

# 3. Settings opens from 👥.
click '🔧 Settings' '▌Agent'
wait_sidebar 'Msg limit'
click '🔙 Back'
is_tab 👥 "back from the settings"

# 4. Another tab shows no tree, and its content fills the height below the bar.
for i in $(seq 30); do msg tell --from %0 "标签:开发" "第 $i 条消息，用来占满侧边栏的高度" >/dev/null; done
key 3
is_tab 📜 "key 3 with messages"
wait_sidebar 'more'
page="$(steady)"
for text in '▌Agent' '▌Machines' '🔧 Settings' ':标签'; do
  [[ "$page" != *"$text"* ]] || fail "the tree in 📜 ($text): $page"
done
height="$(t display-message -pt "$button" '#{pane_height}')"
last="$(steady | grep -n '[^[:space:]]' | tail -n 1 | cut -d: -f1)"
((last >= height - 1)) || fail "the messages end at row $last of $height: $page"
[[ "$(steady | sed -n "${last}p")" == *more* ]] || fail "no 'v N more' at the bottom: $page"
aligned "📜 Msgs filling the height"
# A restart keeps the tab.
msg sidebar work:0 >/dev/null
msg sidebar work:0 >/dev/null
button="$(sidebar)"
wait_sidebar 'Recent'
is_tab 📜 "after a restart"
key 1
is_tab 👥 "key 1 after the restart"

# 5. ↓ in 👥 scrolls by one row when the tree does not fit; ↑ goes back.
t resize-window -t work:0 -y 14
for _ in $(seq 25); do [[ "$(steady)" != *more* ]] || break; sleep 0.2; done
before="$(below_bar)"
[[ "$before" == *more* ]] || fail "the tree fits in 14 rows: $(view)"
[[ "$before" != *above* ]] || fail "^ N above at the top: $(view)"
first="$(tree_rows)"
key $'\e[B'
[[ "$(tree_rows | sed -n 1p)" == "$(sed -n 2p <<<"$first")" ]] || fail "↓ did not scroll by one row:"$'\n'"$before"$'\n---\n'"$(below_bar)"
wait_sidebar 'above'
key $'\e[A'
[[ "$(below_bar)" == "$before" ]] || fail "↑ did not come back:"$'\n'"$before"$'\n---\n'"$(below_bar)"
# A click on v N more goes down a screen, one on ^ N above back up.
click 'more' '▌Agent'
wait_sidebar 'above'
[[ "$(tree_rows)" != *'▌Agent'* ]] || fail "v N more did not scroll a screen: $(view)"
click 'above'
for _ in $(seq 25); do [[ "$(below_bar)" == "$before" ]] && break; sleep 0.2; done
[[ "$(below_bar)" == "$before" ]] || fail "^ N above did not come back:"$'\n'"$before"$'\n---\n'"$(below_bar)"
t resize-window -t work:0 -A
for _ in $(seq 25); do [[ "$(steady)" == *more* ]] || break; sleep 0.2; done
[[ "$(below_bar)" != *more* && "$(below_bar)" != *above* ]] || fail "^ or v with room for the tree: $(view)"

# 6. A team folds with ▾ on its title row, and opens with ▸; it stays folded after a restart.
wait_sidebar '🟢 架构'
[[ "$(row_with ':标签')" == *'▾'* ]] || fail "no ▾ on the row of an open team: $(row_with ':标签')"
click '▾' ':标签'
gone '🟢 架构'
[[ "$(row_with ':标签')" == *'▸'* ]] || fail "no ▸ on a folded team: $(view)"
[[ "$(row_with ':标签')" == *Pause* ]] || fail "a folded team lost its Pause: $(row_with ':标签')"
for _ in $(seq 25); do grep -q '"collapsed"' "$AGENT_MSG_STATE_DIR/sidebar.json" 2>/dev/null && break; sleep 0.2; done
expect "the folded team is saved" "$(cat "$AGENT_MSG_STATE_DIR/sidebar.json" 2>&1)" '标签'
restart
[[ "$(row_with ':标签')" == *'▸'* && "$(view)" != *'🟢 架构'* ]] || fail "the team opened by a restart: $(view)"
# 7. A member that waits for the user is counted on the row of its folded team.
t send-keys -t "$(member 架构)" dialog Enter
for _ in $(seq 75); do [[ "$(row_with ':标签')" == *'🔔1'* ]] && break; sleep 0.2; done
[[ "$(row_with ':标签')" == *'🔔1'* ]] || fail "no 🔔1 on a folded team with a waiting member: $(view)"
aligned "a folded team with a waiting member"
t send-keys -t "$(member 架构)" 2
for _ in $(seq 75); do [[ "$(row_with ':标签')" != *'🔔'* ]] && break; sleep 0.2; done
[[ "$(row_with ':标签')" != *'🔔'* ]] || fail "🔔 stays after the dialog closed: $(row_with ':标签')"
click '▸' ':标签'
wait_sidebar '🟢 架构'
# 8. A session folds too: its windows and agents go, and its row counts its agents (4 here).
agents="$(steady | grep -oE '▌Agent [0-9]+' | grep -oE '[0-9]+')"
click '▾' '🚀 work'
gone '📍 0:claude'
gone ':标签'
[[ "$(row_with '🚀 work')" == *'▸'* ]] || fail "no ▸ on a folded session: $(view)"
[[ "$(row_with '🚀 work')" =~ (^|[^0-9])${agents}([^0-9]|$) ]] || fail "no count of $agents agents on a folded session: $(row_with '🚀 work')"
aligned "a folded session"
restart
[[ "$(row_with '🚀 work')" == *'▸'* && "$(view)" != *'📍 0:claude'* ]] || fail "the session opened by a restart: $(view)"
click '▸' '🚀 work'
wait_sidebar '📍 0:claude'

# 9. At 26 columns the bar fits, in 👥 and in 📜.
t resize-pane -t "$button" -x 26
is_tab 👥 "at 26 columns"
aligned "👥 at 26 columns"
key 3
is_tab 📜 "📜 at 26 columns"
aligned "📜 at 26 columns"
echo "agent-msg agents-tab tests passed"
