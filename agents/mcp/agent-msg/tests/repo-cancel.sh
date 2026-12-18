#!/usr/bin/env bash
# Interrupt a real repo sync with a git descendant, and exercise pane lifetimes.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/test-lock.bash"
test_lock
source "$(dirname "${BASH_SOURCE[0]}")/repo-fixture.bash"

# Stop only the project fetches, after init has populated the manifest.
ln -s "$(command -v git)" "$TEST_DIR/real/git"
cat >"$TEST_DIR/bin/git" <<'GIT'
#!/usr/bin/env bash
case " $* " in
  *" fetch "*|*" clone "*)
    if [[ -f "$TEST_DIR/slow" ]]; then
      echo "$$" >"$TEST_DIR/git.pid"
      for ((i=0; i<600; i++)); do
        [[ -f "$TEST_DIR/slow" ]] || break
        sleep 0.1
      done
    fi ;;
esac
exec "$TEST_DIR/real/git" "$@"
GIT
chmod +x "$TEST_DIR/bin/git"

# No questions are expected except for the one answered by pausing. Check both
# directions because a closed member may have been the sender or the recipient.
drained() {
  local i
  for ((i=0; i<80; i++)); do
    if node - "$AGENT_MSG_STATE_DIR" "$@" <<'JS'
const [dir, ...panes] = process.argv.slice(2);
const {jobs, questions} = require(dir + "/queue.json");
const pending = [...jobs, ...questions].filter(m => panes.includes(m.sender) || panes.includes(m.target));
if (pending.length || require("fs").readdirSync(dir + "/sync").length) process.exit(1);
JS
    then return; fi
    sleep 0.2
  done
  fail "pending work for $*: $(cat "$AGENT_MSG_STATE_DIR/queue.json")"
}
no_controls() {
  local page
  page="$(view)"
  [[ "$page" != *Pause* && "$page" != *Restore* && "$page" != *Resume* ]] || fail "premature team action: $page"
}
proposal 取消 %0
hold_sync 取消
touch "$TEST_DIR/slow"
rm "$TEST_DIR/hold"
wait_for '📥 sync'
for ((i=0; i<150; i++)); do
  [[ ! -s "$TEST_DIR/git.pid" ]] || break
  sleep 0.2
done
[[ -s "$TEST_DIR/git.pid" ]] || fail "git fetch not reached"
job="$(find "$AGENT_MSG_STATE_DIR/sync" -name '*.json')"
worker="$(job_field pid)"
tree="$(job_field path)"
child="$(cat "$TEST_DIR/git.pid")"
[[ "$(ps -p "$child" -o pgid= | tr -d ' ')" == "$worker" ]] || fail "git outside worker group"
no_controls
click 'Cancel' right
wait_for '🚫 已取消'
wait_for 'Close'
[[ "$(job_field status)" == canceled ]] || fail "cancel not persisted"
asked="$(node -p 'require(process.argv[1]).open.proposal.id' "$job")"
notice "取消了「取消」（组队申请 #$asked）的 repo 工作区同步"
for ((i=0; i<50; i++)); do
  remaining="$(ps -Aww -o pid=,pgid=,args= | awk -v group="$worker" -v tree="$tree" '
    $2 == group || (index($0, tree) && $3 !~ /awk$/ && /repo|git/)')"
  [[ -n "$remaining" ]] || break
  sleep 0.1
done
[[ -z "$remaining" ]] || fail "cancel left processes: $remaining"
rm "$TEST_DIR/slow"
[[ -z "$(named 取消:开发)$(named 取消:架构)" ]] || fail "canceled team opened"
close_job ' canceled'
drained %0

# A sidebar is only an observer. Closing and reopening it must not stop the worker.
proposal 保留 %0
hold_sync 保留
tree="$(job_field path)"
id="$(job_field id)"
worker="$(job_field pid)"
asked="$(node -p 'require(process.argv[1]).open.proposal.id' "$job")"
notice "用户批准了「保留」的组队申请（#$asked）。正在后台"
no_controls
msg sidebar
[[ -z "$(t list-panes -t %0 -F '#{@agent_msg_sidebar}')" ]] || fail "sidebar did not close"
msg sidebar
sidebar="$(t list-panes -t %0 -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1==1 {print $2}')"
wait_for '📥 sync'
no_controls
[[ "$(job_field pid)" == "$worker" ]] && kill -0 "$worker" || fail "sync restarted"
rm "$TEST_DIR/hold"
wait_team 保留
notice "用户批准了「保留」的组队申请（#$asked），正在启动"
check_dir 保留:开发 "$tree/kernel/src"
check_projects "$tree" 保留 none
cp "$TEST_DIR/calls" "$TEST_DIR/before"
echo changed >"$tree/kernel/src/file"
pause_and_restore() {
  local dev head
  dev="$(named 保留:开发)"
  head="$(named 保留:架构)"
  expect "question" "$(msg ask --from %0 "$dev" 进度如何)" 'sent to'
  msg team --from "$sidebar" pause "$dev"
  drained "$dev" "$head"
  expect "restore" "$(msg team --from "$sidebar" restore "$id" 240 90)" '%0'
  wait_team 保留
  cmp "$TEST_DIR/before" "$TEST_DIR/calls"
  drained "$(named 保留:开发)" "$(named 保留:架构)"
}
pause_and_restore
check_dir 保留:开发 "$tree/kernel/src"
check_projects "$tree" 保留 none
[[ "$(cat "$tree/kernel/src/file")" == changed ]] || fail "lost local edits"
dev="$(named 保留:开发)"
head="$(named 保留:架构)"
msg team --from "$sidebar" pause "$dev"
drained "$dev" "$head"
[[ "$tree" == "$AGENT_MSG_STATE_DIR"/workspaces/*/保留 ]] || fail "unsafe test path"
rm -rf "$tree"
msg team --from "$sidebar" restore "$id" 240 90
wait_team 保留
check_dir 保留:开发 "$leader"
check_dir 保留:架构 "$leader"
notice '不在了'
[[ ! -e "$tree" ]] || fail "missing workspace rebuilt"
cmp "$TEST_DIR/before" "$TEST_DIR/calls"
drained "$(named 保留:开发)" "$(named 保留:架构)"

# Keep the window alive after the leader disappears so the error is observable.
proposal 离开 %0
hold_sync 离开
t split-window -d -t %0 'exec cat'
t kill-pane -t %0
rm "$TEST_DIR/hold"
wait_for ' failed'
wait_for '领导已经不在了'
[[ "$(job_field status)" == failed && "$(job_field error)" == *领导已经不在了* ]] || fail "leader loss not reported"
[[ -z "$(named 离开:开发)$(named 离开:架构)" ]] || fail "orphan team opened"
close_job ' failed'
drained %0
echo "agent-msg repo-cancel tests passed"
