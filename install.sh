#!/usr/bin/env zsh

set -euo pipefail

DOTFILES_DIR="${0:A:h}"
BACKUP_DIR="$HOME/.local/state/dotfiles-backup/$(date +%Y%m%d-%H%M%S)-$$"

# Link a managed path. Existing symlinks are replaced; real files and
# directories are moved to BACKUP_DIR first so local data is never deleted.
link_managed() {
  local source_path="$1" target="$2" backup_path

  if [[ -e "$target" && ! -L "$target" ]]; then
    backup_path="$BACKUP_DIR/${target#$HOME/}"
    mkdir -p "${backup_path:h}"
    mv "$target" "$backup_path"
    printf '[INFO] Backed up %s to %s\n' "$target" "$backup_path"
  fi
  ln -sfn "$source_path" "$target"
}

mkdir -p "$HOME/.config"
mkdir -p "$HOME/.config/zsh/local"
mkdir -p "$HOME/.codex-home"
mkdir -p "$HOME/bin"

ln -sfn "$HOME/.Xauthority" "$HOME/.codex-home/.Xauthority"

link_managed "$DOTFILES_DIR/zsh/.zshrc" "$HOME/.zshrc"
link_managed "$DOTFILES_DIR/zsh/.zprofile" "$HOME/.zprofile"
link_managed "$DOTFILES_DIR/zsh/.p10k.zsh" "$HOME/.p10k.zsh"
link_managed "$DOTFILES_DIR/config/wezterm/wezterm.lua" "$HOME/.wezterm.lua"
link_managed "$DOTFILES_DIR/config/zsh/path.zsh" "$HOME/.config/zsh/path.zsh"
link_managed "$DOTFILES_DIR/bin/clipimg" "$HOME/bin/clipimg"
if [[ -L "$HOME/bin/opencode" ]] && [[ "$(readlink "$HOME/bin/opencode")" == "$DOTFILES_DIR/bin/opencode" ]]; then
  rm -f "$HOME/bin/opencode"
fi
link_managed "$DOTFILES_DIR/tmux/.tmux.conf" "$HOME/.tmux.conf"
link_managed "$DOTFILES_DIR/tmux" "$HOME/.config/tmux"
link_managed "$DOTFILES_DIR/config/git" "$HOME/.config/git"
link_managed "$DOTFILES_DIR/config/nvim" "$HOME/.config/nvim"
link_managed "$DOTFILES_DIR/config/yazi" "$HOME/.config/yazi"

if command -v ya >/dev/null 2>&1; then
  (cd "$HOME/.config/yazi" && ya pkg install)
fi

echo "linked dotfiles from $DOTFILES_DIR"
