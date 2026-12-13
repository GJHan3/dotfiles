# SSH host selection, key setup, and remote commands.

# Where an ssh command goes, read from the SSH config: the name of the machine, a tab, and
# the login, such as "me@10.0.0.5:2222 via hop".
_dotfiles_ssh_info() {
  command ssh -G "$@" 2>/dev/null </dev/null | awk '
    $1 == "host" || $1 == "user" || $1 == "hostname" || $1 == "port" || $1 == "proxyjump" { value[$1] = $2 }
    END {
      if (value["hostname"] == "") exit
      name = value["host"] == "" ? value["hostname"] : value["host"]
      text = value["user"]
      if (name != value["hostname"]) text = text "@" value["hostname"]
      if (value["port"] != 22) text = text (name == value["hostname"] ? " port " : ":") value["port"]
      if (value["proxyjump"] != "" && value["proxyjump"] != "none") text = text " via " value["proxyjump"]
      gsub(/#/, "", name) # tmux styles start with it
      gsub(/#/, "", text)
      printf "%s\t%s", name, text
    }'
}

# In an SSH session, report the directory before each prompt (OSC 7), as Oh My Zsh does only
# for local shells. tmux on the other side shows it on the pane label.
_dotfiles_report_directory() {
  [[ ! -t 1 ]] || printf '\e]7;file://%s%s\e\\' "$HOST" "${PWD//[[:cntrl:]]/}"
}
if [[ -n "$SSH_TTY" && -z "$TMUX" ]]; then
  autoload -Uz add-zsh-hook
  add-zsh-hook precmd _dotfiles_report_directory
fi

sshhosts() {
  emulate -L zsh

  local config
  local -a configs
  configs=("$HOME/.ssh/config" "$HOME/.ssh/config.d"/*(.N))

  awk '
    tolower($1) == "host" {
      for (i = 2; i <= NF; i++) {
        if ($i !~ /[*?!]/) print $i
      }
    }
  ' "${configs[@]}" 2>/dev/null | sort -u
}

_sshfs_select_host() {
  emulate -L zsh

  if ! command -v fzf >/dev/null 2>&1; then
    echo "fzf is not installed" >&2
    return 1
  fi

  sshhosts | fzf \
    --prompt="Select SSH host: " \
    --height=40% \
    --reverse \
    --border \
    --bind='tab:down,shift-tab:up' \
    --header="Hosts from ~/.ssh/config"
}

sshid() {
  emulate -L zsh

  local ssh_dir config_file pubkey target alias_name user host identity port confirm target_with_port key_choice
  local -a pubkeys

  ssh_dir="$HOME/.ssh"
  config_file="$ssh_dir/config"
  pubkeys=("$ssh_dir"/*.pub(N))

  if (( ${#pubkeys} == 0 )); then
    echo "No public keys found in $ssh_dir"
    return 1
  fi

  if (( ${#pubkeys} == 1 )); then
    pubkey="${pubkeys[1]}"
    echo "Using public key: $pubkey"
  else
    echo "Select public key:"
    local i=1
    for pubkey in "${pubkeys[@]}"; do
      echo "$i) $pubkey"
      ((i++))
    done

    read "key_choice?Select public key [1]: "
    key_choice="${key_choice:-1}"

    if [[ "$key_choice" != <-> ]] || (( key_choice < 1 || key_choice > ${#pubkeys} )); then
      echo "Invalid selection"
      return 1
    fi

    pubkey="${pubkeys[key_choice]}"
  fi

  read "target?Enter SSH target (user@host or host): "
  [[ -z "$target" ]] && return 1

  if [[ "$target" == *"@"* ]]; then
    user="${target%@*}"
    host="${target#*@}"
  else
    host="$target"
    read "user?Enter SSH user (optional): "
  fi

  read "port?Enter SSH port (optional): "
  read "alias_name?Enter host alias [$host]: "
  alias_name="${alias_name:-$host}"

  if [[ -n "$port" ]]; then
    target_with_port="$host"
  else
    target_with_port="$target"
  fi

  if [[ -n "$user" && "$target_with_port" != *"@"* ]]; then
    target_with_port="$user@$target_with_port"
  fi

  if [[ -n "$port" ]]; then
    ssh-copy-id -i "$pubkey" -p "$port" "$target_with_port" || return 1
  else
    ssh-copy-id -i "$pubkey" "$target_with_port" || return 1
  fi

  read "confirm?Write SSH config to ~/.ssh/config? [Y/n]: "
  if [[ "$confirm" == [Nn]* ]]; then
    return 0
  fi

  mkdir -p "$ssh_dir"
  touch "$config_file"

  if grep -Eq "^Host[[:space:]]+$alias_name([[:space:]]|$)" "$config_file"; then
    echo "Host $alias_name already exists in $config_file"
    return 1
  fi

  identity="${pubkey%.pub}"

  {
    echo ""
    echo "Host $alias_name"
    echo "  HostName $host"
    [[ -n "$user" ]] && echo "  User $user"
    [[ -n "$port" ]] && echo "  Port $port"
    echo "  IdentityFile $identity"
  } >> "$config_file"

  echo "Added $alias_name to $config_file"
}

sshexec() {
  emulate -L zsh

  local host="${1:-}"
  shift 2>/dev/null || true

  if [[ -z "$host" ]]; then
    host="$(_sshfs_select_host)" || return 1
  fi

  [[ -z "$host" ]] && return 1

  if (( $# == 0 )); then
    echo "Usage: sshexec [host] <command...>"
    return 1
  fi

  ssh "$host" "$@"
}
