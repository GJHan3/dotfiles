#!/usr/bin/env bash
# Opt-in integration test. Sends five small prompts per agent using the signed-in accounts.
# Run from a directory already trusted by both CLIs. No trust dialogs are accepted here.
set -euo pipefail
skip() { echo "SKIP: $*"; exit 0; }
for tool in codex tmux; do
  command -v "$tool" >/dev/null || skip "missing $tool"
done
unset TMUX TMUX_PANE
program="$(cd "$(dirname "$0")/.." && pwd)"
dir="$(mktemp -d /tmp/agent-real.XXXXXX)"
export TMUX_TMPDIR="$dir" XDG_CONFIG_HOME="$dir/config" AGENT_MSG_STATE_DIR="$dir/state" AGENT_MSG_SELF_CHECK=0
t() { tmux -L real -f /dev/null "$@"; }
cleanup() {
  t kill-server 2>/dev/null || true
  rm -rf "$dir"
}
trap cleanup EXIT
# --browse-only needs no account, server or Internet. An unsupported URL
# scheme makes the synthetic turn fail locally but leaves a prompt to browse.
offline_browse() (
  export HOME="$dir/home" CODEX_HOME="$dir/codex" OPENAI_API_KEY=dummy
  mkdir -p "$HOME" "$CODEX_HOME" "$dir/work"
  cd "$dir/work"
  cat >"$CODEX_HOME/config.toml" <<CONFIG
model_provider = "fixture"
model = "gpt-5.4"
check_for_update_on_startup = false
[model_providers.fixture]
name = "fixture"
base_url = "offline://fixture/v1"
wire_api = "responses"
env_key = "OPENAI_API_KEY"
request_max_retries = 0
stream_max_retries = 0
[projects."$(pwd -P)"]
trust_level = "trusted"
CONFIG
  local pane
  pane="$(t new-session -dP -F '#{pane_id}' -x 80 -y 24 -s offline 'exec codex --no-alt-screen -s read-only')"
  export TMUX="$(t display-message -p '#{socket_path},#{pid},0')"
  wait_screen() {
    local i
    for ((i=0; i<100; i++)); do
      if [[ "$(t capture-pane -pt "$pane")" == *"$1"* ]] &&
        [[ "$(t display-message -pt "$pane" '#{cursor_x}|#{cursor_y}|#{cursor_flag}|#{pane_in_mode}|#{session_name}|#{pane_title}' \
          \; capture-pane -pt "$pane" | "$program/agent-msg.sh" judge)" == "$2" ]]; then return; fi
      sleep 0.2
    done
    echo "Codex expected $2 with $1" >&2
    t capture-pane -pt "$pane" >&2
    exit 1
  }
  wait_screen '›' ready
  "$program/agent-msg.sh" deliver "$pane" "$pane" <<<offline
  wait_screen '› offline' ready
  t send-keys -t "$pane" Escape
  wait_screen 'esc again' ready
  t send-keys -t "$pane" Escape
  wait_screen 'esc back' browsing
  t send-keys -t "$pane" Escape
  wait_screen '›' ready
  t send-keys -t "$pane" C-t
  wait_screen 'q close' browsing
  "$program/agent-msg.sh" leave-browse "$pane"
  wait_screen '›' ready
  echo "Codex browsing and transcript tests passed offline"
)
offline_browse
t kill-server
[[ ${1:-} != --browse-only ]] || exit 0
for tool in claude curl; do
  command -v "$tool" >/dev/null || skip "missing $tool"
done
codex login status >/dev/null 2>&1 || skip "Codex is not signed in"
claude auth status >/dev/null 2>&1 || skip "Claude is not signed in"
for host in api.openai.com api.anthropic.com; do
  curl -sI --retry 1 --max-time 8 "https://$host" >/dev/null || skip "cannot reach $host"
done
body='[agent-msg 通知 #305] 测试 → 接收者
这是一条复现测试消息，用来检查小面板下的投递。
第二行：请不要执行任何命令，也不要修改任何文件。
第三行：这里放一些和真实通知长度相近的内容，包含路径 /home/user/dotfiles/agents/tools/test.sh 和中文标点，确保会自动换行。
第四行：请只回复“收到”。'
ready() { "$program/agent-msg.sh" ready "$1" 2>/dev/null; }
check() {
  local pane=$1 i dimensions
  dimensions="$(t display-message -pt "$pane" '#{pane_width}x#{pane_height}')"
  for ((i=0; i<150; i++)); do
    ready "$pane" && break
    sleep 0.2
  done
  if ((i == 150)); then
    if t capture-pane -pt "$pane" | grep -Ei 'trust|sign in|log in|login|network|connect|安全检查|信任|登录' >/dev/null; then
      skip "$agent needs login, a trusted directory or a connection"
    fi
    echo "$agent $dimensions never ready" >&2
    exit 1
  fi
  # Check the actual box separately from deliver's exit code (a split tail used to fool it).
  if ! "$program/agent-msg.sh" deliver "$pane" "$pane" <<<"$body" || ! ready "$pane"; then
    echo "$agent $dimensions failed to submit" >&2
    exit 1
  fi
  echo "$agent $dimensions submitted"
}
for agent in codex claude; do
  command_line="exec codex -s read-only -c check_for_update_on_startup=false"
  if [[ $agent == claude ]]; then command_line="exec claude --tools ''"; fi
  t new-session -d -x 80 -y 24 -s "$agent" "$command_line"
  t set-option -wt "$agent:" pane-border-status top
  for _ in 1 2; do t split-window -dt "$agent:" "$command_line"; done
  t select-layout -t "$agent:" tiled >/dev/null
  export TMUX="$(t display-message -p '#{socket_path},#{pid},0')"
  [[ "$TMUX" == "$dir/"* ]] || exit 1
  for pane in $(t list-panes -t "$agent:" -F '#{pane_id}'); do check "$pane"; done
  for size in 30x8 40x10; do
    pane="$(t new-session -dP -F '#{pane_id}' -x "${size%x*}" -y "${size#*x}" -s "$agent-$size" "$command_line")"
    check "$pane"
  done
done
echo "agent-msg real agent tests passed"
