#!/usr/bin/env bash
# Tests what agent-msg does when a member stops at a confirmation box (prompts.mjs): it tells the
# leader once, a leader may answer some of them when the user allows it, and Codex experts get the
# trust of hooks that the user trusted already (experts.mjs). In a private tmux, with the boxes of
# tests/fake-agent.mjs. test.sh runs it; it also runs on its own.
set -euo pipefail

PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$(dirname "${BASH_SOURCE[0]}")/test-lock.bash"
test_lock
TEST_DIR="$(mktemp -d /tmp/agent-prompts.XXXXXX)" # short, because socket paths are limited
unset TMUX TMUX_PANE
[[ "$(uname)" == Darwin ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8
export HOME="${TEST_DIR}/home" TMUX_TMPDIR="$TEST_DIR" AGENT_MSG_STATE_DIR="${TEST_DIR}/state" XDG_CONFIG_HOME="${TEST_DIR}/config" CODEX_HOME="${TEST_DIR}/codex" AGENT_MSG_SELF_CHECK=0
mkdir -p "$HOME" "$CODEX_HOME" "${TEST_DIR}/bin"
cleanup() {
  tmux kill-server 2>/dev/null || true
  node "${PROGRAM_DIR}/daemon.mjs" stop >/dev/null 2>&1 || true
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT
fail() {
  echo "prompts test failed: $*" >&2
  [[ -z "${GITHUB_ACTIONS:-}" ]] || printf '::error title=agent-msg prompts test::%s\n' "${*//$'\n'/%0A}"
  exit 1
}
expect() { [[ "$2" == *"$3"* ]] || fail "$1: expected '$3', got: $2"; }

# Codex trusts a hook by a hash of its content, kept in config.toml under a key with the path of
# hooks.json (see #293): sha256 of compact JSON with sorted keys, of the event in snake case, the
# matcher if any, and the handler with timeout 600 and async false unless it sets them.
hook_hash() { # <hooks.json> <Event> <group> <handler>
  python3 - "$@" <<'EOF'
import hashlib, json, re, sys
path, event, group, handler = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
entry = json.load(open(path))["hooks"][event][group]
hook = {"timeout": 600, "async": False, **entry["hooks"][handler]}
data = {"event_name": re.sub(r"(?<!^)(?=[A-Z])", "_", event).lower(), "hooks": [hook]}
if "matcher" in entry: data["matcher"] = entry["matcher"]
print("sha256:" + hashlib.sha256(json.dumps(data, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()).hexdigest())
EOF
}
# The same as Codex for a hook of a real installation (checked against Codex 0.177.4).
printf '{"hooks":{"SessionStart":[{"hooks":[{"command":"x codex-hook","type":"command"}]}]}}' >"${TEST_DIR}/sample.json"
expect "the hash of Codex" "$(hook_hash "${TEST_DIR}/sample.json" SessionStart 0 0)" "sha256:$(printf '%s' '{"event_name":"session_start","hooks":[{"async":false,"command":"x codex-hook","timeout":600,"type":"command"}]}' | python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())')"

# 0. A box is found on the screens of real agents with a menu, also one without numbers, and on
# no other: the input box of Claude starts with ❯, too. findPrompt(screen) is something or nothing.
for sample in "${PROGRAM_DIR}"/tests/screens/*.txt; do
  case "${sample##*/}" in claude-dialog.* | claude-trust.* | codex-hooks.* | codex-permission.*) want=true ;; *) want=false ;; esac
  found="$(MODULE="${PROGRAM_DIR}/prompts.mjs" SAMPLE="$sample" node --input-type=module -e '
    const { findPrompt } = await import(process.env.MODULE);
    const { readFileSync } = await import("node:fs");
    const screen = readFileSync(process.env.SAMPLE, "utf8").split("\n").slice(1).join("\n");
    console.log(Boolean(findPrompt(screen)));' 2>&1 || true)"
  [[ "$found" == "$want" ]] || fail "a box on ${sample##*/}: expected ${want}, got: ${found}"
done

# 1. A Codex expert has a CODEX_HOME of its own, so the keys of its hooks differ: it gets the trust
# of a hook whose content is the same, once, and of no other; nothing else in config.toml changes.
cat >"${CODEX_HOME}/hooks.json" <<'EOF'
{"hooks":{"SessionStart":[{"hooks":[{"command":"echo start","type":"command"}]}],"Stop":[{"matcher":"x","hooks":[{"command":"echo stop","type":"command","timeout":30}]}]}}
EOF
start_hash="$(hook_hash "${CODEX_HOME}/hooks.json" SessionStart 0 0)"
cat >"${CODEX_HOME}/config.toml" <<EOF
model = "gpt-test"

[projects."/somewhere"]
trust_level = "trusted"

[hooks.state."${CODEX_HOME}/hooks.json:session_start:0:0"]
trusted_hash = "${start_hash}"

[hooks.state."${CODEX_HOME}/hooks.json:stop:0:0"]
trusted_hash = "sha256:0000000000000000000000000000000000000000000000000000000000000000"
EOF
before="$(cat "${CODEX_HOME}/config.toml")"
expert_home() { # <expert>: the CODEX_HOME that agent-msg makes for it
  MODULE="${PROGRAM_DIR}/experts.mjs" NAME="$1" node --input-type=module -e '
    const { expertOptions } = await import(process.env.MODULE);
    console.log(expertOptions(process.env.NAME, "codex").home);'
}
home="$(expert_home 代码审查)"
[[ -n "$home" && "$home" != "$CODEX_HOME" ]] || fail "the expert has no CODEX_HOME of its own: $home"
after="$(cat "${CODEX_HOME}/config.toml")"
[[ "$after" == "$before"* ]] || fail "config.toml was changed, not only added to: $after"
key="[hooks.state.\"${home}/hooks.json:session_start:0:0\"]"
[[ "$(grep -cF "$key" "${CODEX_HOME}/config.toml")" == 1 ]] || fail "the trusted hook was not added once for the expert: $after"
expect "the same hash" "$(grep -F -A1 "$key" "${CODEX_HOME}/config.toml" | tail -n 1)" "trusted_hash = \"${start_hash}\""
[[ "$after" != *"${home}/hooks.json:stop"* ]] || fail "a hook whose content changed got the trust: $after"
expert_home 代码审查 >/dev/null
[[ "$(cat "${CODEX_HOME}/config.toml")" == "$after" ]] || fail "the trust was added again: $(cat "${CODEX_HOME}/config.toml")"
# Changed since the user trusted it: another expert does not get the trust.
sed -i.bak 's/echo start/echo changed/' "${CODEX_HOME}/hooks.json"
other="$(expert_home 界面审美)"
[[ "$(cat "${CODEX_HOME}/config.toml")" != *"${other}/hooks.json"* ]] || fail "a changed hook got the trust: $(cat "${CODEX_HOME}/config.toml")"
[[ "$(cat "${CODEX_HOME}/config.toml")" == "$after" ]] || fail "config.toml changed for a changed hook"
# From here on, only the hook that the user trusted: the expert above then has all its hooks trusted.
printf '{"hooks":{"SessionStart":[{"hooks":[{"command":"echo start","type":"command"}]}]}}' >"${CODEX_HOME}/hooks.json"

# 2. Boxes of members, in a private tmux. A member is a fake agent with the options of a team.
NODE="$(node -p process.execPath)"
NODE_LIB="$(dirname "$(dirname "$NODE")")/lib" # Homebrew's node needs its library
for agent in claude codex; do cp "$NODE" "${TEST_DIR}/bin/${agent}"; done
WORKTREE="${TEST_DIR}/worktree" # the work tree of the team
mkdir -p "$WORKTREE"
fake() { printf 'DYLD_LIBRARY_PATH=%q exec %q %q' "$NODE_LIB" "${TEST_DIR}/bin/$1" "${PROGRAM_DIR}/tests/fake-agent.mjs"; }
tmux -f /dev/null new-session -d -s work -x 160 -y 50 "$(fake claude)"
leader="$(tmux display-message -p -t work: '#{pane_id}')"
user="$(tmux new-window -d -P -F '#{pane_id}' -t work: 'exec sleep 100000')" # a shell of the user
msg() { "${PROGRAM_DIR}/agent-msg.sh" "$@" 2>&1; }
member() { # <name> <environment>...: prints its pane; it is in the work tree of the team
  local name=$1 pane
  shift
  pane="$(tmux new-window -d -P -F '#{pane_id}' -t work: -c "$WORKTREE" "FAKE_KEYLOG=${TEST_DIR}/keys-${name} $* $(fake codex)")"
  tmux set-option -p -t "$pane" @agent_lead "$leader" \; set-option -p -t "$pane" @team_name 确认组 \; \
    set-option -p -t "$pane" @pane_name "$name" \; set-option -p -t "$pane" @team_worktree "$WORKTREE"
  echo "$pane"
}
screen() { tmux capture-pane -p -J -S - -t "$1"; }
shown() { tmux capture-pane -p -t "$1" | grep -v '^[[:space:]]*$' || true; } # without the empty lines below
# Wait up to 40 seconds until the leader got a text: the daemon types it in after a while.
wait_leader() {
  local i
  for ((i = 0; i < 200; i++)); do
    [[ "$(screen "$leader")" != *"$1"* ]] || return 0
    sleep 0.2
  done
  fail "$2: the leader did not get '$1': $(screen "$leader" | tail -n 20)"
}
type_in() { tmux send-keys -t "$1" -l "$2" && tmux send-keys -t "$1" Enter; }
# The record of the box on a pane in prompts.json: "<id> <notified>", or nothing.
record() {
  PANE="$1" node -e '
    let list = [];
    try { list = JSON.parse(require("fs").readFileSync(process.env.AGENT_MSG_STATE_DIR + "/prompts.json", "utf8")); } catch {}
    const found = (Array.isArray(list) ? list : Object.values(list)).find(({ pane }) => pane === process.env.PANE);
    if (found) console.log(`${found.id} ${Boolean(found.notified)}`);'
}
wait_notified() { # <pane> <what>: prints the id of its box, once the leader was told
  local i now
  for ((i = 0; i < 100; i++)); do
    now="$(record "$1")"
    [[ "$now" != *" true" ]] || { echo "${now% *}"; return 0; }
    sleep 0.2
  done
  fail "$2: the leader was not told within 20 seconds: $(record "$1"); $(shown "$1" | tail -n 8)"
}
told() { # <id>: how many messages the leader got about that box, from the history
  ID="$1" node -e '
    const seen = new Set();
    for (const line of require("fs").readFileSync(process.env.AGENT_MSG_STATE_DIR + "/history.jsonl", "utf8").split("\n")) {
      try {
        const entry = JSON.parse(line);
        if (String(entry.body).includes(process.env.ID)) seen.add(entry.id); // only the leader is told
      } catch {}
    }
    console.log(seen.size);' 2>/dev/null || echo 0
}
# The daemon looks for boxes in the tmux servers that it knows, as the sidebar tells it.
AGENT_MSG_TMUX="$(tmux display-message -p '#{socket_path},#{pid},0')" node "${PROGRAM_DIR}/daemon.mjs" hosts >/dev/null

# Which hooks a member has: those of its Codex expert (@agent_expert), else those of the CODEX_HOME
# that agent-msg sees. The second Codex below has only a hook that the user never trusted.
mkdir -p "${TEST_DIR}/new-hooks"
printf '{"hooks":{"Stop":[{"hooks":[{"command":"echo new","type":"command"}]}]}}' >"${TEST_DIR}/new-hooks/hooks.json"
touch "${TEST_DIR}/new-hooks/config.toml"
hooks="$(member 钩子 FAKE_ASKS=hooks)"
same="$(member 同钩子 FAKE_ASKS=hooks)"
tmux set-option -p -t "$same" @agent_expert 代码审查 # the expert above: its hooks are trusted
working="$(member 工作中)"
short="$(member 一下)"
again="$(member 再来 FAKE_ASKS=claude-trust FAKE_PROMPT_AGAIN=1)"
root="$(member 仓库根 FAKE_ASKS=trust-root)"
setup="$(member 设置 FAKE_ASKS=claude-setup)"
stuck="$(member 不动 FAKE_ASKS=hooks FAKE_PROMPT_STUCK=1)"
sleep 1
type_in "$working" ask-trust
type_in "$short" ask-claude-setup
sleep 2
tmux send-keys -t "$short" Escape # gone before 5 seconds

# The leader is told once, with the team, the member, the options and the number of the box.
id="$(wait_notified "$hooks" "a box at the start")"
for text in "$id" 确认组 钩子 "$hooks" 'Trust all and continue'; do wait_leader "$text" "what the leader is told"; done
trust_id="$(wait_notified "$working" "a box while it works")"
again_id="$(wait_notified "$again" "a box without numbers")"
wait_leader 'Yes, I trust this folder' "options without numbers"
sleep 10 # two more rounds
[[ "$(told "$id")" == 1 ]] || fail "the leader was told $(told "$id") times about one box"
[[ "$(told "$trust_id")" == 1 ]] || fail "the leader was told $(told "$trust_id") times about one box"
[[ -z "$(record "$short")" ]] || fail "a box that went within 5 seconds is kept: $(record "$short")"
[[ "$(screen "$leader")" != *一下* ]] || fail "the leader was told about a box that went within 5 seconds"
# The user answers it in its pane; when it comes again, the leader is told again.
tmux send-keys -t "$again" Down Enter
for ((i = 0; i < 100; i++)); do [[ "$(told "$again_id")" != 2 ]] && sleep 0.2 || break; done
[[ "$(told "$again_id")" == 2 ]] || fail "a box that came again was told $(told "$again_id") times, not 2"

# 3. Who may answer, and what. answer <from> <member> <id> <choice>: the exit status of the command.
answer() { "${PROGRAM_DIR}/agent-msg.sh" answer-prompt --from "$1" "$2" "$3" "$4" >"${TEST_DIR}/answer" 2>&1; }
answers() { wc -l <"${AGENT_MSG_STATE_DIR}/prompt-answers.jsonl" 2>/dev/null | tr -d ' ' || echo 0; }
level() { TMUX="$(tmux display-message -p '#{socket_path},#{pid},0')" TMUX_PANE="$1" "${PROGRAM_DIR}/agent-msg.sh" prompt-answers "$2" 2>&1; }
setting() { node -e 'try { console.log(JSON.parse(require("fs").readFileSync(process.env.XDG_CONFIG_HOME + "/agent-msg/team.json", "utf8")).prompts ?? "notify"); } catch { console.log("notify"); }'; }
open_box() { [[ "$(shown "$1" | tail -n 3)" != *CONFIRMED* ]] && [[ "$(shown "$1")" == *'enter '* ]]; }
expect "the default" "$(setting)" notify
! answer "$working" "$working" "$trust_id" 1 || fail "a member answered for another: $(cat "${TEST_DIR}/answer")"
! answer "$user" "$working" "$trust_id" 1 || fail "another pane than the leader answered: $(cat "${TEST_DIR}/answer")"
! answer "$leader" "$working" "$trust_id" 1 || fail "the leader answered although only the user may: $(cat "${TEST_DIR}/answer")"
open_box "$working" || fail "a refused answer closed the box: $(shown "$working" | tail -n 5)"
# Only the user sets it, in a terminal: not from the pane of an agent.
expect "an agent sets the level" "$(level "$leader" all)" 'only the user'
expect "unchanged" "$(setting)" notify
level "$user" low >/dev/null
expect "the user sets the level" "$(setting)" low

# low: trusting the work tree of the team, and hooks that the user trusted with the same content.
! answer "$leader" "$working" deadbeef 1 || fail "an answer to another box was taken"
answer "$leader" "$working" "$trust_id" 1 || fail "trusting the work tree of the team: $(cat "${TEST_DIR}/answer")"
expect "trusted" "$(shown "$working" | tail -n 3)" 'CONFIRMED 1'
root_id="$(wait_notified "$root" "a box for the repository")"
! answer "$leader" "$root" "$root_id" 1 || fail "trusting the repository root was taken: $(cat "${TEST_DIR}/answer")"
! CODEX_HOME="${TEST_DIR}/new-hooks" answer "$leader" "$hooks" "$id" 2 || fail "trusting hooks that the user never trusted was taken: $(cat "${TEST_DIR}/answer")"
same_id="$(wait_notified "$same" "hooks trusted before")"
answer "$leader" "$same" "$same_id" 2 || fail "trusting hooks with the same content: $(cat "${TEST_DIR}/answer")"
expect "hooks trusted" "$(shown "$same" | tail -n 3)" 'CONFIRMED 2'
setup_id="$(wait_notified "$setup" "another box")"
! answer "$leader" "$setup" "$setup_id" 1 || fail "another box was taken at low: $(cat "${TEST_DIR}/answer")"
for pane in "$root" "$hooks" "$setup"; do open_box "$pane" || fail "a refused answer closed the box of $pane"; done
[[ "$(answers)" == 2 ]] || fail "not one line for each answer: $(cat "${AGENT_MSG_STATE_DIR}/prompt-answers.jsonl" 2>/dev/null)"

# all: any box, with the arrow keys to the option and then Enter, never a number.
level "$user" all >/dev/null
answer "$leader" "$hooks" "$id" 2 || fail "all: $(cat "${TEST_DIR}/answer")"
expect "Codex: a number would only move" "$(shown "$hooks" | tail -n 3)" 'CONFIRMED 2'
answer "$leader" "$setup" "$setup_id" 3 || fail "all: $(cat "${TEST_DIR}/answer")"
expect "Claude: a number would confirm" "$(shown "$setup" | tail -n 3)" 'CONFIRMED 3'
again_id="$(wait_notified "$again" "the box without numbers again")"
answer "$leader" "$again" "$again_id" 2 || fail "all, without numbers: $(cat "${TEST_DIR}/answer")"
expect "no numbers" "$(shown "$again" | tail -n 3)" 'CONFIRMED 2'
for name in 钩子 设置 再来; do
  [[ "$(cat "${TEST_DIR}/keys-${name}")" != *[0-9]* ]] || fail "a number was pressed in the box of ${name}"
done
# A box that stays after Enter is reported, and kept.
stuck_id="$(wait_notified "$stuck" "a box that stays")"
! answer "$leader" "$stuck" "$stuck_id" 2 || fail "a box that stayed was taken as answered"
open_box "$stuck" || fail "the box that stays is gone"
log="$(cat "${AGENT_MSG_STATE_DIR}/prompt-answers.jsonl")"
[[ "$(answers)" == 6 ]] || fail "not one line for each answer: $log"
for text in '"team":"确认组"' '"member":"不动"' '"level":"all"' '"choice":2'; do expect "what is kept" "$log" "$text"; done
[[ "$(tail -n 1 <<<"$log")" != *'"result":"ok"'* ]] || fail "a box that stayed is logged as answered: $log"
echo "agent-msg prompts tests passed"
