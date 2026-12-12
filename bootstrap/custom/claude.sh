#!/usr/bin/env bash

install_claude_native() {
  local launcher="${HOME}/.local/bin/claude" installer npm_root

  if "$launcher" --version >/dev/null 2>&1; then
    # A healthy native build updates itself and skips the download when current.
    if [[ $UPDATE_ONLY -eq 1 ]]; then
      "$launcher" install latest || return 1
    fi
  else
    installer="$(mktemp "${TMPDIR:-/tmp}/dotfiles-claude-install.XXXXXX")" || return 1
    if ! retry curl -fsSL https://claude.ai/install.sh -o "$installer"; then
      rm -f "$installer"
      return 1
    fi
    if ! bash "$installer" latest; then
      rm -f "$installer"
      return 1
    fi
    rm -f "$installer" || return 1
  fi

  # Verify the native binary before removing a working npm installation.
  "$launcher" --version || return 1
  if need_cmd npm; then
    npm_root="$(npm root -g)" || return 1
    if [[ -d "${npm_root}/@anthropic-ai/claude-code" ]]; then
      npm uninstall -g @anthropic-ai/claude-code || return 1
    fi
  fi
  refresh_command_paths || return 1
  if [[ "$(command -v claude)" != "$launcher" ]]; then
    print_warning "Claude Code launcher shadowed" "Ensure ~/.local/bin/claude takes precedence on PATH."
    return 1
  fi
}
