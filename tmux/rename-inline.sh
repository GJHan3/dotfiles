#!/usr/bin/env -S zsh -f
# Edit a tmux window or pane name in a one-line popup drawn over its label.
# Usage: rename-inline.sh window|pane   (Enter saves, Esc cancels, empty resets)

kind=$1
case $kind in
  window) info=$(tmux display-message -p '#{window_id} #{window_name}') ;;
  pane)   info=$(tmux display-message -p '#{pane_id} #{@pane_name}') ;;
  *) exit 2 ;;
esac
target=${info%% *}
name=${info#* }

# Scroll sideways instead of wrapping: the popup has a single line.
setopt single_line_zle
KEYTIMEOUT=5
bindkey -e
bindkey '\e' send-break
bindkey '^U' kill-whole-line
vared name 2>/dev/null || exit 0

if [[ $kind == window ]]; then
  if [[ -n $name ]]; then
    tmux rename-window -t "$target" -- "$name"
  else
    tmux set-option -wu -t "$target" automatic-rename
  fi
elif [[ -n $name ]]; then
  tmux set-option -p -t "$target" @pane_name "$name"
else
  tmux set-option -pu -t "$target" @pane_name
fi
