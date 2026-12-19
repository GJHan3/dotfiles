#!/usr/bin/env bash
# Run the user-facing demo entirely inside the fixture's temporary HOME and private tmux.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/repo-fixture.bash"
export REPO_DEMO_DIR="$TEST_DIR/repo-demo" AGENT_MSG_GIT_REPO="$source_dir" GIT_ALLOW_PROTOCOL=file
workspace="$REPO_DEMO_DIR/workspace"
demo_mirror="$REPO_DEMO_DIR/mirror"
output="$TEST_DIR/demo-output"
demo() {
  local code=0
  "$PROGRAM_DIR/repo-demo.sh" "$@" </dev/null >"$TEST_DIR/result" 2>&1 || code=$?
  cat "$TEST_DIR/result" >>"$output"
  cat "$TEST_DIR/result"
  return "$code"
}
refused() {
  local code=0
  demo "$@" || code=$?
  [[ "$code" == 1 ]] || fail "expected refusal of $*, got $code"
}
# Compare contents, including hidden files and symlinks, without following the
# team's references back into the mirror that clean is supposed to remove.
fingerprint() {
  node - "$@" <<'JS'
const fs = require("fs"), hash = require("crypto").createHash("sha256");
function add(path) {
  const stat = fs.lstatSync(path);
  hash.update(JSON.stringify([path, stat.mode]));
  if (stat.isSymbolicLink()) hash.update(fs.readlinkSync(path));
  else if (stat.isDirectory()) for (const name of fs.readdirSync(path).sort()) add(path + "/" + name);
  else if (stat.isFile()) hash.update(fs.readFileSync(path));
}
process.argv.slice(2).forEach(add);
console.log(hash.digest("hex"));
JS
}
mkdir "$REPO_DEMO_DIR"
echo keep >"$REPO_DEMO_DIR/unrelated"
refused setup
refused clean --yes
[[ "$(cat "$REPO_DEMO_DIR/unrelated")" == keep && ! -e "$REPO_DEMO_DIR/.repo-demo" ]] || fail "unmarked directory changed"
rm "$REPO_DEMO_DIR/unrelated"
rmdir "$REPO_DEMO_DIR"

before="$(fingerprint "$HOME/.gitconfig")"
start=$SECONDS
demo setup
elapsed=$((SECONDS - start))
size="$(du -sk "$REPO_DEMO_DIR" | awk '{print $1}')"
echo "setup: $elapsed seconds, $size KiB"
((size > 0 && size < 200 * 1024)) || fail "unexpected demo size"
[[ -f "$REPO_DEMO_DIR/.repo-demo" && -d "$workspace/.repo" ]] || fail "incomplete demo"
echo keep >"$workspace/kernel-demo/untracked"
demo setup
expect "repeat setup" "$(cat "$TEST_DIR/result")" '已经建好'
[[ -f "$workspace/kernel-demo/untracked" ]] || fail "repeat setup replaced workspace"
demo status
status="$(cat "$TEST_DIR/result")"
for part in remotes mirror workspace; do
  count=7
  [[ "$part" != remotes ]] || count=8 # includes manifest.git
  [[ "$(LC_ALL=C awk -v part="$part" '$1==part {print $2}' <<<"$status")" == "$count" ]] || fail "wrong count for $part: $status"
done
for path in kernel-demo buildroot-demo app lib docs board/foo tools; do
  grep -Eq "^[[:space:]]+${path}[[:space:]]+[^[:space:]]" <<<"$status" || fail "missing status for $path"
done
[[ "$(fingerprint "$HOME/.gitconfig")" == "$before" ]] || fail "global git config changed"

