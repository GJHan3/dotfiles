#!/usr/bin/env bash

install_homebrew() {
  need_cmd brew && return 0
  local installer
  installer="$(fetch_url https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" || return 1
  ensure_sudo_session || return 1
  NONINTERACTIVE=1 /bin/bash -c "$installer"
}

# Homebrew forgets the sudo password before a package first uses it, so that other packages
# cannot use it unnoticed. Only for a package that needs it, keep the session of bootstrap;
# without this variable, Homebrew just asks again.
brew_with_sudo() {
  ensure_sudo_session || return 1
  HOMEBREW_SUDO_CHECKED=1 "$@"
}

# Whether a step will need the password. An update finds that out from the new versions.
needs_admin_macos() {
  need_cmd brew || return 0
  [[ $UPDATE_ONLY -eq 0 ]] || return 1
  if tool_selected sshfs && { ! need_macos_pkg io.macfuse.installer.components.core || ! command_runs sshfs --version; }; then return 0; fi
  if tool_selected tailscale && ! installed_tailscale_macos_version >/dev/null; then return 0; fi
  return 1
}

line_list_contains() {
  case $'\n'"$1"$'\n' in
    *$'\n'"$2"$'\n'*) return 0 ;;
    *) return 1 ;;
  esac
}

# Let Homebrew resolve and download everything together, then retry one by one
# only when the batch fails so each broken formula is reported by name.
run_brew_batch() {
  local action=$1 formula
  shift
  (( $# > 0 )) || return 0
  "$BREW_BIN" "$action" "$@" && return 0
  for formula in "$@"; do
    if ! "$BREW_BIN" "$action" "$formula"; then
      print_warning "Homebrew formula ${action} failed" "Continuing after ${formula} failed."
      record_install_failure "$formula" "Homebrew ${action} failed"
    fi
  done
}

collect_brew_manifest_row() {
  local name=$1 kind=$2 package=$3 command=$4 health=$5 platform=$6 label=$7 fallback=$8
  [[ "$kind" == brew ]] || return 0
  tool_selected "$name" || return 0
  platform_matches "$platform" || return 0

  if ! line_list_contains "$BREW_INSTALLED" "$package"; then
    BREW_FORMULAE+=("$package")
  elif [[ $UPDATE_ONLY -eq 1 || "$name" == node ]] && line_list_contains "$BREW_OUTDATED" "$package"; then
    BREW_UPGRADES+=("$package")
  fi
}

install_im_select_macos() {
  local brew_bin=$1
  tool_selected im-select || return 0
  if "$brew_bin" list --formula im-select >/dev/null 2>&1; then
    [[ $UPDATE_ONLY -eq 1 ]] || return 0
    [[ -n "$("$brew_bin" outdated --formula --quiet im-select 2>/dev/null)" ]] || return 0
  fi
  "$brew_bin" tap daipeihust/tap || return 1
  if "$brew_bin" help trust >/dev/null 2>&1; then
    # Homebrew 5+ requires explicit trust for third-party tap content. Limit
    # trust to the single formula managed here instead of trusting the tap.
    "$brew_bin" trust --formula daipeihust/tap/im-select || return 1
  fi
  if ! "$brew_bin" list --formula im-select >/dev/null 2>&1; then
    "$brew_bin" install im-select || return 1
  else
    "$brew_bin" upgrade im-select || return 1
  fi
  refresh_command_paths || return 1
}

install_packages_macos() {
  local -a BREW_FORMULAE=() BREW_UPGRADES=()
  local BREW_BIN BREW_INSTALLED BREW_OUTDATED
  export HOMEBREW_NO_ASK=1 # it asks before installing dependencies otherwise
  if ! install_homebrew; then
    print_warning "Homebrew install failed" "Managed macOS packages could not be installed."
    record_install_failure homebrew "installation failed"
    return 0
  fi
  refresh_command_paths
  if [[ -x /opt/homebrew/bin/brew ]]; then
    BREW_BIN=/opt/homebrew/bin/brew
  elif [[ -x /usr/local/bin/brew ]]; then
    BREW_BIN=/usr/local/bin/brew
  elif ! BREW_BIN="$(command -v brew)"; then
    print_warning "Homebrew not found" "It was installed, but brew is not on PATH; open a new terminal and run bootstrap again."
    record_install_failure homebrew "brew not found after installation"
    return 0
  fi

  if [[ $UPDATE_ONLY -eq 1 ]]; then
    if ! retry "$BREW_BIN" update; then
      print_warning "Homebrew update failed" "Continuing with the existing package metadata."
      record_install_failure homebrew "package metadata update failed; latest versions cannot be guaranteed"
    fi
  fi
  # Query Homebrew once instead of starting it for every manifest row. Manifest
  # packages can be formulae or casks, so both are listed.
  BREW_INSTALLED="$("$BREW_BIN" list --formula -1 2>/dev/null; "$BREW_BIN" list --cask -1 2>/dev/null || true)"
  BREW_OUTDATED="$("$BREW_BIN" outdated --quiet 2>/dev/null || true)"
  for_each_manifest_tool collect_brew_manifest_row
  # Bash 3.2 treats expanding an empty array as unset under set -u.
  (( ${#BREW_FORMULAE[@]} == 0 )) || run_brew_batch install "${BREW_FORMULAE[@]}"
  (( ${#BREW_UPGRADES[@]} == 0 )) || run_brew_batch upgrade "${BREW_UPGRADES[@]}"
  refresh_command_paths
  run_optional_step im-select install_im_select_macos "$BREW_BIN"
  run_optional_step SSHFS install_sshfs_macos "$BREW_BIN"
  run_optional_step Tailscale install_tailscale_macos
  return 0
}
