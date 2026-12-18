#!/usr/bin/env bash

setup_colors() {
  if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
    COLOR_RESET="$(printf "\\033[0m")"
    COLOR_BOLD="$(printf "\\033[1m")"
    COLOR_NEXT="$(printf "\\033[1;36m")"
    COLOR_WARN="$(printf "\\033[1;33m")"
    COLOR_INFO="$(printf "\\033[1;34m")"
    COLOR_DONE="$(printf "\\033[1;32m")"
    COLOR_COMMAND="$(printf "\\033[1;7m")"
  fi
}

print_status_header() {
  local level=$1
  local title=$2
  local color=$COLOR_INFO

  case "$level" in
    NEXT) color=$COLOR_NEXT ;;
    WARN) color=$COLOR_WARN ;;
    INFO) color=$COLOR_INFO ;;
    DONE) color=$COLOR_DONE ;;
  esac

  printf "\n%s[%s]%s %s%s%s\n" "$color" "$level" "$COLOR_RESET" "$COLOR_BOLD" "$title" "$COLOR_RESET"
}

print_command_hint() {
  printf "  %s %s%s%s\n" "$1" "$COLOR_COMMAND" "$2" "$COLOR_RESET"
}

print_missing_command_warning() {
  local title=$1 command_name=$2 detail=$3 hint=${4:-}
  print_status_header WARN "${title} missing"
  printf "  Command not found: %s\n  %s\n" "$command_name" "$detail"
  [[ -z "$hint" ]] || print_command_hint "Check:" "$hint"
}

print_warning() {
  print_status_header WARN "$1"
  printf "  %s\n" "$2"
}

# Ask for the password once. The session stays active until bootstrap exits, and after a wrong
# password the other steps that need it fail instead of asking again and again.
ensure_sudo_session() {
  if (( SUDO_SESSION_STARTED == 1 )) && kill -0 "$SUDO_KEEPALIVE_PID" 2>/dev/null; then
    return 0
  fi
  (( ${SUDO_SESSION_FAILED:-0} == 0 )) || return 1
  if ! need_cmd sudo; then
    print_warning "Administrator access unavailable" "sudo is required for this selected system-level operation."
    return 1
  fi

  print_status_header INFO "Administrator access"
  printf '  Authenticate once; bootstrap will keep this sudo session active only until it exits.\n'
  if ! sudo -v; then
    SUDO_SESSION_FAILED=1
    print_warning "Administrator authentication failed" "System-level operations are skipped; run bootstrap again for them."
    return 1
  fi

  SUDO_SESSION_STARTED=1
  (
    while sudo -n -v >/dev/null 2>&1; do
      sleep "$SUDO_KEEPALIVE_INTERVAL_SECONDS"
    done
  ) &
  SUDO_KEEPALIVE_PID=$!
}

run_sudo() {
  ensure_sudo_session || return 1
  sudo "$@"
}

# apt-get without questions: changed configuration files stay as they are, and services that
# should be restarted are only listed.
run_apt_get() {
  run_sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l \
    apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@"
}

stop_sudo_session() {
  local session_pid=${SUDO_KEEPALIVE_PID:-}
  if [[ -n "$session_pid" ]]; then
    kill "$session_pid" >/dev/null 2>&1 || true
    wait "$session_pid" 2>/dev/null || true
    SUDO_KEEPALIVE_PID=""
  fi
  if (( ${SUDO_SESSION_STARTED:-0} == 1 )); then
    sudo -k >/dev/null 2>&1 || true
    SUDO_SESSION_STARTED=0
  fi
}

record_install_failure() {
  local title=$1 detail=$2
  INSTALL_FAILURE_MESSAGES[$INSTALL_FAILURE_COUNT]="${title}: ${detail}"
  INSTALL_FAILURE_COUNT=$((INSTALL_FAILURE_COUNT + 1))
}

print_bootstrap_result() {
  local index
  if (( INSTALL_FAILURE_COUNT > 0 )); then
    print_status_header WARN "Bootstrap completed with ${INSTALL_FAILURE_COUNT} issue(s)."
    for ((index = 0; index < INSTALL_FAILURE_COUNT; index++)); do
      printf '  - %s\n' "${INSTALL_FAILURE_MESSAGES[$index]}"
    done
    printf '  Healthy tools were still installed or updated; rerun the failed tool names with --only after fixing the cause.\n'
    return 1
  fi

  if [[ $LINK_ONLY -eq 1 ]]; then
    print_status_header DONE "Dotfiles linked."
  elif [[ $UPDATE_ONLY -eq 1 ]]; then
    print_status_header DONE "Managed tools update complete."
  else
    print_status_header DONE "Bootstrap complete."
  fi
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1
}

# Run a network command up to three times, so short interruptions do not fail a
# step. HTTP errors such as 404 (curl exit 22) are final and are not retried.
# Do not pipe the output of a retried command; use fetch_url for that.
retry() {
  local attempt status=0
  for attempt in 1 2 3; do
    status=0
    "$@" || status=$?
    (( status != 0 )) || return 0
    [[ "$1" != curl || $status -ne 22 ]] || return "$status"
    (( attempt < 3 )) || break
    printf 'Attempt %s of 3 failed; retrying: %s\n' "$attempt" "$1" >&2
    sleep "$((attempt * RETRY_DELAY_SECONDS))"
  done
  return "$status"
}

# Print a URL's content only after a complete download, so a retried transfer
# never sends partial data down a pipe.
fetch_url() {
  local url=$1 tmp_file status=0
  tmp_file="$(mktemp "${TMPDIR:-/tmp}/dotfiles-fetch.XXXXXX")" || return 1
  retry curl -fsSL "$url" -o "$tmp_file" && cat "$tmp_file" || status=1
  rm -f "$tmp_file"
  return "$status"
}

command_runs() {
  local cmd=$1
  shift
  need_cmd "$cmd" && "$cmd" "$@" >/dev/null 2>&1
}

prepend_path_if_dir() {
  local dir=$1 entry
  local -a path_entries=() updated_path=("$dir")

  [[ -d "$dir" ]] || return 0
  IFS=: read -r -a path_entries <<<"${PATH:-}"
  for entry in "${path_entries[@]}"; do
    [[ -z "$entry" || "$entry" == "$dir" ]] || updated_path+=("$entry")
  done
  PATH="$(IFS=:; printf '%s' "${updated_path[*]}")"
  export PATH
}

refresh_command_paths() {
  local brew_bin
  for brew_bin in /opt/homebrew/bin/brew /usr/local/bin/brew /home/linuxbrew/.linuxbrew/bin/brew; do
    if [[ -x "$brew_bin" ]]; then
      eval "$("$brew_bin" shellenv 2>/dev/null || true)" || true
      break
    fi
  done

  [[ -z "${HOMEBREW_PREFIX:-}" ]] || prepend_path_if_dir "${HOMEBREW_PREFIX}/opt/curl/bin"
  prepend_path_if_dir "${HOME}/.local/bin"
  prepend_path_if_dir "${HOME}/bin"
  prepend_path_if_dir "${HOME}/.npm-global/bin"
  hash -r 2>/dev/null || true
}

need_apt_package() {
  dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -qx 'install ok installed'
}

should_install_cmd() {
  [[ $UPDATE_ONLY -eq 1 ]] || ! need_cmd "$1"
}

should_install_apt_package() {
  [[ $UPDATE_ONLY -eq 1 ]] || ! need_apt_package "$1"
}

should_update_existing() {
  [[ $UPDATE_ONLY -eq 1 ]]
}

need_macos_pkg() {
  pkgutil --pkgs "$1" >/dev/null 2>&1
}

detect_arch() {
  case "$(uname -m)" in
    x86_64|amd64) echo x86_64 ;;
    aarch64|arm64) echo arm64 ;;
    *) echo unsupported ;;
  esac
}

