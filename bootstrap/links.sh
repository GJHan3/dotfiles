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
  if need_cmd ya; then
    run_optional_step "Yazi plugins" install_yazi_plugins
  fi
  printf 'Linked dotfiles from %s\n' "$DOTFILES_DIR"
}
