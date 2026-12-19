#!/usr/bin/env bash
# Real repo, local remotes and simulated agents: the main path of a repo team, from the proposal
# to restoring it. The setup is in repo-fixture.bash.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/repo-fixture.bash"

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
assert.match(checkMirror(root, url).note, /普通 repo 工作区/);
assert.equal(checkMirror(mirror, url).kind, "mirror");
assert.equal(checkMirror(mirror, url).ok, true);
const other = checkMirror(mirror, url + ".other");
assert.equal(other.ok, true);
assert.match(other.note, /同名项目/);
JS

# A valid manifest alone does not mean any project objects are available.
mkdir "$TEST_DIR/unsynced"
(
  cd "$TEST_DIR/unsynced"
  repo init -q --mirror --repo-url="$source_dir" --repo-rev="$revision" --no-repo-verify -u "$url" -b main </dev/null
)
before="$(snapshot)"
proposal 内核 %0
click '🪞'
wait_for 'Use this'
click 'Leader dir'
click '🔼 ..'
expect "synced mirror marked" "$(view | grep -E ' mirror *$')" '🪞'
for name in leader empty unsynced; do
  expect "ordinary directory" "$(view | grep -E " $name *$")" "📁 $name"
  [[ "$(view | grep -E " $name *$")" != *'🪞'* ]] || fail "unsynced reference marked"
done
click '📁 unsynced'
click 'Use this' right
expect "init without sync" "$(view)" '镜像里还没有项目，请先 repo sync'
expect "unsynced not chosen" "$(view)" 'Use this'
click '🔼 ..'
click '📁 empty'
click 'Use this' right
expect "empty directory rejected" "$(view)" '不是 repo 镜像'
expect "still browsing" "$(view)" 'Use this'
click '🔼 ..'
click '📁 mirror'
click 'Use this' right
wait_for "$mirror"
wait_for 'Clear'
at_widths "a proposal in a repo workspace"
node -e '
const [file, url, dir] = process.argv.slice(1);
const s = require(file);
if (s.repo?.last !== dir || s.repo.mirrors?.[url]?.path !== dir || "kind" in s.repo.mirrors[url]) throw Error(JSON.stringify(s));
' "$XDG_CONFIG_HOME/agent-msg/team.json" "$url" "$mirror"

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
[[ "$(t display-message -p -t "$developer" '#{@team_worktree}')" == "${leader}‖${tree}‖team/内核‖repo" ]] || fail "wrong worktree spec"
args="$(cat "$TEST_DIR/args-$developer")"
for word in 'repo 工作区' team/内核 'repo sync' 'repo upload' BR2_CCACHE_USE_BASEDIR 'make O=' local.mk; do
  expect "briefing" "$args" "$word"
done
expect "member test reporting" "$args" '注明提交号、每个测试的最后一行和退出码'
lead_args="$(cat "$TEST_DIR/args-$(named 内核:架构)")"
expect "lead briefing" "$lead_args" 'repo forall'
expect "lead test delegation" "$lead_args" '测试交给负责测试的成员跑'
# #886: teams run only the tests related to their change; the full suite runs once after integration.
expect "member test scope" "$args" '只跑和本次改动相关的测试'
expect "lead test scope" "$lead_args" '只跑和本次改动相关的测试'
expect "lead full suite" "$lead_args" '全套测试只在集成合并后跑一次'
for cache in dl ccache; do
  path="$AGENT_MSG_STATE_DIR/workspaces/buildroot/$cache"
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
  roster="$(LC_ALL=C awk -v heading="$2：" '$0 == heading { found=1; next } found && !/^- / { exit } found { print }' <<<"$restored")"
  expect "$1: $2" "$roster" "- $3"
  [[ "$roster" != *"- $1"* ]] || fail "$1 listed as own teammate: $roster"
}
check_restored_briefing 开发 团队其他人 架构
check_restored_briefing 架构 你的组员 开发
expect 'retained spec' "$(t display-message -p -t "$(named 内核:开发)" '#{@team_worktree}')" "${tree}‖team/内核‖repo"
[[ ! -e "$tree" && -z "$(find "$base" -mindepth 1 -type d)" ]] || fail "workspace recreated"
msg team --from "$sidebar" pause "$(named 内核:开发)"

# The previous choice is shown again. Moving a remote makes real repo sync fail.
proposal 失败组 %0
expect "saved mirror on first draw" "$(view | grep -F '🪞')" "$mirror"
wait_for "$mirror"
click 'Clear' right
wait_for '🪞 none'
# Choosing the starting directory explicitly is different from going back.
click '🪞'
wait_for "$mirror"
click 'Use this' right
wait_for 'Clear'
click 'Clear' right
wait_for '🪞 none'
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
expect "sidebar failure" "$(cards)" "❌ ${shown:0:12}"
for prefix in 'repo sync 失败' 'fatal:' 'error:'; do
  [[ "$(cards)" != *"$prefix"* ]] || fail "the reason has '$prefix': $(view)"
done
rows="$(cards | awk '/❌ / { start = NR } /📂 / && start { print NR - start; exit }')"
((rows <= 3)) || fail "the reason has $rows rows: $(view)"
expect "the log of a failure" "$(view)" '.sync.log'

notice '同步失败'
[[ -z "$(named 失败组:架构)$(named 失败组:开发)" ]] || fail "failed team opened"
close_job ' failed'

# Without colors, buttons and switches are in brackets, and clicks on them work the same.
t set-environment -g NO_COLOR 1
t kill-pane -t "$sidebar" # the proposal opens it again
proposal 取消组 %0
wait_for '[🟢 on]'
wait_for '[Clear]' # the mirror chosen before
click '🪞' right
wait_for '🪞 none'
[[ "$(view | grep -F '🪞')" == *'[Pick]'* ]] || fail "no [Pick] for the mirror: $(view)"
[[ "$(t capture-pane -e -p -t "$sidebar")" != *[34]8\;[25]\;* ]] || fail "colors with NO_COLOR: $(t capture-pane -e -p -t "$sidebar" | head -n 5 | cat -v)"
aligned "a proposal without colors"
click_action '🪞' Pick
wait_for 'Use this'
click '🔙 Back'
wait_for '🪞 none'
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
  [[ "$(cards)" == *canceled* ]] || break
  sleep 0.1
done
worker="$(job_field pid)"
child="$first_child"
kill -0 "$worker" && kill -0 "$child" || fail "no active sync"
click 'Cancel' right
wait_for '🚫 canceled'
[[ "$(cards)" != *'working…'* ]] || fail "canceled card still shows working…: $(view)"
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
close_job 'canceled'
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
wait_for '🪞 none'
click '🚀 Open 2' right
wait_team 全量
check_projects "$base/全量" 全量 none "kernel board/buildroot"
grep -Fq 'boards/foo.xml' "$base/全量/.repo/manifest.xml" || fail "nested manifest not selected"
check_dir 全量:架构 "$base/全量/kernel/src"
[[ "$(readlink "$leader/.repo/manifest.xml")" == manifests/boards/foo.xml ]] || fail "manifest link changed"
[[ "$(snapshot)" == "$before" ]] || fail "leader changed"

echo "agent-msg repo tests passed"
