#!/usr/bin/env bash
# Close a tmux pane, window, or session. Usage: close.sh pane|window|session <ID>
# When that ends a session, its clients first move to another session, if there is one,
# so that the terminal does not drop out of tmux.
# A session ID comes without its "$", which the shell that starts this script would expand.

kind=${1:-} id=${2:-}
case "$kind $id" in
  session\ [0-9]*) id="\$$id" ;;
  window\ @[0-9]* | pane\ %[0-9]*) ;;
  *) echo "usage: close.sh pane|window|session <ID>" >&2; exit 2 ;; # never guess a target
esac
session=$(tmux display-message -p -t "$id" '#{session_id}') || exit 0

ends_session() {
  [[ $kind == session ]] && return 0
  [[ $(tmux display-message -p -t "$id" '#{session_windows}') == 1 ]] || return 1
  # The agent-msg sidebar closes itself when it is the only pane left.
  [[ $kind == window || $(tmux list-panes -t "$id" -F '#{@agent_msg_sidebar}' | grep -cv 1) == 1 ]]
}

if ends_session; then
  tmux list-clients -t "$session" -F '#{client_name}' | while read -r client; do
    tmux switch-client -c "$client" -l 2>/dev/null || tmux switch-client -c "$client" -n 2>/dev/null
  done
fi
tmux "kill-$kind" -t "$id"
exit 0
