#!/usr/bin/env bash
# Migrate existing mirrors and verify the mirror instructions for normal repo clients.
set -euo pipefail
unset NO_COLOR
source "$(dirname "${BASH_SOURCE[0]}")/repo-fixture.bash"
settings="$XDG_CONFIG_HOME/agent-msg/team.json"
mkdir -p "$(dirname "$settings")"
node --input-type=module - "$PROGRAM_DIR/repo-settings.mjs" "$settings" "$url" "$mirror" <<'JS'
import assert from "node:assert/strict";
import fs from "node:fs";
const [modulePath, file, url, mirror] = process.argv.slice(2);
const {readRepoSettings, saveRepoSettings} = await import(modulePath);
const {workspaces} = readRepoSettings();
assert.equal(workspaces.source, "default");
const old = {access:"ask", repoMirror:mirror, repoMirrors:{[url]:mirror, "old.xml":"~/gone", "other.xml":"~/missing"}};
fs.writeFileSync(file, JSON.stringify(old));
const read = () => JSON.parse(fs.readFileSync(file));
assert.equal(readRepoSettings().last, mirror);
assert.equal(readRepoSettings().mirrors[url].path, mirror);
assert.deepEqual(read(), old);
saveRepoSettings({workspaces:"~/teams"});
assert.deepEqual(readRepoSettings().workspaces, {value:"~/teams", source:"set"});
const {repo, ...rest} = read();
assert.deepEqual(rest, old);
assert.equal(repo.last, mirror);
assert.equal(repo.mirrors[url].path, mirror);
assert.ok(!("buildroot" in repo || "isolate" in repo || "noMirror" in repo));
JS
mkdir "$TEST_DIR/second"
init_workspace "$TEST_DIR/second" --mirror
proposal 迁移 %0
expect "old mirror" "$(view | grep -F '🪞')" "$mirror"
click Refuse
click '🔧 Settings' right
wait_for '📦 Repo'
click_action Mirrors Open
wait_for 'Clear bad'
expect "valid mirror" "$(view)" "✅ $mirror"
expect "invalid path" "$(view)" '❌'
click 'Clear bad' right
[[ "$(view)" != *'Clear bad'* && "$(view)" == *"$mirror"* ]] || fail "Clear bad removed the wrong entries"
click_action Change Change
wait_for 'Use this'
click '🔼 ..'
click '📁 second'
click 'Use this' right
wait_for "$TEST_DIR/second"
at_widths "mirror list"
click_action Change Clear
node --input-type=module - "$PROGRAM_DIR/repo-settings.mjs" "$settings" "$url" "$mirror" <<'JS'
import assert from "node:assert/strict";
import fs from "node:fs";
const [modulePath, file, url, mirror] = process.argv.slice(2);
const {readRepoSettings} = await import(modulePath);
const saved = JSON.parse(fs.readFileSync(file));
assert.equal(saved.repoMirror, mirror);
assert.equal(saved.repoMirrors[url], mirror);
for (const key of [url, "old.xml", "other.xml"]) {
  assert.equal(saved.repo.mirrors[key].path, "");
  assert.equal(readRepoSettings().mirrors[key].path, "");
}
JS
click '🔙 Back'
click '🔙 Back'

proposal 清除 %0
expect "cleared legacy entry" "$(view | grep '🪞')" 'none'
[[ "$(view)" != *"Use leader ws"* ]] || fail "unexpected leader shortcut"
click Refuse

# A pre-existing record for an ordinary workspace offers instructions, never silent reuse.
node - "$settings" "$url" "$leader" <<'JS'
const fs = require("node:fs");
const [file, url, leader] = process.argv.slice(2);
const s = require(file);
delete s.repo.mirrors[url];
s.repoMirrors[url] = leader;
fs.writeFileSync(file, JSON.stringify(s));
JS
recipe() {
  local ws="$1" target="$HOME/mirror/${1##*/}" init
  init="repo init --mirror -u '$url' -b 'main' -m 'default.xml'"
  case "${ws##*/}" in
    worktree) init="repo init --mirror -u '$url.other' -b 'board' -m 'boards/foo.xml' -g '$groups'" ;;
    partial|depth) expect "full download" "$(view | tr -d "[:space:]")" "从服务器完整下载" ;;
  esac
  case "${ws##*/}" in
    partial|depth) ;;
    *) init="$init --reference='$ws' --dissociate" ;;
  esac
  click_action Copy Copy
  wait_for 'Copied'
  local expected="mkdir -p '$target' && cd '$target'
