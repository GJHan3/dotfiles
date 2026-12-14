#!/usr/bin/env -S zsh -f
# Edit a tmux session, window, or pane name in a one-line popup drawn over its label.
# Usage: rename-inline.sh session|window|pane|new-session
# "new-session" asks for a name, then creates that session or switches to it.
# Enter saves, Esc cancels. An empty name resets a window or pane and keeps a session.

# Without a UTF-8 locale, tmux and zsh would not read Chinese names as characters.
case ${LC_ALL:-${LC_CTYPE:-${LANG:-}}} in
  *[Uu][Tt][Ff]*8*) ;;
  *) [[ $OSTYPE == darwin* ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8 ;;
esac

# Edit $name in one line; fails when cancelled. zle is not used, because in a terminal with
# one line it counts Chinese characters as one column and then mixes them up.
edit_name() {
  local prompt=$1 left=$name right='' key seq columns shown rest saved
  saved=$(stty -g) || return 1
  stty -echo -icanon -isig -ixon min 1 time 0
  {
    while true; do
      columns=${"$(stty size)"#* } # the popup gets its size only after this has started
      # Scroll sideways so that the cursor stays visible. (m) counts columns.
      shown=$prompt$left
      if (( ${(m)#shown} >= columns )); then
        while (( ${(m)#shown} >= columns - 1 )); do shown=${shown#?}; done
        shown="<$shown"
      fi
      rest=$right
      while (( ${(m)#shown} + ${(m)#rest} >= columns )); do rest=${rest%?}; done
      print -rn -- $'\r\e[K'"$shown$rest"$'\r'
      (( ${(m)#shown} == 0 )) || print -n -- "\e[${(m)#shown}C"

      read -rk 1 key || return 1
      if [[ $key == $'\e' ]]; then
        read -rk 1 -t 0.05 seq || return 1 # Esc alone
        [[ $seq == [\[O] ]] || continue
        while read -rk 1 -t 0.05 key; do
          seq+=$key
          [[ $key != [A-Za-z~] ]] || break
        done
        case $seq in
          ?D) key=$'\x02' ;;
          ?C) key=$'\x06' ;;
          ?H | '[1~' | '[7~') key=$'\x01' ;;
          ?F | '[4~' | '[8~') key=$'\x05' ;;
          '[3~') key=$'\x04' ;;
          *) continue ;;
        esac
      fi
      case $key in
        $'\r' | $'\n') name=$left$right; return 0 ;;
        $'\x03' | $'\x07') return 1 ;;                                           # Ctrl-C, Ctrl-G
        $'\x7f' | $'\b') left=${left%?} ;;
        $'\x04') right=${right#?} ;;                                             # Ctrl-D, Delete
        $'\x02') [[ -z $left ]] || { right=${left[-1]}$right; left=${left%?}; } ;; # Ctrl-B, Left
        $'\x06') [[ -z $right ]] || { left+=${right[1]}; right=${right#?}; } ;;    # Ctrl-F, Right
        $'\x01') right=$left$right left='' ;;                                    # Ctrl-A, Home
        $'\x05') left=$left$right right='' ;;                                    # Ctrl-E, End
        $'\x15') left='' right='' ;;                                             # Ctrl-U
        $'\x0b') right='' ;;                                                     # Ctrl-K
        $'\x17') left=${left%${left##*[! ]}}; left=${left%${left##* }} ;;        # Ctrl-W
        [[:cntrl:]]) ;;
        *) left+=$key ;;
      esac
    done
  } always { stty "$saved" }
}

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

old_name=$name
edit_name "${prompt:-}" || exit 0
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
