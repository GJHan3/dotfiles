#!/usr/bin/env bash
# Trust is granted only for the current repo member's project, never for its leader.
set -euo pipefail
original_home="$HOME"
unset CLAUDE_CONFIG_DIR
source "$(dirname "${BASH_SOURCE[0]}")/repo-fixture.bash"
[[ "$HOME" == "$TEST_DIR/home" && "$HOME" != "$original_home" ]] || fail "expected private HOME"
[[ "$CLAUDE_CONFIG_DIR" == "$HOME" ]] || fail "expected private Claude config"

# Exercise the real config writer with a private file, before any team exists.
config="$HOME/.claude.json"
node --input-type=module - "$PROGRAM_DIR/claude-trust.mjs" "$config" <<'JS'
import assert from "node:assert/strict";
import fs from "node:fs";
import {syncBuiltinESMExports} from "node:module";
import {execFileSync} from "node:child_process";
const [modulePath, file] = process.argv.slice(2);
const {trustClaude, untrustClaude, sweepClaudeTrust} = await import(modulePath);
const state = process.env.AGENT_MSG_STATE_DIR;
const root = state + '/workspaces/test/带"引号';
fs.mkdirSync(root, {recursive:true});
const backup = state + "/claude-json.bak";
const trusted = {hasTrustDialogAccepted:true};
const read = () => fs.readFileSync(file, "utf8");
const write = text => fs.writeFileSync(file, text);
const mode = path => fs.statSync(path).mode & 0o777;
const stamp = () => fs.statSync(file, {bigint:true}).mtimeNs;
assert.equal(trustClaude(root).ok, false);
assert.equal(fs.existsSync(file), false);
write("{broken");
assert.equal(trustClaude(root).ok, false);
assert.equal(read(), "{broken");
fs.chmodSync(file, 0o640);
for (const projects of [undefined, {}, {[root]:{existing:[1, "}", null], count:23}}]) {
  const before = JSON.stringify({other:["projects", {nested:true}], projects, end:"中文"}, null, "\t").replaceAll("\n", "\r\n") + "\r\n";
  write(before);
  assert.equal(trustClaude(state + "/workspaces-other").ok, false);
  assert.equal(read(), before);
  assert.equal(trustClaude(root).changed, true);
  const after = read();
  const expected = JSON.parse(before);
  expected.projects ??= {};
  expected.projects[root] = {...expected.projects[root], ...trusted};
  assert.deepEqual(JSON.parse(after), expected);
  // Remove the single insertion. Even whitespace and escape sequences must survive.
  let i = 0;
  while (i < before.length && before[i] === after[i]) i++;
  assert.equal(after.slice(0, i) + after.slice(i + after.length - before.length), before);
  assert.equal(fs.readFileSync(backup, "utf8"), before);
  assert.equal(mode(backup), 0o600);
  assert.equal(mode(file), 0o640);
  fs.utimesSync(file, 1000, 1000);
  const time = stamp();
  assert.equal(trustClaude(root).changed, false);
  assert.equal(stamp(), time);
  assert.equal(read(), after);
  assert.equal(untrustClaude(root).changed, true);
  assert.deepEqual(JSON.parse(read()), {...JSON.parse(before), projects:projects ?? {}});
}

// Interleave a second process deterministically, just after reading A or replacing it.
const originalRead = fs.readFileSync, originalRename = fs.renameSync;
let hook, competitor;
function interfere(when, path) {
  if (path !== file || when !== hook) return;
  hook = null;
  execFileSync(process.execPath, ["-e", "require('fs').writeFileSync(process.argv[1],process.argv[2])", file, competitor]);
}
fs.readFileSync = (...args) => {
  const data = originalRead(...args);
  interfere("read", args[0]);
  return data;
};
fs.renameSync = (...args) => {
  originalRename(...args);
  interfere("rename", args[1]);
};
syncBuiltinESMExports();
for (const [when, kept] of [["read", false], ["rename", false], ["rename", true]]) {
  write("{}");
  competitor = JSON.stringify({other:123, projects:kept ? {[root]:trusted} : {}});
  hook = when;
  const result = trustClaude(root);
  assert.equal(hook, null);
  assert.equal(read(), competitor);
  assert.equal(result.ok, kept);
  if (when === "read") assert.equal(result.changed, false);
}
fs.readFileSync = originalRead;
fs.renameSync = originalRename;
syncBuiltinESMExports();
const gone = root + "-gone";
const live = {[root]:trusted, [state + "/outside"]:trusted};
write(JSON.stringify({projects:{...live, [gone]:trusted}}));
assert.deepEqual(sweepClaudeTrust().removed, [gone]);
assert.deepEqual(JSON.parse(read()), {projects:live});
write('{"projects":{}}');
JS