$init
repo sync -j8"
  [[ "$(t show-buffer)" == "$expected" ]] || fail "wrong recipe for $ws: $(t show-buffer)"
  [[ ! -e "$target" ]] || fail "executed the mirror recipe"
  click '🔙 Back'
}
show_recipe() {
  wait_for 'How to mirror'
  click_action 'How to mirror' 'How to mirror'
  wait_for 'repo init --mirror'
  recipe "$1"
}
proposal 失效 %0
expect "stale saved workspace" "$(view)" "这是普通 repo 工作区"
show_recipe "$leader"
hold_sync 失效
[[ -z "$(job_field mirror)" ]] || fail "used an invalid saved mirror"
tree="$(job_field path)"
rm "$TEST_DIR/hold"
wait_team 失效
check_projects "$tree" 失效 none
msg team --from "$sidebar" pause "$(named 失效:开发)"
click '🔧 Settings' right
wait_for '📦 Repo'
click_action Mirrors Open
wait_for '❌'
show_recipe "$leader"
click_action "How to mirror" Clear
click '🔙 Back'
click '🔙 Back'

# Ensure the server supports filtering and there is history to omit.
for project in kernel buildroot extra; do
  remote="$remotes/$project.git"
  git -C "$remote" config uploadpack.allowFilter true
  git -C "$remote" config uploadpack.allowAnySHA1InWant true
  seed="$TEST_DIR/seed/$project"
  echo new >>"$seed/src/file"
  git -C "$seed" commit -qam second
  git -C "$remote" fetch -q "$seed" main:main
done
proposal 选择 %0
wait_for '🪞 none'
click '🪞'
wait_for 'Use this'
click 'Leader dir'
for name in leader worktree partial depth; do
  dir="$TEST_DIR/$name"
  [[ "$name" == leader ]] || mkdir "$dir"
  case "$name" in
    worktree)
      init_workspace "$dir" --worktree -m boards/foo.xml -g default,chip
      config="$dir/.repo/manifests.git/config"
      git config -f "$config" remote.origin.url "$url.other"
      git config -f "$config" branch.default.merge refs/heads/board
      groups="$(git config -f "$config" manifest.groups)"
      [[ "$groups" == default,chip* ]] || fail "unexpected groups: $groups"
      touch "$dir/.repo/manifests.git/index.lock" ;;
    partial)
      init_workspace "$dir" --partial-clone --clone-filter=blob:none
      git -C "$dir/kernel" rev-list --objects --all --missing=print | grep '^?' || fail "not partial" ;;
    depth)
      init_workspace "$dir" --depth=1
      [[ "$(git -C "$dir/kernel" rev-parse --is-shallow-repository)" == true ]] || fail "not shallow" ;;
  esac
  click '🔼 ..'
  click "📁 $name"
  click 'Use this' right
  expect "rejected $name" "$(view)" '这是普通 repo 工作区，不能当镜像'
  expect "still browsing" "$(view)" 'Use this'
  case "$name" in
    worktree)
      expect "lock" "$(view)" "可能正在 sync"
      expect "different manifest" "$(view)" "manifest 地址和领导的不同" ;;
    partial|depth) expect "thin workspace" "$(view)" 'partial/浅克隆' ;;
  esac
  [[ "$(view | grep 'How to mirror')" =~ ^[[:space:]]+How ]] || fail "missing right-side action"
  show_recipe "$dir"
  wait_for 'Use this'
done
# Unlike a stale saved entry, a choice made in this draft must not silently fall back.
click '🔼 ..'
click '📁 second'
click 'Use this' right
wait_for '🚀 Open 2'
mv "$TEST_DIR/second" "$TEST_DIR/moved"
sleep 5 # checkMirror caches its result for five seconds.
t resize-pane -t "$sidebar" -x 100
wait_for '镜像不对'
[[ "$(view)" != *"🚀 Open 2"* ]] || fail "Open enabled for a bad explicit choice"
click '🚀 Open' right
expect "proposal still pending" "$(view)" '镜像不对'
[[ -z "$(named 选择:开发)" && -z "$(find "$HOME/teams" -name 选择)" ]] || fail "bad choice opened"
click Refuse
echo "agent-msg repo-reference tests passed"
