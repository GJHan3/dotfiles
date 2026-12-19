#!/usr/bin/env bash
# Tests that the list of questions waiting for an answer keeps no stale ones: those of a deleted
# team, of closed panes, and those replaced by a reply to a newer question; and that the user can
# clear it, also in the sidebar. In a private tmux with fake agents. test.sh runs it; it also runs
# on its own.
set -euo pipefail

PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/agent-waiting.XXXXXX)" # short, because socket paths are limited
unset CLAUDE_CONFIG_DIR
unset TMUX TMUX_PANE
[[ "$(uname)" == Darwin ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8
# A round of checks every 2 seconds, and the user is reminded of a question after 3.
export HOME="${TEST_DIR}/home" TMUX_TMPDIR="$TEST_DIR" AGENT_MSG_STATE_DIR="${TEST_DIR}/state" XDG_CONFIG_HOME="${TEST_DIR}/config" \
  AGENT_MSG_SELF_CHECK=0 AGENT_MSG_CHECK=2 AGENT_MSG_REMIND=3 AGENT_MSG_EXPIRE=600
mkdir -p "$HOME" "${TEST_DIR}/bin"
cleanup() {
  tmux kill-server 2>/dev/null || true
  node "${PROGRAM_DIR}/daemon.mjs" stop >/dev/null 2>&1 || true
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT
fail() {
  echo "waiting test failed: $*" >&2
  [[ -z "${GITHUB_ACTIONS:-}" ]] || printf '::error title=agent-msg waiting test::%s\n' "${*//$'\n'/%0A}"
  exit 1
}
expect() { [[ "$2" == *"$3"* ]] || fail "$1: expected '$3', got: $2"; }

NODE="$(node -p process.execPath)"
NODE_LIB="$(dirname "$(dirname "$NODE")")/lib" # Homebrew's node needs its library
for agent in claude codex; do cp "$NODE" "${TEST_DIR}/bin/${agent}"; done
fake() { printf 'DYLD_LIBRARY_PATH=%q exec %q %q' "$NODE_LIB" "${TEST_DIR}/bin/$1" "${PROGRAM_DIR}/tests/fake-agent.mjs"; }
tmux -f /dev/null new-session -d -s work -x 200 -y 50 'exec sleep 100000'
user="$(tmux display-message -p -t work: '#{pane_id}')" # a shell of the user
agent() { # <type> [window]: a fake agent, in a window of its own unless one is given; prints its pane
  if [[ -n "${2:-}" ]]; then tmux split-window -d -P -F '#{pane_id}' -t "$2" "$(fake "$1")"; else tmux new-window -d -P -F '#{pane_id}' -t work: "$(fake "$1")"; fi
}
screen() { tmux capture-pane -p -J -S - -t "$1"; }
wait_for() { # <pane> <text>
  local i
  for ((i = 0; i < 75; i++)); do
    [[ "$(screen "$1")" != *"$2"* ]] || return 0
    sleep 0.2
  done
  fail "'$2' did not appear on $1: $(screen "$1" | tail -n 10)"
}
msg() { "${PROGRAM_DIR}/agent-msg.sh" "$@" 2>&1 || true; }
from_pane() { # <pane> <command>...: as typed in that pane
  local pane=$1
  shift
  TMUX="$(tmux display-message -p '#{socket_path},#{pid},0')" TMUX_PANE="$pane" "${PROGRAM_DIR}/agent-msg.sh" "$@" 2>&1 || true
}
number() { sed -n 's/^.*#\([0-9][0-9]*\).*$/\1/p' <<<"$1" | head -n 1; } # of "Question #7 sent ..."
ask() { number "$(msg ask --from "$1" "$2" "$3")"; } # <from> <to> <text>: prints the number
# What the daemon keeps: a field of a question, the open questions, and the messages not yet typed.
question() { # <number> <field>
  ID="$1" FIELD="$2" node -e '
    const { questions = [] } = JSON.parse(require("fs").readFileSync(process.env.AGENT_MSG_STATE_DIR + "/queue.json", "utf8"));
    const found = questions.find(({ id }) => String(id) === process.env.ID);
    console.log(found ? String(found[process.env.FIELD] ?? "") : "gone");'
}
open_questions() { # the numbers in the list, as the sidebar and the status show it
  node -e '
    const { questions = [] } = JSON.parse(require("fs").readFileSync(process.env.AGENT_MSG_STATE_DIR + "/queue.json", "utf8"));
    console.log(questions.filter((q) => q.delivered && !q.answered && !q.superseded && !q.cleared).map(({ id }) => id).sort((a, b) => a - b).join(" "));'
}
queued() { # the numbers of the messages not yet typed
  node -e '
    const { jobs = [] } = JSON.parse(require("fs").readFileSync(process.env.AGENT_MSG_STATE_DIR + "/queue.json", "utf8"));
    console.log(jobs.map(({ id }) => id).sort((a, b) => a - b).join(" "));'
}
has() { [[ " $1 " == *" $2 "* ]]; }
wait_set() { # <number> <field>: holds a time, within 15 seconds
  local i
  for ((i = 0; i < 75; i++)); do
    [[ ! "$(question "$1" "$2")" =~ ^[0-9]+$ ]] || return 0
    sleep 0.2
  done
  fail "question #$1: $2 is not set: '$(question "$1" "$2")'"
}
wait_delivered() { wait_set "$1" delivered; } # <number>: the question reached its pane
wait_gone() { # <number> <what>: the question is no longer kept, within 15 seconds
  local i
  for ((i = 0; i < 75; i++)); do
    [[ "$(question "$1" id)" != gone ]] || return 0
    sleep 0.2
  done
  fail "question #$1 is still kept after $2"
}
wait_not_queued() { # <number> <what>
  local i
  for ((i = 0; i < 75; i++)); do
    has "$(queued)" "$1" || return 0
    sleep 0.2
  done
  fail "message #$1 is still queued after $2: $(queued)"
}
busy() { # <pane>: a dialog is open, so messages to it wait
  tmux send-keys -t "$1" -l dialog && tmux send-keys -t "$1" Enter
  wait_for "$1" 'Run this?'
}
tell() { number "$(msg tell --from "$1" "$2" "$3")"; }

# 0. Which entries are for nothing (waiting.mjs): dropGone(state, tmux, agentPanes, allPanes, now)
# keeps those whose kept= is 1. %1 and %2 run agents; %3 is a pane without one, such as a shell of
# the user or an agent that is still starting; %9 is gone.
kept="$(MODULE="${PROGRAM_DIR}/waiting.mjs" node --input-type=module -e '
  const { dropGone, STARTING_MS } = await import(process.env.MODULE);
  const now = 10 * STARTING_MS, here = "socket,1,0", soon = now - 1000, long = now - STARTING_MS - 1000;
  const entries = [
    { name: "between agents", sender: "%1", target: "%2", kept: 1 },
    { name: "from a shell of the user", sender: "%3", target: "%2", kept: 1 },
    { name: "from outside tmux", sender: "", target: "%2", kept: 1 },
    { name: "to a pane that is gone", sender: "%1", target: "%9", kept: 0 },
    { name: "from a pane that is gone", sender: "%9", target: "%2", kept: 0 },
    { name: "to a pane whose agent is starting", sender: "%1", target: "%3", kept: 1 },
    { name: "to a pane without an agent for long", sender: "%1", target: "%3", created: long, kept: 0 },
    { name: "being typed", sender: "%1", target: "%9", delivering: true, kept: 1 },
    { name: "over SSH", sender: "%1", target: "%9", tmux: "ssh", kept: 1 },
    { name: "to another machine", sender: "%1", target: "%9", host: "far", kept: 1 },
    { name: "from another machine", sender: "%9", target: "%2", remote: "far", kept: 1 },
    { name: "of another tmux", sender: "%1", target: "%9", tmux: "other,2,0", kept: 1 },
  ].map((entry, id) => ({ id, tmux: here, created: soon, ...entry }));
  const state = { jobs: entries.map((entry) => ({ ...entry })), questions: entries.map((entry) => ({ ...entry })) };
  const changed = dropGone(state, here, ["%1", "%2"], ["%1", "%2", "%3"], now);
  const left = (list) => new Set(list.map(({ id }) => id));
  const [jobs, questions] = [left(state.jobs), left(state.questions)];
  const wrong = entries.filter(({ id, kept }) => jobs.has(id) !== Boolean(kept) || questions.has(id) !== Boolean(kept)).map(({ name, kept }) => `${name} (${kept ? "dropped" : "kept"})`);
  console.log(wrong.length ? wrong.join("; ") : changed ? "ok" : "nothing changed");
  const again = dropGone(state, here, ["%1", "%2"], ["%1", "%2", "%3"], now);
  if (again) console.log("changed again");' 2>&1)"
[[ "$kept" == ok ]] || fail "dropGone: $kept"

# 1. Deleting a team that can be restored drops its questions and messages.
leader="$(agent claude)"
first="$(agent codex)"
second="$(agent codex)"
for pane in "$leader" "$first" "$second"; do wait_for "$pane" '›'; done
for pane in "$first" "$second"; do
  tmux set-option -p -t "$pane" @agent_lead "$leader" \; set-option -p -t "$pane" @team_name 清理组 \; set-option -p -t "$pane" @pane_name "成员${pane#%}"
done
to_member="$(ask "$leader" "$first" 问成员)"
from_member="$(ask "$first" "$leader" 问领导)"
busy "$second"
waiting="$(tell "$leader" "$second" 排队的通知)"
for id in "$to_member" "$from_member"; do wait_delivered "$id"; done
has "$(queued)" "$waiting" || fail "the message to a busy member is not queued: $(queued)"
msg save-teams >/dev/null
team_id="$(node -p 'JSON.parse(require("fs").readFileSync(process.env.AGENT_MSG_STATE_DIR + "/teams.json", "utf8")).find(({ team }) => team === "清理组").id')"
button="$(tmux new-window -d -P -F '#{pane_id}' -t work: 'exec cat')" # stands in for the sidebar
tmux set-option -p -t "$button" @agent_msg_sidebar 1
msg team --from "$button" forget "$team_id" >/dev/null
for id in "$to_member" "$from_member"; do wait_gone "$id" "the team was deleted"; done
wait_not_queued "$waiting" "the team was deleted"
for pane in "$leader" "$first" "$second"; do tmux kill-pane -t "$pane"; done

# 2. A closed window or pane takes its questions and messages along, in the next round; questions
# between panes that are still there stay. (From the shell of a user, ask sends a plain message,
# not a question: see 0 for such a sender.)
asker="$(agent codex)"
answerer="$(agent claude)"
far="$(agent claude)"
quiet="$(agent claude)"
closed="$(agent codex)"
for pane in "$asker" "$answerer" "$far" "$quiet" "$closed"; do wait_for "$pane" '›'; done
stays="$(ask "$asker" "$answerer" 留下的问题)"
to_window="$(ask "$asker" "$far" 窗口会关)"
from_closed="$(ask "$closed" "$answerer" 提问的面板会关)"
busy "$quiet"
to_pane="$(tell "$asker" "$quiet" 面板会关)"
for id in "$stays" "$to_window" "$from_closed"; do wait_delivered "$id"; done
has "$(queued)" "$to_pane" || fail "the message to a busy pane is not queued: $(queued)"
tmux kill-window -t "$(tmux display-message -p -t "$far" '#{window_id}')"
tmux kill-pane -t "$quiet"
tmux kill-pane -t "$closed"
wait_gone "$to_window" "its window was closed"
wait_gone "$from_closed" "the pane that asked was closed"
wait_not_queued "$to_pane" "its pane was closed"
sleep 4 # two more rounds
has "$(open_questions)" "$stays" || fail "question #$stays between panes that are there was dropped: $(open_questions)"
# The reminder still works for those: the user is reminded once.
wait_set "$stays" reminded

# 3. A reply to a newer question replaces the older one: it is no longer open nor reminded, but it
# can still be answered.
older="$(ask "$asker" "$answerer" 旧的问题)"
newer="$(ask "$asker" "$answerer" 新的问题)"
for id in "$older" "$newer"; do wait_delivered "$id"; done
expect "a reply" "$(msg reply --from "$answerer" "$newer" 回答新的)" 'Reply #'
wait_set "$newer" answered
[[ "$(question "$older" superseded)" =~ ^[0-9]+$ ]] || fail "the older question is not replaced: $(question "$older" superseded)"
! has "$(open_questions)" "$older" || fail "a replaced question is open: $(open_questions)"
[[ "$(msg status)" != *"#${older} "* ]] || fail "status shows a replaced question: $(msg status)"
# It may have been reminded before it was replaced, on a slow machine (REMIND is 3 seconds), but
# never after: an earlier reminder stays as it was.
superseded="$(question "$older" superseded)"
reminded="$(question "$older" reminded)"
sleep 5 # longer than the time of a reminder
[[ "$(question "$older" reminded)" == "$reminded" ]] || fail "a replaced question was reminded: $(question "$older" reminded), replaced at $superseded"
[[ -z "$reminded" || "$reminded" -le "$superseded" ]] || fail "a replaced question was reminded at $reminded, after it was replaced at $superseded"
later="$(msg reply --from "$answerer" "$older" 也回答旧的)"
expect "an answer to the replaced question" "$later" 'Reply #'
wait_for "$asker" 也回答旧的
[[ "$(question "$older" answered)" =~ ^[0-9]+$ ]] || fail "the answer to a replaced question is not kept: $(question "$older" answered)"

# 4. Only the user clears the list; messages not yet typed stay.
again="$(ask "$asker" "$answerer" 再问一次)"
wait_delivered "$again"
second_quiet="$(agent claude)"
wait_for "$second_quiet" '›'
busy "$second_quiet"
kept="$(tell "$asker" "$second_quiet" 留着的通知)"
expect "an agent clears the list" "$(from_pane "$asker" clear-waiting)" 'only the user'
has "$(open_questions)" "$again" || fail "an agent cleared the list"
from_pane "$user" clear-waiting >/dev/null
[[ -z "$(open_questions)" ]] || fail "questions are left after clearing: $(open_questions)"
expect "after clearing" "$(msg status)" '0 question(s) waiting'
has "$(queued)" "$kept" || fail "clearing dropped a message not yet typed: $(queued)"

# 5. In the sidebar: a button on the line of the waiting questions, which asks before it clears.
last="$(ask "$asker" "$answerer" 侧边栏里清)"
wait_delivered "$last"
msg sidebar "$(tmux display-message -p -t "$asker" '#{window_id}')" >/dev/null
sidebar="$(tmux list-panes -a -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1 == 1 && $2 != "'"$button"'" { print $2; exit }')"
[[ -n "$sidebar" ]] || fail "the sidebar did not open"
click() { # <text>: press and release on its first character
  local row column
  row="$(tmux capture-pane -p -t "$sidebar" | grep -nF -- "$1" | head -n 1 | cut -d: -f1)"
  [[ -n "$row" ]] || fail "no '$1' in the sidebar: $(tmux capture-pane -p -t "$sidebar")"
  column="$(tmux capture-pane -p -t "$sidebar" | sed -n "${row}p" | TEXT="$1" node -e '
    const line = require("fs").readFileSync(0, "utf8");
    const before = line.slice(0, line.indexOf(process.env.TEXT));
    console.log([...before].reduce((sum, char) => sum + (/[\u2e80-\uffef]|\p{Emoji_Presentation}/u.test(char) ? 2 : 1), 0) + 2);')"
  tmux send-keys -t "$sidebar" -l $'\e[<0;'"${column};${row}M"
  tmux send-keys -t "$sidebar" -l $'\e[<0;'"${column};${row}m"
  sleep 0.5
}
# The waiting messages are a tab: 📜, ❓, 🔁 and 🌱 in one row, the current one after ▌ (or [).
steady() { # the sidebar once two captures in a row are the same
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
active_tab() { steady | node "${PROGRAM_DIR}/tests/tabs.mjs" active || true; }
for ((i = 0; i < 5; i++)); do
  # A sidebar that has just opened may still be blank, and steady: wait for the tab bar.
  end=$((SECONDS + 15))
  until steady | node "${PROGRAM_DIR}/tests/tabs.mjs" bar >/dev/null || ((SECONDS >= end)); do sleep 0.2; done
  [[ "$(active_tab)" != ❓ ]] || break
  place="$(steady | node "${PROGRAM_DIR}/tests/tabs.mjs" place ❓)" || fail "no tabs: $(tmux capture-pane -p -t "$sidebar")"
  tmux send-keys -t "$sidebar" -l $'\e[<0;'"${place}M"$'\e[<0;'"${place}m"
  for ((j = 0; j < 25; j++)); do [[ "$(active_tab)" != ❓ ]] || break 2; sleep 0.2; done
done
[[ "$(active_tab)" == ❓ ]] || fail "the tab of waiting messages did not open: $(tmux capture-pane -p -t "$sidebar")"
wait_for "$sidebar" '! Clear'
[[ "$(steady | grep -F '! Clear')" == *' Waiting'* ]] || fail "the button is not on the tool row of the tab: $(tmux capture-pane -p -t "$sidebar")"
click '! Clear'
wait_for "$sidebar" '! Clear?'
has "$(open_questions)" "$last" || fail "one click cleared the list"
click '! Clear?'
for ((i = 0; i < 50; i++)); do [[ -n "$(open_questions)" ]] && sleep 0.2 || break; done
[[ -z "$(open_questions)" ]] || fail "two clicks did not clear the list: $(open_questions)"
for ((i = 0; i < 25; i++)); do [[ "$(tmux capture-pane -p -t "$sidebar")" == *'! Clear'* ]] && sleep 0.2 || break; done
[[ "$(tmux capture-pane -p -t "$sidebar")" != *'! Clear'* ]] || fail "the button stays without questions"
echo "agent-msg waiting tests passed"
