#!/usr/bin/env bash
# Exercise both commit entry points from a real descendant of a private tmux pane.
set -euo pipefail
program="$(cd "$(dirname "$0")/.." && pwd)"
if [[ ${1:-} == --worker ]]; then
  cd "$2"
  while read -r mode; do
    rc=0
    case "$mode" in
      direct) "$program/agent-msg.sh" commit ;;
      from) "$program/agent-msg.sh" commit --from "$TMUX_PANE" ;;
      mismatch) TMUX_PANE=%999 "$program/agent-msg.sh" commit ;;
      mcp) env -u TMUX_PANE node "$program/mcp.mjs" ;;
      *) exit 2 ;;
    esac <request >output 2>&1 || rc=$?
    echo "$rc" >status.tmp
    mv status.tmp status
  done
  exit
fi

unset TMUX TMUX_PANE
for name in ${!GIT_@}; do unset "$name"; done
dir="$(mktemp -d /tmp/agent-commit.XXXXXX)"
export HOME="$dir/home" XDG_CONFIG_HOME="$dir/config" AGENT_MSG_STATE_DIR="$dir/state" AGENT_MSG_SELF_CHECK=0
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$AGENT_MSG_STATE_DIR"
t() { tmux -u -S "$dir/socket" "$@"; }
cleanup() {
  t kill-server 2>/dev/null || true
  rm -rf "$dir"
}
trap cleanup EXIT
fail() { echo "commit.sh failed: $*" >&2; exit 1; }
expect() { [[ "$1" == *"$2"* ]] || fail "expected '$2' in '$1'"; }
root="$dir/root"
work="$dir/team work"
main="$dir/main"
git init -q "$root"
git -C "$root" config user.name Fixture
git -C "$root" config user.email fixture@example.invalid
git -C "$root" symbolic-ref HEAD refs/heads/other
for file in edit remove untouched neighbor; do echo base >"$root/$file"; done
git -C "$root" add .
git -C "$root" commit -qm initial
git -C "$root" worktree add -q -b main "$main"
git -C "$root" worktree add -q -b team/x "$work"
admin="$(git -C "$work" rev-parse --absolute-git-dir)"
# Inspect the real index even while the test has replaced the work tree's .git file.
g() { git --git-dir="$admin" --work-tree="$work" "$@"; }
base="$(g rev-parse HEAD)"
spec="${root}‖${work}‖team/x"
pane="$(t -f /dev/null new-session -dP -F '#{pane_id}' -s test /bin/bash "$program/tests/commit.sh" --worker "$dir")"
tree() { t set-option -pt "$pane" @team_worktree "$1"; }
tree "$spec"
server="$(t display-message -pt "$pane" '#{socket_path},#{pid},0')"

invoke() { # request JSON, mode
  local i
  printf '%s\n' "$1" >"$dir/request"
  rm -f "$dir/status"
  if [[ "$2" == outside ]]; then
    rc=0
    TMUX="$server" TMUX_PANE="$pane" "$program/agent-msg.sh" commit <"$dir/request" >"$dir/output" 2>&1 || rc=$?
  else
    t send-keys -t "$pane" "$2" Enter
    for ((i=0; i<300; i++)); do
      [[ ! -f "$dir/status" ]] || break
      sleep 0.05
    done
    [[ -f "$dir/status" ]] || fail "timeout in $2: $(t capture-pane -pt "$pane")"
    rc="$(cat "$dir/status")"
  fi
  output="$(cat "$dir/output")"
}

echo changed >"$work/edit"
echo private >"$work/neighbor"
echo new >"$work/new file"
invoke '{"files":["edit","new file"],"message":"two files"}' direct
[[ $rc == 0 ]] || fail "$output"
expect "$output" "Committed $(g rev-parse --short HEAD) on team/x"
# Compare the full stat without assuming that Git prints its summary in English.
expect "$output" "$(g show --stat --format= HEAD)"
[[ "$(g diff-tree --no-commit-id --name-only -r HEAD)" == $'edit\nnew file' ]] || fail "wrong files in commit"
[[ "$(g show HEAD:neighbor)" == base && "$(cat "$work/neighbor")" == private ]] || fail "unlisted edit changed"

