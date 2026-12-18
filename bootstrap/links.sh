#!/usr/bin/env bash

# Link a managed path. Existing symlinks are replaced; real files and
# directories are moved to LINK_BACKUP_DIR first so local data is never deleted.
link_managed() {
  local source_path=$1 target=$2 backup_path
  if [[ -e "$target" && ! -L "$target" ]]; then
    backup_path="${LINK_BACKUP_DIR}/${target#"$HOME"/}"
    mkdir -p "$(dirname "$backup_path")" || return 1
    mv "$target" "$backup_path" || return 1
    printf '[INFO] Backed up %s to %s\n' "$target" "$backup_path"
  fi
  mkdir -p "$(dirname "$target")" || return 1
  ln -sfn "$source_path" "$target"
}

# Link, and on failure report it with a way to fix it by hand and go on with the other links.
link_or_report() {
  local source_path=$1 target=$2 parent
  link_managed "$source_path" "$target" && return 0
  parent="$(dirname "$target")"
  record_install_failure "Link ${target}" "could not link it to ${source_path}"
  print_warning "Link failed: ${target}" "Check that ${parent} is yours and writable (ls -ld ${parent}), then run ./bootstrap.sh --link again."
  return 0
}

# Link one skill, but never replace a skill of the same name from somewhere else.
link_skill() {
  local source_path=$1 target=$2
  if [[ -e "$target" || -L "$target" ]] && [[ "$(readlink "$target" 2>/dev/null)" != "${AGENTS_DIR}/skills/"* ]]; then
    print_warning "Skill not linked" "${target} already exists; rename ${source_path}."
    return 0
  fi
  link_or_report "$source_path" "$target"
}

# Own skills are the folders in agents/skills; each one is linked separately, next to
# skills that other installers manage. Codex and agy read ~/.agents/skills.
link_agent_skills() {
  local skill_dir target_dir link
  for target_dir in "${HOME}/.agents/skills" "${HOME}/.claude/skills"; do
    for link in "$target_dir"/*; do
      # Remove links to skills that were deleted from this repository.
      if [[ -L "$link" && ! -e "$link" && "$(readlink "$link" 2>/dev/null || true)" == "${AGENTS_DIR}/skills/"* ]]; then
        if ! rm "$link"; then
          record_install_failure "Link ${link}" "could not remove the link to a deleted skill"
          print_warning "Old skill link left: ${link}" "Remove it by hand: rm ${link}"
        fi
      fi
    done
    for skill_dir in "${AGENTS_DIR}"/skills/*; do
      [[ -f "${skill_dir}/SKILL.md" ]] || continue
      link_skill "$skill_dir" "${target_dir}/${skill_dir##*/}"
    done
  done
}

# Own MCP servers: agents/mcp/<name>/<name>.sh becomes the command <name>.
link_agent_commands() {
  local server_dir name
  for server_dir in "${AGENTS_DIR}"/mcp/*; do
    name=${server_dir##*/}
    [[ -x "${server_dir}/${name}.sh" ]] || continue
    link_or_report "${server_dir}/${name}.sh" "${HOME}/.local/bin/${name}"
  done
}

install_yazi_plugins() {
  (cd "${HOME}/.config/yazi" && ya pkg install)
}

# Every link is tried; those that fail are in the summary at the end, which is what makes
# bootstrap return non-zero.
link_dotfiles() {
  local pair
  if ! mkdir -p "${HOME}/.config/zsh/local"; then
    record_install_failure "Directory ${HOME}/.config/zsh/local" "could not create it"
    print_warning "Directory not created: ${HOME}/.config/zsh/local" "Check that ${HOME}/.config is yours and writable (ls -ld ${HOME}/.config)."
  fi
  if ! ensure_codex_xauthority_bridge; then
    record_install_failure "Link ${HOME}/.codex-home/.Xauthority" "could not link it"
    print_warning "Link failed: ${HOME}/.codex-home/.Xauthority" "Check that ${HOME}/.codex-home is yours and writable (ls -ld ${HOME}/.codex-home)."
  fi
  for pair in \
    "zsh/.zshrc|.zshrc" \
    "zsh/.zprofile|.zprofile" \
    "zsh/.p10k.zsh|.p10k.zsh" \
    "config/wezterm/wezterm.lua|.wezterm.lua" \
    "config/zsh/path.zsh|.config/zsh/path.zsh" \
    "bin/clipimg|bin/clipimg" \
    "tmux/.tmux.conf|.tmux.conf" \
    "tmux|.config/tmux" \
    "config/git|.config/git" \
    "config/nvim|.config/nvim" \
    "config/yazi|.config/yazi"; do
    link_or_report "${DOTFILES_DIR}/${pair%%|*}" "${HOME}/${pair#*|}"
  done
  link_agent_commands
  link_agent_skills
  if need_cmd ya; then
    run_optional_step "Yazi plugins" install_yazi_plugins
  elif tool_selected yazi; then
    print_warning "Yazi plugins not installed" "The ya command is missing. Once Yazi is installed, run ./bootstrap.sh --link again."
  fi
  printf 'Linked dotfiles from %s\n' "$DOTFILES_DIR"
}
