#!/usr/bin/env bash
# Validate a destination before spending disk space, then build actual repo teams.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/repo-fixture.bash"

hash="$(node -p 'require("crypto").createHash("sha1").update(process.argv[1]).digest("hex").slice(0,8)' "$leader")"
group="leader-$hash"
list="$AGENT_MSG_STATE_DIR/repo-workspaces.list"
git init -q "$HOME/git"
git -C "$HOME/git" commit -qm initial --allow-empty
git -C "$HOME/git" worktree add -q --detach "$HOME/linked"
node --input-type=module - "$PROGRAM_DIR/repo.mjs" "$leader" "$group" "$PROGRAM_DIR/repo-settings.mjs" <<'JS'
import assert from "node:assert/strict";
import fs from "node:fs";
const [modulePath, leader, group, settingsPath] = process.argv.slice(2);
const {workspaceRoot, checkWorkspaceRoot, previewWorkspace, workspacePath, LOW_SPACE} = await import(modulePath);
const {HOME:home, AGENT_MSG_STATE_DIR:state} = process.env;
assert.equal(LOW_SPACE, 20 * 2 ** 30);
assert.deepEqual(workspaceRoot(), {source:"default", path:state + "/workspaces", problem:""});
assert.equal(previewWorkspace(leader, "测试").path, state + "/workspaces/" + group + "/测试");
assert.ok(!fs.existsSync(state + "/workspaces"));
fs.symlinkSync(home, state + "/alias");
fs.symlinkSync(leader, state + "/inside");
fs.writeFileSync(home + "/file", "");
fs.mkdirSync(home + "/locked", {mode:0o555});
const invalid = ["relative", "~/line\nbreak", "/", home, "~", state + "/alias", state + "/inside/sub", "~/git/sub", "~/linked/sub",
  leader + "/new/path", home + "/file", home + "/locked", home + "/locked/sub"];
for (const input of invalid) {
  const result = checkWorkspaceRoot(input);
  assert.equal(result.ok, false, input);
  assert.match(result.note, /[\u4e00-\u9fff]/, input);
}
const input = "~/新目录/build here";
assert.ok(checkWorkspaceRoot(input).ok);
assert.ok(!fs.existsSync(home + "/新目录"));
const saved = checkWorkspaceRoot(input, {create:true});
assert.equal(saved.path, home + "/新目录/build here");
assert.equal(fs.statSync(saved.path).mode & 0o777, 0o700);
process.env.AGENT_MSG_REPO_WORKSPACES = "invalid";
assert.equal(workspaceRoot().source, "env");
assert.ok(workspaceRoot().problem);
assert.ok(previewWorkspace(leader, "测试").problem);
assert.throws(() => workspacePath(leader, "测试"));
assert.ok(!fs.existsSync(state + "/workspaces"));
const {buildrootDirs, oldBuildrootCache} = await import(settingsPath);
assert.deepEqual(buildrootDirs(), {dl:state + "/workspaces/buildroot/dl", ccache:state + "/workspaces/buildroot/ccache"});
// Only nonempty old caches whose destinations are empty need migration.
const old = process.env.XDG_CACHE_HOME + "/buildroot";
for (const key of ["dl","ccache"]) {
  fs.mkdirSync(old + "/" + key, {recursive:true});
  fs.writeFileSync(old + "/" + key + "/keep", "archive");
}
fs.mkdirSync(buildrootDirs().dl, {recursive:true});
fs.writeFileSync(buildrootDirs().dl + "/cached", "existing");
const migration = oldBuildrootCache();
assert.equal(migration.from, old);
assert.ok(migration.command.includes(old + "/ccache"));
assert.ok(!migration.command.includes(old + "/dl"));
assert.equal(fs.readFileSync(old + "/ccache/keep", "utf8"), "archive");
JS

