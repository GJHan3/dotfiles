#!/usr/bin/env bash

clone_or_update_repo() {
  local repo_url=$1 target_dir=$2
  if [[ -d "${target_dir}/.git" ]]; then
    if should_update_existing; then
      if [[ -n "$(git -C "$target_dir" status --porcelain)" ]]; then
        print_warning "Repository update skipped" "Local changes exist in ${target_dir}; preserving them instead of running git pull."
        return 0
      fi
      retry git -C "$target_dir" pull --ff-only
    fi
  else
    mkdir -p "$(dirname "$target_dir")"
    retry git clone --depth=1 "$repo_url" "$target_dir"
  fi
}

install_shell_framework() {
  local failed=0 pid
  local -a pids=()
  tool_selected shell-framework || return 0
  clone_or_update_repo https://github.com/ohmyzsh/ohmyzsh.git "$OH_MY_ZSH_DIR" || failed=1
  # These live inside the Oh My Zsh checkout, so start them after it exists.
  clone_or_update_repo https://github.com/romkatv/powerlevel10k.git "$P10K_DIR" & pids+=("$!")
  clone_or_update_repo https://github.com/zsh-users/zsh-autosuggestions "$ZSH_AUTOSUGGESTIONS_DIR" & pids+=("$!")
  clone_or_update_repo https://github.com/zsh-users/zsh-syntax-highlighting.git "$ZSH_SYNTAX_HIGHLIGHTING_DIR" & pids+=("$!")
  for pid in "${pids[@]}"; do
    wait "$pid" || failed=1
  done
  return "$failed"
}

# Download one font unless the local file already matches an upstream blob.
install_font_file() {
  local url=$1 target=$2 upstream_tree=$3 hash
  if [[ -f "$target" && -n "$upstream_tree" ]] && hash="$(git hash-object --no-filters "$target" 2>/dev/null)"; then
    case "$upstream_tree" in *"\"${hash}\""*) return 0 ;; esac
  fi
  if retry curl -fsSL "$url" -o "${target}.part" && mv -f "${target}.part" "$target"; then
    return 0
  fi
  rm -f "${target}.part"
  return 1
}

