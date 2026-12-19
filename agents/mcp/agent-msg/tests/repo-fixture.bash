#!/usr/bin/env bash
# Shared setup of the repo tests (repo.sh and the repo-*.sh files), sourced by them: a private tmux,
# local bare remotes, a repo mirror and a leader workspace, and the helpers that read and click the
# sidebar. Set REPO_PROJECTS (default "kernel buildroot") before sourcing it for more projects in
# default.xml; "extra" always comes from local_manifests. Only the first git-repo clone needs a network.
set -euo pipefail
PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_PROJECTS="${REPO_PROJECTS:-kernel buildroot}"
source_dir="${AGENT_MSG_GIT_REPO:-${XDG_CACHE_HOME:-$HOME/.cache}/agent-msg-tests/git-repo}"
if [[ -z "${AGENT_MSG_GIT_REPO:-}" && ! -e "$source_dir" ]]; then
  mkdir -p "$(dirname "$source_dir")"
  for attempt in 1 2 3; do
    git clone https://gerrit.googlesource.com/git-repo "$source_dir" && break
    sleep "$attempt"
  done
fi
[[ -x "$source_dir/repo" ]] || { echo "Set AGENT_MSG_GIT_REPO to a local git-repo clone" >&2; exit 1; }
source_dir="$(cd "$source_dir" && pwd -P)"
revision="$(git -C "$source_dir" symbolic-ref --short HEAD || git -C "$source_dir" rev-parse HEAD)"
TEST_DIR="$(cd "$(mktemp -d /tmp/agent-repo.XXXXXX)" && pwd -P)"
unset AGENT_MSG_REPO_WORKSPACES AGENT_MSG_LOW_SPACE
unset TMUX TMUX_PANE CODEX_HOME CLAUDE_CONFIG_DIR BR2_DL_DIR BR2_CCACHE_DIR REPO_URL REPO_REV
[[ "$(uname)" == Darwin ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8
export HOME="$TEST_DIR/home" XDG_CONFIG_HOME="$TEST_DIR/config" XDG_CACHE_HOME="$TEST_DIR/cache"
export CLAUDE_CONFIG_DIR="$HOME"
export AGENT_MSG_STATE_DIR="$TEST_DIR/state" AGENT_MSG_SELF_CHECK=0 GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0 AGENT_MSG_NO_INTEGRATION_OFFER=1
export PATH="$TEST_DIR/bin:$PATH"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$AGENT_MSG_STATE_DIR" "$TEST_DIR/bin"
t() { tmux -u -L "${TEST_DIR##*/}" -f /dev/null "$@"; }
screen() { tmux -u -L "${TEST_DIR##*/}-screen" -f /dev/null "$@"; }
cleanup() {
  t kill-server 2>/dev/null || true
  screen kill-server 2>/dev/null || true
  node "$PROGRAM_DIR/daemon.mjs" stop >/dev/null 2>&1 || true
  # The daemon and a sync worker may still write their last state for a moment after that.
  local try
  for try in 1 2 3 4 5 6 7 8 9 10; do
    rm -rf "$TEST_DIR" 2>/dev/null && return 0
    sleep 0.3
  done
  rm -rf "$TEST_DIR" || echo "repo test: could not remove $TEST_DIR" >&2
}
trap cleanup EXIT
fail() {
  echo "repo test failed: $*" >&2
  for file in "$AGENT_MSG_STATE_DIR"/workspaces/*/*.sync.log; do
    [[ ! -f "$file" ]] || tail -n 15 "$file" >&2
  done
  exit 1
}
git config --global user.name repo-test
git config --global user.email repo-test@example.invalid
cp "$source_dir/repo" "$TEST_DIR/bin/repo"
remotes="$TEST_DIR/remotes"
leader="$TEST_DIR/leader"
mirror="$TEST_DIR/mirror"
url="file://$remotes/manifest.git"
mkdir -p "$remotes" "$leader" "$mirror" "$TEST_DIR/empty"
for project in $REPO_PROJECTS extra manifest; do
  seed="$TEST_DIR/seed/$project"
  # git before 2.28 (Ubuntu 20.04 has 2.25) has no init -b.
  git init -q "$seed"
  git -C "$seed" symbolic-ref HEAD refs/heads/main
  if [[ "$project" == manifest ]]; then
    cat >"$seed/default.xml" <<XML
<manifest>
  <remote name="local" fetch="file://$remotes/" />
  <default remote="local" revision="main" />
$(for name in $REPO_PROJECTS; do echo "  <project name=\"$name\" />"; done)
</manifest>
XML
    mkdir "$seed/boards"
    sed 's|name="buildroot"|name="buildroot" path="board/buildroot"|' "$seed/default.xml" >"$seed/boards/foo.xml"
  else
    mkdir -p "$seed/src"
    echo "$project" >"$seed/src/file"
  fi
  git -C "$seed" add .
  git -C "$seed" commit -qm initial
  git clone -q --bare "$seed" "$remotes/$project.git"
done
# Include the third project only via local_manifests, in both the mirror and the leader.
init_workspace() (
  cd "$1"
  shift
  repo init -q --repo-url="$source_dir" --repo-rev="$revision" --no-repo-verify -u "$url" -b main "$@" </dev/null
  mkdir -p .repo/local_manifests
  echo '<manifest><project name="extra" /></manifest>' >.repo/local_manifests/extra.xml
  repo sync -q -j2 --no-clone-bundle </dev/null
)
init_workspace "$mirror" --mirror
init_workspace "$leader"
echo dirty >>"$leader/kernel/src/file"
echo untracked >"$leader/extra/private"

# Record real invocations. Hold sync at a known point so even fast machines show the
# pending job and cancellation has a live child process to terminate.
export TEST_DIR
mkdir "$TEST_DIR/real"
mv "$TEST_DIR/bin/repo" "$TEST_DIR/real/repo"
cat >"$TEST_DIR/bin/repo" <<'WRAPPER'
#!/usr/bin/env bash
echo "$PWD $*" >>"$TEST_DIR/calls"
if [[ "$1" == sync && -f "$TEST_DIR/hold" ]]; then
  echo "$$" >"$TEST_DIR/sync.pid"
  for ((i=0; i<600; i++)); do
    [[ -f "$TEST_DIR/hold" ]] || break
    sleep 0.1
  done
fi
exec "$TEST_DIR/real/repo" "$@"
WRAPPER
chmod +x "$TEST_DIR/bin/repo"
node_path="$(node -p process.execPath)"
node_lib="$(dirname "$(dirname "$node_path")")/lib"
cp "$node_path" "$TEST_DIR/bin/claude"
cat >"$HOME/.bashrc" <<'RC'
claude() {
  printf '%s\n' "$BR2_DL_DIR" "$BR2_CCACHE_DIR" "$@" >"$TEST_DIR/args-$TMUX_PANE"
  DYLD_LIBRARY_PATH="$NODE_LIB" "$TEST_DIR/bin/claude" "$FAKE_AGENT" "$@"
}
RC
export NODE_LIB="$node_lib" FAKE_AGENT="$PROGRAM_DIR/tests/fake-agent.mjs"
t new-session -d -s work -x 240 -y 90 -c "$leader" 'exec /bin/bash -ic claude'
# No companion proposal of the integration team: its card would get in the way of the clicks.
t set-environment -g AGENT_MSG_NO_INTEGRATION_OFFER 1
t set-option -g default-shell /bin/bash
screen new-session -d -s screen -x 240 -y 92 "unset TMUX; exec tmux -u -L '${TEST_DIR##*/}' attach -t work"
msg() {
  local TMUX
  TMUX="$(t display-message -p '#{socket_path},#{pid},0')" && [[ -n "$TMUX" ]] || return 1
  export TMUX
  "$PROGRAM_DIR/agent-msg.sh" "$@"
}
expect() { [[ "$2" == *"$3"* ]] || fail "$1: expected '$3', got: $2"; }
view() { t capture-pane -p -t "$sidebar"; }
# The sidebar above its tabs: the tab of the messages may quote what the cards show.
cards() { view | awk '/📜/ && /❓/ && /🔁/ { exit } { print }'; }
wait_for() {
  local i
  for ((i=0; i<300; i++)); do
    [[ "$(view)" != *"$1"* ]] || return 0
    sleep 0.2
  done
  fail "'$1' did not appear: $(view)"
}
# A resize or a new card can move the target between drawing and clicking.
# Use the last sample even if the screen keeps changing for ten seconds.
stable_view() {
  local previous current i
  current="$(view)" || return 1
  for ((i=0; i<50; i++)); do
    previous="$current"
    sleep 0.2
    current="$(view)" || return 1
    [[ "$current" == "$previous" ]] && break
  done
  printf '%s\n' "$current"
}
# Send SGR mouse events in pane coordinates. Pick the left action or the button on the right.
click() {
  local y x=3
  wait_for "$1"
  y="$(stable_view | awk -v text="$1" 'index($0,text) {print NR; exit}')"
  [[ -n "$y" ]] || fail "missing row: $1"
  # The pages are laid out in at most 80 columns: the right side ends at min(width - 1, 79).
  if [[ "${2:-}" == right ]]; then x="$(t display-message -p -t "$sidebar" '#{pane_width}')"; x=$((x - 1 < 79 ? x - 3 : 77)); fi
  t send-keys -t "$sidebar" -l $'\e[<0;'"$x;${y}M"$'\e[<0;'"$x;${y}m"
  sleep 0.3
}
# Every row fits the sidebar, and the edges of cards and what stands at the right side line up.
aligned() { # <what>
  local problems
  sleep 1 # it draws again after a change of its size
  problems="$(view | node "$PROGRAM_DIR/tests/screen.mjs" "$(t display-message -p -t "$sidebar" '#{pane_width}')" "$1")" ||
    fail "$1 is misaligned: $problems"$'\n'"$(view)"
}
at_widths() { # <what>: at 36, 26 and 60 columns, then as wide as before
  local width
  for width in 36 26 60; do
    t resize-pane -t "$sidebar" -x "$width"
    aligned "$1 at $width columns"
    # At 36 columns the repo row, its folder in one row and at most a warning about space, and
    # then the mirror: no more than 4 rows from 📦 to 🪞. An error there is shown whole.
    if [[ "$width" == 36 && "$(view)" == *'📦 Repo workspace'*'🪞'* && "$(view | sed -n '/📦 Repo workspace/,/🪞/p')" != *'❌'* ]]; then
      rows="$(view | awk '/📦 Repo workspace/ { start = NR } /🪞/ && start { print NR - start; exit }')"
      ((rows <= 4)) || fail "the repo workspace takes $rows rows before the mirror at 36 columns: $(view)"
    fi
    if [[ -n "${2:-}" ]]; then "$2" "$width"; fi
  done
  t resize-pane -t "$sidebar" -x 112
  sleep 1
}
# A new repo team starts isolated even when no mirror has been chosen.
expect_repo_default() {
  wait_for '📦 Repo workspace'
  expect "default repo isolation" "$(view | grep -F '📦 Repo workspace')" '🟢 on'
}
proposal() {
  local output
  output="$(printf '{"team":"%s","goal":"测试隔离","members":[{"name":"开发","type":"claude","role":"改内核","dir":"%s/kernel/src"}]}' "$1" "$leader" |
    msg propose --from "$2")"
  expect "proposal" "$output" "Nothing is open yet"
  sidebar="$(t list-panes -t "$2" -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1==1 {print $2}')"
  t resize-pane -t "$sidebar" -x 112
  wait_for "New team $1" # the companion proposal of the integration team may be listed already
  click 'Review' right
  expect_repo_default
  [[ "$(view)" != *'git worktree'* ]] || fail "git isolation in a repo workspace"
  wait_for '🪞'
  [[ "$(view)" != *'.xml @ main'* ]] || fail "old manifest row still visible"
  [[ "$(view)" != *file://* ]] || fail "the URL of the manifest is shown: $(view)"
}
# Click a particular button when multiple rows or buttons share the same text.
click_action() {
  local place
  place="$(stable_view | MODULE="$PROGRAM_DIR/markdown.mjs" ROW="$1" ACTION="$2" node --input-type=module -e '
    import fs from "node:fs";
    const {widthOf} = await import(process.env.MODULE);
    const rows = fs.readFileSync(0, "utf8").split("\n");
    const row = rows.findIndex(line => line.includes(process.env.ROW) && line.includes(process.env.ACTION));
    const index = rows[row]?.indexOf(process.env.ACTION);
    if (row < 0 || index < 0) process.exit(1);
    console.log((widthOf([["text", rows[row].slice(0,index)]]) + 1) + ";" + (row + 1));
  ')" || fail "no $2 on $1: $(view)"
  t send-keys -t "$sidebar" -l $'\e[<0;'"$place"M$'\e[<0;'"$place"m
  sleep 0.3
}
select_mirror() {
  click '🪞'
  wait_for 'Use this'
  click 'Leader dir'
  click '🔼 ..'
  click "📁 $1"
  click 'Use this' right
  wait_for '📦 Repo workspace'
}
# Keep any mirror, access and other preferences while changing the workspace setting.
set_repo_root() {
  mkdir -p "$XDG_CONFIG_HOME/agent-msg"
  node - "$XDG_CONFIG_HOME/agent-msg/team.json" "$1" <<'JS'
const fs = require("node:fs");
const [file, path] = process.argv.slice(2);
const settings = fs.existsSync(file) ? require(file) : {};
settings.repo ??= {};
if (path) settings.repo.workspaces = path;
else delete settings.repo.workspaces;
fs.writeFileSync(file, JSON.stringify(settings));
JS
}
snapshot() {
  cat "$leader/.repo/manifest.xml"
  for project in $REPO_PROJECTS extra; do
    git -C "$leader/$project" status --porcelain
    git -C "$leader/$project" rev-parse HEAD
    git -C "$leader/$project" branch -avv
  done
}
named() { t list-panes -a -F '#{pane_id} #{@team_name}:#{@pane_name}' | sed -n "s/ $1\$//p"; }
check_cache() {
  local args="$TEST_DIR/args-$(named "$1")"
  [[ "$(sed -n '1p' "$args")" == "$2" && "$(sed -n '2p' "$args")" == "$3" ]] ||
    fail "wrong cache for $1: $(head -2 "$args")"
  [[ -d "$2" && -d "$3" ]] || fail "missing cache directories"
}
check_dir() {
  local pane
  pane="$(named "$1")"
  [[ -n "$pane" && "$(t display-message -p -t "$pane" '#{pane_current_path}')" == "$2" ]] || fail "$1 not in $2"
}
wait_team() {
  for ((i=0; i<300; i++)); do
    if [[ -n "$(named "$1:开发")" && -f "$TEST_DIR/args-$(named "$1:开发")" && -z "$(find "$AGENT_MSG_STATE_DIR/sync" -name '*.json')" ]]; then return 0; fi
    [[ "$(cards)" != *' failed'* ]] || fail "$(view)"
    sleep 0.2
  done
  fail "$1 did not open: $(view)"
}
notice() {
  for ((i=0; i<100; i++)); do
    [[ "$(t capture-pane -p -J -S - -t %0)" != *"$1"* ]] || return 0
    sleep 0.2
  done
  fail "leader did not get $1: $(t capture-pane -p -J -S - -t %0)"
}
check_projects() {
  local project alternate
  for project in ${4:-$REPO_PROJECTS} extra; do
    [[ "$(git -C "$1/$project" branch --show-current)" == "team/$2" ]] || fail "$project on wrong branch"
    alternate="$1/$project/.git/objects/info/alternates"
    if [[ "$3" == mirror ]]; then
      grep -Fxq "$mirror/${project##*/}.git/objects" "$alternate" || fail "$project not borrowing objects"
    else
      [[ ! -e "$alternate" ]] || fail "unexpected alternate for $project"
    fi
  done
  cmp "$leader/.repo/local_manifests/extra.xml" "$1/.repo/local_manifests/extra.xml"
}
job_field() { node -p 'require(process.argv[1])[process.argv[2]]' "$job" "$1"; }
hold_sync() {
  local pid
  rm -f "$TEST_DIR/sync.pid"
  touch "$TEST_DIR/hold"
  click '🚀 Open 2' right
  wait_for 'syncing'
  wait_for '📥 '
  for ((i=0; i<150; i++)); do
    [[ ! -s "$TEST_DIR/sync.pid" ]] || break
    sleep 0.2
  done
  [[ -s "$TEST_DIR/sync.pid" ]] || fail "sync did not start: $(view)"
  job="$(find "$AGENT_MSG_STATE_DIR/sync" -name '*.json' ! -name "${2:-none}")"
  [[ -f "$job" && "$(job_field status)" == syncing && "$(job_field team)" == "$1" ]] || fail "unexpected sync job: $job"
  pid="$(job_field pid)"
  expect "worker command" "$(ps -ww -p "$pid" -o args=)" "team.mjs build $(job_field id)"
  [[ "$(ps -p "$pid" -o pgid= | tr -d ' ')" == "$pid" ]] || fail "worker is not the group leader"
  [[ "$(ps -p "$(cat "$TEST_DIR/sync.pid")" -o ppid= | tr -d ' ')" == "$pid" ]] || fail "worker did not spawn repo"
  [[ "$(node -p '(require("fs").statSync(process.argv[1]).mode & 0o777).toString(8)' "$job")" == 600 ]] || fail "job readable by others"
  [[ -z "$(named "$1:开发")$(named "$1:架构")" ]] || fail "members opened before sync"
}
close_job() {
  click 'Close' right
  for ((i=0; i<100; i++)); do
    [[ -e "$job" || "$(cards)" == *"$1"* ]] || return 0
    sleep 0.2
  done
  fail "job still visible: $(view)"
}
