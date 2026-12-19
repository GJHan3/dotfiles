#!/usr/bin/env bash
# Let AI agents in tmux panes talk to each other in the open. Plain targets stay in the
# same tmux session; "session:target" reaches another one.
# A message is typed into the target agent's input box, so the user sees everything.
# daemon.mjs queues the messages and calls "deliver" here to type them.
set -uo pipefail

# Messages per pair of agents in a window of time, so that agents cannot talk forever. Within
# a team, which includes its leader, there is no limit by default. The user can change these in
# the sidebar, which writes them to SETTINGS_FILE.
MAX_MESSAGES=30
MAX_TEAM_MESSAGES=0 # 0: no limit
WINDOW_MINUTES=30
SETTINGS_FILE="${XDG_CONFIG_HOME:-${HOME}/.config}/agent-msg/team.json"
SIDEBAR_WIDTH=36
HOSTS_FILE="${XDG_CONFIG_HOME:-${HOME}/.config}/agent-msg/hosts" # SSH names, one per line
# Agents may start this with a short PATH.
PATH="${PATH}:/opt/homebrew/bin:/usr/local/bin:${HOME}/.local/bin"
NOT_READY=75 # tells the daemon to try again later
STUCK=76 # the text is in the input box, but was not submitted
STUCK_UNSEEN=77 # the text could not be seen in the input box after pasting; Enter was not pressed
ENTER_WAITS='0.2 1 2' # seconds before each Enter, until the text has left the input box

# tmux replaces the prompt characters with "_" unless the locale is UTF-8.
case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
  *[Uu][Tt][Ff]*8*) ;;
  *) [[ "$(uname)" == Darwin ]] && export LC_ALL=en_US.UTF-8 || export LC_ALL=C.UTF-8 ;;
esac

usage() {
  cat <<'TEXT'
Usage:
  agent-msg list [--all]             List the agents in this tmux session, or in all of them
  agent-msg list --hosts             List the agents on the machines you allowed
  agent-msg hosts                    List the machines in your SSH config and which are allowed
  agent-msg hosts on | off <name>    Allow a machine and install agent-msg there, or stop using it
  agent-msg ask <target> <message>   Ask another agent something; it is told to reply
  agent-msg reply <number> <message> Answer the question with that number
  agent-msg tell <target> <message>  Send a notice that needs no reply
  agent-msg send <target> <message>  Reply if the target has an open question for you, else ask
  agent-msg log [count]              Show recent messages
  agent-msg status | stop            Show or stop the background daemon
  agent-msg sidebar                  Open or close a pane that shows all of this, in every window
  agent-msg mcp                      Run as an MCP server (started by the agents)
  agent-msg reset                    Clear the message limits (for the user)
  agent-msg clear-waiting            Empty the list of questions waiting for an answer (for the user)
  agent-msg prompt-answers [notify|low|all]
                                     Whether leaders may answer confirmation boxes of their members (for the user)
  agent-msg answer-prompt <member> <box> <option>
                                     Answer a confirmation box of your team member, if the user allows it
  agent-msg propose                  Ask the user to open a team; reads JSON: goal, members (for agents)
  agent-msg experts                  List the experts that a team can have
  agent-msg plan                     Save the plan of your team; reads JSON: now, steps (for team leads)
  agent-msg retro <round>            Show the facts of a round of a team, and its retrospective
  agent-msg retro write              Save the retrospective of a round; reads JSON: round, items (for team leads)
  agent-msg rules list | show <id>   List the rules for teams, or show one with its history
  agent-msg rules accept | reject | revoke <id>
                                     Decide about a proposed rule, or revoke one (for the user)
  agent-msg rules propose            Propose a rule after a retrospective; reads JSON (for team leads)
  agent-msg skills list | show <id>  List the skills for teams, or show one with all its commands
  agent-msg skills accept | reject | revoke <id>
                                     Decide about a proposed skill, or revoke one (for the user)
  agent-msg skills propose           Propose a skill from repeated commands; reads JSON (for team leads)

A message of "-" is read from stdin. --from <pane> after the command names your own pane.
<target> is a pane ID such as %8, a pane name, or an agent type that is open only once.
Write session:<target>, such as blog:codex, for an agent in another tmux session.
Write host/<target>, such as gpu/blog:codex, to ask an agent on another machine that the user
allowed with "agent-msg hosts on". It needs tmux, Node.js, and SSH login with a key.
TEXT
}

die() { echo "agent-msg: $*" >&2; exit 1; }

show() { tmux display-message -p -t "$1" "$2"; }

# Sandboxes such as the one in Codex block the tmux socket. Say so plainly, so that the
# agent asks its user for approval instead of giving up.
check_tmux() {
  local error
  error=$(tmux list-sessions 2>&1 >/dev/null) && return 0
  case "$error" in
    *'not permitted'* | *'ermission denied'*)
      die "NOT SENT: your sandbox blocks tmux. This command must run outside the sandbox; ask your user to approve it." ;;
    *) die "cannot reach tmux: $error" ;;
  esac
}

# The pane this command belongs to. Some agents drop the tmux variables from the
# environment, so fall back to the pane whose process is an ancestor of this one.
find_self() {
  local pane
  if [[ -n "${TMUX:-}" && -n "${TMUX_PANE:-}" ]]; then echo "$TMUX_PANE"; return; fi
  pane=$(find_ancestor_pane)
  if [[ -n "$pane" ]]; then echo "$pane"; return; fi
  [[ -z "$FROM" ]] || tmux list-panes -a -F '#{pane_id}' | LC_ALL=C awk -v p="$FROM" '$1 == p { print $1 }'
}
# The pane whose process this one descends from, or nothing: only the processes, never what the
# caller says. Codex starts its MCP servers outside of the sandbox, without TMUX_PANE, as a child.
find_ancestor_pane() {
  local panes pid=$$ pane
  panes=$(tmux list-panes -a -F '#{pane_pid} #{pane_id}') || return 0
  while [[ -n "$pid" ]] && ((pid > 1)); do
    pane=$(LC_ALL=C awk -v p="$pid" '$1 == p { print $2 }' <<<"$panes")
    if [[ -n "$pane" ]]; then echo "$pane"; return; fi
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
  done
}

# An ssh pane counts as the agent that was opened through it. The daemon learns from the
# other machine which one that is and keeps "<kind> <machine>" in @ssh_agent; it only holds
# for a connection to that machine. Other machines (AGENT_MSG_LOCAL) are not told about them.
KIND_FORMAT='#{pane_current_command} #{@ssh_agent} #{@ssh_host}'
agent_kind() {
  local command kind host login
  read -r command kind host login _ <<<"$1"
  if [[ "$command" == ssh ]]; then
    [[ -z "${AGENT_MSG_LOCAL:-}" && -n "$login" && "$host" == "$login" ]] || return 0
    command=$kind
  fi
  case "$command" in
    codex*) echo codex ;;
    agy | antigravity) echo agy ;;
    claude) echo claude ;;
    *) [[ "$command" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && echo claude ;; # named after its version
  esac
}

# Print "<pane> <kind> <name>" for every agent in a session, or everywhere with "all".
# Names are unique in a team (@team_name), and for agents without one in their tmux session:
# the pane name the user chose, or the type, and a number when another agent there has it already. A pane remembers its name in @agent_name, so that it
# does not change when another agent quits; @agent_base tells what it was made from.
# Compare names only with LC_ALL=C: otherwise awk on macOS takes all Chinese names for equal.
agents() {
  local pane kind name session base changed
  local tab=$'\t'
  tmux list-panes -a -F "#{pane_id}${tab}#{session_id}${tab}${KIND_FORMAT}${tab}#{@agent_base}${tab}#{@agent_name}${tab}#{@pane_name}${tab}#{@team_name}" |
    while IFS= read -r name; do
      kind=${name#*"$tab"*"$tab"}
      kind=$(agent_kind "${kind%%"$tab"*}")
      [[ -z "$kind" ]] || printf '%s\t%s\n' "$kind" "$name"
    done |
    LC_ALL=C awk -F '\t' '
      function take(i, name) { names[i] = name; taken[scope[i], name] = 1 }
      { n++; kind[n] = $1; pane[n] = $2; session[n] = $3; old_base[n] = $5; old[n] = $6
        chosen[n] = ($7 != ""); base[n] = chosen[n] ? $7 : $1
        scope[n] = $8 == "" ? "session " $3 : "team " $8 }
      END {
        for (i = 1; i <= n; i++) { # the oldest pane first
          for (k = i; k > 1 && substr(pane[order[k - 1]], 2) + 0 > substr(pane[i], 2) + 0; k--) order[k] = order[k - 1]
          order[k] = i
        }
        # Names the user chose come first, and of each kind those that exist already.
        for (round = 1; round <= 4; round++)
          for (k = 1; k <= n; k++) {
            i = order[k]
            if (names[i] != "" || chosen[i] != (round <= 2)) continue
            if (round % 2) { if (old_base[i] == base[i] && old[i] != "" && !((scope[i], old[i]) in taken)) take(i, old[i]); continue }
            name = base[i]
            for (number = 2; (scope[i], name) in taken; number++) name = base[i] "-" number
            take(i, name)
          }
        for (i = 1; i <= n; i++)
          printf "%s\t%s\t%s\t%s\t%s\t%s\n", pane[i], session[i], kind[i], (old[i] != names[i] || old_base[i] != base[i]) ? "new" : "same", base[i], names[i]
      }' |
    while IFS=$tab read -r pane session kind changed base name; do
      [[ "$changed" == same ]] || tmux set-option -p -t "$pane" @agent_base "$base" \; set-option -p -t "$pane" @agent_name "$name" 2>/dev/null || true
      [[ "$1" != all && "$1" != "$session" ]] || echo "$pane $kind $name"
    done
}

# Session ID for an exact session name; tmux itself would also accept a prefix.
session_id() {
  tmux list-sessions -F '#{session_id} #{session_name}' |
    LC_ALL=C awk -v n="$1" '{ id = $1; sub(/^[^ ]+ /, ""); if ($0 == n) print id }'
}

# Read what a pane shows with one call to tmux: SESSION, TITLE, the cursor, and the lines in
# BOX (where the cursor is), ABOVE, and BELOW. tests/screens/ keeps such screens of real agents.
SCREEN_FORMAT='#{cursor_x}|#{cursor_y}|#{cursor_flag}|#{pane_in_mode}|#{session_name}|#{pane_title}'
read_screen() {
  parse_screen < <(tmux display-message -p -t "$1" "$SCREEN_FORMAT" \; capture-pane -p -t "$1")
}
parse_screen() {
  local line i=0
  SESSION='' TITLE='' CURSOR_X='' CURSOR_Y='' CURSOR_ON='' IN_MODE='' BOX='' ABOVE='' BELOW=''
  IFS='|' read -r CURSOR_X CURSOR_Y CURSOR_ON IN_MODE SESSION TITLE
  while IFS= read -r line; do
    if ((i < CURSOR_Y)); then ABOVE+=$'\n'$line; elif ((i == CURSOR_Y)); then BOX=$line; else BELOW+=$'\n'$line; fi
    i=$((i + 1))
  done
}

# Ready means an empty input box: the cursor sits right after the prompt character.
# Permission dialogs, menus, and half-typed text all fail this check.
is_ready() { read_screen "$1" && screen_ready; }
screen_ready() {
  [[ "$CURSOR_ON" == 1 && "$IN_MODE" == 0 && "$CURSOR_X" == 2 ]] || return 1
  # A text of several lines can fill the box of Codex, which then shows its end only, with the
  # cursor at the first line it shows; the text goes on in the line below. An empty box has a
  # border there, or in a low pane an empty line and then the status lines of Codex.
  local next=${BELOW#$'\n'}
  next=${next%%$'\n'*}
  case "$next" in
    *────* | *'esc to interrupt'* | *'esc to cancel'*) ;;
    *[![:space:]]*) return 1 ;;
  esac
  case "$BOX" in
    '❯ '[0-9].* | '› '[0-9].* | '> '[0-9].*) return 1 ;;
    '❯'* | '›'* | '>'*) return 0 ;;
  esac
  return 1
}

