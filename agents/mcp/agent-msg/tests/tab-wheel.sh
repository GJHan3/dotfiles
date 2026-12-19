#!/usr/bin/env bash
# The wheel in every tab of the sidebar (leader #1730, #1733), in a private tmux and state
# directory: 👥, 🌱 Pending, Active and Retros, 📜, ❓ and 🔁 each get more than a screen. In each,
# the wheel down shows what was below, the wheel up comes back to the same screen, and the content
# that does not fit says so: "v N more" on the last row, "^ N above" on top once scrolled down.
# When everything fits, neither shows. A card taller than the tab is not folded: the wheel goes
# down its rows (leader #1741).
set -euo pipefail
source "$(dirname "$0")/team-fixture.bash"
# From a copy, so that a change to the program in this checkout restarts no sidebar of this test.
# The experts stay next to it, where experts.mjs looks for them.
mkdir -p "$TEST_DIR/agents/mcp"
cp -R "$PROGRAM_DIR/../../experts" "$TEST_DIR/agents/experts"
cp -R "$PROGRAM_DIR" "$TEST_DIR/agents/mcp/agent-msg"
PROGRAM_DIR="$TEST_DIR/agents/mcp/agent-msg"
start_sidebar_team 滚轮
team="$(t display-message -pt "$(member 架构)" '#{@team_id}')"
# shellcheck disable=SC2154 # button is set by start_sidebar_team in team-fixture.bash
view() { t capture-pane -pt "$button"; }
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
mouse() { t send-keys -t "$button" -l $'\e[<0;'"$1"M$'\e[<0;'"$1"m; }
# The wheel, as an SGR (1006) mouse event over the middle of the content: 65 is down, 64 up.
wheel() { # <down|up> [times]
  local code=65 y i
  [[ "$1" == down ]] || code=64
  y=$(( $(t display-message -pt "$button" '#{pane_height}') - 4 ))
  for ((i = 0; i < ${2:-1}; i++)); do
    t send-keys -t "$button" -l $'\e[<'"${code};10;${y}M"
    sleep 0.3
  done
}
open() { # <tab icon> [sub-tab icon]
  local place i
  for ((i = 0; i < 25; i++)); do
    [[ "$(steady | tabs active)" != "$1" ]] || break
    place="$(steady | tabs place "$1")" || fail "no tab $1: $(view)"
    mouse "$place"
    sleep 0.2
  done
  [[ "$(steady | tabs active)" == "$1" ]] || fail "$1 did not open: $(view)"
  [[ -n "${2:-}" ]] || return 0
  for ((i = 0; i < 25; i++)); do
    [[ "$(steady | tabs sub)" != "$2" ]] || return 0
    place="$(steady | tabs subplace "$2")" || fail "no sub-tab $2: $(view)"
    mouse "$place"
    sleep 0.2
  done
  fail "the sub-tab $2 did not open: $(view)"
}
markers='\^ [0-9]+ above|v [0-9]+ more'
last_row() { steady | grep -v '^ *$' | tail -n 1; }
# The screen without the ages of messages, which change on their own ("now", "1m").
screen() { steady | sed -E 's/ +(now|[0-9]+[mh]) *$//; s/ +$//'; }
# What is shown, without what says what is not.
content() { screen | sed -E "s/$markers//"; }
closed() { # <count>: closed teams for 🔁
  AGENT_MSG_DIR="$PROGRAM_DIR" COUNT="$1" node --input-type=module -e '
    const { withArchiveLock, loadArchive, writeArchive } = await import(`${process.env.AGENT_MSG_DIR}/archive.mjs`);
    const member = (name) => ({ name, type: "claude", role: "做事", conversation: "" });
    await withArchiveLock(() => writeArchive([...loadArchive().filter(({ id }) => !id.startsWith("closed-")), ...Array.from({ length: Number(process.env.COUNT) }, (_, n) => ({
      id: `closed-${n}`, team: `旧团队${n}`, members: [member("架构"), member("开发")], saved: Date.now() - n * 60000, paused: true,
    }))]));
  '
}
pages=("👥" "🌱 🔔" "🌱 🟢" "🌱 🔍" "📜" "❓" "🔁")

t select-window -t work:0
# A little in every tab, which fits: no "^ N above" or "v N more" in any of them.
node "$PROGRAM_DIR/tests/evolve-test.mjs" seed "$team" 滚轮
msg tell --from "$(member 架构)" 开发 "通知 0" >/dev/null
msg ask --from "$(member 开发)" 测试 "问题 0" >/dev/null
closed 2
for page in "${pages[@]}"; do
  # shellcheck disable=SC2086 # the page is a tab and maybe a sub-tab
  open $page
  for _ in $(seq 25); do ! steady | grep -qE "$markers" && break; sleep 0.2; done
  ! steady | grep -qE "$markers" || fail "$page: '^' or 'v' with room for everything: $(view)"
done

# More than a screen in every tab: rules, skills and retros for 🌱, messages for 📜, questions
# that wait for 📜 and ❓, closed teams for 🔁; the team itself and its window fill 👥.
node "$PROGRAM_DIR/tests/evolve-test.mjs" many "$team" 滚轮
for n in $(seq 1 12); do msg tell --from "$(member 架构)" 开发 "通知 $n" >/dev/null; done
for n in $(seq 1 12); do msg ask --from "$(member 开发)" 测试 "问题 $n" >/dev/null; done
msg reset >/dev/null
closed 20

t select-window -t work:0
t resize-pane -t "$button" -x 36
t resize-window -t work:0 -y 12 # less than any of the lists, and than a card of a rule
for page in "${pages[@]}"; do
  # shellcheck disable=SC2086
  open $page
  for _ in $(seq 25); do [[ "$(last_row)" =~ v\ [0-9]+\ more ]] && break; sleep 0.2; done
  top="$(screen)"
  [[ "$(last_row)" =~ v\ [0-9]+\ more ]] || fail "$page: no 'v N more' on the last row, or it fits on one screen:"$'\n'"$top"
  ! grep -qE "\^ [0-9]+ above" <<<"$top" || fail "$page: '^ N above' at the top before scrolling:"$'\n'"$top"
  shown="$(content)"
  wheel down 2
  after="$(steady)"
  grep -qE "\^ [0-9]+ above" <<<"$after" || fail "$page: no '^ N above' after the wheel down:"$'\n'"$top"$'\n---\n'"$after"
  new="$(comm -13 <(sort -u <<<"$shown") <(content | sort -u) | grep -v '^ *$' || true)"
  [[ -n "$new" ]] || fail "$page: the wheel down showed nothing that was below:"$'\n'"$top"$'\n---\n'"$after"
  wheel up 20
  [[ "$(screen)" == "$top" ]] || fail "$page: the wheel up did not come back:"$'\n'"$top"$'\n---\n'"$(view)"
done

# A card taller than the tab: the wheel goes down its rows, and what did not fit comes up, such
# as the end of the rules with the same target in the first proposal ("same target as R30 … R53").
open 🌱 🔔
[[ "$(steady)" == *R10* && "$(steady)" != *R53* ]] || fail "the first card fits in the tab: $(view)"
for ((i = 0; i < 20; i++)); do [[ "$(steady)" != *R53* ]] || break; wheel down; done
[[ "$(steady)" == *R53* ]] || fail "the rows of a tall card never came on the screen: $(view)"
t resize-window -t work:0 -A
echo "agent-msg tab-wheel tests passed"
