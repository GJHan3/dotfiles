#!/usr/bin/env bash
# Hold the suite lock throughout. Only the helper processes use the private test lock.
set -euo pipefail
PROGRAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$(dirname "${BASH_SOURCE[0]}")/test-lock.bash"
test_lock

TEST_DIR="$(mktemp -d /tmp/agent-lock.XXXXXX)"
export AGENT_MSG_TEST_LOCK_DIR="$TEST_DIR/inner lock" AGENT_MSG_TEST_LOCK_TIMEOUT=25
lock=$AGENT_MSG_TEST_LOCK_DIR
holder=''
waiter=''
cleanup() {
  if [[ -n "$waiter" ]]; then kill "$waiter" 2>/dev/null || true; fi
  if [[ -n "$holder" ]]; then kill "$holder" 2>/dev/null || true; fi
  rm -rf "$TEST_DIR"
}
trap cleanup EXIT
fail() { echo "test lock failed: $*" >&2; exit 1; }
wait_for() {
  local i
  for ((i = 0; i < 100; i++)); do
    if grep -Fq "$2" "$1" 2>/dev/null; then return 0; fi
    sleep 0.1
  done
  fail "missing '$2' in $1"
}

# Start separate Bash processes: a Bash subshell would keep the parent's $$.
cat >"$TEST_DIR/worker.sh" <<'WORKER'
#!/usr/bin/env bash
set -euo pipefail
source "$1"
test_lock
dir="$(dirname "$0")"
case "$2" in
  hold)
    AGENT_MSG_TEST_LOCK_TIMEOUT=1 bash "$0" "$1" child
    [[ "$(cat "$dir/child")" == "$AGENT_MSG_TEST_LOCK_DIR|$$" ]]
    [[ -f "$AGENT_MSG_TEST_LOCK_DIR/owner" ]]
    echo "$$" >"$dir/ready"
    while [[ ! -e "$dir/release" ]]; do sleep 0.1; done ;;
  child)
    echo "$AGENT_MSG_TEST_LOCK_HOLDER" >"$dir/child"
    test_unlock ;; # inherited ownership must not let the child release the lock
  take)
    [[ "$AGENT_MSG_TEST_LOCK_HOLDER" == "$AGENT_MSG_TEST_LOCK_DIR|$$" ]]
    echo "$$" >"$dir/acquired"
    test_unlock
    [[ ! -e "$AGENT_MSG_TEST_LOCK_DIR" ]] ;;
esac
WORKER
worker=(bash "$TEST_DIR/worker.sh" "$PROGRAM_DIR/tests/test-lock.bash")
start_holder() {
  rm -f "$TEST_DIR/ready" "$TEST_DIR/release" "$TEST_DIR/acquired"
  "${worker[@]}" hold &
  holder=$!
  wait_for "$TEST_DIR/ready" "$holder"
}
start_waiter() {
  # Even with the right PID, a token from another directory is not reentrant.
  AGENT_MSG_TEST_LOCK_HOLDER="$TEST_DIR/other|$holder" "${worker[@]}" take 2>"$TEST_DIR/wait" &
  waiter=$!
  wait_for "$TEST_DIR/wait" "test lock: waiting for worker.sh (pid $holder) since $(test_lock_start "$holder"), "
  [[ ! -e "$TEST_DIR/acquired" ]] || fail "two owners"
}
finish_waiter() {
  wait "$waiter"
  [[ "$(cat "$TEST_DIR/acquired")" == "$waiter" ]] || fail "waiter did not take over"
  waiter=''
}

# 1 and 4: the child reenters, the unrelated script waits until normal exit.
start_holder
start_waiter
touch "$TEST_DIR/release"
wait "$holder"
holder=''
finish_waiter

# 2: no EXIT handler can run after SIGKILL.
start_holder
start_waiter
kill -9 "$holder"
wait "$holder" 2>/dev/null || true
holder=''
finish_waiter

# 3: a live PID alone is not enough, even if the holder token also matches.
mkdir "$lock"
printf '%s Thu Jan  1 00:00:00 1970 old.sh\n' "$$" >"$lock/owner"
AGENT_MSG_TEST_LOCK_HOLDER="$lock|$$" "${worker[@]}" take

# 5: the timeout must identify the blocker and leave it alone.
start_holder
status=0
started="$(date +%s)"
AGENT_MSG_TEST_LOCK_TIMEOUT=2 "${worker[@]}" take 2>"$TEST_DIR/timeout" || status=$?
[[ "$status" == 1 ]] || fail "timeout returned $status"
(( $(date +%s) - started >= 2 )) || fail "timed out too early"
grep -Fq "timed out waiting for worker.sh (pid $holder)" "$TEST_DIR/timeout" || fail "missing timeout diagnostic"
[[ ! -e "$TEST_DIR/acquired" ]] || fail "timeout stole the lock"
touch "$TEST_DIR/release"
wait "$holder"
holder=''
"${worker[@]}" take

# 6: a new directory without owner may still be in use. Wait out its grace period.
mkdir "$lock"
created="$(test_lock_mtime "$lock")"
"${worker[@]}" take 2>"$TEST_DIR/pending" &
waiter=$!
wait_for "$TEST_DIR/pending" 'test lock: waiting for owner pending'
finish_waiter
(( $(date +%s) - created > 10 )) || fail "reclaimed a new directory too early"
echo "agent-msg test lock tests passed"