# Working means that the agent is on a task. Most can take a message meanwhile, so this is
# separate from being ready, and only for showing. All of them say how to interrupt them
# below the input box; Codex starts with a line above it, and its title with a spinner.
screen_working() {
  case "$BELOW" in *'esc to interrupt'* | *$'\n''esc to cancel'*) return 0 ;; esac
  case "$TITLE" in '⠋'* | '⠙'* | '⠹'* | '⠸'* | '⠼'* | '⠴'* | '⠦'* | '⠧'* | '⠇'* | '⠏'*) return 0 ;; esac # not [...]: Bash 3.2 compares bytes there
  [[ "$ABOVE" == *$'\n'[•◦]' Working ('*'esc to interrupt)'* ]]
}

# Waiting for an approval request to be reviewed: in auto mode Codex has a model review a command
# before it runs it, and that can take half an hour. Meanwhile it takes no messages, and only Esc
# in its pane ends it early; agent-msg never presses it. See "任务 #1093" in docs/delivery-design.md.
# One in a line: a pattern that the status line matches as a whole, without its bullet ("• " or
# "◦ ", which blink); then what it is. A narrow pane cuts the line with "…" and does not wrap it:
# "(12s • esc…" at 40 columns, and no time at all at 30 (tests/screens/codex-review-*).
# The same words alone, or with other words in parentheses, are in the conversation, not the status.
REVIEW_LINES='Reviewing approval request ([0-9]*	Codex has a model review a command that it wants to run; the time must follow
Reviewing approval request …	the same, cut before the time
Reviewing approval request…	the same, cut right after the words'
# After read_screen: returns 0 when the last line of ABOVE that starts with a bullet, the status line
# of Codex, is such a line. Sets REVIEW_SECS to the time that it shows in seconds, or to nothing when
# it shows none, and REVIEW_CMD to the command on the line "└ ..." right below it, without the shell
# that runs it, in 80 characters at most; a cut one keeps its "…".
screen_reviewing() {
  local found status command pattern _ word secs=0 n
  REVIEW_SECS='' REVIEW_CMD=''
  found=$(printf '%s\n' "${ABOVE#$'\n'}" | awk '
    /^(•|◦) / { status = $0; command = ""; next_line = 1; next }
    next_line { next_line = 0; line = $0; sub(/^[ \t]+/, "", line); if (index(line, "└ ") == 1) command = substr(line, index(line, " ") + 1) }
    END { if (status != "") printf "%s\t%s\n", status, command }')
  [[ -n "$found" ]] || return 1
  status=${found%%$'\t'*} command=${found#*$'\t'}
  case "$status" in '• '*) status=${status#• } ;; '◦ '*) status=${status#◦ } ;; *) return 1 ;; esac
  status=${status%"${status##*[![:space:]]}"}
  while IFS=$'\t' read -r pattern _; do
    # shellcheck disable=SC2053 # a pattern
    [[ -n "$pattern" && "$status" == $pattern ]] && break
    pattern=''
  done <<<"$REVIEW_LINES"
  [[ -n "$pattern" ]] || return 1
  # The time: "45s", "27m 06s", "1h 02m 03s" right after the parenthesis; without it, no review.
  if [[ "$status" == *'('* ]]; then
    for word in ${status#*(}; do
      [[ "$word" =~ ^([0-9]+)([hms])$ ]] || break
      n=$((10#${BASH_REMATCH[1]}))
      case ${BASH_REMATCH[2]} in h) secs=$((secs + n * 3600)) ;; m) secs=$((secs + n * 60)) ;; s) secs=$((secs + n)) ;; esac
      REVIEW_SECS=$secs
    done
    [[ -n "$REVIEW_SECS" ]] || return 1
  fi
  # The command without "<shell> -lc " and the quote that opens it; the closing one may be cut.
  if [[ "$command" =~ ^[^[:space:]]*sh\ -l?c\ (.*)$ ]]; then
    command=${BASH_REMATCH[1]}
    case "$command" in
      \'*) command=${command#\'}; command=${command%\'} ;;
      \"*) command=${command#\"}; command=${command%\"} ;;
    esac
  fi
  command=${command%"${command##*[![:space:]]}"}
  ((${#command} <= 80)) || command="${command:0:80}…"
  REVIEW_CMD=$command
  return 0
}
# A number of seconds in short: 45s, 5m, 1h2m.
short_time() {
  if (($1 < 60)); then echo "${1}s"; elif (($1 < 3600)); then echo "$(($1 / 60))m"; else echo "$(($1 / 3600))h$(($1 % 3600 / 60))m"; fi
}

screen_state() {
  read_screen "$1"
  judge_screen
}
# A read-only view over the input box, such as the transcript of Codex, comes before working: it
# takes no messages, and only the user can leave it. Reviewing comes between them.
judge_screen() {
  STATE=busy
  if screen_ready; then
    STATE=ready
    ! screen_background || STATE=bg
  fi
  ! screen_working || STATE=working
  ! screen_reviewing || STATE=reviewing
  ! screen_browsing || STATE=browsing
}

# The read-only views of agents over their input box, one in a line: a pattern that the last line
# that is not empty matches as a whole (without its indent), the tmux key that its footer names to
# leave the view ("-" when it is not known), and what it is. From the real screens in tests/screens/,
# see "任务 #835" in docs/delivery-design.md. Never another key: Enter rewinds in the Browsing view
# of Codex and expands its activity, and Esc in its transcript (Ctrl+T) opens Browsing. Codex
# still shows its input box below some of them, with the cursor hidden; "New activity · ↓ Back to
# bottom" above stays after leaving, so it tells nothing.
BROWSE_VIEWS='*Showing detailed transcript · *	C-o	the detailed transcript of Claude (Ctrl+O); "working · " comes first while it works
*Showing detailed transcript…	C-o	the same, cut in a narrow pane while it works
Browsing · *esc back*	Escape	the Browsing view of Codex, to rewind to a prompt
*q close*esc browse prompts*	q	the transcript of Codex (Ctrl+T)
*enter expand · esc back	Escape	the activity of a tool in Codex (F4); "↓ next · " and "↑ previous · " come first in wider panes
*enter collapse · esc back	Escape	the same, with the activity expanded'
# After read_screen: returns 0 in such a view, and sets LEAVE_KEY to its key, or to nothing.
screen_browsing() {
  local last pattern key _
  LEAVE_KEY=''
  ! screen_ready || return 1 # with an input box, the words are only in the conversation
  last=$(printf '%s\n%s\n%s\n' "${ABOVE#$'\n'}" "$BOX" "${BELOW#$'\n'}" | grep -v '^[[:space:]]*$' | tail -n 1)
  last=${last#"${last%%[![:space:]]*}"}
  last=${last%"${last##*[![:space:]]}"}
  while IFS=$'\t' read -r pattern key _; do
    # shellcheck disable=SC2053 # a pattern
    [[ -n "$pattern" && "$last" == $pattern ]] || continue
    [[ "$key" == - ]] || LEAVE_KEY=$key
    return 0
  done <<<"$BROWSE_VIEWS"
  return 1
}

# Why a message cannot be typed now, after read_screen of a pane that is not ready: one word,
# and for a read-only view the agent and the key that leaves it.
not_ready_reason() {
  local rest='' # what follows the prompt character in the input box; Claude puts a no-break space after it
  case "$BOX" in '❯'*) rest=${BOX#❯} ;; '›'*) rest=${BOX#›} ;; '>'*) rest=${BOX#>} ;; esac
  rest=${rest//$'\xc2\xa0'/ }
  if screen_browsing; then
    echo "browsing $(agent_kind "$(show "$1" "$KIND_FORMAT" 2>/dev/null)") ${LEAVE_KEY}"
  elif screen_reviewing; then
    echo reviewing
  elif screen_asks; then
    echo asks
  elif [[ "$CURSOR_ON" == 1 && "$IN_MODE" == 0 && "$CURSOR_X" -gt 2 && "$rest" == *[![:space:]]* ]]; then # an empty box may show a suggestion
    echo typed
  else
    echo busy
  fi
}

# For the daemon: press the key that the footer of a read-only view names, once, and wait up to
# 2 seconds for the view to go. Returns 1 when it is still there, or there is no such key.
leave_browse() {
  local i
  read_screen "$1" && screen_browsing && [[ -n "$LEAVE_KEY" ]] || return 1
  tmux send-keys -t "$1" "$LEAVE_KEY" || return 1
  for ((i = 0; i < 10; i++)); do
    sleep 0.2
    read_screen "$1" || return 1
    screen_browsing || return 0
  done
  return 1
}

# Idle at its prompt, but with commands running in the background, such as tests: sets BG to their
# number, after read_screen, and returns 0 when there are some. Only where the agents say so: the
# status line of Claude below the box; in a low pane without it, the line of Claude at the end of
# a turn, wrapped, right above the box; and the line of Codex right above the box, which may wrap
# too. A conversation can show the same words, but then something else comes after them.
screen_background() {
  local line status='' shells='(^|· )([0-9]+) shells?( ·|$)' ended='^✻ .* · ([0-9]+) shells? still running$' codex='^ +([0-9]+) background terminals? r'
  BG=0
  while IFS= read -r line; do
    line=${line#"${line%%[![:space:]]*}"}
    if [[ "$line" =~ $shells ]]; then BG=${BASH_REMATCH[2]}; return 0; fi
  done <<<"${BELOW#$'\n'}"
  # The last lines above the top border of the box: joined without their indent, and the first one.
  status=$(printf '%s\n' "${ABOVE#$'\n'}" | awk '
    { line[NR] = $0; if (index($0, "────")) border = NR }
    END {
      last = border - 1
      while (last > 0 && line[last] !~ /[^ \t]/) last--
      if (last < 1) exit
      first = last
      while (first > 1 && line[first - 1] ~ /[^ \t]/) first--
      for (i = first; i <= last; i++) { text = line[i]; sub(/^[ \t]+/, "", text); joined = joined (i > first ? " " : "") text }
      print joined; print line[first]
    }')
  [[ -n "$status" ]] || return 1
  if [[ "${status%%$'\n'*}" =~ $ended ]]; then BG=${BASH_REMATCH[1]}; return 0; fi
  if [[ "${status#*$'\n'}" =~ $codex ]]; then BG=${BASH_REMATCH[1]}; return 0; fi
  return 1
}

# A new version of Claude or Codex may look different, and be judged wrongly. So once for each
# version on this machine, open it in a tmux server of its own, without a task, and check that
# it is judged ready, also in a low pane, and busy with text typed. A wrong judgment is shown
# to the user, with its screen kept in the state directory for tests/screens/. The daemon
# starts this now and then; it runs in the background and does nothing for known versions.
# An agent may first ask something, such as whether to trust a folder or new hooks. Only the
# user may answer that, so they are told once, and the version is tried again once a day.
self_check() {
  local dir=${AGENT_MSG_STATE_DIR:-${XDG_STATE_HOME:-${HOME}/.local/state}/agent-msg} agent version place waiting result
  mkdir -p "${dir}/screens" && mkdir "${dir}/self-check.lock" 2>/dev/null || return 0
  place=$(git -C "$PROGRAM_DIR" rev-parse --show-toplevel 2>/dev/null) || place=$HOME # a folder it trusts
  for agent in claude codex; do
    command -v "$agent" >/dev/null || continue
    version=$("$agent" --version 2>/dev/null | head -n 1)
    [[ -n "$version" ]] && ! grep -qxF "${agent} ${version}" "${dir}/checked" 2>/dev/null || continue
    waiting="${dir}/waiting-${agent}"
    [[ -n "${1:-}" || "$(cat "$waiting" 2>/dev/null)" != "$version" || -z "$(find "$waiting" -mtime -1)" ]] || continue
    result=0
    check_agent "$agent" "$place" "${dir}/screens/${agent}-${version//[^A-Za-z0-9.]/_}" || result=$?
    if ((result == 2)); then
      [[ -z "${1:-}" && "$(cat "$waiting" 2>/dev/null)" == "$version" ]] ||
        notice "${agent} asks you something when it starts; open it in ${place} and answer"
      echo "$version" >"$waiting"
      continue
    fi
    rm -f "$waiting"
    ((result == 0)) || notice "${agent} ${version} is not judged right; see ${dir}/screens"
    echo "${agent} ${version}" >>"${dir}/checked" # once, also when it failed
  done
  rmdir "${dir}/self-check.lock"
}

# Whether the screen shows a menu with numbered choices, one of them selected, or Claude's menu
# without numbers: a line that starts with ❯, and the footer "enter to confirm". As findPrompt in
# prompts.mjs.
screen_asks() {
  local screen="${ABOVE}"$'\n'"${BOX}${BELOW}"
  grep -qE '^ *(❯|›|>) [0-9]+\. ' <<<"$screen" && return 0
  grep -qiE '^ *enter to confirm' <<<"$screen" && grep -qE '^ *❯ [^ ]' <<<"$screen"
}

# check_agent <agent> <folder> <file prefix>: whether its screens are judged right. Returns 2
# when it asks the user something, so that they cannot be judged.
check_agent() {
  local server="agent-msg-check-$$" start=$1 result=0
  [[ "$1" != codex ]] || start="codex -c check_for_update_on_startup=false"
  on_check() { tmux -L "$server" "$@"; }
  judged() { # judged <state> <name>: wait up to $3 seconds for it; set result and keep the screen if not
    local i
    for ((i = 0; i < ${3:-3} * 2; i++)); do
      parse_screen < <(on_check display-message -p -t check: "$SCREEN_FORMAT" \; capture-pane -p -t check:)
      if screen_asks; then result=2; return 1; fi
      judge_screen
      [[ "$STATE" != "$1" ]] || return 0
      sleep 0.5
    done
    { on_check display-message -p -t check: "$SCREEN_FORMAT"; on_check capture-pane -p -t check:; } >"${4}-${2}.${1}.txt"
    result=1
    return 1
  }
  on_check -f /dev/null new-session -d -s check -x 120 -y 30 -c "$2" "$start" || return 1
  if judged ready idle 60 "$3"; then
    sleep 5 # Codex shows its input box first, and asks about hooks a few seconds later
    on_check resize-window -t check: -y 18
    judged ready low 3 "$3"
    if ((result != 2)); then
      on_check send-keys -t check: -l 'agent-msg check'
      judged busy typed 3 "$3"
    fi
  fi
  on_check kill-server
  return "$result"
}

# Find a target by pane ID or name first, then by agent type, inside one session.
find_agent() {
  local found matches
  found=$(agents "$1")
  matches=$(LC_ALL=C awk -v t="$2" '{ name = $0; sub(/^[^ ]+ [^ ]+ /, "", name) } $1 == t || name == t { print $1 }' <<<"$found")
  [[ -n "$matches" ]] || matches=$(LC_ALL=C awk -v t="$2" '$2 == t { print $1 }' <<<"$found")
  echo "$matches"
}

# A member of a team by its name, or without one the team lead.
find_in_team() {
  tmux list-panes -a -F $'#{pane_id}\t#{@team_lead}\t#{@team_name}' |
    FOUND=$(agents all) TEAM=$1 NAME=${2:-} LC_ALL=C awk -F '\t' '
      BEGIN {
        count = split(ENVIRON["FOUND"], lines, "\n")
        for (i = 1; i <= count; i++) {
          pane = name = lines[i]
          sub(/ .*/, "", pane); sub(/^[^ ]+ [^ ]+ /, "", name)
          names[pane] = name
        }
        name = ENVIRON["NAME"]
        if (name == "组长") name = ""
      }
      $3 == ENVIRON["TEAM"] && ($1 in names) && (name == "" ? $2 == 1 : names[$1] == name) { print $1 }'
}

# "session:name", "team:name", or the name of a team for its lead.
find_elsewhere() {
  local matches='' session
  if [[ "$1" == *:* ]]; then
    session=$(session_id "${1%%:*}")
    [[ -z "$session" ]] || matches=$(find_agent "$session" "${1#*:}")
    [[ -n "$matches" && "$matches" != *$'\n'* ]] || matches=$(find_in_team "${1%%:*}" "${1#*:}" | grep . || echo "$matches")
  else
    matches=$(find_in_team "$1")
  fi
  echo "$matches"
}

resolve() {
  local matches='' team=''
  # Two teams in a session can have the same names, so the own team comes first.
  [[ -z "$SELF" ]] || team=$(show "$SELF" '#{@team_name}')
  [[ -z "$team" ]] || matches=$(find_in_team "$team" "$1")
  [[ -n "$matches" ]] || matches=$(find_agent "$SELF_SESSION" "$1")
  [[ -n "$matches" ]] || matches=$(find_elsewhere "$1")
  [[ -n "$matches" || "$1" != *:* || -n "$(session_id "${1%%:*}")" || -n "$(find_in_team "${1%%:*}")" ]] ||
    die "no tmux session or team called '${1%%:*}'; run: agent-msg list --all"
  [[ -n "$matches" ]] ||
    die "no agent called '$1' here; run: agent-msg list. For another tmux session use session:target, and for a team its name or team:target, see: agent-msg list --all. Do not pick another agent yourself: ask your user which one they mean"
  [[ "$matches" != *$'\n'* ]] || die "'$1' matches several panes; use team:target or a pane ID: ${matches//$'\n'/ }"
  echo "$matches"
}

# SSH names the user allowed.
HOST_PATTERN='^[A-Za-z0-9][A-Za-z0-9._@-]*$'
hosts() { [[ ! -f "$HOSTS_FILE" ]] || grep -E "$HOST_PATTERN" "$HOSTS_FILE"; }

# Names in an SSH config file and the files it includes.
ssh_names() {
  local key rest file
  local -a words
  [[ -f "$1" && "$2" -lt 5 ]] || return 0
  while read -r key rest || [[ -n "$key" ]]; do
    read -ra words <<<"${rest%$'\r'}"
    case "$key" in
      [Hh][Oo][Ss][Tt]) ((${#words[@]} == 0)) || printf '%s\n' "${words[@]}" | grep -E "$HOST_PATTERN" ;;
      [Ii][Nn][Cc][Ll][Uu][Dd][Ee])
        for rest in ${words[@]+"${words[@]}"}; do
          rest=${rest//\"/}
          case "$rest" in
            '~/'*) rest="${HOME}/${rest#??}" ;;
            /*) ;;
            *) rest="${HOME}/.ssh/${rest}" ;;
          esac
          while read -r file; do ssh_names "$file" $(($2 + 1)); done < <(compgen -G "$rest")
        done
        ;;
    esac
  done <"$1"
}

list_choices() {
  local allowed name
  allowed=$(hosts)
  { [[ -z "$allowed" ]] || echo "$allowed"; ssh_names "${HOME}/.ssh/config" 0; } | awk '!seen[$0]++' |
    while read -r name; do
      if grep -qxF -- "$name" <<<"$allowed"; then echo "on   $name"; else echo "off  $name"; fi
    done
}

choose_host() {
  local name=${2:-} rest
  [[ -z "$SELF" || -z "$(agent_kind "$(show "$SELF" "$KIND_FORMAT")")" ]] || die "only the user may choose machines"
  [[ "$name" =~ $HOST_PATTERN ]] || die "use: agent-msg hosts on <SSH name>, or: agent-msg hosts off <SSH name>"
  case "$1" in
    on)
      install_there "$name" || exit 1
      hosts | grep -qxF -- "$name" && return
      mkdir -p "$(dirname "$HOSTS_FILE")"
      [[ ! -s "$HOSTS_FILE" || -z "$(tail -c 1 "$HOSTS_FILE")" ]] || echo >>"$HOSTS_FILE"
      echo "$name" >>"$HOSTS_FILE" || die "cannot write ${HOSTS_FILE}"
      echo "$name is allowed now."
      ;;
    off)
      if hosts | grep -qxF -- "$name"; then
        rest=$(grep -vxF -- "$name" "$HOSTS_FILE")
        printf '%s' "${rest:+$rest$'\n'}" >"$HOSTS_FILE" || die "cannot write ${HOSTS_FILE}"
      fi
      node "$DAEMON" forget "$name"
      echo "$name is no longer used. agent-msg stays installed there, in ~/.local/share/agent-msg."
      ;;
    *) usage >&2; exit 2 ;;
  esac
}

# Run a sh script on another machine. It must not contain single quotes.
on_host() {
  ssh -T -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ForwardAgent=no -o ForwardX11=no \
    -o ClearAllForwardings=yes -- "$1" "sh -c '$2'"
}

# Give another machine the same version of this program. The daemon runs this before it
# connects. A copy that something else manages, such as a dotfiles checkout, is left alone.
PROGRAM_FILES='agent-msg.sh mcp.mjs sidebar.mjs markdown.mjs team.mjs integration.mjs repo.mjs repo-settings.mjs repo-view.mjs claude-trust.mjs archive.mjs experts.mjs common.mjs store.mjs ssh.mjs remote.mjs daemon.mjs size.mjs roles.mjs prompts.mjs waiting.mjs retro.mjs retro-view.mjs rules.mjs ops.mjs skills.mjs reviewing.mjs models.mjs models.json sidebar-models.mjs codex-sandbox.mjs commit.mjs state-io.mjs'
install_there() {
  local host=$1 found errors own
  errors=$(mktemp) || return 1
  found=$(on_host "$host" '
    PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin"
    for name in bash node tmux tar; do
      command -v $name >/dev/null || { echo "agent-msg-needs $name"; exit; }
    done
    link="$HOME/.local/bin/agent-msg"
    dir="$HOME/.local/share/agent-msg"
    if [ ! -e "$link" ]; then echo "agent-msg-version none"; exit; fi
    real=$(readlink "$link")
    if [ "$real" != "$dir/agent-msg.sh" ]; then
      echo "agent-msg-version managed $(grep "^const PROTOCOL = " "$(dirname "$real")/daemon.mjs")"
      exit
    fi
    cd "$dir" && echo "agent-msg-version $(cat '"$PROGRAM_FILES"' | cksum)"' </dev/null 2>"$errors")
  if [[ "$found" == *'agent-msg-needs '* ]]; then
    rm -f "$errors"
    echo "agent-msg: ${found##*agent-msg-needs } is not installed on ${host}" >&2
    return 3
  elif [[ "$found" != *'agent-msg-version '* ]]; then
    found=$(grep . "$errors" | tail -n 1)
    rm -f "$errors"
    echo "agent-msg: ${found:-no usable answer from ${host}}" >&2
    return 1
  fi
  rm -f "$errors"
  found=${found##*agent-msg-version }
  # shellcheck disable=SC2086
  own=$(cd "$PROGRAM_DIR" && cat $PROGRAM_FILES | cksum)
  if [[ "$found" == managed* ]]; then
    [[ "$found" != "managed $(grep '^const PROTOCOL = ' "$DAEMON")" ]] || return 0
    echo "agent-msg: ${host} has another version of agent-msg, from its own dotfiles; update them there" >&2
    return 3
  fi
  [[ "$found" != "$own" ]] || return 0
  # Each file is replaced in one step, and daemon.mjs last, because it needs the others.
  # shellcheck disable=SC2086
  (cd "$PROGRAM_DIR" && COPYFILE_DISABLE=1 tar -cf - $PROGRAM_FILES) | on_host "$host" '
    set -e
    umask 077
    dir="$HOME/.local/share/agent-msg"
    mkdir -p "$dir" "$HOME/.local/bin"
    new=$(mktemp -d "$dir/new.XXXXXX")
    trap "rm -rf \"$new\"" EXIT
    tar -xf - -C "$new"
    for name in '"$PROGRAM_FILES"'; do mv -f "$new/$name" "$dir/$name"; done
    [ -e "$HOME/.local/bin/agent-msg" ] || ln -sf "$dir/agent-msg.sh" "$HOME/.local/bin/agent-msg"' >/dev/null 2>&1 ||
    { echo "agent-msg: could not install agent-msg on ${host}" >&2; return 1; }
}

list_hosts() {
  local host
  [[ -n "$(hosts)" ]] || die "no machines yet; the user chooses them in the sidebar, or with: agent-msg hosts on <SSH name>"
  hosts | while read -r host; do
    echo "Host: $host"
    ssh -T -o BatchMode=yes -o ConnectTimeout=10 -o ForwardAgent=no -o ForwardX11=no -- "$host" \
      "~/.local/bin/agent-msg list --all" </dev/null 2>&1 | grep -v '^Your own pane' | sed 's/^/  /'
  done
}

# For a question from another machine: where the target is, as tab-separated values.
address() {
  local matches
  matches=$(find_agent all "$1")
  [[ -n "$matches" ]] || matches=$(find_elsewhere "$1")
  [[ -n "$matches" ]] || die "no agent called '$1' there; run: agent-msg list --hosts. Do not pick another agent yourself: ask your user which one they mean"
  [[ "$matches" != *$'\n'* ]] || die "'$1' matches several panes there; use session:target or a pane ID: ${matches//$'\n'/ }"
  printf '%s\t%s\t%s\t%s\n' "$SERVER" "$matches" "$(label "$matches")" "$(name_of "$matches")"
}

# The other side of an SSH connection: who came in from a pane of a tmux elsewhere. The ssh
# function in this repository's zsh/.zshrc sends that pane in LC_AGENT_MSG_PANE. Prints
# "session <pane> <name>" for a tmux session open there, and "agent <pane> <kind>" for an
# agent that runs without tmux.
visitors() {
  local pid name place stat tty kind seen=' '
  tmux list-clients -F '#{client_pid} #{session_name}' 2>/dev/null | while read -r pid name; do
    place=$(visitor_pane "$pid") && echo "session $place $name"
  done
  # Only programs in the foreground of a terminal; of several in one pane, the first.
  ps -u "$(id -u)" -o pid=,stat=,tty=,args= | sort -n | while read -r pid stat tty name _; do
    kind=$(agent_kind "${name##*/}")
    [[ -n "$kind" && "$stat" == *+* && "$tty" != '?'* ]] || continue
    place=$(visitor_pane "$pid" outside) || continue
    [[ "$seen" != *" $place "* ]] || continue
    seen+="$place "
    echo "agent $place $kind"
  done
}
# The pane in the environment of a process; with a second argument, only outside tmux.
visitor_pane() {
  local env
  if [[ -r "/proc/$1/environ" ]]; then
    env=$(tr '\0' '\n' <"/proc/$1/environ" 2>/dev/null)
  else
    env=$(ps -wwE -o command= -p "$1" 2>/dev/null | tr ' ' '\n')
  fi
  [[ -z "${2:-}" ]] || ! grep -q '^TMUX=' <<<"$env" || return 1
  env=$(grep -m 1 -E '^LC_AGENT_MSG_PANE=[0-9]+:%[0-9]+$' <<<"$env") && echo "${env#*=}"
}

# This side: note on the panes which agents were opened through ssh on a machine.
# mark_ssh <machine> [<pane>=<kind>...]
mark_ssh() {
  local host=$1 pane now entry kind
  shift
  tmux list-panes -a -F '#{pane_id} #{@ssh_agent}' | while read -r pane now; do
    kind=''
    for entry in "$@"; do [[ "${entry%%=*}" != "$pane" ]] || kind=${entry#*=}; done
    if [[ -n "$kind" ]]; then
      [[ "$now" == "$kind $host" ]] || tmux set-option -p -t "$pane" @ssh_agent "$kind $host"
    elif [[ "$now" == *" $host" ]]; then
      tmux set-option -pu -t "$pane" @ssh_agent
    fi
  done
}
# Ask the machines that ssh panes lead to, as far as the user allowed them, before a lookup.
refresh_ssh() {
  local name
  local -a names=()
  [[ -z "${AGENT_MSG_LOCAL:-}${AGENT_MSG_CACHED:-}" ]] || return 0
  while read -r name; do
    ! hosts | grep -qxF -- "$name" || names+=("$name")
  done < <(tmux list-panes -a -F '#{pane_current_command} #{@ssh_host}' | awk '$1 == "ssh" && $2 != "" { print $2 }' | sort -u)
  ((${#names[@]} == 0)) || AGENT_MSG_TMUX=$SERVER node "$DAEMON" visit "${names[@]}" >/dev/null 2>&1
}

# An agent that runs without tmux, opened through ssh from another machine, can only answer
# a question. That machine typed the question into it and registered it here.
reply_without_tmux() {
  local question=$1 place=$2 text
  shift 2
  [[ -z "${LC_AGENT_MSG_PANE:-}" || "ssh:$LC_AGENT_MSG_PANE" == "$place" ]] || die "question #$question was sent to another agent"
  text="$*"
  [[ "$text" != - ]] || text=$(cat)
  [[ -n "$text" ]] || die "the message is empty"
  printf '%s' "$text" | AGENT_MSG_TMUX=ssh node "$DAEMON" submit reply "$question" '' "$place" '' '' ''
}

# This side: print "<pane> <window> <pane number>" for those panes where ssh still runs.
ssh_panes() {
  local pane
  for pane in "$@"; do
    show "$pane" '#{?#{==:#{pane_current_command},ssh},#{pane_id} #{window_index} #{pane_index},}' 2>/dev/null
  done
}

# "session:name", or "team:name" for the members of a team.
label() {
  local name
  name=$(name_of "$1")
  echo "$(show "$1" '#{?#{@team_name},#{@team_name},#{session_name}}'):${name:-$1}"
}

# Show a line in the status bar of every client, whichever session it displays.
notice() {
  local text="agent-msg: $1" client
  # display-message expands tmux formats and time codes, so escape both.
  text=${text//#/##}
  text=${text//%/%%}
  tmux list-clients -F '#{client_name}' 2>/dev/null | while read -r client; do
    tmux display-message -c "$client" -d 5000 "$text"
  done
}

# A number from the settings, such as "teamMessages", or the default in "$2".
setting() {
  local value
  value=$(sed -n "s/.*\"$1\" *: *\([0-9][0-9]*\).*/\1/p" "$SETTINGS_FILE" 2>/dev/null | head -n 1)
  echo "${value:-$2}"
}

# Whether two panes are in the same team, or one opened the team of the other.
same_team() {
  local a b
  [[ "$2" == %* ]] || return 1
  a=$(show "$1" $'#{@team_id}\t#{@agent_lead}' 2>/dev/null) || return 1
  b=$(show "$2" $'#{@team_id}\t#{@agent_lead}' 2>/dev/null) || return 1
  [[ -n "${a%%$'\t'*}" && "${a%%$'\t'*}" == "${b%%$'\t'*}" ]] || [[ "${a#*$'\t'}" == "$2" || "${b#*$'\t'}" == "$1" ]]
}

# A message within a team may change its plan: mark that on the team lead, if it takes part.
# Saving the plan clears the mark, see team.mjs. "plan-check" reads it.
plan_due() {
  local pane
  same_team "$1" "$2" || return 0
  for pane in "$1" "$2"; do
    [[ "$(show "$pane" '#{@team_lead}')" != 1 ]] || tmux set-option -p -t "$pane" @plan_due "$(date +%s)"
  done
}

# The Stop hook of a team lead that runs Claude: it may not end its turn before the plan is
# up to date. The hook gets JSON on stdin; it asks only once in a row.
plan_check() {
  local input pane=${TMUX_PANE:-}
  input=$(cat)
  [[ -n "$pane" && ! "$input" =~ \"stop_hook_active\":\ *true ]] || return 0
  [[ "$(show "$pane" '#{@team_lead}' 2>/dev/null)" == 1 && -n "$(show "$pane" '#{@plan_due}' 2>/dev/null)" ]] || return 0
  printf '{"decision":"block","reason":"%s"}\n' "结束这一轮前，先用 update_team_plan 更新团队计划：这一轮有派活、汇报或交结果，计划还没跟上。没有变化也保存一次，然后再结束。"
}

# The daemon delivered question "$3" from "$1" to "$2". When that is a task from the leader of a
# team to its team lead, the plan of the team is out of date until the lead writes a new one, and
# a round of the team starts: "round <team id>" tells the daemon, see retro.mjs.
task_arrived() {
  local sender=$1 target=$2 id=$3 team
  [[ -n "$sender" ]] || return 0
  [[ "$(show "$target" '#{@team_lead}' 2>/dev/null)" == 1 && "$(show "$target" '#{@agent_lead}' 2>/dev/null)" == "$sender" ]] || return 0
  team=$(show "$target" '#{@team_id}')
  [[ -n "$team" ]] || return 0
  AGENT_MSG_TMUX=$(tmux display-message -p '#{socket_path},#{pid},0') node "${PROGRAM_DIR}/team.mjs" stale "$team" "$id" "$target"
  echo "round $team"
}

# Count messages between two panes, so that agents cannot talk forever. "$3": the other
# one as it was written.
count_message() {
  local a=${1#%} b=${2#%} key now start marks limit window
  if same_team "$1" "$2"; then limit=$(setting teamMessages "$MAX_TEAM_MESSAGES"); else limit=$(setting messages "$MAX_MESSAGES"); fi
  ((limit > 0)) || return 0
  window=$(($(setting minutes "$WINDOW_MINUTES") * 60))
  [[ "$b" == *[!0-9]* ]] || ((a < b)) || { key=$a; a=$b; b=$key; } # b may be another machine
  key="@agent_msg_${a}_${b}"
  now=$(date +%s)
  read -r start marks <<<"$(tmux show-options -gqv "$key")"
  if [[ -z "${start:-}" ]] || ((now - start > window)); then tmux set-option -g "$key" "$now "; fi
  # One mark per message: appending is atomic, so parallel senders are all counted.
  tmux set-option -ga "$key" x
  read -r start marks <<<"$(tmux show-options -gqv "$key")"
  COUNT=${#marks}
  ((COUNT <= limit)) && return 0
  # The sidebar shows this until the user clears the counts.
  tmux set-option -g @agent_msg_limited "$(label "$1") ↔ $([[ "$2" == %* ]] && label "$2" || echo "$3")"
  die "limit of ${limit} messages in $((window / 60)) minutes reached with this agent. Stop here and tell the user; only the user may clear it, in the sidebar or with: agent-msg reset"
}

# Name and address of a pane as the agent in "$2" would write them: the address names the
# tmux session only when it is a different one.
name_of() {
  local name
  name=$(agents all | LC_ALL=C awk -v p="$1" '$1 == p { sub(/^[^ ]+ [^ ]+ /, ""); print }')
  [[ -n "$name" ]] || name=$(show "$1" '#{@pane_name}') # not an agent
  echo "$name"
}
address_for() {
  if [[ "$(show "$1" '#{session_id}')" == "$(show "$2" '#{session_id}')" ]]; then
    echo "$1"
  else
    echo "$(show "$1" '#{session_name}'):$1" # tmux would expand the % itself
  fi
}

# An agent may settle on a similar name on its own. mcp.mjs passes what the user called the
# recipient, and this stops unless that means the same agent. check_name <to> <pane or address>
check_name() {
  local said=${AGENT_MSG_USER_SAID:-} to=$1 target=$2 lower
  [[ -n "$said" ]] || return 0
  lower=$(tr '[:upper:]' '[:lower:]' <<<"$said")
  [[ "$lower" != "$(tr '[:upper:]' '[:lower:]' <<<"$to")" ]] || return 0
  if [[ "$target" == */* ]]; then
    # On another machine the session may be left out.
    to=$(tr '[:upper:]' '[:lower:]' <<<"$target")
    [[ "$lower" != "${to%%/*}/${to##*[:/]}" ]] || return 0
  else
    # The session may be left out when no other session has the same name.
    # Users also say "the 测试 of 贪吃蛇" or "the team 贪吃蛇".
    for to in "$said" "$lower" "$(sed -E 's/(团队)?[[:space:]]*(的|·|：|:)[[:space:]]*/:/; s/团队$//' <<<"$said")"; do
      [[ "$(resolve "$to" 2>/dev/null)" != "$target" && "$(find_agent all "$to")" != "$target" ]] || return 0
    done
    target="$(label "$target") ($target)"
  fi
  die "NOT SENT: the user said '$said', but that is not the name of $target. Do not try again now: tell your user which agents there are, ask which one they mean, and wait for the answer"
}

# send <type> <target, or question number for a reply> <message>
send() {
  local type=$1 target text question='' raw='' host='' other
  (($# >= 3)) || { usage >&2; exit 2; }
  if [[ "$type" == reply ]]; then
    question=${2#\#}
    # The question says who asked; "asker" prints that pane, or fails.
    target=$(AGENT_MSG_TMUX=$SERVER node "$DAEMON" asker "$question" "$SELF") || exit 1
    [[ "$target" == remote:* || -n "$(show "$target" '#{pane_id}' 2>/dev/null)" ]] || die "not sent: the agent that asked is gone"
  elif [[ "$2" == */* ]] && hosts | grep -qxF -- "${2%%/*}"; then
    host=${2%%/*}
    target=$2
    [[ "$type" != notice ]] || die "only questions can be sent to another machine"
    type=question
  else
    target=$(resolve "$2") || exit 1
  fi
  [[ "$type" == reply ]] || check_name "$2" "$target"
  shift 2
  text="$*"
  [[ "$text" != - ]] || text=$(cat)
  [[ -n "$text" ]] || die "the message is empty"
  [[ "$target" != "$SELF" ]] || die "that is your own pane"

  # Text from a pane without an agent was typed by the user, so it gets no header.
  if [[ -n "$(agent_kind "$(show "$SELF" "$KIND_FORMAT")")" ]]; then
    other=${host:-$target}
    count_message "$SELF" "${other//[!A-Za-z0-9%-]/_}" "$other"
  else
    [[ -z "$host" ]] || die "ask from an agent's pane, because the answer is typed into it"
    raw=1
  fi
  plan_due "$SELF" "$target"
  # Agents other than Claude have no hook for that, so they are reminded here.
  local lead_type
  lead_type=$(show "$target" '#{?#{@team_lead},#{@agent_type},}' 2>/dev/null)
  if [[ -n "$lead_type" && "$lead_type" != claude ]] && same_team "$SELF" "$target" && [[ "$(show "$target" '#{@agent_lead}')" != "$SELF" ]]; then
    text+=$'\n\n（提醒组长：如果有步骤开始、完成或受阻，用 update_team_plan 更新团队计划。）'
  fi
  if [[ -n "$host" || "$target" == remote:* ]]; then
    printf '%s' "$text" |
      AGENT_MSG_TMUX=$SERVER node "$DAEMON" submit "$type" "$question" "$raw" "$SELF" "$target" \
        "$(label "$SELF")" "$target" '' "$host" "${target#*/}"
    return
  fi
  printf '%s' "$text" |
    AGENT_MSG_TMUX=$SERVER node "$DAEMON" submit "$type" "$question" "$raw" "$SELF" "$target" \
      "$(label "$SELF")" "$(label "$target")" \
      "$(name_of "$SELF")（$(address_for "$SELF" "$target")）→ $(name_of "$target")（$(address_for "$target" "$SELF")）" \
      '' '' "$(ssh_host "$target")" || exit $?
  # The lead of an isolated team reported to its leader: register its branch with the integration
  # team (integration.mjs). It must never make the reply fail.
  if [[ "$type" == reply && "$(show "$SELF" '#{@team_lead}')" == 1 && "$target" == "$(show "$SELF" '#{@agent_lead}')" && -n "$(show "$SELF" '#{@team_worktree}')" ]]; then
    printf '%s' "$text" | AGENT_MSG_TMUX=$SERVER node "${PROGRAM_DIR}/team.mjs" "done" "$SELF" >/dev/null 2>&1 || true
  fi
  local saved
  saved=$(show "$SELF" '#{?#{@team_lead},#{?#{==:#{@agent_type},claude},hook,#{@plan_saved}},hook}')
  if [[ "$saved" != hook ]] && (($(date +%s) - ${saved:-0} > 120)); then
    echo "Reminder: you lead a team; keep its plan current with update_team_plan whenever a step starts, ends, or is blocked."
  fi
}

# Exit unless a message can be typed into the pane now. The daemon calls this on its own
# while it waits, so that "deliver" runs only when it will really type.
check_ready() {
  # Pane IDs start over with a new tmux server, and the agent may have quit to a shell.
  same_server || die "tmux was restarted"
  [[ -n "$(agent_kind "$(show "$1" "$KIND_FORMAT" 2>/dev/null)")" ]] || die "the agent in $1 is gone"
  # The daemon reads why from the line "not-ready <reason>": browsing, reviewing, asks, typed, busy
  # or ssh. Codex keeps an empty input box while an approval request is reviewed.
  if ! read_screen "$1" || screen_reviewing || ! screen_ready; then
    echo "not-ready $(not_ready_reason "$1")"
    exit "$NOT_READY"
  fi
  [[ -z "$(ssh_host "$1")" ]] || in_input_box || { echo "not-ready ssh"; exit "$NOT_READY"; }
}

# The machine of an agent that was opened through ssh, or nothing.
ssh_host() { show "$1" '#{?#{==:#{pane_current_command},ssh},#{@ssh_host},}' 2>/dev/null; }

# A shell on another machine can have the same prompt character as an agent, and would run
# the text. After read_screen: Codex has its own character, the others a line below the box.
in_input_box() {
  [[ "$BOX" == '›'* || "$BELOW" =~ ^$'\n'' '*──── || "$BELOW" =~ ^$'\n'' '*$'\n'' '*──── ]]
}

# Type a finished message (stdin) into a pane. Only the daemon calls this. It checks the end of
# the message, not its start: in a low pane the start of a long text scrolls out of the box.
deliver() {
  local sender=$1 target=$2 text buffer="agent-msg-$$" i wait
  text=$(cat)
  check_ready "$target"

  printf '%s' "$text" | tmux load-buffer -b "$buffer" - || die "tmux refused the text"
  tmux paste-buffer -p -d -b "$buffer" -t "$target" || die "tmux could not paste into $target"
  # Press Enter only once the text is in the box, never into something else.
  for ((i = 0; i < 20; i++)); do
    sleep 0.2
    read_screen "$target" && holds "$text" && break
  done
  if ((i == 20)); then
    echo "the text did not show up in the input box after pasting, so Enter was not pressed"
    exit "$STUCK_UNSEEN"
  fi
  if [[ -n "$(ssh_host "$target")" ]]; then
    in_input_box || [[ "$ABOVE" == *$'\n''› [agent-msg '* || "$ABOVE" == *$'\n''› [Pasted'* ]] ||
      die "the text is not in the input box of $target, so it was not sent; check that pane"
  fi
  # An agent can still be busy with the paste. Enter itself works then too, but is tried again.
  for wait in $ENTER_WAITS; do
    sleep "$wait"
    if press_enter "$target" "$text"; then
      # The target may be in a session the user is not looking at.
      [[ "$(show "$sender" '#{session_id}' 2>/dev/null)" == "$(show "$target" '#{session_id}')" ]] ||
        notice "$(label "$sender") → $(label "$target")"
      return 0
    fi
  done
  stuck_reason "$target"
  exit "$STUCK"
}

# For a message that was left in the input box: press Enter once more, but only while the box
# still ends with that message (stdin), so never on what the user types. Exits 0 once it is
# no longer there, else with STUCK.
submit_left() {
  local target=$1 text
  text=$(cat)
  same_server || die "tmux was restarted"
  read_screen "$target" || die "the agent in $target is gone"
  holds "$text" || exit 0
  press_enter "$target" "$text" && exit 0
  stuck_reason "$target"
  exit "$STUCK"
}

# One line for the daemon about a message that stays in the box. After read_screen.
stuck_reason() {
  if screen_working; then
    echo "the text is in the input box of $(label "$1") while it works; Enter did nothing"
  else
    echo "the text is in the input box of $(label "$1"); Enter did nothing"
  fi
}

# Press Enter and tell whether the text left the input box within 3 seconds. Only while the box
# still ends with the text: the user may have typed after it meanwhile, and then it is no longer
# ours to submit, so it counts as gone.
press_enter() {
  read_screen "$1" || return 0
  holds "$2" || return 0
  tmux send-keys -t "$1" Enter
  submitted "$1" "$2"
}
submitted() {
  local i
  for ((i = 0; i < 15; i++)); do
    read_screen "$1" || return 0
    screen_ready || ! holds "$2" && return 0
    sleep 0.2
  done
  return 1
}

# What the input box holds, after read_screen, without any white space or prompt character, so
# that wrapped lines and indents do not matter: the lines between the borders above and below
# the cursor; without them, the line of the cursor and the lines next to it up to an empty one.
box_text() {
  local text
  # ABOVE has one line per row above the cursor, so the cursor is on line CURSOR_Y + 2 here
  # (after the empty first line). Counting the newlines of ABOVE with ${ABOVE//[!$'\n']/} takes
  # time that grows with the square of the screen when it holds multibyte text: seconds per call.
  text=$(printf '%s\n%s%s\n' "$ABOVE" "$BOX" "$BELOW" | awk -v cursor=$((CURSOR_Y + 2)) '
    { line[NR] = $0 }
    END {
      for (i = cursor - 1; i >= 2; i--) if (index(line[i], "────")) { top = i; break }
      for (i = cursor + 1; i <= NR; i++) if (index(line[i], "────")) { bottom = i; break }
      if (top && bottom) { first = top + 1; last = bottom - 1 }
      else {
        first = last = cursor
        while (first > 2 && cursor - first < 20 && line[first - 1] ~ /[^ \t]/) first--
        while (last < NR && last - cursor < 20 && line[last + 1] ~ /[^ \t]/) last++
      }
      for (i = first; i <= last; i++) print line[i]
    }')
  squeeze "$text"
}
# A text without white space, prompt characters, and the arrows that Codex shows in a box
# that scrolls.
squeeze() {
  local text=${1//[[:space:]]/}
  text=${text//$'\xc2\xa0'/}
  text=${text//❯/}
  text=${text//›/}
  text=${text//↑/}
  text=${text//↓/}
  printf '%s' "${text//>/}"
}
# The last characters of a message, as box_text shows them.
tail_key() {
  local text
  text=$(squeeze "$1")
  ((${#text} <= 16)) || text=${text: -16}
  printf '%s' "$text"
}
# Whether the input box still holds a message, after read_screen: it ends with the message,
# or shows only what Claude and Codex make of a long paste.
holds() {
  local box key
  # An empty box: the cursor is right after the prompt, so what follows is only the dim suggestion
  # of Claude or the placeholder of Codex, which may happen to end like the message.
  screen_ready && return 1
  box=$(box_text)
  key=$(tail_key "$1")
  [[ -n "$key" && "$box" == *"$key" ]] && return 0
  local pasted='^\[[Pp]asted[^]]*\]$'
  [[ "$box" =~ $pasted ]]
}

same_server() {
  local server=${TMUX#*,}
  [[ "$(tmux display-message -p '#{pid}' 2>/dev/null)" == "${server%%,*}" ]]
}

# The sidebar pane of a window, if it has one.
sidebar_pane() {
  tmux list-panes -t "$1" -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1 == 1 { print $2; exit }'
}

# Open the sidebar of a window, unless it has one. It is on the right, so pane numbers stay
# the same. A lock keeps two hooks from opening two at once; returns 1 quietly without room.
open_sidebar() {
  local window=$1 pane node layout lock now age status=0 extra
  [[ -z "$(sidebar_pane "$window")" ]] || return 0
  node=$(command -v node) || return 1
  lock="${AGENT_MSG_STATE_DIR:-${XDG_STATE_HOME:-${HOME}/.local/state}/agent-msg}/sidebar-${window#@}.lock"
  mkdir -p "${lock%/*}" 2>/dev/null
  if ! mkdir "$lock" 2>/dev/null; then
    now=$(date +%s)
    age=$(stat -c %Y "$lock" 2>/dev/null || stat -f %m "$lock" 2>/dev/null) || age=$now
    ((now - age > 10)) || return 0 # another one is opening it
    rmdir "$lock" 2>/dev/null
    mkdir "$lock" 2>/dev/null || return 0
  fi
  if [[ -z "$(sidebar_pane "$window")" ]]; then
    layout=$(show "$window" '#{window_panes} #{window_layout}')
    if pane=$(tmux split-window -d -h -f -l "$SIDEBAR_WIDTH" -t "$window" -P -F '#{pane_id}' "$node" "${PROGRAM_DIR}/sidebar.mjs" 2>/dev/null); then
      tmux set-option -p -t "$pane" @agent_msg_sidebar 1 \; set-option -p -t "$pane" @pane_name "🤖 AI Hub"
      # Should one have been opened anyway, keep the oldest.
      for extra in $(tmux list-panes -t "$window" -F '#{@agent_msg_sidebar} #{pane_id}' | awk '$1 == 1 { print substr($2, 2) }' | sort -n | sed '1d'); do
        tmux kill-pane -t "%$extra"
      done
      [[ "$(sidebar_pane "$window")" != "$pane" ]] || tmux set-option -w -t "$window" @agent_msg_layout "$layout"
    else
      status=1
    fi
  fi
  rmdir "$lock" 2>/dev/null
  return "$status"
}

# Close the sidebar of a window, if it has one.
close_sidebar() {
  local window=$1 pane saved
  pane=$(sidebar_pane "$window")
  [[ -n "$pane" ]] || return 0
  # tmux would give all the space to one neighbour, so put the old layout back, unless
  # panes were opened or closed meanwhile. One command, because this may run in that pane.
  saved=$(show "$window" '#{@agent_msg_layout}')
  if [[ "${saved%% *}" == $(($(show "$window" '#{window_panes}') - 1)) ]]; then
    tmux kill-pane -t "$pane" \; select-layout -t "$window" "${saved#* }"
  else
    tmux kill-pane -t "$pane"
  fi
}

# The global switch of the sidebar: while it is on, the window the user looks at has one
# (see follow_sidebar). From a window with a sidebar it closes the sidebars of all windows;
# from one without, it opens one, also when the switch is on but that sidebar was closed.
toggle_sidebar() {
  local window=${1:-} other
  [[ -n "$window" ]] || window=$(tmux display-message -p ${TMUX_PANE:+-t "$TMUX_PANE"} '#{window_id}') || exit 1
  if [[ -n "$(sidebar_pane "$window")" ]]; then
    tmux set-option -gu @agent_msg_sidebar_on
    # The window of this pane last, since closing its sidebar may end this command.
    other=$(show "${TMUX_PANE:-$window}" '#{window_id}' 2>/dev/null) || other=$window
    for window in $(tmux list-panes -a -F '#{@agent_msg_sidebar} #{window_id}' | awk '$1 == 1 { print $2 }' | sort -u); do
      [[ "$window" == "$other" ]] || close_sidebar "$window"
    done
    close_sidebar "$other"
    return 0
  fi
  tmux set-option -g @agent_msg_sidebar_on 1
  open_sidebar "$window" || die "no room for the sidebar"
}

# Run by tmux hooks when the user may see another window: open its sidebar while the
# switch is on. Quiet, since tmux would show any output.
follow_sidebar() {
  local window=$1
  [[ -n "$window" && "$(tmux show-options -gqv @agent_msg_sidebar_on)" == 1 ]] || return 0
  [[ "$(show "$window" '#{&&:#{window_active},#{session_attached}}')" == 1 ]] || return 0
  [[ -z "$(show "$window" '#{@agent_msg_no_sidebar}')" ]] || return 0
  open_sidebar "$window"
  return 0
}

# Start the daemon again after a crash. It removes its pid file when it stops on purpose.
# The tmux status bar runs this again each time it ends, so it sleeps between two checks.
watch_daemon() {
  local pid
  echo # tmux shows "not ready" for a command without output
  pid=$(cat "${AGENT_MSG_STATE_DIR:-${XDG_STATE_HOME:-${HOME}/.local/state}/agent-msg}/daemon.pid" 2>/dev/null)
  if [[ "$pid" =~ ^[0-9]+$ && "$(ps -p "$pid" -o args= 2>/dev/null)" != *daemon.mjs* ]]; then
    node "$DAEMON" start </dev/null >/dev/null 2>&1
  fi
  exec sleep 60
}

SOURCE=${BASH_SOURCE[0]}
[[ ! -L "$SOURCE" ]] || SOURCE=$(readlink "$SOURCE")
PROGRAM_DIR="$(cd "$(dirname "$SOURCE")" && pwd)"
DAEMON="${PROGRAM_DIR}/daemon.mjs"
case ${1:-} in
  ready) check_ready "$2"; exit ;;
  leave-browse) leave_browse "$2"; exit ;;
  deliver) deliver "$2" "$3"; exit ;;
  submit-left) submit_left "$2"; exit ;;
  notice) notice "$2"; exit ;;
  alive) same_server; exit ;;
  agent-panes) # for the daemon: each pane that runs an agent, one in a line
    same_server || exit 1
    panes=$(tmux list-panes -a -F "#{pane_id}"$'\t'"${KIND_FORMAT}") || exit 1
    while IFS=$'\t' read -r pane kind; do
      [[ -z "$(agent_kind "$kind")" ]] || echo "$pane"
    done <<<"$panes"
    exit ;;
  reviewing) # for the daemon: each agent pane of this tmux server that waits for a review, see screen_reviewing
    same_server || exit 1
    panes=$(tmux list-panes -a -F "#{pane_id}"$'\t'"${KIND_FORMAT}") || exit 1
    while IFS=$'\t' read -r pane kind; do
      [[ -n "$(agent_kind "$kind")" ]] && read_screen "$pane" && screen_reviewing || continue
      screen_browsing || printf '%s\t%s\t%s\n' "$pane" "${REVIEW_SECS:--}" "$REVIEW_CMD"
    done <<<"$panes"
    exit ;;
  visitors) visitors; exit ;;
  ssh-panes) shift; ssh_panes "$@"; exit ;;
  experts) exec node "${PROGRAM_DIR}/team.mjs" experts ;;
  plan-check) plan_check; exit 0 ;;
  task-arrived) task_arrived "$2" "$3" "$4"; exit ;;
  retro) [[ "${2:-}" == write || "${2:-}" == --from ]] || exec node "${PROGRAM_DIR}/retro.mjs" show "${2:-}" ;;
  rules | skills) [[ "${2:-}" != list && "${2:-}" != show ]] || exec node "${PROGRAM_DIR}/$1.mjs" "$2" "${3:-}" ;;
  judge) parse_screen; judge_screen; echo "$STATE"; exit ;;
  self-check) if [[ "${2:-}" == --wait ]]; then self_check now; else (self_check </dev/null >/dev/null 2>&1 &); fi; exit 0 ;; # a screen as tests/screens/ keeps it, on stdin
  save-teams) AGENT_MSG_TMUX=$(tmux display-message -p '#{socket_path},#{pid},0') exec node "${PROGRAM_DIR}/team.mjs" save ;;
  mark-ssh) shift; mark_ssh "$@"; exit ;;
  sidebar) check_tmux; toggle_sidebar "${2:-}"; exit ;;
  sidebar-follow) follow_sidebar "${2:-}" >/dev/null 2>&1; exit 0 ;;
  bridge) exec node "$DAEMON" bridge ;;
  watch) watch_daemon ;;
  install) install_there "$2"; exit ;;
  mcp) exec node "${PROGRAM_DIR}/mcp.mjs" ;;
  log | status | stop) exec node "$DAEMON" "$@" ;;
esac

FROM=''
if [[ "${2:-}" == --from ]]; then
  (($# >= 3)) || { usage >&2; exit 2; }
  action=$1 FROM=$3
  shift 3
  set -- "$action" "$@"
fi
command -v node >/dev/null || die "node is required"
if [[ "${1:-}" == reply && -z "${TMUX:-}" && $# -ge 3 ]]; then
  place=$(AGENT_MSG_TMUX=ssh node "$DAEMON" asked "${2#\#}" 2>/dev/null)
  if [[ "$place" == ssh:* ]]; then
    number=${2#\#}
    shift 2
    reply_without_tmux "$number" "$place" "$@"
    exit
  fi
fi
check_tmux
SERVER=$(tmux display-message -p '#{socket_path},#{pid},0')
# The commit tool, see commit.mjs: it commits outside of the sandbox, so only for the pane that the
# process descends from, never one that the caller names.
if [[ "${1:-}" == commit ]]; then
  [[ -z "$FROM" && $# == 1 ]] || die "NOT COMMITTED: commit 只能由调用者自己的 pane 发起，不接受 --from 或其他参数"
  SELF=$(find_ancestor_pane)
  [[ -n "$SELF" ]] || die "NOT COMMITTED: 找不到调用者的 pane"
  [[ -z "${TMUX_PANE:-}" || "$TMUX_PANE" == "$SELF" ]] || die "NOT COMMITTED: TMUX_PANE（${TMUX_PANE}）和调用者的 pane（${SELF}）不一致"
  exec node "${PROGRAM_DIR}/commit.mjs" "$SELF"
fi
if [[ "${1:-}" == address ]]; then address "$2"; exit; fi
SELF=$(find_self)
# A question records which pane it was sent to, so a reply does not need --from.
if [[ -z "$SELF" && "${1:-}" == reply && $# -ge 2 ]]; then
  SELF=$(AGENT_MSG_TMUX=$SERVER node "$DAEMON" asked "${2#\#}") || exit 1
fi
[[ -n "$SELF" || "${1:-}" == list || "${1:-}" == hosts || $# == 0 ]] ||
  die "cannot tell which tmux pane this is. Find your own pane with: agent-msg list, then use: agent-msg $1 --from <your pane ID> ..."
SELF_SESSION=''
[[ -z "$SELF" ]] || SELF_SESSION=$(show "$SELF" '#{session_id}')

case ${1:-} in list | ask | tell | send) refresh_ssh ;; esac
case ${1:-} in
  list)
    if [[ "${2:-}" == --hosts ]]; then list_hosts; exit; fi
    scope=${SELF_SESSION:-all}
    [[ "${2:-}" != --all ]] || scope=all
    last='' last_window=''
    teams=$(tmux list-panes -a -F $'#{@agent_lead}\t#{@team_id}\t#{@team_name}' | grep -v '^\t' | sort -u)
    plans=''
    [[ -z "$teams" ]] || plans=$(AGENT_MSG_TMUX=$SERVER node "${PROGRAM_DIR}/team.mjs" plans 2>/dev/null)
    plan_of() { LC_ALL=C awk -F '\t' -v id="$1" '$1 == id && id != "" { printf "          plan: %s\n", $2 }' <<<"$plans"; }
    agents "$scope" | while read -r pane kind name; do
      screen_state "$pane"
      [[ "$SESSION" == "$last" ]] || echo "Session: $SESSION"
      window=$(show "$pane" '#{window_index}: #{window_name}')
      [[ "$SESSION" == "$last" && "$window" == "$last_window" ]] || echo " Window $window"
      last=$SESSION last_window=$window
      note=''
      [[ "$pane" != "$SELF" ]] || note='  (you)'
      host=$(ssh_host "$pane")
      [[ -z "$host" ]] || note="  (on $host through ssh)"
      [[ "$STATE" != bg ]] || STATE="bg:$BG" # one word, with the number of commands
      [[ "$STATE" != reviewing || -z "$REVIEW_SECS" ]] || STATE="reviewing:$(short_time "$REVIEW_SECS")" # without a time in a narrow pane
      printf '  %-5s %-7s %-7s %s%s\n' "$pane" "$kind" "$STATE" "$name" "$note"
      [[ "$STATE" != reviewing* || -z "$REVIEW_CMD" ]] || printf '        reviewing: %s\n' "$REVIEW_CMD"
      role=$(show "$pane" '#{@agent_role}')
      [[ -z "$role" ]] || printf '        role: %s\n' "$role"
      team=$(show "$pane" '#{?#{@team_name},#{@team_name}#{?#{@team_lead}, (lead),},}')
      [[ -z "$team" ]] || printf '        team: %s\n' "$team"
      [[ "$(show "$pane" '#{@team_architect}')" != 1 ]] || printf '        architect of the team\n'
      [[ "$team" != *' (lead)' ]] || plan_of "$(show "$pane" '#{@team_id}')"
      grep "^${pane}"$'\t' <<<"$teams" | while IFS=$'\t' read -r _ id team; do
        printf '        leader of: %s\n' "$team"
        plan_of "$id"
      done
    done
    [[ -n "$SELF" ]] || echo "Your own pane is unknown, so all sessions are listed."
    ;;
  hosts) if (($# == 1)); then list_choices; else choose_host "$2" "${3:-}"; fi ;;
  ask) shift; send question "$@" ;;
  reply) shift; send reply "$@" ;;
  tell) shift; send notice "$@" ;;
  send) shift; send auto "$@" ;;
  plan)
    [[ "$(show "$SELF" '#{@team_lead}')" == 1 ]] || die "only a team lead keeps a plan, the one of its own team; tell your team lead what changed"
    AGENT_MSG_TMUX=$SERVER exec node "${PROGRAM_DIR}/team.mjs" plan "$SELF"
    ;;
  retro)
    [[ "${2:-}" == write ]] || die "usage: agent-msg retro <round> | agent-msg retro write"
    [[ "$(show "$SELF" '#{@team_lead}')" == 1 ]] || die "only a team lead writes the retrospective of its team; tell your team lead what went wrong"
    AGENT_MSG_TMUX=$SERVER exec node "${PROGRAM_DIR}/retro.mjs" write "$SELF"
    ;;
  rules | skills)
    case ${2:-} in
      propose)
        [[ "$(show "$SELF" '#{@team_lead}')" == 1 ]] || die "only a team lead proposes $1 for its team, after its retrospective; tell your team lead what would help"
        ;;
      accept | reject | revoke | keep | edit)
        # Only the user decides about rules and skills: in the sidebar, or in a shell. Never an agent.
        [[ -z "$(agent_kind "$(show "$SELF" "$KIND_FORMAT")")" ]] || die "only the user may accept, reject or revoke $1, in AI Hub or with agent-msg $1 in a shell"
        [[ -z "${TMUX_PANE:-}" || -z "$(agent_kind "$(show "$TMUX_PANE" "$KIND_FORMAT" 2>/dev/null)")" ]] || die "only the user may accept, reject or revoke $1"
        ;;
      *) die "usage: agent-msg $1 list | show <id> | accept <id> | reject <id> | revoke <id>" ;;
    esac
    [[ "$2" != propose ]] || set -- "$1" propose "$SELF"
    AGENT_MSG_TMUX=$SERVER exec node "${PROGRAM_DIR}/$1.mjs" "$2" "${3:-}"
    ;;
  propose)
    # Checked here, because an agent must not open others on its own or through a member.
    [[ -n "$(agent_kind "$(show "$SELF" "$KIND_FORMAT")")" ]] || die "only an agent can propose a team"
    [[ -z "$(show "$SELF" '#{@agent_lead}')" ]] || die "you are in a team, so only the leader that opened it can propose more agents; tell your team lead or leader what is missing"
    AGENT_MSG_TMUX=$SERVER node "${PROGRAM_DIR}/team.mjs" propose "$SELF" "$(label "$SELF")" || exit 1
    window=$(show "$SELF" '#{window_id}')
    tmux list-panes -t "$window" -F '#{@agent_msg_sidebar}' | grep -qx 1 || open_sidebar "$window"
    notice "$(label "$SELF") proposes a team: decide in the sidebar"
    ;;
  team)
    # What the user clicks in the sidebar. Agents cannot approve a team or change a role.
    [[ "$(show "$SELF" '#{@agent_msg_sidebar}')" == 1 ]] || die "only the user can do this, in the sidebar"
    shift
    case ${1:-} in
      open | refuse | types | pause | restore | forget | cancel | model) ;;
      role) set -- role "${2:-}" "$(label "${2:-}")" ;;
      *) die "unknown action" ;;
    esac
    AGENT_MSG_TMUX=$SERVER exec node "${PROGRAM_DIR}/team.mjs" "$@"
    ;;
  answer-prompt)
    # The leader answers a confirmation box of a member, as far as the user allows, see prompts.mjs.
    AGENT_MSG_TMUX=$SERVER exec node "${PROGRAM_DIR}/prompts.mjs" answer "$SELF" "${2:-}" "${3:-}" "${4:-}"
    ;;
  prompt-answers)
    [[ -z "$(agent_kind "$(show "$SELF" "$KIND_FORMAT")")" ]] || die "only the user may choose who answers the confirmation boxes of members"
    case ${2:-} in
      notify | low | all) ;;
      '') echo "Now: $(sed -n 's/.*"prompts" *: *"\([a-z]*\)".*/\1/p' "$SETTINGS_FILE" 2>/dev/null | head -n 1 | grep . || echo notify)"; exit ;;
      *) die "choose notify (only you answer), low (leaders answer low risks) or all (leaders answer all)" ;;
    esac
    mkdir -p "$(dirname "$SETTINGS_FILE")"
    FILE=$SETTINGS_FILE LEVEL=$2 node -e '
      const fs = require("fs"), file = process.env.FILE;
      let settings = {};
      try { settings = JSON.parse(fs.readFileSync(file, "utf8")); } catch {}
      fs.writeFileSync(file + ".tmp", JSON.stringify({ ...settings, prompts: process.env.LEVEL }));
      fs.renameSync(file + ".tmp", file);' || exit 1
    echo "Confirmation boxes of members: $2"
    ;;
  clear-waiting)
    [[ -z "$(agent_kind "$(show "$SELF" "$KIND_FORMAT")")" ]] || die "only the user may clear the waiting list"
    AGENT_MSG_TMUX=$SERVER exec node "$DAEMON" clear-waiting
    ;;
  reset)
    [[ -z "$(agent_kind "$(show "$SELF" "$KIND_FORMAT")")" ]] || die "only the user may reset the limits"
    tmux show-options -g | awk '/^@agent_msg_/ { print $1 }' | while read -r key; do tmux set-option -gu "$key"; done
    echo "Limits cleared."
    ;;
  *) usage ;;
esac
