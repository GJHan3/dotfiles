# X11 forwarding helpers. Host selection comes from ssh.zsh.

_ssh_x11_locally_available() {
  emulate -L zsh

  if [[ "$DOTFILES_OS" == "macos" ]]; then
    [[ -n "${DISPLAY:-}" ]] || return 1
    [[ -x /usr/X11/bin/xauth ]] || return 1
    pgrep -x XQuartz >/dev/null 2>&1 || return 1
    return 0
  fi

  [[ -n "${DISPLAY:-}" || -n "${WAYLAND_DISPLAY:-}" ]]
}

_ssh_supports_x11_forwarding() {
  emulate -L zsh

  local host="$1"

  _ssh_x11_locally_available || return 1

  ssh \
    -o BatchMode=yes \
    -o ConnectTimeout=5 \
    -o ForwardX11=yes \
    -o ForwardX11Trusted=yes \
    -o ExitOnForwardFailure=yes \
    -o RequestTTY=no \
    "$host" "true" >/dev/null 2>&1
}

sshs() {
  emulate -L zsh

  local host="${1:-}"

  if [[ -z "$host" ]]; then
    host="$(_sshfs_select_host)" || return 1
  fi

  [[ -z "$host" ]] && return 1

  ssh -Y "$host"
}

sshx11check() {
  emulate -L zsh

  local host="${1:-}"
  local script_path="$DOTFILES_REPO_DIR/scripts/check-remote-x11.sh"

  if [[ -z "$host" ]]; then
    host="$(_sshfs_select_host)" || return 1
  fi

  [[ -z "$host" ]] && return 1

  if [[ ! -f "$script_path" ]]; then
    echo "Script not found: $script_path"
    return 1
  fi

  ssh "$host" 'sh -s' < "$script_path"
}

sshx11() {
  emulate -L zsh

  local host="${1:-}"
  local script_path="$DOTFILES_REPO_DIR/scripts/setup-remote-x11.sh"
  local remote_tmp=""
  local remote_tmp_quoted=""

  if [[ -z "$host" ]]; then
    host="$(_sshfs_select_host)" || return 1
  fi

  [[ -z "$host" ]] && return 1

  if [[ ! -f "$script_path" ]]; then
    echo "Script not found: $script_path"
    return 1
  fi

  remote_tmp="$(ssh "$host" 'mktemp /tmp/setup-remote-x11.XXXXXX')" || return 1
  remote_tmp_quoted="${(q)remote_tmp}"

  if ! ssh "$host" "cat > $remote_tmp_quoted && chmod 700 $remote_tmp_quoted" < "$script_path"; then
    ssh "$host" "rm -f $remote_tmp_quoted" >/dev/null 2>&1 || true
    return 1
  fi

  ssh -tt "$host" "sh $remote_tmp_quoted; exit_code=\$?; rm -f $remote_tmp_quoted; exit \$exit_code"
}

xqallow() {
  "$DOTFILES_REPO_DIR/scripts/xquartz-allow-localhost.sh" "$@"
}
