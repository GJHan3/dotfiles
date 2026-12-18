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
  at_widths "$mode $1" "${4:-}"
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
type_in_box() {
  local i box
  for ((i=0; i<100; i++)); do
    box="$(t list-panes -a -F '#{pane_id} #{pane_current_command}' | awk '$2 == "zsh" {print $1;exit}')"
    [[ -z "$box" || "$(t capture-pane -p -t "$box")" != *"$1"* ]] || break
    sleep 0.1
  done
  ((i < 100)) || fail "editor missing initial path $1: $(view)"
  screen send-keys -t screen C-u
  screen send-keys -t screen -l "$2"
  screen send-keys -t screen Enter
}
settings="$XDG_CONFIG_HOME/agent-msg/team.json"
check_settings() {
  click '🔧 Settings' right
  wait_for '📦 Repo'
  [[ "$(view)" != *Isolate* && "$(view)" != *"No mirror"* ]] || fail "unexpected Isolate setting"
  expect "default source" "$(view | grep Workspaces)" 'default'
  expect "shared caches" "$(view)" 'buildroot dl, ccache'
  [[ "$(view)" != *'Buildroot dl '* && "$(view)" != *'  ccache '* ]] || fail "separate Buildroot controls"
  expect "migration hint" "$(view)" '旧的 Buildroot 缓存'
  expect "migration command" "$(view | tr "\n" " ")" 'mv '
  if [[ "$mode" == color ]]; then
    expect "migration warning" "$(t capture-pane -ep -t "$sidebar" | grep '旧的 Buildroot')" '255;199;119'
  fi
  [[ -s "$XDG_CACHE_HOME/buildroot/dl/archive" ]] || fail "old cache moved"
  click_action Workspaces Edit
  type_in_box "$AGENT_MSG_STATE_DIR/workspaces" '~/build area'
  wait_for '已改成'
  [[ -d "$HOME/build area" ]] || fail "Edit did not create the directory"
  expect "saved source" "$(view | grep -F Workspaces)" 'set'
  at_widths "$mode Workspaces settings"
  click_action Workspaces Edit
  type_in_box '~/build area' relative
  wait_for '没改'
  check_screen rejected-root '没改' '255;117;127'
  [[ "$(node -p 'require(process.argv[1]).repo.workspaces' "$settings")" == '~/build area' ]] || fail "invalid edit replaced the setting"
  if [[ "$mode" == plain ]]; then
    local command target="$HOME/build area/buildroot" old="$XDG_CACHE_HOME/buildroot/dl"
    click_action Copy Copy
    wait_for 'Copied'
    command="$(t show-buffer)"
    # Never run arbitrary clipboard text, even from the private tmux server.
    [[ "$command" == "mkdir -p '$target/dl' && rmdir '$target/dl' && mv '$old' '$target/'" ]] ||
      fail "unexpected migration command: $command"
    [[ -s "$old/archive" && ! -e "$target/dl/archive" ]] || fail "Copy moved files"
    /bin/sh -c "$command"
    [[ ! -e "$old" && "$(cat "$target/dl/archive")" == keep ]] || fail "migration did not move dl"
  fi
  click_action Workspaces Reset
  wait_for '已恢复默认'
  node -e 'if ("workspaces" in require(process.argv[1]).repo) process.exit(1)' "$settings"
  click_action Workspaces Browse
  wait_for '📦 Workspace root'
  [[ "$(view)" =~ 可用\ [0-9]+\ GB ]] || fail "no available space: $(view)"
  click 'Leader dir' right # Home
  wait_for '不能是主目录本身'
  click 'Use this' right
  expect "Home rejected" "$(view)" '📦 Workspace root'
  click '📁 git'
  wait_for '在 git 仓库'
  click 'Use this' right
  expect "repository rejected" "$(view)" '📦 Workspace root'
  node -e 'if ("workspaces" in require(process.argv[1]).repo) process.exit(1)' "$settings"
  click '🔼 ..'
  click '📁 chosen'
  click 'Use this' right
  wait_for '已改成 ~/chosen'
  [[ "$(node -p 'require(process.argv[1]).repo.workspaces' "$settings")" == '~/chosen' ]] || fail "Browse did not save"
  click '🔙 Back'
}
check_preview() {
  local row
  row="$(view | grep -F '📂 ~/…/' | head -1)"
  [[ "$row" == *"…/"*取消 ]] || fail "preview not shortened at $1: $(view)"
  expect "space warning at $1" "$(view)" '🔔 只剩'
}

