#!/usr/bin/env bash
# Load the tmux config again after it changed, such as by a git pull, so that nobody has to do
# it by hand or restart tmux. The status line runs this all the time; it prints nothing.
config="$HOME/.tmux.conf"
echo # the status line waits for a first line
option() { tmux show-options -gqv "$1"; }

now=$(date -r "$config" +%s 2>/dev/null) || { sleep 5; exit 0; } # follows the link
# This only runs while a terminal is connected, so the file may have changed between the start
# of tmux and the first run.
if [[ -z "$(option @config_loaded)" ]] && ((now <= $(tmux display-message -p '#{start_time}'))); then
  tmux set-option -g @config_loaded "$now"
elif [[ "$now" != "$(option @config_loaded)" ]]; then
  # Wait until the file stays the same, because it may still be written.
  if [[ "$now" == "$(option @config_seen)" ]]; then
    tmux set-option -g @config_loaded "$now" # also after an error, which would come back every time
    if problem=$(tmux source-file "$config" 2>&1); then
      text='tmux config reloaded'
    else
      text="tmux config has an error: ${problem%%$'\n'*}"
      text=${text//#/##} # display-message expands formats and time codes
      text=${text//%/%%}
    fi
    tmux list-clients -F '#{client_name}' | while read -r client; do tmux display-message -c "$client" -d 4000 "$text"; done
  else
    tmux set-option -g @config_seen "$now"
  fi
fi
sleep 5