# Record argument boundaries: the briefing itself mentions the leader's path.
cp "$node_path" "$TEST_DIR/bin/codex"
cat >>"$HOME/.bashrc" <<'RC'
codex() {
  printf '%s\0' "$@" >"$TEST_DIR/args-$TMUX_PANE"
  DYLD_LIBRARY_PATH="$NODE_LIB" "$TEST_DIR/bin/codex" "$FAKE_AGENT" "$@"
}
RC

# A proposal left on disk overnight goes through the real daemon expiry check.
server="$(t display-message -p '#{socket_path},#{pid},0')"
queue="$AGENT_MSG_STATE_DIR/queue.json"
node - "$queue" "$server" "$leader" <<'JS'
const [file, tmux, dir] = process.argv.slice(2);
const proposal = {id: 31, tmux, time: Date.now() - 25 * 3600000, lead: "%0", from: "claude", team: "昨日", dir, goal: "过期", members: []};
require("fs").writeFileSync(file, JSON.stringify({next: 32, servers: [tmux], proposals: [proposal]}));
JS
node "$PROGRAM_DIR/daemon.mjs" start
notice '「昨日」的组队申请（#31）'
expect "expired" "$(t capture-pane -p -J -S - -t %0)" '已作废'
no_proposal() {
  node -e 'if (require(process.argv[1]).proposals.some(p => p.team === process.argv[2])) process.exit(1)' "$queue" "$1" ||
    fail "proposal for $1 is still on disk"
}
no_proposal 昨日