# Trigger the warning independently of the test host's available space.
mkdir -p "$HOME/chosen/next" "$XDG_CACHE_HOME/buildroot/dl"
echo keep >"$XDG_CACHE_HOME/buildroot/dl/archive"
git init -q "$HOME/git"
t set-environment -g AGENT_MSG_LOW_SPACE 9007199254740991
hash="$(node -p 'require("crypto").createHash("sha1").update(process.argv[1]).digest("hex").slice(0,8)' "$leader")"
for mode in color plain; do
  if [[ "$mode" == plain ]]; then
    t set-environment -g NO_COLOR 1
    msg sidebar
  fi
  destination="build/$mode/long-workspace-path-for-preview"
  set_repo_root "~/$destination"
  proposal 取消 %0
  expect "preview" "$(view)" "📂 ~/$destination/leader-$hash/取消"
  [[ ! -e "$HOME/$destination" ]] || fail "preview created the directory"
  [[ "$(view)" =~ 🔔\ 只剩\ [0-9]+\ GB，Buildroot\ 的输出可能放不下 ]] || fail "missing space warning: $(view)"
  if [[ "$mode" == color ]]; then
    expect "low space style" "$(t capture-pane -ep -t "$sidebar" | grep '只剩')" '255;199;119'
  fi
  expect "no saved mirror" "$(view | grep -F '🪞')" 'none'
  expect "download warning" "$(view)" '会从服务器完整下载，更慢、更占空间'
  check_screen no-mirror '会从服务器完整下载' '255;199;119' check_preview
  # Open directly after resizing: no toggle and no mirror selection.
  hold_sync 取消
  wait_for '(0/3)'
  check_card syncing '📥 sync'
  click Cancel right
  check_card canceled '🚫 canceled'
  close_job ' canceled'
  rm "$TEST_DIR/hold"
  set_repo_root "$leader/bad"
  proposal "位置$mode" %0
  expect "invalid root" "$(view)" '❌ 工作区根目录不能用'
  expect "approval remains available" "$(view)" '🚀 Open 2'
  check_screen invalid-preview '❌ 工作区根目录' '255;117;127'
  click Refuse
  set_repo_root ""

  check_settings
  proposal "原名$mode" %0
  expect "picked path" "$(view)" "📂 ~/chosen/leader-$hash/原名$mode"
  click_action Rename Rename
  type_in_box "原名$mode" "关闭$mode"
  wait_for "📂 ~/chosen/leader-$hash/关闭$mode"
  click '改内核'
  type_in_box '改内核' '保留职责'
  wait_for '保留职责'
  select_mirror mirror
  wait_for "$mirror"
  # With a short viewport the Repo section would otherwise be below the fold.
  t resize-window -t "$sidebar" -y 22
  sleep 1
  click '📂 ~/chosen/'
  wait_for 'Workspaces'
  expect "Repo focused" "$(view)" '📦 Repo'
  [[ "$(view)" != *'Use this'* ]] || fail "preview opened the browser directly"
  t resize-window -t "$sidebar" -y 90
  wait_for '🔙 Back'
  # Clearing the saved reference must not change this proposal's draft.
  click_action Mirrors Open
  wait_for "✅ $mirror"
  click_action Change Clear
  click '🔙 Back'
  click_action Workspaces Browse
  wait_for '📦 Workspace root'
  click '📁 next'
  click 'Use this' right
  wait_for '已改成 ~/chosen/next'
  click '🔙 Back'
  wait_for "📂 ~/chosen/next/leader-$hash/关闭$mode"
  expect "draft role" "$(view)" '保留职责'
  expect "draft mirror" "$(view | grep '🪞')" "$mirror"
  expect_repo_default
  click '📦 Repo workspace'
  wait_for '⚪ off'
  at_widths "$mode isolation disabled"
  expect "still off after redraw" "$(view | grep -F '📦 Repo workspace')" '⚪ off'
  [[ "$(view)" != *'🪞'* && "$(view)" != *'没选镜像'* ]] || fail "mirror controls when off"
  cp "$TEST_DIR/calls" "$TEST_DIR/before-open"
  click '🚀 Open 2' right
  [[ "$(cards)" != *'📦 「'* ]] || fail "sync card when off: $(cards)" # the proposal itself says opening members…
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
  review "$team" "📦 Repo workspace team/$team" 'Add members'
  check_screen existing '📦 Repo workspace' '79;214;190'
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
# Reopen the sidebar to read the tmux server environment.
t set-environment -g AGENT_MSG_REPO_WORKSPACES "$HOME/override"
t set-environment -g BR2_DL_DIR "$HOME/env-dl"
t set-environment -g BR2_CCACHE_DIR "$HOME/env-ccache"
msg sidebar work:0
msg sidebar work:0
sidebar="$(t list-panes -t %0 -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1==1 {print $2}')"
t resize-pane -t "$sidebar" -x 112
click '🔧 Settings' right
wait_for 'AGENT_MSG_REPO_WORKSPACES'
for key in AGENT_MSG_REPO_WORKSPACES BR2_DL_DIR BR2_CCACHE_DIR; do
  expect "environment notice" "$(view)" "$key"
done
row="$(view | grep -F Workspaces | head -1)"
expect "environment source" "$row" 'env'
expect "cache environment" "$(view)" '由 BR2_DL_DIR、BR2_CCACHE_DIR 决定'
[[ "$row" != *Browse* && "$row" != *Edit* && "$row" != *Reset* && "$row" != *📂* && "$row" != *📝* && "$row" != *🔄* ]] || fail "buttons for env: $row"
click 'Workspaces'
expect "read-only settings" "$(view)" '📦 Repo'
click '🔙 Back'
proposal 环境 %0
click "📂 ~/override/leader-$hash/环境"
wait_for 'AGENT_MSG_REPO_WORKSPACES'
expect "read-only preview" "$(view)" '📦 Repo'
click '🔙 Back'
wait_for '🚀 Open 2'
[[ "$(view)" != *'📦 Workspace root'* ]] || fail "env path editable"
click '🚀 Open 2' right
wait_team 环境
check_cache 环境:开发 "$HOME/env-dl" "$HOME/env-ccache"
echo "agent-msg repo-screens tests passed"
