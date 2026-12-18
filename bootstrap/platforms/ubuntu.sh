#!/usr/bin/env bash

collect_apt_manifest_row() {
  local name=$1 kind=$2 package=$3 command=$4 health=$5 platform=$6 label=$7 fallback=$8
  [[ "$kind" == apt ]] || return 0
  tool_selected "$name" || return 0
  platform_matches "$platform" || return 0
  # Not "a && b" as the last command: an installed package would return 1 and end bootstrap.
  if should_install_apt_package "$package"; then
    APT_PACKAGES+=("$package")
  fi
}

run_ubuntu_release_installers() {
  tool_selected tmux && run_optional_step Tmux install_tmux_ubuntu
  tool_selected fzf && run_optional_step fzf install_fzf_ubuntu
  tool_selected neovim && install_tool_or_fallback neovim Neovim install_neovim_ubuntu
  tool_selected lazygit && run_optional_step LazyGit install_lazygit_ubuntu
  tool_selected stylua && run_optional_step StyLua install_stylua_ubuntu
  tool_selected yazi && run_optional_step Yazi install_yazi_ubuntu
  tool_selected agy && run_optional_step "Antigravity CLI" install_agy_ubuntu
  return 0
}

# Whether a step will need the password. A newer Node.js source is only known later.
needs_admin_ubuntu() {
  local -a APT_PACKAGES=()
  [[ $UPDATE_ONLY -eq 0 ]] || return 0
  for_each_manifest_tool collect_apt_manifest_row
  (( ${#APT_PACKAGES[@]} == 0 )) || return 0
  if tool_selected node && ! tool_requirement_unmet node && ! need_apt_package nodejs; then return 0; fi
  if tool_selected tailscale && { [[ ! -f "$TAILSCALE_SOURCE_FILE" ]] || ! need_apt_package tailscale; }; then return 0; fi
  return 1
}

install_packages_ubuntu() {
  local can_install_tailscale=0 package node_installer=""
  local -a APT_PACKAGES=()

  if tool_selected lazygit && [[ -f /etc/apt/sources.list.d/lazygit-team-ubuntu-release-jammy.list ]]; then
    if ! run_sudo rm -f /etc/apt/sources.list.d/lazygit-team-ubuntu-release-jammy.list; then
      print_warning "Old LazyGit PPA left" "Remove it by hand: sudo rm /etc/apt/sources.list.d/lazygit-team-ubuntu-release-jammy.list"
      record_install_failure lazygit "could not remove the old LazyGit PPA"
    fi
  fi
  # Node.js: NodeSource, or the official binary where the system is too old for it
  # (bootstrap/requirements.tsv) or NodeSource failed.
  if tool_selected node; then
    if tool_requirement_unmet node; then
      node_installer=$TOOL_FALLBACK
    elif ! ensure_nodesource_ubuntu; then
      node_installer=install_node_official_tarball
    elif should_install_apt_package nodejs; then
      APT_PACKAGES+=(nodejs)
    fi
  fi
  if tool_selected tailscale; then
    if ensure_tailscale_apt_repository; then
      can_install_tailscale=1
    else
      record_install_failure tailscale "official apt repository setup failed"
    fi
  fi
  for_each_manifest_tool collect_apt_manifest_row
  if (( can_install_tailscale == 1 )) && should_install_apt_package tailscale; then
    APT_PACKAGES+=(tailscale)
  fi

  if (( ${#APT_PACKAGES[@]} > 0 )); then
    if ! run_apt_get update; then
      print_warning "APT update failed" "Continuing with existing package metadata; latest versions cannot be guaranteed."
      record_install_failure apt "package metadata update failed"
    fi
    # Install in one transaction; retry one by one only to isolate failures.
    if ! run_apt_get install "${APT_PACKAGES[@]}"; then
      for package in "${APT_PACKAGES[@]}"; do
        if ! run_apt_get install "$package"; then
          print_warning "APT package install failed" "Continuing after ${package} failed."
          record_install_failure "$package" "apt install failed"
        fi
      done
    fi
  fi
  if tool_selected tailscale && need_cmd systemctl && need_cmd tailscale; then
    if ! systemctl is-enabled --quiet tailscaled 2>/dev/null || ! systemctl is-active --quiet tailscaled 2>/dev/null; then
      if ! run_sudo systemctl enable --now tailscaled 2>/dev/null; then
        print_warning "tailscaled not running" "Start it by hand: sudo systemctl enable --now tailscaled"
        record_install_failure tailscale "could not enable the tailscaled service"
      fi
    fi
  fi
  if [[ "$node_installer" == - ]]; then
    print_warning "Node.js skipped" "It needs ${TOOL_REQUIREMENT} ${TOOL_MINIMUM}, and this system has ${TOOL_HAVE}; install it by hand if you need it."
  elif [[ -n "$node_installer" ]]; then
    run_optional_step "Node.js" "$node_installer"
  fi
  refresh_command_paths
  if tool_selected fd && ! need_cmd fd && [[ -x /usr/bin/fdfind ]]; then
    if ! { mkdir -p "${HOME}/.local/bin" && ln -sfn /usr/bin/fdfind "${HOME}/.local/bin/fd"; }; then
      print_warning "fd not linked" "Link it by hand: ln -s /usr/bin/fdfind ~/.local/bin/fd"
      record_install_failure fd "could not link fdfind as fd"
    fi
  fi
  run_ubuntu_release_installers
  return 0
}
