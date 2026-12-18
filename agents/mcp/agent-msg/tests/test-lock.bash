# Shared by all test entry points, including copies running in other worktrees.
# Do not install an EXIT trap: each suite owns its cleanup, and the next suite
# reclaims the lock when the original process (not a nested test) is gone.
test_lock_dir() {
  local tmp=${TMPDIR:-/tmp} dir
  dir=${AGENT_MSG_TEST_LOCK_DIR:-${tmp%/}/agent-msg-test-lock-$(id -u)}
  [[ "$dir" == /* ]] || dir="$PWD/$dir"
  printf '%s\n' "${dir%/}"
}

test_lock_start() {
  LC_ALL=C ps -o lstart= -p "$1"
}

test_lock_mtime() {
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"
}

# Pin the directory before claiming cleanup. A second waiter may already have
# renamed it and created a fresh lock at the same path.
test_lock_remove() (
  local dir=$1 expected=$2 stale="$1.stale.$$" now modified entry
  cd -P -- "$dir" 2>/dev/null || return 1
  [[ ! -e "$stale" && ! -L "$stale" ]] || return 1
  # A mistaken override must not rename a directory containing unrelated files.
  for entry in * .[!.]* ..?*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    case "$entry" in owner|owner.tmp|.reaping) ;; *) return 1 ;; esac
  done
  now="$(date +%s)"
  if [[ -d .reaping ]]; then
    # A waiter may itself have died while claiming cleanup.
    modified="$(test_lock_mtime .reaping)" || return 1
    ((now - modified > 10)) && rmdir .reaping 2>/dev/null || return 1
  fi
  if [[ -z "$expected" ]]; then
    modified="$(test_lock_mtime .)" || return 1
    ((now - modified > 10)) || return 1
  fi
  mkdir .reaping 2>/dev/null || return 1
  if [[ ! . -ef "$dir" || "$(cat owner 2>/dev/null)" != "$expected" ]] ||
     ! mv "$dir" "$stale"; then
    rmdir .reaping 2>/dev/null || true
    return 1
  fi
  cd / || return 1
  # Never recursively remove an arbitrary user-supplied lock path.
  rm -f "$stale/owner" "$stale/owner.tmp"
  rmdir "$stale/.reaping" "$stale"
)

test_lock() {
  local dir start began now elapsed owner pid since script timeout next=0
  dir="$(test_lock_dir)"
  timeout=${AGENT_MSG_TEST_LOCK_TIMEOUT:-2400}
  if [[ -z "$dir" || ! "$timeout" =~ ^[0-9]+$ ]]; then
    echo "test lock: invalid directory or timeout" >&2
    return 1
  fi
  timeout=$((10#$timeout))
  began="$(date +%s)"
  start="$(test_lock_start "$$")" || return 1
  while :; do
    if mkdir -m 700 "$dir" 2>/dev/null; then
      printf '%s %s %s\n' "$$" "$start" "${0##*/}" >"$dir/owner.tmp" &&
        mv "$dir/owner.tmp" "$dir/owner" || return 1
      export AGENT_MSG_TEST_LOCK_HOLDER="$dir|$$"
      return 0
    fi
    # A successful reaper can move the directory between mkdir and this check.
    if [[ -L "$dir" || ( ! -d "$dir" && ( -e "$dir" || ! -w "${dir%/*}/" ) ) ]]; then
      echo "test lock: cannot create $dir" >&2
      return 1
    fi

    owner="$(cat "$dir/owner" 2>/dev/null)" || owner=''
    pid=${owner%% *}
    since=''
    if [[ "$pid" =~ ^[1-9][0-9]*$ ]] && kill -0 "$pid" 2>/dev/null; then
      since="$(test_lock_start "$pid")" || since=''
    fi
    if [[ -n "$since" && "$owner" == "$pid $since "* ]]; then
      [[ "${AGENT_MSG_TEST_LOCK_HOLDER:-}" != "$dir|$pid" ]] || return 0
      script=${owner#"$pid $since "}
    else
      if test_lock_remove "$dir" "$owner"; then continue; fi
      pid='?'
      since='?'
      script='owner pending'
    fi
    now="$(date +%s)"
    elapsed=$((now - began))
    if ((elapsed >= timeout)); then
      echo "test lock: timed out waiting for $script (pid $pid) since $since, ${elapsed}s" >&2
      return 1
    fi
    if ((elapsed >= next)); then
      echo "test lock: waiting for $script (pid $pid) since $since, ${elapsed}s" >&2
      next=$((next + 30))
    fi
    sleep 1
  done
}

test_unlock() {
  local dir owner start
  dir="$(test_lock_dir)"
  [[ "${AGENT_MSG_TEST_LOCK_HOLDER:-}" == "$dir|$$" ]] || return 0
  start="$(test_lock_start "$$")" || return 1
  owner="$(cat "$dir/owner" 2>/dev/null)" || return 0
  [[ "$owner" == "$$ $start "* ]] || return 0
  test_lock_remove "$dir" "$owner" || return 1
  unset AGENT_MSG_TEST_LOCK_HOLDER
}