set_repo_root '~/demo teams'
owner="$(t new-window -P -F '#{pane_id}' -t work: -c "$workspace/kernel-demo" 'exec /bin/bash -ic claude')"
sleep 1
propose_demo() {
  printf '{"team":"%s","goal":"验证演示","members":[{"name":"开发","type":"claude","dir":"%s/buildroot-demo","role":"构建"}]}' "$1" "$workspace" |
    msg propose --from "$owner"
  sidebar="$(t list-panes -t "$owner" -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1==1 {print $2}')"
  t resize-pane -t "$sidebar" -x 112
  wait_for "New team $1"
  click Review right
  expect_repo_default
  wait_for '🪞'
}
propose_demo 演示
wait_for '🪞 none'
click '🪞'
wait_for 'Use this'
click '🔼 ..'
click '📁 mirror'
click 'Use this' right
wait_for "$demo_mirror"
# The first directory belongs to the built-in architect.
click '│ 📂'
click '📁 drivers'
click 'Use this' right
hold_sync 演示
id="$(job_field id)"
tree="$(job_field path)"
[[ "$tree" == "$HOME/demo teams"/workspace-*/演示 ]] || fail "wrong demo destination: $tree"
[[ "$(job_field mirror)" == "$demo_mirror" ]] || fail "wrong mirror"
wait_for '📂 '
rm "$TEST_DIR/hold"
wait_team 演示
check_members() {
  local name project path args
  check_dir 演示:架构 "$tree/kernel-demo/drivers"
  check_dir 演示:开发 "$tree/buildroot-demo"
  for name in 架构 开发; do
    args="$TEST_DIR/args-$(named "演示:$name")"
    for path in "$HOME/demo teams/buildroot/dl" "$HOME/demo teams/buildroot/ccache"; do
      [[ -d "$path" ]] && grep -Fxq "$path" "$args" || fail "$name missing $path"
    done
  done
  for project in kernel-demo buildroot-demo app lib docs boards/foo tools; do
    to=board/ # in a variable: bash 3.2 would keep the backslash of "\/" here
    path="$tree/${project/boards\//$to}"
    [[ "$(git -C "$path" branch --show-current)" == team/演示 ]] || fail "wrong branch in $project"
    grep -Fxq "$demo_mirror/$project.git/objects" "$path/.git/objects/info/alternates" || fail "wrong alternate in $project"
  done
}
check_members
[[ ! -e "$tree/kernel-demo/untracked" ]] || fail "leader changes copied"
# Exercise the sample build in the team's own output directory.
build="$tree/buildroot-demo"
export BR2_DL_DIR="$HOME/demo teams/buildroot/dl" BR2_CCACHE_DIR="$HOME/demo teams/buildroot/ccache"
make -C "$build" O=output/demo help >>"$output"
make -C "$build" O=output/demo foo_defconfig >>"$output"
make -C "$build" O=output/demo >>"$output"
for flag in BR2_CCACHE BR2_CCACHE_USE_BASEDIR; do
  grep -Fxq "$flag=y" "$build/output/demo/.config" || fail "missing $flag"
done
[[ -n "$(find "$build/output/demo/images" -type f)" && ! -e "$workspace/buildroot-demo/output/demo" ]] || fail "unexpected build output"
cp "$TEST_DIR/calls" "$TEST_DIR/before-restore"
msg team --from "$sidebar" pause "$(named 演示:开发)"
[[ -z "$(named 演示:架构)$(named 演示:开发)" ]] || fail "members not paused"
expect restore "$(msg team --from "$sidebar" restore "$id" 240 90)" "$owner"
wait_team 演示
check_members
cmp "$TEST_DIR/before-restore" "$TEST_DIR/calls"

# Old and new roots must both be found after the setting changes.
set_repo_root '~/other teams'
propose_demo 中止
wait_for "$demo_mirror"
hold_sync 中止
canceled="$(job_field path)"
[[ "$canceled" == "$HOME/other teams"/workspace-*/中止 ]] || fail "wrong second destination: $canceled"
click Cancel right
wait_for '🚫 canceled'
[[ "$(job_field status)" == canceled && -z "$(named 中止:架构)$(named 中止:开发)" ]] || fail "cancel failed"
close_job ' canceled'
rm "$TEST_DIR/hold"
msg team --from "$sidebar" pause "$(named 演示:开发)"
demo status
for directory in "$tree" "$canceled"; do
  expect "team status" "$(cat "$TEST_DIR/result")" "$directory"
done

config="$XDG_CONFIG_HOME/agent-msg"
before="$(fingerprint "$tree" "$canceled" "$config")"
cat "$REPO_DEMO_DIR/.setup.log" >>"$output"
echo keep >"$REPO_DEMO_DIR/my notes.txt"
refused clean
for directory in "$tree" "$canceled"; do
  expect "manual deletion" "$(cat "$TEST_DIR/result")" "rm -rf -- '$directory' '$directory.sync.log'"
done
grep -Eq 'my notes[.]txt.*（不是演示建的）' "$TEST_DIR/result" || fail "clean did not identify the user's file"
[[ "$(cat "$REPO_DEMO_DIR/my notes.txt")" == keep ]] || fail "clean removed the user's file without confirmation"
[[ -d "$workspace" && -d "$demo_mirror" ]] || fail "cleaned without --yes"
demo clean --yes
[[ ! -e "$REPO_DEMO_DIR" ]] || fail "demo remains"
[[ "$(fingerprint "$tree" "$canceled" "$config")" == "$before" ]] || fail "team files or settings changed"
for file in "$output" "$TEST_DIR/calls" "$tree.sync.log" "$canceled.sync.log"; do
  [[ -s "$file" ]] || fail "missing $file"
  if grep -Ei 'https?://|ssh://|git@|repo[[:space:]]+upload|gerrit' "$file"; then fail "external reference in $file"; fi
done
echo "agent-msg repo-demo tests passed"