detect_os() {
  if [[ -n "${BOOTSTRAP_OS_OVERRIDE:-}" ]]; then
    if [[ $DRY_RUN -ne 1 ]]; then
      echo "BOOTSTRAP_OS_OVERRIDE is only allowed with --dry-run." >&2
      return 1
    fi
    case "$BOOTSTRAP_OS_OVERRIDE" in
      macos|ubuntu) echo "$BOOTSTRAP_OS_OVERRIDE"; return ;;
      *) echo "Invalid BOOTSTRAP_OS_OVERRIDE: $BOOTSTRAP_OS_OVERRIDE" >&2; return 1 ;;
    esac
  fi

  case "$(uname -s)" in
    Darwin) echo macos ;;
    Linux)
      if [[ -r /etc/os-release ]]; then
        . /etc/os-release
        case "${ID:-}" in
          ubuntu|debian) echo ubuntu ;;
          *) echo unsupported-linux ;;
        esac
      else
        echo unsupported-linux
      fi
      ;;
    *) echo unsupported ;;
  esac
}

# The VERSION_ID of /etc/os-release, such as 20.04; empty if unknown.
# BOOTSTRAP_UBUNTU_VERSION_OVERRIDE stands in for it in tests and dry runs.
os_release_version() {
  if [[ -n "${BOOTSTRAP_UBUNTU_VERSION_OVERRIDE:-}" ]]; then
    printf '%s\n' "$BOOTSTRAP_UBUNTU_VERSION_OVERRIDE"
    return 0
  fi
  [[ -r /etc/os-release ]] || return 0
  (. /etc/os-release && printf '%s\n' "${VERSION_ID:-}") 2>/dev/null || true
}

