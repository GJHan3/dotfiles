#!/usr/bin/env bash
# Real repo, local remotes and simulated agents. Only the first git-repo clone needs a network.
set -euo pipefail
PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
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
unset TMUX TMUX_PANE CODEX_HOME BR2_DL_DIR BR2_CCACHE_DIR REPO_URL REPO_REV
[[ "$(uname)" == Darwin ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8
export HOME="$TEST_DIR/home" XDG_CONFIG_HOME="$TEST_DIR/config" XDG_CACHE_HOME="$TEST_DIR/cache"
export AGENT_MSG_STATE_DIR="$TEST_DIR/state" AGENT_MSG_SELF_CHECK=0 GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
export PATH="$TEST_DIR/bin:$PATH"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$AGENT_MSG_STATE_DIR" "$TEST_DIR/bin"
t() { tmux -u -L "${TEST_DIR##*/}" -f /dev/null "$@"; }
screen() { tmux -u -L "${TEST_DIR##*/}-screen" -f /dev/null "$@"; }
cleanup() {
  t kill-server 2>/dev/null || true
  screen kill-server 2>/dev/null || true
  node "$PROGRAM_DIR/daemon.mjs" stop >/dev/null 2>&1 || true
  rm -rf "$TEST_DIR"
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
for project in kernel buildroot extra manifest; do
  seed="$TEST_DIR/seed/$project"
  git init -q -b main "$seed"
  if [[ "$project" == manifest ]]; then
    cat >"$seed/default.xml" <<XML
<manifest>
  <remote name="local" fetch="file://$remotes/" />
  <default remote="local" revision="main" />
  <project name="kernel" />
  <project name="buildroot" />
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

# Verify the metadata separately so defaults in repo init cannot hide a missing field.
node --input-type=module - "$PROGRAM_DIR/repo.mjs" "$leader" "$mirror" "$url" <<'JS'
import assert from "node:assert/strict";
const [, , modulePath, root, mirror, url] = process.argv;
const { findWorkspace, readWorkspace, checkMirror } = await import(modulePath);
assert.equal(findWorkspace(root + "/kernel/src"), root);
const ws = await readWorkspace(root);
assert.equal(ws.problem, "");
assert.equal(ws.url, url);
assert.equal(ws.branch, "main");
assert.equal(ws.manifest, "default.xml");
assert.deepEqual(ws.localManifests, ["extra.xml"]);
assert.equal(checkMirror(root, url).ok, false);
assert.equal(checkMirror(mirror, url).ok, true);
const other = checkMirror(mirror, url + ".other");
assert.equal(other.ok, true);
assert.match(other.note, /同名项目/);
JS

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
wait_for() {
  local i
  for ((i=0; i<300; i++)); do
    [[ "$(view)" != *"$1"* ]] || return 0
    sleep 0.2
  done
  fail "'$1' did not appear: $(view)"
}
# Send SGR mouse events in pane coordinates. Pick the left action or the button on the right.
click() {
  local y x=3
  wait_for "$1"
  y="$(view | awk -v text="$1" 'index($0,text) {print NR; exit}')"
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
    if [[ "$width" == 36 && "$(view)" == *'📦 repo 工作区'*'🪞'* ]]; then
      rows="$(view | awk '/📦 repo 工作区/ { start = NR } /🪞/ && start { print NR - start; exit }')"
      ((rows <= 4)) || fail "the repo workspace takes $rows rows with its note at 36 columns: $(view)"
    fi
  done
  t resize-pane -t "$sidebar" -x 112
  sleep 1
}
proposal() {
  local output
  output="$(printf '{"team":"%s","goal":"测试隔离","members":[{"name":"开发","type":"claude","role":"改内核","dir":"%s/kernel/src"}]}' "$1" "$leader" |
    msg propose --from "$2")"
  expect "proposal" "$output" "Nothing is open yet"
  sidebar="$(t list-panes -t "$2" -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1==1 {print $2}')"
  t resize-pane -t "$sidebar" -x 112
  click 'Review' right
  wait_for '📦 repo 工作区'
  [[ "$(view)" != *'git 独立工作区'* ]] || fail "git isolation in a repo workspace"
  if [[ "$(view | grep -F '📦 repo 工作区')" != *'🟢 on'* ]]; then click '📦 repo 工作区'; fi
  wait_for '🪞'
  wait_for '.xml @ main' # default.xml, or boards/foo.xml at the end
  [[ "$(view)" != *file://* ]] || fail "the URL of the manifest is shown: $(view)"
}
select_mirror() {
  click '🪞'
  wait_for '🪞 选 repo 镜像'
  click 'Leader dir'
  click '🔼 ..'
  click "📁 $1"
  click 'Use this' right
  wait_for '📦 repo 工作区'
}
snapshot() {
  cat "$leader/.repo/manifest.xml"
  for project in kernel buildroot extra; do
    git -C "$leader/$project" status --porcelain
    git -C "$leader/$project" rev-parse HEAD
    git -C "$leader/$project" branch -avv
  done
}
before="$(snapshot)"
proposal 内核 %0
select_mirror leader
wait_for '普通 repo 工作区'
[[ "$(view)" != *'🚀 Open 2'* ]] || fail "ordinary workspace can be used as a mirror"
select_mirror empty
wait_for '不像 repo 镜像'
[[ "$(view)" != *'🚀 Open 2'* ]] || fail "empty mirror accepted"
select_mirror mirror
wait_for "$mirror"
wait_for 'Clear'
at_widths "a proposal in a repo workspace"
node -e '
const [file, url, dir] = process.argv.slice(1);
const s = require(file);
if (s.repoMirror !== dir || s.repoMirrors?.[url] !== dir) throw Error(JSON.stringify(s));
' "$XDG_CONFIG_HOME/agent-msg/team.json" "$url" "$mirror"

named() { t list-panes -a -F '#{pane_id} #{@team_name}:#{@pane_name}' | sed -n "s/ $1\$//p"; }
check_dir() {
  local pane
  pane="$(named "$1")"
  [[ -n "$pane" && "$(t display-message -p -t "$pane" '#{pane_current_path}')" == "$2" ]] || fail "$1 not in $2"
}
wait_team() {
  for ((i=0; i<300; i++)); do
    if [[ -n "$(named "$1:开发")" && -f "$TEST_DIR/args-$(named "$1:开发")" && -z "$(find "$AGENT_MSG_STATE_DIR/sync" -name '*.json')" ]]; then return 0; fi
    [[ "$(view)" != *' failed'* ]] || fail "$(view)"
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
  for project in kernel "${4:-buildroot}" extra; do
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
hold_sync 内核
wait_for 'Cancel'
expect "the work tree of a sync" "$(view)" '📂 '
[[ "$(view)" != *.sync.log* ]] || fail "a log while it syncs: $(view)"
at_widths "a sync card"
id="$(job_field id)"
base="$AGENT_MSG_STATE_DIR/workspaces/leader-$(node -p 'require("crypto").createHash("sha1").update(process.argv[1]).digest("hex").slice(0,8)' "$leader")"
tree="$base/内核"
[[ "$(job_field path)" == "$tree" && "$(job_field mirror)" == "$mirror" ]] || fail "wrong sync destination"
rm "$TEST_DIR/hold"
wait_team 内核
check_projects "$tree" 内核 mirror
check_dir 内核:开发 "$tree/kernel/src"
check_dir 内核:架构 "$tree"
developer="$(named 内核:开发)"
[[ "$(t display-message -p -t "$developer" '#{@team_id}')" == "$id" ]] || fail "sync job id changed"
[[ "$(t display-message -p -t "$developer" '#{@team_worktree}')" == "$leader‖$tree‖team/内核‖repo" ]] || fail "wrong worktree spec"
args="$(cat "$TEST_DIR/args-$developer")"
for word in 'repo 工作区' team/内核 'repo sync' 'repo upload' BR2_CCACHE_USE_BASEDIR 'make O=' local.mk; do
  expect "briefing" "$args" "$word"
done
expect "member test reporting" "$args" '注明提交号、每个测试的最后一行和退出码'
lead_args="$(cat "$TEST_DIR/args-$(named 内核:架构)")"
expect "lead briefing" "$lead_args" 'repo forall'
expect "lead test delegation" "$lead_args" '测试交给负责测试的成员跑'
for cache in dl ccache; do
  path="$XDG_CACHE_HOME/buildroot/$cache"
  [[ -d "$path" ]] && grep -Fxq "$path" "$TEST_DIR/args-$developer" || fail "missing Buildroot $path"
done
[[ "$(snapshot)" == "$before" && ! -e "$tree/extra/private" ]] || fail "leader changed or local files copied"

# Restoring must preserve local edits and branches, and never start a new sync.
cp "$TEST_DIR/calls" "$TEST_DIR/before-restore"
echo local >"$tree/kernel/change"
restore_team() {
  expect "restore" "$(msg team --from "$sidebar" restore "$id" 240 90)" '%0'
  wait_team 内核
  cmp "$TEST_DIR/calls" "$TEST_DIR/before-restore"
}
msg team --from "$sidebar" pause "$developer"
restore_team
check_dir 内核:开发 "$tree/kernel/src"
check_projects "$tree" 内核 mirror
[[ -f "$tree/kernel/change" ]] || fail "local change lost"
msg team --from "$sidebar" pause "$(named 内核:开发)"
rm -rf "$tree"
restore_team
check_dir 内核:开发 "$leader"
check_dir 内核:架构 "$leader"
notice '不在了'
check_restored_briefing() {
  local restored roster
  restored="$(cat "$TEST_DIR/args-$(named "内核:$1")")"
  expect 'restore warning' "$restored" '先不要改文件'
  [[ "$restored" != *'独立的 repo 工作区'* ]] || fail "briefing still claims isolation"
  roster="$(awk -v heading="$2：" '$0 == heading { found=1; next } found && !/^- / { exit } found { print }' <<<"$restored")"
  expect "$1: $2" "$roster" "- $3"
  [[ "$roster" != *"- $1"* ]] || fail "$1 listed as own teammate: $roster"
}
check_restored_briefing 开发 团队其他人 架构
check_restored_briefing 架构 你的组员 开发
expect 'retained spec' "$(t display-message -p -t "$(named 内核:开发)" '#{@team_worktree}')" "$tree‖team/内核‖repo"
[[ ! -e "$tree" && -z "$(find "$base" -mindepth 1 -type d)" ]] || fail "workspace recreated"
msg team --from "$sidebar" pause "$(named 内核:开发)"

# The previous choice is shown again. Moving a remote makes real repo sync fail.
proposal 失败组 %0
wait_for "$mirror"
click 'Clear' right
wait_for '镜像 none'
# Choosing the starting directory explicitly is different from going back.
click '🪞'
wait_for "$mirror"
click 'Use this' right
wait_for 'Clear'
click 'Clear' right
wait_for '镜像 none'
mv "$remotes/extra.git" "$remotes/hidden.git"
click '🚀 Open 2' right
wait_for ' failed'
wait_for 'Close'
at_widths "a failed sync"
mv "$remotes/hidden.git" "$remotes/extra.git"
job="$(find "$AGENT_MSG_STATE_DIR/sync" -name '*.json')"
[[ "$(job_field status)" == failed && -s "$(job_field log)" ]] || fail "missing failure or log"
reason="$(job_field error)"
[[ -n "$reason" ]] || fail "no failure reason"
shown="$(node -e 'console.log(process.argv[1].replace(/^(?:repo \S+ (?:失败|没能运行)(?:（[^）]*）)?：\s*|(?:fatal|error):\s*)+/i, ""))' "$reason")"
expect "sidebar failure" "$(view)" "❌ ${shown:0:12}"
for prefix in 'repo sync 失败' 'fatal:' 'error:'; do
  [[ "$(view)" != *"$prefix"* ]] || fail "the reason has '$prefix': $(view)"
done
rows="$(view | awk '/❌ / { start = NR } /📂 / && start { print NR - start; exit }')"
((rows <= 3)) || fail "the reason has $rows rows: $(view)"
expect "the log of a failure" "$(view)" '.sync.log'

notice '同步失败'
[[ -z "$(named 失败组:架构)$(named 失败组:开发)" ]] || fail "failed team opened"
close_job() {
  click 'Close' right
  for ((i=0; i<100; i++)); do
    [[ -e "$job" || "$(view)" == *"$1"* ]] || return 0
    sleep 0.2
  done
  fail "job still visible: $(view)"
}
close_job ' failed'

# Without colors, buttons and switches are in brackets, and clicks on them work the same.
t set-environment -g NO_COLOR 1
t kill-pane -t "$sidebar" # the proposal opens it again
proposal 取消组 %0
wait_for '[🟢 on]'
wait_for '[Clear]' # the mirror chosen before
click '🪞' right
wait_for '镜像 none'
[[ "$(view | grep -F '🪞')" == *'[Pick]'* ]] || fail "no [Pick] for the mirror: $(view)"
[[ "$(t capture-pane -e -p -t "$sidebar")" != *[34]8\;[25]\;* ]] || fail "colors with NO_COLOR: $(t capture-pane -e -p -t "$sidebar" | head -n 5 | cat -v)"
aligned "a proposal without colors"
click '🪞' right # the Pick of the mirror; members have one, too
wait_for '🪞 选 repo 镜像'
click '🔙 Back'
wait_for '镜像 none'
hold_sync 取消组
wait_for '[Cancel]'
aligned "a sync card without colors"
first_job="$job"
first_child="$(cat "$TEST_DIR/sync.pid")"
[[ "$(job_field path)" == "$base/取消组" ]] || fail "unexpected first workspace"
# Approve the same name while its first sync is still pending. Both workspaces
# must exist independently, and canceling the second must leave the first alive.
proposal 取消组 %0
hold_sync 取消组 "${first_job##*/}"
[[ "$(job_field path)" == "$base/取消组-2" && -d "$base/取消组/.repo" && -d "$base/取消组-2/.repo" ]] || fail "workspace collision"
second_id="$(job_field id)"
msg team --from "$sidebar" cancel "$second_id"
[[ "$(job_field status)" == canceled ]] || fail "second sync not canceled"
msg team --from "$sidebar" cancel "$second_id"
job="$first_job"
for ((i=0; i<100; i++)); do
  [[ "$(view)" == *已取消* ]] || break
  sleep 0.1
done
worker="$(job_field pid)"
child="$first_child"
kill -0 "$worker" && kill -0 "$child" || fail "no active sync"
click 'Cancel' right
wait_for '🚫 已取消'
[[ "$(job_field status)" == canceled ]] || fail "cancel not persisted"
for pid in "$worker" "$child"; do
  for ((i=0; i<50; i++)); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
  done
  if kill -0 "$pid" 2>/dev/null; then fail "sync pid $pid survived"; fi
done
rm "$TEST_DIR/hold"
[[ -z "$(named 取消组:架构)$(named 取消组:开发)" ]] || fail "canceled team opened"
close_job '已取消'
t set-environment -gu NO_COLOR

# Old repo releases linked directly to a manifest. Only boards/foo.xml checks
# buildroot out under board/, so falling back to default.xml is observable.
[[ "$(snapshot)" == "$before" ]] || fail "leader changed"
ln -sf manifests/boards/foo.xml "$leader/.repo/manifest.xml"
before="$(snapshot)"

# A project is a Git repository too. The outer repo workspace takes precedence.
sub="$(t new-window -P -F '#{pane_id}' -t work: -c "$leader/kernel/src" 'exec /bin/bash -ic claude')"
sleep 1
proposal 全量 "$sub"
if [[ "$(view)" == *Clear* ]]; then click 'Clear' right; fi
wait_for '镜像 none'
click '🚀 Open 2' right
wait_team 全量
check_projects "$base/全量" 全量 none board/buildroot
grep -Fq 'boards/foo.xml' "$base/全量/.repo/manifest.xml" || fail "nested manifest not selected"
check_dir 全量:架构 "$base/全量/kernel/src"
[[ "$(readlink "$leader/.repo/manifest.xml")" == manifests/boards/foo.xml ]] || fail "manifest link changed"
[[ "$(snapshot)" == "$before" ]] || fail "leader changed"

echo "agent-msg repo tests passed"