install_meslo_fonts() {
  local font_dir=$1 file encoded_file upstream_tree failed=0 pid
  local -a pids=()
  local base_url=https://github.com/romkatv/powerlevel10k-media/raw/master
  local -a files=("MesloLGS NF Regular.ttf" "MesloLGS NF Bold.ttf" "MesloLGS NF Italic.ttf" "MesloLGS NF Bold Italic.ttf")

  tool_selected fonts || return 0
  if [[ $UPDATE_ONLY -eq 0 ]]; then
    local all_present=1
    for file in "${files[@]}"; do
      [[ -f "${font_dir}/${file}" ]] || all_present=0
    done
    (( all_present == 0 )) || return 0
  fi
  mkdir -p "$font_dir" || return 1
  upstream_tree="$(fetch_github_api https://api.github.com/repos/romkatv/powerlevel10k-media/git/trees/master 2>/dev/null || true)"
  for file in "${files[@]}"; do
    encoded_file=${file// /%20}
    install_font_file "${base_url}/${encoded_file}" "${font_dir}/${file}" "$upstream_tree" & pids+=("$!")
  done
  for pid in "${pids[@]}"; do
    wait "$pid" || failed=1
  done
  if [[ "$CURRENT_OS" == ubuntu ]] && need_cmd fc-cache; then
    fc-cache -f "$font_dir" || failed=1
  fi
  return "$failed"
}

ensure_codex_xauthority_bridge() {
  mkdir -p "${HOME}/.codex-home" || return 1
  ln -sfn "${HOME}/.Xauthority" "${HOME}/.codex-home/.Xauthority"
}

# Any zsh will do, such as /bin/zsh on macOS.
default_shell_is_zsh() {
  [[ "${SHELL##*/}" == zsh && -x "$SHELL" ]]
}

# Without zsh the default shell stays as it is, and the zsh dotfiles do nothing until it is
# installed. WARN after an installation, INFO after --link.
warn_missing_zsh() {
  local level=${1:-WARN}
  if [[ "$level" == WARN ]]; then
    print_warning "Default shell unchanged" "zsh is not installed, so the default shell was not changed."
  else
    print_status_header INFO "zsh is not installed"
    printf '  The dotfiles are linked, but the zsh configuration does nothing until zsh is installed.\n'
  fi
  if [[ "$CURRENT_OS" == macos ]]; then
    print_command_hint "Install:" "brew install zsh"
  else
    print_command_hint "Install:" "sudo apt-get install zsh"
  fi
  print_command_hint "Or:" "./bootstrap.sh --only zsh"
}

set_default_shell_to_zsh() {
  local zsh_path
  if ! zsh_path="$(command -v zsh 2>/dev/null)" || [[ -z "$zsh_path" ]]; then
    warn_missing_zsh WARN
    return 0
  fi
  [[ $INTERACTIVE -eq 1 ]] || return 0
  ! default_shell_is_zsh || return 0
  if run_sudo chsh -s "$zsh_path" "$USER"; then
    print_status_header INFO "Default shell is now ${zsh_path}"
    print_command_hint "Change it back:" "chsh -s ${SHELL}"
  else
    print_warning "Default shell unchanged" "Could not set the default shell to ${zsh_path}."
  fi
}

# Everything that needs the user comes first, so that the installation can run unattended.
GIT_NAME_ANSWER=""
GIT_EMAIL_ANSWER=""
ask_user_first() {
  [[ $INTERACTIVE -eq 1 ]] || return 0
  if [[ $UPDATE_ONLY -eq 0 ]]; then
    ask_git_identity
  fi
  if "needs_admin_${CURRENT_OS}" || { [[ $UPDATE_ONLY -eq 0 ]] && ! default_shell_is_zsh; }; then
    ensure_sudo_session || true # the steps that need it are reported later
  fi
  print_status_header INFO "No more questions: the installation runs on its own from here."
}

# Whether git really runs. On a new Mac, /usr/bin/git only opens a window that offers to
# install the command line tools.
git_usable() {
  if [[ "$CURRENT_OS" == macos ]]; then
    xcode-select -p >/dev/null 2>&1 || return 1
  fi
  command_runs git --version
}

git_identity() {
  git_usable || return 0
  git config --global "$1" 2>/dev/null || true
}

print_git_identity_hint() {
  [[ -z "${1:-}" ]] || print_command_hint "Run:" "git config --global user.name \"${1}\""
  [[ -z "${2:-}" ]] || print_command_hint "Run:" "git config --global user.email \"${2}\""
  [[ -n "${1:-}${2:-}" ]] || print_command_hint "Run:" "git config --global user.name \"<name>\" && git config --global user.email \"<email>\""
}

ask_git_identity() {
  if ! git_usable; then
    print_status_header INFO "Git identity skipped"
    printf '  git is not available yet, so bootstrap does not ask for your name and email. Once git works, set them:\n'
    print_git_identity_hint
    return 0
  fi
  if [[ -z "$(git_identity user.name)" ]]; then
    printf 'Git user.name (Enter to skip): '
    read -r GIT_NAME_ANSWER || true
  fi
  if [[ -z "$(git_identity user.email)" ]]; then
    printf 'Git user.email (Enter to skip): '
    read -r GIT_EMAIL_ANSWER || true
  fi
}

configure_git_identity() {
  local failed=0
  [[ -n "$GIT_NAME_ANSWER$GIT_EMAIL_ANSWER" ]] || return 0
  if ! git_usable; then
    record_install_failure "Git identity" "git is not available"
    print_warning "Git identity not set" "git is not available. Once it works, set the identity yourself:"
    print_git_identity_hint "$GIT_NAME_ANSWER" "$GIT_EMAIL_ANSWER"
    return 0
  fi
  if [[ -n "$GIT_NAME_ANSWER" ]] && ! git config --global user.name "$GIT_NAME_ANSWER"; then failed=1; fi
  if [[ -n "$GIT_EMAIL_ANSWER" ]] && ! git config --global user.email "$GIT_EMAIL_ANSWER"; then failed=1; fi
  if (( failed == 1 )); then
    record_install_failure "Git identity" "git config --global failed"
    print_warning "Git identity not set" "git config --global failed; check that ~/.gitconfig is writable, then run:"
    print_git_identity_hint "$GIT_NAME_ANSWER" "$GIT_EMAIL_ANSWER"
  fi
  return 0
}

# Each tool should have one install source. Report other copies on PATH instead
# of removing them, because bootstrap may not have installed them.
warn_duplicate_manifest_row() {
  local name=$1 kind=$2 package=$3 command=$4 health=$5 platform=$6 label=$7 fallback=$8
  local active="" candidate
  case "$kind" in npm|custom) ;; *) return 0 ;; esac
  # Node.js ships its own npm, and these rows do not own their command.
  case "$name" in npm|node|shell-framework|fonts|lark-skills|agent-mcp|agent-skills) return 0 ;; esac
  tool_selected "$name" || return 0
  platform_matches "$platform" || return 0
  while IFS= read -r candidate; do
    [[ -n "$candidate" ]] || continue
    if [[ -z "$active" ]]; then
      active=$candidate
    elif [[ ! "$candidate" -ef "$active" ]]; then
      print_warning "${label} is installed more than once" "Using ${active}; remove the extra copy at ${candidate} with the tool that installed it."
    fi
  done <<<"$(type -ap "$command" 2>/dev/null || true)"
}

