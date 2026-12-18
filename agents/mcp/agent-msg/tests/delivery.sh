#!/usr/bin/env bash
# Exercise the daemon and actual keystrokes on a private tmux socket.
set -euo pipefail
program="$(cd "$(dirname "$0")/.." && pwd)"
dir="$(mktemp -d /tmp/agent-deliver.XXXXXX)"
unset TMUX TMUX_PANE
export TMUX_TMPDIR="$dir" XDG_CONFIG_HOME="$dir/config" AGENT_MSG_STATE_DIR="$dir/state"
export AGENT_MSG_STUCK_RETRY=2 AGENT_MSG_STUCK_NOTIFY=1 AGENT_MSG_SELF_CHECK=0 AGENT_MSG_EXPIRE=120
client() { tmux -L client "$@"; }
cleanup() {
  client kill-server 2>/dev/null || true
  tmux kill-server 2>/dev/null || true
  node "$program/daemon.mjs" stop >/dev/null 2>&1 || true
  rm -rf "$dir"
}
trap cleanup EXIT
msg() { "$program/agent-msg.sh" "$@"; }
fail() {
  echo "delivery test failed: $*" >&2
  msg log 20 >&2 || true
  exit 1
}
# A fake agent creates its event log on the first keystroke.
read_events() { [[ -f "$1" ]] && cat "$1"; }
wait_for() {
  local pattern=$1 i
  shift
  for ((i=0; i<125; i++)); do
    if "$@" | grep -E "$pattern" >/dev/null; then return; fi
    sleep 0.2
  done
  fail "missing $pattern from $*: $("$@")"
}

node_bin="$(node -p process.execPath)"
cp "$node_bin" "$dir/codex"
agent() {
  printf "DYLD_LIBRARY_PATH='%s/lib' FAKE_EVENTS='%s/%s' %s exec '%s/codex' '%s/tests/fake-agent.mjs'" \
    "$(dirname "$(dirname "$node_bin")")" "$dir" "$1" "${2:-}" "$dir" "$program"
}
tmux -f /dev/null new-session -d -s delivery -x 160 -y 35 "$(agent sender)"
tmux new-window -dt delivery: "$(agent leader)"
tmux new-window -dt delivery: "$(agent target "FAKE_TAIL=1 FAKE_ENTER=$dir/block")"
tmux set-option -pt %2 @agent_lead %1
tmux set-option -pt %2 @pane_name target
tmux resize-window -t %2 -x 30 -y 8
client -f /dev/null new-session -d -x 160 -y 35 'unset TMUX; exec tmux -L default attach -t delivery'
for pane in %0 %1 %2; do wait_for '›' tmux capture-pane -pt "$pane"; done

# Each paste scrolls the header off screen and splits the last six characters.
for size in 30x8 40x10 80x12; do
  pane="$(tmux new-window -dPt delivery: -F '#{pane_id}' "$(agent "$size" 'FAKE_TAIL=1 FAKE_ENTER=once')")"
  tmux resize-window -t "$pane" -x "${size%x*}" -y "${size#*x}"
  wait_for '›' tmux capture-pane -pt "$pane"
  msg tell --from %0 "$pane" "retry-$size" >/dev/null
  wait_for "^got .*retry-$size" read_events "$dir/$size"
  [[ "$(head -3 "$dir/$size")" == $'paste\nenter\nenter' ]] || fail "$size: wrong keys"
  wait_for " delivered" msg log 1
done

# Keep the first job in the box until both recipients have seen the warning.
touch "$dir/block" "$dir/target"
msg tell --from %0 %2 blocked >"$dir/result" &
sender=$!
wait_for '^paste$' read_events "$dir/target"
msg tell --from %0 %2 following >/dev/null
wait "$sender"
wait_for '#4 .*stuck since' msg status
wait_for 'is stuck in the input box' client capture-pane -p
for recipient in sender leader; do
  wait_for '^got .*消息 #4 没有提交.*1 条消息在排队.*这是 agent-msg 程序自动发出的通知。"$' read_events "$dir/$recipient"
done
[[ "$(grep -c '^paste' "$dir/target")" == 1 && "$(grep -c '^enter' "$dir/target")" -ge 3 ]] || fail "bad stuck keys"
rm "$dir/block"
wait_for '^got .*following' read_events "$dir/target"
[[ "$(grep '^got ' "$dir/target")" == *blocked*following* ]] || fail "out of order"
wait_for '#5 .* delivered' msg log 10
msg log 10 | grep '#4 .* delivered' >/dev/null || fail "missing recovery"
for recipient in sender leader; do
  [[ "$(grep -c '^got ' "$dir/$recipient")" == 1 ]] || fail "duplicate notice to $recipient"
done

# Let the next retry run with a user edit in place. Even an ignored Enter is a failure.
touch "$dir/block"
msg tell --from %0 %2 edited >/dev/null
wait_for 'stuck since' msg status
before="$(cat "$dir/target")"
tmux send-keys -t %2 -l user-edit
wait_for 'user-edit' tmux capture-pane -pt %2
wait_for '0 message\(s\) queued' msg status
[[ "$(cat "$dir/target")" == "$before" ]] || fail "pressed Enter on user text"
# Also edit during the pause before the second attempt, inside deliver itself.
pane="$(tmux new-window -dPt delivery: -F '#{pane_id}' "$(agent pause "FAKE_ENTER=$dir/block")")"
wait_for '›' tmux capture-pane -pt "$pane"
touch "$dir/pause"
TMUX="$(tmux display-message -p '#{socket_path},#{pid},0')" "$program/agent-msg.sh" deliver %0 "$pane" <<<'[agent-msg notice] before-edit' &
sender=$!
wait_for '^enter' read_events "$dir/pause"
sleep 3.3
tmux send-keys -t "$pane" -l user-edit
wait "$sender"
[[ "$(cat "$dir/pause")" == $'paste\nenter' ]] || fail "submitted user edit during retry"

# Even an exact match for the end of the message can just be Claude's idle suggestion.
hint=现在请写出这三个场景的单元测试代码
pane="$(tmux new-window -dPt delivery: -F '#{pane_id}' "$(agent hint "FAKE_SUGGESTION=$hint")")"
wait_for "$hint" tmux capture-pane -pt "$pane"
export TMUX="$(tmux display-message -p '#{socket_path},#{pid},0')"
msg ready "$pane" || fail "suggestion was taken for user text"
text="[agent-msg notice] suggestion test: $hint"
msg deliver %0 "$pane" <<<"$text" || fail "suggestion blocked delivery"
wait_for "^got .*suggestion test: $hint" read_events "$dir/hint"
wait_for "^❯.*$hint" tmux capture-pane -pt "$pane"
msg ready "$pane" || fail "not ready after submit"
msg submit-left "$pane" <<<"$text"
[[ "$(grep -c '^enter' "$dir/hint")" == 1 ]] || fail "pressed Enter on an idle suggestion"
tmux send-keys -t "$pane" -l "$hint"
wait_for "^  $pane .*busy" msg list --from %0
result=0
msg ready "$pane" || result=$?
[[ "$result" == 75 ]] || fail "typed suggestion was taken for idle text"
echo "agent-msg delivery tests passed"
