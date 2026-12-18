#!/usr/bin/env bash
# Exercise all workspace states through real proposals, including monochrome terminals.
set -euo pipefail
unset NO_COLOR
source "$(dirname "${BASH_SOURCE[0]}")/repo-fixture.bash"

# New-window returns before the agent starts. Hold the actual tmux command so
# opening stays observable while the sidebar is resized (team.mjs timeout: 20s).
ln -s "$(command -v tmux)" "$TEST_DIR/real/tmux"
cat >"$TEST_DIR/bin/tmux" <<'TMUX'
#!/usr/bin/env bash
TEST_DIR="$(cd "$(dirname "$0")/.." && pwd -P)"
if [[ "$1" == new-window && -f "$TEST_DIR/opening" ]]; then
  for ((i=0; i<150; i++)); do
    [[ -f "$TEST_DIR/opening" ]] || break
    sleep 0.1
  done
fi
exec "$TEST_DIR/real/tmux" "$@"
TMUX
chmod +x "$TEST_DIR/bin/tmux"
check_screen() {
  local colored
  echo "checking $mode $1"
  colored="$(t capture-pane -ep -t "$sidebar")"
  if [[ "$mode" == plain ]]; then
    [[ "$colored" != *[34]8\;[25]\;* ]] || fail "colors on $1"
  else
    expect "$1 style" "$(grep -F "$2" <<<"$colored" | head -1)" "$3"
  fi
  at_widths "$mode $1"
}
check_card() {
  local border='255;199;119' card
  wait_for " $1"
  wait_for "$2"
  card="$(view | awk '/^╭/ {show=1} show {print} /^╰/ {exit}')"
  expect "$1 workspace" "$card" '📂 '
  case "$1" in
    failed|canceled)
      border='255;117;127'
      expect "$1 log" "$card" '.sync.log'
      expect "$1 button" "$card" 'Close'
      [[ "$card" != *Cancel* ]] || fail "$card" ;;
    syncing|opening)
      [[ "$card" != *'.sync.log'* && "$card" != *Close* ]] || fail "$card"
      if [[ "$1" == syncing ]]; then
        expect "sync button" "$card" 'Cancel'
      else
        [[ "$card" != *Cancel* ]] || fail "$card"
      fi ;;
  esac
  check_screen "$1" '╭' "$border"
}
review() {
  printf '{"team":"%s","goal":"检查","members":[{"name":"开发","type":"claude","role":"检查"}]}' "$1" |
    msg propose --from %0
  # The companion proposal may already have a Review button.
  wait_for "$3 $1"
  click Review right
  wait_for "$2"
  [[ "$(view)" != *'🪞'* && "$(view)" != *'🟢 on'* && "$(view)" != *'⚪ off'* ]] || fail "unexpected controls: $(view)"
}
for mode in color plain; do
  if [[ "$mode" == plain ]]; then
    t set-environment -g NO_COLOR 1
    msg sidebar
  fi
  proposal 取消 %0
  expect "no saved mirror" "$(view)" 'mirror none'
  expect "download warning" "$(view)" '🔔 没选镜像：会从服务器完整下载，更慢、更占空间'
  check_screen no-mirror '🔔 没选镜像' '255;199;119'
  # Open directly after resizing: no toggle and no mirror selection.
  hold_sync 取消
  wait_for '(0/3)'
  check_card syncing '📥 sync'
  click Cancel right
  check_card canceled '🚫 canceled'
  close_job ' canceled'
  rm "$TEST_DIR/hold"

  proposal "关闭$mode" %0
  click '📦 repo workspace'
  wait_for '⚪ off'
  at_widths "$mode isolation disabled"
  expect "still off after redraw" "$(view | grep -F '📦 repo workspace')" '⚪ off'
  [[ "$(view)" != *'🪞'* && "$(view)" != *'没选镜像'* ]] || fail "mirror controls when off"
  cp "$TEST_DIR/calls" "$TEST_DIR/before-open"
  click '🚀 Open 2' right
  [[ "$(cards)" != *'📦 「'* ]] || fail "sync card when off: $(cards)" # the proposal itself may say opening…
  wait_team "关闭$mode"
  cmp "$TEST_DIR/before-open" "$TEST_DIR/calls" || fail "repo invoked when off"
  check_dir "关闭$mode:架构" "$leader"
  check_dir "关闭$mode:开发" "$leader/kernel/src"
  msg team --from "$sidebar" pause "$(named "关闭$mode:开发")"

  echo '<broken>' >"$leader/.repo/local_manifests/bad.xml"
  proposal 失败 %0
  click '🚀 Open 2' right
  check_card failed '❌ '
  job="$(find "$AGENT_MSG_STATE_DIR/sync" -name '*.json')"
  close_job ' failed'
  rm "$leader/.repo/local_manifests/bad.xml"

  team="组$mode"
  proposal "$team" %0
  touch "$TEST_DIR/opening"
  click '🚀 Open 2' right
  check_card opening '⏳ opening members…'
  rm "$TEST_DIR/opening"
  wait_team "$team"
  # Adding someone to an isolated team reuses the workspace and branch.
  review "$team" "📦 repo workspace team/$team" 'Add members'
  check_screen existing '📦 repo workspace' '79;214;190'
  click Refuse
  msg team --from "$sidebar" pause "$(named "$team:开发")"

  config="$leader/.repo/manifests.git/config"
  mv "$config" "$TEST_DIR/saved-config"
  review "共享$mode" '❌ 读不出 repo 工作区' 'New team'
  check_screen unreadable '❌ 读不出' '255;117;127'
  click '🚀 Open 2' right
  wait_team "共享$mode"
  mv "$TEST_DIR/saved-config" "$config"
  for member in 开发 架构; do
    check_dir "共享$mode:$member" "$leader"
    pane="$(named "共享$mode:$member")"
    [[ -z "$(t display-message -p -t "$pane" '#{@team_worktree}')" ]] || fail "unexpected isolation"
    [[ "$(cat "$TEST_DIR/args-$pane")" != *'repo 工作区'* ]] || fail "unexpected repo briefing"
  done
  msg team --from "$sidebar" pause "$pane"
done
echo "agent-msg repo-screens tests passed"