warn_duplicate_installs() {
  for_each_manifest_tool warn_duplicate_manifest_row
}

# A running tmux server keeps the version it was started with, so an update only works after
# a restart. That closes every session, so leave it to the user.
warn_outdated_tmux_server() {
  local running installed
  tool_selected tmux || return 0
  running="$(tmux display-message -p '#{version}' 2>/dev/null)" || return 0 # no server
  installed="$(tmux -V 2>/dev/null)" || return 0
  installed=${installed#tmux }
  [[ -n "$running" && "$running" != "$installed" ]] || return 0
  print_status_header NEXT "Restart tmux to use ${installed}"
  printf '  The running tmux server is still %s. Until you restart it, it goes on working as before.\n  Restarting closes all tmux sessions, so save your work first; agent teams can be opened again in the agent-msg sidebar.\n' "$running"
  print_command_hint "Run:" "tmux kill-server"
  printf '  Then open a new terminal or SSH login before starting tmux, because an old shell may still find the old version.\n'
}

print_post_install_notes() {
  if command_runs codex --version; then
    print_status_header NEXT "Codex CLI"
    print_command_hint "Run:" codex
    print_command_hint "Or:" "codex login"
    printf '  Sign in with your ChatGPT account or API key.\n'
  else
    print_missing_command_warning "Codex CLI" codex "Codex terminal workflows are unavailable until it is installed." "npm i -g @openai/codex@latest"
  fi
  if command_runs claude --version; then
    print_status_header NEXT "Claude Code CLI"
    print_command_hint "Run:" claude
    printf '  Sign in with your Anthropic account when prompted, then start a session.\n'
  else
    print_missing_command_warning "Claude Code CLI" claude "Claude Code is unavailable until it is installed." "./bootstrap.sh --only claude"
  fi
  if command_runs lark-cli --version; then
    print_status_header NEXT "Lark CLI"
    print_command_hint "Run:" "lark-cli config init --new"
    print_command_hint "Optional:" "lark-cli auth login"
    printf '  Use the optional login if you want user-level access.\n'
  else
    print_missing_command_warning "Lark CLI" lark-cli "Feishu/Lark command workflows are unavailable until it is installed." "npx @larksuite/cli@latest install"
  fi
  if command_runs whiteboard-cli --help; then
    print_status_header NEXT "Lark Whiteboard CLI"
    print_command_hint "Run:" "whiteboard-cli --help"
    printf '  Use it with lark-cli for Feishu/Lark whiteboard rendering.\n'
  else
    print_missing_command_warning "Lark Whiteboard CLI" whiteboard-cli "Whiteboard rendering workflows are unavailable until it is installed." "npm i -g @larksuite/whiteboard-cli@latest"
  fi
  if command_runs gh --version && ! gh auth status >/dev/null 2>&1; then
    print_status_header NEXT "GitHub CLI"
    print_command_hint "Run:" "gh auth login"
    printf '  Sign in to GitHub from the browser or with a token.\n'
  fi
  if need_cmd sshfs; then
    print_status_header INFO "SSHFS for Yazi is ready"
    [[ "$CURRENT_OS" != macos ]] || printf '  If mounts are blocked, allow macFUSE in System Settings -> Privacy & Security.\n'
  fi
  if need_cmd tailscale || [[ -d /Applications/Tailscale.app ]]; then
    print_status_header NEXT Tailscale
    if [[ "$CURRENT_OS" == macos ]]; then
      print_command_hint "Open:" "open -a Tailscale"
      printf '  Sign in from the macOS app and allow the VPN/network extension if prompted.\n'
    else
      print_command_hint "Join tailnet:" "sudo tailscale up"
    fi
    print_command_hint "List devices:" "tailscale status"
    print_command_hint "Check this IP:" "tailscale ip -4"
    print_command_hint "SSH example:" "ssh <user>@<tailscale-ip-or-magicdns-name>"
    print_command_hint "Check SSH port:" "nc -vz <tailscale-ip> 22"
    printf '  If ping works but SSH hangs, verify sshd and port 22 on the target.\n'
    printf "  Read Tailscale's subnet-router guide before exposing a whole LAN.\n"
  else
    print_status_header INFO "Tailscale is optional"
    printf '  Not installed by default.\n'
    print_command_hint "Install:" "./bootstrap.sh --only tailscale"
  fi
  print_status_header INFO Font
  printf '  If Powerlevel10k icons look wrong, set the terminal font to MesloLGS NF.\n'
  if need_cmd zsh; then
    print_status_header INFO Proxy
    print_command_hint "Run when needed:" proxy_on
    printf '  Proxy is off by default.\n'
  fi
}