# Use the same approval path as the sidebar, with a Codex expert and a configurable developer.
open_pair() { # team, leader pane, base, member path, isolate, optional developer type
  local response id type="${6:-codex}"
  response="$(printf '{"team":"%s","goal":"测试信任","members":[{"name":"开发","type":"%s","role":"开发","dir":"%s"}]}' "$1" "$type" "$4" | msg propose --from "$2")"
  [[ "$response" =~ Proposal\ #([0-9]+) ]] || fail "proposal: $response"
  id="${BASH_REMATCH[1]}"
  sidebar="$(t list-panes -t "$2" -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1==1 {print $2}')"
  printf '{"team":"%s","isolate":%s,"mirror":"%s","members":[{"name":"架构","expert":"架构","type":"codex","role":"设计","dir":"%s"},{"name":"开发","type":"%s","role":"开发","dir":"%s"}]}' "$1" "$5" "$mirror" "$3" "$type" "$4" |
    msg team --from "$sidebar" open "$id"
  wait_team "$1"
}
check_args() { # team:member, expected trusted project (empty means none)
  local pane args i
  pane="$(named "$1")"
  args="$TEST_DIR/args-$pane"
  for ((i=0; i<100; i++)); do [[ ! -s "$args" ]] || break; sleep 0.1; done
  [[ "$(t display-message -p -t "$pane" '#{@agent_type}')" == codex ]] || fail "$1 is not Codex"
  node - "$args" "$2" <<'JS'
const assert = require("node:assert/strict");
const [file, expected] = process.argv.slice(2);
const args = require("fs").readFileSync(file, "utf8").split("\0");
const settings = args.filter(arg => /^projects[.=]/.test(arg) || arg.includes("trust_level="));
if (expected) assert.equal(args[args.indexOf(settings[0]) - 1], "-c");
assert.deepEqual(settings, expected ? ['projects={' + JSON.stringify(expected) + '={trust_level="trusted"}}'] : []);
JS
}

open_pair 隔离 %0 "$leader" "$leader/kernel/src" true
dev="$(named 隔离:开发)"
tree="$(t display-message -p -t "$(named 隔离:架构)" '#{pane_current_path}')"
id="$(t display-message -p -t "$dev" '#{@team_id}')"
[[ "$tree" == "$AGENT_MSG_STATE_DIR"/workspaces/*/隔离 ]] || fail "wrong workspace: $tree"
check_pair() {
  check_dir 隔离:开发 "$tree/kernel/src"
  check_args 隔离:开发 "$tree/kernel"
  check_args 隔离:架构 "$tree"
}
check_pair
spec="$(t display-message -p -t "$dev" '#{@team_worktree}')"
msg team --from "$sidebar" pause "$dev"
expect "restore" "$(msg team --from "$sidebar" restore "$id" 240 90)" '%0'
wait_team 隔离
check_pair

# Use the actual git worktree spec for comparison, with a root outside it.
git init -q "$TEST_DIR/git"
git -C "$TEST_DIR/git" commit -qm init --allow-empty
git_owner="$(t new-window -P -F '#{pane_id}' -t work: -c "$TEST_DIR/git" 'exec /bin/bash -ic claude')"
sleep 1
repo_sidebar="$sidebar"
open_pair 普通 "$git_owner" "$TEST_DIR/git" "$TEST_DIR/git" false
check_args 普通:开发 ""
open_pair 单仓 "$git_owner" "$TEST_DIR/git" "$TEST_DIR/git" true
check_args 单仓:开发 ""
git_spec="$(t display-message -p -t "$(named 单仓:开发)" '#{@team_worktree}')"
# The fixture keeps state next to home. Use their private parent for ~ in this process.
HOME="$TEST_DIR" node --input-type=module - "$PROGRAM_DIR/prompts.mjs" "$spec" "$git_spec" "$mirror" <<'JS'
import assert from "node:assert/strict";
const [modulePath, repo, git, mirror] = process.argv.slice(2);
process.argv[1] = undefined; // stdin has no script path
const {classify} = await import(modulePath);
const [leader, tree] = repo.split("‖");
const [main, linked] = git.split("‖");
assert.ok(linked && linked !== main);
async function check(spec, dir, root, expected, extra = "", separator = "\n") {
  const found = {text: 'Folder access\n' + dir + '\nTrusting will apply to the repository root:' + separator + root + '\n' + extra + '\nTrust this folder?', options: [{text:"Trust and continue"}]};
  assert.equal(await classify(async () => dir + "\t" + spec, "%1", found, 0), expected, found.text);
}
await check(repo, tree + "/kernel/src", tree + "/kernel", "trust-dir");
await check(repo, tree + "/kernel/src", leader + "/kernel", "other");
await check(repo, tree + "/kernel/src", tree + "/kernel", "other", mirror);
await check(git, linked, main, "other");
await check(repo, tree + "/kernel/src", JSON.stringify(leader), "other", tree + "/kernel", " ");
await check(repo, tree + "/kernel/src", "(" + leader + ")", "other", tree + "/kernel", " ");
await check(repo, tree + "/kernel/src", leader, "other", tree + "/kernel", " ");
await check(repo, tree + "/kernel/src", tree + "/kernel", "trust-dir", "", " ");
await check(repo, tree + "/kernel/src", "", "other");
assert.ok(tree.startsWith(process.env.HOME + "/"));
const short = "~" + tree.slice(process.env.HOME.length);
await check(repo, tree + "/kernel/src", tree + "/kernel", "other", "~/outside");
await check(repo, tree + "/kernel/src", "~/outside", "other");
await check(repo, tree + "/kernel/src", short + "/kernel", "trust-dir");
JS
msg team --from "$repo_sidebar" pause "$(named 隔离:开发)"
rm -rf "$tree"
msg team --from "$repo_sidebar" restore "$id" 240 90
wait_team 隔离
check_dir 隔离:开发 "$leader"
check_args 隔离:开发 ""
check_args 隔离:架构 ""

check_config() {
  node - "$config" "${1:-}" <<'JS'
const [file, root] = process.argv.slice(2);
const projects = root ? {[root]:{hasTrustDialogAccepted:true}} : {};
require("node:assert/strict").deepEqual(require(file), {projects});
JS
}
check_config
set_repo_root '~/custom'
for team in 忘记 清理; do
  open_pair "$team" %0 "$leader" "$leader/kernel/src" true claude
  dev="$(named "$team:开发")"
  tree="$(t display-message -p -t "$(named "$team:架构")" '#{pane_current_path}')"
  [[ "$tree" == "$HOME"/custom/*/"$team" ]] || fail "wrong workspace: $tree"
  [[ "$(t display-message -p -t "$dev" '#{@agent_type}')" == claude ]] || fail "expected Claude"
  id="$(t display-message -p -t "$dev" '#{@team_id}')"
  check_config "$tree"
  node -e 'require("fs").utimesSync(process.argv[1], 1000, 1000)' "$config"
  msg team --from "$sidebar" pause "$dev"
  check_config "$tree"
  if [[ "$team" == 清理 ]]; then rm -rf "$tree"; fi
  msg team --from "$sidebar" restore "$id" 240 90
  wait_team "$team"
  if [[ "$team" == 忘记 ]]; then
    check_config "$tree"
    node -e 'if (require("fs").statSync(process.argv[1]).mtimeMs !== 1000000) throw Error("rewrote Claude config")' "$config"
    msg team --from "$sidebar" pause "$(named "$team:开发")"
    msg team --from "$sidebar" forget "$id"
  else
    check_dir "$team:开发" "$leader"
  fi
  check_config
done

# A user directory that shares the same parent as a registered workspace is not ours.
node --input-type=module - "$PROGRAM_DIR/claude-trust.mjs" "$config" "$tree" <<'JS'
import assert from "node:assert/strict";
import fs from "node:fs";
const [modulePath, file, removed] = process.argv.slice(2);
const {trustClaude, untrustClaude, sweepClaudeTrust} = await import(modulePath);
const owned = removed.replace(/清理$/, "忘记");
const child = owned + "/kernel";
const personal = owned + "-personal";
fs.mkdirSync(personal);
assert.equal(trustClaude(child).ok, true);
const denied = trustClaude(personal);
assert.equal(denied.ok, false);
assert.match(denied.note, /不是 agent-msg 建的团队工作区/);
const trusted = {hasTrustDialogAccepted:true};
const projects = {[personal]:trusted, [child]:trusted, [removed]:trusted};
fs.writeFileSync(file, JSON.stringify({projects}));
assert.equal(untrustClaude(personal).ok, false);
fs.rmdirSync(personal);
assert.deepEqual(sweepClaudeTrust().removed, [removed]);
delete projects[removed];
assert.deepEqual(JSON.parse(fs.readFileSync(file, "utf8")), {projects});
JS

# Leave another pane in the window so the user can still click Open.
gone="$(t new-window -P -F '#{pane_id}' -t work: -c "$TEST_DIR/empty" 'exec /bin/bash -ic claude')"
t split-window -d -t "$gone" 'exec cat'
sleep 1
printf '{"team":"离开","goal":"验证","members":[{"name":"开发","type":"claude","role":"写代码"}]}' | msg propose --from "$gone"
sidebar="$(t list-panes -t "$gone" -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1==1 {print $2}')"
t resize-pane -t "$sidebar" -x 112
wait_for 'New team 离开'
click Review right
wait_for '🚀 Open 2'
t kill-pane -t "$gone"
click '🚀 Open 2' right
wait_for '领导已经不在了，点 Refuse 关掉这条申请'
node -e 'if (!require(process.argv[1]).proposals.some(p => p.team === "离开")) process.exit(1)' "$queue" ||
  fail "lost the proposal before Refuse"
[[ -z "$(named 离开:开发)$(named 离开:架构)" ]] || fail "orphan members opened"
click '🚫 Refuse'
for ((i=0; i<100; i++)); do
  page="$(cards)"
  [[ "$page" == *'New team 离开'* || "$page" == *'🚫 Refuse'* ]] || break
  sleep 0.1
done
((i < 100)) || fail "proposal still shown: $page"
no_proposal 离开
echo "agent-msg repo-trust tests passed"