# The glibc version, such as 2.31; empty without glibc (macOS, musl) or if unknown.
# BOOTSTRAP_GLIBC_VERSION_OVERRIDE stands in for it in tests and dry runs.
glibc_version() {
  local text
  if [[ -n "${BOOTSTRAP_GLIBC_VERSION_OVERRIDE:-}" ]]; then
    printf '%s\n' "$BOOTSTRAP_GLIBC_VERSION_OVERRIDE"
    return 0
  fi
  text="$(getconf GNU_LIBC_VERSION 2>/dev/null || true)" # "glibc 2.31"
  case "$text" in
    glibc\ [0-9]*) printf '%s\n' "${text#glibc }" ;;
  esac
  return 0
}

# Whether version A is at least B, comparing dot-separated numbers (20.04 >= 20.4,
# 2.31 < 2.34); a missing part counts as 0, and anything after the digits of a part is
# ignored (3.0a is 3.0). False if A is empty.
version_at_least() {
  local a=$1 b=$2 x y
  [[ -n "$a" ]] || return 1
  while [[ -n "$a" || -n "$b" ]]; do
    x=${a%%.*}
    y=${b%%.*}
    if [[ "$a" == *.* ]]; then a=${a#*.}; else a=""; fi
    if [[ "$b" == *.* ]]; then b=${b#*.}; else b=""; fi
    x=${x%%[!0-9]*}
    y=${y%%[!0-9]*}
    x=$((10#${x:-0}))
    y=$((10#${y:-0}))
    if (( x != y )); then
      (( x > y ))
      return
    fi
  done
  return 0
}

# Record wall-clock time per phase so slow installs can be located.
begin_phase() {
  end_phase
  PHASE_NAME=$1
  PHASE_STARTED_AT=$SECONDS
}

end_phase() {
  [[ -n "${PHASE_NAME:-}" ]] || return 0
  PHASE_TIMINGS="${PHASE_TIMINGS}$(printf '  %5ds  %s' "$((SECONDS - PHASE_STARTED_AT))" "$PHASE_NAME")"$'\n'
  PHASE_NAME=""
}

print_phase_timings() {
  end_phase
  [[ -n "$PHASE_TIMINGS" ]] || return 0
  print_status_header INFO "Time spent"
  printf '%s' "$PHASE_TIMINGS"
}

run_optional_step() {
  local title=$1
  shift
  if ! "$@"; then
    print_warning "${title} install skipped" "The installer failed; bootstrap will continue so the rest of the dotfiles can still be linked."
    record_install_failure "$title" "installer failed"
  fi
}

usage() {
  cat <<'EOF'
Usage: ./bootstrap.sh [options]

Without options: install missing tools, link the dotfiles, and set up this machine.

Options:
  --link           Only link the dotfiles and own skills; install nothing.
  --update         Install missing and update existing tools only; skip relinking and
                   user config. Healthy tools already at the latest version are kept.
  --list           List all tools in the manifest and exit.
  --dry-run        Print the selected installation plan without changing the system.
  --only NAMES     Manage only comma-separated tool names; implies --update.
  --skip NAMES     Skip comma-separated tool names.
  --with NAMES     Also install optional tools that are skipped by default (see --list).
  -h, --help       Show this help message.

For cross-platform plan checks only:
  BOOTSTRAP_OS_OVERRIDE=ubuntu ./bootstrap.sh --dry-run
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --update) UPDATE_ONLY=1 ;;
      --link) LINK_ONLY=1 ;;
      --list) LIST_TOOLS=1 ;;
      --dry-run) DRY_RUN=1 ;;
      --only)
        [[ $# -ge 2 ]] || { echo "--only requires a comma-separated value." >&2; exit 1; }
        ONLY_TOOLS=$2
        UPDATE_ONLY=1
        shift
        ;;
      --only=*)
        ONLY_TOOLS=${1#*=}
        UPDATE_ONLY=1
        ;;
      --skip)
        [[ $# -ge 2 ]] || { echo "--skip requires a comma-separated value." >&2; exit 1; }
        SKIP_TOOLS=$2
        shift
        ;;
      --skip=*) SKIP_TOOLS=${1#*=} ;;
      --with)
        [[ $# -ge 2 ]] || { echo "--with requires a comma-separated value." >&2; exit 1; }
        WITH_TOOLS=$2
        shift
        ;;
      --with=*) WITH_TOOLS=${1#*=} ;;
      -h|--help) usage; exit 0 ;;
      *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
    shift
  done
  if [[ $LINK_ONLY -eq 1 && ( $UPDATE_ONLY -eq 1 || $DRY_RUN -eq 1 || -n "$SKIP_TOOLS" || -n "$WITH_TOOLS" ) ]]; then
    echo "--link cannot be combined with --update, --only, --skip, --with, or --dry-run." >&2
    exit 1
  fi
}