set_repo_root '~/团队目录'
node --input-type=module - "$PROGRAM_DIR/repo.mjs" "$leader" "$group" <<'JS'
import assert from "node:assert/strict";
import fs from "node:fs";
const [modulePath, leader, group] = process.argv.slice(2);
const {workspaceRoot, previewWorkspace} = await import(modulePath);
const path = process.env.HOME + "/团队目录";
process.env.AGENT_MSG_REPO_WORKSPACES = "";
assert.deepEqual(workspaceRoot(), {source:"settings", path, problem:""});
const preview = previewWorkspace(leader, "旧组");
assert.equal(preview.path, path + "/" + group + "/旧组");
assert.equal(preview.problem, "");
assert.ok(preview.free === null || preview.free > 0);
assert.ok(!fs.existsSync(path));
JS
proposal 旧组 %0
click '🚀 Open 2' right
wait_team 旧组
old="$HOME/团队目录/$group/旧组"
check_dir 旧组:开发 "$old/kernel/src"
check_cache 旧组:开发 "$HOME/团队目录/buildroot/dl" "$HOME/团队目录/buildroot/ccache"
dev="$(named 旧组:开发)"
id="$(t display-message -p -t "$dev" '#{@team_id}')"
msg team --from "$sidebar" pause "$dev"
set_repo_root '~/changed'
cp "$TEST_DIR/calls" "$TEST_DIR/pre-restore"
msg team --from "$sidebar" restore "$id" 240 90
wait_team 旧组
check_dir 旧组:开发 "$old/kernel/src"
cmp "$TEST_DIR/pre-restore" "$TEST_DIR/calls"
[[ ! -e "$HOME/changed/$group" ]] || fail "moved a restored team"
check_cache 旧组:开发 "$HOME/changed/buildroot/dl" "$HOME/changed/buildroot/ccache"
msg team --from "$sidebar" pause "$(named 旧组:开发)"

# Two different leaders can have outstanding proposals and approve both at once.
export AGENT_MSG_REPO_WORKSPACES="$HOME/override"
t set-environment -g AGENT_MSG_REPO_WORKSPACES "$AGENT_MSG_REPO_WORKSPACES"
node --input-type=module - "$PROGRAM_DIR/repo.mjs" <<'JS'
import assert from "node:assert/strict";
const {workspaceRoot} = await import(process.argv[2]);
assert.deepEqual(workspaceRoot(), {source:"env", path:process.env.AGENT_MSG_REPO_WORKSPACES, problem:""});
JS
other="$(t new-window -P -F '#{pane_id}' -t work: -c "$leader" 'exec /bin/bash -ic claude')"
sleep 1
request_team() {
  local response
  response="$(printf '{"team":"%s","goal":"并发","members":[{"name":"开发","type":"claude","role":"开发"}]}' "$1" | msg propose --from "$2")"
  [[ "$response" =~ Proposal\ #([0-9]+) ]] || fail "$response"
  echo "${BASH_REMATCH[1]}"
}
approve() {
  printf '{"team":"%s","isolate":true,"mirror":"%s","members":[{"name":"架构","expert":"架构","type":"claude","role":"设计","dir":"%s"},{"name":"开发","type":"claude","role":"开发","dir":"%s"}]}' "$1" "$mirror" "$leader" "$leader" |
    msg team --from "$sidebar" open "$2"
}
one="$(request_team 甲组 %0)"
two="$(request_team 乙组 "$other")"
approve 甲组 "$one" &
pid=$!
approve 乙组 "$two"
wait "$pid"
for team in 甲组 乙组; do
  wait_team "$team"
  check_dir "$team:开发" "$HOME/override/$group/$team"
  check_cache "$team:开发" "$HOME/override/buildroot/dl" "$HOME/override/buildroot/ccache"
done
[[ ! -e "$HOME/changed/$group" ]] || fail "setting won over environment"
# The repo tests do not test the companion proposal of the integration team: its card would only
# get in the way of their clicks (§21 of docs/repo-isolation-design.md). Once both teams opened, it
# would have been proposed.
proposals="$(node -p 'JSON.stringify(require(process.env.AGENT_MSG_STATE_DIR + "/queue.json").proposals ?? [])')"
[[ "$proposals" != *集成验证* ]] || fail "the integration team was proposed: $proposals"
[[ "$(view)" != *集成验证* ]] || fail "the sidebar shows the integration team: $(view)"
[[ "$(t show-environment -g AGENT_MSG_NO_INTEGRATION_OFFER 2>&1)" == AGENT_MSG_NO_INTEGRATION_OFFER=1 ]] || fail "tmux: $(t show-environment -g AGENT_MSG_NO_INTEGRATION_OFFER 2>&1)"
node --input-type=module - "$PROGRAM_DIR/repo.mjs" "$list" "$old" "$HOME/override/$group" <<'JS'
import assert from "node:assert/strict";
import fs from "node:fs";
const [modulePath, file, old, base] = process.argv.slice(2);
const {recordedWorkspaces} = await import(modulePath);
const expected = [old, base + "/甲组", base + "/乙组"].sort();
assert.deepEqual(fs.readFileSync(file, "utf8").trimEnd().split("\n").sort(), expected);
fs.appendFileSync(file, old + "\n");
assert.deepEqual(recordedWorkspaces().sort(), expected);
JS
echo "agent-msg repo-root tests passed"