# Like the Codex MCP service, this process must work without TMUX_PANE.
rm "$work/remove"
invoke $'{"id":1,"method":"tools/list"}\n{"id":2,"method":"tools/call","params":{"name":"commit","arguments":{"files":["remove"],"message":"delete one"}}}' mcp
[[ $rc == 0 ]] || fail "$output"
node -e '
  const assert = require("node:assert/strict");
  const rows = require("node:fs").readFileSync(0, "utf8").trim().split("\n").map(JSON.parse);
  const tool = rows.find(r => r.id === 1).result.tools.find(t => t.name === "commit");
  assert.deepEqual(tool.inputSchema.required, ["files", "message"]);
  assert.equal(tool.inputSchema.additionalProperties, false);
  assert.equal(tool.inputSchema.properties.from, undefined);
  assert.deepEqual(tool.annotations, { readOnlyHint:false, destructiveHint:false, openWorldHint:false });
  const reply = rows.find(r => r.id === 2).result;
  assert.equal(reply.isError, false, JSON.stringify(reply));
  assert(reply.content[0].text.includes("Committed " + process.argv[1] + " on team/x"));
' "$(g rev-parse --short HEAD)" <<<"$output"
[[ "$(g diff-tree --no-commit-id --name-status -r HEAD)" == $'D\tremove' ]] || fail "wrong deletion"
[[ "$(g log -1 --format=%s)" == 'delete one' && "$(g diff --name-only)" == neighbor ]] || fail "wrong message or leftover edits"
[[ "$(g rev-parse main)" == "$base" && "$(g rev-parse other)" == "$base" ]] || fail "non-team branch changed"

snapshot() {
  g show-ref --heads --head
  g ls-files --stage -z
  git -C "$main" ls-files --stage -z
  git -C "$root" ls-files --stage -z
}
reject() { # reason, file, mode, message (fixture strings contain no JSON metacharacters)
  local file=${2:-edit} message=${4-trial}
  snapshot >"$dir/before"
  invoke "{\"files\":[\"$file\"],\"message\":\"$message\"}" "${3:-direct}"
  snapshot >"$dir/after"
  cmp -s "$dir/before" "$dir/after" || fail "HEAD, branches or index changed for $1: $output"
  [[ $rc == 1 ]] || fail "expected refusal for $1: $rc $output"
  expect "$output" 'NOT COMMITTED:'
  expect "$output" "$1"
}
echo pending-version >"$work/edit"
reject '不接受 --from' edit from
reject '不一致' edit mismatch
reject '找不到调用者的 pane' edit outside
t set-option -put "$pane" @team_worktree
reject '没有 @team_worktree'
tree "${spec}‖repo"
reject 'repo 工作区'
tree "${root}‖${work}‖team/y"
reject '不是团队记录的分支'
echo main-edit >"$main/edit"
tree "${root}‖${main}‖main"
reject '不是团队分支'
tree "$spec"
g update-ref --no-deref HEAD "$(g rev-parse HEAD)"
reject 'detached HEAD'
g symbolic-ref HEAD refs/heads/team/x
echo "$base" >"$admin/MERGE_HEAD"
reject MERGE_HEAD
rm "$admin/MERGE_HEAD"
printf '100644 %s 2\tconflict\n100644 %s 3\tconflict\n' "$(g rev-parse HEAD:edit)" "$(g rev-parse HEAD:neighbor)" | g update-index --index-info
reject '有冲突'
g update-index --force-remove conflict

mkdir "$work/sub"
ln -s "$root" "$work/link"
reject '不能含 ..' sub/../edit
for file in "$work/edit" :edit -edit; do reject '不能以' "$file"; done
reject '不能提交 .git' .git/config
reject '不能含 *' '*.txt'
reject '工作区外' link/edit
reject '没有改动' untouched
reject '是目录' sub
reject 'message 不能为空' edit direct ''
g add neighbor
reject '暂存区里有别人加的文件'
expect "$output" neighbor
g restore --staged -- neighbor
g config core.hooksPath .hooks
reject core.hooksPath
g config --unset core.hooksPath

git init -q "$dir/another"
mv "$work/.git" "$dir/original"
printf 'gitdir: %s/.git\n' "$dir/another" >"$work/.git"
reject '.git 被改过'
rm "$work/.git"
ln -s "$dir/original" "$work/.git"
reject '找不到这个工作区'
rm "$work/.git"
mv "$dir/original" "$work/.git"

# A rejecting hook must preserve even a version staged before the final edit.
hook="$root/.git/hooks/pre-commit"
mkdir -p "$root/.git/hooks"
printf '%s\n' '#!/bin/sh' 'echo fixture-hook-refused >&2' 'exit 1' >"$hook"
chmod +x "$hook"
reject fixture-hook-refused
echo untracked >"$work/untracked"
reject fixture-hook-refused untracked
g add edit
echo latest >"$work/edit"
reject fixture-hook-refused
[[ "$(g show :edit)" == pending-version && "$(cat "$work/edit")" == latest ]] || fail "lost partial staging"
echo "agent-msg commit tests passed"
