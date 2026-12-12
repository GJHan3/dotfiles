# Wrappers for interactive command-line tools.

y() {
  emulate -L zsh

  local tmp cwd
  if ! command -v yazi >/dev/null 2>&1; then
    echo "yazi is not installed"
    return 1
  fi

  if ! tmp="$(mktemp "${TMPDIR:-/tmp}/yazi-cwd.XXXXXX" 2>/dev/null)"; then
    tmp="$(mktemp -t yazi-cwd)"
  fi

  yazi "$@" --cwd-file="$tmp"

  if cwd="$(command cat -- "$tmp" 2>/dev/null)" && [[ -n "$cwd" && "$cwd" != "$PWD" ]]; then
    builtin cd -- "$cwd"
  fi

  rm -f -- "$tmp"
}

hs() {
  emulate -L zsh

  local selection command

  if ! command -v fzf >/dev/null 2>&1; then
    echo "fzf is not installed"
    return 1
  fi

  selection="$(
    fc -rl 1 |
      fzf \
        --prompt="History> " \
        --height=50% \
        --reverse \
        --border \
        --no-sort \
        --tiebreak=index \
        --bind='tab:down,shift-tab:up' \
        --header="Select a history entry and press Enter"
  )"

  [[ -z "$selection" ]] && return 0

  command="$(printf '%s\n' "$selection" | sed -E 's/^[[:space:]]*[0-9]+[[:space:]]+//')"
  print -z -- "$command"
}
