#!/usr/bin/env -S zsh -f
# Edit a tmux session, window, or pane name in a one-line box drawn over its label.
# Usage: rename-inline.sh open session|window|pane|new-session <client> <pane ID> <column>
# "new-session" asks for a name, then creates that session or switches to it.
# "text" edits the option @edit_text of the pane for another program, on the row given last, and
# signals "tmux wait-for" with the channel edit-<pane ID> when it is done.
# Enter or a click outside the box saves, Esc cancels. An empty name resets a window or pane
# and keeps a session.

# Without a UTF-8 locale, tmux and zsh would not read Chinese names as characters.
case ${LC_ALL:-${LC_CTYPE:-${LANG:-}}} in
  *[Uu][Tt][Ff]*8*) ;;
  *) [[ $OSTYPE == darwin* ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8 ;;
esac

# The columns for a text and the cursor after it.
box_width() { print -r -- $(( ${(m)#1} + 1 )); }

resize_box() {
  if [[ -n $on_label ]]; then
    tmux resize-pane -t "$TMUX_PANE" -x "$1" \; set-option -p -t "$pane" @rename_space "${(l:$1 - 1:)}"
  else
    tmux resize-pane -t "$TMUX_PANE" -x "$1"
  fi
}

# Edit $name in one line; fails when cancelled. zle is not used, because in a terminal with
# one line it counts Chinese characters as one column and then mixes them up.
edit_name() {
  local prompt=$1 left=$name right='' key seq columns shown rest saved all
  local most=${2:-0} on_label=${3:-} # most: 0 for a box that keeps its size
  [[ $kind != text ]] || most=0
  saved=$(stty -g) || return 1
  trap 'name=$left$right; save; [[ -z $on_label ]] || tmux set-option -pu -t "$pane" @rename_space; exit 0' HUP # a click outside closed the box
  stty -echo -icanon -isig -ixon min 1 time 0
  print -n '\e[1 q\e]12;#c53b53\a' # a blinking red block as the cursor
  {
    while true; do
      # Take all that was typed before drawing: an input method sends several characters at once.
      if ! read -rk 1 -t 0 key; then
        if (( most )); then
          # As wide as the text. On a pane label, @rename_space moves what follows the name.
          all=$(box_width "$prompt$left$right")
          (( all > 1 )) || all=2 # an empty @rename_space would show the old name
          (( all <= most )) || all=$most
          # The terminal size follows later, so do not ask for it.
          [[ $all == "$columns" ]] || { columns=$all; resize_box "$columns"; }
        else
          columns=${"$(stty size)"#* } # the popup gets its size only after this has started
        fi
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
      fi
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
  } always {
    stty "$saved"
    [[ -z $on_label ]] || tmux set-option -pu -t "$pane" @rename_space
  }
}

# Set $target and $name for $kind.
read_name() {
  local info
  prompt=''
  case $kind in
    session) info=$(tmux display-message -p -t "$pane" '#{session_id} #{session_name}') ;;
    window) info=$(tmux display-message -p -t "$pane" '#{window_id} #{window_name}') ;;
    pane)   info=$(tmux display-message -p -t "$pane" '#{pane_id} #{E:@pane_label}') ;; # as on the label
    new-session) info="$client " prompt='new session: ' ;;
    text) info=$(tmux display-message -p -t "$pane" '#{pane_id} #{@edit_text}') ;;
    *) exit 2 ;;
  esac
  target=${info%% *}
  name=${info#* }
}

if [[ $1 == open ]]; then
  kind=$2 client=$3 pane=$4 column=$5 width=30 # keep this much room for longer names
  [[ $pane == %<-> && $column == <-> ]] || exit 2
  size=($(tmux display-message -p -t "$pane" '#{window_width} #{window_height} #{pane_top} #{client_height}')) || exit 1
  if [[ $kind == text ]]; then
    read_name
    width=$(( ${(m)#name} + 20 ))
    (( width >= 60 )) || width=60
    (( width <= size[1] )) || width=$size[1]
    column=$(( size[1] - width ))
  fi
  (( column <= size[1] - width )) || column=$(( size[1] > width ? size[1] - width : 0 ))
  box=("$0" "$kind" "$client" "$pane")
  style='fg=#1b1d2b,bg=#ffd866,bold' # unlike any label, so that it stands out
  if [[ $(tmux list-commands new-pane 2>/dev/null) == *-X\ x-position* ]]; then
    # A modal pane (tmux 3.8+) closes when the mouse is clicked outside it; a popup ignores that.
    # It cannot cover the status line, so there it is drawn right above.
    row=$(( size[2] - 1 ))
    # The label gets the look of an inactive pane, in which the name is 3 columns further left.
    [[ $kind != pane || ${6:-} == status ]] || { row=$(( size[3] - 1 )); (( column < 3 )) || (( column -= 3 )); on_label=1; }
    read_name
    most=$(( size[1] - column ))
    [[ $kind == text ]] && row=$6 || width=$(box_width "$prompt$name")
    (( width <= most )) || width=$most
    label=$(tmux display-message -p -t "$pane" '#{pane_index} #{E:@pane_label}')
    tmux new-pane -A -O -K -C -B none -s "$style" -x "$width" -y 1 -X "$column" -Y "$(( row > 0 ? row : 0 ))" \
      -t "$pane" "${box[@]}" "$most" "${on_label:-}" \; set-option -p @rename_box "$label"
  else
    [[ $kind == pane && ${6:-} != status ]] && row=$size[3] || row=$size[4]
    [[ $kind != text ]] || row=$(( $6 + 1 ))
    tmux display-popup -c "$client" -B -E -h 1 -w "$width" -s "$style" -x "$column" -y "$row" "${(j: :)${(@q)box}}"
  fi
  exit
fi

kind=$1 client=$2 pane=$3
zshexit() { [[ $kind != text ]] || tmux wait-for -S "edit-$pane" }
read_name
old_name=$name

save() {
  trap '' HUP # once is enough
  # Unchanged: do not turn an automatic name into a fixed one.
  [[ $name != "$old_name" ]] || return 0

  if [[ $kind == new-session ]]; then
    name=${name//[.:]/_} # tmux does the same, because targets use these characters
    tmux has-session -t "=$name" 2>/dev/null ||
      tmux new-session -d -s "$name" -c "$(tmux display-message -p -t "$pane" '#{pane_current_path}')" || return 0
    tmux switch-client -c "$target" -t "=$name"
  elif [[ $kind == session ]]; then
    [[ -n $name ]] || return 0
    tmux rename-session -t "$target" -- "$name" 2>/dev/null ||
      tmux display-message -d 3000 "cannot rename session, name already used: $name"
  elif [[ $kind == text ]]; then
    tmux set-option -p -t "$target" -- @edit_text "$name"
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
}

edit_name "$prompt" "${4:-0}" "${5:-}" || exit 0
save
exit 0
