#!/usr/bin/env -S zsh -f
# Edit a tmux session, window, or pane name in a one-line popup drawn over its label.
# Usage: rename-inline.sh session|window|pane|new-session
# "new-session" asks for a name, then creates that session or switches to it.
# Enter saves, Esc cancels. An empty name resets a window or pane and keeps a session.

kind=$1
case $kind in
  session) info=$(tmux display-message -p '#{session_id} #{session_name}') ;;
  window) info=$(tmux display-message -p '#{window_id} #{window_name}') ;;
  pane)   info=$(tmux display-message -p '#{pane_id} #{E:@pane_label}') ;; # as on the label
  new-session) info=$(tmux display-message -p '#{client_name} ') prompt='new session: ' ;;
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
old_name=$name
vared -p "${prompt:-}" name 2>/dev/null || exit 0
# Unchanged: do not turn an automatic name into a fixed one.
[[ $name != "$old_name" ]] || exit 0

if [[ $kind == new-session ]]; then
  name=${name//[.:]/_} # tmux does the same, because targets use these characters
  tmux has-session -t "=$name" 2>/dev/null ||
    tmux new-session -d -s "$name" -c "$(tmux display-message -p '#{pane_current_path}')" || exit 0
  tmux switch-client -c "$target" -t "=$name"
elif [[ $kind == session ]]; then
  [[ -n $name ]] || exit 0
  tmux rename-session -t "$target" -- "$name" 2>/dev/null ||
    tmux display-message -d 3000 "cannot rename session, name already used: $name"
elif [[ $kind == window ]]; then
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
# Agents have unique names, so this may add a number.
[[ $kind != pane || ! -x ~/.local/bin/agent-msg ]] || ~/.local/bin/agent-msg list --all >/dev/null 2>&1
exit 0
