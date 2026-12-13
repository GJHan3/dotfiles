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

# Link one skill, but never replace a skill of the same name from somewhere else.
link_skill() {
  local source_path=$1 target=$2
  if [[ -e "$target" || -L "$target" ]] && [[ "$(readlink "$target" 2>/dev/null)" != "${AGENTS_DIR}/skills/"* ]]; then
    print_warning "Skill not linked" "${target} already exists; rename ${source_path}."
    return 0
  fi
  link_managed "$source_path" "$target"
}

# Own skills are the folders in agents/skills; each one is linked separately, next to
# skills that other installers manage. Codex and agy read ~/.agents/skills.
link_agent_skills() {
  local skill_dir target_dir link
  for target_dir in "${HOME}/.agents/skills" "${HOME}/.claude/skills"; do
    for link in "$target_dir"/*; do
      # Remove links to skills that were deleted from this repository.
      if [[ -L "$link" && ! -e "$link" && "$(readlink "$link")" == "${AGENTS_DIR}/skills/"* ]]; then
        rm "$link" || return 1
      fi
    done
    for skill_dir in "${AGENTS_DIR}"/skills/*; do
      [[ -f "${skill_dir}/SKILL.md" ]] || continue
      link_skill "$skill_dir" "${target_dir}/${skill_dir##*/}" || return 1
    done
  done
}

# Own MCP servers: agents/mcp/<name>/<name>.sh becomes the command <name>.
link_agent_commands() {
  local server_dir name
  for server_dir in "${AGENTS_DIR}"/mcp/*; do
    name=${server_dir##*/}
    [[ -x "${server_dir}/${name}.sh" ]] || continue
    link_managed "${server_dir}/${name}.sh" "${HOME}/.local/bin/${name}" || return 1
  done
}

install_yazi_plugins() {
  (cd "${HOME}/.config/yazi" && ya pkg install)
}

link_dotfiles() {
  mkdir -p "${HOME}/.config/zsh/local"
  ensure_codex_xauthority_bridge
  link_managed "${DOTFILES_DIR}/zsh/.zshrc" "${HOME}/.zshrc"
  link_managed "${DOTFILES_DIR}/zsh/.zprofile" "${HOME}/.zprofile"
  link_managed "${DOTFILES_DIR}/zsh/.p10k.zsh" "${HOME}/.p10k.zsh"
  link_managed "${DOTFILES_DIR}/config/wezterm/wezterm.lua" "${HOME}/.wezterm.lua"
  link_managed "${DOTFILES_DIR}/config/zsh/path.zsh" "${HOME}/.config/zsh/path.zsh"
  link_managed "${DOTFILES_DIR}/bin/clipimg" "${HOME}/bin/clipimg"
  link_managed "${DOTFILES_DIR}/tmux/.tmux.conf" "${HOME}/.tmux.conf"
  link_managed "${DOTFILES_DIR}/tmux" "${HOME}/.config/tmux"
  link_managed "${DOTFILES_DIR}/config/git" "${HOME}/.config/git"
  link_managed "${DOTFILES_DIR}/config/nvim" "${HOME}/.config/nvim"
  link_managed "${DOTFILES_DIR}/config/yazi" "${HOME}/.config/yazi"
  link_agent_commands
  link_agent_skills
  if need_cmd ya; then
    run_optional_step "Yazi plugins" install_yazi_plugins
  fi
  printf 'Linked dotfiles from %s\n' "$DOTFILES_DIR"
}
